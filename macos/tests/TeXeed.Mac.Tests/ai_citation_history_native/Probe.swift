import AppKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let old = #"w'-w_0=\delta"#
    private static let revised = #"\delta_0=w'-w_0=\delta_1"#
    private static let comment = "改公式 6，加入我设立的差值。"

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
        let root = args[1]
        let store = URL(fileURLWithPath: args[2])
        let mode = args[6]
        let host = NSWindow(contentRect: NSRect(x: -2200, y: -1400, width: 840, height: 800),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        host.contentView = pane
        host.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: host)
        let reader = try require(reading(in: pane), "missing native conversation reader")
        let scroll = try require(reader.enclosingScrollView, "missing conversation scroll")
        controller.show(root: root, selecting: "root")
        try await until("original reading") { reader.string.contains("这是后文。") }
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(230))

        func apply(_ stage: Int) async throws {
            let data = try Data(contentsOf: URL(fileURLWithPath: args[stage + 3]))
            try await controller.withProjectFileRename(root: root) { try data.write(to: store, options: .atomic) }
            pane.layoutSubtreeIfNeeded()
        }

        if mode == "measure" {
            try await apply(1)
            try await Task.sleep(for: .milliseconds(180))
            let before = heap(), start = ContinuousClock.now
            try await apply(2)
            let updated = milliseconds(since: start)
            try await Task.sleep(for: .milliseconds(180))
            let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            try log(["updatedMilliseconds": updated, "settledMilliseconds": milliseconds(since: start),
                     "netLiveHeapBytes": heap() - before, "visibleControls": visible.filter { $0 is NSControl }.count,
                     "historyLinks": reader.string.contains("原文已更新") ? 1 : 0])
            return
        }

        try check(!reader.string.contains("原文已更新"), "unchanged capture displayed the marker")
        try await apply(1)
        try check(reader.string.contains("只调整最后这句话。") && !reader.string.contains("原文已更新"),
                  "editing only a neighboring paragraph marked the equation")
        try await apply(2)
        try await until("changed receipt link") { reader.string.contains("　原文已更新") }
        let marker = range("　原文已更新", reader)
        let originalLink = try require(linkRange("texeed-reference:", reader), "missing original receipt link")
        try check(reader.textStorage?.attribute(.toolTip, at: marker.location, effectiveRange: nil) as? String ==
                  "查看批注时的版本", "wrong tooltip on changed excerpt")
        reader.setSelectedRange(NSRange(location: originalLink.location, length: NSMaxRange(marker) - originalLink.location + 1))
        let copy = try require(reader.formattedSelectionForClipboard(), "selected quote did not copy")
        try check(copy == "$$" + old + "$$ · " + comment + "\n", "immutable quote copy differed: \(copy.debugDescription)")
        try center(marker, in: reader, scroll: scroll)
        try click(marker, in: reader, pane: pane)
        try await until("native history window") { host.childWindows?.contains(where: { $0.title == "第 9 轮 · 编辑历史" }) == true }
        let history = try require(host.childWindows?.first(where: { $0.title == "第 9 轮 · 编辑历史" }), "wrong history window")
        let historyRoot = try require(history.contentView, "history view missing")
        historyRoot.layoutSubtreeIfNeeded()
        let chooser = try require(views(historyRoot).compactMap { $0 as? NSPopUpButton }.first, "version chooser missing")
        let past = try require(reading(in: historyRoot), "historical rendered reader missing")
        let historyScroll = try require(past.enclosingScrollView, "historical reading scroll missing")
        try await until("old SVG laid out at quoted row") {
            formula(old, in: past) != nil && historyScroll.documentVisibleRect.minY > 0
        }
        try await Task.sleep(for: .milliseconds(175))
        try check(chooser.indexOfSelectedItem == 2 && chooser.selectedItem?.title.hasSuffix("原答 · AI") == true,
                  "captured version was not selected: \(chooser.itemTitles)")
        try check(past.string.contains("这是后文。") && !past.string.contains("只调整最后这句话。") &&
                  formula(revised, in: past) == nil, "a later response was displayed as the capture")
        let atom = try require(formula(old, in: past), "could not locate the old rendered formula")
        let formulaBox = try glyphBox(atom, in: past)
        let viewBox = historyScroll.documentVisibleRect
        try check(viewBox.contains(NSPoint(x: formulaBox.midX, y: formulaBox.midY)),
                  "historical row was outside its viewport: \(formulaBox), visible: \(viewBox), document: \(past.frame), clip: \(historyScroll.contentView.documentRect), container: \(String(describing: past.textContainer?.containerSize))")
        try log(["versionLabels": chooser.itemTitles, "initialIndex": chooser.indexOfSelectedItem,
                 "copy": copy, "historyOffset": viewBox.minY, "historyExtent": past.bounds.height,
                 "historyViewport": viewBox.height, "oldFormulaViewportY": formulaBox.minY - viewBox.minY,
                 "oldFormulaWidth": formulaBox.width, "oldFormulaHeight": formulaBox.height])

        chooser.selectItem(at: 0)
        let action = try require(chooser.action, "missing chooser action")
        try check(NSApp.sendAction(action, to: chooser.target, from: chooser),
                  "latest history selection was not dispatched")
        try await until("latest history at start") {
            past.string.contains("只调整最后这句话。") && historyScroll.documentVisibleRect.minY < 1
        }
        history.close()
        try center(originalLink, in: reader, scroll: scroll)
        try click(range(comment, reader), in: reader, pane: pane)
        try await until("ordinary citation shows latest at the source") {
            guard let atom = formula(revised, in: reader), let box = try? glyphBox(atom, in: reader) else { return false }
            return scroll.documentVisibleRect.contains(NSPoint(x: box.midX, y: box.midY))
        }
        print("PASS 16-turn snapshot: unchanged or unrelated edit, native history link, tooltip, immutable copy, selected old SVG row, latest chooser and source")
    }

    private static func range(_ text: String, _ view: NSTextView) -> NSRange {
        (view.string as NSString).range(of: text)
    }

    private static func reading(in view: NSView) -> AIReadingTextView? {
        views(view).compactMap { $0 as? AIReadingTextView }.first
    }

    private static func linkRange(_ prefix: String, _ view: NSTextView) -> NSRange? {
        guard let storage = view.textStorage else { return nil }
        var result: NSRange?
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, location, stop in
            if (value as? String)?.hasPrefix(prefix) == true { result = location; stop.pointee = true }
        }
        return result
    }

    private static func formula(_ source: String, in view: NSTextView) -> NSRange? {
        guard let storage = view.textStorage else { return nil }
        var result: NSRange?
        storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, location, stop in
            if let group = value as? AIFormulaGroup, group.specification.source == source, group.isResolved,
               (storage.attribute(.attachment, at: location.location, effectiveRange: nil) as? NSTextAttachment)?.image != nil {
                result = location; stop.pointee = true
            }
        }
        return result
    }

    private static func glyphBox(_ range: NSRange, in reader: NSTextView) throws -> NSRect {
        try check(range.location != NSNotFound, "missing visible link text")
        let manager = try require(reader.layoutManager, "missing text layout manager")
        let container = try require(reader.textContainer, "missing text container")
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }

    private static func center(_ range: NSRange, in reader: NSTextView, scroll: NSScrollView) throws {
        let box = try glyphBox(range, in: reader)
        let clip = scroll.contentView
        var target = clip.bounds
        target.origin.y = box.midY - clip.bounds.height / 2
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func click(_ range: NSRange, in reader: AIReadingTextView, pane: AIWorkspaceView) throws {
        let box = try glyphBox(range, in: reader)
        let manager = try require(reader.layoutManager, "missing link layout manager")
        let container = try require(reader.textContainer, "missing link layout container")
        let point = NSPoint(x: box.midX - reader.textContainerOrigin.x, y: box.midY - reader.textContainerOrigin.y)
        let glyph = manager.glyphIndex(for: point, in: container)
        let index = manager.characterIndexForGlyph(at: glyph)
        try check(NSLocationInRange(index, range), "link glyph did not hit at its visible center")
        let link = try require(reader.textStorage?.attribute(.link, at: index, effectiveRange: nil), "no native link at the hit")
        try check(pane.textView(reader, clickedOnLink: link, at: index), "native link activation was not handled")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func until(_ description: String, _ ready: () -> Bool) async throws {
        for _ in 0..<450 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure("timed out: " + description)
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let sample = start.duration(to: .now).components
        return Double(sample.seconds) * 1_000 + Double(sample.attoseconds) / 1e15
    }

    private static func log(_ values: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self))
    }
}
