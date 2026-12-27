package main

import (
	"database/sql"
	"errors"
	"time"

	_ "modernc.org/sqlite"
)

// Store 封装所有数据库读写。选 SQLite 是因为量级小(一个人+以后给朋友用),
// 一个文件就是全部数据,备份就是复制这个文件,不需要额外维护一个数据库进程。
type Store struct {
	db *sql.DB
}

func openStore(path string) (*Store, error) {
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	// SQLite 默认不支持多个 goroutine 同时写,限制成单连接,靠 Go 的
	// database/sql 排队即可,量级小完全够用,避免 "database is locked" 报错。
	db.SetMaxOpenConns(1)

	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		return nil, err
	}
	return s, nil
}

func (s *Store) migrate() error {
	_, err := s.db.Exec(`
	CREATE TABLE IF NOT EXISTS users (
		id          TEXT PRIMARY KEY,
		phone       TEXT UNIQUE NOT NULL,
		nickname    TEXT NOT NULL DEFAULT '',
		created_at  TEXT NOT NULL
	);

	CREATE TABLE IF NOT EXISTS verification_codes (
		phone       TEXT PRIMARY KEY,
		code        TEXT NOT NULL,
		attempts    INTEGER NOT NULL DEFAULT 0,
		created_at  TEXT NOT NULL,
		expires_at  TEXT NOT NULL
	);

	CREATE TABLE IF NOT EXISTS sessions (
		token       TEXT PRIMARY KEY,
		user_id     TEXT NOT NULL,
		created_at  TEXT NOT NULL
	);

	-- App 目前没有账号登录入口(手机验证码登录那套暂时没接到产品里),
	-- DeepSeek Key 这类"不想存本地"的敏感字段改用匿名设备 ID 关联,不依赖 users/sessions。
	-- 设备 ID 是客户端生成的随机 UUID,不是什么机密,丢了大不了重新生成、重新配一次 Key。
	CREATE TABLE IF NOT EXISTS device_secrets (
		device_id       TEXT PRIMARY KEY,
		deepseek_key    TEXT NOT NULL DEFAULT '',
		created_at      TEXT NOT NULL
	);
	`)
	return err
}

const (
	codeValidFor    = 5 * time.Minute // 验证码有效期
	codeResendAfter = 60 * time.Second // 同一个手机号,多久之后才能再要一次验证码
	maxVerifyTries  = 5               // 同一个验证码最多能试错几次
)

var (
	errTooFrequent  = errors.New("发送太频繁,请稍后再试")
	errCodeExpired  = errors.New("验证码已过期,请重新获取")
	errCodeWrong    = errors.New("验证码不对")
	errTooManyTries = errors.New("尝试次数太多,请重新获取验证码")
)

// --- users ---

type User struct {
	ID       string
	Phone    string
	Nickname string
}

// upsertUserByPhone 按手机号找用户,没有就建一个——手机号是登录的唯一凭据。
func (s *Store) upsertUserByPhone(phone string) (*User, error) {
	var u User
	err := s.db.QueryRow(`SELECT id, phone, nickname FROM users WHERE phone = ?`, phone).
		Scan(&u.ID, &u.Phone, &u.Nickname)
	if err == sql.ErrNoRows {
		u = User{ID: newID(), Phone: phone}
		_, err = s.db.Exec(
			`INSERT INTO users (id, phone, nickname, created_at) VALUES (?, ?, '', ?)`,
			u.ID, u.Phone, time.Now().UTC().Format(time.RFC3339),
		)
		return &u, err
	}
	if err != nil {
		return nil, err
	}
	return &u, nil
}

func (s *Store) getUser(id string) (*User, error) {
	var u User
	err := s.db.QueryRow(`SELECT id, phone, nickname FROM users WHERE id = ?`, id).
		Scan(&u.ID, &u.Phone, &u.Nickname)
	if err != nil {
		return nil, err
	}
	return &u, nil
}

// --- verification_codes(手机验证码登录用) ---

