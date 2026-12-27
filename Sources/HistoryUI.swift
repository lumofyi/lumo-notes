import AppKit
import SwiftUI

// MARK: - 周报提示词(一键复制,粘贴到任意 AI 平台生成)

enum ReportPrompt {
    static func build(week: WeekGroup) -> String {
        let lines = week.records
            .sorted { $0.completedAt < $1.completedAt }
            .map { "- \(DateHelper.recordText($0.completedAt)) \($0.text.isEmpty ? "(未命名事项)" : $0.text)" }
            .joined(separator: "\n")
        return """
        请根据以下我在 \(week.label) 完成的工作事项(含完成时间),帮我写一份简洁的中文周报:
        1. 按主题/项目归类,合并相似事项
        2. 用要点列出,动词开头
        3. 最后一段用一句话总结本周
        只输出周报正文,不要客套话。

        完成事项:
        \(lines)
        """
    }
}

// MARK: - AI 周报(接入 DeepSeek,顶部可以按周切换;打开窗口第一次会自动生成本周)

struct WeeklyAIReportSection: View {
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var aiConfig = LocalAIConfig.shared
    @State private var selectedWeekIndex = 0
    @State private var reportCache: [Date: String] = [:]
    @State private var generatingWeekId: Date?
    @State private var errorMessage: String?
    @State private var copied = false
    @State private var showKeySettings = false
    @State private var apiKeyInput = ""
    @State private var endpointInput = ""
    @State private var modelInput = ""
    @State private var keySettingsError: String?

    // 最新的排最前面(本周在 index 0),都是曾经有完成记录的周
    private var weeks: [WeekGroup] { WeekGrouper.group(history.records) }
    private var clampedIndex: Int { min(selectedWeekIndex, max(weeks.count - 1, 0)) }
    private var selectedWeek: WeekGroup? { weeks.isEmpty ? nil : weeks[clampedIndex] }
    private var isGenerating: Bool { generatingWeekId != nil && generatingWeekId == selectedWeek?.id }
    private var reportText: String { selectedWeek.flatMap { reportCache[$0.id] } ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [.purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 22, height: 22)
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                }
                Text("AI 周报").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(action: {
                    apiKeyInput = ""
                    endpointInput = aiConfig.endpoint
                    modelInput = aiConfig.model
                    keySettingsError = nil
                    showKeySettings = true
                }) {
                    Image(systemName: "gearshape")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("配置 AI 接口与 API Key（仅存本机钥匙串）")
                .popover(isPresented: $showKeySettings) { apiKeySettingsPopover }
            }

