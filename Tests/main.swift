import Foundation

// 简光.便签 (Lumo Notes) 核心逻辑自动化测试套件
// 运行方式: bash Tests/run.sh

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    if condition() {
        passed += 1
        print("  ✅ \(message)")
    } else {
        failed += 1
        print("  ❌ \(message) (\(file):\(line))")
    }
}

print("=== 1. 数据模型与向后兼容解码 ===")
do {
    let legacyNoteJSON = #"{"id":"11111111-1111-1111-1111-111111111111","text":"旧数据"}"#.data(using: .utf8)!
    let note = try? AppFiles.makeDecoder().decode(Note.self, from: legacyNoteJSON)
    expect(note != nil, "旧版 Note 缺失字段可正常解码")
    expect(note?.text == "旧数据" && note?.w == 240 && note?.h == 200 && note?.isChecklist == false, "旧版 Note 默认尺寸与模式正确")

    let legacyItemJSON = #"{"text":"买牛奶"}"#.data(using: .utf8)!
    let item = try? AppFiles.makeDecoder().decode(ChecklistItem.self, from: legacyItemJSON)
    expect(item?.text == "买牛奶" && item?.priority == 2 && item?.done == false && item?.note == "", "旧版 ChecklistItem 默认值正确")

    let legacyProjectJSON = #"{"name":"产品"}"#.data(using: .utf8)!
    let proj = try? AppFiles.makeDecoder().decode(Project.self, from: legacyProjectJSON)
    expect(proj?.name == "产品" && proj?.archived == false && proj?.colorIndex == 0, "旧版 Project 默认未归档")
}

print("=== 2. 项目调色盘与排序/删除/孤立项目兜底 ===")
do {
    let c0 = ProjectPalette.color(0)
    let c20 = ProjectPalette.color(20)
    expect(c0 != c20, "超出调色盘数量时通过互质步长打散颜色避免相邻撞色")
    _ = ProjectPalette.color(-3) // 负索引不越界崩溃
    passed += 1
    print("  ✅ 负索引色盘安全取模不崩溃")

    // 清空状态前备份
    let store = ProjectStore.shared
    let pA = Project(name: "测试项目A", colorIndex: 0)
    let pB = Project(name: "测试项目B", colorIndex: 1)
    let pC = Project(name: "测试项目C", colorIndex: 2)
    let addedA = store.add(name: pA.name)
    let addedB = store.add(name: pB.name)
    let addedC = store.add(name: pC.name)
    expect(store.project(addedA.id)?.name == "测试项目A", "ProjectStore 可新增并按 ID 查询项目")

    store.rename(addedA.id, to: "测试项目A-改")
    expect(store.project(addedA.id)?.name == "测试项目A-改", "ProjectStore 支持重命名")

    store.setArchived(addedB.id, archived: true)
    expect(store.project(addedB.id)?.archived == true, "ProjectStore 支持归档")

    store.reorderActive(ids: [addedC.id, addedA.id])
    let activeNames = store.projects.filter { !$0.archived }.suffix(2).map { $0.name }
    expect(activeNames == ["测试项目C", "测试项目A-改"], "reorderActive 重排未归档项目且保留归档项")

    // 孤立项目兜底测试 + 删除广播同步内存测试
    var note = Note()
    note.isChecklist = true
    var itemInA = ChecklistItem()
    itemInA.text = "A 的事项"
    itemInA.projectId = addedA.id
    var orphanItem = ChecklistItem()
    orphanItem.text = "孤立事项"
    orphanItem.projectId = UUID() // 不存在的项目 ID
    note.items = [itemInA, orphanItem]
    let vm = NoteViewModel(note: note)

    // 切到文本再检查：孤立事项不应丢失
    vm.toggleChecklist()
    expect(vm.note.text.contains("孤立事项") && vm.note.text.contains("【测试项目A-改】"), "切换文本模式时孤立项目事项兜底保留且不丢")
    vm.toggleChecklist()
    expect(vm.note.items.count == 2, "文本切回清单后事项数量保持无损")

    // 删除项目 A，验证广播通知清空了 vm 内存里的 projectId
    var notified = false
    let observer = NotificationCenter.default.addObserver(forName: .projectDidDelete, object: nil, queue: .main) { n in
        if (n.object as? UUID) == addedA.id { notified = true }
    }
    store.remove(addedA.id)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    NotificationCenter.default.removeObserver(observer)
    expect(notified, "删除项目时广播 .projectDidDelete 通知")
    let stillHasA = vm.note.items.contains { $0.projectId == addedA.id }
    expect(!stillHasA, "打开便签的 NoteViewModel 收到删除通知后自动清空已删 projectId")

    store.remove(addedB.id)
    store.remove(addedC.id)
}

