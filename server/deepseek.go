package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"
)

// 服务端自己调 DeepSeek(OpenAI 兼容格式),Key 只在服务器内存里短暂出现一下,
// 不会原样返回给客户端——客户端只拿到生成好的周报文本。

func callDeepSeek(apiURL, apiKey, prompt string) (string, error) {
	body, _ := json.Marshal(map[string]any{
		"model":    "deepseek-chat",
		"messages": []map[string]string{{"role": "user", "content": prompt}},
		"stream":   false,
	})

	req, err := http.NewRequest(http.MethodPost, apiURL, bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+apiKey)

	client := &http.Client{Timeout: 60 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("连接 DeepSeek 失败: %w", err)
	}
	defer resp.Body.Close()

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", err
	}

	var parsed struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
		Error struct {
			Message string `json:"message"`
		} `json:"error"`
	}
	_ = json.Unmarshal(data, &parsed)

	if resp.StatusCode != http.StatusOK {
		if parsed.Error.Message != "" {
			return "", errors.New(parsed.Error.Message)
		}
		return "", fmt.Errorf("DeepSeek 接口返回错误(HTTP %d)", resp.StatusCode)
	}
	if len(parsed.Choices) == 0 {
		return "", errors.New("无法解析 DeepSeek 返回内容")
	}
	return parsed.Choices[0].Message.Content, nil
}
