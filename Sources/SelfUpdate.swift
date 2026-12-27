import AppKit
import CryptoKit
import Foundation

// MARK: - 后台静默升级
//
// 流程:校验 HTTPS 地址 → URLSession 下载 zip(不经浏览器,不会被打隔离标记)→ 校验 SHA256 →
// ditto 解压到临时目录 → 自动探测 .app 并校验 Bundle ID/版本号/签名完整性 → 生成安全转义的
// bash 脚本:等本进程退出 → 旧 .app 移至废纸篓 → 新 .app ditto 到原路径 → 清理 quarantine → 重新打开。

enum SelfUpdateError: Error {
    case message(String)
    var text: String {
        switch self { case .message(let s): return s }
    }
}

@MainActor
final class SelfUpdater: ObservableObject {
    static let shared = SelfUpdater()

    enum State: Equatable {
        case idle
        case downloading(Double)
        case ready(String) // 已下载、解压、校验完毕,等用户点"重启并安装"
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private let fm = FileManager.default
    private var workDir: URL {
        AppFiles.legacyDir.appendingPathComponent("self-update", isDirectory: true)
    }
    private var installerSpawned = false

    private init() {}

    /// POSIX 单引号安全转义,防止应用路径含空格/单引号/特殊字符导致 shell 注入
    nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 在解压目录中自动定位 .app 包(兼容 简光.便签.app 与 Lumo Notes.app)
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

    /// 下载 + 校验 + 解压 + 二次校验,全部成功后进入 .ready 状态,等用户确认安装。
    func download(_ manifest: UpdateManifest) async {
        guard let sha256 = manifest.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              sha256.count == 64 else {
            state = .failed("该版本的更新清单未提供有效 SHA-256 校验值,已取消自动安装")
            return
        }
        guard let url = URL(string: manifest.downloadURL), AppUpdateChecker.isAllowedDownloadURL(url) else {
            state = .failed("安装包地址无效或不是安全的 HTTPS 链接")
            return
        }
        state = .downloading(0)
        do {
            let (tempURL, response) = try await URLSession.shared.download(from: url, delegate: nil)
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
                throw SelfUpdateError.message("安装包校验失败（SHA-256 不一致）,已丢弃,请稍后重试")
            }

            try stage(zip: zip, expect: manifest)
            try? fm.removeItem(at: zip)
            state = .ready(manifest.version)
        } catch let e as SelfUpdateError {
            state = .failed(e.text)
        } catch {
            state = .failed("下载失败:\(error.localizedDescription)")
        }
    }

    private func stage(zip: URL, expect: UpdateManifest) throws {
        let dir = workDir.appendingPathComponent(expect.version, isDirectory: true)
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
            throw SelfUpdateError.message("安装包的 Bundle ID 不匹配,已取消")
        }
        let v = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let expectedClean = expect.version.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        guard v == expectedClean else {
            throw SelfUpdateError.message("安装包里的版本是 \(v),和发布的 \(expectedClean) 对不上")
        }
        // 只验证签名内部一致性(没有被篡改/损坏),不是在验证 Apple 公证。
        let c = Process()
        c.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        c.arguments = ["--verify", "--deep", "--strict", app.path]
        c.standardError = FileHandle.nullDevice
        c.standardOutput = FileHandle.nullDevice
        try c.run()
        c.waitUntilExit()
        guard c.terminationStatus == 0 else { throw SelfUpdateError.message("安装包签名校验失败,已取消") }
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
