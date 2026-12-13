import AppKit

@MainActor private final class ActivationWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum HistoryActivation {
    struct Failure: LocalizedError { var errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                let result = try await run(app)
                try expect(!app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                           "The hidden fixture changed the foreground app")
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let file = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        UserDefaults.standard.set(false, forKey: "live")
        let window = ActivationWindow(contentRect: NSRect(x: -5000, y: 40, width: 1450, height: 780),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        var compact = false
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in compact })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [file])
        let workspace = delegate.probeWorkspace
        try await wait("opening the TeX project") { window.representedURL?.path == file.path }

        func tab(_ key: String) -> PDFDockTab? {
            views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor }
        }
        func composer(_ id: String) -> NSTextView? {
            guard let pane = views(workspace).compactMap({ $0 as? AIWorkspaceView }).first(where: {
                $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id
            }) else { return nil }
            return views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }
        }
        func controls(_ view: NSView?) -> Int {
            guard let view else { return 0 }
            return views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        let history = delegate.historyPane
        let key = "texeed://ai-history"
        let base = "texeed://ai/"
        var report: [[String: Any]] = []
        func title(_ id: String) -> NSButton? {
            views(history).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == id && !$0.title.isEmpty }
        }
        func button(_ label: String) -> NSButton? {
            views(history).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
        }
        func page() -> String {
            views(history).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "历史页码" }?.stringValue ?? "-"
        }
        func focus() -> String {
            if window.firstResponder === window { return "window" }
            if let text = window.firstResponder as? NSTextView, let field = text.delegate as? NSTextField {
                return field.accessibilityLabel() ?? "field"
            }
            return (window.firstResponder as? NSView)?.accessibilityLabel() ?? "other"
        }
        window.orderBack(nil)
        delegate.openProbe("fixture-0")
        try await wait("left draft") { composer("fixture-0")?.string == "Draft 0" }
        workspace.placeBaseTab(base + "fixture-0", in: .left, at: nil)
        delegate.openProbe("fixture-0")
        delegate.showHistory()
        let firstPane = workspace.activeBaseTab(in: .left) == key ? "left" : "right"
        workspace.placeBaseTab(key, in: .right, at: nil)
        delegate.showHistory()
        try await wait("first page") { title("fixture-1") != nil && workspace.activeBaseTab(in: .right) == key }
        try await Task.sleep(for: .milliseconds(450))
        for (action, id) in [("arrow","fixture-1"), ("wheel","fixture-2"), ("single","fixture-1"), ("other","fixture-0"), ("recent","fixture-3"),
                             ("large","fixture-6"), ("compact","fixture-7"), ("largeRecent","fixture-8")] {
            let leftHistory = ["large","compact","largeRecent"].contains(action)
            compact = action == "compact"
            if action == "large" {
                workspace.placeBaseTab(key, in: .left, at: nil)
                delegate.showHistory()
                try await Task.sleep(for: .milliseconds(300))
            }
            if page() != "1" { button("上一页")?.performClick(nil) }
            try await wait("title " + id) { title(id)?.isEnabled == true }
            window.contentView?.layoutSubtreeIfNeeded()
            let row = try need(title(id), "missing title")
            let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            // An optional control starts both versions in the search field, isolating the tab return path.
            if CommandLine.arguments.contains("--search-control") {
                history.focusSearch()
                try await Task.sleep(for: .milliseconds(100))
                try expect(focus() == "搜索 AI 历史对话", "control did not focus search")
            }
            let before = heap(), start = ContinuousClock.now
            if action == "recent" || action == "largeRecent" { delegate.recentProbe(id) }
            else {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "mouse")
                    window.sendEvent(event)
                }
            }
            let initial = focus()
            if action == "arrow" || action == "wheel" {
                try await Task.sleep(for: .milliseconds(100))
                if action == "arrow" {
                    let arrow = try need(button("下一页"), "arrow")
                    let location = arrow.convert(NSPoint(x: arrow.bounds.midX, y: arrow.bounds.midY), to: nil)
                    for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                        let event = try need(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 2, clickCount: 1, pressure: 1), "arrow event")
                        if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) } else { window.sendEvent(event) }
                    }
                }
                else {
                    let viewport = try need(views(history).first { $0.accessibilityIdentifier() == "TeXeed.AI.HistoryViewport" }, "viewport")
                    let wheel = try need(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                  wheel1: -1, wheel2: 0, wheel3: 0), "wheel")
                    viewport.scrollWheel(with: try need(NSEvent(cgEvent: wheel), "scroll"))
                }
                try expect(page() == "2", "failed to page")
            }
            if action == "arrow" { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1)) }
            else {
                try await wait("activation " + action) {
                    workspace.activeBaseTab(in: workspace.baseTabLayout.focused) == base + id
                }
            }
            let activated = milliseconds(start), first = focus()
            try await Task.sleep(for: .milliseconds(750))
            let settled = milliseconds(start), delta = heap() - before
            try expect(tab(key) != nil && workspace.baseTabLayout.group(owning: key) == (leftHistory ? .left : .right), "lost history")
            if action == "arrow" { try expect(tab(base + id) == nil, "arrow opened title") }
            else { try expect(composer(id)?.string == "Draft " + id.suffix(1), "draft " + id) }
            var step: [String: Any] = ["action":action,"initial":initial,"activationFocus":first,"focus":focus(),
                "left":workspace.activeBaseTab(in: .left) ?? "-", "right":workspace.activeBaseTab(in: .right) ?? "-",
                "activationMs":activated,"settledMs":settled,"netHeapBytes":delta,"visibleControls":controls(workspace)]
            let header = try need(tab(key), "history tab")
            header.performClick(nil)
            try await Task.sleep(for: .milliseconds(280))
            try expect(workspace.activeBaseTab(in: workspace.baseTabLayout.focused) == key, "history did not activate")
            step["headerFocused"] = window.firstResponder === tab(key)
            step["firstPane"] = firstPane
            step["returnPage"] = page()
            step["returnFocus"] = focus()
            report.append(step)
        }
        return ["steps":report]
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func milliseconds(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }
    private static func expect(_ value: Bool, _ detail: String) throws {
        if !value { throw Failure(errorDescription: detail) }
    }
    private static func need<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw Failure(errorDescription: detail) }
        return value
    }
    private static func wait(_ detail: String, _ ready: () -> Bool) async throws {
        for _ in 0..<800 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(errorDescription: "Timed out: \(detail)")
    }
}
