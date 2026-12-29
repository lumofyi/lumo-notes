import AppKit
import Foundation
import SwiftUI

// MARK: - 数据模型

struct ChecklistItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var text: String = ""
    var done: Bool = false
    var isGroup: Bool = false     // 分组标题行(其后的事项归属该分组,直到下一个分组)
    var priority: Int = 2         // 优先级:0=P0(红) 1=P1(橙) 2=P2(普通)
    var due: Date? = nil          // 截止日期
    var reminderId: String? = nil // 对应系统提醒事项的标识,用于更新/删除
    var projectId: UUID? = nil    // 所属项目(跨便签的全局分组),nil = 未分配项目
    var note: String = ""         // 备注:跟事项正文分开存,不参与文本模式的批量匹配

    init() {}
    init(isGroup: Bool) { self.isGroup = isGroup }

    enum CodingKeys: String, CodingKey { case id, text, done, isGroup, priority, due, reminderId, projectId, note }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        isGroup = try c.decodeIfPresent(Bool.self, forKey: .isGroup) ?? false
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 2
        due = try c.decodeIfPresent(Date.self, forKey: .due)
        reminderId = try c.decodeIfPresent(String.self, forKey: .reminderId)
        projectId = try c.decodeIfPresent(UUID.self, forKey: .projectId)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

// MARK: - 项目(跨便签的全局分组,用于管理与筛选待办)

struct Project: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String = ""
    var colorIndex: Int = 0
    /// 归档:从"新建待办时选择项目"的下拉框里隐藏,但项目本身和已关联事项/历史完成记录都保留,
    /// 不等于删除——用户想清理下拉框里的过期项目,又不想丢历史数据时用这个。
    var archived: Bool = false

    init() {}
    init(name: String, colorIndex: Int) {
        self.name = name
        self.colorIndex = colorIndex
    }

    enum CodingKeys: String, CodingKey { case id, name, colorIndex, archived }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
    }
}

enum ProjectPalette {
    // 项目数量可能超过颜色数(本应用会从历史分组自动迁移出很多项目)。与其手选一批颜色(容易挑出
    // 两个色相接近、看起来像"同一个颜色"的,比如玫红和粉),不如在色相环上按固定角度均匀取点——
    // 20 种色相间隔 18°,两两之间天然有足够区分度,不会出现"看着像同一色"的情况。
    static let colors: [Color] = (0..<20).map { i in
        let hue = (0.08 + Double(i) / 20.0).truncatingRemainder(dividingBy: 1.0) // 从橙色附近起步
        return Color(hue: hue, saturation: 0.6, brightness: 0.82)
    }

    /// 颜色数不够分配时(index 超出 colors.count),不是简单取模(那样会让相邻新项目循环撞上同一个颜色),
    /// 而是加一个与色盘大小互质的步长跳着取,把"超出部分"尽量打散到不同颜色上。
    static func color(_ index: Int) -> Color {
        let n = colors.count
        let safeIndex = ((index % n) + n) % n
        guard index >= n else { return colors[safeIndex] }
        let wrap = index / n
        let shifted = (safeIndex + wrap * 7) % n // 7 与 20 互质,打散效果好
        return colors[shifted]
    }
}

extension Notification.Name {
    static let projectDidDelete = Notification.Name("projectDidDelete")
    static let localDataDidChange = Notification.Name("localDataDidChange")
    static let notesDidReloadFromSync = Notification.Name("notesDidReloadFromSync")
    static let openAccountLoginWindow = Notification.Name("openAccountLoginWindow")
}

