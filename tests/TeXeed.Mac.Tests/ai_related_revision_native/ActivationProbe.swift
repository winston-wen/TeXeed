import AppKit

@main @MainActor private enum ActivationProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }

    private final class Trial {
        var result: AIUserDecision?
        var task: Task<Void, Never>?
    }

    @MainActor private final class Evidence {
        var phase = "setup"
        var events: [[String: String]] = []
        var snapshots: [[String: Any]] = []
    }

    static func main() {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApplication.shared.setActivationPolicy(.regular)
        Task {
            do {
                let evidence = try await run(previous: previous)
                let data = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        NSApplication.shared.run()
    }

    private static func run(previous: NSRunningApplication?) async throws -> [String: Any] {
        defer {
            if NSApp.isActive { _ = previous?.activate(from: .current, options: []) }
        }
        let project = projectWindow("project", x: 160)
        let other = projectWindow("other", x: 260)
        defer { project.window.close(); other.window.close() }
        let evidence = Evidence()
        let began = ContinuousClock.now
        let baseHeap = heap()
        let center = NotificationCenter.default
        let notifications: [(Notification.Name, String)] = [
            (NSWindow.didBecomeKeyNotification, "key"), (NSWindow.didResignKeyNotification, "resign-key"),
            (NSWindow.didBecomeMainNotification, "main"), (NSWindow.didResignMainNotification, "resign-main"),
            (NSWindow.didMiniaturizeNotification, "minimize"), (NSWindow.didDeminiaturizeNotification, "restore"),
            (NSWindow.willCloseNotification, "close")
        ]
        let observers = notifications.map { name, action in
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow, let role = role(window) else { return }
                    evidence.events.append(["phase": evidence.phase, "window": role, "event": action,
                                            "focus": focus(window)])
                }
            }
        }
        defer { for observer in observers { center.removeObserver(observer) } }

        func record(_ name: String, _ dialog: NSWindow? = nil, _ trial: Trial? = nil) {
            let elapsed = began.duration(to: .now).components
            let elapsedMS = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let app = foreground == ProcessInfo.processInfo.processIdentifier ? "fixture" :
                (foreground == previous?.processIdentifier ? "prior" : "other")
            var entry: [String: Any] = ["phase": evidence.phase, "stage": name, "activeApp": NSApp.isActive,
                "foreground": app, "elapsedMs": elapsedMS, "netLiveBytes": heap() - baseHeap,
                "key": role(NSApp.keyWindow) ?? "", "main": role(NSApp.mainWindow) ?? "",
                "projectFocus": focus(project.window), "otherFocus": focus(other.window), "dialogFocus": focus(dialog),
                "attached": dialog?.parent === project.window,
                "minimized": dialog?.isMiniaturized ?? false, "visible": dialog?.isVisible ?? false]
            if let result = trial?.result {
                switch result {
                case .approve: entry["result"] = "approve"
                case .deny: entry["result"] = "deny"
                case .feedback: entry["result"] = "feedback"
                case .option: entry["result"] = "option"
                }
            }
            evidence.snapshots.append(entry)
        }

        func present(_ name: String) async throws -> (Trial, NSWindow) {
            evidence.phase = name
            if NSApp.keyWindow !== project.window {
                project.window.makeKeyAndOrderFront(nil)
            }
            try await until("project before \(name)") { NSApp.isActive && NSApp.keyWindow === project.window }
            // Let the preceding close or restore finish its WindowServer transition before opening the next dialog.
            try await Task.sleep(for: .milliseconds(45))
            let trial = Trial()
            let dialog = AIUserDecisionDialog(question: "AI 请求把整理稿保存到第 1 轮。",
                                              preview: "只改测试文稿的这句话。\n保留另一段。", dark: true)
            trial.task = Task { trial.result = await dialog.request(over: project.window) }
            try await until("show \(name)") {
                let approval = project.window.childWindows?.first { role($0) == "approval" }
                return approval != nil && NSApp.keyWindow === approval
            }
            guard let approval = NSApp.keyWindow else { throw Failure(errorDescription: "approval missing") }
            record("open", approval, trial)
            return (trial, approval)
        }

        project.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await until("activate the fixture") {
            NSApp.isActive && NSApp.keyWindow === project.window &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        }
        _ = project.window.makeFirstResponder(project.editor)
        record("project-ready")

        let (approve, first) = try await present("approve")
        try tab(first, count: 2)
        record("tab-to-deny", first, approve)
        try tab(first, count: 2)
        record("tab-to-feedback", first, approve)
        project.window.makeKeyAndOrderFront(nil)
        try await until("activate the owner") { NSApp.keyWindow === project.window }
        let editorWasFocused = project.window.firstResponder === project.editor
        project.editor.insertText("切回项目时补写", replacementRange: NSRange(location: project.editor.string.utf16.count, length: 0))
        record("project-edited", first, approve)
        first.makeKeyAndOrderFront(nil)
        try await until("return to the approval") { NSApp.keyWindow === first }
        record("approval-returned", first, approve)
        try click("同意修改", window: first)
        try await until("approve") { approve.result != nil }
        record("approved", first, approve)

        for (name, label) in [("deny", "拒绝"), ("close", "关闭")] {
            let (trial, dialog) = try await present(name)
            try click(label, window: dialog)
            try await until(name) { trial.result != nil }
            record("finished", dialog, trial)
        }

        let (minimize, minimizedDialog) = try await present("minimize")
        try tab(minimizedDialog, count: 2)
        try click("最小化", window: minimizedDialog)
        try await until("minimize approval") { minimizedDialog.isMiniaturized }
        record("minimized", minimizedDialog, minimize)
        minimizedDialog.deminiaturize(nil)
        try await until("restore approval") { !minimizedDialog.isMiniaturized }
        await Task.yield()
        record("restored", minimizedDialog, minimize)
        minimizedDialog.makeKeyAndOrderFront(nil)
        try click("拒绝", window: minimizedDialog)
        try await until("finish restored approval") { minimize.result != nil }
        record("finished", minimizedDialog, minimize)

        let (onOwner, ownerDialog) = try await present("cancel-on-owner")
        project.window.makeKeyAndOrderFront(nil)
        _ = project.window.makeFirstResponder(project.editor)
        let projectSelection = NSRange(location: 2, length: 3)
        project.editor.setSelectedRange(projectSelection)
        record("before-cancel", ownerDialog, onOwner)
        let cancelStart = ContinuousClock.now
        let cancelHeap = heap()
        onOwner.task?.cancel()
        try await until("cancel in the project") { onOwner.result != nil }
        let cancelDuration = cancelStart.duration(to: .now).components
        let cancelMs = Double(cancelDuration.seconds) * 1_000 + Double(cancelDuration.attoseconds) / 1e15
        let cancelNetLiveBytes = heap() - cancelHeap
        record("cancelled", ownerDialog, onOwner)
        let caretPreserved = project.editor.selectedRange() == projectSelection

        let (onOther, otherDialog) = try await present("cancel-on-other-window")
        other.window.makeKeyAndOrderFront(nil)
        _ = other.window.makeFirstResponder(other.editor)
        record("before-cancel", otherDialog, onOther)
        onOther.task?.cancel()
        try await until("cancel in another window") { onOther.result != nil }
        record("cancelled", otherDialog, onOther)

        project.window.makeKeyAndOrderFront(nil)
        let (background, backgroundDialog) = try await present("cancel-in-background")
        var backgroundChecked = false
        if let previous, previous.activate(from: .current, options: []) {
            try await until("restore the prior app") { !NSApp.isActive && previous.isActive }
            backgroundChecked = true
        }
        record("before-cancel", backgroundDialog, background)
        background.task?.cancel()
        try await until("cancel in the background") { background.result != nil }
        record("cancelled", backgroundDialog, background)
        let elapsed = began.duration(to: .now).components
        let ownedVisibleViews = NSApp.windows.filter { $0.isVisible && role($0) != nil }.compactMap(\.contentView)
            .flatMap(views).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        return ["trace": evidence.snapshots, "events": evidence.events, "projectEditorStayedFocused": editorWasFocused,
                "projectEdited": project.editor.string == "测试草稿切回项目时补写", "backgroundChecked": backgroundChecked,
                "caretPreserved": caretPreserved, "cancelMs": cancelMs, "cancelNetLiveBytes": cancelNetLiveBytes,
                "netLiveBytes": heap() - baseHeap, "ownedVisibleViews": ownedVisibleViews,
                "elapsedMs": Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15]
    }

    private static func projectWindow(_ role: String, x: CGFloat) -> (window: TeXeedWindow, editor: NSTextView) {
        let window = TeXeedWindow(contentRect: NSRect(x: x, y: 140, width: 890, height: 550),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "TeXeed 审批焦点复测"
        window.setAccessibilityIdentifier(role)
        window.isReleasedWhenClosed = false
        let editor = NSTextView(frame: window.contentView!.bounds)
        editor.setAccessibilityLabel("项目输入框")
        editor.string = "测试草稿"
        window.contentView = editor
        return (window, editor)
    }

    private static func role(_ window: NSWindow?) -> String? {
        switch window?.accessibilityIdentifier() {
        case "TeXeed.AI.RevisionApproval": "approval"
        case "project": "project"
        case "other": "other"
        default: nil
        }
    }

    private static func focus(_ window: NSWindow?) -> String {
        guard let window else { return "" }
        if window.firstResponder === window { return "window" }
        if let button = window.firstResponder as? NSButton { return button.title }
        return (window.firstResponder as? NSView)?.accessibilityLabel() ?? ""
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func click(_ label: String, window: NSWindow) throws {
        guard let content = window.contentView,
              let button = views(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == label }) else {
            throw Failure(errorDescription: "missing button \(label)")
        }
        button.performClick(nil)
    }

    private static func tab(_ window: NSWindow, count: Int) throws {
        for _ in 0..<count {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: "\t",
                                             charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48) else {
                throw Failure(errorDescription: "could not create Tab")
            }
            window.sendEvent(event)
        }
    }

    private static func until(_ name: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !test() {
            guard ContinuousClock.now < deadline else { throw Failure(errorDescription: "timeout: \(name)") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
