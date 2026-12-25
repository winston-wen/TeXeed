import AppKit
import CoreText

@MainActor private final class FontProbeWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum FontProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let arguments = CommandLine.arguments
        let file = URL(fileURLWithPath: arguments[1])
        let before = arguments.contains("--previous-size")
        let exactBytes = try Data(contentsOf: file)
        let authored = try unwrap(String(data: exactBytes, encoding: .utf8), "Invalid Windows fixture")
        let original = authored as NSString
        let emphasis = original.range(of: "*emphasis*")
        let body = original.range(of: "Markdown ordinary paragraph")
        let sampleLine = original.range(of: "第二行")
        try check(emphasis.location != NSNotFound && body.location != NSNotFound && sampleLine.location != NSNotFound,
                  "The exact font fixture was not loaded")
        let window = FontProbeWindow(contentRect: NSRect(x: -2400, y: 110, width: 480, height: 74),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = SourceEditor(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderBack(nil)
        let openHeap = heap()
        let openStart = clock()
        view.openDocument(path: file.path, text: authored)
        view.layoutSubtreeIfNeeded()
        view.focus()
        let editor = try unwrap(descendants(view).compactMap { $0 as? NSTextView }.first, "Missing native source reader")
        let storage = try unwrap(editor.textStorage, "Missing shared source storage")
        let layout = try unwrap(editor.layoutManager, "Missing native Markdown typesetter")
        let container = try unwrap(editor.textContainer, "Missing native text container")
        let scroll = try unwrap(editor.enclosingScrollView, "Missing source viewport")
        func hidden(_ offset: Int) -> Bool {
            layout.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
            return layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: offset)).contains(.null)
        }
        func pointSize() -> CGFloat {
            (storage.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        }
        func measures(since start: Double, heapBefore: Int, immediate: Double) -> [String: Any] {
            let controls = descendants(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            return ["layoutMs": immediate, "settledMs": clock() - start, "liveHeap": heap() - heapBefore, "controls": controls]
        }
        try await until("real Markdown emphasis has been projected") { view.isPresentingMarkdown && hidden(emphasis.location) }
        let openReady = clock() - openStart
        try await Task.sleep(for: .milliseconds(36))
        let open = measures(since: openStart, heapBefore: openHeap, immediate: openReady)
        let defaultSize = before ? 15.0 : 16.0
        try check(pointSize() == defaultSize && editor.string.utf16.elementsEqual(authored.utf16),
                  "Default Markdown size or UTF-16 text differs: \(pointSize())")
        let readingFont = try unwrap(storage.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont,
                                     "Missing rendered reading font")

        func scrollToAnchor() {
            let glyph = layout.glyphIndexForCharacter(at: sampleLine.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let clip = scroll.contentView
            var target = clip.bounds
            target.origin.y = line.minY + editor.textContainerOrigin.y + 3
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func anchor() throws -> MarkdownSourceViewport {
            try unwrap(MarkdownSourceViewport.capture(in: editor), "Missing nonzero reading anchor")
        }
        scrollToAnchor()
        let pinned = try anchor()
        try check(pinned.offset == sampleLine.location, "The second physical line did not enter the viewport")
        var results: [[String: Any]] = [try fontSample("default", editor: editor, storage: storage, body: body, authored: original)]
        var timings: [String: Any] = ["open": open]
        for (name, size, expected) in [("small", 10.0, 12.0), ("floor", 11.0, 12.0), ("fraction", 15.5, 16.5), ("reset", 15.0, defaultSize)] {
            let family = name == "reset" ? SourceFontPreferences.defaultFamily : "Arial"
            let retainedSelection = editor.selectedRange()
            let previousHeap = heap()
            let started = clock()
            view.applySourceFont(.init(family: family, pointSize: size))
            layout.ensureLayout(for: container)
            let synchronous = clock() - started
            try await Task.sleep(for: .milliseconds(36))
            timings[name] = measures(since: started, heapBefore: previousHeap, immediate: synchronous)
            let current = try anchor()
            try check(current.offset == pinned.offset && abs(current.inset - pinned.inset) <= 0.75,
                      "Font change moved the semantic viewport: \(current.offset), \(current.inset), expected \(pinned.offset), \(pinned.inset)")
            let font = try unwrap(storage.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont,
                                  "Missing active Markdown font")
            try check(font.pointSize == expected && font.familyName == readingFont.familyName &&
                      editor.selectedRange() == retainedSelection && window.firstResponder === editor && hidden(emphasis.location),
                      "Markdown typesetting changed family, selection, focus or emphasis at \(name): \(font)")
            results.append(try fontSample(name, editor: editor, storage: storage, body: body, authored: original))
        }

        editor.setSelectedRange(NSRange(location: emphasis.location + 3, length: 0))
        try await until("caret reveals only the inline Markdown delimiters") { !hidden(emphasis.location) }
        editor.setSelectedRange(NSRange(location: NSMaxRange(emphasis), length: 0))
        try check(!hidden(emphasis.location), "The closing emphasis boundary stopped being editable")
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        try await until("leaving the inline source restores typesetting") { hidden(emphasis.location) }

        let insertion = NSRange(location: body.location + 2, length: 0)
        editor.setSelectedRange(insertion)
        editor.insertText("新", replacementRange: insertion)
        editor.breakUndoCoalescing()
        let selection = editor.selectedRange()
        let draft = editor.string
        let modeHeap = heap()
        let modeStart = clock()
        view.toggleMarkdownPresentation()
        try check(!view.isPresentingMarkdown && editor.font?.pointSize == 15 && scroll.rulersVisible &&
                  window.firstResponder === editor && editor.textStorage === storage && editor.selectedRange() == selection &&
                  editor.string.utf16.elementsEqual(draft.utf16), "Toggling source lost focus, raw font, selection or draft")
        view.toggleMarkdownPresentation()
        try check(view.isPresentingMarkdown && !scroll.rulersVisible && editor.selectedRange() == selection,
                  "Toggling Markdown lost the current caret or exposed the source ruler")
        let modeSync = clock() - modeStart
        try await Task.sleep(for: .milliseconds(36))
        timings["mode"] = measures(since: modeStart, heapBefore: modeHeap, immediate: modeSync)
        editor.undoManager?.undo()
        try await until("same-buffer Undo restored the Unicode and CRLF source") { editor.string.utf16.elementsEqual(authored.utf16) }
        let disk = try Data(contentsOf: file)
        try check(disk == exactBytes && editor.textStorage === storage && pointSize() == defaultSize,
                  "Editor font round trip, typing, or Undo affected the file or replaced the source buffer")
        let sample: [String: Any] = ["fonts": results, "timings": timings, "anchorUTF16": pinned.offset, "anchorInset": pinned.inset]
        print(String(decoding: try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]), as: UTF8.self))
        window.close()
    }

    private static func fontSample(_ stage: String, editor: NSTextView, storage: NSTextStorage,
                                   body: NSRange, authored: NSString) throws -> [String: Any] {
        let font = try unwrap(storage.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont, "No body font")
        func face(_ sample: String) throws -> String {
            let range = authored.range(of: sample)
            let line = CTLineCreateWithAttributedString(storage.attributedSubstring(from: range))
            let runs = CTLineGetGlyphRuns(line) as NSArray
            let run = runs[0] as! CTRun
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let resolved = attributes[kCTFontAttributeName] else { throw Failure(errorDescription: "Core Text did not resolve \(sample)") }
            return CTFontCopyPostScriptName(resolved as! CTFont) as String
        }
        return ["stage": stage, "size": font.pointSize, "body": font.fontName, "latin": try face("W"),
                "cjk": try face("中"), "emoji": try face("😀"), "utf16Length": (editor.string as NSString).length]
    }

    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<180 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw Failure(errorDescription: "Timed out: \(message)")
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1_000 }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func check(_ valid: Bool, _ message: String) throws {
        if !valid { throw Failure(errorDescription: message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
