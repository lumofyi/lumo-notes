import AppKit
import SwiftUI

// MARK: - 应用主体

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var controllers: [UUID: NoteWindowController] = [:]
    private var historyController: HistoryWindowController?
    private var projectController: ProjectWindowController?
    private var loginController: LoginWindowController?
    private var aboutController: AboutWindowController?
    private var changelogController: ChangelogWindowController?
    private var settingsController: SettingsWindowController?
    private var onboardingController: OnboardingWindowController?
    private var allNotesHidden = false
    private var updateCheckTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 临时调试:记录应用实际收到的鼠标/键盘事件
        if ProcessInfo.processInfo.environment["XZ_DEBUG"] != nil {
            let logURL = URL(fileURLWithPath: "/tmp/xiangzi-debug.log")
            func dbg(_ s: String) {
                let line = "\(Date()) \(s)\n"
                if let h = try? FileHandle(forWritingTo: logURL) {
                    h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
                } else {
                    try? line.write(to: logURL, atomically: true, encoding: .utf8)
                }
            }
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { e in
                dbg("event=\(e.type == .leftMouseDown ? "mouseDown" : "keyDown") window=\(e.window != nil) loc=\(e.locationInWindow)")
                return e
            }
            dbg("launched")
        }
        AppFiles.migrateLegacyUserDefaultsIfNeeded()
        setupMainMenu()
        AuthStore.shared.loadFromKeychain()
        HistoryStore.shared.load()
        ProjectStore.shared.load()
        NoteStore.shared.load()
        GroupToProjectMigration.run()
        NotificationCenter.default.addObserver(
            self, selector: #selector(notesDidReloadFromSync),
            name: .notesDidReloadFromSync, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(showLoginClicked),
            name: .openAccountLoginWindow, object: nil
        )
        if NoteStore.shared.notes.isEmpty {
            createNote()
        } else {
            for note in NoteStore.shared.notes {
                showWindow(for: note)
            }
        }
        CloudSyncManager.shared.start()
        showOnboardingIfNeeded()
        SelfUpdater.shared.announceIfUpdated()
        SelfUpdater.shared.checkAndHandle(manual: false)
        scheduleUpdateChecks()
    }

    // 应用第一次启动(整个生命周期只弹一次)的使用教程引导,已整合事项标签偏好开关,不再连环弹窗。
    private func showOnboardingIfNeeded() {
        let key = "hasShownOnboarding"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        NSApp.activate(ignoringOtherApps: true)
        onboardingController = OnboardingWindowController(onFinish: { [weak self] in
            self?.onboardingController = nil
        })
        onboardingController?.window?.makeKeyAndOrderFront(nil)
    }

    // 便签常驻桌面，启动时与每 12 小时自动静默检查简光自有服务器（app.lumofyi.com）更新
    private func scheduleUpdateChecks() {
        updateCheckTimer?.invalidate()
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 12 * 60 * 60, repeats: true) { _ in
            Task { @MainActor in
                SelfUpdater.shared.checkAndHandle(manual: false)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NoteStore.shared.saveNow()
        HistoryStore.shared.saveNow()
        ProjectStore.shared.saveNow()
    }

    private func setupMainMenu() {
        let main = NSMenu()

        // App 菜单(系统固定放最左边,标题会自动替换成应用名);
        // 常用但不常改的功能(设置/同步/皮肤/关于)直接摊平放在这里,不用再多点一层
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于简光.便签", action: #selector(showAboutClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(withTitle: "更新日志", action: #selector(showChangelogClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdatesClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(withTitle: "访问简光导航（lumofyi.com）", action: #selector(openLumoWebsiteClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(withTitle: "GitHub 开源仓库", action: #selector(openGitHubClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "简光账号：未登录…", action: #selector(showLoginClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.items.last?.tag = 9001
        appMenu.addItem(withTitle: "立即云同步", action: #selector(syncNowClicked), keyEquivalent: "")
        appMenu.items.last?.target = self
        appMenu.items.last?.tag = 9002
        appMenu.delegate = self
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(showSettingsClicked), keyEquivalent: ",")
        appMenu.items.last?.target = self

        // iCloud 同步:子菜单第一项常驻展示当前状态(灰字,不可点),第二项用来切换
        let syncItem = NSMenuItem()
        syncItem.title = "iCloud 同步"
        appMenu.addItem(syncItem)
        let syncMenu = NSMenu(title: "iCloud 同步")
        syncMenu.addItem(withTitle: "未同步", action: nil, keyEquivalent: "")
        syncMenu.addItem(NSMenuItem.separator())
        syncMenu.addItem(withTitle: "开启 iCloud 同步", action: #selector(toggleICloudClicked), keyEquivalent: "")
        syncMenu.items.last?.target = self
        syncMenu.delegate = self
        syncItem.submenu = syncMenu

        // 皮肤:直接列出预设,选中项打勾;"自定义图片…"打开设置窗口挑图
        let skinItem = NSMenuItem()
        skinItem.title = "皮肤"
        appMenu.addItem(skinItem)
        let skinMenu = NSMenu(title: "皮肤")
        for preset in SkinPreset.allCases where preset != .custom {
            let item = skinMenu.addItem(withTitle: preset.label, action: #selector(skinPresetClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
        }
        skinMenu.addItem(withTitle: "自定义图片…", action: #selector(showSettingsClicked), keyEquivalent: "")
        skinMenu.items.last?.target = self
        skinMenu.delegate = self
        skinItem.submenu = skinMenu

        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出简光.便签",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // 创建
        let createItem = NSMenuItem()
        createItem.title = "创建"
        main.addItem(createItem)
        let createMenu = NSMenu(title: "创建")
        createMenu.addItem(withTitle: "新建便签", action: #selector(newNoteClicked), keyEquivalent: "n")
        createMenu.items.last?.target = self
        createMenu.addItem(withTitle: "隐藏所有便签", action: #selector(toggleHideAllClicked), keyEquivalent: "")
        createMenu.items.last?.target = self
        createMenu.addItem(withTitle: "归位所有便签", action: #selector(recenterAllNotesClicked), keyEquivalent: "")
        createMenu.items.last?.target = self
        createMenu.addItem(NSMenuItem.separator())
        createMenu.addItem(withTitle: "项目管理", action: #selector(showProjectsClicked), keyEquivalent: "p")
        createMenu.items.last?.target = self
        createMenu.delegate = self
        createItem.submenu = createMenu

        // 生成周报(菜单栏顶层项必须带子菜单才会显示,所以做成只有一项的子菜单,
        // 效果等同于"直接点击":点开分类就能看到,子菜单里再点一下就打开周报窗口并自动生成)
        let reportItem = NSMenuItem()
        reportItem.title = "生成周报"
        main.addItem(reportItem)
        let reportMenu = NSMenu(title: "生成周报")
        reportMenu.addItem(withTitle: "打开本周周报", action: #selector(showHistoryClicked), keyEquivalent: "y")
        reportMenu.items.last?.target = self
        reportItem.submenu = reportMenu

        // 编辑(文本框剪切/拷贝/粘贴快捷键需要这些菜单项才能生效,如登录/周报里的输入框)
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(NSMenuItem.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.tag == 9002 {
            return AuthStore.shared.isLoggedIn
        }
        return true
    }

    // 主菜单打开前动态刷新状态(隐藏/显示文案、登录状态)
    func menuWillOpen(_ menu: NSMenu) {
        if let acctItem = menu.item(withTag: 9001) {
            acctItem.title = AuthStore.shared.isLoggedIn ? "简光账号：\(AuthStore.shared.displayName)…" : "登录简光账号…"
        }
        if let syncNowItem = menu.item(withTag: 9002) {
            syncNowItem.isEnabled = AuthStore.shared.isLoggedIn
        }
        switch menu.title {
        case "创建":
            menu.items[1].title = allNotesHidden ? "显示所有便签" : "隐藏所有便签"
        case "iCloud 同步":
            let enabled = AppFiles.isICloudEnabled
            menu.items[0].title = enabled ? "已开启" : "未开启"
            menu.items[2].title = enabled ? "关闭 iCloud 同步" : "开启 iCloud 同步"
        case "皮肤":
            let current = AppSkinStore.shared.preset
            for item in menu.items {
                guard let raw = item.representedObject as? String else { continue }
                item.state = (raw == current.rawValue) ? .on : .off
            }
        default:
            break
        }
    }

    // Dock 图标右键菜单;"隐藏所有便签"是便签自己的开关(orderOut 不是真正的窗口隐藏),
    // 系统自带的"显示所有窗口"找不回来,所以这里必须自带同一个开关的入口,否则点了"隐藏"就再也点不回来
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "新建便签", action: #selector(newNoteClicked), keyEquivalent: "")
        menu.addItem(withTitle: "项目管理", action: #selector(showProjectsClicked), keyEquivalent: "")
        menu.addItem(withTitle: "生成周报", action: #selector(showHistoryClicked), keyEquivalent: "")
        menu.addItem(withTitle: "简光账号与同步…", action: #selector(showLoginClicked), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: allNotesHidden ? "显示所有便签" : "隐藏所有便签",
                     action: #selector(toggleHideAllClicked), keyEquivalent: "")
        menu.addItem(withTitle: "归位所有便签", action: #selector(recenterAllNotesClicked), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    // 点击 Dock 图标:一张便签都没有就新建一张;便签都在但被"隐藏所有便签"藏起来了,
    // 点 Dock 图标应该直接恢复显示,而不是什么都不做
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controllers.isEmpty {
            createNote()
        } else if allNotesHidden {
            toggleHideAllClicked()
        }
        return true
    }

    @objc private func newNoteClicked() { createNote() }
    @objc private func showHistoryClicked() {
        if historyController == nil {
            historyController = HistoryWindowController()
        }
        NSApp.activate(ignoringOtherApps: true)
        historyController?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func showProjectsClicked() {
        if projectController == nil {
            projectController = ProjectWindowController()
        }
        NSApp.activate(ignoringOtherApps: true)
        projectController?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func showLoginClicked() {
        loginController?.close()
        let controller = LoginWindowController()
        loginController = controller
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func syncNowClicked() {
        CloudSyncManager.shared.syncNow(reason: .manual)
    }
    @objc private func notesDidReloadFromSync() {
        reconcileWindowsWithStore()
    }
    private func reconcileWindowsWithStore() {
        let storeNotes = NoteStore.shared.notes
        let liveIds = Set(storeNotes.map { $0.id })
        for (id, controller) in controllers where !liveIds.contains(id) {
            controller.close()
            controllers.removeValue(forKey: id)
        }
        for note in storeNotes {
            if let existing = controllers[note.id] {
                existing.model.applyRemoteNote(note)
            } else {
                showWindow(for: note)
                if allNotesHidden {
                    controllers[note.id]?.window?.orderOut(nil)
                }
            }
        }
    }
    @objc private func logoutClicked() {
        AuthStore.shared.logout()
    }
    @objc private func switchAccountClicked() {
        AuthStore.shared.logout()
        showLoginClicked()
    }
    @objc private func toggleHideAllClicked() {
        allNotesHidden.toggle()
        // 从 Dock 菜单这类后台入口触发时 App 并不是最前台,不先激活的话 orderFront
        // 只是改了窗口顺序、不会真正画到屏幕上,便签"显示"了但用户其实看不见
        if !allNotesHidden {
            NSApp.activate(ignoringOtherApps: true)
        }
        for controller in controllers.values {
            if allNotesHidden {
                controller.window?.orderOut(nil)
            } else {
                controller.window?.orderFront(nil)
            }
        }
    }
    @objc private func recenterAllNotesClicked() {
        if allNotesHidden {
            allNotesHidden = false
        }
        NSApp.activate(ignoringOtherApps: true)
        guard let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let ordered = controllers.values.sorted { a, b in
            a.model.note.id.uuidString < b.model.note.id.uuidString
        }
        for (idx, controller) in ordered.enumerated() {
            let size = controller.window?.frame.size ?? NSSize(width: controller.model.note.w, height: controller.model.note.h)
            let x = vis.minX + 60 + CGFloat(idx % 8) * 36
            let y = vis.maxY - 32 - size.height - CGFloat(idx % 8) * 28
            controller.moveToFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), persist: true)
            controller.window?.orderFront(nil)
        }
    }

    @objc private func showAboutClicked() {
        if aboutController == nil {
            aboutController = AboutWindowController()
        }
        NSApp.activate(ignoringOtherApps: true)
        aboutController?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func showChangelogClicked() {
        if changelogController == nil {
            changelogController = ChangelogWindowController()
        }
        NSApp.activate(ignoringOtherApps: true)
        changelogController?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func checkForUpdatesClicked() {
        Task { @MainActor in
            SelfUpdater.shared.checkAndHandle(manual: true)
        }
    }
    @objc private func showSettingsClicked() {
        if settingsController == nil {
            settingsController = SettingsWindowController()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func openLumoWebsiteClicked() {
        if let url = URL(string: "https://lumofyi.com") { NSWorkspace.shared.open(url) }
    }
    @objc private func openGitHubClicked() {
        if let url = URL(string: "https://github.com/lumofyi/lumo-notes") { NSWorkspace.shared.open(url) }
    }
    @objc private func toggleICloudClicked() {
        let next = !AppFiles.isICloudEnabled
        if next && !AppFiles.cloudDocsAvailable {
            let alert = NSAlert()
            alert.messageText = "无法开启 iCloud 同步"
            alert.informativeText = "这台电脑没有开启 iCloud 云盘,打开「系统设置 → Apple 账户 → iCloud」后再试"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        if AppFiles.setICloudEnabled(next) {
            NoteStore.shared.load()
            ProjectStore.shared.load()
            HistoryStore.shared.load()
        }
    }
    @objc private func skinPresetClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = SkinPreset(rawValue: raw) else { return }
        AppSkinStore.shared.preset = preset
    }

    private func createNote() {
        var note = Note()
        // 新便签在已有便签基础上错开一点,避免完全重叠
        let offset = CGFloat(controllers.count % 8) * 32
        if let screen = NSScreen.main {
            note.x = screen.visibleFrame.midX - 120 + offset
            note.y = screen.visibleFrame.midY - 40 - offset
        }
        NoteStore.shared.upsert(note)
        showWindow(for: note)
    }

    private func showWindow(for note: Note) {
        let model = NoteViewModel(note: note)
        let controller = NoteWindowController(model: model)
        model.onNew = { [weak self] in self?.createNote() }
        model.onDelete = { [weak self] in self?.deleteNote(id: note.id) }
        controllers[note.id] = controller
        controller.window?.orderFront(nil)
    }

    private func deleteNote(id: UUID) {
        if let note = NoteStore.shared.notes.first(where: { $0.id == id }) {
            let hasText = !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasItems = note.items.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if hasText || hasItems {
                let alert = NSAlert()
                alert.messageText = "确认删除这张便签？"
                alert.informativeText = "便签内仍有内容，删除后将同时清理其关联的系统提醒事项且无法撤销。"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "删除")
                alert.addButton(withTitle: "取消")
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            // 便签整个删除时,把它的系统提醒一起清理掉
            for item in note.items {
                if let rid = item.reminderId {
                    ReminderSync.shared.delete(id: rid)
                }
            }
        }
        controllers[id]?.close()
        controllers[id] = nil
        NoteStore.shared.remove(id: id)
    }
}

// MARK: - 入口

#if !TESTING
// 单实例保护:已有一个在运行就直接退出,避免出现两套重叠的便签窗口
if let bid = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
    if others.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
        exit(0)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular) // 常规应用:Dock 显示图标,方便确认运行状态
app.run()
#endif
