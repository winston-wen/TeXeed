import AppKit
import CoreGraphics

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
        func promptStillOwned() -> Bool { decisionWindow() === dialog }
        if checksForeground {
            try await until("decision owns initial key window") { NSApp.isActive && dialog.isKeyWindow && !owner.isKeyWindow }
        }
        let initialMs = elapsed(begin)
        let frameView = try require(dialog.contentView, "No decision frame")
        let client = views(frameView).first { $0.accessibilityIdentifier() == "TeXeed.AI.ProjectDecision.Scroll" } ?? frameView
        var caption: [String: Any]?
        if let header = views(frameView).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption" }) {
            frameView.layoutSubtreeIfNeeded()
            func rect(_ target: NSView) -> [CGFloat] {
                let box = target.convert(target.bounds, to: frameView)
                return [box.minX, box.minY, box.width, box.height]
            }
            let visible = ["minimize", "maximize", "close"].compactMap { item in
                views(header).first { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption." + item }
            }
            try check(visible.count == 3, "Unexpected caption controls")
            let boxes = visible.map(rect)
            let menu = try require(views(header).first { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.menu" }, "Caption has no system menu")
            try check(rect(client).prefix(2).elementsEqual([6.5, 29]) &&
                      rect(menu) == [6.5, 6.5, 17.5, 22] &&
                      boxes == [[588, 6.5, 34.5, 22], [623.5, 6.5, 34.5, 22], [658, 6.5, 35.5, 22]],
                      "Caption buttons, outside edge and client inset did not correspond")
            for child in visible {
                let hit = child.convert(NSPoint(x: child.bounds.midX, y: child.bounds.midY), to: nil)
                let found = frameView.hitTest(hit)
                try check(found === child, "Caption action not hit at its own center: \(child.accessibilityIdentifier()) \(hit) -> \(String(describing: found?.accessibilityIdentifier()))")
            }
            caption = ["client": rect(client), "frame": [dialog.frame.width, dialog.frame.height],
                       "caption": rect(header), "menu": rect(menu), "buttons": boxes]
            if checksForeground && phase == "option" {
                let restore = dialog.frame
                try require(visible[1] as? NSButton, "No maximize button").performClick(nil)
                try await until("maximize keeps this tool window active") {
                    dialog.isKeyWindow && dialog.frame.width > restore.width &&
                        views(header).contains { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.restore" }
                }
                try require(visible[1] as? NSButton, "No restore button").performClick(nil)
                try await until("restore returns to the original centered frame") { dialog.isKeyWindow && dialog.frame == restore }
                caption?["maximizedAndRestored"] = true
            }
            if checksForeground && phase == "close" {
                try require(visible[0] as? NSButton, "No minimize button").performClick(nil)
                try await until("decision minimized without resolving and owner recovered key") {
                    dialog.isMiniaturized && promptStillOwned() && owner.isKeyWindow && !dialog.isKeyWindow
                }
                dialog.deminiaturize(nil)
                dialog.makeKeyAndOrderFront(nil)
                try await until("decision restored as the key window") { dialog.isKeyWindow && !dialog.isMiniaturized }
                caption?["minimizedAndRestored"] = true
            }
        }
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
        func capture(_ stage: String) async throws {
            guard let path = ProcessInfo.processInfo.environment["TEXEED_DECISION_CAPTURE"] else { return }
            for (suffix, view) in [("", client), ("-window", frameView)] {
                guard let preview = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: preview)
                try preview.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(stage + suffix + ".png"))
            }
            if checksForeground && CGPreflightScreenCaptureAccess() {
                try await Task.sleep(for: .milliseconds(160))
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(dialog.windowNumber),
                    URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(stage + "-desktop.png").path]
                try capture.run()
                capture.waitUntilExit()
                try check(capture.terminationStatus == 0, "Could not capture the isolated tool window")
            }
        }
        let initialLayout = layout()
        if phase == "feedback" { try await capture("initial") }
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

        func key(_ code: UInt16, _ value: String, _ modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown,
                 repeatKey: Bool = false) throws {
            let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber,
                context: nil, characters: value, charactersIgnoringModifiers: value, isARepeat: repeatKey, keyCode: code), "No key event")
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
            if ProcessInfo.processInfo.environment["TEXEED_DECISION_MEASURE_SPACE"] == "1" {
                try key(49," ")
                if decisionWindow() === dialog { try key(49," ", type: .keyUp) }
            } else {
                try key(36,"\r")
            }
        case "feedback":
            let other = try require(dialog.firstResponder as? NSButton, "Other opinion button missing")
            try key(49," ")
            try check(other.isHighlighted && decisionWindow() === dialog && dialog.firstResponder === other,
                      "Holding Space opened the feedback editor")
            try key(49," ", repeatKey: true)
            try check(other.isHighlighted && dialog.firstResponder === other, "Space repeat changed the pending action")
            try key(53,"\u{1b}")
            try key(49," ", type: .keyUp)
            try check(!other.isHighlighted && decisionWindow() === dialog && dialog.firstResponder === other,
                      "Escape failed to cancel the pending Space press")
            try key(49," ")
            try key(48,"\u{19}",.shift)
            try key(49," ", type: .keyUp)
            try check(!other.isHighlighted && decisionWindow() === dialog && dialog.firstResponder !== other,
                      "Changing focus failed to cancel the pending Space press")
            try key(48,"\t")
            if checksForeground {
                try key(49," ")
                owner.makeKeyAndOrderFront(nil)
                try await until("project regained focus with Space held") { owner.isKeyWindow && !other.isHighlighted }
                dialog.makeKeyAndOrderFront(nil)
                try await until("decision regained focus on the same button") { dialog.isKeyWindow && dialog.firstResponder === other }
                try key(49," ", type: .keyUp)
                try check(dialog.firstResponder === other, "Returning to the decision reactivated a cancelled press")
                caption?["spaceCancelledByWindowChange"] = true
            }
            try key(49," ")
            try key(49," ", type: .keyUp)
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
            if checksForeground {
                let selected = NSRange(location: 0, length: 5)
                edit.setSelectedRange(selected)
                let minimize = try require(views(frameView).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.minimize"
                }, "No minimize action")
                minimize.performClick(nil)
                try await until("the entered opinion stays pending when minimized") { dialog.isMiniaturized && promptStillOwned() && owner.isKeyWindow }
                dialog.deminiaturize(nil)
                dialog.makeKeyAndOrderFront(nil)
                try await until("restored decision keeps the same editor and selection") {
                    dialog.isKeyWindow && dialog.firstResponder === edit && edit.selectedRange() == selected
                }
                caption?["minimizedWithOpinion"] = true
            }
            feedbackLayout = layout()
            try await capture("feedback")
            try key(36,"\r",.control)
        case "icon-close":
            if let menu = views(frameView).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.menu" }) {
                let locus = menu.convert(NSPoint(x: menu.bounds.midX, y: menu.bounds.midY), to: nil)
                for clicks in [1, 2] {
                    let press = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: locus, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber,
                        context: nil, eventNumber: 42 + clicks, clickCount: clicks, pressure: 1), "No caption mouse input")
                    dialog.sendEvent(press)
                }
            } else { dialog.performClose(nil) }
        case "close":
            if let close = views(frameView).compactMap({ $0 as? NSButton }).first(where: {
                $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.close"
            }) { close.performClick(nil) }
            else { dialog.performClose(nil) }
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
                "focus": "window/choices/feedback", "desktopTransitionChecked": checksForeground, "caption": caption as Any,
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