final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()
    @Published private(set) var projects: [Project] = []
    private var pendingSave: DispatchWorkItem?
    private var fileURL: URL { AppFiles.dir.appendingPathComponent("projects.json") }

    func load() {
        AppFiles.ensureDownloaded(fileURL)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? AppFiles.makeDecoder().decode([Project].self, from: data) else { return }
        projects = decoded
    }

    func add(name: String) -> Project {
        let project = Project(name: name, colorIndex: projects.count)
        projects.append(project)
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
        return project
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        guard projects[i].name != name else { return }
        projects[i].name = name
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    func setColor(_ id: UUID, colorIndex: Int) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        guard projects[i].colorIndex != colorIndex else { return }
        projects[i].colorIndex = colorIndex
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    func setArchived(_ id: UUID, archived: Bool) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        guard projects[i].archived != archived else { return }
        projects[i].archived = archived
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        projects.move(fromOffsets: fromOffsets, toOffset: toOffset)
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    /// 管理窗口里"未归档"分区的拖拽排序:只重排传入的这批 id,已归档的项目保持原有相对顺序不受影响
    func reorderActive(ids: [UUID]) {
        var remaining = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var reordered: [Project] = []
        for id in ids {
            if let p = remaining.removeValue(forKey: id) { reordered.append(p) }
        }
        for p in projects where remaining[p.id] != nil {
            reordered.append(p)
        }
        guard reordered != projects else { return }
        projects = reordered
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    /// 删除项目时,把所有便签里引用该项目的事项清空引用(不删除事项本身),并广播通知同步已打开窗口内存
    func remove(_ id: UUID) {
        let before = projects.count
        projects.removeAll { $0.id == id }
        guard projects.count != before else { return }
        for note in NoteStore.shared.notes {
            var updated = note
            var changed = false
            for i in updated.items.indices where updated.items[i].projectId == id {
                updated.items[i].projectId = nil
                changed = true
            }
            if changed { NoteStore.shared.upsert(updated) }
        }
        NotificationCenter.default.post(name: .projectDidDelete, object: id)
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
        scheduleSave()
    }

    /// 从云同步回写全部项目（不触发 localDataDidChange，避免死循环）
    func replaceAllFromSync(_ newProjects: [Project]) {
        guard projects != newProjects else { return }
        projects = newProjects
        saveNow()
    }

    func project(_ id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        pendingSave?.cancel()
        if let data = try? AppFiles.makeEncoder().encode(projects) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

struct Note: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var text: String = ""
    var colorName: String = "yellow"
    var isChecklist: Bool = false
    var items: [ChecklistItem] = []
    var x: Double = 120
    var y: Double = 120
    var w: Double = 240
    var h: Double = 200
    var updatedAt: Date = Date()

    init() {}

    /// 比较内容字段（忽略窗口坐标 x/y/w/h 与时间戳），用于避免拖窗口触发无意义云同步
    func hasSameContent(as other: Note) -> Bool {
        text == other.text
            && colorName == other.colorName
            && isChecklist == other.isChecklist
            && items == other.items
    }

    // 手写解码:旧版本数据文件里缺少的字段用默认值兼容（updatedAt 缺省为 distantPast 以便云端较新版本优胜）
    enum CodingKeys: String, CodingKey { case id, text, colorName, isChecklist, items, x, y, w, h, updatedAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        colorName = try c.decodeIfPresent(String.self, forKey: .colorName) ?? "yellow"
        isChecklist = try c.decodeIfPresent(Bool.self, forKey: .isChecklist) ?? false
        items = try c.decodeIfPresent([ChecklistItem].self, forKey: .items) ?? []
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 120
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 120
        w = try c.decodeIfPresent(Double.self, forKey: .w) ?? 240
        h = try c.decodeIfPresent(Double.self, forKey: .h) ?? 200
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

// MARK: - 存储目录(iCloud 云盘可手动开关;本机 Application Support 兜底)

enum AppFiles {
    private static let prefKey = "icloudSyncEnabled"
    private static let legacyBundleId = "local.desktopnotes"
    private static let legacyMigrationKey = "hasMigratedFromLegacyDesktopNotes"
    static let dataFileNames = ["notes.json", "history.json", "projects.json"]

    /// 新开源用户默认使用的本地数据目录
    static let newLocalDir: URL = {
        let fm = FileManager.default
        return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumoNotes", isDirectory: true)
    }()

    /// 旧版本本地数据目录(向后兼容,避免老用户升级后找不到数据)
    static let oldLocalDir: URL = {
        let fm = FileManager.default
        return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DesktopNotes", isDirectory: true)
    }()

    /// 若新目录尚无数据而旧目录已有任意数据文件,则平滑沿用旧目录;否则使用新目录
    static func resolveDir(newDir: URL, oldDir: URL, fileManager fm: FileManager = .default) -> URL {
        let newHasData = dataFileNames.contains { fm.fileExists(atPath: newDir.appendingPathComponent($0).path) }
        if newHasData { return newDir }
        let oldHasData = dataFileNames.contains { fm.fileExists(atPath: oldDir.appendingPathComponent($0).path) }
        return oldHasData ? oldDir : newDir
    }

    static var legacyDir: URL {
        let dir = resolveDir(newDir: newLocalDir, oldDir: oldLocalDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var cloudDocsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var newCloudDir: URL {
        cloudDocsRoot.appendingPathComponent("简光便签", isDirectory: true)
    }

    static var oldCloudDir: URL {
        cloudDocsRoot.appendingPathComponent("祥子便签", isDirectory: true)
    }

    static var cloudDocsAvailable: Bool {
        FileManager.default.fileExists(atPath: cloudDocsRoot.path)
    }

    static var cloudDir: URL {
        let dir = resolveDir(newDir: newCloudDir, oldDir: oldCloudDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 给界面展示的简洁路径(例如 "iCloud Drive/简光便签/")
    static var displayPathDescription: String {
        let current = dir
        if isICloudEnabled {
            return "iCloud Drive/\(current.lastPathComponent)/"
        }
        return "~/Library/Application Support/\(current.lastPathComponent)/"
    }

    /// 用户是否开启了 iCloud 同步;从没设置过时,默认"有 iCloud 云盘就用"(跟老版本行为一致)
    static var isICloudEnabled: Bool {
        if UserDefaults.standard.object(forKey: prefKey) == nil { return cloudDocsAvailable }
        return UserDefaults.standard.bool(forKey: prefKey) && cloudDocsAvailable
    }

    /// 数据实际存放目录,跟随开关实时切换(各 Store 的 fileURL 都是计算属性,每次访问都会重新取这里)
    static var dir: URL { isICloudEnabled ? cloudDir : legacyDir }

    /// 首次从旧 Bundle ID (local.desktopnotes) 升级到 com.lumofyi.lumo-notes 时,一次性迁移偏好设置
    static func migrateLegacyUserDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: legacyMigrationKey) else { return }
        defaults.set(true, forKey: legacyMigrationKey)
        guard Bundle.main.bundleIdentifier != legacyBundleId,
              let legacy = UserDefaults(suiteName: legacyBundleId) else { return }
        let keysToMigrate = [
            prefKey,
            "skinPreset",
            "skinCustomImagePath",
            "rowBadge.showProjectTag",
            "rowBadge.showDueDate",
            "rowBadge.showPriority",
            "hasShownOnboarding",
            "deviceId",
        ]
        for key in keysToMigrate {
            if defaults.object(forKey: key) == nil, let value = legacy.object(forKey: key) {
                defaults.set(value, forKey: key)
            }
        }
    }

    /// 在设置里切换开关时调用:先落盘全部 Store,再通过读取内存+原子写入安全搬迁数据文件
    /// (绝不先删除旧目标再拷贝,避免中途失败导致数据丢失)。返回是否全部搬迁成功。
    @discardableResult
    static func setICloudEnabled(_ enabled: Bool) -> Bool {
        NoteStore.shared.saveNow()
        HistoryStore.shared.saveNow()
        ProjectStore.shared.saveNow()
        let from = enabled ? legacyDir : cloudDir
        let to = enabled ? cloudDir : legacyDir
        if from.standardizedFileURL == to.standardizedFileURL {
            UserDefaults.standard.set(enabled, forKey: prefKey)
            return true
        }
        guard migrateDataFiles(from: from, to: to) else { return false }
        UserDefaults.standard.set(enabled, forKey: prefKey)
        return true
    }

    /// 原子复制三个核心数据文件(纯函数化,便于单元测试)
    @discardableResult
    static func migrateDataFiles(from: URL, to: URL, fileManager fm: FileManager = .default) -> Bool {
        do {
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            for name in dataFileNames {
                let src = from.appendingPathComponent(name)
                ensureDownloaded(src)
                guard fm.fileExists(atPath: src.path) else { continue }
                let data = try Data(contentsOf: src)
                let dst = to.appendingPathComponent(name)
                try data.write(to: dst, options: .atomic)
            }
            return true
        } catch {
            return false
        }
    }

    /// 新电脑上文件可能还是 iCloud 占位符,读取前先触发下载
    static func ensureDownloaded(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }
    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

// MARK: - 皮肤(便签背景):预置几套纸张质感,或者用户自选一张图片
//
// 之前版本用的是几块鲜艳渐变色,看着花哨不像便签纸。改成了纸张色调 + 程序生成的纹理图片
// (颗粒噪点 + 纤维线,见 PaperTexture),不是纯色平铺——纯色只用来模拟纸张底色,质感靠纹理。

enum SkinPreset: String, CaseIterable, Codable, Identifiable {
    case classic   // 经典玻璃:透出桌面壁纸,不叠加颜色/纹理
    case auto      // 跟随系统:浅色模式用米白纸,系统切到深色模式自动变成深色纸
    case cream     // 米白纸(固定浅色)
    case kraft     // 牛皮纸(固定浅褐色)
    case charcoal  // 深色纸(固定深色)
    case mint      // 薄荷纸(固定冷色调浅色,跟米白/牛皮的暖色、深色的黑区分开)
    case custom    // 自定义图片

    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: return "经典玻璃"
        case .auto: return "跟随系统"
        case .cream: return "米白纸"
        case .kraft: return "牛皮纸"
        case .charcoal: return "深色"
        case .mint: return "薄荷纸"
        case .custom: return "自定义图片"
        }
    }

    /// 固定色调:classic/custom 没有(不叠加纸张纹理);auto 按当前系统是否深色模式二选一
    func paperTone(dark: Bool) -> PaperTone? {
        switch self {
        case .classic, .custom: return nil
        case .cream: return .cream
        case .kraft: return .kraft
        case .charcoal: return .charcoal
        case .mint: return .mint
        case .auto: return dark ? .charcoal : .cream
        }
    }
}

/// 纸张色调:底色 + 纹理颗粒色(比底色更深或更浅,画纹理用)
struct PaperTone {
    let base: NSColor
    let grain: NSColor
    /// 深色调时玻璃叠层要调得很淡,不然 .popover 材质自带的灰白底色会把黑压压的纹理洗淡
    var isDark: Bool { base.brightnessComponent < 0.5 }

    static let cream = PaperTone(
        base: NSColor(calibratedRed: 0.97, green: 0.95, blue: 0.88, alpha: 1),
        grain: NSColor(calibratedRed: 0.80, green: 0.74, blue: 0.60, alpha: 1)
    )
    static let kraft = PaperTone(
        base: NSColor(calibratedRed: 0.86, green: 0.74, blue: 0.56, alpha: 1),
        grain: NSColor(calibratedRed: 0.62, green: 0.48, blue: 0.30, alpha: 1)
    )
    static let charcoal = PaperTone(
        base: NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.06, alpha: 1),
        grain: NSColor(calibratedRed: 0.18, green: 0.18, blue: 0.20, alpha: 1)
    )
    static let mint = PaperTone(
        base: NSColor(calibratedRed: 0.89, green: 0.94, blue: 0.90, alpha: 1),
        grain: NSColor(calibratedRed: 0.55, green: 0.72, blue: 0.62, alpha: 1)
    )
}

/// 用 Core Graphics 画一张小的可平铺纸张纹理(底色 + 随机颗粒噪点 + 几条淡纤维线),
/// 而不是直接铺一块纯色——纯色看着像塑料,加了纹理才有"纸"的质感。按色调缓存,只画一次。
enum PaperTexture {
    private static var cache: [String: NSImage] = [:]

    static func image(for tone: PaperTone) -> NSImage {
        let size = CGSize(width: 220, height: 220)
        let key = "\(tone.base)"
        if let cached = cache[key] { return cached }

        let image = NSImage(size: size)
        image.lockFocus()
        tone.base.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()

        let speckCount = Int(size.width * size.height / 16)
        for _ in 0..<speckCount {
            let x = CGFloat.random(in: 0..<size.width)
            let y = CGFloat.random(in: 0..<size.height)
            let r = CGFloat.random(in: 0.3...1.1)
            tone.grain.withAlphaComponent(CGFloat.random(in: 0.04...0.14)).setFill()
            NSBezierPath(ovalIn: CGRect(x: x, y: y, width: r, height: r)).fill()
        }
        for _ in 0..<16 {
            let y = CGFloat.random(in: 0..<size.height)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: 0, y: y))
            path.line(to: CGPoint(x: size.width, y: y + CGFloat.random(in: -4...4)))
            path.lineWidth = 0.6
            tone.grain.withAlphaComponent(CGFloat.random(in: 0.02...0.05)).setStroke()
            path.stroke()
        }
        image.unlockFocus()
        cache[key] = image
        return image
    }
}

/// 全局皮肤状态;改了之后所有已打开的便签窗口实时跟着变(各窗口都 @ObservedObject 这个单例)
final class AppSkinStore: ObservableObject {
    static let shared = AppSkinStore()

    @Published var preset: SkinPreset {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "skinPreset") }
    }
    @Published private(set) var customImagePath: String? {
        didSet { UserDefaults.standard.set(customImagePath, forKey: "skinCustomImagePath") }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: "skinPreset") ?? SkinPreset.classic.rawValue
        preset = SkinPreset(rawValue: raw) ?? .classic
        customImagePath = UserDefaults.standard.string(forKey: "skinCustomImagePath")
    }

    /// 把用户选的图片拷贝进本机应用目录(不随 iCloud 同步,图片体积大、换设备也不一定想要同一张),
    /// 避免原图被移动或删除后便签背景跟着失效
    func setCustomImage(from url: URL) {
        let fm = FileManager.default
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let dest = AppFiles.legacyDir.appendingPathComponent("skin-custom.\(ext)")
        try? fm.removeItem(at: dest)
        guard (try? fm.copyItem(at: url, to: dest)) != nil else { return }
        customImagePath = dest.path
        preset = .custom
    }
}

