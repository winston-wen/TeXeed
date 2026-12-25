import AppKit
import Darwin

@main @MainActor
private struct GridProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let mixed = "iWm.中文ＡéαΩ🙂e\u{301}👩‍💻🇨🇳1\u{FE0F}\u{20E3}"
    private static let cells = [1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 2, 1, 2, 2, 2]

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let frame = CGRect(x: -2500, y: 80, width: 660, height: 630)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = editor
        window.orderBack(nil)
        window.setContentSize(frame.size)
        defer { window.orderOut(nil) }

        let path = CommandLine.arguments[1]
        let mode = CommandLine.arguments[2]
        editor.darkTheme = false
        editor.openDocument(path: path, text: "")
        editor.applySourceFont(.init(family: "Arial", pointSize: 20))
        let view = try source(in: editor)
        let manager = try require(view.layoutManager, "Missing source layout manager")
        let container = try require(view.textContainer, "Missing source container")
        view.insertionPointColor = .clear

        if mode == "--measure" || mode == "--measure-default" {
            if mode == "--measure-default" { editor.applySourceFont(.defaults) }
            var result: [[String: Any]] = []
            func milliseconds(_ value: Duration) -> Double {
                let parts = value.components
                return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
            }
            func heap() -> Int {
                var statistics = malloc_statistics_t()
                malloc_zone_statistics(nil, &statistics)
                return Int(statistics.size_in_use)
            }
            func measure(_ name: String, _ action: () -> Void) async throws {
                let before = heap()
                let start = ContinuousClock.now
                action()
                editor.layoutSubtreeIfNeeded()
                manager.ensureLayout(forBoundingRect: view.visibleRect.offsetBy(dx: -view.textContainerOrigin.x,
                                                                                 dy: -view.textContainerOrigin.y),
                                     in: container)
                window.displayIfNeeded()
                let sync = milliseconds(start.duration(to: .now))
                try await Task.sleep(for: .milliseconds(55))
                let controls = descendants(of: editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                result.append(["operation": name, "synchronousMs": sync, "settledMs": milliseconds(start.duration(to: .now)),
                               "netHeapBytes": heap() - before, "visibleViews": controls])
            }
            let long = Array(repeating: "123\\documentclass " + mixed + " " + mixed, count: 120).joined(separator: "\r\n")
            try await measure("load-and-wrap") {
                editor.text = long
                window.setContentSize(NSSize(width: 380, height: 630))
            }
            try await measure("type-one-line") {
                view.setSelectedRange(NSRange(location: 1, length: 0))
                view.insertText("W", replacementRange: view.selectedRange())
            }
            try await measure("resize") {
                window.setContentSize(NSSize(width: 660, height: 630))
            }
            try report(result)
            return
        }

        editor.text = mixed
        var evidence: [[String: Any]] = []
        for (family, size) in [("Arial", 20.0), ("Arial", 30.0), ("Times New Roman", 20.0), ("Times New Roman", 30.0)] {
            editor.applySourceFont(.init(family: family, pointSize: size))
            editor.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
            let boundaries = try verify(text: mixed, in: view, cells: cells, pointSize: size)
            try check(view.string == mixed && view.undoManager?.canUndo == false, "Typography changed source or created undo")
            evidence.append(["family": family, "font": view.font?.fontName ?? "", "pointSize": size, "x": boundaries])
        }

        editor.applySourceFont(.init(family: "Arial", pointSize: 20))
        editor.text = "W  "
        editor.layoutSubtreeIfNeeded()
        manager.ensureLayout(for: container)
        let wide = try paintedColumns(in: view)
        try check(wide[0].count >= 5 && wide[1].isEmpty,
                  "Wide Arial W spills out of its first 10-point source cell: \(wide)")
        editor.text = " i"
        editor.layoutSubtreeIfNeeded()
        manager.ensureLayout(for: container)
        let narrow = try paintedColumns(in: view)
        let middle = ((narrow[1].first ?? 0) + (narrow[1].last ?? 0)) / 2
        try check(narrow[0].isEmpty && (13.5...16.5).contains(middle),
                  "The narrow Arial i is not centered in its second cell: \(narrow)")
        evidence.append(["case": "painted-Arial-Wi", "firstInk": wide[0], "secondInk": narrow[1]])
        editor.applySourceFont(.init(family: "Arial", pointSize: 15.5))
        editor.text = "i\t中\tW"
        let tabs = try verify(text: editor.text, in: view, cells: [1, 1, 2, 2, 1], pointSize: 15.5)
        evidence.append(["case": "tabs", "pointSize": 15.5, "x": tabs])

        let tabFixture = String(repeating: "WW ", count: 11) + "Wi\tX\r\nWiii\r\nW😀"
        for (preferences, width) in [(SourceFontPreferences(family: "Arial", pointSize: 15.5), 162.76),
                                     (SourceFontPreferences.defaults, 160.0)] {
            editor.applySourceFont(preferences)
            editor.text = tabFixture
            let ruler = try require(view.enclosingScrollView?.verticalRulerView, "Missing source ruler")
            window.setContentSize(NSSize(width: ruler.ruleThickness + width, height: frame.height))
            editor.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
            let tab = (view.string as NSString).range(of: "\t")
            let glyph = manager.glyphRange(forCharacterRange: tab, actualCharacterRange: nil)
            let rect = manager.boundingRect(forGlyphRange: glyph, in: container)
            let target = CGFloat(preferences.pointSize) / 2
            try check(abs(rect.width - target) < 0.05, "Continuation tab occupied \(rect.width), expected \(target)")
            var fragment = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: &fragment)
            let fragmentSource = manager.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
            try check(fragmentSource.location == 21,
                      "The test did not exercise the Windows continuation: \(fragmentSource)")
            let nativeEmoji = (view.string as NSString).range(of: "😀")
            let emojiGlyph = manager.glyphRange(forCharacterRange: nativeEmoji, actualCharacterRange: nil)
            let emoji = manager.boundingRect(forGlyphRange: emojiGlyph, in: container)
            try check(abs(emoji.width - target * 2) < 0.05, "Native emoji exceeded its two source cells")
            evidence.append(["case": "continuation-tab", "family": preferences.family, "softStart": fragmentSource.location,
                             "width": rect.width, "emojiWidth": emoji.width])
        }
        func wrappedTabWidth() -> CGFloat {
            manager.ensureLayout(for: container)
            let tab = (view.string as NSString).range(of: "\t")
            let glyph = manager.glyphRange(forCharacterRange: tab, actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyph, in: container).width
        }
        view.insertText("i", replacementRange: NSRange(location: 0, length: 0))
        view.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(25))
        try check(abs(wrappedTabWidth() - 15) < 0.05, "Editing before the wrapped tab did not update its logical advance")
        view.undoManager?.undo()
        try check(view.string == tabFixture && abs(wrappedTabWidth() - 7.5) < 0.05,
                  "Undo failed to restore a literal tab and its original grid width")
        view.undoManager?.redo()
        try check(view.string == "i" + tabFixture && abs(wrappedTabWidth() - 15) < 0.05,
                  "Redo failed to restore a literal tab and its changed grid width")
        window.setContentSize(frame.size)
        editor.applySourceFont(.init(family: "Arial", pointSize: 15.5))
        editor.text = "Wi"
        try check(window.makeFirstResponder(view), "Could not focus custom source editor")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        try check(view.hasMarkedText(), "TextKit did not start real marked text")
        view.unmarkText()
        try check(view.string == "W中i", "Native IME confirmation altered source")
        let composed = try verify(text: view.string, in: view, cells: [1, 2, 1], pointSize: 15.5)
        evidence.append(["case": "native-marked-text", "x": composed])

        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        editor.openDocument(path: directory.appendingPathComponent("undo-grid.tex").path, text: "中Wi")
        let undoView = try source(in: editor)
        try check(window.makeFirstResponder(undoView), "Could not focus the undo fixture")
        undoView.setSelectedRange(NSRange(location: 1, length: 0))
        undoView.insertTab(nil)
        try check(undoView.string == "中  Wi", "Tab did not count the preceding Chinese glyph as two cells")
        undoView.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(25))
        undoView.undoManager?.undo()
        try check(undoView.string == "中Wi", "Undo did not restore the exact mixed source: \(undoView.string)")
        _ = try verify(text: undoView.string, in: undoView, cells: [2, 1, 1], pointSize: 15.5)
        undoView.setSelectedRange(NSRange(location: 0, length: 0))
        editor.darkTheme = true
        _ = try verify(text: undoView.string, in: undoView, cells: [2, 1, 1], pointSize: 15.5)

        editor.openDocument(path: directory.appendingPathComponent("table.md").path, text: "W\ti")
        let markdown = try source(in: editor)
        try check(editor.isPresentingMarkdown && markdown.textStorage?.attribute(.kern, at: 0, effectiveRange: nil) == nil,
                  "The source grid leaked into the Markdown reading presentation")
        editor.toggleMarkdownPresentation()
        try check(!editor.isPresentingMarkdown, "Could not return Markdown to source")
        _ = try verify(text: markdown.string, in: markdown, cells: [1, 1, 1], pointSize: 15.5)
        editor.toggleMarkdownPresentation()
        try check(editor.isPresentingMarkdown && markdown.textStorage?.attribute(.kern, at: 0, effectiveRange: nil) == nil,
                  "The source grid survived switching back to the Markdown reading presentation")

        try report(evidence)
        print("PASS native proportional source grid, Unicode hit testing, tabs, marked text, undo and Markdown")
    }

    private static func paintedColumns(in view: NSTextView) throws -> [[CGFloat]] {
        let rect = CGRect(x: 0, y: 0, width: 28, height: 48)
        let image = try require(view.bitmapImageRepForCachingDisplay(in: rect), "Missing source snapshot")
        view.cacheDisplay(in: rect, to: image)
        let scale = CGFloat(image.pixelsWide) / rect.width
        var columns: [[CGFloat]] = [[], []]
        for x in 0..<image.pixelsWide {
            let position = CGFloat(x) / scale
            let cell = position < 10 ? 0 : 1
            for y in 0..<image.pixelsHigh {
                guard let ink = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if max(ink.redComponent, ink.greenComponent, ink.blueComponent) < 0.52 {
                    columns[cell].append(position)
                    break
                }
            }
        }
        return columns
    }

    private static func verify(text: String, in view: NSTextView, cells: [Int], pointSize: CGFloat) throws -> [CGFloat] {
        let manager = try require(view.layoutManager, "Missing grid manager")
        let container = try require(view.textContainer, "Missing text container")
        manager.ensureLayout(for: container)
        try check(text.count == cells.count, "Incorrect shared cell fixture")
        let pointCount = manager.getLineFragmentInsertionPoints(forCharacterAt: 0, alternatePositions: false, inDisplayOrder: true,
                                                                positions: nil, characterIndexes: nil)
        var positions = [CGFloat](repeating: 0, count: pointCount)
        var indices = [Int](repeating: 0, count: pointCount)
        _ = manager.getLineFragmentInsertionPoints(forCharacterAt: 0, alternatePositions: false, inDisplayOrder: true,
                                                   positions: &positions, characterIndexes: &indices)
        let insertion = zip(indices, positions).reduce(into: [Int: CGFloat]()) { $0[$1.0] = $1.1 }
        var boundaries: [CGFloat] = [0]
        var offset = 0
        for (grapheme, width) in zip(text, cells) {
            let chars = NSRange(location: offset, length: String(grapheme).utf16.count)
            let glyphs = manager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
            let x = boundaries[boundaries.count - 1]
            let advance = CGFloat(width) * pointSize / 2
            let start = insertion[offset] ?? -.infinity
            let end = insertion[NSMaxRange(chars)] ?? -.infinity
            try check(abs(start - x) < 0.05 && abs(end - start - advance) < 0.05,
                      "\(text): \(grapheme) caret \(start)…\(end) instead of \(x)…\(x + advance); rect \(box), "
                          + "style \(String(describing: view.textStorage?.attributes(at: offset, effectiveRange: nil)))")
            let origin = view.textContainerOrigin
            for (fraction, expected) in [(0.2, offset), (0.8, NSMaxRange(chars))] {
                let hit = CGPoint(x: origin.x + start + advance * fraction, y: origin.y + box.midY)
                let resolved = view.characterIndexForInsertion(at: hit)
                try check(resolved == expected, "\(grapheme) hit \(resolved), expected UTF-16 position \(expected)")
            }
            boundaries.append(x + advance)
            offset += chars.length
        }
        return boundaries
    }

    private static func check(_ result: @autoclosure () -> Bool, _ message: String) throws {
        if !result() { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func source(in view: SourceEditor) throws -> NSTextView {
        try require(descendants(of: view).compactMap { $0 as? NSTextView }.first,
                    "No source editor is visible")
    }

    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants(of:))
    }

    private static func report(_ data: [[String: Any]]) throws {
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) + Data([10]))
    }
}