print("=== 3. 清单 ↔ 文本无损互转（保留已完成/优先级/日期） ===")
do {
    var note = Note()
    note.isChecklist = true
    var pending = ChecklistItem()
    pending.text = "重要待办"
    pending.priority = 0
    pending.due = DateHelper.dayOffset(1)
    let pendingId = pending.id

    var done = ChecklistItem()
    done.text = "已完成任务"
    done.done = true
    let doneId = done.id

    note.items = [pending, done]
    let vm = NoteViewModel(note: note)
    vm.toggleChecklist()
    expect(!vm.note.isChecklist && vm.note.text == "重要待办", "切到文本模式仅展示未完成事项")
    vm.toggleChecklist()
    let restoredPending = vm.note.items.first { $0.id == pendingId }
    let restoredDone = vm.note.items.first { $0.id == doneId }
    expect(restoredPending?.priority == 0 && restoredPending?.due != nil, "切回清单后保留原事项 ID、优先级与截止时间")
    expect(restoredDone?.done == true, "切回清单后保留已完成事项")
}

print("=== 4. 日期工具、周分组与周报提示词 ===")
do {
    let now = Date()
    expect(DateHelper.dueLabel(now, now: now) == "今天", "当天日期标签为「今天」")
    expect(DateHelper.dueLabel(Calendar.current.date(byAdding: .day, value: 1, to: now)!, now: now) == "明天", "次日日期标签为「明天」")
    expect(DateHelper.dueLabel(Calendar.current.date(byAdding: .day, value: 2, to: now)!, now: now) == "后天", "后天日期标签为「后天」")
    expect(DateHelper.dueLabel(Calendar.current.date(byAdding: .day, value: -1, to: now)!, now: now) == "已过期", "昨日日期标签为「已过期」")
    expect(DateHelper.nextWeekOptions().count == 5, "下周选项固定为周一至周五共 5 项")

    let r1 = HistoryRecord(itemId: UUID(), text: "完成开源准备", completedAt: now)
    let r2 = HistoryRecord(itemId: UUID(), text: "上周回顾", completedAt: Calendar.current.date(byAdding: .day, value: -7, to: now)!)
    let groups = WeekGrouper.group([r1, r2])
    expect(groups.count == 2, "不同周记录正确分成两组")
    expect(groups[0].label.hasPrefix("本周 "), "最新组标注「本周」")
    expect(groups[1].label.hasPrefix("上周 "), "前一组标注「上周」")
    let prompt = ReportPrompt.build(week: groups[0])
    expect(prompt.contains("完成开源准备") && prompt.contains("周报"), "周报提示词包含已完成事项正文")
}

