服务端 `/dl/` 目录可用于自托管安装包和 `update.json` 清单。

开源发布默认使用 GitHub Releases 的 `latest.json`（`https://github.com/lumofyi/lumo-notes/releases/latest/download/latest.json`），客户端同时兼容旧版单层 `update.json` 格式：

```json
{
  "version": "1.2.0",
  "notes": "更新说明",
  "downloadURL": "https://notes-api.example.com/dl/Lumo-Notes-1.2.0-macOS-universal.zip",
  "sha256": "<64 位十六进制 SHA-256>"
}
```