/// 事项行上几个"附加标签"的显示开关(项目标签/截止时间/优先级旗标)。
/// 默认全部关闭——这几个标签挤在一起容易让清单看起来很乱,交给用户按需在设置里打开。
final class RowBadgePrefs: ObservableObject {
    static let shared = RowBadgePrefs()

    @Published var showProjectTag: Bool {
        didSet { UserDefaults.standard.set(showProjectTag, forKey: "rowBadge.showProjectTag") }
    }
    @Published var showDueDate: Bool {
        didSet { UserDefaults.standard.set(showDueDate, forKey: "rowBadge.showDueDate") }
    }
    @Published var showPriority: Bool {
        didSet { UserDefaults.standard.set(showPriority, forKey: "rowBadge.showPriority") }
    }

    private init() {
        showProjectTag = UserDefaults.standard.bool(forKey: "rowBadge.showProjectTag")
        showDueDate = UserDefaults.standard.bool(forKey: "rowBadge.showDueDate")
        showPriority = UserDefaults.standard.bool(forKey: "rowBadge.showPriority")
    }
}

// MARK: - 应用更新检查(支持 GitHub Releases 多平台 latest.json 与旧版单层 update.json)
//
// 这个应用是 ad-hoc 签名、没有走 Apple 公证——
// 只要安装包不是经浏览器下载的(不会被打上 com.apple.quarantine 隔离标记),
// 应用自己用 URLSession 下载 + 校验 SHA256 + 解压 + 用脚本在退出后原地替换 + 重新打开,
// 一样能做到真正的后台静默升级,不需要用户每次手动去浏览器下载、右键"打开"绕过 Gatekeeper。
// 真正的下载/校验/安装逻辑在 SelfUpdate.swift 的 SelfUpdater 里。

