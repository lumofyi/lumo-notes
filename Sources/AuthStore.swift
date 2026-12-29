import AppKit
import CoreImage
import Foundation
import Security

// MARK: - 钥匙串小工具（session token 仅存本机 macOS 钥匙串，不落盘明文）

enum Keychain {
    private static let service = "com.lumofyi.lumo-notes.auth"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 账号工具（与 lumofyi.com 规则一致，纯函数便于单测）

enum LumoAccountHelper {
    /// 规范化中国大陆手机号：去空格/横线，剥离 +86 / 0086 / 13 位 86，合法返回 11 位数字
    static func normalizeCnPhone(_ raw: String) -> String? {
        var digits = raw
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("+86") {
            digits.removeFirst(3)
        } else if digits.hasPrefix("0086") {
            digits.removeFirst(4)
        } else if digits.count == 13 && digits.hasPrefix("86") {
            digits.removeFirst(2)
        }
        guard digits.count == 11,
              digits.hasPrefix("1"),
              let second = digits.dropFirst().first,
              ("3"..."9").contains(second),
              digits.allSatisfy({ $0.isNumber }) else {
            return nil
        }
        return digits
    }

    static func isValidEmail(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, s.count <= 120, !s.contains(where: { $0.isWhitespace || ",;<>".contains($0) }) else {
            return false
        }
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return false
        }
        return true
    }

    /// 用 CoreImage 生成高清黑白二维码（nearest-neighbor 放大 + 白色静区边距），零第三方依赖
    static func renderQRImage(from text: String, size: CGFloat = 200) -> NSImage? {
        guard !text.isEmpty,
              let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let context = CIContext()
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0,
              let cgRaw = context.createCGImage(output, from: extent) else { return nil }

        let quietZone: CGFloat = 12
        let drawSide = max(size - quietZone * 2, 64)
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: NSSize(width: size, height: size)).fill()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .none
            ctx.draw(cgRaw, in: CGRect(x: quietZone, y: quietZone, width: drawSide, height: drawSide))
        }
        image.unlockFocus()
        return image
    }
}

// MARK: - 简光统一账号基址（默认与简光导航 lumofyi.com 同一套账号服务）

