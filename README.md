<div align="center">
  <a href="https://lumofyi.com">
    <img src="./assets/lumo-brand.png" width="76" alt="简光导航 Lumo Logo" style="border-radius: 16px;" />
  </a>

  # 简光.便签（Lumo Notes）

  **简体中文** · [English](./README.en.md)

  **由 [简光导航 · lumofyi.com](https://lumofyi.com) 出品**

  固定在桌面壁纸层的 macOS **玻璃便签 × 待办清单 × 本机直连 AI 周报** 融合工具（Apple Silicon & Intel 通用二进制）

  [![Website](https://img.shields.io/badge/简光导航-lumofyi.com-B13621?style=flat-square)](https://lumofyi.com)
  [![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](./LICENSE)
  [![macOS](https://img.shields.io/badge/macOS-13%2B%20(Universal)-black?style=flat-square)](#立即下载)
  [![CI](https://img.shields.io/github/actions/workflow/status/lumofyi/lumo-notes/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/lumofyi/lumo-notes/actions)

  ### 立即下载（开箱即用 · 零依赖）

  | 平台 | 一键下载 | 说明 |
  | --- | --- | --- |
  | **macOS（Apple Silicon + Intel 通用）** | [下载 简光.便签 DMG](https://github.com/lumofyi/lumo-notes/releases/download/v1.3.1/Lumo-Notes-1.3.1-macOS-universal.dmg) | 拖入「应用程序」即可使用，同时支持 M1–M5 与 Intel Mac |
  | **ZIP 更新包** | [查看最新 Release](https://github.com/lumofyi/lumo-notes/releases/latest) | 供应用内静默更新与手动解压使用 |

  > **Homebrew Cask**：仓库已提供 [packaging/homebrew/lumo-notes.rb](./packaging/homebrew/lumo-notes.rb)。

  [查看所有版本与更新日志 →](https://github.com/lumofyi/lumo-notes/releases)
</div>

---

## 关于简光导航（Lumo）

> **[简光导航（lumofyi.com）](https://lumofyi.com)** 是一个专注、简洁、好用的 AI 工具与效率资源导航站。  
> 收录精选 AI 产品、场景化工作流、最新行业动态与实用小工具，帮你少折腾、多产出。  
> **简光.便签（Lumo Notes）** 是简光导航出品的开源桌面效率工具，欢迎访问 [lumofyi.com](https://lumofyi.com) 发现更多好工具！

---

## 核心特性

- **固定桌面壁纸层，永不遮挡工作窗口**：窗口层级设为 `normalWindow - 1`，打开任何应用都会自动盖在下面；支持多空间常驻（`.canJoinAllSpaces`），回到桌面即可一眼看到。
- **macOS 原生玻璃 & 纸张纹理皮肤**：
  - macOS 26+ 支持原生 `NSGlassEffectView` Liquid Glass 通透效果（macOS 13–25 自动优雅降级为 `NSVisualEffectView` `.hudWindow` 材质）。
  - 内置「经典玻璃 / 米白纸 / 牛皮纸 / 深色 / 薄荷纸 / 跟随系统深浅色」与自定义背景图片。
- **文本 ↔ 清单无损互转**：一键切换纯文本和勾选清单模式，`【项目名】` 自动识别归组，切回时保留原事项 ID、完成状态、优先级、截止日期与系统提醒。
- **完整待办管理体验**：
  - 跨便签全局「项目管理」（新增、改名、改色、拖拽排序、归档保留历史）。
  - 优先级着色（`P0 紧急` / `P1 重要` / `P2 普通`）、独立备注、自动识别并打开链接、行间拖拽排序、空行退格删行。
  - 删除非空便签前自动弹出二次确认，防止误删。
- **截止日期同步 macOS 提醒事项**：按「本周 / 下周」快捷选择或自定义时间，自动写入 Apple Reminders 并到点提醒（默认 17:00）。
- **历史记录与本机直连 AI 周报（零第三方中转）**：
  - 勾选完成的事项自动按周汇总，可一键「复制周报提示词」。
  - 配置自己的 API Key（**仅保存在本机 macOS 钥匙串**）即可通过 HTTPS 直连 DeepSeek 或任意 OpenAI 兼容接口生成周报，完全不经由作者服务器。
- **简光统一账号云同步 + 本地优先 + iCloud**：
  - 支持可选登录简光导航网站（`lumofyi.com`）同一套账号（微信服务号扫码 / 手机验证码 / 邮箱验证码），跨设备自动双向同步便签、项目与完成历史（CAS 乐观锁防覆盖 + 冲突无损合并 + 本机窗口坐标隔离）。
  - 依然支持默认 iCloud Drive 自动同步与纯本机离线使用，退出登录后本机便签完整保留。
- **安全自动更新**：主更新源直连简光自有服务器（`https://app.lumofyi.com/api/v1/release/notes/update.json`，国内高速），并配置 GitHub Releases `latest.json` 作为自动容灾备用源；支持后台预下载实时百分比进度条、强制 HTTPS、SHA-256 与签名完整性校验、POSIX 路径安全转义及一键「重启并安装」。

---

## 首次打开提示

官方发行版已通过 **Apple Developer ID 正式签名与 Apple 官方公证**，拖入「应用程序」后可直接双击打开。

若你使用的是自行源码编译或 CI 产出的 ad-hoc 签名版本，首次打开系统可能提示「无法验证开发者」，任选一种方式放行一次即可：

- 方式一：右键「简光.便签.app」→ 打开 → 在弹窗中再点「打开」。
- 方式二：双击后打开「系统设置 → 隐私与安全性」拉到底部点击「仍要打开」。
- 方式三（终端）：`xattr -cr "/Applications/简光.便签.app"`

---

## 从源码构建与测试

要求：macOS 13+，Xcode 或 Xcode Command Line Tools（推荐 macOS 26+ SDK 以启用原生 Liquid Glass）。

```bash
# 运行严格类型检查
swiftc -typecheck -warnings-as-errors -swift-version 5 Sources/*.swift

# 运行客户端单元测试
bash Tests/run.sh

# 构建 Universal 通用二进制 app（build/简光.便签.app）
./build.sh
# 或仅编译 Apple Silicon 开发包
BUILD_ARCH=arm64 ./build.sh

# 打包 DMG 与 ZIP（build/简光.便签-<版本>.dmg）
./release.sh
```

### 可选：自托管 Go 后端

客户端完全独立运行，**不依赖后端**。`server/` 目录提供可选的 Go + SQLite 后端（手机验证码登录与更新静态分发）：

```bash
cd server
go vet ./...
go test -race -v ./...
```

---

## 隐私与安全说明

- **本地优先**：便签数据仅保存在你的本机（`~/Library/Application Support/LumoNotes/`）或你的个人 iCloud Drive（`iCloud Drive/简光便签/`）。老版本数据目录会自动平滑兼容读取。
- **API Key 安全**：AI 周报的 API Key 仅保存在本机 macOS Keychain，客户端直接通过 HTTPS 请求你配置的接口地址，绝不上传给作者或任何中转服务。
- **更新安全**：自动更新强制校验 HTTPS 与 64 位 SHA-256 哈希值及签名完整性。

---

## 链接与参与

- **官方网站 / AI 工具导航**：[https://lumofyi.com](https://lumofyi.com)（简光导航 · Lumo）
- **问题反馈与建议**：[GitHub Issues](https://github.com/lumofyi/lumo-notes/issues)
- **更新日志**：[CHANGELOG.md](./CHANGELOG.md)
- **贡献指南**：[CONTRIBUTING.md](./CONTRIBUTING.md)
- **安全策略**：[SECURITY.md](./SECURITY.md)
- **开源协议**：[MIT License](./LICENSE)

如果这个小工具对你有帮助，欢迎点一个 ⭐ Star，并访问 **[简光导航（lumofyi.com）](https://lumofyi.com)** 发现更多效率工具！
