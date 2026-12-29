# 更新日志

## v1.3.1（2026-12-29）— 修复登录窗口无法弹出与菜单状态

### 修复与改进
- 修复点击菜单栏「登录简光账号…」、Dock 菜单及设置页「登录简光账号」按钮无反应的问题：显式定义无参 `LoginWindowController()` 构造器，避免 Swift 重载解析命中父类 `NSWindowController.init()` 导致 `window == nil`。
- 实现 `NSMenuItemValidation`，确保未登录时菜单栏「立即云同步」正确置灰。
- 修复 `LoginView.onAppear` 重复触发两次微信二维码拉取的问题，并由 `LoginWindowController` 在 `windowWillClose` / `deinit` 中统一停止扫码轮询定时器。
- 新增 `LoginWindowController()` / `LoginWindowController(bindWay:)` 非空窗口回归单元测试。

## v1.3.0（2026-12-29）— 接入简光统一账号登录与跨设备云同步

### 新增与改进
- 接入与 **简光导航网站（`lumofyi.com`）完全同一套统一账号体系**（`https://app.lumofyi.com/api/v1/account/*`）：支持 **微信服务号扫码关注登录**、**手机号 6 位验证码登录**、**邮箱 6 位验证码登录** 及多方式绑定合并。
- 新增 **便签、项目与完成历史云端双向同步**（`GET / PUT /api/v1/account/notes`）：
  - 基于服务端 `revision` CAS 乐观锁防止多设备互相覆盖；
  - 冲突时自动拉取最新云端快照执行 `NoteSyncMerger` 无损合并（按 `updatedAt` 选主版本、清单事项取并集、首次登录自动跳过新设备空占位便签、保留本机窗口坐标防止跨分辨率跳动）；
  - 编辑防抖 1.8 秒自动推送、每 45 秒与回到前台自动拉取同步。
- 设置页新增「简光账号与云同步」区块，菜单栏与 Dock 右键菜单新增账号入口与「立即云同步」；登录完全可选，退出登录后本机便签完整保留。
- 新增手机号归一化、邮箱校验、CoreImage 高清二维码生成与双端冲突合并单元测试。

## v1.2.5（2026-12-28）— 修复便签顶部超出屏幕与多屏防越界

### 修复与改进
- 彻底修复不等高双屏拖动、窗口高度自适应或分辨率变化后，便签顶边超出主屏顶部/菜单栏上方导致顶部内容与拖拽栏不可见、无法拖回的问题。
- 新增 `NoteWindowLayout` 屏幕可见区边界约束：启动恢复、实时拖拽（支持跨屏水平自由移动并按鼠标所在屏严格保护垂直顶边）、松手落位、调整尺寸、高度自适应及外接屏插拔全链路防越界，并在顶边越界修复时保留 `16pt` 菜单栏呼吸边距。
- 固定顶栏高度为 `26pt`（移除悬停时 `10pt ↔ 28pt` 跳动与动画误差），拖拽手感更稳且不触发无谓重排。
- 在「创建」菜单与 Dock 右键菜单新增 **「归位所有便签」** 快捷入口，随时一键收回全部便签到主屏可见区。
- 补充 6 项窗口屏幕边界约束与不等高双屏防越界单元测试。

## v1.2.4（2026-12-28）— 通过 Apple 官方公证

### 新增与改进
- 官方发行版 **`.app` 与 `.dmg` 均已通过 Apple Notary 官方公证并装订票据（staple）**，其他 Mac 下载后可直接双击打开，无需手动绕过 Gatekeeper。
- `release.sh` 支持自动探测本机钥匙串公证凭据（`lumo-notary`，可通过 `LUMO_NOTARY_PROFILE` 覆盖、`LUMO_SKIP_NOTARY=1` 跳过；CI 环境自动跳过），公证未通过时自动输出 `notarytool log` 错误日志。
- 同步更新 DMG 内安装说明与中英文 README 的首次打开指引。

## v1.2.3（2026-12-28）— 玻璃视觉与排版精修

### 样式与体验修复
- 根治 macOS 26/27 下透明圆角便签外圈的 **1px 纯黑硬框** 与双层假描边：关闭 `NoteWindow` 系统阴影（`hasShadow = false`），配合 `NSGlassEffectView` `.darkAqua` 柔和暗 Tint 与克制的 `0.5pt` 内高光细线。
- 移除整块内容区 `.compositingGroup().shadow(...)` 导致的文字/图标黑晕重影，仅对主文字保留极轻柔的自然微投影，恢复字体与勾选圆圈的锐利清晰度。
- 重构三列严格垂直对齐的排版网格：统一左右 `16pt` 对称留白、收紧垂直行距、居中对齐勾选圆圈与正文、`12pt` 拖动手柄与分组箭头同宽、`16pt` 项目色点与勾选圆圈同列，并统一右侧悬停操作图标尺寸为 `18×18`。
- 优化项目色点在彩色壁纸上的辨识度（`0.5pt` 高光描边 + 微阴影）、悬停行柔和高亮反馈，以及底部「已完成」折叠栏分隔线与展开态可点击收起问题。

