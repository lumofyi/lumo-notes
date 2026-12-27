import Foundation
import Security

// MARK: - 本地 AI 周报配置(开源零依赖:API Key 仅存本机 macOS Keychain,直连 OpenAI 兼容接口)

struct AIReportError: Error {
    let message: String
}

enum AIKeychain {
    static let service = "com.lumofyi.lumo-notes.ai"
    static let account = "api-key"

    @discardableResult
    static func save(_ value: String, service: String = service, account: String = account) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func load(service: String = service, account: String = account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(service: String = service, account: String = account) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

final class LocalAIConfig: ObservableObject {
    static let shared = LocalAIConfig()

    static let defaultEndpoint = "https://api.deepseek.com/chat/completions"
    static let defaultModel = "deepseek-chat"

    private let endpointKey = "ai.endpoint"
    private let modelKey = "ai.model"

    @Published var endpoint: String {
        didSet { UserDefaults.standard.set(endpoint, forKey: endpointKey) }
    }
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: modelKey) }
    }
    @Published private(set) var hasAPIKey: Bool

    private init() {
        let savedEndpoint = UserDefaults.standard.string(forKey: endpointKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        endpoint = savedEndpoint.isEmpty ? Self.defaultEndpoint : savedEndpoint

        let savedModel = UserDefaults.standard.string(forKey: modelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        model = savedModel.isEmpty ? Self.defaultModel : savedModel

        hasAPIKey = !(AIKeychain.load() ?? "").isEmpty
    }

    func loadAPIKey() -> String? {
        guard let key = AIKeychain.load()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    @discardableResult
    func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ok = AIKeychain.save(trimmed)
        if ok { hasAPIKey = true }
        return ok
    }

    func clearAPIKey() {
        AIKeychain.delete()
        hasAPIKey = false
    }

    func resetDefaults() {
        endpoint = Self.defaultEndpoint
        model = Self.defaultModel
    }

    /// 构造 OpenAI 兼容 /chat/completions 请求(纯函数,便于单元测试)
    static func buildChatRequest(endpoint: String, apiKey: String, model: String, prompt: String) -> URLRequest? {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleanEndpoint), AppUpdateChecker.isAllowedDownloadURL(url) else {
            return nil
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: [String: Any] = [
            "model": cleanModel.isEmpty ? defaultModel : cleanModel,
            "messages": [["role": "user", "content": prompt]],
            "stream": false,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = jsonData
        return request
    }
}

enum AIReportClient {
    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        struct APIError: Decodable { let message: String? }
        let choices: [Choice]?
        let error: APIError?
    }

    /// 从本机 Keychain 读取 Key,通过 HTTPS 直连用户配置的 OpenAI 兼容接口生成周报,
    /// 不经由任何作者自建中转服务器。
    static func generateReport(prompt: String, completion: @escaping (Result<String, AIReportError>) -> Void) {
        let config = LocalAIConfig.shared
        guard let apiKey = config.loadAPIKey() else {
            completion(.failure(AIReportError(message: "请先点击右上角齿轮配置 API Key（仅存本机钥匙串）")))
            return
        }
        guard let request = LocalAIConfig.buildChatRequest(
            endpoint: config.endpoint,
            apiKey: apiKey,
            model: config.model,
            prompt: prompt
        ) else {
            completion(.failure(AIReportError(message: "接口地址无效,请输入有效的 https:// 地址（本地调试可用 localhost）")))
            return
        }

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                DispatchQueue.main.async {
                    completion(.failure(AIReportError(message: "连接 AI 接口失败:\(error.localizedDescription)")))
                }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = data.flatMap { try? JSONDecoder().decode(ChatResponse.self, from: $0) }
            guard status == 200 else {
                let message = parsed?.error?.message ?? "AI 接口返回错误（HTTP \(status)）"
                DispatchQueue.main.async { completion(.failure(AIReportError(message: message))) }
                return
            }
            guard let content = parsed?.choices?.first?.message.content.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty else {
                DispatchQueue.main.async { completion(.failure(AIReportError(message: "未能解析 AI 返回内容"))) }
                return
            }
            DispatchQueue.main.async { completion(.success(content)) }
        }.resume()
    }
}
