import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 视图模型

final class NoteViewModel: ObservableObject {
    private var isApplyingRemote = false
    @Published var note: Note {
        didSet {
            guard !isApplyingRemote else { return }
            NoteStore.shared.upsert(note)
        }
    }
    var onDelete: (() -> Void)?
    var onNew: (() -> Void)?
    /// 内容高度变化时上报,窗口自适应高度
    var onContentHeight: ((CGFloat) -> Void)?

    /// 从云同步应用远端变更：保留当前窗口在本机屏幕上的位置与尺寸，避免跨分辨率跳动
    func applyRemoteNote(_ remote: Note) {
        guard !note.hasSameContent(as: remote) else { return }
        var merged = remote
        merged.x = note.x
        merged.y = note.y
        merged.w = note.w
        merged.h = note.h
        isApplyingRemote = true
        note = merged
        isApplyingRemote = false
    }

    private var projectDeletedObserver: NSObjectProtocol?

    init(note: Note) {
        self.note = note
        projectDeletedObserver = NotificationCenter.default.addObserver(
            forName: .projectDidDelete, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let deletedId = notification.object as? UUID else { return }
            var changed = false
            for i in self.note.items.indices where self.note.items[i].projectId == deletedId {
                self.note.items[i].projectId = nil
                changed = true
            }
            if changed {
                self.objectWillChange.send()
            }
        }
    }

    deinit {
        if let projectDeletedObserver {
            NotificationCenter.default.removeObserver(projectDeletedObserver)
        }
    }

    /// 模式切换必须无损:曾因"拍平重建"导致事项换 ID,完成状态/日期/优先级全部丢失。
    /// 现在清单的"分组"就是"项目"(全局管理,跨便签复用);切到文本时按项目分节展示,
    /// 切回清单时按文字+所属项目匹配复用原事项,已完成的原样保留(分组由 projectId 决定,不依赖位置)。
    func toggleChecklist() {
        if note.isChecklist {
            note.text = groupedLines(of: note.items.filter { !$0.isGroup && !$0.done })
            note.isChecklist = false
            return
        }

        let original = note.items.filter { !$0.isGroup }
        var doneByProject: [UUID?: [ChecklistItem]] = [:]
        for it in original where it.done {
            doneByProject[it.projectId, default: []].append(it)
        }

        // 可编辑池:未完成事项,按"文字 + 所属项目"匹配复用,保住 id/优先级/截止日期等状态
        var pool = original.filter { !$0.done }
        var rebuilt: [ChecklistItem] = []
        var currentProjectId: UUID?
        for line in note.text.split(separator: "\n", omittingEmptySubsequences: true) {
            let str = String(line).trimmingCharacters(in: .whitespaces)
            if str.hasPrefix("【") && str.hasSuffix("】") && str.count >= 2 {
                let name = String(str.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentProjectId = name.isEmpty ? nil : resolveProject(named: name)
                continue
            }
            if let i = pool.firstIndex(where: { $0.text == str && $0.projectId == currentProjectId }) {
                rebuilt.append(pool.remove(at: i))
            } else {
                var item = ChecklistItem()
                item.text = str
                item.projectId = currentProjectId
                rebuilt.append(item)
            }
        }
        // 用户在文本模式里删掉的未完成事项:清理它的系统提醒
        for dropped in pool {
            if let rid = dropped.reminderId {
                ReminderSync.shared.delete(id: rid)
            }
        }

        var result = rebuilt
        for items in doneByProject.values { result.append(contentsOf: items) }

        note.items = result.isEmpty ? [ChecklistItem()] : result
        note.isChecklist = true
    }

    /// 按项目分节渲染成文本:未分配项目及无效(孤立)项目的在前(不带标题行),然后按项目列表顺序逐个输出
    private func groupedLines(of items: [ChecklistItem]) -> String {
        let validProjectIds = Set(ProjectStore.shared.projects.map { $0.id })
        var sections: [String] = []
        let ungrouped = items.filter { it in
            guard let pid = it.projectId else { return true }
            return !validProjectIds.contains(pid)
        }
        if !ungrouped.isEmpty {
            sections.append(ungrouped.map { $0.text }.joined(separator: "\n"))
        }
        for project in ProjectStore.shared.projects {
            let projectItems = items.filter { $0.projectId == project.id }
            guard !projectItems.isEmpty else { continue }
            let lines = (["【\(project.name)】"] + projectItems.map { $0.text }).joined(separator: "\n")
            sections.append(lines)
        }
        return sections.joined(separator: "\n")
    }

    /// 文本模式里的【项目名】找不到同名项目时,就地新建一个
    private func resolveProject(named name: String) -> UUID {
        if let existing = ProjectStore.shared.projects.first(where: { $0.name == name }) {
            return existing.id
        }
        return ProjectStore.shared.add(name: name).id
    }

    func toggleDone(_ itemId: UUID) {
        guard let i = note.items.firstIndex(where: { $0.id == itemId }),
              !note.items[i].isGroup else { return }
        note.items[i].done.toggle()
        let item = note.items[i]
        if item.done {
            HistoryStore.shared.add(itemId: item.id, text: item.text)
        } else {
            HistoryStore.shared.removeAll(itemId: item.id)
        }
        if let rid = item.reminderId {
            ReminderSync.shared.setCompleted(id: rid, completed: item.done)
        }
    }

    func setDue(_ itemId: UUID, due: Date?) {
        guard let i = note.items.firstIndex(where: { $0.id == itemId }) else { return }
        note.items[i].due = due
        let item = note.items[i]
        if let due {
            ReminderSync.shared.upsert(title: item.text, due: due, existingId: item.reminderId) { [weak self] rid in
                guard let self, let rid else { return }
                if let j = self.note.items.firstIndex(where: { $0.id == itemId }) {
                    self.note.items[j].reminderId = rid
                }
            }
        } else if let rid = item.reminderId {
            ReminderSync.shared.delete(id: rid)
            note.items[i].reminderId = nil
        }
    }

    func removeItem(_ itemId: UUID) {
        if let item = note.items.first(where: { $0.id == itemId }), let rid = item.reminderId {
            ReminderSync.shared.delete(id: rid)
        }
        note.items.removeAll { $0.id == itemId }
    }

    func setPriority(_ itemId: UUID, _ priority: Int) {
        guard let i = note.items.firstIndex(where: { $0.id == itemId }) else { return }
        note.items[i].priority = priority
    }

    func setProject(_ itemId: UUID, _ projectId: UUID?) {
        guard let i = note.items.firstIndex(where: { $0.id == itemId }) else { return }
        note.items[i].projectId = projectId
    }

    func syncTitleIfNeeded(_ itemId: UUID) {
        guard let item = note.items.first(where: { $0.id == itemId }),
              let rid = item.reminderId, let due = item.due else { return }
        ReminderSync.shared.upsert(title: item.text, due: due, existingId: rid) { _ in }
    }
}

// MARK: - 屏幕边界与多屏防越界约束

struct ScreenBounds: Equatable {
    let frame: NSRect
    let visibleFrame: NSRect
}

enum NoteWindowLayout {
    static let minSize = NSSize(width: 180, height: 130)

