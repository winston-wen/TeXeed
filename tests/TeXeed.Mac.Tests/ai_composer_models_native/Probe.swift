import AppKit

@main @MainActor struct ComposerModelsProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    @MainActor final class MenuProbe: NSObject {
        let choice: String?
        var rows: [String]?
        var checked: String?
        var allEnabled = false
        var openedAt = 0.0

        init(_ choice: String?) { self.choice = choice }

        @objc func opened(_ note: Notification) {
            guard let menu = note.object as? NSMenu, rows == nil else { return }
            rows = menu.items.map(\.title)
            checked = menu.items.first { $0.state == .on }?.title
            allEnabled = menu.items.allSatisfy(\.isEnabled)
            openedAt = ComposerModelsProbe.clock()
            let timer = Timer(timeInterval: 0.04, target: self, selector: #selector(finish(_:)), userInfo: menu, repeats: false)
            RunLoop.current.add(timer, forMode: .eventTracking)
            RunLoop.current.add(timer, forMode: .common)
        }

        @objc func finish(_ timer: Timer) {
            guard let menu = timer.userInfo as? NSMenu else { return }
            if let choice, let item = menu.item(withTitle: choice), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
            }
            menu.cancelTracking()
        }
    }

    @MainActor struct Pane {
        let view: AIWorkspaceView
        let controller: AIWorkspaceController
        var input: NSTextView? { walk(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" } }
        var model: NSButton? { button("AI 对话模型", view) }
        var effort: NSButton? { button("AI 推理强度", view) }
        var permission: NSButton? { button("会话权限", view) }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); print("PASS native model, reasoning, permission, independent drafts and loopback send"); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let measuring = CommandLine.arguments.contains("--measure")
        let historical = CommandLine.arguments.contains("--historical")
        let checkContext = CommandLine.arguments.contains("--check-context")
        let checkDefaults = CommandLine.arguments.contains("--check-defaults")
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1030, height: 640), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        #if TEXEED_MODEL_CANDIDATE
        let models = AIComposerModelDirectory()
        let left = makePane(window, controller: { AIWorkspaceController(view: $0, window: window, composerModels: models) })
        let right = makePane(window, controller: { AIWorkspaceController(view: $0, window: window, composerModels: models) })
        #else
        let left = makePane(window, controller: { AIWorkspaceController(view: $0, window: window) })
        let right = makePane(window, controller: { AIWorkspaceController(view: $0, window: window) })
        #endif
        let stack = NSStackView(views: [left.view, right.view])
        stack.distribution = .fillEqually
        window.contentView = stack
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let openStart = clock(), openHeap = heap()
        left.controller.show(root: project, selecting: "left")
        right.controller.show(root: project, selecting: "right")

        let leftDraft = "左栏未发送草稿 A-23", rightDraft = "右栏未发送草稿 B-47"
        try await until("same two drafts visible") { left.input?.string == leftDraft && right.input?.string == rightDraft }
        let openMs = clock() - openStart
        if !historical {
            try await until("initial A and B model names and different reasoning") {
                left.model?.title == "模型 A" && right.model?.title == "模型 B" && left.effort?.title == "低" && right.effort?.title == "中" &&
                left.model?.isEnabled == true && right.model?.isEnabled == true
            }
        }
        if checkDefaults {
            var opened = BridgeRequest("aiNotebook")
            opened.root = project
            opened.conversationId = "left"
            opened.preserveActiveConversation = true
            let first: AINotebook = try await Bridge.required(opened)
            try check(first.conversations.first(where: { $0.id == "left" })?.selectedModelId == "fixture-alpha",
                      "no-model conversation's current default was not persisted")
        }
        let catalogMs = clock() - openStart
        if checkContext {
            try check(label("当前工作区", left.view)?.stringValue == "两个测试模型" &&
                      label("当前工作区", right.view)?.stringValue == "两个测试模型", "the two panes show the wrong active connection")
            try check(label("上下文使用百分比", left.view)?.stringValue == "0.0%" &&
                      label("上下文使用百分比", right.view)?.stringValue == "—", "initial usage ignores model capacity")
        }
        try await Task.sleep(for: .milliseconds(250))
        var readings = ["openMs": openMs, "catalogMs": catalogMs, "openLiveBytes": Double(heap() - openHeap), "idleControls": Double(controls(stack))]
        let model = try require("model control", left.model ?? button("fixture-alpha · low", left.view))
        let popupStart = clock(), popupHeap = heap()
        if historical {
            model.performClick(nil)
            try await until("historical model dialog opened") { window.attachedSheet != nil }
            let sheet = try require("historical sheet", window.attachedSheet)
            readings["modelMenuMs"] = clock() - popupStart
            readings["openedControls"] = Double(controls(stack) + controls(try require("sheet content", sheet.contentView)))
            window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        } else {
            readings["modelMenuMs"] = try menu(model, ["模型 A", "模型 B"], checked: "模型 A") - popupStart
            readings["openedControls"] = Double(controls(stack) + 2)
        }
        try await Task.sleep(for: .milliseconds(250))
        readings["menuLiveBytes"] = Double(heap() - popupHeap)
        if measuring {
            let resizeStart = clock(), resizeHeap = heap()
            window.setContentSize(NSSize(width: 760, height: 640))
            stack.layoutSubtreeIfNeeded()
            readings["narrowLayoutMs"] = clock() - resizeStart
            try await Task.sleep(for: .milliseconds(70))
            readings["narrowSettledMs"] = clock() - resizeStart
            readings["narrowLiveBytes"] = Double(heap() - resizeHeap)
            readings["narrowControls"] = Double(controls(stack))
            readings["narrowPaneWidth"] = left.view.bounds.width
        }
        try JSONSerialization.data(withJSONObject: readings, options: .sortedKeys).write(to: output.appendingPathComponent("metrics.json"))
        if measuring {
            for pane in [left, right] { pane.controller.close(); await pane.controller.finishCleanup() }
            return
        }

        let leftEffort = try require("left effort", left.effort), rightEffort = try require("right effort", right.effort)
        let rightModel = try require("right model", right.model), permission = try require("permission", left.permission)
        _ = try menu(rightEffort, ["默认·中", "中", "低"], checked: "中")
        for control in [model, leftEffort, permission] {
            let event = try require("secondary click event", NSEvent.mouseEvent(with: .rightMouseDown, location: control.convert(.zero, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            try check(control.menu(for: event) == nil, "secondary click on \(control.title) yielded a context menu")
        }
        _ = try menu(permission, ["完全访问", "执行前询问", "只读"], checked: "完全访问", choose: "执行前询问")
        try await until("permission flipped within same pane") { permission.title == "执行前询问" }
        try check(right.permission?.title == "完全访问", "permission changed other conversation")
        _ = try menu(leftEffort, ["默认·低", "低", "高"], checked: "低", choose: "高")
        try await until("Alpha explicit high saved") { leftEffort.title == "高" && leftEffort.isEnabled }
        _ = try menu(model, ["模型 A", "模型 B"], checked: "模型 A", choose: "模型 B")
        try await until("unsupported high becomes Beta server default") { leftEffort.title == "默认·中" && model.title == "模型 B" && model.isEnabled }
        try check(leftEffort.toolTip == "不发送 reasoning.effort，由服务端决定。模型目录默认值：中", "server default tooltip differs")
        try check(left.input?.string == leftDraft && right.input?.string == rightDraft && rightEffort.title == "中", "model switch replaced a draft or the other pane's effort")

        let send = try require("send", button("发送", left.view))
        send.performClick(nil)
        try await until("actual Beta request and only active pane disabled") {
            exists("request-0", output) && !model.isEnabled && !leftEffort.isEnabled && rightModel.isEnabled && rightEffort.isEnabled
        }
        try Data().write(to: output.appendingPathComponent("release-0"))
        try await until("reply saved and controls re-enabled") { model.isEnabled && left.input?.string.isEmpty == true }
        if checkContext {
            let usage = try require("usage after Beta", label("上下文使用百分比", left.view))
            try check(usage.stringValue == "—" && usage.toolTip?.contains("105 tokens") == true,
                      "Beta usage invented a percentage or dropped the measured tokens")
        }

        _ = try menu(leftEffort, ["默认·中", "中", "低"], checked: "默认·中", choose: "低")
        try await until("Beta explicit low saved") { leftEffort.title == "低" && model.isEnabled }
        try Data().write(to: output.appendingPathComponent("hide-beta"))
        try menuCommand("刷新模型", right.view)
        try await until("unavailable Beta displayed with saved ID and effort") {
            rightModel.title == "fixture-beta（当前不可用）" && rightEffort.title == "中（当前不可用）" &&
            model.title == "fixture-beta（当前不可用）" && leftEffort.title == "低（当前不可用）"
        }
        _ = try menu(rightModel, ["模型 A", "fixture-beta（当前不可用）"], checked: "fixture-beta（当前不可用）")
        _ = try menu(rightEffort, ["服务端默认", "中（当前不可用）"], checked: "中（当前不可用）")
        try require("send on missing model", button("发送", right.view)).performClick(nil)
        try await until("unavailable rejected without consuming draft") {
            walk(right.view).compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasPrefix("当前会话选择的模型暂不可用") }
        }
        try check(right.input?.string == rightDraft && !exists("request-1", output), "missing Beta consumed the draft or sent a request")
        right.controller.close()
        await right.controller.finishCleanup()
        right.controller.show(root: project, selecting: "right")
        try await until("reopen retained missing model and draft") {
            right.input?.string == rightDraft && rightModel.title == "fixture-beta（当前不可用）" && rightEffort.title == "中（当前不可用）"
        }

        try FileManager.default.removeItem(at: output.appendingPathComponent("hide-beta"))
        try menuCommand("刷新模型", right.view)
        try await until("catalog restore retained two choices of effort for the same Beta") {
            rightModel.title == "模型 B" && rightEffort.title == "中" && model.title == "模型 B" && leftEffort.title == "低"
        }
        _ = try menu(model, ["模型 A", "模型 B"], checked: "模型 B", choose: "模型 A")
        try await until("Alpha keeps supported low") { leftEffort.title == "低" && model.title == "模型 A" && model.isEnabled }
        if checkContext {
            let usage = try require("usage after selecting Alpha", label("上下文使用百分比", left.view))
            try check(usage.stringValue == "0.0%", "Alpha incorrectly reused Beta's usage")
            let input = try require("left composer", left.input)
            window.makeFirstResponder(input)
            input.insertText("测量模型 A 的占用", replacementRange: NSRange(location: 0, length: 0))
            try require("send Alpha turn", button("发送", left.view)).performClick(nil)
            try await until("Alpha request left the app") { exists("request-1", output) }
            try Data().write(to: output.appendingPathComponent("release-1"))
            try await until("measured use 105 of 1000") {
                usage.stringValue == "10.5%" && usage.toolTip?.contains("105 tokens") == true && model.isEnabled
            }
            try check(label("上下文使用百分比", right.view)?.stringValue == "—", "usage leaked into another pane")
            left.controller.close()
            await left.controller.finishCleanup()
            left.controller.show(root: project, selecting: "left")
            try await until("measured usage survived reopen") { usage.stringValue == "10.5%" }
            window.setContentSize(NSSize(width: 760, height: 640))
            stack.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(70))
            let rowControls: [NSView] = [model, leftEffort, permission, usage, try require("send at 380 points", button("发送", left.view))]
            try check(rowControls.allSatisfy { left.view.bounds.contains(left.view.convert($0.bounds, from: $0)) && !$0.visibleRect.isEmpty },
                      "380 point footer loses a model, effort, permission, usage or send control")
            let footer = try require("responsive footer", walk(left.view).first { NSStringFromClass(type(of: $0)).hasSuffix("AIComposerFooter") })
            try check(abs(left.view.bounds.width - 376.0) <= 6 && footer.bounds.height > 32,
                      "380 point pane did not reflow the input controls: pane \(left.view.bounds.width), footer \(footer.bounds.height)")
        }
        if checkDefaults {
            try Data().write(to: output.appendingPathComponent("hide-alpha"))
            try menuCommand("刷新模型", right.view)
            try await until("existing Alpha stays unavailable at global default fallback") {
                model.title == "fixture-alpha（当前不可用）" && rightModel.title == "模型 B"
            }
            var request = BridgeRequest("aiNew")
            request.root = project
            request.reuseEmptyConversation = true
            let notebook: AINotebook = try await Bridge.required(request)
            let new = notebook.conversations.first { $0.id == notebook.activeConversationId }
            try check(new?.selectedModelId == "fixture-beta" && new?.selectedReasoningEffort == "low",
                      "new conversation did not use the replacement default and compatible effort")
            try check(notebook.conversations.first(where: { $0.id == "left" })?.selectedModelId == "fixture-alpha",
                      "global fallback switched an existing conversation")
        }
        for pane in [left, right] { pane.controller.close(); await pane.controller.finishCleanup() }
    }

    static func makePane(_ window: NSWindow, controller makeController: (AIWorkspaceView) -> AIWorkspaceController) -> Pane {
        let view = AIWorkspaceView(frame: .zero)
        view.applyTheme(dark: true)
        let controller = makeController(view)
        controller.onOpenConversation = { _, _, _, _ in }
        return Pane(view: view, controller: controller)
    }

    static func menu(_ button: NSButton, _ rows: [String], checked: String, choose: String? = nil) throws -> Double {
        let probe = MenuProbe(choose)
        let center = NotificationCenter.default
        center.addObserver(probe, selector: #selector(MenuProbe.opened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { center.removeObserver(probe) }
        button.performClick(nil)
        try check(probe.rows == rows && probe.checked == checked && probe.allEnabled,
                  "AppKit popup \(button.title) expected \(rows)/\(checked), saw \(probe.rows ?? [])/\(probe.checked ?? "")/\(probe.allEnabled)")
        return probe.openedAt
    }

    static func menuCommand(_ title: String, _ view: NSView) throws {
        let item = try require(title, walk(view).compactMap { ($0 as? NSButton)?.menu?.item(withTitle: title) }.first)
        try check(NSApp.sendAction(try require("menu action", item.action), to: item.target, from: item), "menu action not delivered")
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: \(label)")
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ label: String, _ item: T?) throws -> T {
        guard let item else { throw Failure(errorDescription: "Missing \(label)") }
        return item
    }

    static func label(_ name: String, _ view: NSView) -> NSTextField? {
        walk(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == name }
    }

    static func button(_ name: String, _ view: NSView) -> NSButton? {
        walk(view).compactMap { $0 as? NSButton }.first { ($0.accessibilityLabel() == name || $0.title == name) && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    static func controls(_ view: NSView) -> Int { walk(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count }
    static func exists(_ name: String, _ output: URL) -> Bool { FileManager.default.fileExists(atPath: output.appendingPathComponent(name).path) }
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
