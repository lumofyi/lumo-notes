import AppKit
import CryptoKit
import Foundation

// MARK: - 后台静默升级（自有服务器 app.lumofyi.com 优先，GitHub Releases 自动容灾回退）
//
// 流程：校验 HTTPS 地址 → URLSession 下载 zip（实时进度汇报，不经浏览器、无 quarantine 标记）
// → 校验 64 位 SHA-256 → ditto 解压到临时目录 → 自动探测 .app 并校验 Bundle ID / 版本号 / 签名完整性
// → 生成安全转义的 bash 脚本：等本进程退出 → 旧 .app 移至废纸篓 → 新 .app ditto 到原路径 → 清理 quarantine → 重新打开。

enum SelfUpdateError: Error {
    case message(String)
    var text: String {
        switch self { case .message(let s): return s }
    }
}

/// 下载进度委托（桥接到 async/await）
private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    private let onFinish: (Result<(URL, URLResponse), Error>) -> Void
    private var finished = false
    private var downloadedTempURL: URL?

    init(
        onProgress: @escaping (Double) -> Void,
        onFinish: @escaping (Result<(URL, URLResponse), Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0), 1)
        onProgress(fraction)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // 系统会在本回调返回后立刻清理 location 指向的临时文件，必须先同步搬到安全临时路径
        let safeTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumo-notes-dl-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: safeTemp)
            try FileManager.default.moveItem(at: location, to: safeTemp)
            downloadedTempURL = safeTemp
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            if let temp = downloadedTempURL { try? FileManager.default.removeItem(at: temp) }
            complete(.failure(error))
            return
        }
        guard let temp = downloadedTempURL, let resp = task.response else {
            complete(.failure(SelfUpdateError.message("下载未完成")))
            return
        }
        complete(.success((temp, resp)))
    }

    private func complete(_ result: Result<(URL, URLResponse), Error>) {
        guard !finished else { return }
        finished = true
        onFinish(result)
    }
}

@MainActor
final class SelfUpdater: ObservableObject {
    static let shared = SelfUpdater()

    enum State: Equatable {
        case idle
        case checking
        case downloading(Double)
        case ready(String) // 已下载、解压、校验完毕，等用户点「重启并安装」
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableNotes: String?
    @Published private(set) var isChecking = false
    @Published private(set) var statusMessage: String?

    private let fm = FileManager.default
    private var workDir: URL {
        AppFiles.legacyDir.appendingPathComponent("self-update", isDirectory: true)
    }
    private var installerSpawned = false
    private var isDownloading = false

    private init() {
        if let staged = findStagedNewerVersion() {
            state = .ready(staged)
        }
    }

    /// POSIX 单引号安全转义，防止应用路径含空格/单引号/特殊字符导致 shell 注入
    nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 从 `codesign -dv` 输出中解析 TeamIdentifier（ad-hoc 的 "not set" 返回 nil）
    nonisolated static func parseTeamIdentifier(from output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("TeamIdentifier=") else { continue }
            let value = String(trimmed.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
            if value.isEmpty || value.lowercased() == "not set" { return nil }
            return value
        }
        return nil
    }

    /// 读取指定 .app 包的 Apple TeamIdentifier（ad-hoc 签名返回 nil）
    nonisolated static func teamIdentifier(of appURL: URL) -> String? {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dv", "--verbose=2", appURL.path]
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        return parseTeamIdentifier(from: output)
    }

