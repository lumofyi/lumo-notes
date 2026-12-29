import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 首次启动:事项标签选择(嵌在 NSAlert 的 accessoryView 里)

struct BadgePrefsPromptView: View {
    @ObservedObject private var badgePrefs = RowBadgePrefs.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("显示项目标签", isOn: $badgePrefs.showProjectTag)
            Toggle("显示截止时间", isOn: $badgePrefs.showDueDate)
            Toggle("显示优先级旗标", isOn: $badgePrefs.showPriority)
        }
        .toggleStyle(.checkbox)
    }
}

// MARK: - 设置:iCloud 同步开关 / 皮肤 / 检查更新

struct SettingsView: View {
    @State private var icloudEnabled = AppFiles.isICloudEnabled
    @State private var autoDownload = AppUpdateChecker.autoDownloadEnabled
    @State private var syncMessage: String?
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var cloudSync = CloudSyncManager.shared
    @ObservedObject private var skin = AppSkinStore.shared
    @ObservedObject private var badgePrefs = RowBadgePrefs.shared
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var updater = SelfUpdater.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                accountSyncSection
                Divider()
                syncSection
                Divider()
                skinSection
                Divider()
                badgeSection
                Divider()
                updateSection
                Divider()
                brandFooter
            }
            .padding(20)
        }
        .frame(width: 420, height: 620)
    }

    // MARK: 简光账号与云同步

    private var accountSyncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("简光账号与云同步").font(.system(size: 14, weight: .semibold))
            if auth.isLoggedIn {
                HStack(spacing: 8) {
                    Image(systemName: cloudSync.isSyncing ? "arrow.triangle.2.circlepath" : (cloudSync.errorMessage == nil ? "person.crop.circle.badge.checkmark" : "exclamationmark.icloud.fill"))
                        .foregroundColor(cloudSync.errorMessage == nil ? .accentColor : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(auth.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(cloudSync.isSyncing ? "正在同步…" : (cloudSync.statusText.isEmpty ? "已登录，自动同步中" : cloudSync.statusText))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("立即同步") {
                        CloudSyncManager.shared.syncNow(reason: .manual)
                    }
                    .controlSize(.small)
                    .disabled(cloudSync.isSyncing)
                    Button("账号管理") {
                        NotificationCenter.default.post(name: .openAccountLoginWindow, object: nil)
                    }
                    .controlSize(.small)
                }
                if let err = cloudSync.errorMessage {
                    Text(err).font(.system(size: 11)).foregroundColor(.red)
                }
            } else {
                Text("使用与简光导航网站（lumofyi.com）相同的账号登录（微信扫码 / 手机 / 邮箱），跨设备自动同步便签、项目与完成历史。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                HStack {
                    Button("登录简光账号") {
                        NotificationCenter.default.post(name: .openAccountLoginWindow, object: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    // MARK: iCloud 同步

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("iCloud 同步").font(.system(size: 14, weight: .semibold))
            Toggle("开启 iCloud 同步", isOn: $icloudEnabled)
                .toggleStyle(.switch)
                .onChange(of: icloudEnabled) { newValue in
                    syncMessage = nil
                    if newValue && !AppFiles.cloudDocsAvailable {
                        syncMessage = "这台电脑没有开启 iCloud 云盘，请先在「系统设置 → Apple 账户 → iCloud」开启后再试"
                        icloudEnabled = false
                        return
                    }
                    if !AppFiles.setICloudEnabled(newValue) {
                        syncMessage = "迁移数据文件失败，已保持原存储位置不变"
                        icloudEnabled = AppFiles.isICloudEnabled
                    } else {
                        NoteStore.shared.load()
                        ProjectStore.shared.load()
                        HistoryStore.shared.load()
                    }
                }
            HStack {
                Text(icloudEnabled
                     ? "当前位置：\(AppFiles.displayPathDescription)（跨设备自动同步）"
                     : "当前位置：\(AppFiles.displayPathDescription)（仅本机存储）")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                Button("打开目录") {
                    NSWorkspace.shared.open(AppFiles.dir)
                }
                .font(.system(size: 11))
                .controlSize(.small)
            }
            Text("本地文件位置（可与简光账号云同步同时开启）")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary.opacity(0.85))
            if let syncMessage {
                Text(syncMessage)
                    .font(.system(size: 11))
                    .foregroundColor(.red)
            }
        }
    }

    // MARK: 皮肤

    private var skinSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("皮肤").font(.system(size: 14, weight: .semibold))

            // "跟随系统"不是一张固定皮肤(它是浅色用米白纸、深色自动变深色纸的开关),
            // 混在色卡网格里跟别的固定皮肤并排容易让人以为它也是一张图;单独拎出来做成开关更清楚
            Toggle("跟随系统深浅色自动切换", isOn: Binding(
                get: { skin.preset == .auto },
                set: { skin.preset = $0 ? .auto : .classic }
            ))
            .toggleStyle(.switch)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(SkinPreset.allCases.filter { $0 != .custom && $0 != .auto }) { preset in
                    skinSwatch(preset)
                }
                customSwatch
            }
            if skin.preset == .custom, skin.customImagePath == nil {
                Text("还没选图片,点上面的「自定义」选一张")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func skinSwatch(_ preset: SkinPreset) -> some View {
        Button(action: { skin.preset = preset }) {
            VStack(spacing: 6) {
                ZStack {
                    if let tone = preset.paperTone(dark: colorScheme == .dark) {
                        Image(nsImage: PaperTexture.image(for: tone))
                            .resizable(resizingMode: .tile)
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08))
                    }
                }
                .frame(height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(skin.preset == preset ? Color.accentColor : Color.clear, lineWidth: 2)
                )
                Text(preset.label).font(.system(size: 11)).foregroundColor(.primary)
            }
        }
        .buttonStyle(.plain)
    }

    private var customSwatch: some View {
        Button(action: pickCustomImage) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.06))
                    if let path = skin.customImagePath, let nsImage = NSImage(contentsOfFile: path) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Image(systemName: "photo.badge.plus")
                            .foregroundColor(.secondary)
                    }
                }
                .frame(height: 48)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(skin.preset == .custom ? Color.accentColor : Color.clear, lineWidth: 2)
                )
                Text(SkinPreset.custom.label).font(.system(size: 11)).foregroundColor(.primary)
            }
        }
        .buttonStyle(.plain)
    }

    private func pickCustomImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            skin.setCustomImage(from: url)
        }
    }

    // MARK: 事项标签显示

    private var badgeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("事项标签").font(.system(size: 14, weight: .semibold))
            Text("项目 / 截止时间 / 优先级挤在一起容易显乱,默认都关着,按需打开")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Toggle("显示项目标签", isOn: $badgePrefs.showProjectTag)
                .toggleStyle(.switch)
            Toggle("显示截止时间", isOn: $badgePrefs.showDueDate)
                .toggleStyle(.switch)
            Toggle("显示优先级旗标", isOn: $badgePrefs.showPriority)
                .toggleStyle(.switch)
        }
    }

    // MARK: 检查更新

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("应用更新").font(.system(size: 14, weight: .semibold))
            Text("当前版本 v\(AppUpdateChecker.currentVersion)")
                .font(.system(size: 12))
                .foregroundColor(.secondary)

            Toggle("自动检查并后台预下载更新", isOn: $autoDownload)
                .toggleStyle(.switch)
                .font(.system(size: 12))
                .onChange(of: autoDownload) { newValue in
                    AppUpdateChecker.autoDownloadEnabled = newValue
                }

            switch updater.state {
            case .idle:
                HStack(spacing: 10) {
                    Button("检查更新") { updater.checkAndHandle(manual: true) }
                        .disabled(updater.isChecking)
                    if let msg = updater.statusMessage {
                        Text(msg).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                }
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检查更新…").font(.system(size: 11)).foregroundColor(.secondary)
                }
            case .downloading(let fraction):
                HStack(spacing: 8) {
                    if fraction > 0 {
                        ProgressView(value: fraction).frame(width: 140)
                        Text("下载中…\(Int(fraction * 100))%").font(.system(size: 11)).foregroundColor(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text("正在连接下载…").font(.system(size: 11)).foregroundColor(.secondary)
                    }
                }
            case .ready(let version):
                HStack(spacing: 10) {
                    Button("重启并安装 v\(version)") { updater.installAndRelaunch() }
                        .buttonStyle(.borderedProminent)
                    Text("已下载好，随时可以安装").font(.system(size: 11)).foregroundColor(.green)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Button("重新检查更新") { updater.checkAndHandle(manual: true) }
                    Text(message).font(.system(size: 11)).foregroundColor(.red)
                }
            }

            if let last = AppUpdateChecker.lastCheckedAt {
                Text("上次检查：\(DateHelper.fullText(last))")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.8))
            }
            Text("更新源：简光自有服务器（app.lumofyi.com）· 自动容灾备用，强制 HTTPS + SHA-256 与签名校验。")
                .font(.system(size: 10))
                .foregroundColor(.secondary.opacity(0.8))
        }
    }

    // MARK: 品牌页脚

    private var brandFooter: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9))
            Text("本地优先 ·")
                .font(.system(size: 10))
            Button {
                if let url = URL(string: "https://lumofyi.com") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 2.5) {
                    Text("简光")
                        .foregroundColor(.secondary)
                    Text("lumofyi.com")
                        .foregroundColor(Color(red: 0.694, green: 0.212, blue: 0.129))
                    Text("出品")
                        .foregroundColor(.secondary)
                }
                .font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("访问简光导航（https://lumofyi.com）")
            Text("·")
                .font(.system(size: 10))
            Button("GitHub 开源") {
                if let url = URL(string: "https://github.com/lumofyi/lumo-notes") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.accentColor)
            .help("打开开源仓库 https://github.com/lumofyi/lumo-notes")
        }
        .foregroundColor(.secondary.opacity(0.75))
        .frame(maxWidth: .infinity, alignment: .center)
    }


}

extension UpdateManifest: Identifiable {
    var id: String { version }
}

final class SettingsWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView())
        self.init(window: window)
    }
}
