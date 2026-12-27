package main

import (
	"crypto/rand"
	"encoding/hex"
	"log"
	"os"
)

// Config 全部从环境变量读取,方便本地开发和线上部署用不同的值,
// 不需要改代码——短信服务的密钥等企业/账号办好之后,只要换环境变量就行。
type Config struct {
	Port    string // 监听端口,默认 8080
	DBPath  string // SQLite 文件路径
	DevMode bool   // 开发模式:未配置真实短信账号时,验证码直接打印在日志/接口响应里
	BaseURL string // 本服务对外可访问的地址

	SMSAccessKeyID     string // 阿里云短信服务 AccessKey ID
	SMSAccessKeySecret string // 阿里云短信服务 AccessKey Secret
	SMSSignName        string // 短信签名,例如"简光便签"
	SMSTemplateCode    string // 短信模板 CODE,例如 SMS_123456789

	EncryptionKey string // 加密用户 DeepSeek Key 等敏感字段用的密钥(任意长度字符串,内部会摘要成定长)
	DeepSeekAPIURL string // DeepSeek 接口地址,默认官方地址,测试时可以换成假地址
	DownloadDir    string // 安装包 + 更新清单 JSON 放这个目录,原样通过 /dl/ 路径对外提供下载
}

func loadConfig() Config {
	c := Config{
		Port:               getenvDefault("PORT", "8080"),
		DBPath:             getenvDefault("DB_PATH", "./data.db"),
		BaseURL:            getenvDefault("BASE_URL", "http://localhost:8080"),
		SMSAccessKeyID:     os.Getenv("SMS_ACCESS_KEY_ID"),
		SMSAccessKeySecret: os.Getenv("SMS_ACCESS_KEY_SECRET"),
		SMSSignName:        os.Getenv("SMS_SIGN_NAME"),
		SMSTemplateCode:    os.Getenv("SMS_TEMPLATE_CODE"),
		EncryptionKey:      os.Getenv("SECRET_ENCRYPTION_KEY"),
		DeepSeekAPIURL:     getenvDefault("DEEPSEEK_API_URL", "https://api.deepseek.com/chat/completions"),
		DownloadDir:        getenvDefault("DOWNLOAD_DIR", "./dl"),
	}
	// 没配置真实短信账号时自动进入开发模式,而不是启动失败——
	// 验证码会打印在服务器日志里,并且原样放进接口响应里方便本地测试,
	// 这样在阿里云短信账号办下来之前,其余的代码已经能全部跑通。
	c.DevMode = c.SMSAccessKeyID == "" || c.SMSAccessKeySecret == ""
	if c.DevMode {
		log.Println("[config] 未设置 SMS_ACCESS_KEY_ID/SMS_ACCESS_KEY_SECRET,进入开发模式(DEV_MODE):验证码只打印在日志里,不会真的发短信")
	}
	// 用户的 DeepSeek Key 要加密存库,不能明文躺在 SQLite 里。线上必须配置
	// SECRET_ENCRYPTION_KEY(改了这个值,之前存的 Key 会全部解不出来,务必备份好、别随便改);
	// 本地开发没配置时随机生成一个临时的,重启服务就会失效,够本地测试用。
	if c.EncryptionKey == "" {
		buf := make([]byte, 32)
		_, _ = rand.Read(buf)
		c.EncryptionKey = hex.EncodeToString(buf)
		log.Println("[config] 未设置 SECRET_ENCRYPTION_KEY,临时生成了一个(仅本次运行有效)。线上部署必须固定配置这个环境变量")
	}
	return c
}

func getenvDefault(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
