import AppKit
import CoreText

@main @MainActor
private enum LexicalProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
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
        application.run()
    }

    private static func run() async throws -> [String: Any] {
        let arguments = CommandLine.arguments
        let window = TeXeedWindow(contentRect: NSRect(x: -1700, y: -1400, width: 876, height: 727),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.setProjectRoot(arguments[1])
        pane.applyTheme(dark: arguments[2] == "dark")
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        guard let reader = views(pane).compactMap({ $0 as? AIReadingTextView }).first,
              let storage = reader.textStorage, let manager = reader.layoutManager,
              reader.textContainer != nil else { throw Failure("Missing native reader") }
        let heapBefore = heap(), start = ContinuousClock.now
        controller.show(root: arguments[1], selecting: "root")
        for _ in 0..<300 {
            if reader.string.contains("测试</b>。") { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        guard reader.string.contains("测试</b>。") else { throw Failure("Missing fixture tail") }
        func equation() -> (AIFormulaGroup, NSRange)? {
            var match: (AIFormulaGroup, NSRange)?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { item, range, stop in
                if let group = item as? AIFormulaGroup, group.specification.source == "方括号" {
                    match = (group, range)
                    stop.pointee = true
                }
            }
            return match
        }
        for _ in 0..<300 {
            if equation()?.0.isResolved == true { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        guard equation()?.0.isResolved == true else { throw Failure("Unresolved CJK equation") }
        try await Task.sleep(for: .milliseconds(145))
        let loaded = elapsed(start)
        var captures: [[String: Any]] = []
        var resizeMs = 0.0
        for width in [876, 450, 876] {
            let resized = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 727))
            pane.layoutSubtreeIfNeeded()
            let text = storage.string as NSString
            let start = text.range(of: "甲 ")
            let end = text.range(of: "测试</b>。")
            guard start.location != NSNotFound, end.location != NSNotFound else { throw Failure("Missing answer boundary") }
            let answer = NSRange(location: start.location, length: NSMaxRange(end) - start.location)
            manager.ensureLayout(forCharacterRange: answer)
            try await Task.sleep(for: .milliseconds(145))
            resizeMs += elapsed(resized)
            let firstGlyph = manager.glyphIndexForCharacter(at: start.location)
            let firstRow = manager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
            let glyphs = manager.glyphRange(forCharacterRange: answer, actualCharacterRange: nil)
            let firstInk = manager.location(forGlyphAt: firstGlyph)
            let originX = firstRow.minX + firstInk.x - 5
            func position(at character: Int) -> [Double] {
                let glyph = manager.glyphIndexForCharacter(at: character)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let ink = manager.location(forGlyphAt: glyph)
                return [line.minX + ink.x - originX, line.minY + ink.y - firstRow.minY]
            }
            var lines: [[String: Any]] = [], links: [[String: Any]] = []
            manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
                let real = NSIntersectionRange(range, glyphs)
                guard real.length > 0 else { return }
                let ink = manager.location(forGlyphAt: real.location)
                let chars = NSIntersectionRange(manager.characterRange(forGlyphRange: real, actualGlyphRange: nil), answer)
                lines.append(["text": text.substring(with: chars), "x": rect.minX + ink.x - originX, "baseline": rect.minY + ink.y - firstRow.minY])
            }
            storage.enumerateAttribute(.link, in: answer) { item, range, _ in
                guard let item else { return }
                let title = storage.attribute(.toolTip, at: range.location, effectiveRange: nil) as? String ?? ""
                links.append(["text": text.substring(with: range), "destination": String(describing: item), "title": title,
                              "start": position(at: range.location)])
            }
            reader.setSelectedRange(answer)
            let copy = reader.formattedSelectionForClipboard() ?? text.substring(with: answer)
            reader.setSelectedRange(NSRange(location: start.location, length: 0))
            guard let (formula, formulaRange) = equation() else { throw Failure("Missing equation row") }
            let mathGlyph = manager.glyphIndexForCharacter(at: formulaRange.location)
            let mathRow = manager.lineFragmentRect(forGlyphAt: mathGlyph, effectiveRange: nil)
            let firstInPane = reader.convert(NSPoint(x: originX + 5 + reader.textContainerOrigin.x,
                                                     y: firstRow.minY + reader.textContainerOrigin.y), to: pane)
            captures.append(["width": width, "lines": lines, "links": links, "copy": copy,
                             "panelX": firstInPane.x,
                             "equation": ["source": formula.specification.source, "row": mathRow.minY - firstRow.minY,
                                          "height": mathRow.height, "start": position(at: formulaRange.location)]])
        }
        let composer = views(pane).compactMap { $0 as? AIComposer }.first
        let font = composer?.font ?? composer?.typingAttributes[.font] as? NSFont
        let version = font.flatMap { CTFontCopyName($0 as CTFont, kCTFontVersionNameKey) as String? }
        let netHeap = heap() - heapBefore
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        controller.close()
        await controller.finishCleanup()
        return ["captures": captures, "loadedMs": loaded, "resizeMs": resizeMs, "netHeapBytes": netHeap, "visibleControls": controls,
                "composerFont": font?.fontName ?? "", "composerVersion": version ?? ""]
    }

    private static func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap(views) }
    private static func elapsed(_ time: ContinuousClock.Instant) -> Double {
        let span = time.duration(to: .now).components
        return Double(span.seconds) * 1e3 + Double(span.attoseconds) / 1e15
    }
    private static func heap() -> Int {
        var sample = malloc_statistics_t()
        malloc_zone_statistics(nil, &sample)
        return Int(sample.size_in_use)
    }
}