    /// 在解压目录中自动定位 .app 包（兼容 简光.便签.app 与 Lumo Notes.app）
    nonisolated static func findAppBundle(in dir: URL, fileManager fm: FileManager = .default) -> URL? {
        let preferred = ["简光.便签.app", "Lumo Notes.app"]
        for name in preferred {
            let candidate = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return entries.first { $0.pathExtension.lowercased() == "app" }
    }

    /// 扫描缓存目录中是否已有下载并校验好的更高版本
    private func findStagedNewerVersion() -> String? {
        guard let entries = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        let versions = entries.compactMap { dir -> String? in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            let version = dir.lastPathComponent
            guard Self.findAppBundle(in: dir, fileManager: fm) != nil else { return nil }
            return AppUpdateChecker.isVersion(version, newerThan: AppUpdateChecker.currentVersion) ? version : nil
        }
        return versions.max { AppUpdateChecker.isVersion($1, newerThan: $0) }
    }

    /// 统一检查与处理入口：
    /// - manual = false（启动/定时静默检查）：发现新版且开启自动下载时后台预下载，完成后弹一次确认框
    /// - manual = true（菜单栏/设置手动点击）：明确反馈已是最新、出错原因或立即下载就绪
    func checkAndHandle(manual: Bool) {
        guard !isChecking, !isDownloading else { return }
        if case .ready(let version) = state {
            if manual {
                promptReadyToInstall(version: version, notes: availableNotes)
            }
            return
        }
        isChecking = true
        statusMessage = nil
        if manual { state = .checking }
        AppUpdateChecker.check { [weak self] result in
            guard let self else { return }
            self.isChecking = false
            switch result {
            case .upToDate:
                if case .checking = self.state { self.state = .idle }
                self.statusMessage = "已是最新版本"
                if manual {
                    let alert = NSAlert()
                    alert.messageText = "已是最新版本"
                    alert.informativeText = "当前版本 v\(AppUpdateChecker.currentVersion) 已是最新。"
                    if let host = AppUpdateChecker.lastSuccessfulSource {
                        alert.informativeText += "\n（更新源：\(host)）"
                    }
                    alert.addButton(withTitle: "好")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            case .failure(let message):
                if case .checking = self.state { self.state = .idle }
                self.statusMessage = message
                if manual {
                    let alert = NSAlert()
                    alert.messageText = "检查更新失败"
                    alert.informativeText = message
                    alert.addButton(withTitle: "好")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            case .updateAvailable(let manifest):
                self.availableNotes = manifest.notes
                if case .checking = self.state { self.state = .idle }
                guard manual || AppUpdateChecker.autoDownloadEnabled else {
                    self.statusMessage = "发现新版本 v\(manifest.version)"
                    return
                }
                Task { @MainActor in
                    await self.download(manifest)
                    if case .ready(let version) = self.state {
                        self.promptReadyToInstall(version: version, notes: manifest.notes)
                    } else if manual, case .failed(let msg) = self.state {
                        let alert = NSAlert()
                        alert.messageText = "下载更新失败"
                        alert.informativeText = msg
                        alert.addButton(withTitle: "好")
                        NSApp.activate(ignoringOtherApps: true)
                        alert.runModal()
                    }
                }
            }
        }
    }

    private func promptReadyToInstall(version: String, notes: String?) {
        let alert = NSAlert()
        alert.messageText = "简光.便签 v\(version) 已下载就绪"
        let body = (notes?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "新版本已完成 SHA-256 与签名完整性校验。"
        alert.informativeText = "\(body)\n\n点「重启并安装」将退出便签、自动替换并重新打开。"
        alert.addButton(withTitle: "重启并安装")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            installAndRelaunch()
        }
    }

    /// 升级完成后的首次启动弹出一次更新提示（普通首次安装不弹）
    func announceIfUpdated() {
        let current = AppUpdateChecker.currentVersion
        let previous = AppUpdateChecker.lastSeenVersion
        AppUpdateChecker.lastSeenVersion = current
        guard let previous, AppUpdateChecker.isVersion(current, newerThan: previous) else { return }
        let alert = NSAlert()
        alert.messageText = "简光.便签已更新到 v\(current)"
        alert.informativeText = "已从 v\(previous) 平滑升级，所有便签数据与设置均已保留。\n可在菜单栏「简光.便签 → 更新日志」查看本次变更详情。"
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 下载 + 校验 + 解压 + 二次校验，全部成功后进入 .ready 状态（同版本已就绪则直接复用缓存）。
    func download(_ manifest: UpdateManifest) async {
        guard !isDownloading else { return }
        let cleanVersion = manifest.version.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        let existingDir = workDir.appendingPathComponent(cleanVersion, isDirectory: true)
        if Self.findAppBundle(in: existingDir, fileManager: fm) != nil {
            availableNotes = manifest.notes
            state = .ready(cleanVersion)
            return
        }
        guard let sha256 = manifest.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              sha256.count == 64 else {
            state = .failed("该版本的更新清单未提供有效 SHA-256 校验值，已取消自动安装")
            return
        }
        guard let url = URL(string: manifest.downloadURL), AppUpdateChecker.isAllowedDownloadURL(url) else {
            state = .failed("安装包地址无效或不是安全的 HTTPS 链接")
            return
        }

        isDownloading = true
        defer { isDownloading = false }
        availableNotes = manifest.notes
        state = .downloading(0)

        do {
            let (tempURL, response) = try await downloadWithProgress(from: url)
            defer { try? fm.removeItem(at: tempURL) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw SelfUpdateError.message("下载失败（HTTP \(status)）")
            }
            try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            let zip = workDir.appendingPathComponent("update.zip")
            try? fm.removeItem(at: zip)
            try fm.moveItem(at: tempURL, to: zip)

            let actualSHA = try Self.sha256Hex(of: zip)
            guard actualSHA.lowercased() == sha256.lowercased() else {
                try? fm.removeItem(at: zip)
                throw SelfUpdateError.message("安装包校验失败（SHA-256 不一致），已丢弃，请稍后重试")
            }

            try stage(zip: zip, expectVersion: cleanVersion)
            try? fm.removeItem(at: zip)
            state = .ready(cleanVersion)
        } catch let e as SelfUpdateError {
            state = .failed(e.text)
        } catch {
            state = .failed("下载失败：\(error.localizedDescription)")
        }
    }

    private func downloadWithProgress(from url: URL) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = UpdateDownloadDelegate(
                onProgress: { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(fraction)
                    }
                },
                onFinish: { result in
                    continuation.resume(with: result)
                }
            )
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: url)
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    private func stage(zip: URL, expectVersion: String) throws {
        let dir = workDir.appendingPathComponent(expectVersion, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dir.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SelfUpdateError.message("安装包解压失败") }

        guard let app = Self.findAppBundle(in: dir, fileManager: fm), let bundle = Bundle(url: app) else {
            throw SelfUpdateError.message("安装包里没有找到 .app 应用")
        }
        guard bundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw SelfUpdateError.message("安装包的 Bundle ID 不匹配，已取消")
        }
        let v = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        guard v == expectVersion else {
            throw SelfUpdateError.message("安装包里的版本是 \(v)，和发布的 \(expectVersion) 对不上")
        }
        // 只验证签名内部一致性（没有被篡改/损坏），并在当前应用具备正式 TeamID 时强制校验一致性
        let c = Process()
        c.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        c.arguments = ["--verify", "--deep", "--strict", app.path]
        c.standardError = FileHandle.nullDevice
        c.standardOutput = FileHandle.nullDevice
        try c.run()
        c.waitUntilExit()
        guard c.terminationStatus == 0 else { throw SelfUpdateError.message("安装包签名校验失败，已取消") }

        if let currentTeam = Self.teamIdentifier(of: Bundle.main.bundleURL) {
            let newTeam = Self.teamIdentifier(of: app)
            guard newTeam == currentTeam else {
                throw SelfUpdateError.message("安装包的开发者签名（TeamID）与当前应用不一致，已取消")
            }
        }
    }

    /// 退出当前程序 → 脚本等它退出后把旧 .app 挪进废纸篓、把新 .app 换上去 → 重新打开。
    func installAndRelaunch() {
        guard !installerSpawned, case .ready(let version) = state else { return }
        let dir = workDir.appendingPathComponent(version, isDirectory: true)
        guard let new = Self.findAppBundle(in: dir, fileManager: fm) else { state = .idle; return }
        let target = Bundle.main.bundleURL

        let trashName = "简光.便签-\(AppUpdateChecker.currentVersion)-\(Int(Date().timeIntervalSince1970)).app"
        let trash = NSHomeDirectory() + "/.Trash/" + trashName
        let pid = ProcessInfo.processInfo.processIdentifier

        let qTarget = Self.shellQuote(target.path)
        let qTrash = Self.shellQuote(trash)
        let qNew = Self.shellQuote(new.path)
        let qWork = Self.shellQuote(workDir.path)

        let script = """
        #!/bin/bash
        for i in $(seq 1 60); do kill -0 \(pid) 2>/dev/null || break; sleep 0.5; done
        pkill -f "Contents/MacOS/LumoNotes" 2>/dev/null || true
        pkill -f "Contents/MacOS/DesktopNotes" 2>/dev/null || true
        sleep 0.5
        if [ -d \(qTarget) ]; then /bin/mv \(qTarget) \(qTrash) || exit 1; fi
        /usr/bin/ditto --norsrc \(qNew) \(qTarget) || { /bin/mv \(qTrash) \(qTarget); exit 1; }
        /usr/bin/xattr -dr com.apple.quarantine \(qTarget) 2>/dev/null || true
        /bin/rm -rf \(qWork)
        /usr/bin/open \(qTarget)
        """
        let sh = fm.temporaryDirectory.appendingPathComponent("lumo-notes-self-update-\(UUID().uuidString.prefix(6)).sh")
        do {
            try script.write(to: sh, atomically: true, encoding: .utf8)
        } catch {
            state = .failed("写入安装脚本失败")
            return
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [sh.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            state = .failed("启动安装脚本失败")
            return
        }
        installerSpawned = true
        NSApp.terminate(nil)
    }

    nonisolated static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
