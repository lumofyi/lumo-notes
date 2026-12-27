package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func newTestServer(t *testing.T) *server {
	t.Helper()
	store, err := openStore(":memory:")
	if err != nil {
		t.Fatalf("打开测试数据库失败: %v", err)
	}
	cfg := Config{
		BaseURL:       "http://localhost:8080",
		DevMode:       true,
		EncryptionKey: "test-encryption-key-for-unit-tests",
	}
	return newServer(cfg, store)
}

func postJSON(t *testing.T, mux *http.ServeMux, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	b, err := json.Marshal(body)
	if err != nil {
		t.Fatalf("序列化请求体失败: %v", err)
	}
	req := httptest.NewRequest("POST", path, strings.NewReader(string(b)))
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	return rec
}

func TestHealthz(t *testing.T) {
	srv := newTestServer(t)
	req := httptest.NewRequest("GET", "/healthz", nil)
	rec := httptest.NewRecorder()
	srv.routes().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("期望 200,实际 %d", rec.Code)
	}
}

func TestRequestCode_RejectsBadPhone(t *testing.T) {
	srv := newTestServer(t)
	rec := postJSON(t, srv.routes(), "/auth/phone/code", map[string]string{"phone": "123"})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("格式不对的手机号应该 400,实际 %d: %s", rec.Code, rec.Body.String())
	}
}

func TestFullLoginFlow(t *testing.T) {
	srv := newTestServer(t)
	mux := srv.routes()
	const phone = "13800001111"

	// 1) 请求验证码,开发模式下响应里会直接带 dev_code
	rec := postJSON(t, mux, "/auth/phone/code", map[string]string{"phone": phone})
	if rec.Code != http.StatusOK {
		t.Fatalf("请求验证码失败: %d %s", rec.Code, rec.Body.String())
	}
	var codeResp struct {
		Sent    bool   `json:"sent"`
		DevCode string `json:"dev_code"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &codeResp); err != nil || codeResp.DevCode == "" {
		t.Fatalf("响应里没拿到 dev_code: %s", rec.Body.String())
	}

	// 2) 用错误的验证码应该失败
	recBad := postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": "000000"})
	if recBad.Code != http.StatusBadRequest {
		t.Fatalf("错误验证码应该 400,实际 %d", recBad.Code)
	}

	// 3) 用正确的验证码应该登录成功,拿到 token
	recOK := postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": codeResp.DevCode})
	if recOK.Code != http.StatusOK {
		t.Fatalf("正确验证码应该登录成功,实际 %d %s", recOK.Code, recOK.Body.String())
	}
	var verifyResp struct {
		Token string `json:"token"`
		Phone string `json:"phone"`
	}
	if err := json.Unmarshal(recOK.Body.Bytes(), &verifyResp); err != nil || verifyResp.Token == "" {
		t.Fatalf("登录成功但没拿到 token: %s", recOK.Body.String())
	}
	if verifyResp.Phone != phone {
		t.Fatalf("返回的手机号不对: %s", verifyResp.Phone)
	}

	uid, err := srv.store.userIDForToken(verifyResp.Token)
	if err != nil || uid == "" {
		t.Fatalf("token 应该能查到对应用户: %v", err)
	}
}

func TestVerifyCode_ReusedCodeFails(t *testing.T) {
	srv := newTestServer(t)
	mux := srv.routes()
	const phone = "13800002222"

	rec := postJSON(t, mux, "/auth/phone/code", map[string]string{"phone": phone})
	var codeResp struct {
		DevCode string `json:"dev_code"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &codeResp)

	// 第一次验证成功
	rec1 := postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": codeResp.DevCode})
	if rec1.Code != http.StatusOK {
		t.Fatalf("第一次验证应该成功: %d %s", rec1.Code, rec1.Body.String())
	}
	// 同一个验证码不能再用第二次
	rec2 := postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": codeResp.DevCode})
	if rec2.Code == http.StatusOK {
		t.Fatal("验证码用过一次之后不应该还能再登录成功")
	}
}

func TestRequestCode_RateLimited(t *testing.T) {
	srv := newTestServer(t)
	mux := srv.routes()
	const phone = "13800003333"

	rec1 := postJSON(t, mux, "/auth/phone/code", map[string]string{"phone": phone})
	if rec1.Code != http.StatusOK {
		t.Fatalf("第一次请求验证码应该成功: %d", rec1.Code)
	}
	// 紧接着再要一次,应该被限流拒绝(60 秒内只能要一次)
	rec2 := postJSON(t, mux, "/auth/phone/code", map[string]string{"phone": phone})
	if rec2.Code != http.StatusTooManyRequests {
		t.Fatalf("60 秒内重复请求应该被限流,实际 %d", rec2.Code)
	}
}

