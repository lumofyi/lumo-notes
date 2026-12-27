//go:build ignore

// 对应 wechat.go——微信登录暂未接入,这个测试文件跟着一起排除在正常构建之外。

package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
)

// newFakeWeChatServer 起一个假的"微信服务器",模拟 access_token 和 userinfo 两个接口,
// 让我们不需要真实的微信 AppID/AppSecret 和公网,也能验证 ExchangeCodeForToken/FetchUserInfo
// 这两个真正会在生产环境跑的函数,处理响应和错误的逻辑是对的。
func newFakeWeChatServer(t *testing.T) *httptest.Server {
	t.Helper()
	mux := http.NewServeMux()
	mux.HandleFunc("/sns/oauth2/access_token", func(w http.ResponseWriter, r *http.Request) {
		code := r.URL.Query().Get("code")
		if code == "bad-code" {
			fmt.Fprint(w, `{"errcode":40029,"errmsg":"invalid code"}`)
			return
		}
		fmt.Fprint(w, `{"access_token":"fake-access-token","openid":"fake-openid","unionid":"fake-unionid"}`)
	})
	mux.HandleFunc("/sns/userinfo", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"nickname":"张三","headimgurl":"https://example.com/a.jpg"}`)
	})
	return httptest.NewServer(mux)
}

func TestExchangeCodeForToken_Success(t *testing.T) {
	fake := newFakeWeChatServer(t)
	defer fake.Close()

	w := &WeChatClient{AppID: "id", AppSecret: "secret", APIHost: fake.URL, HTTPClient: fake.Client()}
	tok, err := w.ExchangeCodeForToken("good-code")
	if err != nil {
		t.Fatalf("期望成功,实际报错: %v", err)
	}
	if tok.OpenID != "fake-openid" || tok.UnionID != "fake-unionid" {
		t.Fatalf("解析结果不对: %+v", tok)
	}
}

func TestExchangeCodeForToken_WeChatError(t *testing.T) {
	fake := newFakeWeChatServer(t)
	defer fake.Close()

	w := &WeChatClient{AppID: "id", AppSecret: "secret", APIHost: fake.URL, HTTPClient: fake.Client()}
	_, err := w.ExchangeCodeForToken("bad-code")
	if err == nil {
		t.Fatal("微信返回 errcode 时应该报错,但没有")
	}
}

func TestFetchUserInfo_Success(t *testing.T) {
	fake := newFakeWeChatServer(t)
	defer fake.Close()

	w := &WeChatClient{APIHost: fake.URL, HTTPClient: fake.Client()}
	info, err := w.FetchUserInfo("token", "openid")
	if err != nil {
		t.Fatalf("期望成功,实际报错: %v", err)
	}
	if info.Nickname != "张三" {
		t.Fatalf("昵称解析不对: %+v", info)
	}
}

func TestBuildQRLoginURL(t *testing.T) {
	w := &WeChatClient{AppID: "wxabc123", RedirectURI: "https://api.example.com/auth/wechat/callback", OpenHost: "https://open.weixin.qq.com"}
	url := w.BuildQRLoginURL("state123")
	want := "https://open.weixin.qq.com/connect/qrconnect?appid=wxabc123&redirect_uri=https%3A%2F%2Fapi.example.com%2Fauth%2Fwechat%2Fcallback&response_type=code&scope=snsapi_login&state=state123#wechat_redirect"
	if url != want {
		t.Fatalf("拼出来的登录地址不对:\n got: %s\nwant: %s", url, want)
	}
}