// createVerificationCode 生成并记录一个新验证码。如果这个手机号上一次要验证码
// 是 60 秒以内,直接拒绝——防止有人拿别人手机号刷短信、白白花钱。
func (s *Store) createVerificationCode(phone string) (string, error) {
	var lastCreated string
	err := s.db.QueryRow(`SELECT created_at FROM verification_codes WHERE phone = ?`, phone).Scan(&lastCreated)
	if err == nil {
		if t, perr := time.Parse(time.RFC3339, lastCreated); perr == nil && time.Since(t) < codeResendAfter {
			return "", errTooFrequent
		}
	} else if err != sql.ErrNoRows {
		return "", err
	}

	code := generateSMSCode()
	now := time.Now().UTC()
	_, err = s.db.Exec(
		`INSERT INTO verification_codes (phone, code, attempts, created_at, expires_at)
		 VALUES (?, ?, 0, ?, ?)
		 ON CONFLICT(phone) DO UPDATE SET code = excluded.code, attempts = 0, created_at = excluded.created_at, expires_at = excluded.expires_at`,
		phone, code, now.Format(time.RFC3339), now.Add(codeValidFor).Format(time.RFC3339),
	)
	return code, err
}

// verifyCode 校验验证码:核对、检查过期、限制试错次数。成功后把这条验证码记录删掉,
// 防止同一个验证码被反复使用。
func (s *Store) verifyCode(phone, code string) error {
	var storedCode, expiresAt string
	var attempts int
	err := s.db.QueryRow(`SELECT code, attempts, expires_at FROM verification_codes WHERE phone = ?`, phone).
		Scan(&storedCode, &attempts, &expiresAt)
	if err == sql.ErrNoRows {
		return errCodeExpired
	}
	if err != nil {
		return err
	}
	if attempts >= maxVerifyTries {
		return errTooManyTries
	}
	if exp, perr := time.Parse(time.RFC3339, expiresAt); perr == nil && time.Now().UTC().After(exp) {
		return errCodeExpired
	}
	if storedCode != code {
		_, _ = s.db.Exec(`UPDATE verification_codes SET attempts = attempts + 1 WHERE phone = ?`, phone)
		return errCodeWrong
	}
	// 验证成功,这条验证码不能再用了
	_, _ = s.db.Exec(`DELETE FROM verification_codes WHERE phone = ?`, phone)
	return nil
}

// --- sessions(登录后颁发的 token,后续同步接口靠它认证用户) ---

func (s *Store) createSession(userID string) (string, error) {
	token := newID() + newID() // 拼两段随机串,长一点更安全
	_, err := s.db.Exec(
		`INSERT INTO sessions (token, user_id, created_at) VALUES (?, ?, ?)`,
		token, userID, time.Now().UTC().Format(time.RFC3339),
	)
	return token, err
}

func (s *Store) userIDForToken(token string) (string, error) {
	var userID string
	err := s.db.QueryRow(`SELECT user_id FROM sessions WHERE token = ?`, token).Scan(&userID)
	return userID, err
}

// --- deepseek_key(存的是已经加密过的密文,加解密在 handlers.go 里做,
//     Store 只管读写那一列,不碰明文) ---

func (s *Store) setDeepSeekKeyCiphertext(deviceID, ciphertext string) error {
	_, err := s.db.Exec(
		`INSERT INTO device_secrets (device_id, deepseek_key, created_at) VALUES (?, ?, ?)
		 ON CONFLICT(device_id) DO UPDATE SET deepseek_key = excluded.deepseek_key`,
		deviceID, ciphertext, time.Now().UTC().Format(time.RFC3339),
	)
	return err
}

// getDeepSeekKeyCiphertext 查不到这个设备 ID 时返回空字符串、不报错——等同于"还没配置过"。
func (s *Store) getDeepSeekKeyCiphertext(deviceID string) (string, error) {
	var ciphertext string
	err := s.db.QueryRow(`SELECT deepseek_key FROM device_secrets WHERE device_id = ?`, deviceID).Scan(&ciphertext)
	if err == sql.ErrNoRows {
		return "", nil
	}
	return ciphertext, err
}
