package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"io"
)

// 用户的 DeepSeek API Key 这类敏感字段,不能明文存进 SQLite——哪怕数据库文件只在
// 自己服务器上,也该做到"拿到数据库文件也读不出 Key"。用 AES-256-GCM,
// 密钥由 Config.EncryptionKey(任意长度字符串)摘要成定长 32 字节。

func encryptionKeyBytes(secret string) [32]byte {
	return sha256.Sum256([]byte(secret))
}

// encryptSecret 返回 base64(nonce + 密文),每次加密都用新的随机 nonce。
func encryptSecret(plaintext, secret string) (string, error) {
	key := encryptionKeyBytes(secret)
	block, err := aes.NewCipher(key[:])
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return "", err
	}
	sealed := gcm.Seal(nonce, nonce, []byte(plaintext), nil)
	return base64.StdEncoding.EncodeToString(sealed), nil
}

func decryptSecret(encoded, secret string) (string, error) {
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return "", err
	}
	key := encryptionKeyBytes(secret)
	block, err := aes.NewCipher(key[:])
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	nonceSize := gcm.NonceSize()
	if len(raw) < nonceSize {
		return "", errors.New("密文长度不对")
	}
	nonce, ciphertext := raw[:nonceSize], raw[nonceSize:]
	plain, err := gcm.Open(nil, nonce, ciphertext, nil)
	if err != nil {
		return "", err
	}
	return string(plain), nil
}
