# 参与贡献

感谢你关注并参与 **简光.便签（Lumo Notes）**！

## 开发与提交流程

1. Fork 本仓库并从 `main` 创建分支（`feat/xxx` 或 `fix/xxx`）。
2. 客户端改动请在提交前通过严格编译检查与单元测试：
   ```bash
   swiftc -typecheck -warnings-as-errors -swift-version 5 Sources/*.swift
   bash Tests/run.sh
   ```
3. 如涉及 `server/` 改动，请通过：
   ```bash
   cd server && go vet ./... && go test -race -v ./...
   ```
4. 请勿提交 `.env`、真实 API Key、个人便签数据文件（`notes.json` / `projects.json` / `history.json`）、数据库文件或 `build/` 产物。

## 报告问题

请通过 GitHub Issues 提交，并附上 macOS 版本、应用版本与复现步骤。