## v1.2.2（2026-12-28）— 启用 Apple Developer ID 正式签名

### 新增与改进
- 官方发行包启用 **Apple Developer ID 正式签名**、**Hardened Runtime（强化运行时）** 与 **Apple 可信时间戳**，DMG 同步签名校验。
- `SelfUpdater` 增加 **TeamIdentifier 一致性校验**：当当前运行应用具备正式开发者签名时，自动拒绝 TeamID 不匹配的更新包。
- `build.sh` 与 `release.sh` 支持自动检测本机钥匙串有效 `Developer ID Application:` 证书（无证书或 CI 自动降级为 ad-hoc `-` 签名），并预置 `LUMO_NOTARY_PROFILE` 可选 Apple 公证与装订钩子。

## v1.2.1（2026-12-27）— 接入自有服务器自动更新

### 新增与改进
- 自动更新主源接入 **简光自有服务器（`https://app.lumofyi.com/api/v1/release/notes/update.json`）**，国内高速直连；`https://github.com/lumofyi/lumo-notes/releases/latest/download/latest.json` 作为自动容灾备用源。
- 后台静默下载支持实时进度条百分比显示（`URLSessionDownloadDelegate`）、已校验更新包缓存复用与升级后首次启动提示。
- 菜单栏「简光.便签」新增「检查更新…」快捷入口；设置页新增「自动检查并后台预下载更新」开关，定时检查周期优化为每 12 小时一次。
- `publish_update.sh` 升级为对接简光统一发版后台（`product=notes`）的增量安全发布脚本（支持 `--dry-run`、`--publish`、`--force` 与回读校验）。

## v1.2.0（2026-12-27）— 正式开源版 · 简光出品

### 新增与改进
- 全面更名为 **简光.便签（Lumo Notes）**，打包为 **Universal 通用二进制（Apple Silicon `arm64` + Intel `x86_64`）**，Bundle ID 升级为 `com.lumofyi.lumo-notes` 并自动迁移旧版偏好设置。
- 加入完整「简光 · lumofyi.com 出品」品牌标识（关于页、引导页、设置页页脚、菜单栏与双语 README）。
- **开源零后端依赖**：AI 周报改为 API Key 仅存本机 macOS Keychain，通过 HTTPS 直连 DeepSeek 或任意 OpenAI 兼容接口（支持自定义端点与模型）。
- **升级自动更新器**：默认接入 GitHub Releases 多平台 `latest.json`（兼容旧版 `update.json`），强制 HTTPS、SHA-256 与签名一致性校验，并自动探测 `.app` 名称。
- **工程化与测试**：新增 `Tests/run.sh` 客户端自动化测试、扩充 Go 后端单元测试、配置 GitHub Actions CI/CD、MIT 协议、CONTRIBUTING、SECURITY 与 Homebrew Cask。

### 修复
- 补充 `Combine` 显式导入，实现 `swiftc -typecheck -warnings-as-errors` 零警告。
- 修复 `RefreshingGlassContainer` 在 macOS 13–25 上无谓每 2.5 秒重建视图的 CPU 消耗问题，并添加 `#if compiler(>=6.2)` 兼容 macOS 15 SDK 编译。
- 修复「项目管理」修改/排序/删除后便签窗口不实时刷新的 Bug（补充 `@ObservedObject` 与 `.projectDidDelete` 广播）。
- 修复孤立 `projectId` 导致事项在清单和文本中隐身丢失的 Bug（统一兜底归入未分配项目）。
- 修复空行退格监听器在多窗口/设置窗下跨窗口误删事项的 Bug。
- 修复 `SettingsUI` 中 iCloud 切换错误提示串位到「应用更新」区的问题，改用先落盘再原子写入的安全搬迁策略。
- 修复 `HistoryUI` 顶部周报区域未监听 `HistoryStore` 变化及未配置 Key 时启动即报红字的问题。
- 修复 `SelfUpdater` shell 脚本路径未转义的注入隐患，改为 POSIX 单引号安全转义。
- 优化首次启动体验：将事项标签偏好合并入统一引导页，移除强弹私服登录窗；删除非空便签前新增二次确认。
- Go 后端增加 1 MB JSON 请求体上限保护并完成仓库脱敏清理。

## v1.1.0
- 上线应用内静默自动更新（后台下载、SHA-256 校验、签名校验、重启安装）。
- 新增纸张纹理皮肤、自定义背景图与跟随系统深浅色自动切换。

## v1.0.0
- 首个版本发布：桌面壁纸层玻璃便签、勾选清单、分组/项目、优先级、拖拽排序、系统提醒事项同步、iCloud 同步与历史记录周报。
