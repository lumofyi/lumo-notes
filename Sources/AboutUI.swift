import AppKit
import SwiftUI

// MARK: - 便签介绍

struct AboutView: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    }

    var body: some View {
        VStack(spacing: 14) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .cornerRadius(16)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            } else {
                Image(systemName: "note.text")
                    .font(.system(size: 44))
                    .foregroundColor(.secondary)
            }

            VStack(spacing: 4) {
                Text("简光.便签")
                    .font(.title2).bold()
                Text("Lumo Notes · v\(version)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text("桌面玻璃便签 × 待办清单融合工具：固定在桌面壁纸层，不遮挡其他窗口。支持项目分组、优先级、拖拽排序、系统提醒事项同步、iCloud 云盘同步与本机直连 AI 周报。")
                .font(.system(size: 12.5))
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .frame(maxWidth: 320)

            HStack(spacing: 10) {
                Button {
                    if let url = URL(string: "https://lumofyi.com") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                        Text("简光 · lumofyi.com 出品")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(red: 0.694, green: 0.212, blue: 0.129).opacity(0.12)))
                    .foregroundColor(Color(red: 0.694, green: 0.212, blue: 0.129))
                }
                .buttonStyle(.plain)
                .help("访问简光导航（https://lumofyi.com）")

                Button {
                    if let url = URL(string: "https://github.com/lumofyi/lumo-notes") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 10))
                        Text("GitHub 开源 · MIT")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .foregroundColor(.primary)
                }
                .buttonStyle(.plain)
                .help("打开开源仓库 https://github.com/lumofyi/lumo-notes")
            }
            .padding(.top, 4)
        }
        .padding(26)
        .frame(width: 400, height: 320)
    }
}

final class AboutWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "关于简光.便签"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AboutView())
        self.init(window: window)
    }
}

// MARK: - 更新日志

private let changelogText = """
1.3.1（修复登录窗口无法弹出与菜单状态）
• 修复点击菜单栏「登录简光账号…」及设置页登录按钮无反应的问题（显式提供无参 LoginWindowController() 构造器，避免误命中父类空 window 初始化）
• 修复未登录时菜单栏「立即云同步」未正确置灰的问题（实现 NSMenuItemValidation）
• 优化微信扫码二维码加载：避免首次打开重复拉取两次二维码，并在关闭窗口时可靠停止轮询定时器

1.3.0（简光统一账号登录与跨设备云同步）
• 接入与简光导航网站（lumofyi.com）完全同一套账号体系：微信服务号扫码关注登录、手机号 6 位验证码登录、邮箱 6 位验证码登录及账号绑定合并
• 新增便签、项目与完成历史云端双向同步（独立存储 + CAS 乐观锁防覆盖 + 冲突无损合并 + 本机窗口坐标隔离），可与 iCloud 云盘同时开启
• 设置页顶部、菜单栏与 Dock 右键菜单新增账号管理与「立即同步」快捷入口；退出登录后完整保留本机便签

1.2.5（修复便签顶部超出屏幕与多屏防越界）
• 修复不等高双屏拖动、高度自适应或分辨率切换后便签顶边超出屏幕上方、顶部内容与拖拽栏消失的严重问题
• 新增屏幕可见区约束（启动恢复、拖拽、松手落位、高度自适应与外接屏插拔全程防越界），跨屏拖动平滑不卡接缝
• 固定 26pt 稳态顶栏消除悬停高度跳动抖动，并在「创建」菜单与 Dock 右键菜单新增「归位所有便签」快捷入口

1.2.4（Apple 官方公证）
• 官方发行版 .app 与 .dmg 均通过 Apple Notary 公证并完成票据装订（staple），首次下载直接双击即可打开，免除 Gatekeeper 拦截弹窗
• release.sh 自动探测本机钥匙串公证凭据，并在公证失败时自动拉取详细诊断日志（CI 或 LUMO_SKIP_NOTARY=1 自动跳过）

1.2.3（玻璃视觉与排版精修）
• 根治 macOS 26/27 透明圆角便签外圈 1px 纯黑硬框（关闭窗口系统黑边阴影，改用 0.5pt 柔和内高光细线）
• 移除全局文字黑晕重影，改用极轻柔微投影，恢复文字与勾选圆圈的锐利清晰度
• 重构三列垂直对齐排版网格（12pt 箭头/拖动手柄槽位、16pt 项目色点/勾选圆圈槽位、左右对称 16pt 留白）
• 优化项目色点描边对比度、悬停行微亮高亮与底部「已完成」折叠栏分隔及点击交互

1.2.2（正式开发者签名）
• 启用 Apple Developer ID 正式签名、Hardened Runtime（强化运行时）与苹果可信时间戳
• 自动更新增加开发者签名 TeamIdentifier 一致性校验，防止跨签名降级或篡改替换
• 构建脚本自动检测本机 Developer ID 证书并预置可选 Apple 公证流程（LUMO_NOTARY_PROFILE）

1.2.1（自有服务器自动更新）
• 自动更新默认接入简光自有服务器（app.lumofyi.com），国内高速直连；GitHub Releases 作为容灾备用源
• 支持后台预下载实时百分比进度条、已校验更新包缓存复用与升级后首次启动提示
• 菜单栏新增「检查更新…」快捷入口，设置页新增「自动检查并后台预下载更新」开关

1.2.0（正式开源版 · 简光出品）
• 全面更名为「简光.便签」（Lumo Notes），采用 Apple Silicon + Intel 通用二进制
• 开源零依赖：AI 周报改为本机钥匙串存储 API Key，HTTPS 直连 DeepSeek / 任意 OpenAI 兼容接口
• 升级自动更新：接入 GitHub Releases 多平台 latest.json，强制 HTTPS + SHA-256 + POSIX 路径安全转义
• 修复项目管理改动后便签不实时刷新、孤立项目导致事项隐藏、跨窗口退格误删等问题
• 优化首次启动体验（统一引导窗口，移除强弹登录窗），删除非空便签前增加二次确认
• 修复 iCloud 切换时错误提示串位，改用原子写入安全迁移并平滑兼容旧版数据目录
• 补齐客户端与 Go 后端自动化单元测试、CI/CD 工作流与 MIT 开源文档

1.1.0
• 上线后台静默自动更新（下载、SHA-256 校验、签名校验、重启并安装）
• 新增纸张纹理皮肤、自定义背景图与「跟随系统深浅色」切换

1.0.0
• 桌面贴纸便签，固定壁纸层，不遮挡其他窗口
• 勾选清单、项目分组、拖拽排序、优先级（P0/P1/P2）、备注与链接跳转
• 截止日期同步系统提醒事项，统一下午 5 点提醒
• iCloud 自动同步，历史记录按周汇总，一键复制周报提示词
"""

struct ChangelogView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("更新日志")
                .font(.headline)
            ScrollView {
                Text(changelogText)
                    .font(.system(size: 12.5))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 420, height: 360)
    }
}

final class ChangelogWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "更新日志"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChangelogView())
        self.init(window: window)
    }
}
