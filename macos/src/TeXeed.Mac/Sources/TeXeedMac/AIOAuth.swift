import AppKit
import Security

struct AIOAuthAccount: Codable, Equatable, Sendable {
    let clientId: String
    let subject: String
    let email: String
    let accessToken: String
    let refreshToken: String
    let idToken: String
    let scope: String
    let expiresAt: Int64

    var isCurrent: Bool { Date(timeIntervalSince1970: Double(expiresAt)).timeIntervalSinceNow > 120 }
}

@MainActor enum AIOAuth {
    static let endpoint = "https://api.openai.com/v1"
    private static let service = "TeXeed.Desktop.ChatGPT"
    private static var refreshes: [String: Task<AIOAuthAccount, Error>] = [:]

    static func account(for profile: AIProfile) throws -> AIOAuthAccount? {
        var query = identity(profile)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data else { throw BridgeError(message: "无法读取 ChatGPT 授权。") }
        return try JSONDecoder().decode(AIOAuthAccount.self, from: data)
    }

    static func store(_ account: AIOAuthAccount, for profile: AIProfile) throws {
        let query = identity(profile)
        let data = try JSONEncoder().encode(account)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try check(SecItemAdd(attributes as CFDictionary, nil))
        } else { try check(status) }
    }

    static func unlink(_ profile: AIProfile) throws {
        let status = SecItemDelete(identity(profile) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
        refreshes.removeValue(forKey: profile.id)?.cancel()
    }

    static func revoke(_ account: AIOAuthAccount, for profile: AIProfile) async -> Bool {
        var request = BridgeRequest("aiOAuthRevoke")
        request.profileId = profile.id
        request.oauthAccount = account
        return (try? await Bridge.required(request)) ?? false
    }

    static func bearer(for profile: AIProfile) async throws -> String? {
        if profile.kind == "agy" { return nil }
        guard profile.kind == "chatgpt" else { return try AIKeychain.read(profile: profile) }
        guard profile.baseUrl == endpoint, let stored = try account(for: profile) else {
            throw BridgeError(message: "请在 AI 设置中登录此 ChatGPT 连接。")
        }
        if stored.isCurrent { return stored.accessToken }
        if let refreshing = refreshes[profile.id] { return try await refreshing.value.accessToken }
        let refreshing = Task<AIOAuthAccount, Error> {
            var request = BridgeRequest("aiOAuthRefresh")
            request.profileId = profile.id
            request.oauthAccount = stored
            let updated: AIOAuthAccount = try await Bridge.required(request)
            guard let latest = try account(for: profile), latest.subject == updated.subject, latest.clientId == updated.clientId else {
                throw BridgeError(message: "授权已切换，请重新选择连接。")
            }
            if latest != stored { return latest }
            try store(updated, for: profile)
            return updated
        }
        refreshes[profile.id] = refreshing
        defer { refreshes[profile.id] = nil }
        return try await refreshing.value.accessToken
    }

    static func signIn(prior: AIOAuthAccount?, open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) async throws -> AIOAuthAccount {
        let attempt = LoginAttempt()
        let task = Task<AIOAuthAccount, Error> {
            var request = BridgeRequest("aiOAuthLogin")
            request.oauthAccount = prior
            return try await Bridge.streaming(request) { progress in
                guard progress.event == "oauthAuthorize" else { return }
                guard !attempt.opened, let raw = progress.text, let address = authorizationURL(raw), open(address) else {
                    attempt.failed = true
                    attempt.task?.cancel()
                    return
                }
                attempt.opened = true
            }
        }
        attempt.task = task
        defer { attempt.task = nil }
        do {
            return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        } catch {
            if attempt.failed { throw BridgeError(message: "无法打开 ChatGPT 授权页面。") }
            throw error
        }
    }

    static func authorizationURL(_ raw: String) -> URL? {
        guard let parts = URLComponents(string: raw), parts.scheme == "https", parts.host == "auth.openai.com",
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.path == "/api/accounts/authorize", parts.fragment == nil else { return nil }
        return parts.url
    }

    private final class LoginAttempt {
        var opened = false
        var failed = false
        var task: Task<AIOAuthAccount, Error>?
    }

    private static func identity(_ profile: AIProfile) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: profile.id]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "无法访问 ChatGPT 授权的钥匙串项目。"
            throw BridgeError(message: message)
        }
    }
}