func TestVerifyCode_TooManyWrongAttempts(t *testing.T) {
	srv := newTestServer(t)
	mux := srv.routes()
	const phone = "13800004444"

	rec := postJSON(t, mux, "/auth/phone/code", map[string]string{"phone": phone})
	var codeResp struct {
		DevCode string `json:"dev_code"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &codeResp)

	// 连续试错超过上限次数
	var lastRec *httptest.ResponseRecorder
	for i := 0; i < maxVerifyTries+1; i++ {
		lastRec = postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": "000000"})
	}
	if lastRec.Code != http.StatusTooManyRequests {
		t.Fatalf("超过试错上限应该拒绝,实际 %d %s", lastRec.Code, lastRec.Body.String())
	}
	// 就算这时候用对的验证码也应该失败,因为已经被拒绝了
	recCorrect := postJSON(t, mux, "/auth/phone/verify", map[string]string{"phone": phone, "code": codeResp.DevCode})
	if recCorrect.Code == http.StatusOK {
		t.Fatal("试错次数超限之后,即使验证码正确也不应该再让登录成功")
	}
}

func TestCryptoRoundTripAndTamperRejection(t *testing.T) {
	secret := "unit-test-secret"
	plain := "sk-demo-1234567890"
	enc, err := encryptSecret(plain, secret)
	if err != nil {
		t.Fatalf("加密失败: %v", err)
	}
	if enc == plain {
		t.Fatal("密文不应与明文相同")
	}
	dec, err := decryptSecret(enc, secret)
	if err != nil || dec != plain {
		t.Fatalf("解密结果不一致: dec=%q err=%v", dec, err)
	}
	if _, err := decryptSecret(enc, "wrong-secret"); err == nil {
		t.Fatal("错误密钥不应解密成功")
	}
	if _, err := decryptSecret("not-base64!!!", secret); err == nil {
		t.Fatal("非法密文不应解密成功")
	}
}

func TestDeepSeekKeyCRUDAndWeeklyReport(t *testing.T) {
	mockAI := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sk-mock-key" {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"error":{"message":"invalid key"}}`))
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"本周完成了核心功能重构与开源准备。"}}]}`))
	}))
	defer mockAI.Close()

	srv := newTestServer(t)
	srv.cfg.DeepSeekAPIURL = mockAI.URL
	mux := srv.routes()
	const devID = "device-test-001"

	// 1) 未带 X-Device-Id 应 400
	reqNoDev := httptest.NewRequest("GET", "/me/deepseek-key", nil)
	recNoDev := httptest.NewRecorder()
	mux.ServeHTTP(recNoDev, reqNoDev)
	if recNoDev.Code != http.StatusBadRequest {
		t.Fatalf("缺少 X-Device-Id 期望 400,实际 %d", recNoDev.Code)
	}

	// 2) 初始状态应为未配置
	reqGet := httptest.NewRequest("GET", "/me/deepseek-key", nil)
	reqGet.Header.Set("X-Device-Id", devID)
	recGet := httptest.NewRecorder()
	mux.ServeHTTP(recGet, reqGet)
	if !strings.Contains(recGet.Body.String(), `"configured":false`) {
		t.Fatalf("初始状态应为未配置: %s", recGet.Body.String())
	}

	// 3) 保存 Key
	reqPut := httptest.NewRequest("PUT", "/me/deepseek-key", strings.NewReader(`{"key":"sk-mock-key"}`))
	reqPut.Header.Set("X-Device-Id", devID)
	reqPut.Header.Set("Content-Type", "application/json")
	recPut := httptest.NewRecorder()
	mux.ServeHTTP(recPut, reqPut)
	if recPut.Code != http.StatusOK || !strings.Contains(recPut.Body.String(), `"configured":true`) {
		t.Fatalf("保存 Key 失败: %d %s", recPut.Code, recPut.Body.String())
	}

	// 4) 调用周报接口
	reqAI := httptest.NewRequest("POST", "/ai/weekly-report", strings.NewReader(`{"prompt":"生成本周周报"}`))
	reqAI.Header.Set("X-Device-Id", devID)
	reqAI.Header.Set("Content-Type", "application/json")
	recAI := httptest.NewRecorder()
	mux.ServeHTTP(recAI, reqAI)
	if recAI.Code != http.StatusOK || !strings.Contains(recAI.Body.String(), "本周完成了核心功能重构与开源准备") {
		t.Fatalf("生成周报失败: %d %s", recAI.Code, recAI.Body.String())
	}

	// 5) 清除 Key
	reqDel := httptest.NewRequest("DELETE", "/me/deepseek-key", nil)
	reqDel.Header.Set("X-Device-Id", devID)
	recDel := httptest.NewRecorder()
	mux.ServeHTTP(recDel, reqDel)
	if recDel.Code != http.StatusOK || !strings.Contains(recDel.Body.String(), `"configured":false`) {
		t.Fatalf("清除 Key 失败: %d %s", recDel.Code, recDel.Body.String())
	}
}

func TestRequestBodyLimitRejected(t *testing.T) {
	srv := newTestServer(t)
	mux := srv.routes()
	oversized := append([]byte(`{"phone":"`), bytes.Repeat([]byte("1"), maxJSONBodyBytes+10)...)
	oversized = append(oversized, []byte(`"}`)...)
	req := httptest.NewRequest("POST", "/auth/phone/code", bytes.NewReader(oversized))
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("超限请求体应被拒绝(400),实际 %d", rec.Code)
	}
}

func TestAliyunSignDeterministic(t *testing.T) {
	params := map[string]string{
		"AccessKeyId":      "test-id",
		"Action":           "SendSms",
		"Format":           "JSON",
		"PhoneNumbers":     "13800001111",
		"SignatureMethod":  "HMAC-SHA1",
		"SignatureNonce":   "nonce-1",
		"SignatureVersion": "1.0",
		"TemplateCode":     "SMS_123456",
		"Timestamp":        "2026-12-27T00:00:00Z",
		"Version":          "2017-05-25",
	}
	sig1 := aliyunSign("GET", params, "test-secret")
	sig2 := aliyunSign("GET", params, "test-secret")
	sig3 := aliyunSign("GET", params, "other-secret")
	if sig1 == "" || sig1 != sig2 {
		t.Fatalf("相同参数签名应稳定非空: %q vs %q", sig1, sig2)
	}
	if sig1 == sig3 {
		t.Fatal("不同密钥签名不应相同")
	}
}