    static func currentScreens() -> [ScreenBounds] {
        NSScreen.screens.map { ScreenBounds(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    /// 选择目标屏幕：优先包含 preferredPoint 的屏幕；其次与 rect 相交面积最大的屏幕；
    /// 若完全不相交（如已拔掉外接屏），选中心距离最近的屏幕。
    static func targetScreen(
        for rect: NSRect,
        screens: [ScreenBounds],
        preferredPoint: NSPoint? = nil
    ) -> ScreenBounds? {
        guard !screens.isEmpty else { return nil }
        if let pt = preferredPoint, let hit = screens.first(where: { $0.frame.contains(pt) }) {
            return hit
        }
        var bestArea: CGFloat = 0
        var bestScreen: ScreenBounds?
        for screen in screens {
            let inter = rect.intersection(screen.frame)
            if !inter.isNull && !inter.isEmpty {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    bestScreen = screen
                }
            }
        }
        if let bestScreen { return bestScreen }
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return screens.min { a, b in
            let da = hypot(a.frame.midX - center.x, a.frame.midY - center.y)
            let db = hypot(b.frame.midX - center.x, b.frame.midY - center.y)
            return da < db
        }
    }

    /// 完整安全钳位（用于启动恢复、松手落位、高度自适应、屏幕参数变更）：
    /// - 宽高不超过目标屏 visibleFrame（下限 180×130，且不超过可见区本身）；
    /// - 保证底边 >= vis.minY 且顶边 <= vis.maxY（超高时优先保证顶边可见）；
    /// - 若原本顶边越界（rect.maxY > vis.maxY）且提供了 topMarginOnClamp（如 16），
    ///   拉回到菜单栏下方留出呼吸边距，避免紧贴死菜单栏；
    /// - 水平方向钳位到 [vis.minX, vis.maxX - w]。
    static func clampedFrame(
        _ rect: NSRect,
        screens: [ScreenBounds],
        preferredPoint: NSPoint? = nil,
        topMarginOnClamp: CGFloat = 0
    ) -> NSRect {
        guard let target = targetScreen(for: rect, screens: screens, preferredPoint: preferredPoint) else {
            return rect
        }
        let vis = target.visibleFrame
        let minW = min(minSize.width, vis.width)
        let minH = min(minSize.height, vis.height)
        let w = min(max(rect.width, minW), vis.width)
        let h = min(max(rect.height, minH), vis.height)

        var x = rect.origin.x
        if x < vis.minX { x = vis.minX }
        if x + w > vis.maxX { x = vis.maxX - w }

        var y = rect.origin.y
        let wasAboveTop = rect.maxY > vis.maxY
        if y < vis.minY { y = vis.minY }
        if y + h > vis.maxY {
            let margin = wasAboveTop ? min(max(0, topMarginOnClamp), max(0, vis.height - h)) : 0
            y = vis.maxY - h - margin
        }
        if y + h > vis.maxY { y = vis.maxY - h }
        return NSRect(x: x, y: y, width: w, height: h)
    }

    /// 拖拽过程中的实时约束（双屏友好）：
    /// - 水平方向允许跨相邻显示器自由拖拽，仅限制在所有屏幕 frame 总并集外包边界内；
    /// - 垂直方向按鼠标所在屏幕（frame 包含 mouseLocation）的 visibleFrame 严格保护：
    ///   y >= vis.minY 且 y <= vis.maxY - h，防止从高外接屏拖入矮主屏时顶边钻出屏幕上方。
    static func clampedDragFrame(
        _ rect: NSRect,
        mouseLocation: NSPoint,
        screens: [ScreenBounds]
    ) -> NSRect {
        guard let target = targetScreen(for: rect, screens: screens, preferredPoint: mouseLocation) else {
            return rect
        }
        let union = screens.dropFirst().reduce(screens[0].frame) { $0.union($1.frame) }
        let vis = target.visibleFrame
        let w = min(max(rect.width, min(minSize.width, vis.width)), vis.width)
        let h = min(max(rect.height, min(minSize.height, vis.height)), vis.height)

        var x = rect.origin.x
        if x < union.minX { x = union.minX }
        if x + w > union.maxX { x = union.maxX - w }

        var y = rect.origin.y
        if y < vis.minY { y = vis.minY }
        if y + h > vis.maxY { y = vis.maxY - h }
        return NSRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: - 原生拖拽层(拖动窗口)

extension Notification.Name {
    /// 玻璃背景每 2.5 秒自动重建一次(见 RefreshingGlassContainer),拖窗口那几秒
    /// 这个重建会把拖拽区域所在的视图树搅一下,表现就是"拖了一下又卡住不动了"——
    /// 拖拽期间临时暂停重建,松手再恢复,两者本来就不需要同时发生。
    static let windowDragWillBegin = Notification.Name("windowDragWillBegin")
    static let windowDragDidEnd = Notification.Name("windowDragDidEnd")
}

struct WindowDragArea: NSViewRepresentable {
    // 本来是用 window.performDrag(with:) 做的(系统标准的"自定义区域拖窗口"方案),
    // 但实测在便签这个自定义桌面层级的窗口上彻底失效——调用本身没出错、立刻正常返回,
    // 但窗口是实打实一像素都不会跟着鼠标走,windowDidMove 一次都没触发过(加日志验证过)。
    // 不再追究 performDrag 为什么在这个窗口层级上失灵,换成最朴素的手动拖拽:
    // mouseDown 记一下起点,mouseDragged 里用鼠标位移量直接算新原点、setFrameOrigin 过去,
    // 不依赖系统的拖拽交接机制,自己全权控制,足够可靠。
    final class DragView: NSView {
        private var dragStartMouseScreenLocation: NSPoint = .zero
        private var dragStartWindowOrigin: NSPoint = .zero

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            NotificationCenter.default.post(name: .windowDragWillBegin, object: nil)
            dragStartMouseScreenLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = window.frame.origin
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - dragStartMouseScreenLocation.x
            let dy = current.y - dragStartMouseScreenLocation.y
            let candidate = NSRect(
                origin: NSPoint(x: dragStartWindowOrigin.x + dx, y: dragStartWindowOrigin.y + dy),
                size: window.frame.size
            )
            let safe = NoteWindowLayout.clampedDragFrame(
                candidate,
                mouseLocation: current,
                screens: NoteWindowLayout.currentScreens()
            )
            window.setFrameOrigin(safe.origin)
        }

        override func mouseUp(with event: NSEvent) {
            NotificationCenter.default.post(name: .windowDragDidEnd, object: nil)
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - 玻璃材质背景
//
// 踩过的坑记录一下,省得以后又绕回去:
// 1) macOS 26 的 NSGlassEffectView / SwiftUI `.glassEffect()` 效果最好,真实折射桌面内容,
//    但亮度跟"当前是否活跃窗口/活跃 App"绑定,便签很少真的是活跃窗口,所以大部分时间是暗的。
// 2) 改用 NSVisualEffectView + state=.active 想绕开这个限制,结果在便签这个自定义的桌面层级
//    (低于普通窗口、高于桌面图标层)上,.behindWindow 的实时背景采样根本不生效,比原来还差——
//    这个非标准窗口层级看来是 NSVisualEffectView 的 behindWindow 模糊说不支持的场景,
//    NSGlassEffectView 反而在这个层级上工作正常。
// 结论:退回 NSGlassEffectView(新系统)/ NSVisualEffectView(旧系统兜底),接受"切到别的 App
// 时玻璃会暗一点"这个苹果系统级限制,这是目前这个窗口层级下唯一能稳定出效果的方案。
/// NSGlassEffectView 在便签这种桌面层、常年不是 key window 的窗口上有个已知问题
/// (Apple 开发者论坛上有人报过同样场景的 bug):背景采样会缓存住不刷新,新打开的便签
/// 刚显示时玻璃是一份镜像错位的旧缓存花纹,直到窗口变成 key(点一下)才会变成正常的实时模糊。
/// 试过强制 isKeyWindow 常驻 true 想绕开,结果玻璃直接变成一块不透明纯黑——说明骗不过去。
/// 退而求其次:定期整个重建一次 NSGlassEffectView,让它每次都用"刚创建"这个正确的状态重新采样,
/// 用重建的开销换一次次刷新掉那份坏缓存,肉眼看不出重建的瞬间(玻璃内容本来就是静态模糊)。
final class RefreshingGlassContainer: NSView {
    private var timer: Timer?
    private var isDragging = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        guard window != nil else { return }
        rebuildGlass()
        #if compiler(>=6.2)
        // 仅在 macOS 26+ 使用 NSGlassEffectView 时才定期重建刷新缓存;
        // 旧系统使用 NSVisualEffectView,只需创建一次,避免无谓 CPU 消耗与闪烁。
        if #available(macOS 26.0, *) {
            timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
                guard let self, !self.isDragging else { return }
                self.rebuildGlass()
            }
            NotificationCenter.default.addObserver(self, selector: #selector(dragWillBegin), name: .windowDragWillBegin, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(dragDidEnd), name: .windowDragDidEnd, object: nil)
        }
        #endif
    }

    @objc private func dragWillBegin() { isDragging = true }
    @objc private func dragDidEnd() { isDragging = false }

    deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func rebuildGlass() {
        subviews.forEach { $0.removeFromSuperview() }
        let child: NSView
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = 16
            // 配合 window.hasShadow = false 彻底消除 borderless 窗口的 1px 纯黑外环；
            // 使用 .darkAqua + 极轻暗 Tint 让玻璃既通透又保障白字清晰可读。
            g.appearance = NSAppearance(named: .darkAqua)
            g.style = .clear
            g.tintColor = NSColor(white: 0.05, alpha: 0.16)
            child = g
        } else {
            child = makeLegacyGlassView()
        }
        #else
        child = makeLegacyGlassView()
        #endif
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
            child.topAnchor.constraint(equalTo: topAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeLegacyGlassView() -> NSVisualEffectView {
        // macOS 26 以下没有 NSGlassEffectView:退回 Apple 专门给 HUD/Now Playing 这类
        // 悬浮控件用的 .hudWindow 材质(不是 .popover),这是公开 API 里最接近的系统材质。
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
}

struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { RefreshingGlassContainer() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// 试过"自己截屏+本地高斯模糊"替代系统玻璃(绕开 NSGlassEffectView 依赖窗口 key 状态的限制),
// 实现本身没问题,但依赖"屏幕录制"系统权限——实测这台机器上锁屏/睡眠后,系统会把
// 所有 App(不只是便签)的屏幕录制权限整体重置关掉,导致效果频繁失效,不是代码能控制的,
// 已经放弃这个方向,退回不需要任何额外权限的系统玻璃方案。

/// 皮肤用的玻璃:跟 GlassBackground 的区别是 .withinWindow——跟窗口内部的皮肤色块/图片混合,
/// 而不是透出桌面壁纸,这样选中的配色/图片才真的看得见。
struct SkinGlassOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .withinWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 便签背景:纸张纹理图片(平铺,不是纯色)/用户自选图片/经典透窗玻璃。
/// "跟随系统"皮肤读 colorScheme,系统切深色模式时自动换成深色纸,不用手动切换。
struct NoteSkinBackground: View {
    @ObservedObject var skin = AppSkinStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let tone = skin.preset.paperTone(dark: colorScheme == .dark) {
                Image(nsImage: PaperTexture.image(for: tone))
                    .resizable(resizingMode: .tile)
                SkinGlassOverlay().opacity(tone.isDark ? 0.03 : 0.12)
            } else if skin.preset == .custom, let path = skin.customImagePath,
                      let nsImage = NSImage(contentsOfFile: path) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                SkinGlassOverlay().opacity(0.4)
            } else {
                GlassBackground()
                // 极柔的对比度托底，搭配 macOS 26+ 原生 NSGlassEffectView 微暗 tint 保障文字清晰，
                // 同时在 macOS 13–25 的 NSVisualEffectView 兜底上保持稳定可读。
                Color.black.opacity(0.06)
            }
        }
    }
}

// MARK: - 拖拽排序(分组就是项目:拖到某个事项/项目标题上,顺带把归属项目也改掉)

struct ItemDropDelegate: DropDelegate {
    let targetId: UUID
    @Binding var draggingId: UUID?
    let model: NoteViewModel

    /// 拖拽过程中 dropEntered 会因为鼠标的微小抖动被反复触发——如果每次都直接改数组,
    /// 上一次的 UI 刷新还没完成、下一次改动就杀到,SwiftUI 里按下标读取的 Binding
    /// 可能读到一个已经变短的数组而越界崩溃。这里做两件事堵住它:
    /// 1) 位置没变就直接跳过,不做无意义的改动;
    /// 2) 真正的改动放到下一个 run loop 再执行,让 SwiftUI 有机会先把上一帧渲染完。
    func dropEntered(info: DropInfo) {
        guard let dragging = draggingId, dragging != targetId,
              model.note.items.firstIndex(where: { $0.id == dragging }) != nil,
              let to = model.note.items.firstIndex(where: { $0.id == targetId }) else { return }
        let targetProjectId = model.note.items[to].projectId
        DispatchQueue.main.async {
            guard let from = model.note.items.firstIndex(where: { $0.id == draggingId }),
                  let to = model.note.items.firstIndex(where: { $0.id == targetId }) else { return }
            withAnimation(.easeInOut(duration: 0.15)) {
                model.note.items[from].projectId = targetProjectId
                if from != to {
                    model.note.items.move(fromOffsets: IndexSet(integer: from),
                                          toOffset: to > from ? to + 1 : to)
                }
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { draggingId = nil; return true }
}

/// 拖到某个项目的标题行上:只改归属项目,不强制挪动位置(方便丢进一个当前是空的项目)
struct ProjectHeaderDropDelegate: DropDelegate {
    let projectId: UUID?
    @Binding var draggingId: UUID?
    let model: NoteViewModel

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingId,
              model.note.items.firstIndex(where: { $0.id == dragging }) != nil else { return }
        DispatchQueue.main.async {
            guard let from = model.note.items.firstIndex(where: { $0.id == draggingId }) else { return }
            withAnimation(.easeInOut(duration: 0.15)) {
                model.note.items[from].projectId = projectId
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { draggingId = nil; return true }
}

// MARK: - 截止日期选择弹窗(本周 / 下周)

struct DuePickerView: View {
    let hasDue: Bool
    let onSelect: (Date?) -> Void
    @State private var customDate: Date

    init(initial: Date?, onSelect: @escaping (Date?) -> Void) {
        self.hasDue = initial != nil
        self.onSelect = onSelect
        _customDate = State(initialValue: initial ?? DateHelper.dayOffset(1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("截止时间")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if hasDue {
                    Button("清除") { onSelect(nil) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                }
            }

            let thisWeek = DateHelper.thisWeekOptions()
            if !thisWeek.isEmpty {
                optionSection("本周", thisWeek)
            }
            optionSection("下周", DateHelper.nextWeekOptions())

            Divider()

            HStack(spacing: 8) {
                DatePicker("", selection: $customDate,
                           displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                Spacer()
                Button("确定") { onSelect(customDate) }
                    .keyboardShortcut(.defaultAction)
            }
            Text("统一在当天 17:00 提醒(下班前);自定义可改时间")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(14)
        .frame(width: 292)
    }

    private func optionSection(_ title: String, _ options: [(label: String, date: Date)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4),
                      spacing: 6) {
                ForEach(options, id: \.label) { option in
                    Button(action: { onSelect(option.date) }) {
                        Text(option.label)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.primary.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - 优先级选择弹窗

struct PriorityPickerView: View {
    let current: Int
    let colorFor: (Int) -> Color
    let onSelect: (Int) -> Void

    private let options: [(Int, String)] = [(0, "P0 紧急"), (1, "P1 重要"), (2, "P2 普通")]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(options, id: \.0) { priority, label in
                Button(action: { onSelect(priority) }) {
                    HStack(spacing: 8) {
                        Image(systemName: priority < 2 ? "flag.fill" : "flag")
                            .font(.system(size: 11))
                            .foregroundColor(priority < 2 ? colorFor(priority) : .secondary)
                            .frame(width: 16)
                        Text(label)
                            .font(.system(size: 12))
                            .foregroundColor(.primary)
                        Spacer()
                        if priority == current {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 150)
    }
}

// MARK: - 便签界面

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct NoteView: View {
    @ObservedObject var model: NoteViewModel
    weak var hostWindow: NSWindow? = nil
    @FocusState private var focusedItem: UUID?
    @State private var pickerItemId: UUID?
    @State private var priorityPickerItemId: UUID?
    @State private var projectPickerItemId: UUID?
    @State private var showingAddPicker = false
    @State private var hovering = false
    @State private var draggingId: UUID?
    @State private var now = Date()
    /// 刚勾选完成的事项:先停留一小会儿再隐藏,来得及撤销误勾
    @State private var recentlyCompleted: Set<UUID> = []
    @State private var showCompleted = false
    /// 新增事项后滚动到它(超出可视区域时自动滚到底)
    @State private var scrollTarget: UUID?
    @State private var contentHeight: CGFloat = 0
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var projectStore = ProjectStore.shared
    @ObservedObject private var skin = AppSkinStore.shared
    @ObservedObject private var badgePrefs = RowBadgePrefs.shared
    /// 鼠标当前悬停的行(按钮只在对应行上显示)
    @State private var hoveredRowId: UUID?
    /// 点分组标题折叠/展开(只影响当前这次打开窗口的显示,不持久化——跟"已完成"折叠一个逻辑)
    @State private var collapsedProjectIds: Set<UUID> = []
    /// 手动展开了备注输入框、但还没写内容的事项(写了内容的不需要在这里记,靠内容非空就常驻展示)
    @State private var noteExpandedIds: Set<UUID> = []
    @State private var backspaceMonitor: Any?
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    /// 文字颜色(.primary/.secondary)跟的是系统当前的浅色/深色模式,不是便签背景的深浅——
    /// 选了固定的"深色"皮肤但系统还在浅色模式下,文字会按浅色模式渲染成黑色,在深色背景上糊成一片,
    /// 反过来"米白纸"配系统深色模式文字会变白、糊在浅色背景上。固定色调的皮肤必须连带强制文字的
    /// 浅色/深色外观,不能依赖系统实际设置;"跟随系统"和"经典玻璃"本来就该跟系统一致,不用强制。
    private var forcedColorScheme: ColorScheme? {
        switch skin.preset {
        case .cream, .kraft, .mint: return .light
        case .charcoal: return .dark
        // 经典玻璃现在固定压暗桌面壁纸来保清晰度(见 NoteSkinBackground 的黑色遮罩),
        // 背景已经不会很亮了,文字跟着强制用深色模式的白字,不再跟着系统浅色模式变黑字,
        // 不然遇到系统浅色模式时黑字压在暗色玻璃上反而看不清。
        case .classic: return .dark
        case .auto, .custom: return nil
        }
    }

    var body: some View {
        card
            .preferredColorScheme(forcedColorScheme)
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
            }
            .onReceive(timer) { now = $0 }
            .onAppear { installBackspaceMonitor() }
            .onDisappear {
                if let backspaceMonitor { NSEvent.removeMonitor(backspaceMonitor) }
                backspaceMonitor = nil
            }
    }

    /// 事项输入框已经是空的时,再按一次删除键就直接删掉这一行(焦点回到上一行末尾),
    /// 跟备忘录/提醒事项的习惯一致。SwiftUI 的 TextField 没有暴露"按键时文字是否已空"的回调,
    /// 只能用 NSEvent 本地监听器在文字真正被清空后拦截下一次退格。
    private func installBackspaceMonitor() {
        guard backspaceMonitor == nil else { return }
        backspaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // 仅响应当前便签窗口的退格事件,防止在设置/项目管理或其他便签窗口内误删本窗口事项
            guard let hostWindow, event.window === hostWindow,
                  event.keyCode == 51,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  let id = focusedItem,
                  let i = model.note.items.firstIndex(where: { $0.id == id }),
                  model.note.items[i].text.isEmpty,
                  model.note.items.count > 1 else { return event }
            let previous = i > 0 ? model.note.items[i - 1].id : nil
            model.removeItem(id)
            focusedItem = previous
            return nil
        }
    }

    /// 便签卡片背景:统一走 `NoteSkinBackground`(NSVisualEffectView,`state = .active`)。
    /// 试过苹果最新的 `.glassEffect()` SwiftUI API,视觉效果更好,但它的亮度跟真实的窗口/App
    /// 激活状态绑定,便签常驻桌面层、很少真的是"当前活跃窗口",导致玻璃几乎一直是暗的——不
    /// 适合这种常驻小组件的场景,所以退回更可靠的 NSVisualEffectView 方案(见 GlassBackground 注释)。
    private var usesNativeLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    private var classicTextShadowColor: Color {
        skin.preset == .classic ? Color.black.opacity(0.28) : .clear
    }

    @ViewBuilder
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            header
            Group {
                if model.note.isChecklist {
                    checklist
                } else {
                    editor
                }
            }
        }
        .background(
            ZStack {
                NoteSkinBackground()
                if skin.preset != .classic {
                    LinearGradient(
                        colors: [Color.white.opacity(0.1), Color.white.opacity(0.0)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.0)],
                        startPoint: .top, endPoint: .init(x: 0.5, y: 0.22)
                    )
                } else if !usesNativeLiquidGlass {
                    RadialGradient(
                        colors: [Color.white.opacity(0.12), Color.white.opacity(0.0)],
                        center: .topLeading, startRadius: 0, endRadius: 160
                    )
                }
            }
        )
        .clipShape(shape)
        .overlay(
            // 仅用一条极克制的 0.5pt 渐变内高光细线勾勒玻璃轮廓，无任何黑边。
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(skin.preset == .classic ? 0.28 : 0.36),
                        Color.white.opacity(skin.preset == .classic ? 0.08 : 0.08)
                    ],
                    startPoint: .top, endPoint: .bottom
                ),
                lineWidth: 0.5
            )
        )
    }

    /// 固定顶栏高度，消除悬停时 10pt ↔ 28pt 跳动导致的窗口高度抖动与误触越界
    private static let headerHeight: CGFloat = 26

    /// 期望窗口高度 = 清单内容 + 顶栏 + 底部缓冲
    private func pushHeight() {
        guard model.note.isChecklist else { return }
        model.onContentHeight?(contentHeight + Self.headerHeight + 4)
    }

    // MARK: 顶栏(悬停才显示按钮;整条区域可拖动窗口)

    private var header: some View {
        HStack(spacing: 10) {
            if model.note.isChecklist {
                Button(action: { showingAddPicker = true }) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.primary.opacity(0.72))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("添加事项")
                .popover(isPresented: $showingAddPicker, arrowEdge: .bottom) {
                    ProjectPickerView(current: nil) { projectId in
                        showingAddPicker = false
                        addItem(projectId: projectId)
                    }
                }
            }

            Spacer()

            // 低频操作:纯 icon + 悬停短提示;新建便签在菜单栏/程序坞里(⌘N)
            Button(action: { model.toggleChecklist() }) {
                Image(systemName: model.note.isChecklist ? "text.alignleft" : "checklist")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.primary.opacity(0.72))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("切换模式")

            Button(action: { model.onDelete?() }) {
                Image(systemName: "trash")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.primary.opacity(0.72))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("删除便签")
        }
        .opacity(hovering ? 1 : 0)
        .allowsHitTesting(hovering)
        .padding(.horizontal, 14)
        .frame(height: Self.headerHeight)
        .background(WindowDragArea())
    }

    // MARK: 文本模式

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if model.note.text.isEmpty {
                Text("写点什么…")
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
                    .padding(.top, 8)
                    .padding(.leading, 10)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $model.note.text)
                .font(.system(size: 15))
                .foregroundColor(.primary)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
        }
    }

    // MARK: 勾选清单(按项目分节 + 拖拽排序;项目就是分组,全局管理、跨便签复用)

    private struct ItemGroup: Identifiable {
        let id: UUID // 固定的占位 id(未分配项目)或项目 id
        let projectId: UUID?
        let items: [ChecklistItem]
    }

    private static let ungroupedId = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// 当前应该展示的事项(未完成的,或刚勾选、还在"反悔窗口"里的),按项目分节。
    /// 若某事项引用了已删除/无效的 projectId,统一兜底归入未分配项目,绝不让事项隐身丢失。
    private var visibleGroups: [ItemGroup] {
        let active = model.note.items.filter { !$0.isGroup && (!$0.done || recentlyCompleted.contains($0.id)) }
        let validIds = Set(projectStore.projects.map { $0.id })
        var groups: [ItemGroup] = []
        let ungrouped = active.filter { it in
            guard let pid = it.projectId else { return true }
            return !validIds.contains(pid)
        }
        if !ungrouped.isEmpty {
            groups.append(ItemGroup(id: Self.ungroupedId, projectId: nil, items: ungrouped))
        }
        for project in projectStore.projects {
            let items = active.filter { $0.projectId == project.id }
            guard !items.isEmpty else { continue }
            groups.append(ItemGroup(id: project.id, projectId: project.id, items: items))
        }
        return groups
    }

    private func itemBinding(_ id: UUID) -> Binding<ChecklistItem> {
        Binding(
            get: { model.note.items.first(where: { $0.id == id }) ?? ChecklistItem() },
            set: { newValue in
                if let i = model.note.items.firstIndex(where: { $0.id == id }) {
                    model.note.items[i] = newValue
                }
            }
        )
    }

    private var checklist: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let groups = visibleGroups
                    ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                        if let project = projectStore.project(group.projectId) {
                            projectHeaderRow(project, isFirst: idx == 0)
                        }
                        if group.projectId == nil || !collapsedProjectIds.contains(group.projectId!) {
                            ForEach(group.items) { item in
                                checklistRow(itemBinding(item.id)).id(item.id)
                            }
                        }
                    }

                    if completedCount > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.10))
                            .frame(height: 0.5)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .opacity(hovering || showCompleted ? 1 : 0.6)

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) { showCompleted.toggle() }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: showCompleted ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .frame(width: 12)
                                Text("已完成 \(completedCount)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                Spacer(minLength: 0)
                            }
                            .foregroundColor(.primary.opacity(0.62))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(hovering || showCompleted ? 1 : 0.85)
                        .allowsHitTesting(true)
                        .help(showCompleted ? "收起已完成" : "展开已完成")

                        if showCompleted {
                            ForEach(completedItemsGrouped) { group in
                                if let label = group.label {
                                    Text(label)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.primary.opacity(0.45))
                                        .padding(.leading, 24)
                                        .padding(.top, 5)
                                        .padding(.bottom, 1)
                                }
                                ForEach(group.items) { item in
                                    completedRow(item)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 0)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                })
            }
            .onPreferenceChange(ContentHeightKey.self) { h in
                contentHeight = h
                pushHeight()
            }
            .onChange(of: scrollTarget) { target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(target, anchor: .bottom)
                }
                scrollTarget = nil
            }
        }
    }

    private var completedCount: Int {
        model.note.items.filter { $0.done && !$0.isGroup }.count
    }

    private struct CompletedGroup: Identifiable {
        let id: UUID
        let label: String?
        let items: [ChecklistItem]
    }

    /// 已完成事项按所属项目归类展示(无效/孤立 projectId 兜底归入未分配),不然混在一起分不清是哪个项目的
    private var completedItemsGrouped: [CompletedGroup] {
        let completed = model.note.items.filter { !$0.isGroup && $0.done && !recentlyCompleted.contains($0.id) }
        let validIds = Set(projectStore.projects.map { $0.id })
        var result: [CompletedGroup] = []
        let ungrouped = completed.filter { it in
            guard let pid = it.projectId else { return true }
            return !validIds.contains(pid)
        }
        if !ungrouped.isEmpty {
            result.append(CompletedGroup(id: Self.ungroupedId, label: nil, items: ungrouped))
        }
        for project in projectStore.projects {
            let items = completed.filter { $0.projectId == project.id }
            guard !items.isEmpty else { continue }
            result.append(CompletedGroup(id: project.id, label: project.name, items: items))
        }
        return result
    }

    /// 已完成事项行:沉在最下面,展示完成日期(精确到天),与未完成事项左槽严格对齐
    private func completedRow(_ item: ChecklistItem) -> some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 12, height: 1)

            Button(action: { model.toggleDone(item.id) }) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color(red: 0.22, green: 0.76, blue: 0.42).opacity(0.78))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("取消完成")

            Text(item.text.isEmpty ? "(未命名)" : item.text)
                .font(.system(size: 13))
                .strikethrough()
                .foregroundColor(.primary.opacity(0.52))
                .lineLimit(1)

            Spacer(minLength: 4)

            if hoveredRowId == item.id, let url = firstLink(in: item.text) {
                Button(action: { openLink(url) }) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.accentColor)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("在默认浏览器打开:\(url.absoluteString)")
            }

            if let date = history.lastCompletedAt(item.id) {
                Text(DateHelper.shortDate(date))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundColor(.primary.opacity(0.48))
            }

            if hoveredRowId == item.id {
                Button(action: { model.removeItem(item.id) }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.primary.opacity(0.55))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("删除")
            }
        }
        .padding(.vertical, 3.5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hoveredRowId == item.id ? Color.primary.opacity(0.06) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredRowId = item.id }
            else if hoveredRowId == item.id { hoveredRowId = nil }
        }
    }

    /// 某个项目在本便签内的完成进度
    private func projectStats(_ projectId: UUID) -> (done: Int, total: Int) {
        let items = model.note.items.filter { !$0.isGroup && $0.projectId == projectId }
        return (items.filter { $0.done }.count, items.count)
    }

    /// 拖动手柄:始终占 12pt 宽度(与上方分组箭头严格同宽对齐),悬停时用透明度渐显避免文字跳动。
    @ViewBuilder
    private func dragHandle(_ id: UUID) -> some View {
        let visible = hoveredRowId == id
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9, weight: .medium))
            .foregroundColor(.primary.opacity(0.42))
            .frame(width: 12, height: 16)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .onDrag {
                draggingId = id
                return NSItemProvider(object: id.uuidString as NSString)
            }
            .help("拖动排序")
    }

    /// 项目标题行:左槽箭头(12pt) + 项目色点(带柔和高光细边,彩色壁纸上清晰立体) + 标题 + 等宽进度计数
    @ViewBuilder
    private func projectHeaderRow(_ project: Project, isFirst: Bool = false) -> some View {
        let stats = projectStats(project.id)
        let collapsed = collapsedProjectIds.contains(project.id)
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.primary.opacity(0.62))
                .rotationEffect(.degrees(collapsed ? 0 : 90))
                .frame(width: 12, height: 16)
            Circle()
                .fill(ProjectPalette.color(project.colorIndex))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.18), radius: 1, y: 0.5)
                .frame(width: 8, height: 8)
                .frame(width: 16, height: 16)
            Text(project.name.isEmpty ? "未命名项目" : project.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.primary.opacity(0.95))
                .shadow(color: classicTextShadowColor, radius: 0.6, x: 0, y: 0.5)
            if stats.total > 0 {
                Text("\(stats.done)/\(stats.total)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.primary.opacity(0.55))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.top, isFirst ? 0 : 10)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                if collapsed { collapsedProjectIds.remove(project.id) }
                else { collapsedProjectIds.insert(project.id) }
            }
        }
        .onDrop(of: [UTType.text], delegate: ProjectHeaderDropDelegate(
            projectId: project.id, draggingId: $draggingId, model: model))
    }

    @ViewBuilder
    private func checklistRow(_ item: Binding<ChecklistItem>) -> some View {
        let itemValue = item.wrappedValue
        let noteVisible = !itemValue.note.isEmpty || noteExpandedIds.contains(itemValue.id)
        let isHovered = hoveredRowId == itemValue.id

        VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .center, spacing: 6) {
            dragHandle(itemValue.id)

            Button(action: { toggleDoneWithDelay(itemValue) }) {
                Image(systemName: itemValue.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundColor(itemValue.done ? Color(red: 0.22, green: 0.76, blue: 0.42)
                                                    : .primary.opacity(0.62))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)

            // 单行显示,超出的部分用省略号截断,悬停可看全文
            TextField("事项…", text: item.text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .strikethrough(itemValue.done)
                .foregroundColor(textColor(itemValue))
                .shadow(color: classicTextShadowColor, radius: 0.6, x: 0, y: 0.5)
                .focused($focusedItem, equals: itemValue.id)
                .onSubmit {
                    model.syncTitleIfNeeded(itemValue.id)
                    addItem(after: itemValue.id)
                }
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .allowsHitTesting(false)
                        .help(itemValue.text)
                )

            // 事项里带链接时,悬停显示一个可点击的小图标,用默认浏览器打开
            if isHovered, let url = firstLink(in: itemValue.text) {
                Button(action: { openLink(url) }) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.accentColor)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("在默认浏览器打开:\(url.absoluteString)")
            }

            if badgePrefs.showPriority, isHovered {
                Button(action: { priorityPickerItemId = itemValue.id }) {
                    Image(systemName: itemValue.priority < 2 ? "flag.fill" : "flag")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(flagColor(itemValue))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("优先级")
            }

            if badgePrefs.showProjectTag {
                if let project = projectStore.project(itemValue.projectId) {
                    Button(action: { projectPickerItemId = itemValue.id }) {
                        Text(project.name.isEmpty ? "未命名项目" : project.name)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ProjectPalette.color(project.colorIndex)))
                    }
                    .buttonStyle(.plain)
                    .help("项目:\(project.name)")
                } else if isHovered {
                    Button(action: { projectPickerItemId = itemValue.id }) {
                        Image(systemName: "folder")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.primary.opacity(0.62))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("项目")
                }
            }

            if badgePrefs.showDueDate {
                if let due = itemValue.due {
                    let overdue = due < now && !itemValue.done
                    Button(action: { pickerItemId = itemValue.id }) {
                        Text(DateHelper.dueLabel(due, now: now))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(overdue ? .white : priorityColor(itemValue.priority))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(overdue ? Color.red.opacity(0.85)
                                                       : priorityColor(itemValue.priority).opacity(0.18))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(DateHelper.fullText(due))
                } else if isHovered {
                    Button(action: { pickerItemId = itemValue.id }) {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.primary.opacity(0.62))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("截止时间")
                }
            }

            if noteVisible || isHovered {
                Button(action: {
                    if noteExpandedIds.contains(itemValue.id) {
                        noteExpandedIds.remove(itemValue.id)
                    } else {
                        noteExpandedIds.insert(itemValue.id)
                    }
                }) {
                    Image(systemName: itemValue.note.isEmpty ? "note.text" : "note.text.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(itemValue.note.isEmpty ? .primary.opacity(0.62) : .accentColor)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("备注")
            }

            if isHovered {
                Button(action: { model.removeItem(itemValue.id) }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.primary.opacity(0.55))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("删除")
            }
        }
        // 弹窗挂在整行(而不是那个只在悬停时才存在的小图标)上——点击打开弹窗时,该行的悬停态
        // 可能被短暂清空,若锚点挂在会随悬停消失的按钮上,SwiftUI 会把刚打开的弹窗立刻自动关闭。
        .popover(isPresented: pickerBinding(itemValue.id), arrowEdge: .bottom) {
            DuePickerView(initial: itemValue.due) { due in
                model.setDue(itemValue.id, due: due)
                pickerItemId = nil
            }
        }
        .popover(isPresented: priorityPickerBinding(itemValue.id), arrowEdge: .bottom) {
            PriorityPickerView(current: itemValue.priority, colorFor: priorityColor) { p in
                model.setPriority(itemValue.id, p)
                priorityPickerItemId = nil
            }
        }
        .popover(isPresented: projectPickerBinding(itemValue.id), arrowEdge: .bottom) {
            ProjectPickerView(current: itemValue.projectId) { projectId in
                model.setProject(itemValue.id, projectId)
                projectPickerItemId = nil
            }
        }

        if noteVisible {
            TextField("备注…", text: item.note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...4)
                .foregroundColor(.primary.opacity(0.75))
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .padding(.leading, 40)
        }
        }
        .padding(.vertical, 4.5)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredRowId = itemValue.id }
            else if hoveredRowId == itemValue.id { hoveredRowId = nil }
        }
        .onDrop(of: [UTType.text], delegate: ItemDropDelegate(
            targetId: itemValue.id, draggingId: $draggingId, model: model))
    }

    /// 优先级配色:P0 红 / P1 橙(比系统橙更饱和清晰)/ P2 跟随正文颜色
    private func priorityColor(_ priority: Int) -> Color {
        switch priority {
        case 0: return Color(red: 0.92, green: 0.22, blue: 0.20)
        case 1: return Color(red: 0.95, green: 0.55, blue: 0.05)
        default: return .primary
        }
    }

    /// 事项文字颜色:完成置灰;否则按优先级着色
    private func textColor(_ item: ChecklistItem) -> Color {
        item.done ? .secondary : priorityColor(item.priority)
    }

    private func flagColor(_ item: ChecklistItem) -> Color {
        item.priority < 2 ? priorityColor(item.priority) : .secondary.opacity(0.7)
    }

    /// 事项文字里第一个能识别出的链接(http/https,也认没写协议头的裸域名)
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private func firstLink(in text: String) -> URL? {
        guard !text.isEmpty, let detector = Self.linkDetector else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, range: range)?.url
    }

    private func openLink(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    private func toggleDoneWithDelay(_ item: ChecklistItem) {
        let completing = !item.done
        model.toggleDone(item.id)
        if completing {
            recentlyCompleted.insert(item.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                withAnimation(.easeOut(duration: 0.3)) {
                    _ = recentlyCompleted.remove(item.id)
                }
            }
        } else {
            recentlyCompleted.remove(item.id)
        }
    }

    private func pickerBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { pickerItemId == id },
            set: { if !$0 && pickerItemId == id { pickerItemId = nil } }
        )
    }

    private func priorityPickerBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { priorityPickerItemId == id },
            set: { if !$0 && priorityPickerItemId == id { priorityPickerItemId = nil } }
        )
    }

    private func projectPickerBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { projectPickerItemId == id },
            set: { if !$0 && projectPickerItemId == id { projectPickerItemId = nil } }
        )
    }

    /// 按回车继续列表时触发:新事项沿用上一条的项目归属,不用每行都重新选
    private func addItem(after id: UUID? = nil) {
        var new = ChecklistItem()
        var insertAt = model.note.items.count
        if let id, let i = model.note.items.firstIndex(where: { $0.id == id }) {
            new.projectId = model.note.items[i].projectId
            insertAt = i + 1
        }
        model.note.items.insert(new, at: insertAt)
        DispatchQueue.main.async {
            focusedItem = new.id
            scrollTarget = new.id
        }
    }

    /// 点击顶栏"+"新增事项:先在弹出框里选择归属项目,再创建
    private func addItem(projectId: UUID?) {
        var new = ChecklistItem()
        new.projectId = projectId
        model.note.items.append(new)
        DispatchQueue.main.async {
            focusedItem = new.id
            scrollTarget = new.id
        }
    }
}

