package main

import (
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"regexp"
)

// server 把配置、数据库、短信发送串起来,所有 HTTP handler 都挂在它上面。
type server struct {
	cfg Config
	store *Store
	sms SMSSender
}

func newServer(cfg Config, store *Store) *server {
	return &server{cfg: cfg, store: store, sms: newSMSSender(cfg)}
}

func (s *server) routes() *http.ServeMux {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.handleHealthz)
	mux.HandleFunc("POST /auth/phone/code", s.handleRequestCode)
	mux.HandleFunc("POST /auth/phone/verify", s.handleVerifyCode)
	mux.HandleFunc("GET /me/deepseek-key", s.handleGetDeepSeekKeyStatus)
	mux.HandleFunc("PUT /me/deepseek-key", s.handleSetDeepSeekKey)
	mux.HandleFunc("DELETE /me/deepseek-key", s.handleClearDeepSeekKey)
	mux.HandleFunc("POST /ai/weekly-report", s.handleGenerateWeeklyReport)
	// 安装包和"自动更新"读的那份 JSON 清单也放在这个服务下面(/dl/ 目录,纯静态文件),
	// 跟 API 共用同一个二级域名,不用再单独找地方放安装包——
	// 把新版本的 .dmg/.zip 和写好 version/notes/downloadURL 的 update.json 扔进
	// server/dl/ 目录(或容器里挂载的那个目录)就直接能通过 https://这个域名/dl/文件名 访问到。
	mux.Handle("GET /dl/", http.StripPrefix("/dl/", http.FileServer(http.Dir(s.cfg.DownloadDir))))
	return mux
}

// --- 设备身份:DeepSeek Key 这类接口不依赖账号登录(App 目前没接登录入口),
//     客户端自己生成一个随机 UUID 当设备 ID,存在本地(这个 ID 本身不是机密,
//     丢了大不了换一个、重新配一次 Key),每次请求带在 X-Device-Id 头里。

func (s *server) deviceID(r *http.Request) (string, error) {
	id := r.Header.Get("X-Device-Id")
	if id == "" {
		return "", errors.New("缺少设备标识(X-Device-Id)")
	}
	return id, nil
}

