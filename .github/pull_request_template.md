## 变更说明
请简要描述本次 PR 解决的问题或新增的功能。

## 自检清单
- [ ] `swiftc -typecheck -warnings-as-errors -swift-version 5 Sources/*.swift` 通过
- [ ] `bash Tests/run.sh` 通过
- [ ] 如修改 `server/`，`go vet ./... && go test -race ./...` 通过
- [ ] 未提交 `.env`、API Key、个人便签数据或构建产物
