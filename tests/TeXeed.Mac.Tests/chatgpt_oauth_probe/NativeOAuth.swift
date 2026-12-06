import AppKit
import Security

@main @MainActor
struct OAuthUIProbe {
    private enum ActivationProbe { case verify, measureSignedOut, measureAuthorized }

    private static let settingsBrowser = BrowserRelay()
    private static var revocationAttempt: (credential: AIOAuthAccount, profile: String)?
    private static var revocationResult: Bool?

    static func openMockBrowser(_ url: URL) -> Bool { settingsBrowser.open(url) }

    static func mockRevoke(_ credential: AIOAuthAccount, for profile: AIProfile) async -> Bool {
        revocationAttempt = (credential, profile.id)
        try? await until("The controlled revocation did not finish") { revocationResult != nil }
        return revocationResult ?? false
    }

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
        if CommandLine.arguments.contains("--measure-activate-signed-out") {
            try await nativeSettings(activation: .measureSignedOut)
            return
        }
        if CommandLine.arguments.contains("--measure-activate-authorized") {
            try await nativeSettings(activation: .measureAuthorized)
            return
        }
        if CommandLine.arguments.contains("--probe-activation") {
            try await nativeSettings(activation: .verify)
            return
        }
        if CommandLine.arguments.contains("--measure-logout") {
            try await nativeSettings(measureLogout: true)
            return
        }
        if CommandLine.arguments.contains("--measure-rename") {
            try await nativeSettings(measure: true)
            return
        }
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
        try await deny(second)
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

