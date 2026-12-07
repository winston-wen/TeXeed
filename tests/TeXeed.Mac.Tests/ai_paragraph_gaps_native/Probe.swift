import AppKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    static let labels = ["普通甲", "普通乙", "正文丙", "核对", "紧列甲", "紧列乙", "紧列丙",
                         "正文丁", "空行甲", "空行乙", "空行丙", "空行丁", "松列甲", "松列乙", "松列丙", "正文戊"]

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
        let window = NSWindow(contentRect: NSRect(x: -1700, y: -1400, width: 876, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: .zero)
        window.appearance = NSAppearance(named: args[2] == "light" ? .aqua : .darkAqua)
        window.contentView = view
        window.orderFront(nil)
        view.setProjectRoot(args[1])
        let controller = AIWorkspaceController(view: view, window: window)
        let reader = try require(views(view).compactMap { $0 as? AIReadingTextView }.first, "reading text")
        let storage = try require(reader.textStorage, "text storage")
        let layout = try require(reader.layoutManager, "text layout")
        let container = try require(reader.textContainer, "text container")
        let read = try require(reader.enclosingScrollView, "reading viewport")
        let composer = try require(views(view).compactMap { $0 as? AIComposer }.first, "composer")
        let before = heap()
        let start = ContinuousClock.now
        controller.show(root: args[1], selecting: "fixture-gap")
        try await until("cold answer from the real bridge") {
            reader.string.contains("正文戊") && composer.string == "保留这些草稿。"
        }
        view.layoutSubtreeIfNeeded()
        let loadedMs = ms(start)
        func settledFormula() -> NSRange? {
            var range: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { item, run, stop in
                if let group = item as? AIFormulaGroup, group.isResolved,
                   group.specification.source.contains("MakeHint") {
                    range = run
                    stop.pointee = true
                }
            }
            return range
        }
        try await until("real LaTeX SVG") { settledFormula() != nil }
        try await Task.sleep(for: .milliseconds(100))
        let readyMs = ms(start)
        func at(_ key: String) throws -> NSRange {
            let span = (storage.string as NSString).range(of: key)
            try check(span.location != NSNotFound, "missing marker: \(key)")
            return span
        }
        func rows(_ span: NSRange) -> [[String: Any]] {
            layout.ensureLayout(forCharacterRange: span)
            let glyphs = layout.glyphRange(forCharacterRange: span, actualCharacterRange: nil)
            var results: [[String: Any]] = []
            layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, glyphRange, _ in
                let glyph = max(glyphs.location, glyphRange.location)
                let place = layout.location(forGlyphAt: glyph)
                let characters = layout.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                let font = storage.attribute(.font, at: min(characters.location, storage.length - 1), effectiveRange: nil) as? NSFont
                results.append(["line": (storage.string as NSString).substring(with: characters),
                                "y": line.minY, "height": line.height, "baseline": line.minY + place.y,
                                "x": line.minX + place.x + reader.textContainerOrigin.x,
                                "pointSize": font?.pointSize ?? 0])
            }
            return results
        }
        var captures: [[String: Any]] = []
        for width in [876, 520, 876] {
            let resize = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 727))
            view.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)
            let syncMs = ms(resize)
            try await Task.sleep(for: .milliseconds(115))
            let adjustedMs = ms(resize)
            let text = storage.string as NSString
            let lines = try labels.map { rows(text.lineRange(for: try at($0))) }
            let visible = views(view).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let form = try require(settledFormula(), "ready inline formula survived resize")
            let glyph = layout.glyphIndexForCharacter(at: form.location)
            let attachment = storage.attribute(.attachment, at: form.location, effectiveRange: nil) as? NSTextAttachment
            let formula = ["baseline": layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                           + layout.location(forGlyphAt: glyph).y + (attachment?.bounds.minY ?? 0),
                           "width": attachment?.bounds.width ?? 0, "height": attachment?.bounds.height ?? 0]
            captures.append(["width": width, "layoutWidth": container.size.width, "readerHeight": read.contentSize.height,
                             "lines": lines, "formula": formula, "syncMs": syncMs, "adjustedMs": adjustedMs,
                             "visibleControls": visible.filter { $0 is NSControl }.count, "visibleViews": visible.count])
        }
        let answer = storage.string as NSString
        let multi = answer.range(of: "空行丙下方留三行空白。\n\n\n\n空行丁")
        try check(multi.location != NSNotFound, "raw paragraph separators were edited")
        try check(composer.string == "保留这些草稿。", "composer draft changed")
        let data = try JSONSerialization.data(withJSONObject: [
            "loadedMs": loadedMs, "readyMs": readyMs, "netHeapBytes": heap() - before,
            "captures": captures, "labels": labels,
        ], options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        controller.close()
        await controller.finishCleanup()
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let c = start.duration(to: .now).components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
    static func require<T>(_ value: T?, _ title: String) throws -> T {
        guard let value else { throw Failure(title) }
        return value
    }
    static func check(_ value: @autoclosure () -> Bool, _ title: String) throws {
        if !value() { throw Failure(title) }
    }
    static func until(_ title: String, _ test: () -> Bool) async throws {
        for _ in 0..<300 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(title)
    }
}
