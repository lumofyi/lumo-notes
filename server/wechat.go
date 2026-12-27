//go:build ignore

// 这个文件目前没有接入(个人开发者暂时申请不下来微信开放平台的企业资质,
// 已经改用手机验证码登录,见 sms.go/handlers.go)。留着当参考——以后如果
// 办下了企业资质想加回微信登录,这里的 OAuth 换 token 逻辑基本可以直接用,
// 只需要在 handlers.go 里重新接一遍路由、把 newWeChatClient 需要的
// AppID/AppSecret 加回 Config 结构体。

package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"time"
)

// WeChatClient 封装微信「网站应用扫码登录」用到的三个接口。
// OpenHost/APIHost 默认指向微信官方域名,但做成可替换的字段——
// 单元测试时把它们指向本地的 httptest.Server,不需要真实微信凭证和公网也能验证全部逻辑。
type WeChatClient struct {
	AppID       string
	AppSecret   string
	RedirectURI string

	OpenHost string // 默认 https://open.weixin.qq.com
	APIHost  string // 默认 https://api.weixin.qq.com

	HTTPClient *http.Client
}

func newWeChatClient(cfg Config) *WeChatClient {
	return &WeChatClient{
		AppID:       cfg.WeChatAppID,
		AppSecret:   cfg.WeChatAppSecret,
		RedirectURI: cfg.BaseURL + "/auth/wechat/callback",
		OpenHost:    "https://open.weixin.qq.com",
		APIHost:     "https://api.weixin.qq.com",
		HTTPClient:  &http.Client{Timeout: 10 * time.Second},
	}
}

// BuildQRLoginURL 拼出微信官方的二维码登录页地址。这个页面完全是微信自己渲染和处理的——
// 我们的客户端只需要用系统浏览器打开这个链接,不用画二维码、不用处理扫码交互。
func (w *WeChatClient) BuildQRLoginURL(state string) string {
	q := url.Values{}
	q.Set("appid", w.AppID)
	q.Set("redirect_uri", w.RedirectURI)
	q.Set("response_type", "code")
	q.Set("scope", "snsapi_login")
	q.Set("state", state)
	return w.OpenHost + "/connect/qrconnect?" + q.Encode() + "#wechat_redirect"
}

// weChatErrorBody 微信接口出错时也是 HTTP 200,错误信息包在 body 里,要单独判断。
type weChatErrorBody struct {
	ErrCode int    `json:"errcode"`
	ErrMsg  string `json:"errmsg"`
}

type WeChatTokenResponse struct {
	AccessToken string `json:"access_token"`
	OpenID      string `json:"openid"`
	UnionID     string `json:"unionid"`
}

// ExchangeCodeForToken 用微信回调带来的 code 换 access_token/openid/unionid。
// 必须在服务器端做——AppSecret 绝不能出现在分发出去的客户端程序里。
func (w *WeChatClient) ExchangeCodeForToken(code string) (*WeChatTokenResponse, error) {
	q := url.Values{}
	q.Set("appid", w.AppID)
	q.Set("secret", w.AppSecret)
	q.Set("code", code)
	q.Set("grant_type", "authorization_code")

	resp, err := w.HTTPClient.Get(w.APIHost + "/sns/oauth2/access_token?" + q.Encode())
	if err != nil {
		return nil, fmt.Errorf("请求微信 access_token 接口失败: %w", err)
	}
	defer resp.Body.Close()

	var raw json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		return nil, fmt.Errorf("解析微信 access_token 响应失败: %w", err)
	}
	if err := checkWeChatError(raw); err != nil {
		return nil, err
	}
	var tok WeChatTokenResponse
	if err := json.Unmarshal(raw, &tok); err != nil {
		return nil, fmt.Errorf("解析微信 access_token 响应失败: %w", err)
	}
	return &tok, nil
}

type WeChatUserInfo struct {
	Nickname  string `json:"nickname"`
	AvatarURL string `json:"headimgurl"`
}

// FetchUserInfo 拿昵称和头像,用来在登录窗口里展示"欢迎 xxx"。这一步失败不应该
// 导致登录失败——没有昵称也能正常用账号,只是显示成默认文案。
func (w *WeChatClient) FetchUserInfo(accessToken, openid string) (*WeChatUserInfo, error) {
	q := url.Values{}
	q.Set("access_token", accessToken)
	q.Set("openid", openid)
	q.Set("lang", "zh_CN")

	resp, err := w.HTTPClient.Get(w.APIHost + "/sns/userinfo?" + q.Encode())
	if err != nil {
		return nil, fmt.Errorf("请求微信 userinfo 接口失败: %w", err)
	}
	defer resp.Body.Close()

	var raw json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil {
		return nil, fmt.Errorf("解析微信 userinfo 响应失败: %w", err)
	}
	if err := checkWeChatError(raw); err != nil {
		return nil, err
	}
	var info WeChatUserInfo
	if err := json.Unmarshal(raw, &info); err != nil {
		return nil, fmt.Errorf("解析微信 userinfo 响应失败: %w", err)
	}
	return &info, nil
}

func checkWeChatError(raw json.RawMessage) error {
	var e weChatErrorBody
	if err := json.Unmarshal(raw, &e); err == nil && e.ErrCode != 0 {
		return fmt.Errorf("微信接口返回错误 errcode=%d errmsg=%s", e.ErrCode, e.ErrMsg)
	}
	return nil
}
