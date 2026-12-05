import AppKit
import Security

@main @MainActor
private struct OAuthUIProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await run()
                log("PASS completed native OAuth probe")
                Darwin.exit(0)
            } catch {
                FileHandle.standardError.write(Data(("FAIL: " + error.localizedDescription + "\n").utf8))
                Darwin.exit(1)
            }
        }
        app.run()
        Darwin.exit(1)
    }

    private static func run() async throws {
        let candidate = URL(string: "https://auth.openai.com/api/accounts/authorize?response_type=code")!
        try check(AIOAuth.authorizationURL(candidate.absoluteString) == candidate, "Valid issuer URL was dropped")
        for invalid in [
            "https://auth.openai.com.example.invalid/api/accounts/authorize",
            "https://fake@auth.openai.com/api/accounts/authorize",
            "http://auth.openai.com/api/accounts/authorize",
            "https://auth.openai.com:444/api/accounts/authorize",
            "https://auth.openai.com/api/accounts/oauth/token"
        ] {
            try check(AIOAuth.authorizationURL(invalid) == nil, "Unsafe launch destination accepted")
        }

        let browser = BrowserRelay()
        let cancelled = Task { try await AIOAuth.signIn(prior: nil, open: browser.open) }
        let first = try await waitURL(browser)
        let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
        try check(profiles.profiles.isEmpty, "Unrelated settings call failed while the native login awaited the browser")
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw ProbeError("OAuth cancellation completed with a credential")
        } catch is CancellationError {}
        let denied = Task { try await AIOAuth.signIn(prior: nil, open: browser.open) }
        let second = try await waitURL(browser)
        let firstQuery = try query(first)
        let secondQuery = try query(second)
        try check(firstQuery["ext_agent_host_id"] == secondQuery["ext_agent_host_id"], "Native host ID changed across attempts")
        try check(firstQuery["state"] != secondQuery["state"], "OAuth attempts reused the state value")
        let redirect = try require(secondQuery["redirect_uri"])
        let state = try require(secondQuery["state"])
        var callback = try require(URLComponents(string: redirect))
        try check(callback.host == "127.0.0.1" && callback.path == "/auth/callback", "The flow used the wrong loopback handler")
        callback.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "error", value: "access_denied")]
        let (_, receipt) = try await URLSession.shared.data(from: try require(callback.url))
        try check((receipt as? HTTPURLResponse)?.statusCode == 200, "Local browser callback was not processed")
        do {
            _ = try await denied.value
            throw ProbeError("The denied callback returned an account")
        } catch let error as BridgeError {
            try check(error.localizedDescription.contains("授权未完成"), "The denied callback did not surface the service result")
        }
        let launchFailure = Task { try await AIOAuth.signIn(prior: nil, open: { _ in false }) }
        do {
            _ = try await launchFailure.value
            throw ProbeError("An unavailable browser returned a credential")
        } catch let error as BridgeError {
            try check(error.localizedDescription.contains("无法打开 ChatGPT 授权页面"), "Launch error lacked a usable explanation")
        }
        log("PASS: native AIOAuth → actual bridge → local callback, validated launch URL, repeated cancellation and denial, and kept unrelated settings responsive.")

        try await nativeSettings()

        let profile = AIProfile(id: "oauth-probe-" + UUID().uuidString, name: "temporary test entry",
                                baseUrl: AIOAuth.endpoint, model: "fixture", reasoningEffort: "", kind: "chatgpt")
        defer {
            let identity: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: "TeXeed.Desktop.ChatGPT", kSecAttrAccount as String: profile.id]
            SecItemDelete(identity as CFDictionary)
        }
        let fixture = AIOAuthAccount(clientId: "synthetic-id", subject: "synthetic-subject", email: "synthetic@example.invalid",
                                      accessToken: "temporary-ui-fixture-token", refreshToken: "temporary-ui-fixture-refresh",
                                      idToken: "temporary-ui-fixture-id", scope: "chatgpt.tokens.use.direct",
                                      expiresAt: Int64(Date().timeIntervalSince1970) + 3600)
        try AIOAuth.store(fixture, for: profile)
        let reread = try AIOAuth.account(for: profile)
        let bearer = try await AIOAuth.bearer(for: profile)
        try check(reread == fixture && bearer == fixture.accessToken, "ChatGPT fixture did not survive native Keychain save/load")
        log("PASS: unique temporary OAuth identity round-tripped in the actual native Keychain and supplied its current bearer.")
    }

    private static func nativeSettings() async throws {
        let window = NSWindow(contentRect: CGRect(x: -2400, y: 70, width: 890, height: 680),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        let browser = BrowserRelay()
        let settings = AISettingsView(openAuthorization: browser.open)
        window.contentView = settings
        try require(views(settings).compactMap { $0 as? NSButton }.first { $0.title == "新建连接向导" }).performClick(nil)
        try require(views(settings).compactMap { $0 as? NSButton }.first { $0.title == "ChatGPT OAuth" }).performClick(nil)
        let name = try require(views(settings).compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == "TeXeed.AISettings.ConnectionName" })
        name.stringValue = "Synthetic OAuth settings"
        let login = try require(views(settings).compactMap { $0 as? NSButton }.first { $0.title == "登录并保存" })
        let back = try require(views(settings).compactMap { $0 as? NSButton }.first { $0.title == "上一步" })
        login.performClick(nil)
        let authorized = try await waitURL(browser)
        try check(AIOAuth.authorizationURL(authorized.absoluteString) == authorized, "AI settings offered an invalid browser URL")
        try check(login.title == "取消登录" && login.isEnabled && back.isEnabled &&
                  settingsStatus(settings).contains("请在系统浏览器中完成授权。"), "Settings did not show the pending native login state")
        login.performClick(nil)
        try check(window.attachedSheet == nil && login.title == "登录并保存" && login.isEnabled &&
                  back.isEnabled && settingsStatus(settings).contains("已取消登录。"),
                  "Cancelling native OAuth did not restore the settings tab")
        let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
        try check(profiles.profiles.isEmpty, "Cancelling authorization wrote a setting")
        settings.close()
        window.orderOut(nil)
        log("PASS: selected ChatGPT OAuth in native AI Settings, clicked Login then Cancel, and left the settings tab usable.")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func settingsStatus(_ view: NSView) -> [String] {
        views(view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private static func waitURL(_ browser: BrowserRelay) async throws -> URL {
        let end = ContinuousClock.now.advanced(by: .seconds(10))
        while browser.urls.isEmpty {
            if ContinuousClock.now >= end { throw ProbeError("The native authorization progress was not received") }
            try await Task.sleep(for: .milliseconds(40))
        }
        return browser.urls.removeFirst()
    }

    private static func query(_ url: URL) throws -> [String: String] {
        let parts = try require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } })
    }

    private static func check(_ test: @autoclosure () -> Bool, _ message: String) throws {
        if !test() { throw ProbeError(message) }
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw ProbeError("OAuth progress lacks a required value") }
        return value
    }

    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    private final class BrowserRelay {
        var urls: [URL] = []
        func open(_ url: URL) -> Bool {
            urls.append(url)
            return true
        }
    }

    private struct ProbeError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
