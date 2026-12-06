import AppKit
import Darwin

@MainActor final class SettingsApplication: NSApplication {
    weak var probeWindow: NSWindow?
    var terminationReply: Bool?
    override var keyWindow: NSWindow? { probeWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { probeWindow ?? super.mainWindow }
    override func reply(toApplicationShouldTerminate shouldTerminate: Bool) { terminationReply = shouldTerminate }
}

@MainActor private final class SettingsWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum SettingsTabProbe {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let tabKey = "texeed://ai-settings"
    static let draftName = "连接表单的未保存内容"
    static let draftAddress = "http://127.0.0.1:3426/v1"
    static let fixtureSecret = "synthetic-unsaved-settings-key"
    static var authorizeURL: URL?

    static func openBrowser(_ url: URL) -> Bool {
        authorizeURL = url
        return true
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = SettingsApplication.shared as! SettingsApplication
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: SettingsApplication) async throws -> [String: Any] {
        let mode = CommandLine.arguments[2]
        let document = URL(fileURLWithPath: CommandLine.arguments[3])
        let configuration = URL(fileURLWithPath: CommandLine.arguments[4])
        let old = CommandLine.arguments.contains("--baseline")
        let initialConfiguration = try Data(contentsOf: configuration)
        let window = SettingsWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1500, height: 1050),
                                    styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        app.probeWindow = window
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let root = try require(window.contentView, "No application content")
        let menu = try require(app.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 设置"), "No normal AI Settings item")
        let fileClose = try require(app.mainMenu?.item(withTitle: "文件")?.submenu?.item(withTitle: "关闭当前标签"), "No normal File Close item")
        let workspace = try require(views(root).compactMap { $0 as? WorkspaceView }.first, "No workspace")
        func openProject() async throws {
            delegate.application(app, open: [document])
            _ = try await until("TeX project mounted in the same window") {
                window.representedURL?.lastPathComponent == document.lastPathComponent && !workspace.isHiddenOrHasHiddenAncestor
            }
        }
        func openSettings() throws { try invoke(menu, app) }
        let fromWelcome = mode.hasPrefix("welcome")
        if !fromWelcome { try await openProject() }
        try openSettings()
        let settings = try require(views(root).compactMap { $0 as? AISettingsView }.first { !$0.isHiddenOrHasHiddenAncestor }, "No visible AI settings pane")
        defer { settings.close() }
        _ = try await until("Existing connection is visible") { texts(settings).contains("现有连接") }
        if mode == "welcome-agy" {
            return try await agyWizard(app: app, window: window, settings: settings,
                                       configuration: configuration, original: initialConfiguration, baseline: old)
        }
        if mode.hasSuffix("wizard-focus") {
            return try await wizardFocus(mode, app: app, window: window, settings: settings,
                                         configuration: configuration, original: initialConfiguration, baseline: old)
        }
        if mode == "split" {
            try check(workspace.onPreviewDock?(tabKey, .base(group: .left, index: 0, split: true)) == true &&
                      workspace.baseTabLayout.group(owning: tabKey) == .left && !settings.isHiddenOrHasHiddenAncestor,
                      "The actual workspace could not move Settings to the left grid")
        }
        try click("新建连接向导", in: settings)
        let usesAuthorization = mode.contains("auth")
        try click(usesAuthorization ? "ChatGPT OAuth" : "Magpie", in: settings)
        let name = try require(views(settings).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "TeXeed.AISettings.ConnectionName" }, "No native name field")
        let address = views(settings).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "服务地址" }
        let secret = views(settings).compactMap { $0 as? NSSecureTextField }.first
        if !usesAuthorization {
            try require(address, "No native gateway field").stringValue = draftAddress
            try require(secret, "No native gateway secret field").stringValue = fixtureSecret
        }
        try check(window.makeFirstResponder(name), "Cannot focus connection input")
        let field = try require(name.currentEditor() as? NSTextView, "Cannot edit the native connection input")
        field.insertText(draftName, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try check(field.string == draftName, "Draft input never took effect")

        var authorization: URL?
        if usesAuthorization {
            try check(window.makeFirstResponder(nil), "Cannot leave the name field")
            try click("登录并保存", in: settings)
            _ = try await until("actual loopback listener opened") { authorizeURL != nil && button("取消登录", in: settings) != nil }
            authorization = authorizeURL
        }
        let heapBefore = heap()
        let start = ContinuousClock.now
        switch mode {
        case "quit-auth":
            let auth = try require(authorization, "Cannot check application shutdown without authorization")
            let reply = delegate.applicationShouldTerminate(app)
            try check(reply == (old ? .terminateNow : .terminateLater), "Unexpected application termination route")
            if !old {
                _ = try await until("application waited for settings cleanup") { app.terminationReply == true }
                try await checkListenerStopped(auth)
            }
            try check(try Data(contentsOf: configuration) == initialConfiguration, "Quitting changed existing connection activation")
            return ["mode": mode, "awaitedSettingsCleanup": app.terminationReply == true]
        case "x", "split":
            try click("关闭 AI 设置", in: workspace)
        case "file", "auth-callback":
            try invoke(fileClose, app)
        case "key", "auth-pending":
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                     context: nil, characters: "w", charactersIgnoringModifiers: "w",
                                                     isARepeat: false, keyCode: 13), "No native Command-W event")
            app.sendEvent(event)
        case "welcome-project", "welcome-auth":
            try click("← 返回欢迎页", in: root)
            try check(settings.isHiddenOrHasHiddenAncestor && window.representedURL == nil, "Welcome return lost navigation")
            try await openProject()
        default: throw Failure(description: "Unknown settings test scenario " + mode)
        }
        let closeMs = milliseconds(since: start)
        try check(settings.isHiddenOrHasHiddenAncestor && workspace.baseTabLayout.group(owning: tabKey) == nil,
                  "The actual Settings tab did not close")
        let retain = !old || fromWelcome
        if let authorization {
            if mode == "auth-callback" && retain {
                try await deny(authorization)
            } else if !retain {
                try await checkListenerStopped(authorization)
            }
        }
        let reopenStart = ContinuousClock.now
        try openSettings()
        _ = try await until("Settings tab becomes visible in the project") {
            !settings.isHiddenOrHasHiddenAncestor && workspace.baseTabLayout.group(owning: tabKey) != nil
        }
        let reopenMs = milliseconds(since: reopenStart)
        var reopenedPending = false
        var callbackPreserved = false
        if retain {
            try check(name.isDescendant(of: settings) && draftValue(name) == draftName,
                      "Reopen replaced the active native form or its uncommitted field")
            if let authorization {
                if mode != "auth-callback" {
                    reopenedPending = button("取消登录", in: settings) != nil
                    try check(reopenedPending && authorizeURL == authorization, "Reopen cancelled or restarted authorization")
                }
                if mode == "auth-pending" {
                    try click("取消登录", in: settings)
                    try await checkListenerStopped(authorization)
                    try check(texts(settings).contains("已取消登录。") && draftValue(name) == draftName,
                              "Explicit cancel lost the draft or failed to stop authorization")
                } else {
                    if mode != "auth-callback" { try await deny(authorization) }
                    _ = try await until("visible form receives the original loopback result") {
                        texts(settings).contains { $0.contains("授权未完成") } && button("登录并保存", in: settings) != nil
                    }
                    callbackPreserved = true
                }
            } else {
                try check(address?.stringValue == draftAddress && secret?.stringValue == fixtureSecret,
                          "Reopen lost the unsaved gateway URL or secret")
            }
        } else {
            try check(!name.isDescendant(of: settings) && button("新建连接向导", in: settings) != nil,
                      "The old version unexpectedly kept the settings form")
        }
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()
        let fullMs = milliseconds(since: start)
        let netHeap = heap() - heapBefore
        let controls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        if retain {
            try click("上一步", in: settings)
            try click(usesAuthorization ? "ChatGPT OAuth" : "Magpie", in: settings)
            try check(draftValue(name) == draftName, "Explicit Back lost the connection wizard draft")
            try click("上一步", in: settings)
            try click("返回连接列表", in: settings)
            try check(button("新建连接向导", in: settings) != nil, "Explicit Return did not end the wizard")
        }
        try check(try Data(contentsOf: configuration) == initialConfiguration, "Tab navigation changed existing activation or persisted the draft")
        try check(!app.isActive && !window.isVisible, "The probe took foreground focus")
        return ["mode": mode, "closeMs": closeMs, "reopenMs": reopenMs, "fullMs": fullMs,
                "netHeapBytes": netHeap, "visibleControls": controls, "draftRetained": retain,
                "authorizationStillPendingOnReturn": reopenedPending, "callbackPreserved": callbackPreserved]
    }

    static func agyWizard(app: SettingsApplication, window: NSWindow, settings: AISettingsView,
                          configuration: URL, original: Data, baseline: Bool) async throws -> [String: Any] {
        let provider = "Antigravity CLI (agy)"
        let connection = "合成 agy"
        func field(_ id: String) -> NSTextField? {
            views(settings).compactMap { $0 as? NSTextField }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == "TeXeed.AISettings.\(id)"
            }
        }
        func status() -> String { field("Status")?.stringValue ?? "" }
        func saved() -> [String: Any] {
            let data = (try? Data(contentsOf: configuration)) ?? Data()
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        func profile() -> [String: Any]? {
            (saved()["Profiles"] as? [[String: Any]])?.first { $0["Kind"] as? String == "agy" }
        }
        func toggle(_ title: String) throws {
            let control = try require(views(settings).compactMap { $0 as? NSSwitch }.first {
                $0.accessibilityLabel() == title && !$0.isHiddenOrHasHiddenAncestor
            }, "Missing activation switch \(title)")
            let action = try require(control.action, "Missing activation action")
            try check(control.sendAction(action, to: control.target), "Activation action not dispatched")
        }
        func editConnection() throws {
            var container: NSView? = views(settings).compactMap { $0 as? NSTextField }.first {
                $0.stringValue == connection
            }
            while let view = container, view !== settings {
                if button("编辑", in: view) != nil { try click("编辑", in: view); return }
                container = view.superview
            }
            throw Failure(description: "Missing agy edit action")
        }

        let before = heap()
        let start = ContinuousClock.now
        try click("新建连接向导", in: settings)
        settings.layoutSubtreeIfNeeded()
        let firstLayoutMs = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(40))
        settings.layoutSubtreeIfNeeded()
        let settledMs = milliseconds(since: start)
        let heapBytes = heap() - before
        let visibleControls = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        var result: [String: Any] = ["mode": "welcome-agy", "firstLayoutMs": firstLayoutMs, "settledMs": settledMs,
                                     "netHeapBytes": heapBytes, "visibleControls": visibleControls, "agyAvailable": !baseline]
        try check((button(provider, in: settings) != nil) == !baseline, "Unexpected Antigravity CLI type in the wizard")
        if baseline {
            try check(try Data(contentsOf: configuration) == original, "Version without agy changed activation")
            return result
        }
        let fixture = try require(ProcessInfo.processInfo.environment["TEXEED_TEST_AGY"], "No synthetic CLI executable")
        try click(provider, in: settings)
        let name = try require(field("ConnectionName"), "Missing agy connection name field")
        let path = try require(field("AgyExecutable"), "Missing agy executable field")
        try check(path.stringValue.isEmpty && !views(settings).contains { $0 is NSSecureTextField },
                  "agy needs a blank auto-detect path and no credential input")
        try check(texts(settings).contains { $0.contains("agy acp --login") }, "Missing Terminal login guidance")
        try check(window.makeFirstResponder(nil), "Could not leave name field")
        name.stringValue = connection
        path.stringValue = fixture + ".missing"
        try click("上一步", in: settings)
        try click(provider, in: settings)
        try check(draftValue(name) == connection && path.stringValue == fixture + ".missing", "Wizard back lost agy fields")
        try click("检查连接", in: settings)
        _ = try await until("the missing executable check reports an error") {
            !status().isEmpty && !status().contains("正在") && !status().contains("连接可用")
        }
        try check(try Data(contentsOf: configuration) == original && path.stringValue == fixture + ".missing",
                  "An unsuccessful executable check wrote settings or lost the draft")
        path.stringValue = fixture
        try click("检查连接", in: settings)
        _ = try await until("the real bridge verifies the synthetic ACP connection") { status() == "Antigravity CLI 连接可用。" }
        try check(try Data(contentsOf: configuration) == original, "Testing the unsaved connection persisted it")
        try click("保存", in: settings)
        _ = try await until("the saved agy row and activation switch appear") {
            button("新建连接向导", in: settings) != nil && texts(settings).contains(connection) && profile() != nil
        }
        let id = try require(profile()?["Id"] as? String, "No persisted agy profile ID")
        try check(saved()["ActiveProfileId"] as? String == "existing" && profile()?["ExecutablePath"] as? String == fixture
                  && profile()?["BaseUrl"] as? String == "", "Saving agy changed activation or wrote the wrong path")

        let executable = URL(fileURLWithPath: fixture)
        let disabled = executable.appendingPathExtension("disabled")
        try FileManager.default.moveItem(at: executable, to: disabled)
        defer {
            if FileManager.default.fileExists(atPath: disabled.path) {
                try? FileManager.default.moveItem(at: disabled, to: executable)
            }
        }
        let beforeFailure = try Data(contentsOf: configuration)
        try toggle("激活「\(connection)」")
        _ = try await until("failed activation leaves the previous connection active") {
            !status().isEmpty && !status().hasPrefix("正在") && !status().hasPrefix("已添加") &&
                !status().hasPrefix("已激活")
        }
        try check(try Data(contentsOf: configuration) == beforeFailure, "Failed agy activation changed saved settings")
        try FileManager.default.moveItem(at: disabled, to: executable)
        try toggle("激活「\(connection)」")
        _ = try await until("the agy row becomes the only active connection") {
            saved()["ActiveProfileId"] as? String == id && status() == "已激活「\(connection)」。"
        }
        _ = try await until("the ACP default model is recorded") { (profile()?["Model"] as? String)?.isEmpty == false }
        try editConnection()
        _ = try await until("the active editor shows the two ACP models and reported efforts") {
            let combo = views(settings).compactMap { $0 as? NSComboBox }.first
            let picker = views(settings).compactMap { $0 as? NSPopUpButton }.first
            return combo?.objectValues as? [String] == ["agy-fixture", "agy-alternate"] &&
                picker?.itemTitles == ["默认", "low", "high"]
        }
        try check(field("AgyExecutable")?.stringValue == fixture, "The saved executable path was not restored")
        try click("取消", in: settings)
        try toggle("停用「\(connection)」")
        _ = try await until("disabling agy leaves no active profile") { status() == "已停用「\(connection)」。" }
        try check(saved()["ActiveProfileId"] is NSNull && authorizeURL == nil, "An unrelated connection or web login was activated")
        try check(!app.isActive && !window.isVisible, "The probe took foreground focus")
        result["verifiedAndSaved"] = true
        result["failedActivationRetainedPrevious"] = true
        result["activatedAndDisabled"] = true
        return result
    }

    static func wizardFocus(_ mode: String, app: SettingsApplication, window: NSWindow, settings: AISettingsView,
                            configuration: URL, original: Data, baseline: Bool) async throws -> [String: Any] {
        func nameField() -> NSTextField? {
            views(settings).compactMap { $0 as? NSTextField }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == "TeXeed.AISettings.ConnectionName"
            }
        }
        func space() throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: " ",
                                           charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49), "No native Space event")
            }
            window.sendEvent(try event(.keyDown))
            window.sendEvent(try event(.keyUp))
        }
        let before = heap()
        let start = ContinuousClock.now
        try click("新建连接向导", in: settings)
        settings.layoutSubtreeIfNeeded()
        let firstLayoutMs = milliseconds(since: start)
        let oauth = try require(button("ChatGPT OAuth", in: settings), "The connection type picker did not appear")
        let choiceFocus = window.firstResponder === oauth
        try await Task.sleep(for: .milliseconds(40))
        settings.layoutSubtreeIfNeeded()
        let settledMs = milliseconds(since: start)
        let netHeap = heap() - before
        let visibleControls = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        try check(choiceFocus == !baseline, "Unexpected initial focus on the OAuth connection type")
        try space()
        try await Task.sleep(for: .milliseconds(25))
        let spaceOpened = nameField() != nil
        try check(spaceOpened == !baseline, "Unexpected native Space outcome on the connection type picker")
        if baseline { try click("ChatGPT OAuth", in: settings) }
        let name = try require(nameField(), "Opening the OAuth type did not show the name field")
        let editor = try require(name.currentEditor() as? NSTextView, "Opening the editor did not focus the name")
        editor.insertText(draftName, replacementRange: editor.selectedRange())
        try check(editor.string == draftName, "Could not enter the unsaved name")
        try click("上一步", in: settings)
        let pickerRestored = window.firstResponder === button("ChatGPT OAuth", in: settings)
        try check(pickerRestored == !baseline, "Unexpected focus after returning to the connection type picker")
        if baseline { try click("ChatGPT OAuth", in: settings) } else { try space() }
        _ = try await until("the same unsaved connection editor reappears") { nameField().map(draftValue) == draftName }
        try click("上一步", in: settings)
        try click("返回连接列表", in: settings)
        let listFocus = window.firstResponder === button("新建连接向导", in: settings)
        try check(listFocus == !baseline, "Unexpected focus after returning to the connection list")
        func existingConnectionLabel() -> NSTextField? {
            views(settings).compactMap { $0 as? NSTextField }.first { $0.stringValue == "现有连接" }
        }
        let previousLabel = try require(existingConnectionLabel(), "Missing fixture profile after returning to the list")
        let openItem = try require(app.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 设置"), "No reopen action")
        try invoke(openItem, app)
        _ = try await until("the live profile list is refreshed") {
            existingConnectionLabel().map { $0 !== previousLabel } == true
        }
        let listFocusAfterRefresh = window.firstResponder === button("新建连接向导", in: settings)
        try check(listFocusAfterRefresh == !baseline, "Refreshing the visible profile list changed its keyboard focus")
        try check(try Data(contentsOf: configuration) == original && authorizeURL == nil,
                  "Testing keyboard focus wrote the connection or opened an authorization")
        try check(!app.isActive && !window.isVisible, "The probe took foreground focus")
        return ["mode": mode, "oauthChoiceFocused": choiceFocus, "spaceOpenedEditor": spaceOpened,
                "pickerFocusRestored": pickerRestored, "newConnectionFocused": listFocus, "refreshPreservedFocus": listFocusAfterRefresh,
                "draftRetained": true, "firstLayoutMs": firstLayoutMs, "settledMs": settledMs,
                "netHeapBytes": netHeap, "visibleControls": visibleControls]
    }

    static func replyURL(_ auth: URL) throws -> URL {
        let items = try require(URLComponents(url: auth, resolvingAgainstBaseURL: false)?.queryItems, "Cannot read synthetic authorization URL")
        let redirect = try require(items.first { $0.name == "redirect_uri" }?.value, "Authorization has no callback")
        let state = try require(items.first { $0.name == "state" }?.value, "Authorization has no state")
        var callback = try require(URLComponents(string: redirect), "Invalid callback URL")
        try check(callback.host == "127.0.0.1" && callback.path == "/auth/callback", "Callback is outside the test listener")
        callback.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "error", value: "access_denied")]
        return try require(callback.url, "Missing formatted callback")
    }

    static func deny(_ auth: URL) async throws {
        let (_, result) = try await URLSession.shared.data(from: replyURL(auth))
        try check((result as? HTTPURLResponse)?.statusCode == 200, "Local browser callback was not processed")
    }

    static func checkListenerStopped(_ auth: URL) async throws {
        var listener = try require(URLComponents(url: replyURL(auth), resolvingAgainstBaseURL: false), "Invalid loopback listener")
        listener.path = "/not-an-oauth-callback"
        listener.queryItems = nil
        let request = URLRequest(url: try require(listener.url, "Missing loopback listener"), timeoutInterval: 0.35)
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            do {
                let _ = try await URLSession.shared.data(for: request)
            } catch let error as URLError {
                if error.code == .cannotConnectToHost { return }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "Authorization listener survived explicit cancellation")
    }

    static func draftValue(_ name: NSTextField) -> String {
        (name.currentEditor() as? NSTextView)?.string ?? name.stringValue
    }

    static func texts(_ view: NSView) -> [String] { views(view).compactMap { ($0 as? NSTextField)?.stringValue } }
    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first {
            ($0.title == title || $0.accessibilityLabel() == title) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    static func click(_ title: String, in view: NSView) throws {
        let control = try require(button(title, in: view), "Missing button " + title)
        let action = try require(control.action, "Missing action for " + title)
        try check(control.sendAction(action, to: control.target), "Button rejected " + title)
    }

    static func invoke(_ item: NSMenuItem, _ app: NSApplication) throws {
        let action = try require(item.action, "Missing menu item action")
        try check(app.sendAction(action, to: item.target, from: item), "Menu item rejected " + item.title)
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(description: message) }
        return value
    }

    static func check(_ test: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !test() { throw Failure(description: message) }
    }

    static func until(_ phase: String, _ check: @MainActor () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(7)
        while ContinuousClock.now < deadline {
            if check() { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "Timed out waiting for " + phase)
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }
}
