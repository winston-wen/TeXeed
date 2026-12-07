import AppKit

@main @MainActor private enum ProjectDecisionProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    struct Fixture: Decodable {
        struct Option: Decodable {
            let label: String
            let description: String
        }
        let question: String
        let options: [Option]
        let feedback: String
    }

    static func run() async throws -> [String: Any] {
        let arguments = CommandLine.arguments
        let root = arguments[1], phase = arguments[2]
        let fixturePath = try require(ProcessInfo.processInfo.environment["TEXEED_DECISION_FIXTURE"], "Missing fixture")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: fixturePath)))
        let priorApp = NSWorkspace.shared.frontmostApplication
        let foreground = priorApp?.processIdentifier
        let checksForeground = ProcessInfo.processInfo.environment["TEXEED_DECISION_FOREGROUND"] == "1"
        let owner = TeXeedWindow(contentRect: NSRect(x: -3400, y: -1800, width: 970, height: 720),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        owner.contentView = pane
        let workspace = AIWorkspaceController(view: pane, window: owner)
        defer {
            if checksForeground, NSApp.isActive {
                priorApp?.activate()
                owner.orderOut(nil)
            }
        }
        if checksForeground {
            owner.center()
            owner.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await until("project window key on real desktop") { NSApp.isActive && owner.isKeyWindow }
        }
        workspace.onProjectTool = { request in
            guard request.name == .list else { throw Failure("The decision tried to mutate the project") }
            return .success("隔离项目：只有 main.tex。")
        }
        workspace.show(root: root, selecting: "root")
        try await until("loaded composer") { views(pane).compactMap { $0 as? AIComposer }.first?.isEditable == true }
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "No composer")
        _ = owner.makeFirstResponder(composer)
        composer.insertText("比较方案后先让我决定，再按我的答案继续。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try await until("enabled send") { button("发送", in: pane)?.isEnabled == true }
        let begin = ContinuousClock.now, before = heap()
        try require(button("发送", in: pane), "No native send").performClick(nil)

        func decisionWindow() -> NSWindow? {
            owner.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ProjectDecision" }
        }
        if phase == "baseline" || phase.hasPrefix("control-") {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            request.conversationId = "root"
            var resolved: String?
            for _ in 0..<150 {
                let book: AINotebook = try await Bridge.required(request)
                if let answer = book.conversations.first?.turns.last?.answer, answer.contains("继续结果") {
                    resolved = answer
                    break
                }
                try await Task.sleep(for: .milliseconds(22))
            }
            try check(decisionWindow() == nil && resolved != nil, "Baseline did not finish without a decision")
            let total = elapsed(begin)
            try await Task.sleep(for: .milliseconds(520))
            let net = heap() - before
            workspace.close()
            await workspace.finishCleanup()
            return ["elapsedMs": total, "netHeap": net, "visibleControls": 0, "phase": phase, "answer": resolved ?? ""]
        }
        try await until("opened live decision") { decisionWindow() != nil }
        let dialog = try require(decisionWindow(), "No decision window")
        if checksForeground {
            try await until("decision owns initial key window") { NSApp.isActive && dialog.isKeyWindow && !owner.isKeyWindow }
        }
        let initialMs = elapsed(begin)
        let client = try require(dialog.contentView, "No decision client")
        func layout() -> [String: Any] {
            client.layoutSubtreeIfNeeded()
            let visible = views(client).filter { !$0.isHiddenOrHasHiddenAncestor }
            let roles = visible.compactMap { child -> [String: Any]? in
            let id = child.accessibilityIdentifier()
            let label = (child as? NSButton)?.title ?? (id.hasPrefix("TeXeed.AI.ProjectDecision") ? id : "")
            guard !label.isEmpty else { return nil }
            let frame = child.convert(child.bounds, to: client)
            return ["label": label, "box": [frame.minX, client.isFlipped ? frame.minY : client.bounds.height - frame.maxY,
                                            frame.width, frame.height]]
        }
            var baselines: [CGFloat] = []
            #if TEXEED_PROJECT_DECISION
            baselines = visible.compactMap { ($0 as? AIModelDecisionQuestion)?.baselines }.first ?? []
            #endif
            return ["client": [client.bounds.width, client.bounds.height], "roles": roles, "baselines": baselines,
                    "interactive": visible.filter { $0 is NSButton || $0 is NSTextView && ($0 as? NSTextView)?.isEditable == true }.count]
        }
        func capture(_ stage: String) throws {
            guard let path = ProcessInfo.processInfo.environment["TEXEED_DECISION_CAPTURE"],
                  let preview = client.bitmapImageRepForCachingDisplay(in: client.bounds) else { return }
            client.cacheDisplay(in: client.bounds, to: preview)
            try preview.representation(using: .png, properties: [:])?.write(to:
                URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(stage + ".png"))
        }
        let initialLayout = layout()
        if phase == "feedback" { try capture("initial") }
        var feedbackLayout: [String: Any]?
        let question = try require(views(client).compactMap { $0 as? NSTextField }.first, "Missing text")
        try check(dialog.title == "需要你的决定" && dialog.parent === owner && dialog.attachedSheet == nil, "Not an owned non-modal project decision")
        try check(dialog.firstResponder === dialog && dialog.defaultButtonCell == nil, "A choice was picked by default")
        let questionText = ([fixture.question] + fixture.options.map { "\($0.label)：\($0.description)" }).joined(separator: "\n\n")
        try check(question.stringValue == questionText, question.stringValue)
        try check(button("查看拟保存的正文", in: client) == nil, "Ordinary decision inherited the revision preview")
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "root"
        let pending: AINotebook = try await Bridge.required(request)
        let turn = try require(pending.conversations.first?.turns.last, "Question was not saved before the prompt")
        try check(turn.incomplete && !turn.answer.contains("继续结果"), "AI did not wait for a decision")

        func key(_ code: UInt16, _ value: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber,
                context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code), "No key event")
            dialog.sendEvent(event)
        }
        let idleKeys: [(UInt16, String)] = [(36,"\r"),(49," "),(53,"\u{1b}")]
        for (code, characters) in idleKeys {
            try key(code, characters)
            try check(decisionWindow() === dialog && dialog.firstResponder === dialog, "A default key resolved the decision")
        }
        for title in fixture.options.map(\.label) + ["其他意见"] {
            try key(48, "\t")
            try check((dialog.firstResponder as? NSButton)?.title == title, "Incorrect first focus or Tab order")
        }
        switch phase {
        case "option":
            try key(48,"\u{19}",.shift)
            try key(48,"\u{19}",.shift)
            try check((dialog.firstResponder as? NSButton)?.title == fixture.options[1].label, "Incorrect reverse Tab")
            try key(36,"\r")
        case "feedback":
            try key(49," ")
            let edit = try require(views(client).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.ProjectDecision.Feedback"
            }, "Feedback missing")
            try check(dialog.firstResponder === edit, "Feedback is not focused")
            try key(36,"\r",.control)
            try check(decisionWindow() === dialog && dialog.firstResponder === edit, "Empty feedback escaped")
            let lines = fixture.feedback.components(separatedBy: "\n")
            edit.insertText(lines[0], replacementRange: edit.selectedRange())
            try key(36,"\r")
            edit.insertText(lines[1], replacementRange: edit.selectedRange())
            try check(edit.string == fixture.feedback, "Ordinary Enter did not insert one newline")
            feedbackLayout = layout()
            try capture("feedback")
            try key(36,"\r",.control)
        case "close":
            dialog.performClose(nil)
        case "stop":
            try require(button("停止", in:pane) ?? button("停止回答", in:pane), "No active stop action").performClick(nil)
        default:
            throw Failure("Unknown phase")
        }
        try await until("decision closed") { decisionWindow() == nil }
        if checksForeground {
            try await until("project window recovered key after decision") {
                NSApp.isActive && owner.isKeyWindow && !dialog.isKeyWindow && owner.firstResponder === owner
            }
        }
        var saved: AITurn?
        for _ in 0..<150 {
            let book: AINotebook = try await Bridge.required(request)
            saved = book.conversations.first?.turns.last
            if phase == "stop" ? saved?.endReason != nil : saved?.answer.contains("继续结果") == true { break }
            try await Task.sleep(for: .milliseconds(22))
        }
        let completed = try require(saved, "No saved turn")
        try check(completed.id == turn.id, "Decision created a second turn")
        try check(phase == "stop" ? completed.endReason != nil && !completed.answer.contains("继续结果") : completed.answer.contains("继续结果"), completed.answer)
        if !checksForeground {
            try check(foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Dialog stole foreground")
        }
        let total = elapsed(begin)
        try await Task.sleep(for: .milliseconds(520))
        let net = heap() - before
        workspace.close()
        await workspace.finishCleanup()
        return ["initialMs": initialMs, "elapsedMs": total, "netHeap": net, "visibleControls": initialLayout["interactive"]!,
                "initial": initialLayout, "feedback": feedbackLayout as Any, "sameTurn": true, "phase": phase,
                "focus": "window/choices/feedback", "desktopTransitionChecked": checksForeground,
                "answer": completed.answer]
    }

    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let components = (ContinuousClock.now - start).components
        return Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }
    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func button(_ label: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.title == label || $0.accessibilityLabel() == label || $0.toolTip == label
                || $0.toolTip?.hasPrefix(label + " ·") == true)
        }
    }
    static func check(_ condition: @autoclosure () -> Bool, _ diagnostic: String) throws {
        if !condition() { throw Failure(diagnostic) }
    }
    static func require<T>(_ value: T?, _ diagnostic: String) throws -> T {
        guard let value else { throw Failure(diagnostic) }
        return value
    }
    static func until(_ diagnostic: String, _ condition: () -> Bool) async throws {
        for _ in 0..<450 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("Timed out: " + diagnostic)
    }
}
