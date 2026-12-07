import AppKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let width = CGFloat(Int(args[2]) ?? 876)
        let cellar = args[3] == "table"
        let candidate = args[4] == "candidate"
        let measure = args[5] == "measure"
        let window = NSWindow(contentRect: NSRect(x: -1700, y: -1400, width: width, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        if args[6] == "light" { pane.appearance = NSAppearance(named: .aqua) }
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reading text")
        let scroll = try need(reader.enclosingScrollView, "reading viewport")
        let clip = scroll.contentView
        controller.show(root: args[1], selecting: "root")
        try await until("saved compacted group never loaded") { reader.string.contains("[2 ~ 4]") }
        pane.layoutSubtreeIfNeeded()
        // Wait for the initial coalesced geometry pass, without revealing target 3.
        try await Task.sleep(for: .milliseconds(150))

        func rect(_ range: NSRange, in view: AIReadingTextView, line: Bool = false) throws -> NSRect {
            let manager = try need(view.layoutManager, "layout")
            let container = try need(view.textContainer, "container")
            manager.ensureLayout(forCharacterRange: range)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = line ? manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                : manager.boundingRect(forGlyphRange: glyphs, in: container)
            return box.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        }

        func find(_ text: String, in view: AIReadingTextView) -> NSRange {
            (view.string as NSString).range(of: text)
        }

        func locateLink(in view: AIReadingTextView) -> NSRange? {
            guard let storage = view.textStorage else { return nil }
            var found: NSRange?
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard value as? String == "texeed-turn:turn-3" else { return }
                let last = (storage.string as NSString).range(of: "[3]", options: [], range: range)
                if last.location != NSNotFound { found = last; stop.pointee = true }
            }
            return found
        }

        func send(_ key: UInt16, _ chars: String, shift: Bool = false) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                keyCode: key), "native key")
            window.firstResponder?.keyDown(with: event)
        }

        func wheel() throws {
            let cg = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: -48, wheel2: 0, wheel3: 0), "native wheel")
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            scroll.scrollWheel(with: try need(NSEvent(cgEvent: cg), "wheel event"))
        }

        func focus() -> String {
            guard let view = window.firstResponder as? NSView else { return "window" }
            if view === reader { return "transcript" }
            let id = view.accessibilityIdentifier()
            return id.isEmpty ? String(describing: type(of: view)) : id
        }

        func targetY() throws -> CGFloat {
            let t = find("目标问题三", in: reader)
            try check(t.location != NSNotFound, "target still collapsed after native click")
            return try rect(t, in: reader, line: true).minY - clip.bounds.minY
        }

        let originReader = cellar ? try need(views(reader).compactMap { $0 as? AIReadingTextView }
            .first { $0 !== reader && locateLink(in: $0) != nil }, "mounted native table link") : reader
        let hit = try need(locateLink(in: originReader), "bridge-projected origin button")
        let bounds = try rect(hit, in: originReader)
        let point = originReader.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        try check(originReader.visibleRect.intersects(bounds), "native source fixture not visible")
        let down = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "mouse press")
        let up = try need(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0), "mouse release")
        let before = heap()
        let wall = ContinuousClock.now
        NSApp.postEvent(up, atStart: true)
        originReader.mouseDown(with: down)
        let dispatchMs = elapsed(wall)
        try await Task.sleep(for: .milliseconds(160))
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let heapDelta = heap() - before
        let controlCount = visible.filter { $0 is NSControl || $0 is AIReadingInlineFocus }.count
        let settledMs = elapsed(wall)
        try check(reader.string.contains("[2]") && reader.string.contains("[4]") && !reader.string.contains("[2 ~ 4]"),
                  "jump changed neighboring folded states")
        var steps: [[String: Any]] = []
        func record(_ label: String) throws {
            steps.append(["step": label, "focus": focus(), "targetY": Double(try targetY()),
                          "scroll": Double(clip.bounds.minY)])
        }
        try record("click")
        if candidate {
            let proxy = "TeXeed.AI.SameConversationLink"
            try check(abs(try targetY()) <= 0.55, "target not aligned to actual viewport top")
            try check(focus() == proxy, "first responder is \(focus()) instead of source button")
            let accessible = try need(window.firstResponder as? NSView, "source button accessibility")
            try check(accessible.accessibilityRole() == .button && accessible.accessibilityLabel() == "追问：[3]"
                      && accessible.accessibilityHelp() == "[3]", "wrong button accessibility")
            if !measure {
                let root = clip.bounds.minY
                for (name, code, chars): (String, UInt16, String) in [("enter", 36, "\r"), ("space", 49, " ")] {
                    try send(code, chars)
                    try record(name)
                    try check(focus() == proxy && abs(clip.bounds.minY - root) <= 0.55, "\(name) changed focus or jumped back to source")
                }
                try wheel()
                try record("wheel")
                try check(focus() == proxy && abs(clip.bounds.minY - root - 48) <= 0.55, "native wheel did not move 48 DIP")
                try send(36, "\r")
                try record("enter-after-wheel")
                try check(focus() == proxy && abs(clip.bounds.minY - root) <= 0.55, "Enter did not re-activate source")
                if !cellar {
                    try send(48, "\t")
                    try record("tab")
                    try check(focus().contains("Reply") && clip.bounds.minY < root, "Tab did not reveal source reply status: \(focus())")
                    clip.scroll(to: .zero)
                    scroll.reflectScrolledClipView(clip)
                    NSApp.postEvent(up, atStart: true)
                    originReader.mouseDown(with: down)
                    try check(focus() == proxy, "second pointer activation did not recover the source")
                    try send(48, "\t", shift: true)
                    try record("shift-tab")
                    try check(focus() == "transcript" && clip.bounds.minY < root, "Shift+Tab did not reveal the source answer")
                }
            }
        }
        let output: [String: Any] = ["steps": steps, "dispatchMs": dispatchMs, "settledMs": settledMs,
                                     "netHeapBytes": heapDelta, "visibleControls": controlCount, "visibleViews": visible.count]
        let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        controller.close()
        await controller.finishCleanup()
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(name) }
        return value
    }
    private static func check(_ on: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !on() { throw Failure(message) }
    }
    private static func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure(what)
    }
}