print("=== 5. 版本比较与双格式更新清单解析 ===")
do {
    expect(AppUpdateChecker.isVersion("1.10", newerThan: "1.9"), "数字分段比较: 1.10 > 1.9")
    expect(AppUpdateChecker.isVersion("v1.2.1", newerThan: "1.2.0"), "兼容 v 前缀: v1.2.1 > 1.2.0")
    expect(!AppUpdateChecker.isVersion("1.2.0", newerThan: "1.2.0"), "相同版本返回 false")
    expect(!AppUpdateChecker.isVersion("1.1.9", newerThan: "1.2.0"), "更旧版本返回 false")

    expect(AppUpdateChecker.isAllowedDownloadURL(URL(string: "https://github.com/lumofyi/lumo-notes/releases/download/v1.2.0/app.zip")!), "允许 HTTPS 下载地址")
    expect(AppUpdateChecker.isAllowedDownloadURL(URL(string: "http://localhost:8080/dl/app.zip")!), "允许 localhost HTTP 本地调试")
    expect(!AppUpdateChecker.isAllowedDownloadURL(URL(string: "http://evil.example.com/app.zip")!), "拒绝非本机明文 HTTP 下载地址")
    expect(!AppUpdateChecker.isAllowedDownloadURL(URL(string: "file:///tmp/app.zip")!), "拒绝 file:// 协议地址")

    let multiJSON = """
    {
      "version": "1.3.0",
      "releaseNotes": "多平台更新说明",
      "platforms": {
        "darwin-universal": { "url": "https://example.com/u.zip", "sha256": "\(String(repeating: "a", count: 64))" }
      }
    }
    """.data(using: .utf8)!
    let parsedMulti = AppUpdateChecker.parseManifest(from: multiJSON, arch: "arm64")
    expect(parsedMulti?.version == "1.3.0" && parsedMulti?.downloadURL == "https://example.com/u.zip" && parsedMulti?.notes == "多平台更新说明", "正确解析 GitHub Releases 多平台 latest.json")

    let legacyJSON = """
    {
      "version": "1.2.0",
      "notes": "旧格式说明",
      "downloadURL": "https://example.com/old.zip",
      "sha256": "\(String(repeating: "b", count: 64))"
    }
    """.data(using: .utf8)!
    let parsedLegacy = AppUpdateChecker.parseManifest(from: legacyJSON, arch: "x64")
    expect(parsedLegacy?.version == "1.2.0" && parsedLegacy?.downloadURL == "https://example.com/old.zip", "向后兼容旧版单层 update.json")

    let candidates = AppUpdateChecker.feedURLCandidates()
    expect(candidates.first == "https://app.lumofyi.com/api/v1/release/notes/update.json", "主更新源默认指向简光自有服务器 app.lumofyi.com")
    expect(candidates.count == 2 && candidates[1] == "https://github.com/lumofyi/lumo-notes/releases/latest/download/latest.json", "备用更新源默认配置 GitHub Releases 容灾回退")

    let ownServerPayload = """
    {"downloadURL":"https://app.lumofyi.com/dl/LumoNotes-1.2.1.zip","notes":"自动更新测试","sha256":"\(String(repeating: "c", count: 64))","version":"1.2.1"}
    """.data(using: .utf8)!
    let parsedOwn = AppUpdateChecker.parseManifest(from: ownServerPayload)
    expect(parsedOwn?.version == "1.2.1" && parsedOwn?.downloadURL == "https://app.lumofyi.com/dl/LumoNotes-1.2.1.zip", "正确解析简光自有服务器 update.json 载荷")
    expect(AppUpdateChecker.isVersion("1.2.1", newerThan: "1.2.0") && AppUpdateChecker.isVersion("1.2.1", newerThan: "1.1"), "1.2.1 严格新于 1.2.0 与 1.1")
}

