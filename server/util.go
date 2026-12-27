package main

import (
	"crypto/rand"
	"encoding/hex"
)

// newID 生成一个随机的十六进制字符串,当 session id / user id / token 用。
func newID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic(err) // crypto/rand 失败基本不可能发生,失败了也没法继续跑
	}
	return hex.EncodeToString(b)
}