var lumoAccountBaseURL: String {
    if let env = ProcessInfo.processInfo.environment["LUMO_NOTES_ACCOUNT_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !env.isEmpty {
        return env.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    if let env = ProcessInfo.processInfo.environment["LUMO_NOTES_SERVER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !env.isEmpty {
        let trimmed = env.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.hasSuffix("/api/v1/account") ? trimmed : trimmed + "/api/v1/account"
    }
    if let plist = Bundle.main.infoDictionary?["LumoNotesAccountURL"] as? String {
        let trimmed = plist.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !trimmed.isEmpty { return trimmed }
    }
    return "https://app.lumofyi.com/api/v1/account"
}

// 兼容旧代码引用名
var backendBaseURL: String { lumoAccountBaseURL }

// MARK: - 登录状态与账号管理（微信服务号扫码 + 手机验证码 + 邮箱验证码 + 绑定合并）

struct AuthAPIError: Error, Equatable {
    let message: String
}

struct WechatQRSession {
    let ticket: String
    let pollSecret: String
    let url: String
    let expiresIn: Int
    let pollIntervalMs: Int
}

enum WechatPollStatus {
    case pending
    case scanned
    case expired
    case confirmed(needsBindHint: Bool)
    case failure(String)
}

final class AuthStore: ObservableObject {
    static let shared = AuthStore()

    enum LoginWay: String, CaseIterable, Identifiable {
        case wechat, phone, email
        var id: String { rawValue }
        var label: String {
            switch self {
            case .wechat: return "微信扫码"
            case .phone: return "手机验证码"
            case .email: return "邮箱验证码"
            }
        }
    }

    @Published private(set) var isLoggedIn: Bool = false
    @Published private(set) var accountLabel: String = ""
    @Published private(set) var boundMail: String = ""
    @Published private(set) var boundPhone: String = ""
    @Published private(set) var hasWechat: Bool = false
    @Published private(set) var profileName: String = ""
    @Published private(set) var profileBio: String = ""
    @Published private(set) var wechatEnabled: Bool = true
    @Published private(set) var phoneEnabled: Bool = true
    @Published private(set) var configLoaded: Bool = false

    private let tokenAccount = "session-token"
    private let metaLabelKey = "account.label"
    private let metaMailKey = "account.mail"
    private let metaPhoneKey = "account.phone"
    private let metaWechatKey = "account.wechat"
    private let metaProfileNameKey = "account.profileName"
    private let metaProfileBioKey = "account.profileBio"
    private let metaScopeKey = "account.scopeKey"

    private(set) var token: String?

    var displayName: String {
        if !profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return profileName
        }
        return accountLabel.isEmpty ? "简光用户" : accountLabel
    }

    var hasEmail: Bool { !boundMail.isEmpty }
    var hasPhone: Bool { !boundPhone.isEmpty }

    /// 供旧调用方读取展示用账号标识
    var phone: String { displayName }

    /// 用于区分不同账号的稳定键（退出/切换账号时重置同步游标）
    var accountScopeKey: String {
        UserDefaults.standard.string(forKey: metaScopeKey) ?? accountLabel
    }

    func loadFromKeychain() {
        let d = UserDefaults.standard
        if let saved = Keychain.load(account: tokenAccount), !saved.isEmpty {
            token = saved
            accountLabel = d.string(forKey: metaLabelKey) ?? ""
            boundMail = d.string(forKey: metaMailKey) ?? ""
            boundPhone = d.string(forKey: metaPhoneKey) ?? ""
            hasWechat = d.bool(forKey: metaWechatKey)
            profileName = d.string(forKey: metaProfileNameKey) ?? ""
            profileBio = d.string(forKey: metaProfileBioKey) ?? ""
            isLoggedIn = true
        }
    }

    func applyIdentity(email: String?, mail: String?, phone: String?, wechat: Bool?) {
        let d = UserDefaults.standard
        let apply = {
            if let email, !email.isEmpty {
                self.accountLabel = email
                d.set(email, forKey: self.metaLabelKey)
            }
            if let mail {
                self.boundMail = mail
                d.set(mail, forKey: self.metaMailKey)
            }
            if let phone {
                self.boundPhone = phone
                d.set(phone, forKey: self.metaPhoneKey)
            }
            if let wechat {
                self.hasWechat = wechat
                d.set(wechat, forKey: self.metaWechatKey)
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func completeLogin(token: String, email: String, mail: String, phone: String, wechat: Bool) {
        let d = UserDefaults.standard
        let newScope = mail.isEmpty ? (phone.isEmpty ? email : phone) : mail
        let oldScope = d.string(forKey: metaScopeKey)
        if oldScope != newScope {
            CloudSyncManager.shared.resetState()
        }
        Keychain.save(token, account: tokenAccount)
        d.set(newScope, forKey: metaScopeKey)
        d.set(email, forKey: metaLabelKey)
        d.set(mail, forKey: metaMailKey)
        d.set(phone, forKey: metaPhoneKey)
        d.set(wechat, forKey: metaWechatKey)
        self.token = token
        self.accountLabel = email
        self.boundMail = mail
        self.boundPhone = phone
        self.hasWechat = wechat
        self.isLoggedIn = true
        self.loadProfile()
        CloudSyncManager.shared.syncNow(reason: .login)
    }

    private func clearLocalSession() {
        Keychain.delete(account: tokenAccount)
        let d = UserDefaults.standard
        for k in [metaLabelKey, metaMailKey, metaPhoneKey, metaWechatKey, metaProfileNameKey, metaProfileBioKey, metaScopeKey] {
            d.removeObject(forKey: k)
        }
        token = nil
        isLoggedIn = false
        accountLabel = ""
        boundMail = ""
        boundPhone = ""
        hasWechat = false
        profileName = ""
        profileBio = ""
        CloudSyncManager.shared.resetState()
    }

    /// 请求返回 401 时由云同步/资料请求调用，清登录态但完整保留本地便签
    func handleUnauthorized() {
        DispatchQueue.main.async {
            guard self.isLoggedIn else { return }
            self.clearLocalSession()
        }
    }

    func logout(completion: (() -> Void)? = nil) {
        let oldToken = token
        clearLocalSession()
        if let oldToken, !oldToken.isEmpty, let url = URL(string: "\(lumoAccountBaseURL)/logout") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("Bearer \(oldToken)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { _, _, _ in
                if let completion { DispatchQueue.main.async(execute: completion) }
            }.resume()
        } else if let completion {
            DispatchQueue.main.async(execute: completion)
        }
    }

    // MARK: 通用请求封装

    private struct ErrorReply: Decodable {
        let error: String?
        let message: String?
    }

    private struct ConfigReply: Decodable {
        let phone: Bool?
        let wechat: Bool?
    }

    private struct LoginReply: Decodable {
        let ok: Bool?
        let token: String?
        let email: String?
        let mail: String?
        let phone: String?
        let wechat: Bool?
        let error: String?
        let status: String?
    }

    private struct WechatStartReply: Decodable {
        let ticket: String?
        let poll_secret: String?
        let url: String?
        let expires_in: Int?
        let poll_interval_ms: Int?
        let error: String?
    }

    private struct ProfileReply: Decodable {
        let name: String?
        let bio: String?
    }

    private func makeRequest(path: String, method: String, body: [String: Any]? = nil, auth: Bool = false) -> URLRequest? {
        guard let url = URL(string: "\(lumoAccountBaseURL)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        if auth, let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func errorText(from data: Data?, fallback: String) -> String {
        guard let data, let err = try? JSONDecoder().decode(ErrorReply.self, from: data) else {
            return fallback
        }
        let msg = (err.error ?? err.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? fallback : msg
    }

    // MARK: 读取服务端启用的登录方式

    func loadConfig(completion: (() -> Void)? = nil) {
        guard let req = makeRequest(path: "/config", method: "GET") else {
            DispatchQueue.main.async { completion?() }
            return
        }
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if error == nil, status == 200, let data,
               let parsed = try? JSONDecoder().decode(ConfigReply.self, from: data) {
                DispatchQueue.main.async {
                    self.wechatEnabled = parsed.wechat == true
                    self.phoneEnabled = parsed.phone == true
                    self.configLoaded = true
                    completion?()
                }
            } else {
                DispatchQueue.main.async {
                    self.configLoaded = true
                    completion?()
                }
            }
        }.resume()
    }

    // MARK: 读取用户昵称与简介（与简光网站一致）

    func loadProfile() {
        guard isLoggedIn, let req = makeRequest(path: "/profile", method: "GET", auth: true) else { return }
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 {
                self.handleUnauthorized()
                return
            }
            guard error == nil, status == 200, let data,
                  let parsed = try? JSONDecoder().decode(ProfileReply.self, from: data) else { return }
            DispatchQueue.main.async {
                let name = parsed.name ?? ""
                let bio = parsed.bio ?? ""
                self.profileName = name
                self.profileBio = bio
                UserDefaults.standard.set(name, forKey: self.metaProfileNameKey)
                UserDefaults.standard.set(bio, forKey: self.metaProfileBioKey)
            }
        }.resume()
    }

    // MARK: 微信服务号扫码关注登录

    func startWechatLogin(completion: @escaping (Result<WechatQRSession, AuthAPIError>) -> Void) {
        guard let req = makeRequest(path: "/wechat/start", method: "POST", body: ["lang": "zh"]) else {
            DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "登录服务地址无效"))) }
            return
        }
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "网络异常：\(error.localizedDescription)"))) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data,
                  let parsed = try? JSONDecoder().decode(WechatStartReply.self, from: data),
                  let ticket = parsed.ticket, !ticket.isEmpty,
                  let secret = parsed.poll_secret, !secret.isEmpty,
                  let url = parsed.url, !url.isEmpty else {
                let msg = Self.errorText(from: data, fallback: status == 503 ? "微信扫码登录暂未开通" : "二维码获取失败，请稍后重试")
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: msg))) }
                return
            }
            let session = WechatQRSession(
                ticket: ticket,
                pollSecret: secret,
                url: url,
                expiresIn: max(parsed.expires_in ?? 300, 30),
                pollIntervalMs: min(max(parsed.poll_interval_ms ?? 2000, 1000), 10000)
            )
            DispatchQueue.main.async { completion(.success(session)) }
        }.resume()
    }

    func pollWechatLogin(ticket: String, pollSecret: String, completion: @escaping (WechatPollStatus) -> Void) {
        guard let req = makeRequest(
            path: "/wechat/poll",
            method: "POST",
            body: ["ticket": ticket, "poll_secret": pollSecret, "lang": "zh"]
        ) else {
            DispatchQueue.main.async { completion(.failure("登录服务地址无效")) }
            return
        }
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if error != nil {
                DispatchQueue.main.async { completion(.failure("网络不太稳定，正在重试…")) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data,
                  let parsed = try? JSONDecoder().decode(LoginReply.self, from: data) else {
                let msg = Self.errorText(from: data, fallback: "扫码状态查询失败")
                DispatchQueue.main.async { completion(.failure(msg)) }
                return
            }
            switch parsed.status {
            case "pending":
                DispatchQueue.main.async { completion(.pending) }
            case "scanned":
                DispatchQueue.main.async { completion(.scanned) }
            case "expired":
                DispatchQueue.main.async { completion(.expired) }
            case "confirmed":
                guard let tok = parsed.token, !tok.isEmpty else {
                    DispatchQueue.main.async { completion(.failure("登录凭证缺失，请刷新二维码重试")) }
                    return
                }
                let mail = parsed.mail ?? ""
                let phone = parsed.phone ?? ""
                let label = parsed.email ?? (mail.isEmpty ? (phone.isEmpty ? "微信用户" : phone) : mail)
                let needsBind = mail.isEmpty && phone.isEmpty
                DispatchQueue.main.async {
                    self.completeLogin(token: tok, email: label, mail: mail, phone: phone, wechat: true)
                    completion(.confirmed(needsBindHint: needsBind))
                }
            default:
                DispatchQueue.main.async { completion(.pending) }
            }
        }.resume()
    }

    // MARK: 手机 / 邮箱验证码登录与绑定合并

    func sendCode(way: LoginWay, identifier: String, completion: @escaping (Result<Void, AuthAPIError>) -> Void) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: [String: Any]
        switch way {
        case .phone:
            guard let norm = LumoAccountHelper.normalizeCnPhone(trimmed) else {
                completion(.failure(AuthAPIError(message: "请填写 11 位中国大陆手机号")))
                return
            }
            body = ["phone": norm, "lang": "zh"]
        case .email:
            let mail = trimmed.lowercased()
            guard LumoAccountHelper.isValidEmail(mail) else {
                completion(.failure(AuthAPIError(message: "请填写正确的邮箱")))
                return
            }
            body = ["email": mail, "lang": "zh"]
        case .wechat:
            completion(.failure(AuthAPIError(message: "请使用微信扫码登录")))
            return
        }
        guard let req = makeRequest(path: "/code", method: "POST", body: body) else {
            completion(.failure(AuthAPIError(message: "登录服务地址无效")))
            return
        }
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "连接服务器失败：\(error.localizedDescription)"))) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let msg = Self.errorText(from: data, fallback: "验证码发送失败，请稍后再试")
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: msg))) }
                return
            }
            DispatchQueue.main.async { completion(.success(())) }
        }.resume()
    }

    func login(way: LoginWay, identifier: String, code: String, completion: @escaping (Result<Void, AuthAPIError>) -> Void) {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count == 6, trimmedCode.allSatisfy({ $0.isNumber }) else {
            completion(.failure(AuthAPIError(message: "请输入 6 位数字验证码")))
            return
        }
        let body: [String: Any]
        switch way {
        case .phone:
            guard let norm = LumoAccountHelper.normalizeCnPhone(identifier) else {
                completion(.failure(AuthAPIError(message: "请填写 11 位中国大陆手机号")))
                return
            }
            body = ["phone": norm, "code": trimmedCode, "lang": "zh"]
        case .email:
            let mail = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard LumoAccountHelper.isValidEmail(mail) else {
                completion(.failure(AuthAPIError(message: "请填写正确的邮箱")))
                return
            }
            body = ["email": mail, "code": trimmedCode, "lang": "zh"]
        case .wechat:
            completion(.failure(AuthAPIError(message: "请使用微信扫码登录")))
            return
        }
        guard let req = makeRequest(path: "/login", method: "POST", body: body) else {
            completion(.failure(AuthAPIError(message: "登录服务地址无效")))
            return
        }
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "连接服务器失败：\(error.localizedDescription)"))) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data,
                  let parsed = try? JSONDecoder().decode(LoginReply.self, from: data),
                  let tok = parsed.token, !tok.isEmpty else {
                let msg = Self.errorText(from: data, fallback: "登录失败，请检查验证码后重试")
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: msg))) }
                return
            }
            let mail = parsed.mail ?? ""
            let phone = parsed.phone ?? ""
            let label = parsed.email ?? (mail.isEmpty ? phone : mail)
            DispatchQueue.main.async {
                self.completeLogin(token: tok, email: label, mail: mail, phone: phone, wechat: parsed.wechat == true)
                completion(.success(()))
            }
        }.resume()
    }

    func bind(way: LoginWay, identifier: String, code: String, completion: @escaping (Result<Void, AuthAPIError>) -> Void) {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count == 6, trimmedCode.allSatisfy({ $0.isNumber }) else {
            completion(.failure(AuthAPIError(message: "请输入 6 位数字验证码")))
            return
        }
        let body: [String: Any]
        switch way {
        case .phone:
            guard let norm = LumoAccountHelper.normalizeCnPhone(identifier) else {
                completion(.failure(AuthAPIError(message: "请填写 11 位中国大陆手机号")))
                return
            }
            body = ["phone": norm, "code": trimmedCode, "lang": "zh"]
        case .email:
            let mail = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard LumoAccountHelper.isValidEmail(mail) else {
                completion(.failure(AuthAPIError(message: "请填写正确的邮箱")))
                return
            }
            body = ["email": mail, "code": trimmedCode, "lang": "zh"]
        case .wechat:
            completion(.failure(AuthAPIError(message: "请在登录页通过微信扫码关联")))
            return
        }
        guard let req = makeRequest(path: "/bind", method: "POST", body: body, auth: true) else {
            completion(.failure(AuthAPIError(message: "登录服务地址无效")))
            return
        }
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "连接服务器失败：\(error.localizedDescription)"))) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 {
                self.handleUnauthorized()
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: "登录已失效，请重新登录"))) }
                return
            }
            guard status == 200, let data,
                  let parsed = try? JSONDecoder().decode(LoginReply.self, from: data) else {
                let msg = Self.errorText(from: data, fallback: "绑定失败，请稍后再试")
                DispatchQueue.main.async { completion(.failure(AuthAPIError(message: msg))) }
                return
            }
            DispatchQueue.main.async {
                self.applyIdentity(email: parsed.email, mail: parsed.mail, phone: parsed.phone, wechat: parsed.wechat)
                // 绑定可能合并了两个账号，立即从云端拉取合并后的最新便签
                CloudSyncManager.shared.resetState()
                CloudSyncManager.shared.syncNow(reason: .bind)
                completion(.success(()))
            }
        }.resume()
    }
}
