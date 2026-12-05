import AppKit
import CoreText

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        if let mode = CommandLine.arguments.dropFirst(2).first, mode.hasSuffix("empty-baseline") {
            guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        } else { app.setActivationPolicy(.accessory) }
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        let mode = args[2]
        let verifyHighlight = mode == "--verify-highlight"
        let verify = mode == "--verify" || verifyHighlight
        let emptyBaseline = mode.hasSuffix("empty-baseline")
        let directory = URL(fileURLWithPath: args[1])
        let frame = NSRect(x: -2150, y: -1520, width: 800, height: 650)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        if emptyBaseline { window.alphaValue = 0 }
        let editor = SourceEditor(frame: .zero)
        window.contentView = editor
        window.orderBack(nil)
        let sourcePath = directory.appendingPathComponent("source.tex").path
        let markdownPath = directory.appendingPathComponent("source.md").path

        editor.darkTheme = false
        editor.openDocument(path: sourcePath, text: "")
        editor.focus()
        var source = try sourceView(editor)
        if emptyBaseline {
            try await checkEmptyBaseline(in: editor, source: source, window: window, directory: directory, mode: mode)
            return
        }
        if mode == "--measure-highlight" || mode == "--measure-highlight-redraw" {
            editor.text = String(repeating: "123 ", count: 95) + "\r\n123"
            window.setContentSize(NSSize(width: 32 + 251.076923, height: 600))
            editor.layoutSubtreeIfNeeded()
            _ = try capture(editor)
            try await Task.sleep(for: .milliseconds(60))
            let sourceArea = NSRect(x: 0, y: 14, width: source.bounds.width, height: 243.75)
            func step(_ move: () -> Void) {
                move()
                if mode == "--measure-highlight-redraw" { source.setNeedsDisplay(sourceArea, avoidAdditionalLayout: true) }
                window.displayIfNeeded()
            }
            func measure() async throws -> [String: Any] {
                let before = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<40 {
                    step { source.setSelectedRange(NSRange(location: 383, length: 0)) }
                    step { source.moveToBeginningOfDocument(nil) }
                }
                source.setSelectedRange(NSRange(location: 383, length: 0))
                let sync = elapsed(start)
                try await Task.sleep(for: .milliseconds(90))
                return ["syncMilliseconds": sync, "settledMilliseconds": elapsed(start), "liveHeapBytes": heap() - before]
            }
            let initial = try await measure()
            let repeatCycle = try await measure()
            try printJSON(["initial": initial, "repeat": repeatCycle,
                           "visibleNativeViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                           "painted": try highlightBand(in: source, dark: false) != nil])
            return
        }
        if mode == "--measure" {
            let longBody = Array(repeating: "123 " + String(repeating: "Wi中🙂e\u{301}", count: 12), count: 120).joined(separator: "\r\n")
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            editor.text = longBody
            window.setContentSize(NSSize(width: 310, height: 470))
            editor.layoutSubtreeIfNeeded()
            try source.layoutManager?.ensureLayout(for: require(source.textContainer, "No measurement container"))
            let sync = elapsed(start)
            try await Task.sleep(for: .milliseconds(110))
            let ruler = try require(source.enclosingScrollView?.verticalRulerView, "No measurement ruler")
            let image = try capture(ruler)
            let data: [String: Any] = ["syncMilliseconds": sync, "settledMilliseconds": elapsed(start),
                "liveHeapBytes": heap() - before, "rulerWidth": ruler.bounds.width,
                "visibleNativeViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                "paintedPixels": image.pixelsWide * image.pixelsHigh]
            try printJSON(data)
            return
        }

        for dark in [false, true] {
            editor.darkTheme = dark
            editor.text = ""
            source.setSelectedRange(NSRange(location: 0, length: 0))
            for name in ["empty", "one", "three", "second-selected"] {
                func type(_ text: String) { source.insertText(text, replacementRange: source.selectedRange()) }
                switch name {
                case "one": "123".forEach { type(String($0)) }
                case "three":
                    for _ in 0..<2 {
                        type("\r\n")
                        "123".forEach { type(String($0)) }
                    }
                case "second-selected": source.moveUp(nil)
                default: break
                }
                editor.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(35))
                let data = try record(label: name, dark: dark, source: source, in: editor, directory: directory)
                try printJSON(data)
                if verify {
                    try verifySource(data, dark: dark, lines: name == "empty" ? 0 : name == "one" ? 1 : 3)
                    if verifyHighlight {
                        let line = name == "three" ? 3 : name == "second-selected" ? 2 : 1
                        let band = try assertHighlight(source, dark: dark, top: 14 + 18.75 * Double(line - 1), height: 18.75)
                        try printJSON(["case": "fill-\(name)", "dark": dark, "y": band.minY, "h": band.height])
                    }
                    if name == "three" || name == "second-selected" {
                        try printJSON(verifyInk(source: source, editor: editor, dark: dark, lines: data["lines"] as? [[String: Double]] ?? []))
                    }
                    if name == "second-selected" {
                        try check((5...8).contains(source.selectedRange().location), "Native arrow movement did not reach logical row two")
                        let theme = dark ? "dark" : "light"
                        let inactive = try Data(contentsOf: directory.appendingPathComponent("\(theme)-three-ruler.png"))
                        let active = try Data(contentsOf: directory.appendingPathComponent("\(theme)-second-selected-ruler.png"))
                        try check(inactive == active, "The current line changed the painted gutter")
                    }
                }
            }
            if verifyHighlight && dark {
                editor.find()
                try await Task.sleep(for: .milliseconds(40))
                let findBar = try require(views(editor).first { $0.accessibilityIdentifier() == "TeXeed.SourceSearchPanel" },
                                          "Source find bar did not open")
                let search = try require(views(findBar).compactMap { $0 as? NSTextField }.first {
                    $0.isEditable && $0.accessibilityLabel() == "查找"
                }, "Source find field did not mount")
                try check(search.currentEditor() === window.firstResponder && window.firstResponder !== source,
                          "Source find field did not take focus from source")
                let frame = try assertHighlight(source, dark: true, top: 32.75, height: 18.75)
                try printJSON(["case": "find-focus-away", "y": frame.minY, "h": frame.height, "sourceFocus": false])
                let close = try require(views(findBar).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityLabel() == "关闭查找"
                }, "Source find bar did not provide Close Find")
                close.performClick(nil)
                try check(findBar.superview == nil && window.firstResponder === source, "Closing Find did not restore source focus")
            }
        }

        editor.openDocument(path: markdownPath, text: "123\r\n123\r\n123")
        source = try sourceView(editor)
        editor.focus()
        editor.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(135))
        let live = try record(label: "markdown-live", dark: true, source: source, in: editor, directory: directory)
        try printJSON(live)
        editor.toggleMarkdownPresentation()
        editor.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(28))
        let markdown = try record(label: "markdown-source", dark: true, source: source, in: editor, directory: directory)
        try printJSON(markdown)
        editor.toggleMarkdownPresentation()
        editor.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(28))
        let liveAgain = try record(label: "markdown-live-again", dark: true, source: source, in: editor, directory: directory)
        try printJSON(liveAgain)
        guard verify else { return }
        try verifySource(markdown, dark: true, lines: 3)
        try check(live["hasRuler"] as? Bool == false && liveAgain["hasRuler"] as? Bool == false &&
                  live["pointSize"] as? CGFloat == 16 && liveAgain["pointSize"] as? CGFloat == 16,
                  "Rendered Markdown must use a 16-point body and hide the source ruler")
        if verifyHighlight {
            try check(try highlightBand(in: source, dark: true) == nil, "Live Markdown still has a current source line")
            editor.toggleMarkdownPresentation()
            _ = try assertHighlight(source, dark: true, top: 14, height: 18.75)
            editor.toggleMarkdownPresentation()
        }

        editor.darkTheme = false
        let wrapped = String(repeating: "123 ", count: 95) + "\r\n123"
        editor.openDocument(path: sourcePath, text: wrapped)
        source = try sourceView(editor)
        source.setSelectedRange(NSRange(location: 0, length: 0))
        window.setContentSize(NSSize(width: 32 + 251.076923, height: 600))
        editor.layoutSubtreeIfNeeded()
        let wrap = try record(label: "wrap", dark: false, source: source, in: editor, directory: directory)
        try printJSON(wrap)
        let fragments = wrap["lines"] as? [[String: Double]] ?? []
        try check(fragments.count == 13 && fragments.last?["position"] == 382, "The matched WPF width did not produce twelve wrapped rows then the second source line")
        let ruler = try require(source.enclosingScrollView?.verticalRulerView, "Missing wrapped source ruler")
        let painted = try capture(ruler)
        let rows = try fragments.prefix(13).map { entry in
            let y = try require(entry["baselineY"], "Missing wrapped baseline")
            return ink(in: painted, area: NSRect(x: 12, y: y - 15, width: 15, height: 17)).isEmpty == false
        }
        try check(rows == [true] + Array(repeating: false, count: 11) + [true], "A wrap continuation acquired a gutter label or a subsequent logical line lost one")
        if verifyHighlight {
            let first = try assertHighlight(source, dark: false, top: 14, height: 225)
            source.setSelectedRange(NSRange(location: 383, length: 0))
            let last = try assertHighlight(source, dark: false, top: 239, height: 18.75)
            try printJSON(["case": "wrapped-logical-line", "rows": fragments.count, "firstY": first.minY, "firstH": first.height,
                           "secondY": last.minY, "secondH": last.height])
            editor.text = "123\r\n"
            source.setSelectedRange(NSRange(location: 5, length: 0))
            editor.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
            _ = try record(label: "terminal-empty", dark: false, source: source, in: editor, directory: directory)
            let emptyLast = try assertHighlight(source, dark: false, top: 32.75, height: 18.75)
            try printJSON(["case": "terminal-empty-line", "y": emptyLast.minY, "h": emptyLast.height])
        }

        editor.text = Array(repeating: "123", count: 100).joined(separator: "\n")
        editor.layoutSubtreeIfNeeded()
        try check(abs(ruler.ruleThickness - 39.5) < 0.05, "The number column did not grow by exactly one digit at line 100")

        editor.text = "123\r\n123\r\n123"
        let custom = try require(NSFont(name: "Menlo-Regular", size: 24), "Missing custom-test Menlo face")
        #if SOURCE_FONT_PREFERENCES
        editor.applySourceFont(.init(family: "Menlo", pointSize: custom.pointSize))
        #else
        source.font = custom
        #endif
        let width = 17 + ("99" as NSString).size(withAttributes: [.font: custom]).width
        try check(abs(ruler.ruleThickness - width) < 0.1, "Selecting a custom font did not update the gutter immediately")
        source.setSelectedRange(NSRange(location: 5, length: 2))
        editor.darkTheme = true
        editor.layoutSubtreeIfNeeded()
        let changed = try record(label: "custom-source", dark: true, source: source, in: editor, directory: directory)
        try printJSON(changed)
        try check(source.font == custom && source.selectedRange() == NSRange(location: 5, length: 2) &&
                  abs(ruler.ruleThickness - width) < 0.1,
                  "Theme change lost the custom face, selection or actual glyph width")
        if verifyHighlight {
            let previous = source.selectedRange()
            source.setSelectedRange(NSRange(location: previous.location, length: 0))
            let band = try assertHighlight(source, dark: true, top: 42, height: 28)
            try printJSON(["case": "custom-font-current-line", "font": custom.fontName, "y": band.minY, "h": band.height])
            source.setSelectedRange(previous)
        }
        source.insertText("45", replacementRange: source.selectedRange())
        editor.darkTheme = false
        try await Task.sleep(for: .milliseconds(8))
        source.undoManager?.undo()
        try check(source.font == custom && editor.text == "123\r\n123\r\n123", "Typography change damaged Undo or the custom source font")
        print("PASS native default faces, matched WPF gutter geometry, actual ink, wrap, Markdown mode, custom font and undo")
    }

    private static func checkEmptyBaseline(in editor: SourceEditor, source: NSTextView, window: NSWindow,
                                           directory: URL, mode: String) async throws {
        let ruler = try require(source.enclosingScrollView?.verticalRulerView, "Missing source ruler")
        let manager = try require(source.layoutManager, "Missing source layout")
        let container = try require(source.textContainer, "Missing source text container")
        let undo = try require(source.undoManager, "Missing document undo manager")
        let comparing = mode == "--before-empty-baseline"
        let measuring = mode == "--measure-empty-baseline"
        let area = NSRect(x: 12, y: 14, width: 15, height: 18.75)
        var results: [[String: Any]] = []
        for dark in [false, true] {
            editor.darkTheme = dark
            let font = try require(source.font, "Missing source font")
            source.setSelectedRange(NSRange(location: 0, length: 0))
            guard window.makeFirstResponder(source) else { throw Failure("Could not focus the offscreen source") }
            let theme = dark ? "dark" : "light"
            func observe(_ stage: String) throws -> (geometry: [String: Any], pixels: Data) {
                editor.layoutSubtreeIfNeeded()
                manager.ensureLayout(for: container)
                let bitmap = try capture(ruler)
                let label = ink(in: bitmap, area: area)
                try check(!label.isEmpty, "No painted number at \(stage)")
                let screen = source.firstRect(forCharacterRange: source.selectedRange(), actualRange: nil)
                let caret = editor.convert(window.convertFromScreen(screen), from: nil)
                try check(caret.height > 0, "No actual AppKit caret geometry at \(stage)")
                let fragment = manager.extraLineFragmentRect
                var result: [String: Any] = ["stage": stage, "ink": [label.minX, label.minY, label.width, label.height],
                    "caret": [caret.minX, editor.bounds.maxY - caret.maxY, caret.width, caret.height],
                    "font": font.fontName, "fontAscent": font.ascender,
                    "defaultBaseline": manager.defaultBaselineOffset(for: font),
                    "defaultLineHeight": manager.defaultLineHeight(for: font),
                    "extraFragment": [fragment.minY, fragment.height]]
                if manager.numberOfGlyphs > 0 {
                    result["bodyBaseline"] = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
                        + manager.location(forGlyphAt: 0).y + source.textContainerOrigin.y
                }
                let pixels = try require(bitmap.representation(using: .png, properties: [:]), "Missing ruler bitmap")
                if !measuring { try pixels.write(to: directory.appendingPathComponent("\(theme)-\(stage)-ruler.png")) }
                return (result, pixels)
            }
            let memory = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let empty = try observe("empty")
            source.insertText("123", replacementRange: source.selectedRange())
            source.breakUndoCoalescing()
            try check(editor.text == "123", "Typing did not populate the formerly blank source")
            let filled = try observe("typed")
            undo.undo()
            try check(editor.text.isEmpty && source.selectedRange().location == 0, "Undo did not restore the blank document")
            let restored = try observe("undo")
            let sync = elapsed(start)
            let emptyCaret = try require(empty.geometry["caret"] as? [CGFloat], "Missing empty caret")
            let filledCaret = try require(filled.geometry["caret"] as? [CGFloat], "Missing filled caret")
            let restoredCaret = try require(restored.geometry["caret"] as? [CGFloat], "Missing restored caret")
            try check(abs(filledCaret[0] - emptyCaret[0] - 3 * font.pointSize / 2) < 0.1 &&
                      abs(filledCaret[1] - emptyCaret[1]) <= 0.5 && restoredCaret == emptyCaret,
                      "Typing or undo changed the native source caret unexpectedly")
            try await Task.sleep(for: .milliseconds(60))
            var result: [String: Any] = ["theme": theme, "stages": [empty.geometry, filled.geometry, restored.geometry],
                "emptyMatchesTypedPixels": empty.pixels == filled.pixels,
                "emptyMatchesUndoPixels": empty.pixels == restored.pixels, "syncMilliseconds": sync,
                "settledMilliseconds": elapsed(start), "liveHeapBytes": heap() - memory,
                "visibleNativeViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            if !measuring {
                source.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: source.selectedRange())
                try check(source.hasMarkedText(), "Native marked text did not enter the document")
                let marked = try observe("ime-marked")
                source.unmarkText()
                try check(!source.hasMarkedText() && editor.text == "中", "Native marked text did not commit once")
                let committed = try observe("ime-committed")
                result["ime"] = [marked.geometry, committed.geometry]
                result["markedMatchesCommittedPixels"] = marked.pixels == committed.pixels
                let markedCaret = try require(marked.geometry["caret"] as? [CGFloat], "Missing marked caret")
                let committedCaret = try require(committed.geometry["caret"] as? [CGFloat], "Missing committed caret")
                try check(marked.pixels == committed.pixels && (comparing || marked.pixels == empty.pixels) &&
                          abs(markedCaret[0] - emptyCaret[0] - font.pointSize) < 0.1 && markedCaret == committedCaret,
                          "Native marked text changed the number or actual caret unexpectedly")
                editor.text = ""
            }
            results.append(result)
            if !measuring { try printJSON(result) }
            try check(empty.pixels == restored.pixels && (measuring || (empty.pixels == filled.pixels) != comparing),
                      "The empty, typed, and undo gutter raster had the wrong transition for \(theme)")
        }
        if measuring { try printJSON(["case": "empty-baseline-performance", "themes": results]) }
        try check(!NSApp.isActive, "Offscreen source probe became active")
    }

    private static func record(label: String, dark: Bool, source: NSTextView, in editor: SourceEditor,
                               directory: URL) throws -> [String: Any] {
        let ruler = try require(source.enclosingScrollView?.verticalRulerView, "Missing source ruler")
        let hasRuler = source.enclosingScrollView?.rulersVisible == true
        let manager = try require(source.layoutManager, "Missing TextKit layout")
        let container = try require(source.textContainer, "Missing TextKit container")
        manager.ensureLayout(for: container)
        let origin = source.textContainerOrigin
        let typeface = try require(source.font, "Missing real source font")
        let digits = CTLineCreateWithAttributedString(NSAttributedString(string: "123", attributes: [.font: typeface]))
        let runs = CTLineGetGlyphRuns(digits) as? [CTRun] ?? []
        let resolved = runs.map { run -> String in
            let attrs = CTRunGetAttributes(run) as NSDictionary
            return CTFontCopyPostScriptName(attrs[kCTFontAttributeName] as! CTFont) as String
        }
        var lines: [[String: Double]] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { fragment, _, _, range, _ in
            guard range.length > 0 else { return }
            let first = manager.location(forGlyphAt: range.location)
            let baseline = NSPoint(x: fragment.minX + first.x + origin.x, y: fragment.minY + first.y + origin.y)
            let physical = source.convert(baseline, to: editor)
            lines.append(["position": Double(manager.characterIndexForGlyph(at: range.location)),
                          "baselineY": Double(editor.bounds.maxY - physical.y), "x": Double(physical.x),
                          "height": Double(fragment.height)])
        }
        var result: [String: Any] = ["case": label, "dark": dark, "fontName": typeface.fontName,
            "pointSize": typeface.pointSize, "digitFaces": resolved, "digitsWidth": CTLineGetTypographicBounds(digits, nil, nil, nil),
            "ruleThickness": hasRuler ? ruler.ruleThickness : 0, "rulerWidth": hasRuler ? ruler.bounds.width : 0,
            "hasRuler": hasRuler, "lines": lines, "caret": source.selectedRange().location]
        if hasRuler {
            let bitmap = try capture(ruler)
            let scale = Double(bitmap.pixelsWide) / ruler.bounds.width
            result["actualRulePixels"] = bitmap.pixelsWide
            result["scale"] = scale
            try save(bitmap, directory.appendingPathComponent("\(dark ? "dark" : "light")-\(label)-ruler.png"))
        }
        try save(capture(editor), directory.appendingPathComponent("\(dark ? "dark" : "light")-\(label)-editor.png"))
        return result
    }

    private static func capture(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let image = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "Could not allocate AppKit capture")
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    private static func highlightBand(in source: NSTextView, dark: Bool) throws -> NSRect? {
        let bitmap = try capture(source)
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let x = max(0, bitmap.pixelsWide - Int(6 * scale))
        let expected = dark ? [12, 11, 11] : [-9, -7, -5]
        let base = try require(bitmap.colorAt(x: x, y: 0)?.usingColorSpace(.sRGB), "No body background sample")
        let backdrop = [base.redComponent, base.greenComponent, base.blueComponent]
        func matches(x: Int, y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            let values = [color.redComponent, color.greenComponent, color.blueComponent]
            return zip(zip(values, backdrop), expected).allSatisfy {
                abs(($0.0 - $0.1) * 255 - CGFloat($1)) < 4.1
            }
        }
        let rows = (0..<bitmap.pixelsHigh).filter { matches(x: x, y: $0) }
        guard let first = rows.first, let last = rows.last else { return nil }
        try check(rows.count == last - first + 1, "The source has more than one separate filled band")
        let left = Int(scale)
        try check(matches(x: left, y: first + Int(scale)),
                  "The active line did not fill the text view from its left edge")
        return NSRect(x: 0, y: CGFloat(first) / scale, width: bitmap.size.width, height: CGFloat(rows.count) / scale)
    }

    private static func assertHighlight(_ source: NSTextView, dark: Bool, top: CGFloat, height: CGFloat) throws -> NSRect {
        let band = try require(highlightBand(in: source, dark: dark), "The body did not paint the current logical line")
        try check(abs(band.minY - top) <= 0.5 && abs(band.height - height) <= 0.5,
                  "Actual current-line fill \(band) differs from y=\(top), height=\(height)")
        return band
    }

    private static func save(_ image: NSBitmapImageRep, _ file: URL) throws {
        let png = try require(image.representation(using: .png, properties: [:]), "AppKit returned no pixels")
        try png.write(to: file)
    }

    private static func sourceView(_ editor: SourceEditor) throws -> NSTextView {
        try require(views(editor).compactMap { $0 as? NSTextView }.first, "No source editor")
    }

    private static func verifySource(_ data: [String: Any], dark: Bool, lines expected: Int) throws {
        let fontName = dark ? "Sarasa-Mono-SC-Light" : "Sarasa-Mono-SC-Regular"
        try check(data["fontName"] as? String == fontName && data["pointSize"] as? CGFloat == 15 &&
                  data["digitFaces"] as? [String] == [fontName], "Source did not use the real Windows-matched Sarasa face: \(data)")
        try check(abs((data["rulerWidth"] as? CGFloat ?? 0) - 32) < 0.01 && data["hasRuler"] as? Bool == true,
                  "The source gutter does not have 12 pt padding, two 7.5 pt digits and 5 pt separator")
        let rows = data["lines"] as? [[String: Double]] ?? []
        try check(rows.count == expected, "The source fixture has the wrong physical row count")
        for (index, row) in rows.enumerated() {
            try check(abs((row["baselineY"] ?? 0) - (28.4733333 + 18.75 * Double(index))) < 0.3 &&
                      abs((row["height"] ?? 0) - 18.75) < 0.02 && abs((row["x"] ?? 0) - 32) < 0.02,
                      "The real source glyph baseline or lane differs: \(row)")
        }
    }

    private static func verifyInk(source: NSTextView, editor: SourceEditor, dark: Bool,
                                  lines: [[String: Double]]) throws -> [String: Any] {
        let ruler = try require(source.enclosingScrollView?.verticalRulerView, "No visible gutter")
        let caretColor = source.insertionPointColor
        source.insertionPointColor = .clear
        defer { source.insertionPointColor = caretColor }
        let gutter = try capture(ruler)
        let body = try capture(editor)
        var delta: [Double] = []
        for (index, line) in lines.enumerated() {
            let baseline = line["baselineY"] ?? 0
            let y = baseline - 14
            let label = ink(in: gutter, area: NSRect(x: 12, y: y, width: 15, height: 17))
            let text = ink(in: body, area: NSRect(x: 32 + 7.5 * Double(index), y: y, width: 7.5, height: 17))
            try check(!label.isEmpty && !text.isEmpty, "Expected painted digit in both ruler and source")
            let offset = max(abs(label.minY - text.minY), abs(label.maxY - text.maxY))
            try check(offset <= 0.5, "The same digit differs by more than one backing pixel: \(label), \(text)")
            delta.append(offset)
        }
        let dots = (0..<8).map { tick in ink(in: gutter, area: NSRect(x: 29, y: 20 + CGFloat(tick) / 2, width: 1, height: 0.5)).isEmpty }
        try check(dots.filter { $0 }.count == 4 && Array(dots.prefix(4)) == Array(dots.suffix(4)), "The divider is not a 1 pt dotted rule on a 2 pt cycle")
        return ["case": "painted-ink", "dark": dark, "perDigitPixelBoundsDeltaPt": delta, "separatorCycleAt2x": dots.map { !$0 }]
    }

    private static func ink(in bitmap: NSBitmapImageRep, area: NSRect) -> NSRect {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        guard let background = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else { return .zero }
        var result = NSRect.null
        for y in Int(floor(area.minY * scale))..<Int(ceil(area.maxY * scale)) {
            for x in Int(floor(area.minX * scale))..<Int(ceil(area.maxX * scale)) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(color.redComponent - background.redComponent) > 0.063 ||
                   abs(color.greenComponent - background.greenComponent) > 0.063 ||
                   abs(color.blueComponent - background.blueComponent) > 0.063 {
                    result = result.union(NSRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale))
                }
            }
        }
        return result.isNull ? .zero : result
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private static func printJSON(_ value: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self))
    }

    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
}