// MARK: - 桌面层窗口

// 试过两种"让玻璃一直处于激活渲染状态"的路子,都废弃了:
// 1) NSWindow 子类硬说自己是 key window(override isKeyWindow 直接返回 true)——
//    玻璃直接变成一块纯黑,因为是假的,NSGlassEffectView 查的是真实系统状态,骗不过去。
// 2) 换成 NSPanel(.nonactivatingPanel)真的调用 makeKey() 拿到货真价实的 key 状态——
//    结果实测会真的抢用户键盘/鼠标焦点,导致用户在别的 App 输入框里打字都打不进去。
//    "不激活 App 但抢 key 状态"这件事在实际系统行为里并不是真正隔离的,放弃这个方向。
// 回到最朴素的 NSWindow,只接受"没点过时玻璃效果弱一点,点一下才完全到位"这个限制。
final class NoteWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class NoteWindowController: NSWindowController, NSWindowDelegate {
    let model: NoteViewModel
    /// 窗口高度跟随内容自适应;用户手动调整过后停止(本次运行内)
    private var autoFitHeight = true

    init(model: NoteViewModel) {
        self.model = model
        let note = model.note
        let savedRect = NSRect(x: note.x, y: note.y, width: note.w, height: note.h)
        let initialRect = NoteWindowLayout.clampedFrame(
            savedRect,
            screens: NoteWindowLayout.currentScreens(),
            topMarginOnClamp: 16
        )
        let window = NoteWindow(
            contentRect: initialRect,
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        // 关键:层级设为"普通窗口层 - 1"——低于一切应用窗口(永远不会盖住别的窗口),
        // 但高于 Dock 的"点按墙纸显示桌面"热区。若用桌面图标层,Dock 会把便签区域当成
        // 裸露墙纸,吞掉全部鼠标点击(Sonoma 及之后的系统行为)。
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        // 关闭系统窗口阴影：macOS 26/27 下 borderless 透明圆角窗口开启 hasShadow 会沿着
        // 透明边缘描出一圈刺眼的 1px 纯黑硬框；改用 SwiftUI 内高光细线勾勒精致轮廓。
        window.hasShadow = false
        // 不用"背景拖拽移动窗口"——它会抢走清单事项的拖拽手势;移动窗口走顶栏专用拖拽区
        window.isMovableByWindowBackground = false
        window.minSize = NoteWindowLayout.minSize
        window.contentView = NSHostingView(rootView: NoteView(model: model, hostWindow: window))
        super.init(window: window)
        window.delegate = self
        if initialRect != savedRect {
            persistFrame()
        }
        model.onContentHeight = { [weak self] h in self?.fitHeight(h) }
        // 拖窗口的时候 windowDidMove 每移动一点就会触发一次,之前每次都直接写 model.note.x/y,
        // 而这个属性是 @Published 的、写一下就会触发整个便签卡片重新渲染一遍——
        // 玻璃皮肤现在渲染更重了(阴影描边、定期重建背景),密集触发导致主线程跟不上拖拽节奏,
        // 表现就是"拖一下就卡住"。改成拖拽过程中只记位置、不写进 model,松手那一刻再写一次。
        NotificationCenter.default.addObserver(self, selector: #selector(dragWillBegin), name: .windowDragWillBegin, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dragDidEnd), name: .windowDragDidEnd, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensDidChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private var isDraggingWindow = false
    @objc private func dragWillBegin() { isDraggingWindow = true }
    @objc private func dragDidEnd() {
        isDraggingWindow = false
        ensureOnScreen(persist: true, animate: true)
    }
    @objc private func screensDidChange() {
        ensureOnScreen(persist: true, topMarginOnClamp: 16, animate: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 确保窗口落在屏幕可见区内，避免顶边钻入菜单栏或外接屏拔出后窗口丢失
    func ensureOnScreen(persist: Bool = true, topMarginOnClamp: CGFloat = 0, animate: Bool = false) {
        guard let window else { return }
        let current = window.frame
        let safe = NoteWindowLayout.clampedFrame(
            current,
            screens: NoteWindowLayout.currentScreens(),
            topMarginOnClamp: topMarginOnClamp
        )
        let moved = abs(safe.origin.x - current.origin.x) > 0.5
            || abs(safe.origin.y - current.origin.y) > 0.5
            || abs(safe.width - current.width) > 0.5
            || abs(safe.height - current.height) > 0.5
        if moved {
            window.setFrame(safe, display: true, animate: animate)
        }
        if persist {
            persistFrame()
        }
    }

    /// 供「归位所有便签」菜单使用：安全钳位后平滑移动到指定位置并落盘
    func moveToFrame(_ frame: NSRect, persist: Bool = true) {
        guard let window else { return }
        let safe = NoteWindowLayout.clampedFrame(
            frame,
            screens: NoteWindowLayout.currentScreens(),
            topMarginOnClamp: 16
        )
        window.setFrame(safe, display: true, animate: true)
        if persist {
            persistFrame()
        }
    }

    /// 高度贴合内容,顶边保持不动(Cocoa 坐标原点在左下,需要同步挪 y),并严格约束在屏幕可见区内
    private func fitHeight(_ contentHeight: CGFloat) {
        guard autoFitHeight, let window, !window.inLiveResize else { return }
        let target = min(max(contentHeight, NoteWindowLayout.minSize.height), 680)
        var f = window.frame
        if abs(f.height - target) > 4 {
            f.origin.y += f.height - target
            f.size.height = target
        }
        let clamped = NoteWindowLayout.clampedFrame(f, screens: NoteWindowLayout.currentScreens())
        let changed = abs(clamped.origin.x - window.frame.origin.x) > 0.5
            || abs(clamped.origin.y - window.frame.origin.y) > 0.5
            || abs(clamped.height - window.frame.height) > 0.5
        guard changed else { return }
        window.setFrame(clamped, display: true, animate: false)
        persistFrame()
    }

    private func persistFrame() {
        guard let f = window?.frame else { return }
        model.note.x = f.origin.x
        model.note.y = f.origin.y
        model.note.w = f.size.width
        model.note.h = f.size.height
    }

    func windowDidMove(_ notification: Notification) {
        guard !isDraggingWindow else { return }
        persistFrame()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        autoFitHeight = false // 用户手动调整过,尊重手动高度
        ensureOnScreen(persist: true)
    }
}