            if weeks.isEmpty {
                Text("还没有完成的事项")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                weekSwitcher

                if isGenerating {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在生成…").font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                } else if !reportText.isEmpty {
                    ScrollView {
                        Text(reportText)
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 180)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
                    .cornerRadius(8)
                    HStack(spacing: 8) {
                        Button(action: { if let w = selectedWeek { generate(w) } }) {
                            Label("重新生成", systemImage: "arrow.clockwise")
                        }
                        Button(action: copyText) {
                            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .tint(copied ? .green : .accentColor)
                        Spacer()
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if !aiConfig.hasAPIKey {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("配置自己的 API Key（仅存本机钥匙串，直连 DeepSeek 或任意 OpenAI 兼容接口）即可一键生成周报；也可直接使用下方「复制周报提示词」。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button(action: {
                            apiKeyInput = ""
                            endpointInput = aiConfig.endpoint
                            modelInput = aiConfig.model
                            keySettingsError = nil
                            showKeySettings = true
                        }) {
                            Label("配置 AI 接口 Key", systemImage: "key.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }
                } else {
                    Button(action: { if let w = selectedWeek { generate(w) } }) {
                        Label("生成该周报告", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
                if let errorMessage {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(errorMessage)
                    }
                    .font(.caption)
                    .foregroundColor(.red)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.06)))
        .padding(12)
        .onAppear {
            // 仅在用户已配置本机 Keychain API Key 时才自动生成本周周报,
            // 未配置时不主动发请求、不报红字错误。
            guard aiConfig.hasAPIKey,
                  let thisWeek = weeks.first, thisWeek.id == selectedWeek?.id,
                  reportCache[thisWeek.id] == nil else { return }
            generate(thisWeek)
        }
    }

    private var weekSwitcher: some View {
        HStack {
            Button(action: { selectedWeekIndex = min(clampedIndex + 1, weeks.count - 1) }) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(clampedIndex >= weeks.count - 1)
            .help("上一周")

            Spacer()
            Text(weeks[clampedIndex].label)
                .font(.system(size: 12, weight: .semibold))
            Spacer()

            Button(action: { selectedWeekIndex = max(clampedIndex - 1, 0) }) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .disabled(clampedIndex <= 0)
            .help("下一周")
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private var apiKeySettingsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("AI 周报接口设置", systemImage: "key.fill")
                .font(.system(size: 13, weight: .semibold))
            Text("API Key 仅保存在本机 macOS 钥匙串中，直接通过 HTTPS 请求你配置的 OpenAI 兼容接口，不经由任何第三方中转服务器。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .frame(width: 280, alignment: .leading)

            Text(aiConfig.hasAPIKey ? "Key 状态：已配置" : "Key 状态：未配置")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(aiConfig.hasAPIKey ? .green : .secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text("API Key").font(.system(size: 10)).foregroundColor(.secondary)
                SecureField("sk-…（留空则仅更新接口/模型）", text: $apiKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("接口地址（OpenAI 兼容）").font(.system(size: 10)).foregroundColor(.secondary)
                TextField(LocalAIConfig.defaultEndpoint, text: $endpointInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 280)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("模型名称").font(.system(size: 10)).foregroundColor(.secondary)
                TextField(LocalAIConfig.defaultModel, text: $modelInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 280)
            }

            if let keySettingsError {
                Text(keySettingsError).font(.system(size: 11)).foregroundColor(.red)
            }

            HStack {
                Button("清除 Key") {
                    aiConfig.clearAPIKey()
                    apiKeyInput = ""
                    keySettingsError = nil
                    showKeySettings = false
                }
                .foregroundColor(.red)
                .disabled(!aiConfig.hasAPIKey)

                Button("恢复默认") {
                    endpointInput = LocalAIConfig.defaultEndpoint
                    modelInput = LocalAIConfig.defaultModel
                }
                .font(.system(size: 11))

                Spacer()

                Button("保存") {
                    let cleanEndpoint = endpointInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let url = URL(string: cleanEndpoint), AppUpdateChecker.isAllowedDownloadURL(url) else {
                        keySettingsError = "接口地址必须是有效的 https:// URL（本地调试可用 localhost）"
                        return
                    }
                    aiConfig.endpoint = cleanEndpoint
                    let cleanModel = modelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    aiConfig.model = cleanModel.isEmpty ? LocalAIConfig.defaultModel : cleanModel

                    let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedKey.isEmpty {
                        guard aiConfig.saveAPIKey(trimmedKey) else {
                            keySettingsError = "保存到本机钥匙串失败，请重试"
                            return
                        }
                    }
                    apiKeyInput = ""
                    keySettingsError = nil
                    errorMessage = nil
                    showKeySettings = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    private func generate(_ week: WeekGroup) {
        errorMessage = nil
        generatingWeekId = week.id
        AIReportClient.generateReport(prompt: ReportPrompt.build(week: week)) { result in
            generatingWeekId = nil
            switch result {
            case .success(let text):
                reportCache[week.id] = text
            case .failure(let err):
                errorMessage = err.message
            }
        }
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportText, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
    }
}

// MARK: - 历史记录 & 周报窗口

struct HistoryView: View {
    @ObservedObject private var history = HistoryStore.shared
    @State private var copiedWeekId: Date?

    private var groups: [WeekGroup] { WeekGrouper.group(history.records) }

    var body: some View {
        VStack(spacing: 0) {
            WeeklyAIReportSection()
            Divider()
            if groups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text("还没有完成记录")
                        .foregroundColor(.secondary)
                    Text("在便签的勾选清单里勾掉事项,就会自动记录在这里")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.records) { record in
                                recordRow(record)
                            }
                        } header: {
                            weekHeader(group)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Image(systemName: "info.circle")
                    .foregroundColor(.secondary)
                Text("「复制周报提示词」会把该周完成事项和提示词一起拷贝,粘贴到任意 AI 对话即可生成周报")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(10)
        }
        .frame(minWidth: 480, minHeight: 440)
    }

    private func weekHeader(_ group: WeekGroup) -> some View {
        HStack(spacing: 6) {
            Text(group.label).font(.system(size: 13, weight: .semibold))
            Text("\(group.records.count)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            Spacer()
            Button(action: { copyPrompt(group) }) {
                Label(copiedWeekId == group.id ? "已复制" : "复制周报提示词",
                      systemImage: copiedWeekId == group.id ? "checkmark" : "doc.on.doc")
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .tint(copiedWeekId == group.id ? .green : .accentColor)
        }
        .padding(.vertical, 2)
    }

    private func copyPrompt(_ group: WeekGroup) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ReportPrompt.build(week: group), forType: .string)
        copiedWeekId = group.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if copiedWeekId == group.id { copiedWeekId = nil }
        }
    }

    private func recordRow(_ record: HistoryRecord) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(Color(red: 0.2, green: 0.65, blue: 0.3))
            VStack(alignment: .leading, spacing: 1) {
                Text(record.text.isEmpty ? "(未命名事项)" : record.text)
                Text(DateHelper.recordText(record.completedAt))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("删除此记录") { history.remove(recordId: record.id) }
        }
    }
}

final class HistoryWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "历史记录与周报"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HistoryView())
        self.init(window: window)
    }
}