print("=== 6. 自更新安全工具（Shell 转义 / .app 自动探测 / SHA-256） ===")
do {
    let tricky = "/Applications/Lumo's Notes (Test).app"
    expect(SelfUpdater.shellQuote(tricky) == "'/Applications/Lumo'\\''s Notes (Test).app'", "POSIX 单引号安全转义含单引号与空格的路径")

    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lumo-notes-test-\(UUID().uuidString)", isDirectory: true)
    let appA = tmp.appendingPathComponent("简光.便签.app", isDirectory: true)
    try? fm.createDirectory(at: appA, withIntermediateDirectories: true)
    expect(SelfUpdater.findAppBundle(in: tmp)?.lastPathComponent == "简光.便签.app", "自动探测 简光.便签.app")

    let tmpFile = tmp.appendingPathComponent("hello.txt")
    try? Data("hello".utf8).write(to: tmpFile)
    let sha = try? SelfUpdater.sha256Hex(of: tmpFile)
    expect(sha == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", "SHA-256 计算结果准确")
    try? fm.removeItem(at: tmp)

    let signedOut = """
    Identifier=com.lumofyi.lumo-notes
    TeamIdentifier=ABCDE12345
    Signature=size=9024
    """
    let adhocOut = """
    Identifier=com.lumofyi.lumo-notes
    TeamIdentifier=not set
    Signature=adhoc
    """
    expect(SelfUpdater.parseTeamIdentifier(from: signedOut) == "ABCDE12345", "正确解析正式签名的 TeamIdentifier")
    expect(SelfUpdater.parseTeamIdentifier(from: adhocOut) == nil, "ad-hoc 签名 TeamIdentifier=not set 返回 nil")
}

print("=== 7. 本机 AI 直连请求构造 ===")
do {
    let req = LocalAIConfig.buildChatRequest(
        endpoint: "https://api.deepseek.com/chat/completions",
        apiKey: "sk-test-key",
        model: "deepseek-chat",
        prompt: "总结本周"
    )
    expect(req != nil && req?.httpMethod == "POST", "合法 HTTPS 端点构造 POST 请求")
    expect(req?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-key", "携带 Bearer API Key 请求头")
    let badReq = LocalAIConfig.buildChatRequest(
        endpoint: "http://insecure.example.com/v1/chat/completions",
        apiKey: "sk-test",
        model: "gpt-4o",
        prompt: "hi"
    )
    expect(badReq == nil, "拒绝非本机明文 HTTP AI 接口地址")
}

print("=== 8. 存储目录兼容与原子搬迁 ===")
do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lumo-notes-files-\(UUID().uuidString)", isDirectory: true)
    let oldDir = root.appendingPathComponent("old", isDirectory: true)
    let newDir = root.appendingPathComponent("new", isDirectory: true)
    try? fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)

    expect(AppFiles.resolveDir(newDir: newDir, oldDir: oldDir) == newDir, "均无数据时优先使用新目录")
    try? Data("[]".utf8).write(to: oldDir.appendingPathComponent("notes.json"))
    expect(AppFiles.resolveDir(newDir: newDir, oldDir: oldDir) == oldDir, "仅旧目录有数据时平滑沿用旧目录")

    let migrated = AppFiles.migrateDataFiles(from: oldDir, to: newDir)
    expect(migrated && fm.fileExists(atPath: newDir.appendingPathComponent("notes.json").path), "原子搬迁成功拷贝数据文件")
    expect(AppFiles.resolveDir(newDir: newDir, oldDir: oldDir) == newDir, "新目录有数据后优先使用新目录")
    try? fm.removeItem(at: root)
}