struct UpdateManifest: Codable, Equatable {
    let version: String
    let notes: String?
    let downloadURL: String
    /// 安装包(zip)的 SHA256,十六进制小写——自动安装前拿来校验下载完整性,没有这个字段就不走自动安装。
    let sha256: String?
}

enum AppUpdateChecker {
    private static let lastCheckKey = "updateLastCheckAt"
    private static let autoDownloadKey = "updateAutoDownloadEnabled"
    private static let lastSeenVersionKey = "updateLastSeenVersion"
    private static let lastAttemptedVersionKey = "updateLastAttemptedVersion"

    /// 主更新源：简光自有服务器（国内高速直连，由统一后台 app-admin.lumofyi.com 维护）
    static let defaultFeedURL = "https://app.lumofyi.com/api/v1/release/notes/update.json"
    /// 容灾备用源：GitHub Releases（主源不可达时自动无缝回退）
    static let fallbackFeedURL = "https://github.com/lumofyi/lumo-notes/releases/latest/download/latest.json"

    /// 是否开启自动检查并后台预下载更新（默认开启）
    static var autoDownloadEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoDownloadKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoDownloadKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoDownloadKey)
        }
    }

    static var lastSeenVersion: String? {
        get { UserDefaults.standard.string(forKey: lastSeenVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastSeenVersionKey) }
    }

    static var lastAttemptedVersion: String? {
        get { UserDefaults.standard.string(forKey: lastAttemptedVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastAttemptedVersionKey) }
    }

    /// 兼容旧引用：主更新源地址
    static var manifestURLString: String {
        feedURLCandidates().first ?? defaultFeedURL
    }

    /// 更新源候选列表（按优先级排列）：
    /// 1) 环境变量 LUMO_NOTES_UPDATE_URL（自定义时仅使用该地址，不回退）
    /// 2) Info.plist 的 LumoNotesUpdateFeedURL（或 defaultFeedURL）+ fallbackFeedURL（自动去重）
    static func feedURLCandidates() -> [String] {
        if let env = ProcessInfo.processInfo.environment["LUMO_NOTES_UPDATE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return [env]
        }
        var primary = defaultFeedURL
        if let plist = Bundle.main.infoDictionary?["LumoNotesUpdateFeedURL"] as? String {
            let trimmed = plist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { primary = trimmed }
        }
        var urls = [primary]
        if !urls.contains(fallbackFeedURL) {
            urls.append(fallbackFeedURL)
        }
        return urls
    }

    static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x64"
        #endif
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.1"
    }

    static var lastCheckedAt: Date? {
        UserDefaults.standard.object(forKey: lastCheckKey) as? Date
    }

    /// 当前实际命中的更新源域名（仅用于界面展示）
    static var lastSuccessfulSource: String?

    enum CheckResult {
        case upToDate
        case updateAvailable(UpdateManifest)
        case failure(String)
    }

    /// 安全校验更新包地址:仅允许 HTTPS(本地调试允许 localhost / 127.0.0.1 的 HTTP)
    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return url.host != nil }
        if scheme == "http", let host = url.host?.lowercased(), host == "localhost" || host == "127.0.0.1" {
            return true
        }
        return false
    }

    /// 兼容两种清单格式:
    /// 1) 多平台 latest.json: { version, releaseNotes, platforms: { "darwin-universal" | "darwin-arm64" | "darwin-x64": { url, sha256 } } }
    /// 2) 简光自有服务器 / 旧版单层 update.json: { version, notes, downloadURL, sha256 }
    static func parseManifest(from data: Data, arch: String = currentArch) -> UpdateManifest? {
        struct MultiPlatformAsset: Decodable {
            let url: String
            let sha256: String?
        }
        struct MultiPlatformManifest: Decodable {
            let version: String
            let releaseNotes: String?
            let notes: String?
            let platforms: [String: MultiPlatformAsset]
        }
        if let multi = try? JSONDecoder().decode(MultiPlatformManifest.self, from: data) {
            let candidates = ["darwin-\(arch)", "darwin-universal", "macos-\(arch)", "macos-universal"]
            guard let asset = candidates.compactMap({ multi.platforms[$0] }).first else {
                return nil
            }
            return UpdateManifest(
                version: multi.version,
                notes: multi.releaseNotes ?? multi.notes,
                downloadURL: asset.url,
                sha256: asset.sha256
            )
        }
        return try? JSONDecoder().decode(UpdateManifest.self, from: data)
    }

    /// 按 feedURLCandidates() 顺序尝试检查更新；主源不可达或格式异常时自动回退备用源。
    static func check(completion: @escaping (CheckResult) -> Void) {
        let candidates = feedURLCandidates().compactMap { raw -> URL? in
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, let url = URL(string: s), isAllowedDownloadURL(url) else { return nil }
            return url
        }
        guard !candidates.isEmpty else {
            completion(.failure("更新源地址无效"))
            return
        }
        tryNext(candidates, index: 0, completion: completion)
    }

    private static func tryNext(_ urls: [URL], index: Int, completion: @escaping (CheckResult) -> Void) {
        guard index < urls.count else {
            DispatchQueue.main.async {
                UserDefaults.standard.set(Date(), forKey: lastCheckKey)
                completion(.failure("连接更新服务器失败，请确认网络畅通或稍后重试"))
            }
            return
        }
        let url = urls[index]
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if error == nil, (200..<300).contains(status), let data,
               let manifest = parseManifest(from: data) {
                DispatchQueue.main.async {
                    UserDefaults.standard.set(Date(), forKey: lastCheckKey)
                    lastSuccessfulSource = url.host
                    if isVersion(manifest.version, newerThan: currentVersion) {
                        completion(.updateAvailable(manifest))
                    } else {
                        completion(.upToDate)
                    }
                }
            } else {
                tryNext(urls, index: index + 1, completion: completion)
            }
        }.resume()
    }

    /// 按点号分段的数字比较(自动忽略首部 v/V 前缀,1.10 > 1.9),不是直接比字符串
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        func normalize(_ s: String) -> [Int] {
            var trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
                trimmed = String(trimmed.dropFirst())
            }
            return trimmed.split(separator: ".").map { part in
                Int(part.prefix { $0.isNumber }) ?? 0
            }
        }
        let pa = normalize(a)
        let pb = normalize(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

// MARK: - 便签存储

final class NoteStore {
    static let shared = NoteStore()
    private(set) var notes: [Note] = []
    private var pendingSave: DispatchWorkItem?
    private var fileURL: URL { AppFiles.dir.appendingPathComponent("notes.json") }

    func load() {
        AppFiles.ensureDownloaded(fileURL)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? AppFiles.makeDecoder().decode([Note].self, from: data) else { return }
        notes = decoded
    }

    func upsert(_ note: Note, notifySync: Bool = true) {
        var updated = note
        var contentChanged = false
        if let i = notes.firstIndex(where: { $0.id == note.id }) {
            contentChanged = !notes[i].hasSameContent(as: note)
            if contentChanged && notifySync {
                updated.updatedAt = Date()
            } else {
                updated.updatedAt = notes[i].updatedAt
            }
            notes[i] = updated
        } else {
            contentChanged = true
            if notifySync {
                updated.updatedAt = Date()
            }
            notes.append(updated)
        }
        scheduleSave()
        if contentChanged && notifySync {
            NotificationCenter.default.post(name: .localDataDidChange, object: nil)
        }
    }

    func remove(id: UUID) {
        let before = notes.count
        notes.removeAll { $0.id == id }
        guard notes.count != before else { return }
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    /// 从云同步回写全部便签并通知主控制器刷新窗口（不触发 localDataDidChange，避免死循环）
    func replaceAllFromSync(_ newNotes: [Note]) {
        notes = newNotes
        saveNow()
        NotificationCenter.default.post(name: .notesDidReloadFromSync, object: nil)
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        pendingSave?.cancel()
        if let data = try? AppFiles.makeEncoder().encode(notes) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - 一次性迁移:旧版"便签内分组"合并为新的全局"项目"概念
// (分组标题行原先只在当前便签内有效;现在改成项目,跨便签统一管理,也用于新建待办时选择)

enum GroupToProjectMigration {
    static func run() {
        var touched = false
        for note in NoteStore.shared.notes {
            guard note.items.contains(where: { $0.isGroup }) else { continue }
            var updated = note
            var currentProjectId: UUID?
            var newItems: [ChecklistItem] = []
            for item in updated.items {
                if item.isGroup {
                    let name = item.text.trimmingCharacters(in: .whitespaces)
                    currentProjectId = name.isEmpty ? nil : resolveProject(named: name)
                    continue // 分组标题行本身不再保留,归属改由 projectId 承载
                }
                var it = item
                if it.projectId == nil { it.projectId = currentProjectId }
                newItems.append(it)
            }
            updated.items = newItems
            NoteStore.shared.upsert(updated)
            touched = true
        }
        if touched {
            NoteStore.shared.saveNow()
            ProjectStore.shared.saveNow()
        }
    }

    private static func resolveProject(named name: String) -> UUID {
        if let existing = ProjectStore.shared.projects.first(where: { $0.name == name }) {
            return existing.id
        }
        return ProjectStore.shared.add(name: name).id
    }
}

// MARK: - 历史记录存储(已完成事项)

struct HistoryRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var itemId: UUID
    var text: String
    var completedAt: Date
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    @Published private(set) var records: [HistoryRecord] = []
    private var pendingSave: DispatchWorkItem?
    private var fileURL: URL { AppFiles.dir.appendingPathComponent("history.json") }

    func load() {
        AppFiles.ensureDownloaded(fileURL)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? AppFiles.makeDecoder().decode([HistoryRecord].self, from: data) else { return }
        records = decoded
    }

    func add(itemId: UUID, text: String) {
        records.append(HistoryRecord(itemId: itemId, text: text, completedAt: Date()))
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    /// 取消勾选时,把该事项的完成记录撤掉
    func removeAll(itemId: UUID) {
        let before = records.count
        records.removeAll { $0.itemId == itemId }
        guard records.count != before else { return }
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    func remove(recordId: UUID) {
        let before = records.count
        records.removeAll { $0.id == recordId }
        guard records.count != before else { return }
        scheduleSave()
        NotificationCenter.default.post(name: .localDataDidChange, object: nil)
    }

    /// 从云同步回写全部历史记录（不触发 localDataDidChange，避免死循环）
    func replaceAllFromSync(_ newRecords: [HistoryRecord]) {
        guard records != newRecords else { return }
        records = newRecords
        saveNow()
    }

    /// 某事项最近一次完成的时间(便签里展示完成日期用)
    func lastCompletedAt(_ itemId: UUID) -> Date? {
        records.last(where: { $0.itemId == itemId })?.completedAt
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        pendingSave?.cancel()
        if let data = try? AppFiles.makeEncoder().encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - 日期工具

enum DateHelper {
    /// 统一提醒时间:每天下午 5 点(赶在 18:30 下班前)
    static let reminderHour = 17

    /// 今天/明天/后天 …(默认当天 17:00;若已过则改为 1 小时后)
    static func dayOffset(_ days: Int, hour: Int = reminderHour) -> Date {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: days, to: Date())!
        var d = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        if d < Date() { d = Date().addingTimeInterval(3600) }
        return d
    }

    /// 指定周的某天(weekOffset: 0=本周 1=下周;indexFromMonday: 0=周一 … 4=周五)
    static func weekday(indexFromMonday: Int, weekOffset: Int, hour: Int = reminderHour) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let startOfWeek = cal.dateInterval(of: .weekOfYear, for: Date())!.start
        let day = cal.date(byAdding: .day, value: weekOffset * 7 + indexFromMonday, to: startOfWeek)!
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    /// 相对日期标签:今天/明天/后天/周X/下周X,随时间自动变化(传入 now 触发刷新)。
    /// 不展示具体时间,保持简洁;更远的日期显示 M/d。
    static func dueLabel(_ date: Date, now: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let df = DateFormatter()
        df.dateFormat = "M/d"

        let startToday = cal.startOfDay(for: now)
        let startDate = cal.startOfDay(for: date)
        let days = cal.dateComponents([.day], from: startToday, to: startDate).day ?? 0
        let weekdayNames = ["日", "一", "二", "三", "四", "五", "六"]
        let wd = weekdayNames[cal.component(.weekday, from: date) - 1]

        switch days {
        case ..<0: return "已过期"
        case 0:    return "今天"
        case 1:    return "明天"
        case 2:    return "后天"
        default:
            let thisWeekStart = cal.dateInterval(of: .weekOfYear, for: now)!.start
            let dateWeekStart = cal.dateInterval(of: .weekOfYear, for: date)!.start
            if dateWeekStart == thisWeekStart { return "周\(wd)" }
            if dateWeekStart == cal.date(byAdding: .weekOfYear, value: 1, to: thisWeekStart)! {
                return "下周\(wd)"
            }
            return df.string(from: date)
        }
    }

    /// 短日期,如 7/13(完成日期展示用,不精确到时分)
    static func shortDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: date)
    }

    /// 完整时间(悬停提示用)
    static func fullText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE HH:mm"
        return f.string(from: date)
    }

    /// 本周选项:今天、明天、后天,之后到周五显示 周X(已经过去的不展示)
    static func thisWeekOptions() -> [(label: String, date: Date)] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let names = ["周一", "周二", "周三", "周四", "周五"]
        let startToday = cal.startOfDay(for: Date())
        var result: [(String, Date)] = []
        for i in 0..<5 {
            let d = weekday(indexFromMonday: i, weekOffset: 0)
            let sd = cal.startOfDay(for: d)
            guard sd >= startToday else { continue } // 已经过去的不展示
            let days = cal.dateComponents([.day], from: startToday, to: sd).day ?? 0
            switch days {
            case 0:  result.append(("今天", dayOffset(0))) // 17:00 已过则顺延 1 小时
            case 1:  result.append(("明天", d))
            case 2:  result.append(("后天", d))
            default: result.append((names[i], d))
            }
        }
        return result
    }

    /// 下周选项:周一至周五
    static func nextWeekOptions() -> [(label: String, date: Date)] {
        let names = ["周一", "周二", "周三", "周四", "周五"]
        return (0..<5).map { (names[$0], weekday(indexFromMonday: $0, weekOffset: 1)) }
    }

    static func recordText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE HH:mm"
        return f.string(from: date)
    }
}

// MARK: - 按周分组

struct WeekGroup: Identifiable {
    let id: Date          // 周一(周起点)
    let label: String
    let records: [HistoryRecord]
}

enum WeekGrouper {
    static func group(_ records: [HistoryRecord]) -> [WeekGroup] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let grouped = Dictionary(grouping: records) {
            cal.dateInterval(of: .weekOfYear, for: $0.completedAt)!.start
        }
        let thisWeekStart = cal.dateInterval(of: .weekOfYear, for: Date())!.start
        let lastWeekStart = cal.date(byAdding: .weekOfYear, value: -1, to: thisWeekStart)!
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return grouped.keys.sorted(by: >).map { start in
            let end = cal.date(byAdding: .day, value: 6, to: start)!
            var prefix = ""
            if start == thisWeekStart { prefix = "本周 " }
            else if start == lastWeekStart { prefix = "上周 " }
            let label = "\(prefix)\(f.string(from: start)) – \(f.string(from: end))"
            let recs = grouped[start]!.sorted { $0.completedAt > $1.completedAt }
            return WeekGroup(id: start, label: label, records: recs)
        }
    }

    /// 只取"本周"这一组;本周还没有完成记录时返回 nil。
    static func currentWeek(_ records: [HistoryRecord]) -> WeekGroup? {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        let thisWeekStart = cal.dateInterval(of: .weekOfYear, for: Date())!.start
        return group(records).first { $0.id == thisWeekStart }
    }
}
