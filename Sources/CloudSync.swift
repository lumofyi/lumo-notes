import AppKit
import Foundation

// MARK: - 云端便签快照与冲突合并纯函数

struct CloudNotesSnapshot: Codable, Equatable {
    var notes: [Note]
    var projects: [Project]
    var history: [HistoryRecord]
}

enum NoteSyncMerger {
    /// 判断是否为新设备自动生成的空白占位便签，避免首次登录同步时多出一张空白便签
    static func isEmptyPlaceholder(_ notes: [Note]) -> Bool {
        guard notes.count == 1, let only = notes.first else { return false }
        let hasText = !only.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasItemText = only.items.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !hasText && !hasItemText
    }

    /// 双向无损合并（按 id 去重）：
    /// - Projects：remote 为底 + 追加 local 独有项目
    /// - Notes：云端非空且本地为空占位时忽略空占位；同 ID 按 updatedAt 取主版本，
    ///   清单 items 取无损并集，且始终优先保留本机窗口坐标 (x, y, w, h)
    /// - History：按 id 去重并集，按 completedAt 升序排列
    static func merge(
        local: CloudNotesSnapshot,
        remote: CloudNotesSnapshot,
        preferLocalOnTie: Bool = false
    ) -> CloudNotesSnapshot {
        // 1. Projects
        var mergedProjects = remote.projects
        var seenProjects = Set(remote.projects.map { $0.id })
        for lp in local.projects where !seenProjects.contains(lp.id) {
            seenProjects.insert(lp.id)
            mergedProjects.append(lp)
        }

        // 2. Notes
        let effectiveLocalNotes = (!remote.notes.isEmpty && isEmptyPlaceholder(local.notes)) ? [] : local.notes
        let remoteNoteById = Dictionary(remote.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let localNoteById = Dictionary(effectiveLocalNotes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var mergedNotes: [Note] = []
        var seenNoteIds = Set<UUID>()

        for rn in remote.notes {
            seenNoteIds.insert(rn.id)
            if let ln = localNoteById[rn.id] {
                mergedNotes.append(mergeSingleNote(local: ln, remote: rn, preferLocalOnTie: preferLocalOnTie))
            } else {
                mergedNotes.append(rn)
            }
        }
        for ln in effectiveLocalNotes where !seenNoteIds.contains(ln.id) {
            seenNoteIds.insert(ln.id)
            mergedNotes.append(remoteNoteById[ln.id] ?? ln)
        }

        // 3. History
        var seenHistory = Set<UUID>()
        var mergedHistory: [HistoryRecord] = []
        for rec in remote.history + local.history where !seenHistory.contains(rec.id) {
            seenHistory.insert(rec.id)
            mergedHistory.append(rec)
        }
        mergedHistory.sort { $0.completedAt < $1.completedAt }

        return CloudNotesSnapshot(
            notes: mergedNotes,
            projects: mergedProjects,
            history: mergedHistory
        )
    }

    private static func mergeSingleNote(local: Note, remote: Note, preferLocalOnTie: Bool) -> Note {
        let localWins: Bool
        if local.updatedAt > remote.updatedAt {
            localWins = true
        } else if local.updatedAt < remote.updatedAt {
            localWins = false
        } else {
            localWins = preferLocalOnTie
        }

        let primary = localWins ? local : remote
        let secondary = localWins ? remote : local

        var mergedItems = primary.items
        var seenItemIds = Set(primary.items.map { $0.id })
        for item in secondary.items where !seenItemIds.contains(item.id) {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty || item.done || item.due != nil || !item.note.isEmpty {
                seenItemIds.insert(item.id)
                mergedItems.append(item)
            }
        }

        var result = primary
        result.items = mergedItems
        // 始终保留本机窗口坐标，避免不同分辨率 Mac 互相拉偏桌面布局
        result.x = local.x
        result.y = local.y
        result.w = local.w
        result.h = local.h
        result.updatedAt = max(local.updatedAt, remote.updatedAt)
        return result
    }
}

// MARK: - 云同步管理器（对接 GET/PUT /api/v1/account/notes）

final class CloudSyncManager: ObservableObject {
    static let shared = CloudSyncManager()

    enum Reason: String {
        case startup, login, bind, manual, localChange, periodic, appActive
    }

    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var statusText: String = ""
    @Published private(set) var errorMessage: String?

    private let revKey = "cloudSync.revision"
    private let initKey = "cloudSync.hasCompletedInitialSync"
    private let dirtyKey = "cloudSync.hasLocalChanges"
    private let lastSyncKey = "cloudSync.lastSyncedAt"

    private var debounceWork: DispatchWorkItem?
    private var periodicTimer: Timer?
    private var started = false
    private var needsFollowUpSync = false

    private var localRevision: Int64 {
        get { Int64(UserDefaults.standard.integer(forKey: revKey)) }
        set { UserDefaults.standard.set(Int(newValue), forKey: revKey) }
    }

    private var hasCompletedInitialSync: Bool {
        get { UserDefaults.standard.bool(forKey: initKey) }
        set { UserDefaults.standard.set(newValue, forKey: initKey) }
    }

    private var hasLocalChanges: Bool {
        get { UserDefaults.standard.bool(forKey: dirtyKey) }
        set { UserDefaults.standard.set(newValue, forKey: dirtyKey) }
    }

    private init() {
        lastSyncedAt = UserDefaults.standard.object(forKey: lastSyncKey) as? Date
        if let lastSyncedAt {
            statusText = "已同步 \(Self.shortTime(lastSyncedAt))"
        }
    }

    func start() {
        guard !started else { return }
        started = true

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleLocalDataChange),
            name: .localDataDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleAppBecomeActive),
            name: NSApplication.didBecomeActiveNotification, object: nil
        )

        periodicTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            guard AuthStore.shared.isLoggedIn else { return }
            self?.syncNow(reason: .periodic)
        }

        if AuthStore.shared.isLoggedIn {
            syncNow(reason: .startup)
        }
    }

    func resetState() {
        debounceWork?.cancel()
        debounceWork = nil
        needsFollowUpSync = false
        let d = UserDefaults.standard
        d.removeObject(forKey: revKey)
        d.removeObject(forKey: initKey)
        d.removeObject(forKey: dirtyKey)
        d.removeObject(forKey: lastSyncKey)
        let update = {
            self.lastSyncedAt = nil
            self.statusText = ""
            self.errorMessage = nil
        }
        if Thread.isMainThread { update() } else { DispatchQueue.main.async(execute: update) }
    }

    @objc private func handleLocalDataChange() {
        guard AuthStore.shared.isLoggedIn else { return }
        hasLocalChanges = true
        scheduleDebouncedSync()
    }

    @objc private func handleAppBecomeActive() {
        guard AuthStore.shared.isLoggedIn else { return }
        syncNow(reason: .appActive)
    }

    private func scheduleDebouncedSync(delay: TimeInterval = 1.8) {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.syncNow(reason: .localChange)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: 服务端响应模型

    private struct RemoteNotesResponse: Decodable {
        let ok: Bool?
        let exists: Bool?
        let revision: Int64?
        let updatedAt: String?
        let notes: [Note]?
        let projects: [Project]?
        let history: [HistoryRecord]?
        let email: String?
        let mail: String?
        let phone: String?
        let wechat: Bool?
        let error: String?
    }

    private struct PutNotesPayload: Encodable {
        let baseRevision: Int64
        let notes: [Note]
        let projects: [Project]
        let history: [HistoryRecord]
    }

    private struct PutNotesResponse: Decodable {
        let ok: Bool?
        let conflict: Bool?
        let exists: Bool?
        let revision: Int64?
        let updatedAt: String?
        let notes: [Note]?
        let projects: [Project]?
        let history: [HistoryRecord]?
        let error: String?
    }

    private func currentLocalSnapshot() -> CloudNotesSnapshot {
        CloudNotesSnapshot(
            notes: NoteStore.shared.notes,
            projects: ProjectStore.shared.projects,
            history: HistoryStore.shared.records
        )
    }

    private func applySnapshotLocally(_ snapshot: CloudNotesSnapshot) {
        ProjectStore.shared.replaceAllFromSync(snapshot.projects)
        HistoryStore.shared.replaceAllFromSync(snapshot.history)
        NoteStore.shared.replaceAllFromSync(snapshot.notes)
    }

    private func contentEquivalent(_ a: CloudNotesSnapshot, _ b: CloudNotesSnapshot) -> Bool {
        guard a.projects == b.projects, a.history == b.history, a.notes.count == b.notes.count else {
            return false
        }
        let bMap = Dictionary(b.notes.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        for na in a.notes {
            guard let nb = bMap[na.id], na.hasSameContent(as: nb) else { return false }
        }
        return true
    }

    func syncNow(reason: Reason) {
        guard AuthStore.shared.isLoggedIn, let token = AuthStore.shared.token, !token.isEmpty else { return }
        if isSyncing {
            if reason == .localChange || reason == .manual || reason == .bind {
                needsFollowUpSync = true
            }
            return
        }
        debounceWork?.cancel()
        debounceWork = nil
        isSyncing = true
        errorMessage = nil
        statusText = "正在同步…"

        guard let url = URL(string: "\(lumoAccountBaseURL)/notes") else {
            finishFailure("云同步地址无效")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { self.finishFailure("同步失败：\(error.localizedDescription)") }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 {
                AuthStore.shared.handleUnauthorized()
                DispatchQueue.main.async { self.finishFailure("登录已过期，请重新登录") }
                return
            }
            guard status == 200, let data,
                  let remote = try? AppFiles.makeDecoder().decode(RemoteNotesResponse.self, from: data) else {
                DispatchQueue.main.async { self.finishFailure("同步失败，请稍后重试") }
                return
            }
            AuthStore.shared.applyIdentity(email: remote.email, mail: remote.mail, phone: remote.phone, wechat: remote.wechat)

            DispatchQueue.main.async {
                self.reconcileWithRemote(remote, token: token)
            }
        }.resume()
    }

    private func reconcileWithRemote(_ remote: RemoteNotesResponse, token: String) {
        let local = currentLocalSnapshot()
        let remoteExists = remote.exists == true
        let remoteRev = remote.revision ?? 0
        let remoteSnap = CloudNotesSnapshot(
            notes: remote.notes ?? [],
            projects: remote.projects ?? [],
            history: remote.history ?? []
        )

        if !remoteExists {
            // 云端为空：直接上传本机快照
            pushSnapshot(local, baseRevision: 0, token: token, retryRemaining: 1)
            return
        }

        if !hasCompletedInitialSync {
            // 首次登录且云端已有数据：无损合并，避免覆盖任一端数据
            let merged = NoteSyncMerger.merge(local: local, remote: remoteSnap, preferLocalOnTie: false)
            applySnapshotLocally(merged)
            if contentEquivalent(merged, remoteSnap) {
                finishSuccess(revision: remoteRev)
            } else {
                pushSnapshot(merged, baseRevision: remoteRev, token: token, retryRemaining: 1)
            }
            return
        }

        if remoteRev > localRevision {
            if !hasLocalChanges {
                let merged = NoteSyncMerger.merge(
                    local: CloudNotesSnapshot(notes: [], projects: [], history: []),
                    remote: remoteSnap,
                    preferLocalOnTie: false
                )
                // 仅保留当前本机打开窗口的坐标
                let localCoords = Dictionary(local.notes.map { ($0.id, ($0.x, $0.y, $0.w, $0.h)) }, uniquingKeysWith: { a, _ in a })
                var positionedNotes = merged.notes
                for i in positionedNotes.indices {
                    if let c = localCoords[positionedNotes[i].id] {
                        positionedNotes[i].x = c.0
                        positionedNotes[i].y = c.1
                        positionedNotes[i].w = c.2
                        positionedNotes[i].h = c.3
                    }
                }
                applySnapshotLocally(CloudNotesSnapshot(notes: positionedNotes, projects: merged.projects, history: merged.history))
                finishSuccess(revision: remoteRev)
            } else {
                let merged = NoteSyncMerger.merge(local: local, remote: remoteSnap, preferLocalOnTie: true)
                applySnapshotLocally(merged)
                pushSnapshot(merged, baseRevision: remoteRev, token: token, retryRemaining: 1)
            }
            return
        }

        if hasLocalChanges {
            pushSnapshot(local, baseRevision: remoteRev, token: token, retryRemaining: 1)
        } else {
            finishSuccess(revision: remoteRev)
        }
    }

    private func pushSnapshot(_ snapshot: CloudNotesSnapshot, baseRevision: Int64, token: String, retryRemaining: Int) {
        guard let url = URL(string: "\(lumoAccountBaseURL)/notes"),
              let body = try? AppFiles.makeEncoder().encode(PutNotesPayload(
                baseRevision: baseRevision,
                notes: snapshot.notes,
                projects: snapshot.projects,
                history: snapshot.history
              )) else {
            finishFailure("编码同步数据失败")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = body

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { self.finishFailure("上传同步失败：\(error.localizedDescription)") }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 {
                AuthStore.shared.handleUnauthorized()
                DispatchQueue.main.async { self.finishFailure("登录已过期，请重新登录") }
                return
            }
            if status == 409, retryRemaining > 0, let data,
               let conflict = try? AppFiles.makeDecoder().decode(PutNotesResponse.self, from: data) {
                let latestRemote = CloudNotesSnapshot(
                    notes: conflict.notes ?? [],
                    projects: conflict.projects ?? [],
                    history: conflict.history ?? []
                )
                let latestRev = conflict.revision ?? baseRevision
                DispatchQueue.main.async {
                    let merged = NoteSyncMerger.merge(local: self.currentLocalSnapshot(), remote: latestRemote, preferLocalOnTie: true)
                    self.applySnapshotLocally(merged)
                    self.pushSnapshot(merged, baseRevision: latestRev, token: token, retryRemaining: retryRemaining - 1)
                }
                return
            }
            guard status == 200, let data,
                  let parsed = try? JSONDecoder().decode(PutNotesResponse.self, from: data),
                  let nextRev = parsed.revision else {
                let msg = data.flatMap { try? JSONDecoder().decode(PutNotesResponse.self, from: $0) }?.error ?? "同步保存失败"
                DispatchQueue.main.async { self.finishFailure(msg) }
                return
            }
            DispatchQueue.main.async {
                self.finishSuccess(revision: nextRev)
            }
        }.resume()
    }

    private func finishSuccess(revision: Int64) {
        let now = Date()
        localRevision = revision
        hasCompletedInitialSync = true
        hasLocalChanges = false
        lastSyncedAt = now
        UserDefaults.standard.set(now, forKey: lastSyncKey)
        statusText = "已同步 \(Self.shortTime(now))"
        errorMessage = nil
        isSyncing = false

        if needsFollowUpSync {
            needsFollowUpSync = false
            scheduleDebouncedSync(delay: 0.8)
        }
    }

    private func finishFailure(_ message: String) {
        errorMessage = message
        statusText = "同步暂停"
        isSyncing = false
        needsFollowUpSync = false
    }

    private static func shortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