print("=== 9. 窗口屏幕边界约束与多屏防越界 ===")
do {
    let mainScreen = ScreenBounds(
        frame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: NSRect(x: 0, y: 46, width: 1728, height: 1038)
    )
    let leftTallScreen = ScreenBounds(
        frame: NSRect(x: -1920, y: 433, width: 1920, height: 1080),
        visibleFrame: NSRect(x: -1920, y: 433, width: 1920, height: 1080)
    )

    // 真实故障复现：双屏下保存的 y=993, h=434（顶边 1427 超出主屏菜单栏 1084）
    let broken = NSRect(x: 402, y: 993, width: 336, height: 434)
    let fixed = NoteWindowLayout.clampedFrame(broken, screens: [mainScreen, leftTallScreen], topMarginOnClamp: 16)
    expect(fixed.maxY == 1068 && fixed.origin.y == 634 && fixed.origin.x == 402,
           "双屏下越界窗口 (402,993,336,434) 自动拉回主屏菜单栏下方 16pt")

    // 单屏下同理
    let fixedSingle = NoteWindowLayout.clampedFrame(broken, screens: [mainScreen], topMarginOnClamp: 16)
    expect(fixedSingle.maxY <= mainScreen.visibleFrame.maxY && fixedSingle.origin.y == 634,
           "单屏下越界窗口顶边不超过 visibleFrame.maxY")

    // 拔掉外接屏后孤立坐标自动拉回主屏可见区
    let orphan = NSRect(x: -1200, y: 900, width: 336, height: 434)
    let recovered = NoteWindowLayout.clampedFrame(orphan, screens: [mainScreen], topMarginOnClamp: 16)
    expect(recovered.minX >= mainScreen.visibleFrame.minX
           && recovered.maxX <= mainScreen.visibleFrame.maxX
           && recovered.maxY <= mainScreen.visibleFrame.maxY
           && recovered.minY >= mainScreen.visibleFrame.minY,
           "拔掉外接屏后孤立坐标自动拉回主屏可见区")

    // 双屏不等高拖拽：鼠标进入矮主屏时顶边立即限制在主屏菜单栏下方，且水平允许平滑跨屏
    let crossDrag = NSRect(x: -120, y: 1020, width: 336, height: 434)
    let dragSafe = NoteWindowLayout.clampedDragFrame(
        crossDrag,
        mouseLocation: NSPoint(x: 40, y: 1060),
        screens: [mainScreen, leftTallScreen]
    )
    expect(dragSafe.maxY <= mainScreen.visibleFrame.maxY && dragSafe.origin.x == -120,
           "不等高双屏拖入主屏时顶边平滑限制不钻出屏幕，且水平允许跨屏")

    // 超高窗口钳位时缩小高度并优先确保顶边可见
    let tooTall = NSRect(x: 200, y: 900, width: 336, height: 1400)
    let tallFixed = NoteWindowLayout.clampedFrame(tooTall, screens: [mainScreen], topMarginOnClamp: 16)
    expect(tallFixed.height == mainScreen.visibleFrame.height
           && tallFixed.maxY == mainScreen.visibleFrame.maxY
           && tallFixed.minY == mainScreen.visibleFrame.minY,
           "超高窗口钳位至屏幕可见高度并优先保证顶边可见")

    // 合法屏幕内坐标保持纹丝不动
    let valid = NSRect(x: 402, y: 500, width: 336, height: 434)
    let unchanged = NoteWindowLayout.clampedFrame(valid, screens: [mainScreen, leftTallScreen], topMarginOnClamp: 16)
    expect(unchanged == valid, "原本合法的屏幕内窗口坐标经 clampedFrame 保持不变")
}

