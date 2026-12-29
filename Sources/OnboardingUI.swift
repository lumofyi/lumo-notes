import AppKit
import SwiftUI

// MARK: - 首次使用教程引导(整合事项标签偏好,不再连环弹窗)

private enum OnboardingKind {
    case info(icon: String, title: String, description: String)
    case badges
}

private let onboardingPages: [OnboardingKind] = [
    .info(icon: "note.text",
          title: "欢迎使用 简光.便签",
          description: "由 简光（lumofyi.com）出品的桌面玻璃便签 × 待办清单工具，固定在桌面壁纸层，不遮挡其他窗口，回到桌面就能看到。"),
    .info(icon: "checklist",
          title: "清单与项目",
          description: "点顶栏清单图标切换为待办清单；支持回车连加、优先级（P0/P1/P2）、截止日期同步系统提醒事项、备注与拖拽排序。"),
    .badges,
    .info(icon: "paintbrush.fill",
          title: "皮肤与同步",
          description: "在「设置」中可切换纸张纹理皮肤或自定义背景图，登录简光账号即可与简光导航站同账号跨设备云同步，也可继续使用 iCloud 云盘同步。"),
    .info(icon: "sparkles",
          title: "本机 AI 周报",
          description: "在「历史记录与周报（⌘Y）」中配置自己的 API Key（仅存本机钥匙串，默认 DeepSeek）即可直连生成周报，也可一键复制提示词。"),
]

struct OnboardingView: View {
    @State private var index = 0
    let onFinish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $index) {
                ForEach(Array(onboardingPages.enumerated()), id: \.offset) { i, page in
                    pageView(page)
                        .padding(28)
                        .tag(i)
                }
            }
            .tabViewStyle(.automatic)
            .frame(height: 300)

            HStack(spacing: 6) {
                ForEach(onboardingPages.indices, id: \.self) { i in
                    Circle()
                        .fill(i == index ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.bottom, 16)

            HStack {
                Button("跳过") { onFinish() }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                Spacer()
                Button(index == onboardingPages.count - 1 ? "开始使用" : "下一步") {
                    if index == onboardingPages.count - 1 {
                        onFinish()
                    } else {
                        withAnimation { index += 1 }
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .frame(width: 440, height: 380)
    }

    @ViewBuilder
    private func pageView(_ page: OnboardingKind) -> some View {
        switch page {
        case .info(let icon, let title, let description):
            VStack(spacing: 16) {
                if icon == "note.text", let appIcon = NSApp.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 68, height: 68)
                        .cornerRadius(15)
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 44))
                        .foregroundColor(.accentColor)
                }
                Text(title)
                    .font(.title2).bold()
                Text(description)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: 350)
                if icon == "note.text" {
                    Text("开源 · 本地优先 · lumofyi.com")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(red: 0.694, green: 0.212, blue: 0.129))
                }
            }
        case .badges:
            VStack(spacing: 14) {
                Image(systemName: "tag.fill")
                    .font(.system(size: 40))
                    .foregroundColor(.accentColor)
                Text("选择要显示的事项标签")
                    .font(.title3).bold()
                Text("为了保持界面清爽，以下标签默认关闭，你可以按需打开（之后随时可在「设置」里修改）。")
                    .font(.system(size: 12.5))
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: 340)
                BadgePrefsPromptView()
                    .padding(.top, 4)
            }
        }
    }
}

final class OnboardingWindowController: NSWindowController {
    convenience init(onFinish: @escaping () -> Void) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "欢迎使用简光.便签"
        window.center()
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.contentView = NSHostingView(rootView: OnboardingView(onFinish: { [weak self] in
            self?.close()
            onFinish()
        }))
    }
}
