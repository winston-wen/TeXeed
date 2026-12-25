import AppKit

@main @MainActor private enum NativeShellProbe {
    struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let output = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: output, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1], phase = args[2]
        let window = TeXeedWindow(contentRect: NSRect(x: -3500, y: -1400, width: 970, height: 720),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        let controller = AIWorkspaceController(view: pane, window: window)
        let workspace = Workspace()
        workspace.livePreview = false
        workspace.open(root + "/main.tex", asSeparate: true)
        try await eventually("isolated project open") { !workspace.opening && workspace.entry != nil }
        var runs = 0
        controller.onProjectTool = { request in
            switch request.name {
            case .list: return .inventory(try workspace.aiProjectInventory(root: request.root))
            #if TEXEED_SHELL_NATIVE
            case .shell:
                let shell = try require(request.shell, "Missing approved command")
                runs += 1
                return .success(try await workspace.runAIProjectShell(shell, from: request.root))
            #endif
            default: throw Failure("Unexpected project tool")
            }
        }
        controller.show(root: root, selecting: phase == "readonly" ? "readonly" : "root")
        let composer = try require(all(pane).compactMap { $0 as? AIComposer }.first, "Missing composer")
        try await eventually("composer loaded") { composer.isEditable }
        if phase != "readonly" {
            let path = try require(workspace.activePath, "No active fixture source")
            workspace.edit("% 已保存的未提交源码\n" + workspace.activeText, for: path)
            try check(!workspace.dirty.isEmpty, "Fixture source was not dirty before requesting Shell")
        }
        func prompt() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ShellApproval" }
        }
        var geometry: [String: Any] = [:]
        let actions: [String]
        switch phase {
        case "readonly", "baseline": actions = ["none"]
        case "sample": actions = ["once"]
        default: actions = ["once", "similar", "none", "feedback", "deny", "similar", "none", "deny", "once"]
        }
        var sent = 0
        for decision in actions {
            let begin = ContinuousClock.now
            let bytes = heap()
            var visibleDecisionControls = 0
            sent += 1
            _ = window.makeFirstResponder(composer)
            composer.insertText("夹具请求 \(sent)", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            try await eventually("ready to send") { button("发送", in: pane)?.isEnabled == true }
            try require(button("发送", in: pane), "No send action").performClick(nil)
            if decision != "none" {
                try await eventually("Shell approval shown \(sent)") { prompt() != nil }
                let dialog = try require(prompt(), "No prompt")
                let frame = try require(dialog.contentView, "No shell window")
                let client = all(frame).first { $0.accessibilityIdentifier() == "TeXeed.AI.ShellApproval.Scroll" } ?? frame
                try check(dialog.title == "允许执行此命令？" && dialog.parent === window && dialog.defaultButtonCell == nil &&
                          dialog.firstResponder === dialog, "Wrong shell window parent, default action or focus")
                func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws {
                    let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber,
                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code), "No key")
                    dialog.sendEvent(event)
                }
                func capture(_ stage: String) {
                    client.layoutSubtreeIfNeeded()
                    let mapped = all(client).compactMap { child -> [String: Any]? in
                        let id = child.accessibilityIdentifier()
                        let role = (child as? NSButton)?.title ?? (id.hasPrefix("TeXeed.AI.ShellApproval") ? id : "")
                        guard !child.isHiddenOrHasHiddenAncestor, !role.isEmpty else { return nil }
                        let frame = child.convert(child.bounds, to: client)
                        return ["role": role, "frame": [frame.minX, client.isFlipped ? frame.minY : client.bounds.height-frame.maxY,
                                                        frame.width, frame.height]]
                    }
                    geometry[stage] = ["client": [client.bounds.width, client.bounds.height], "roles": mapped]
                }
                let runsBeforeDecision = runs
                visibleDecisionControls = all(client).filter { $0 is NSButton && !$0.isHiddenOrHasHiddenAncestor }.count
                try key(36, "\r"); try key(53, "\u{1b}")
                try check(prompt() === dialog && runs == runsBeforeDecision, "Command ran before approval")
                if sent == 1 {
                    capture("initial")
                    try key(48, "\t")
                    try check((dialog.firstResponder as? NSButton)?.title == "查看命令全文", "Disclosure is not first")
                    try key(36, "\r")
                    let preview = try require(all(client).compactMap { $0 as? NSTextView }.first {
                        $0.accessibilityIdentifier() == "TeXeed.AI.ShellApproval.Preview"
                    }, "No command preview")
                    try check(!preview.isEditable && preview.string.contains("SYNTHETIC-SHELL-ONCE-731") &&
                               (dialog.firstResponder as? NSButton)?.title == "查看命令全文", "Preview changed bytes or focus")
                    try check(preview.enclosingScrollView?.verticalRulerView != nil, "Command preview lost line numbers")
                    capture("expanded")
                    try key(36, "\r")
                    for label in ["拒绝", "允许一次", "允许类似", "其他意见"] {
                        try key(48, "\t")
                        try check((dialog.firstResponder as? NSButton)?.title == label, "Unexpected Shell tab order")
                    }
                }
                switch decision {
                case "once": try require(button("允许一次", in: client), "No allow-once").performClick(nil)
                case "similar": try require(button("允许类似", in: client), "No allow-similar").performClick(nil)
                case "deny": try require(button("拒绝", in: client), "No deny").performClick(nil)
                case "feedback":
                    try require(button("其他意见", in: client), "No feedback").performClick(nil)
                    let edit = try require(all(client).compactMap { $0 as? NSTextView }.first {
                        $0.accessibilityIdentifier() == "TeXeed.AI.ShellApproval.Feedback"
                    }, "No feedback field")
                    try check(dialog.firstResponder === edit, "Other feedback did not get focus")
                    try key(36,"\r",.control)
                    try check(prompt() === dialog && runs == runsBeforeDecision, "Blank feedback executed a command")
                    edit.insertText("先给只读结果", replacementRange: edit.selectedRange())
                    try key(36,"\r")
                    edit.insertText("不要修改数据库", replacementRange: edit.selectedRange())
                    capture("feedback")
                    try key(36,"\r",.control)
                default: throw Failure("Unknown phase")
                }
                try await eventually("Shell approval closes") { prompt() == nil }
            }
            var notebook = BridgeRequest("aiNotebook")
            notebook.root = root
            notebook.conversationId = phase == "readonly" ? "readonly" : "root"
            var stored: AIConversation?
            for _ in 0..<240 {
                let result: AINotebook = try await Bridge.required(notebook)
                stored = result.conversations.first { $0.id == notebook.conversationId }
                if stored?.turns.count == sent && stored?.turns.last?.answer.contains("任务完成") == true { break }
                if prompt() != nil { throw Failure("An unapproved confirmation appeared in phase \(sent)") }
                try await Task.sleep(for: .milliseconds(25))
            }
            try check(stored?.turns.count == sent && stored?.turns.last?.answer.contains("任务完成") == true,
                      "Did not continue the same turn after \(decision): \(stored?.turns.last?.error ?? "no result")")
            let span = (ContinuousClock.now - begin).components
            geometry["step-\(sent)"] = ["milliseconds": Double(span.seconds) * 1000 + Double(span.attoseconds) / 1e15,
                                        "runs": runs, "netHeap": heap() - bytes, "visibleControls": visibleDecisionControls]
        }
        #if TEXEED_SHELL_NATIVE
        try check(!workspace.runningAICommand && !workspace.building, "Workspace left locked")
        #endif
        let expectedRuns = phase == "approved" ? 6 : phase == "sample" ? 1 : 0
        try check(runs == expectedRuns, "Grant executed unapproved or duplicated commands: \(runs)")
        if phase == "approved" {
            try check(workspace.activeText.contains("SYNTHETIC-SHELL-LOCAL-EDIT"), "Shell result left a stale source buffer")
        }
        controller.close()
        await controller.finishCleanup()
        return geometry
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func button(_ text: String, in view: NSView) -> NSButton? {
        all(view).compactMap { $0 as? NSButton }.first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.title == text || $0.accessibilityLabel() == text || $0.toolTip == text)
        }
    }
    static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func eventually(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<360 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(22))
        }
        throw Failure(message)
    }
}
