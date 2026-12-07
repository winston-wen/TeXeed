import AppKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let mode = CommandLine.arguments[1]
        let path = CommandLine.arguments[2]
        let window = NSWindow(contentRect: NSRect(x: -1700, y: 30, width: 620, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing native reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "missing native composer")
        let scroll = try require(reader.enclosingScrollView, "missing reader scroll view")
        let before = heap()
        let start = ContinuousClock.now
        controller.show(root: path, selecting: "root")
        try await until("notebook loaded") { reader.string.contains("父标题") && composer.string == "保留现有草稿" }
        pane.layoutSubtreeIfNeeded()
        let loaded = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(300))
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let values: [String: Double] = ["loadedMilliseconds": loaded, "settledMilliseconds": milliseconds(since: start),
                                       "netHeapBytes": Double(heap() - before), "visibleViews": Double(visible.count),
                                       "visibleControls": Double(visible.filter { $0 is NSControl }.count),
                                       "projectedCharacters": Double(reader.string.utf16.count),
                                       "projectsExistingFold": reader.string.contains("隐藏独立正文") ? 0 : 1]
        let sample = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        print(String(decoding: sample, as: UTF8.self))
        if mode == "--measure" { return }

        func range(_ text: String) -> NSRange { (reader.string as NSString).range(of: text) }
        func line(_ text: String) throws -> NSRect {
            let chars = range(text)
            guard chars.location != NSNotFound, let layout = reader.layoutManager else {
                throw Failure("heading text missing: " + text)
            }
            layout.ensureLayout(forCharacterRange: chars)
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            return layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func charBox(_ text: String) throws -> NSRect {
            let chars = range(text)
            guard chars.location != NSNotFound, let layout = reader.layoutManager, let container = reader.textContainer else {
                throw Failure("heading text missing: " + text)
            }
            layout.ensureLayout(forCharacterRange: chars)
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func center(_ text: String) throws {
            let row = try line(text)
            let clip = scroll.contentView
            let target = NSRect(origin: NSPoint(x: clip.bounds.minX, y: row.midY - clip.bounds.height / 2), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func click(_ text: String) throws {
            let box = try charBox(text)
            let point = reader.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                       pressure: 1), "cannot create native press")
            let up = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                     pressure: 0), "cannot create native release")
            NSApp.postEvent(up, atStart: true)
            reader.mouseDown(with: down)
        }

        if mode == "--reopen" {
            try check(reader.string.contains("[1:2.2.1]\u{2002}目标标题（已折叠）") &&
                      reader.string.contains("[1:2.1]\u{2002}兄弟标题（已折叠）") &&
                      reader.string.contains("[2:0.1]\u{2002}下一轮标题（已折叠）") && composer.string == "保留现有草稿",
                      "restart lost numbered headings, independent folds or draft")
            print("PASS fresh process restored WPF heading keys, individual folds and draft")
            return
        }
        try check(reader.string.contains("[1:1]\u{2002}独立标题（已折叠）") && reader.string.contains("[1:2]\u{2002}父标题（已折叠）") &&
                  !reader.string.contains("兄弟标题") && !reader.string.contains("# 父标题"), "headings were not projected from WPF state")
        try center("父标题")
        let closedY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try click("父标题")
        try check(reader.string.contains("[1:2.1]\u{2002}兄弟标题（已折叠）") && !reader.string.contains("隐藏兄弟正文"),
                  "single click did not open the parent or disturbed its sibling")
        let openY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try check(abs(openY - closedY) < 2, "heading moved from \(closedY) to \(openY) pt on open")
        try click("父标题")
        let reclosedY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try check(abs(reclosedY - closedY) < 2 && !reader.string.contains("兄弟标题"), "heading did not close at its anchor")
        let raw = try require((try await notebook(path)).conversations.first?.turns.first?.segments.first, "missing original source")
        let quote = "目标标题"
        let chars = (raw.text as NSString).range(of: quote)
        let data = try JSONSerialization.data(withJSONObject: ["turnId": "turn-a", "segmentId": raw.id,
                                                                 "offset": chars.location, "length": chars.length,
                                                                 "quote": quote, "revision": raw.revision])
        let source = try JSONDecoder().decode(AIAnswerAnchor.self, from: data)
        pane.reveal(source)
        try check(reader.string.contains("[1:2.2.1]\u{2002}目标标题（已折叠）") &&
                  reader.string.contains("兄弟标题（已折叠）") && reader.string.contains("独立标题（已折叠）") &&
                  !reader.string.contains("隐藏目标正文") && !reader.string.contains("隐藏兄弟正文"),
                  "source reveal unfolded a sibling or the target heading itself")
        let selected = reader.selectedRange()
        try check(selected.length == chars.length && (reader.string as NSString).substring(with: selected) == quote,
                  "source anchor selected the wrong raw heading text")
        let viewport = scroll.documentVisibleRect
        let targetY = try charBox(quote).midY
        try check(abs(targetY - viewport.midY) < 2 && viewport.minY > 0, "source quote did not center in the same window")
        try check(pane.textView(reader, clickedOnLink: "texeed-turn:turn-b", at: 0) &&
                  reader.string.contains("[2:0.1]\u{2002}下一轮标题（已折叠）") && !reader.string.contains("隐藏下一轮正文"),
                  "turn navigation unfolded a heading it did not target")
        controller.close()
        await controller.finishCleanup()
        print("PASS same-window heading anchor \(closedY)→\(openY)→\(reclosedY) pt, source \(targetY - viewport.minY)/\(viewport.height) pt, and target-only turn jump")
    }

    static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "root"
        request.preserveActiveConversation = true
        return try await Bridge.required(request)
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try check(condition(), "timed out: " + label)
    }
}