func (s *server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

var phonePattern = regexp.MustCompile(`^1[3-9]\d{9}$`)

const maxJSONBodyBytes = 1 << 20 // 1 MB 请求体上限,防止恶意大包消耗内存

// --- 1) 请求验证码 ---

func (s *server) handleRequestCode(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)
	var body struct {
		Phone string `json:"phone"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, errors.New("请求格式不对"))
		return
	}
	if !phonePattern.MatchString(body.Phone) {
		writeError(w, http.StatusBadRequest, errors.New("手机号格式不对(需要 11 位中国大陆手机号)"))
		return
	}

	code, err := s.store.createVerificationCode(body.Phone)
	if err != nil {
		if errors.Is(err, errTooFrequent) {
			writeError(w, http.StatusTooManyRequests, err)
		} else {
			log.Printf("[request code] 生成验证码失败: %v", err)
			writeError(w, http.StatusInternalServerError, errors.New("服务暂时不可用,请稍后再试"))
		}
		return
	}

	if err := s.sms.Send(body.Phone, code); err != nil {
		log.Printf("[request code] 发送短信失败: %v", err)
		writeError(w, http.StatusBadGateway, errors.New("短信发送失败,请稍后再试"))
		return
	}

	resp := map[string]any{"sent": true}
	if s.cfg.DevMode {
		// 开发模式没有真实短信可看,直接把验证码放进响应里方便本地测试;
		// 上线后 DevMode 是 false,这个字段不会出现,不会泄漏真实验证码。
		resp["dev_code"] = code
	}
	writeJSON(w, http.StatusOK, resp)
}

// --- 2) 校验验证码,登录成功签发 session token ---

func (s *server) handleVerifyCode(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)
	var body struct {
		Phone string `json:"phone"`
		Code  string `json:"code"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, errors.New("请求格式不对"))
		return
	}

	if err := s.store.verifyCode(body.Phone, body.Code); err != nil {
		status := http.StatusBadRequest
		if errors.Is(err, errTooManyTries) {
			status = http.StatusTooManyRequests
		}
		writeError(w, status, err)
		return
	}

	u, err := s.store.upsertUserByPhone(body.Phone)
	if err != nil {
		log.Printf("[verify code] 创建/查找用户失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("登录失败,请重试"))
		return
	}
	token, err := s.store.createSession(u.ID)
	if err != nil {
		log.Printf("[verify code] 签发 session 失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("登录失败,请重试"))
		return
	}

	writeJSON(w, http.StatusOK, map[string]string{
		"token": token,
		"phone": u.Phone,
	})
}

// --- 3) DeepSeek Key:存/取/清(存服务器,不回传明文给客户端,客户端本地不留这个 Key) ---

func (s *server) handleGetDeepSeekKeyStatus(w http.ResponseWriter, r *http.Request) {
	deviceID, err := s.deviceID(r)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	ciphertext, err := s.store.getDeepSeekKeyCiphertext(deviceID)
	if err != nil {
		log.Printf("[deepseek-key status] 读取失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("读取失败"))
		return
	}
	// 只告诉客户端"有没有配置",密文/明文都不回传——客户端不需要、也不该拿到 Key 本身。
	writeJSON(w, http.StatusOK, map[string]bool{"configured": ciphertext != ""})
}

func (s *server) handleSetDeepSeekKey(w http.ResponseWriter, r *http.Request) {
	deviceID, err := s.deviceID(r)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)
	var body struct {
		Key string `json:"key"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.Key == "" {
		writeError(w, http.StatusBadRequest, errors.New("请求格式不对"))
		return
	}
	ciphertext, err := encryptSecret(body.Key, s.cfg.EncryptionKey)
	if err != nil {
		log.Printf("[deepseek-key set] 加密失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("保存失败"))
		return
	}
	if err := s.store.setDeepSeekKeyCiphertext(deviceID, ciphertext); err != nil {
		log.Printf("[deepseek-key set] 写库失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("保存失败"))
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"configured": true})
}

func (s *server) handleClearDeepSeekKey(w http.ResponseWriter, r *http.Request) {
	deviceID, err := s.deviceID(r)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if err := s.store.setDeepSeekKeyCiphertext(deviceID, ""); err != nil {
		log.Printf("[deepseek-key clear] 写库失败: %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("清除失败"))
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"configured": false})
}

// --- 4) 生成周报:服务端自己拿用户存的 Key 调 DeepSeek,客户端只传提示词、只收生成好的文本 ---

func (s *server) handleGenerateWeeklyReport(w http.ResponseWriter, r *http.Request) {
	deviceID, err := s.deviceID(r)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)
	var body struct {
		Prompt string `json:"prompt"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body.Prompt == "" {
		writeError(w, http.StatusBadRequest, errors.New("请求格式不对"))
		return
	}
	ciphertext, err := s.store.getDeepSeekKeyCiphertext(deviceID)
	if err != nil || ciphertext == "" {
		writeError(w, http.StatusBadRequest, errors.New("还没配置 DeepSeek API Key"))
		return
	}
	apiKey, err := decryptSecret(ciphertext, s.cfg.EncryptionKey)
	if err != nil {
		log.Printf("[weekly-report] 解密 Key 失败(是不是 SECRET_ENCRYPTION_KEY 被改了?): %v", err)
		writeError(w, http.StatusInternalServerError, errors.New("Key 解密失败,请重新设置一次 DeepSeek API Key"))
		return
	}
	content, err := callDeepSeek(s.cfg.DeepSeekAPIURL, apiKey, body.Prompt)
	if err != nil {
		log.Printf("[weekly-report] 调用 DeepSeek 失败: %v", err)
		writeError(w, http.StatusBadGateway, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"content": content})
}

// --- 小工具 ---

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, err error) {
	writeJSON(w, status, map[string]string{"error": err.Error()})
}
