# 简光.便签（Lumo Notes）— 可选后端服务

> **客户端本身完全独立可用，不依赖此后端。**  
> AI 周报默认由客户端通过本机钥匙串直连 OpenAI 兼容接口（如 DeepSeek），数据同步默认走 iCloud 云盘。  
> 仅当你想自建手机验证码登录或服务端代管 DeepSeek Key 时，才需要部署本服务。

## 技术栈

Go + SQLite（纯 Go `modernc.org/sqlite`，零 CGO）+ Docker / Caddy。

## 本地运行（开发模式）

```bash
cd server
cp .env.example .env
go run .
```

未配置阿里云短信密钥时自动进入开发模式：验证码会打印在日志里，并随接口响应的 `dev_code` 字段返回，便于本地测试。

## 测试

```bash
go vet ./...
go test -race -v ./...
```

## 接口一览

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| `GET` | `/healthz` | 健康检查 |
| `POST` | `/auth/phone/code` | 请求手机验证码（60 秒限流） |
| `POST` | `/auth/phone/verify` | 校验验证码并签发 session token（5 次试错上限） |
| `GET` | `/me/deepseek-key` | 查询设备是否已配置 Key（需 `X-Device-Id`） |
| `PUT` | `/me/deepseek-key` | AES-256-GCM 加密保存 Key（需 `X-Device-Id`） |
| `DELETE` | `/me/deepseek-key` | 清除已保存 Key（需 `X-Device-Id`） |
| `POST` | `/ai/weekly-report` | 使用已保存 Key 调用 DeepSeek 生成周报 |
| `GET` | `/dl/` | 静态下载与更新清单目录 |

## Docker 部署

```bash
cp deploy/env.example .env
# 填入 SECRET_ENCRYPTION_KEY 与可选的阿里云短信密钥
docker compose -f docker-compose.prod.yml up -d --build
```
