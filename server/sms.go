package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"
)

// SMSSender 发验证码短信的接口。开发模式和真实的阿里云短信服务各有一份实现,
// handlers.go 只依赖这个接口,不关心具体是哪种。
type SMSSender interface {
	Send(phone, code string) error
}

// devSMSSender 开发模式下用:不会真的发短信,只把验证码打印到服务器日志里,
// 这样在阿里云短信账号办下来之前,登录链路的其余部分已经能完整测试。
type devSMSSender struct{}

func (devSMSSender) Send(phone, code string) error {
	log.Printf("[dev-sms] 验证码(不会真的发短信): 手机 %s 验证码 %s", phone, code)
	return nil
}

func newSMSSender(cfg Config) SMSSender {
	if cfg.DevMode {
		return devSMSSender{}
	}
	return &aliyunSMSSender{
		AccessKeyID:     cfg.SMSAccessKeyID,
		AccessKeySecret: cfg.SMSAccessKeySecret,
		SignName:        cfg.SMSSignName,
		TemplateCode:    cfg.SMSTemplateCode,
		HTTPClient:      &http.Client{Timeout: 10 * time.Second},
	}
}

// aliyunSMSSender 调用阿里云短信服务(dysmsapi)。
//
// ⚠️ 这段签名算法是照阿里云官方文档的 RPC 签名规则手写的,结构上是对的,
// 但我这边没有真实的 AccessKey 没法跑一次真请求验证字节级细节——
// 拿到阿里云账号后,第一件事就是拿真实凭证发一条测试短信,confirm 这里没问题。
// 如果失败了,大概率是这个签名函数里有细节偏差,不是上层业务逻辑的问题。
type aliyunSMSSender struct {
	AccessKeyID     string
	AccessKeySecret string
	SignName        string
	TemplateCode    string
	HTTPClient      *http.Client
}

func (a *aliyunSMSSender) Send(phone, code string) error {
	templateParam, _ := json.Marshal(map[string]string{"code": code})

	params := map[string]string{
		"AccessKeyId":      a.AccessKeyID,
		"Action":           "SendSms",
		"Format":           "JSON",
		"PhoneNumbers":     phone,
		"RegionId":         "cn-hangzhou",
		"SignName":         a.SignName,
		"SignatureMethod":  "HMAC-SHA1",
		"SignatureNonce":   newID(),
		"SignatureVersion": "1.0",
		"TemplateCode":     a.TemplateCode,
		"TemplateParam":    string(templateParam),
		"Timestamp":        time.Now().UTC().Format("2006-01-02T15:04:05Z"),
		"Version":          "2017-05-25",
	}
	params["Signature"] = aliyunSign("GET", params, a.AccessKeySecret)

	q := url.Values{}
	for k, v := range params {
		q.Set(k, v)
	}
	resp, err := a.HTTPClient.Get("https://dysmsapi.aliyuncs.com/?" + q.Encode())
	if err != nil {
		return fmt.Errorf("请求阿里云短信接口失败: %w", err)
	}
	defer resp.Body.Close()

	var result struct {
		Code    string `json:"Code"`
		Message string `json:"Message"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&result); err != nil {
		return fmt.Errorf("解析阿里云短信响应失败: %w", err)
	}
	if result.Code != "OK" {
		return fmt.Errorf("阿里云短信发送失败: %s %s", result.Code, result.Message)
	}
	return nil
}

// aliyunSign 实现阿里云 RPC 风格接口的签名算法:
// 1. 所有参数按 key 字典序排序,分别做特殊 URL 编码后拼成 "k=v&k=v..."
// 2. StringToSign = "GET&%2F&" + 编码后的参数串
// 3. 签名 = base64(HMAC-SHA1(StringToSign, AccessKeySecret + "&"))
func aliyunSign(method string, params map[string]string, accessKeySecret string) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	pairs := make([]string, 0, len(keys))
	for _, k := range keys {
		pairs = append(pairs, aliyunURLEncode(k)+"="+aliyunURLEncode(params[k]))
	}
	canonicalQuery := strings.Join(pairs, "&")

	stringToSign := method + "&" + aliyunURLEncode("/") + "&" + aliyunURLEncode(canonicalQuery)

	mac := hmac.New(sha1.New, []byte(accessKeySecret+"&"))
	mac.Write([]byte(stringToSign))
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

// aliyunURLEncode 阿里云要求的"特殊"URL 编码:在标准 percent-encoding 基础上,
// 空格编码成 %20(不是 +),* 编码成 %2A,~ 不编码。
func aliyunURLEncode(s string) string {
	encoded := url.QueryEscape(s)
	encoded = strings.ReplaceAll(encoded, "+", "%20")
	encoded = strings.ReplaceAll(encoded, "*", "%2A")
	encoded = strings.ReplaceAll(encoded, "%7E", "~")
	return encoded
}

// generateSMSCode 生成一个 6 位数字验证码。用 crypto/rand 而不是 math/rand,
// 验证码这种东西可猜测性越低越好。
func generateSMSCode() string {
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	n := (uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])) % 1000000
	return fmt.Sprintf("%06d", n)
}