print("=== 10. 简光账号校验、二维码生成与云同步冲突合并 ===")
do {
    expect(LumoAccountHelper.normalizeCnPhone("138 0013 8000") == "13800138000", "手机号去空格归一化")
    expect(LumoAccountHelper.normalizeCnPhone("+86 138-0013-8000") == "13800138000", "手机号去 +86 与横线")
    expect(LumoAccountHelper.normalizeCnPhone("008613800138000") == "13800138000", "手机号去 0086")
    expect(LumoAccountHelper.normalizeCnPhone("12800138000") == nil, "拒绝非法号段 128")
    expect(LumoAccountHelper.normalizeCnPhone("1380013800") == nil, "拒绝少于 11 位手机号")
    expect(LumoAccountHelper.isValidEmail("user@lumofyi.com") == true, "合法邮箱通过")
    expect(LumoAccountHelper.isValidEmail("bad-email") == false, "非法邮箱被拒绝")

    let qr = LumoAccountHelper.renderQRImage(from: "https://lumofyi.com", size: 200)
    expect(qr != nil && qr!.size.width == 200 && qr!.size.height == 200, "CoreImage 生成高清二维码 NSImage")

    // 旧版 Note 缺少 updatedAt 字段可向后兼容解码为 distantPast
    let legacyJSON = #"{"id":"22222222-2222-2222-2222-222222222222","text":"旧便签"}"#.data(using: .utf8)!
    let decodedLegacy = try? AppFiles.makeDecoder().decode(Note.self, from: legacyJSON)
    expect(decodedLegacy?.updatedAt == .distantPast, "旧版 Note 缺失 updatedAt 时默认 distantPast")

    // 新设备空占位便签 + 非空云端快照 → 丢弃空占位
    let emptyLocal = Note()
    var remoteNote = Note()
    remoteNote.text = "云端便签"
    let remoteProj = Project(name: "工作", colorIndex: 1)
    let remoteHist = HistoryRecord(itemId: UUID(), text: "已完成项", completedAt: Date(timeIntervalSince1970: 1000))
    let mergedFirst = NoteSyncMerger.merge(
        local: CloudNotesSnapshot(notes: [emptyLocal], projects: [], history: []),
        remote: CloudNotesSnapshot(notes: [remoteNote], projects: [remoteProj], history: [remoteHist])
    )
    expect(mergedFirst.notes.count == 1 && mergedFirst.notes[0].id == remoteNote.id, "首次登录丢弃新设备空占位便签")
    expect(mergedFirst.projects.count == 1 && mergedFirst.history.count == 1, "首次登录完整采纳云端项目与历史")

    // 双端同 ID 便签冲突合并：按 updatedAt 选主版本，保留另一端新增事项与本机坐标
    let sharedId = UUID()
    let itemA = ChecklistItem()
    var itemAVal = itemA; itemAVal.text = "共有事项"
    var itemLocalNew = ChecklistItem(); itemLocalNew.text = "本机新增"
    var itemRemoteNew = ChecklistItem(); itemRemoteNew.text = "云端新增"

    var lNote = Note(); lNote.id = sharedId; lNote.isChecklist = true; lNote.items = [itemAVal, itemLocalNew]
    lNote.x = 111; lNote.y = 222; lNote.w = 333; lNote.h = 444; lNote.updatedAt = Date(timeIntervalSince1970: 2000)

    var rNote = Note(); rNote.id = sharedId; rNote.isChecklist = true; rNote.items = [itemAVal, itemRemoteNew]
    rNote.x = 999; rNote.y = 888; rNote.w = 500; rNote.h = 600; rNote.updatedAt = Date(timeIntervalSince1970: 3000)

    var onlyLocal = Note(); onlyLocal.text = "仅本机"
    var onlyRemote = Note(); onlyRemote.text = "仅云端"
    let h1 = HistoryRecord(id: UUID(), itemId: UUID(), text: "h1", completedAt: Date(timeIntervalSince1970: 100))
    let h2 = HistoryRecord(id: UUID(), itemId: UUID(), text: "h2", completedAt: Date(timeIntervalSince1970: 200))

    let mergedConflict = NoteSyncMerger.merge(
        local: CloudNotesSnapshot(notes: [lNote, onlyLocal], projects: [Project(name: "P1", colorIndex: 0)], history: [h2, h1]),
        remote: CloudNotesSnapshot(notes: [rNote, onlyRemote], projects: [remoteProj], history: [h1])
    )
    expect(mergedConflict.notes.count == 3, "双端各有独有便签时完整保留并集")
    if let shared = mergedConflict.notes.first(where: { $0.id == sharedId }) {
        let texts = Set(shared.items.map { $0.text })
        expect(texts == Set(["共有事项", "本机新增", "云端新增"]), "同 ID 便签冲突合并保留双端全部新增事项")
        expect(shared.x == 111 && shared.y == 222 && shared.w == 333 && shared.h == 444, "合并后始终保留本机窗口坐标")
    } else {
        expect(false, "合并结果缺少共有便签")
    }
    expect(mergedConflict.projects.count == 2, "合并保留双端项目并集")
    expect(mergedConflict.history.count == 2 && mergedConflict.history[0].id == h1.id, "历史记录按 ID 去重并升序排列")

    // 回归校验：无参 LoginWindowController() 不得命中父类 NSWindowController.init() 导致 window == nil
    let loginWC = LoginWindowController()
    expect(loginWC.window != nil && loginWC.window?.title == "简光账号与云同步", "LoginWindowController() 正确创建登录窗口")
    let bindWC = LoginWindowController(bindWay: .email)
    expect(bindWC.window != nil && bindWC.window?.title == "绑定登录方式", "LoginWindowController(bindWay:) 正确创建绑定窗口")
}

print("\n测试汇总: \(passed) 通过, \(failed) 失败")
if failed > 0 { exit(1) }
