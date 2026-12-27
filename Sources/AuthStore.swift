import Foundation
import Security

// MARK: - 钥匙串小工具(session token 是敏感信息,不能像 config.json 那样存明文)

enum Keychain {
    private static let service = "com.lumofyi.lumo-notes.auth"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary) // 先删旧的,避免"已存在"报错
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

// MARK: - 登录状态与账号信息

/// 可选的自托管同步后端地址。开源版本默认不绑定任何私有服务器;
/// 如需联调自建 Go 后端,通过环境变量 LUMO_NOTES_SERVER_URL 或 Info.plist 的 LumoNotesServerURL 指定。
var backendBaseURL: String {
    if let env = ProcessInfo.processInfo.environment["LUMO_NOTES_SERVER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !env.isEmpty {
        return env
    }
    if let plist = Bundle.main.infoDictionary?["LumoNotesServerURL"] as? String {
        return plist.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return ""
}

final class AuthStore: ObservableObject {
    static let shared = AuthStore()

    @Published private(set) var isLoggedIn: Bool = false
    @Published private(set) var phone: String = ""

    private let tokenAccount = "session-token"
    private let phoneAccount = "session-phone"
    private(set) var token: String?

    /// App 启动时调用一次:本地存过 token 就直接认为已登录,不用每次都联网校验——
    /// 简化处理,真同步接口以后可以在第一次请求失败时(401)顺带触发登出。
    func loadFromKeychain() {
        if let saved = Keychain.load(account: tokenAccount) {
            token = saved
            phone = Keychain.load(account: phoneAccount) ?? ""
            isLoggedIn = true
        }
    }

    func logout() {
        Keychain.delete(account: tokenAccount)
        Keychain.delete(account: phoneAccount)
        token = nil
        isLoggedIn = false
        phone = ""
    }

    private func completeLogin(token: String, phone: String) {
        Keychain.save(token, account: tokenAccount)
        Keychain.save(phone, account: phoneAccount)
        self.token = token
        self.phone = phone
        self.isLoggedIn = true
    }

    // MARK: 手机验证码登录

    private struct RequestCodeResponse: Decodable {
        let sent: Bool
        let dev_code: String?
    }

    private struct VerifyResponse: Decodable {
        let token: String
        let phone: String
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    /// 请求验证码。devCode 只有后端处于开发模式(没配真实短信账号)时才会有值,
    /// 拿到就顺手带上,方便本地测试时不用真的收短信。
    func requestCode(phone: String, onSuccess: @escaping (_ devCode: String?) -> Void, onFailure: @escaping (String) -> Void) {
        let base = backendBaseURL
        guard !base.isEmpty, let url = URL(string: "\(base)/auth/phone/code") else {
            onFailure("未配置自托管同步服务器地址（LUMO_NOTES_SERVER_URL）"); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["phone": phone])

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                DispatchQueue.main.async { onFailure("连接后端失败:\(error.localizedDescription)") }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data, let parsed = try? JSONDecoder().decode(RequestCodeResponse.self, from: data) else {
                let message = data.flatMap { try? JSONDecoder().decode(ErrorResponse.self, from: $0) }?.error ?? "验证码发送失败"
                DispatchQueue.main.async { onFailure(message) }
                return
            }
            DispatchQueue.main.async { onSuccess(parsed.dev_code) }
        }.resume()
    }

    /// 用验证码登录。
    func verifyCode(phone: String, code: String, onSuccess: @escaping () -> Void, onFailure: @escaping (String) -> Void) {
        let base = backendBaseURL
        guard !base.isEmpty, let url = URL(string: "\(base)/auth/phone/verify") else {
            onFailure("未配置自托管同步服务器地址（LUMO_NOTES_SERVER_URL）"); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["phone": phone, "code": code])

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                DispatchQueue.main.async { onFailure("连接后端失败:\(error.localizedDescription)") }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data, let parsed = try? JSONDecoder().decode(VerifyResponse.self, from: data) else {
                let message = data.flatMap { try? JSONDecoder().decode(ErrorResponse.self, from: $0) }?.error ?? "登录失败"
                DispatchQueue.main.async { onFailure(message) }
                return
            }
            DispatchQueue.main.async {
                self.completeLogin(token: parsed.token, phone: parsed.phone)
                onSuccess()
            }
        }.resume()
    }
}