    private static func nativeSettings(measure: Bool = false, measureLogout: Bool = false,
                                       activation: ActivationProbe? = nil) async throws {
        let window = OffscreenWindow(contentRect: CGRect(x: -2400, y: -900, width: 890, height: 680),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        defer { withExtendedLifetime(delegate) {}; window.orderOut(nil) }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
        try check(window.representedURL == nil, "The welcome OAuth fixture started with a project")
        let root = try require(window.contentView)
        try press("AI 设置", in: root)
        let settings = try require(views(root).compactMap { $0 as? AISettingsView }.first { !$0.isHiddenOrHasHiddenAncestor })
        defer { settings.close() }
        try await until("AI connection list did not load") { settingsStatus(settings).contains("尚未添加连接。") }
        if let activation {
            try await nativeActivation(activation, root: root, settings: settings)
            return
        }
        if measureLogout {
            let profile = AIProfile(id: UUID().uuidString, name: "Fixture OAuth", baseUrl: AIOAuth.endpoint,
                                    model: "", reasoningEffort: "", kind: "chatgpt")
            try await save(profile)
            settings.close()
            settings.open()
            try await until("Native settings did not load the logout fixture") { settingsStatus(settings).contains(profile.name) }
            try await sampleLogout(profile, settings: settings)
            return
        }
        try press("新建连接向导", in: settings)
        try press("ChatGPT OAuth", in: settings)
        let name = try require(views(settings).compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == "TeXeed.AISettings.ConnectionName" })
        name.stringValue = "Synthetic OAuth settings"
        let login = try require(button("登录并保存", in: settings))
        let back = try require(button("上一步", in: settings))
        click(login)
        let authorized = try await waitURL(settingsBrowser)
        try check(AIOAuth.authorizationURL(authorized.absoluteString) == authorized, "AI settings offered an invalid browser URL")
        try check(login.title == "取消登录" && login.isEnabled && back.isEnabled &&
                  settingsStatus(settings).contains("请在系统浏览器中完成授权。"), "Settings did not show the pending native login state")
        click(login)
        try check(window.attachedSheet == nil && login.title == "登录并保存" && login.isEnabled &&
                  back.isEnabled && settingsStatus(settings).contains("已取消登录。"),
                  "Cancelling native OAuth did not restore the settings tab")
        click(login)
        let denied = try await waitURL(settingsBrowser)
        try await deny(denied)
        try await until("Failed authorization did not restore retry in the same welcome tab") {
            login.title == "登录并保存" && settingsStatus(settings).contains(where: { $0.contains("授权未完成") }) && back.isEnabled
        }
        click(login)
        let background = try await waitURL(settingsBrowser)
        if measure {
            click(login)
        } else {
            try press("← 返回欢迎页", in: root)
            try check(settings.isHiddenOrHasHiddenAncestor && button("AI 设置", in: root) != nil,
                      "In-flight authorization blocked returning to the welcome page")
            try press("AI 设置", in: root)
            try check(button("取消登录", in: settings) === login && name.stringValue == "Synthetic OAuth settings",
                      "Reopening welcome settings replaced the pending authorization editor")
            try press("← 返回欢迎页", in: root)
            try await deny(background)
            try press("AI 设置", in: root)
            try await until("Returning to welcome lost the in-flight login result or editor") {
                settingsStatus(settings).contains(where: { $0.contains("授权未完成") }) &&
                    name.stringValue == "Synthetic OAuth settings" && button("登录并保存", in: settings) === login
            }
        }
        try press("上一步", in: settings)
        try press("返回连接列表", in: settings)
        try press("← 返回欢迎页", in: root)
        let afterCancelled = try await profiles()
        try check(afterCancelled.profiles.isEmpty, "Cancelled/failed authorization wrote a connection")

        let oauth = AIProfile(id: UUID().uuidString, name: "Fixture OAuth", baseUrl: AIOAuth.endpoint,
                              model: "", reasoningEffort: "", kind: "chatgpt")
        let other = AIProfile(id: UUID().uuidString, name: "Fixture Magpie", baseUrl: "http://127.0.0.1:1/v1",
                               model: "", reasoningEffort: "", kind: "magpie")
        try await save(oauth)
        try await save(other)
        try press("AI 设置", in: root)
        try await until("Welcome settings did not load the seeded connections") { settingsStatus(settings).contains(oauth.name) }
        try edit(oauth.name, in: settings)
        try press("登录 ChatGPT", in: settings)
        _ = try await waitURL(settingsBrowser)
        let rename = try require(button("保存", in: settings))
        try check(rename.isEnabled && name.isEnabled, "Login disabled unrelated name controls")
        name.stringValue = "Obsolete profile name"
        let heapBefore = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        click(rename)
        let finalName = "Saved without login"
        name.stringValue = finalName
        click(rename)
        let clickMs = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        if measure {
            var settledMs: Double?
            let clock = ContinuousClock(), deadline = clock.now + .milliseconds(700)
            while clock.now < deadline {
                if settledMs == nil, button("新建连接向导", in: settings) != nil && settingsStatus(settings).contains(finalName) {
                    settledMs = (ProcessInfo.processInfo.systemUptime - start) * 1_000
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            root.layoutSubtreeIfNeeded()
            let visible = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let heapDelta = heapBytes() - heapBefore
            let actual = try await profiles()
            let stored = actual.profiles.first { $0.id == oauth.id }?.name == finalName
            let sample: [String: Any] = ["clickMs": clickMs, "settledMs": settledMs.map { $0 as Any } ?? NSNull(),
                "liveHeapDeltaBytes": heapDelta, "visibleControls": visible.count, "savedLatest": stored]
            let data = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
            log(String(decoding: data, as: UTF8.self))
            return
        }
        try await until("Saving a name while authorization waited was ignored") {
            button("新建连接向导", in: settings) != nil && settingsStatus(settings).contains(finalName)
        }
        let renamed = try await profiles()
        try check(renamed.profiles.first { $0.id == oauth.id }?.name == finalName && renamed.activeProfileId == nil,
                  "Rapid replacement saved the wrong profile or activated it")

        try edit(finalName, in: settings)
        try press("登录 ChatGPT", in: settings)
        _ = try await waitURL(settingsBrowser)
        name.stringValue = "Cancelled queued change"
        try press("保存", in: settings)
        try press("取消", in: settings)
        let activate = try require(views(settings).compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityLabel() == "激活「\(other.name)」" && !$0.isHiddenOrHasHiddenAncestor
        })
        if let action = activate.action { activate.sendAction(action, to: activate.target) }
        try await until("Switching connection after leaving authorization did not complete") {
            try await profiles().activeProfileId == other.id
        }
        let switched = try await profiles()
        try check(switched.profiles.first { $0.id == oauth.id }?.name == finalName,
                  "A queued change survived cancellation during the account switch")
        try check(window.representedURL == nil && window.attachedSheet == nil, "OAuth unexpectedly opened a project or a modal session")
        log("PASS: no-project welcome navigation, actual callback cancellation/denial and retry, saved the latest unrelated edit during OAuth, and switched to the second saved connection.")
        try await nativeLogout(oauth, withName: finalName, other: other, settings: settings)
    }

    private static func nativeLogout(_ oauth: AIProfile, withName name: String, other: AIProfile, settings: AISettingsView) async throws {
        let fixture = logoutFixture()
        defer { try? AIOAuth.unlink(oauth) }

        for outcome in [false, true] {
            try AIOAuth.store(fixture, for: oauth)
            try await until("Connection list did not settle before logout") { button("新建连接向导", in: settings) != nil }
            if outcome {
                let toggle = try require(views(settings).compactMap { $0 as? NSSwitch }.first {
                    $0.accessibilityLabel() == "激活「\(name)」" && !$0.isHiddenOrHasHiddenAncestor
                })
                if let action = toggle.action { toggle.sendAction(action, to: toggle.target) }
                try await until("OAuth profile failed to activate") {
                    settingsStatus(settings).contains("已激活「\(name)」。")
                }
            }

            revocationAttempt = nil
            revocationResult = nil
            try edit(name, in: settings)
            try press("退出登录", in: settings)
            try await until("Native logout did not hand off to remote revocation") { revocationAttempt != nil }
            let attempt = try require(revocationAttempt)
            try check(attempt.profile == oauth.id && attempt.credential == fixture, "Logout attempted to revoke an unrelated account")
            let remaining = try AIOAuth.account(for: oauth)
            let saved = try await profiles()
            try check(remaining == nil && saved.activeProfileId == (outcome ? nil : other.id),
                      "Local logout was not durable before waiting or changed an unrelated active connection")
            try check(button("登录 ChatGPT", in: settings)?.isEnabled == true &&
                      button("退出登录", in: settings)?.isEnabled == false &&
                      settingsStatus(settings).contains("已清除本机登录，正在撤销远端授权。"), "Waiting for revocation blocked the editor")
            if outcome {
                var activate = BridgeRequest("aiActivate")
                activate.profileId = other.id
                activate.activateProfile = true
                let switched: AIProfiles = try await Bridge.required(activate)
                try check(switched.activeProfileId == other.id, "Pending OAuth revocation blocked a separate connection update")
            }

            revocationResult = outcome
            try await until("The remote result was not displayed in the editor") {
                let status = settingsStatus(settings)
                return outcome ? status.contains("已退出 ChatGPT。") : status.contains(where: { $0.contains("远端撤销未确认") })
            }
            let latest = try await profiles()
            try check(latest.activeProfileId == other.id, "Finishing logout overwrote the unrelated active connection")
            try press("取消", in: settings)
        }
        log("PASS: Native logout cleared only the selected credential before remote revocation, preserved an unrelated active connection, and showed both service results.")
    }

    private static func sampleLogout(_ profile: AIProfile, settings: AISettingsView) async throws {
        try AIOAuth.store(logoutFixture(), for: profile)
        defer { try? AIOAuth.unlink(profile) }
        try edit(profile.name, in: settings)
        revocationResult = true
        let heapBefore = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        try press("退出登录", in: settings)
        let dispatched = ProcessInfo.processInfo.systemUptime
        try await until("The logout did not clear the local editor state", interval: 2) {
            button("登录 ChatGPT", in: settings) != nil && button("退出登录", in: settings)?.isEnabled == false
        }
        let local = ProcessInfo.processInfo.systemUptime
        try await until("The logout result did not settle", interval: 2) {
            let status = settingsStatus(settings)
            return status.contains("已退出登录。") || status.contains("已退出 ChatGPT。")
        }
        settings.layoutSubtreeIfNeeded()
        let finished = ProcessInfo.processInfo.systemUptime
        let visible = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let measurement: [String: Any] = [
            "dispatchMs": (dispatched - start) * 1_000, "localMs": (local - start) * 1_000,
            "settledMs": (finished - start) * 1_000, "liveHeapDeltaBytes": heapBytes() - heapBefore,
            "visibleControls": visible.count, "mockRevocation": revocationAttempt != nil
        ]
        log(String(decoding: try JSONSerialization.data(withJSONObject: measurement, options: .sortedKeys), as: UTF8.self))
    }

    private static func nativeActivation(_ probe: ActivationProbe, root: NSView, settings: AISettingsView) async throws {
        let oauth = AIProfile(id: UUID().uuidString, name: "Fixture OAuth", baseUrl: AIOAuth.endpoint,
                              model: "oauth-default", reasoningEffort: "high", kind: "chatgpt")
        let other = AIProfile(id: UUID().uuidString, name: "Fixture Magpie", baseUrl: "http://127.0.0.1:1/v1",
                               model: "other-default", reasoningEffort: "low", kind: "magpie")
        defer { try? AIOAuth.unlink(oauth) }
        try await save(oauth)
        try await save(other, activate: true)
        try AIOAuth.store(logoutFixture(), for: oauth)

        func reopen() async throws {
            try press("← 返回欢迎页", in: root)
            try press("AI 设置", in: root)
            try await until("Welcome settings did not load the activation fixture") {
                (try? connectionSwitch(other.name, active: true, in: settings))?.state == .on
            }
        }
        try await reopen()
        revocationAttempt = nil
        revocationResult = true
        try edit(oauth.name, in: settings)
        try press("退出登录", in: settings)
        try await until("Synthetic logout did not finish") { settingsStatus(settings).contains("已退出 ChatGPT。") }
        try check(revocationAttempt?.profile == oauth.id, "Logout did not use the synthetic account")
        try press("取消", in: settings)

        if probe == .measureAuthorized {
            try reportActivation(try await activateExpired(oauth, alongside: other, in: settings))
            return
        }

        let home = try require(ProcessInfo.processInfo.environment["TEXEED_HOME"])
        let configuration = URL(fileURLWithPath: home).appendingPathComponent("ai/mac-profiles.json")
        let previous = try Data(contentsOf: configuration)
        let failure = "该连接尚未配置完成或已被删除。"
        settings.layoutSubtreeIfNeeded()
        let rejectedSample = try await sampleActivation(oauth, settings: settings, acceptedOrRejected: failure)
        let unchanged = try Data(contentsOf: configuration) == previous
        let signedOut = try await profiles()
        let rejected = signedOut.activeProfileId == other.id && unchanged
        if probe == .measureSignedOut {
            var report = rejectedSample
            report["rejected"] = rejected
            report["profileBytesUnchanged"] = unchanged
            try reportActivation(report)
            return
        }

        try check(rejected && signedOut.profiles == [oauth, other], "The signed-out row displaced the active configuration")
        try check(settingsStatus(settings).contains(failure), "No visible activation explanation")
        let signedOutRow = try connectionSwitch(oauth.name, active: false, in: settings)
        try check(signedOutRow.state == .off, "Signed-out toggle remained on")
        try await reopen()
        let attempt = try connectionSwitch(oauth.name, active: false, in: settings)
        try check(attempt.state == .off, "Reopening activated the signed-out account")
        let active = try connectionSwitch(other.name, active: true, in: settings)
        if let action = attempt.action { attempt.sendAction(action, to: attempt.target) }
        if let action = active.action { active.sendAction(action, to: active.target) }
        try await until("A newer, valid deactivation was lost") {
            settingsStatus(settings).contains("已停用「\(other.name)」。")
        }
        let deactivated = try await profiles()
        try check(deactivated.activeProfileId == nil, "A denied request overwrote a newer switch action")
        _ = try await activateExpired(oauth, alongside: other, in: settings)

        try AIOAuth.unlink(oauth)
        let legacyActive = try connectionSwitch(oauth.name, active: true, in: settings)
        if let action = legacyActive.action { legacyActive.sendAction(action, to: legacyActive.target) }
        try await until("A previously active signed-out connection could not be disabled") {
            settingsStatus(settings).contains("已停用「\(oauth.name)」。")
        }
        let final = try await profiles()
        try check(final.activeProfileId == nil && final.profiles == [oauth, other], "Disabling old configuration lost an existing profile")
        log("PASS: the welcome list rejected a signed-out OAuth activation across reopening, preserved the newer switch action, and accepted a stored expired account without login.")
    }

    private static func activateExpired(_ oauth: AIProfile, alongside other: AIProfile, in settings: AISettingsView) async throws -> [String: Any] {
        try AIOAuth.store(logoutFixture(expiresAt: 1), for: oauth)
        settings.layoutSubtreeIfNeeded()
        let sample = try await sampleActivation(oauth, settings: settings)
        let authorized = try await profiles()
        try check(authorized.activeProfileId == oauth.id && authorized.profiles == [oauth, other], "Stored expired credentials were blocked or changed the profile defaults")
        return sample
    }

    private static func reportActivation(_ measurement: [String: Any]) throws {
        log(String(decoding: try JSONSerialization.data(withJSONObject: measurement, options: .sortedKeys), as: UTF8.self))
    }

    private static func sampleActivation(_ profile: AIProfile, settings: AISettingsView,
                                         acceptedOrRejected: String? = nil) async throws -> [String: Any] {
        let toggle = try connectionSwitch(profile.name, active: false, in: settings)
        let activated = "已激活「\(profile.name)」。"
        let heapBefore = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        if let action = toggle.action { toggle.sendAction(action, to: toggle.target) }
        let dispatched = ProcessInfo.processInfo.systemUptime
        try await until("Activation did not finish", interval: 2) {
            settingsStatus(settings).contains { $0 == activated || $0 == acceptedOrRejected }
        }
        settings.layoutSubtreeIfNeeded()
        let finished = ProcessInfo.processInfo.systemUptime
        let heapDelta = heapBytes() - heapBefore
        let visible = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return ["dispatchMs": (dispatched - start) * 1_000, "settledMs": (finished - start) * 1_000,
                "liveHeapDeltaBytes": heapDelta, "visibleControls": visible.count]
    }

    private static func connectionSwitch(_ name: String, active: Bool, in settings: AISettingsView) throws -> NSSwitch {
        let label = (active ? "停用" : "激活") + "「\(name)」"
        return try require(views(settings).compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    private static func logoutFixture(expiresAt: Int64 = Int64(Date().timeIntervalSince1970) + 3600) -> AIOAuthAccount {
        AIOAuthAccount(clientId: "logout-probe-registration", subject: "logout-probe-subject",
            email: "logout-probe@example.invalid", accessToken: "fixture-access", refreshToken: "fixture-refresh",
            idToken: "fixture-id", scope: "chatgpt.tokens.use.direct",
            expiresAt: expiresAt)
    }

    private static func profiles() async throws -> AIProfiles { try await Bridge.required(BridgeRequest("aiProfiles")) }

    private static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func save(_ profile: AIProfile, activate: Bool = false) async throws {
        var request = BridgeRequest("aiConfigure")
        request.aiProfile = profile
        request.activateProfile = activate
        let _: AIProfiles = try await Bridge.required(request)
    }

    private static func deny(_ address: URL) async throws {
        let parameters = try query(address)
        let redirect = try require(parameters["redirect_uri"])
        let state = try require(parameters["state"])
        var callback = try require(URLComponents(string: redirect))
        try check(callback.host == "127.0.0.1" && callback.path == "/auth/callback", "The flow used the wrong loopback handler")
        callback.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "error", value: "access_denied")]
        let (_, receipt) = try await URLSession.shared.data(from: try require(callback.url))
        try check((receipt as? HTTPURLResponse)?.statusCode == 200, "Local browser callback was not processed")
    }

    private static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    private static func click(_ control: NSButton) {
        if let action = control.action { control.sendAction(action, to: control.target) }
    }

    private static func press(_ title: String, in view: NSView) throws { click(try require(button(title, in: view))) }

    private static func edit(_ name: String, in settings: AISettingsView) throws {
        let label = try require(views(settings).compactMap { $0 as? NSTextField }.first { $0.stringValue == name })
        try press("编辑", in: try require(label.superview?.superview))
    }

    private static func until(_ message: String, interval: Int = 30, _ predicate: @MainActor () async throws -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < limit {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(interval))
        }
        throw ProbeError(message)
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

    private final class OffscreenWindow: TeXeedWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private struct ProbeError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
