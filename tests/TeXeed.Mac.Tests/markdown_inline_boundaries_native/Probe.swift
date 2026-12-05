import AppKit
import Darwin

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    @MainActor private struct Document {
        let file: URL
        let authored: String
        let originalBytes: Data
        let editor: SourceEditor
        let source: NSTextView
        let layout: NSLayoutManager
        let container: NSTextContainer
        let window: NSWindow

        init(_ file: URL, in window: NSWindow, editor: SourceEditor) throws {
            self.file = file
            self.window = window
            self.editor = editor
            originalBytes = try Data(contentsOf: file)
            authored = try Probe.require(String(data: originalBytes, encoding: .utf8), "Fixture was not UTF-8")
            editor.openDocument(path: file.path, text: authored)
            editor.layoutSubtreeIfNeeded()
            source = try Probe.require(Probe.descendants(of: editor).compactMap { $0 as? NSTextView }.first,
                                       "No AppKit document editor")
            layout = try Probe.require(source.layoutManager, "No document layout manager")
            container = try Probe.require(source.textContainer, "No document text container")
            window.makeFirstResponder(source)
        }

        var table: AIReadingTable? { Probe.descendants(of: editor).compactMap { $0 as? AIReadingTable }.first }

        func position(_ offset: Int) {
            window.makeFirstResponder(source)
            source.setSelectedRange(NSRange(location: offset, length: 0))
        }

        func clickSourceGlyph(at offset: Int) throws {
            let range = NSRange(location: offset, length: 1)
            layout.ensureLayout(forCharacterRange: range)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: source.textContainerOrigin.x, dy: source.textContainerOrigin.y)
            let point = source.convert(NSPoint(x: box.minX + box.width * 0.75, y: box.midY), to: nil)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try Probe.require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1), "No local AppKit document click")
            }
            NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
            source.mouseDown(with: try mouse(.leftMouseDown))
        }

        func glyphIsProjected(at offset: Int) -> Bool {
            layout.ensureLayout(for: container)
            return layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: offset)).contains(.controlCharacter)
        }

        func objectBounds(at offset: Int) -> NSRect {
            let glyph = layout.glyphIndexForCharacter(at: offset)
            return layout.delegate?.layoutManager?(layout, boundingBoxForControlGlyphAt: glyph, for: container,
                                                   proposedLineFragment: .zero, glyphPosition: .zero,
                                                   characterIndex: offset) ?? .zero
        }

        func assertOriginalBytes() throws {
            try Probe.check(try Data(contentsOf: file) == originalBytes, "A live edit rewrote the original file bytes")
        }

        func openCell(containing visible: String, raw: String) async throws -> NSTextView {
            let table = try Probe.require(table, "No live table inside the source editor")
            let text = table.textView
            let layout = try Probe.require(text.layoutManager, "No native table text layout")
            let container = try Probe.require(text.textContainer, "No native table text container")
            let range = (text.string as NSString).range(of: visible)
            try Probe.check(range.location != NSNotFound, "No rendered glyphs for the target cell")
            layout.ensureLayout(forCharacterRange: range)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            let position = text.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: position, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)
            text.mouseDown(with: try Probe.require(event, "No local AppKit click event"))
            try await Probe.wait("actual native cell editor with untransformed input") {
                editor.isEditingMarkdownCell && (window.firstResponder as? NSTextView)?.string == raw
            }
            return try Probe.require(window.firstResponder as? NSTextView, "No focused native cell editor")
        }

        func command(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try Probe.require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code), "No local AppKit key event")
        }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited), app.activationPolicy() == .prohibited else {
            fputs("FAIL: could not prohibit test activation\n", stderr)
            exit(1)
        }
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let frame = NSRect(x: -30_000, y: -30_000, width: 840, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let editor = SourceEditor(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = editor
        if CommandLine.arguments.contains("--measure") {
            try await measure(folder: folder, window: window, editor: editor)
            return
        }

        let escaped = try Document(folder.appendingPathComponent("escaped.md"), in: window, editor: editor)
        let escapedResult = try await verifyEscapedCell(escaped)
        let divider = try Document(folder.appendingPathComponent("quote.md"), in: window, editor: editor)
        let dividerResult = try await verifyQuote(divider)

        let rich = try Document(folder.appendingPathComponent("rich.md"), in: window, editor: editor)
        try await wait("escaped square brackets, styled underscore, and table pipes") {
            guard let rendered = rich.table?.textView.string else { return false }
            return rendered.contains("[方括号]") && rendered.contains("A_B") &&
                rendered.contains("x|y") && rendered.contains("a|b") &&
                !rendered.contains("\\[") && !rendered.contains("\\_") && !rendered.contains("\\|")
        }
        try await wait("real native table formula attachments") {
            guard let storage = rich.table?.textView.textStorage else { return false }
            var attachments = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let attachment = value as? NSTextAttachment, attachment.image != nil { attachments += 1 }
            }
            return attachments >= 2
        }
        try check(rich.editor.text == rich.authored, "Rich cell rendering modified the raw draft")
        try rich.assertOriginalBytes()
        try check(!window.isVisible && NSApp.activationPolicy() == .prohibited &&
                  NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  "AppKit probe promoted the hidden owner")
        try emit(["escapedCell": escapedResult, "quotedDivider": dividerResult,
                  "richCell": ["display": ["[方括号]", "A_B", "x|y", "a|b"], "formulaAttachments": 2],
                  "unchangedFileBytes": true, "visibleWindow": false])
    }

    private static func measure(folder: URL, window: NSWindow, editor: SourceEditor) async throws {
        let readingHeap = liveHeap()
        let readingStart = clock()
        let table = try Document(folder.appendingPathComponent("escaped.md"), in: window, editor: editor)
        try await wait("projected cell ready") { table.table?.textView.string.contains("*星号") == true }
        let tableReadyMs = clock() - readingStart
        let tableLiveBytes = liveHeap() - readingHeap
        let tableControls = visibleControls(editor)

        let cellStart = clock()
        let raw = "\\*星号"
        let cell = try await table.openCell(containing: "*星号", raw: raw)
        let activateMs = clock() - cellStart
        let cellControls = visibleControls(editor)
        let patchHeap = liveHeap()
        let patchStart = clock()
        cell.insertText("追加", replacementRange: NSRange(location: raw.utf16.count, length: 0))
        cell.keyDown(with: try table.command(53, "\u{1b}"))
        let changed = table.authored.replacingOccurrences(of: raw, with: raw + "追加")
        try await wait("cell edit and Escape returned to the source") {
            editor.text == changed && window.firstResponder === table.source && !editor.isEditingMarkdownCell
        }
        let patchMs = clock() - patchStart
        try await Task.sleep(for: .milliseconds(185))
        let patchSettledMs = clock() - patchStart
        let patchLiveBytes = liveHeap() - patchHeap

        let quoteHeap = liveHeap()
        let quoteStart = clock()
        let quote = try Document(folder.appendingPathComponent("quote.md"), in: window, editor: editor)
        let tail = (quote.authored as NSString).range(of: "末行").location
        quote.position(tail)
        try await wait("quote rendering ready") { quote.glyphIsProjected(at: 0) && quote.glyphIsProjected(at: 2) }
        let quoteReadyMs = clock() - quoteStart
        let quoteControls = visibleControls(editor)
        let revealStart = clock()
        quote.source.keyDown(with: try quote.command(126, "\u{f700}", modifiers: .command))
        try await wait("document-start caret") { quote.source.selectedRange().location == 0 }
        let dividerProjectedAtStart = quote.glyphIsProjected(at: 2)
        let revealMs = clock() - revealStart
        let returnStart = clock()
        try quote.clickSourceGlyph(at: tail + 1)
        try await wait("quote markers drawn after return") {
            quote.source.selectedRange().location == tail + 2 &&
                quote.glyphIsProjected(at: 0) && quote.glyphIsProjected(at: 2)
        }
        let returnMs = clock() - returnStart
        try await Task.sleep(for: .milliseconds(185))
        let quoteSettledMs = clock() - revealStart
        let quoteLiveBytes = liveHeap() - quoteHeap
        try table.assertOriginalBytes()
        try quote.assertOriginalBytes()
        try check(!window.isVisible && NSApp.activationPolicy() == .prohibited, "Measurement ordered a visible window")
        try emit(["tableReadyMs": tableReadyMs, "tableLiveBytes": tableLiveBytes, "tableControls": tableControls,
                  "activateMs": activateMs, "cellControls": cellControls, "patchMs": patchMs,
                  "patchSettledMs": patchSettledMs, "patchLiveBytes": patchLiveBytes, "quoteReadyMs": quoteReadyMs,
                  "revealMs": revealMs, "returnMs": returnMs, "quoteSettledMs": quoteSettledMs,
                  "quoteLiveBytes": quoteLiveBytes, "quoteControls": quoteControls,
                  "dividerProjectedAtStart": dividerProjectedAtStart])
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    private static func liveHeap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func visibleControls(_ view: NSView) -> Int {
        descendants(of: view).filter {
            ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
    }

    private static func verifyEscapedCell(_ document: Document) async throws -> [String: Any] {
        try await wait("reading shows escaped punctuation without its backslash") {
            guard let body = document.table?.textView.string else { return false }
            return body.contains("*星号") && !body.contains("\\*星号")
        }
        let raw = "\\*星号"
        let first = try await document.openCell(containing: "*星号", raw: raw)
        first.keyDown(with: try document.command(53, "\u{1b}"))
        try await wait("Escape restores the exact original document") {
            !document.editor.isEditingMarkdownCell && document.window.firstResponder === document.source &&
                document.editor.text == document.authored && document.table?.textView.string.contains("\\*星号") == false
        }
        try document.assertOriginalBytes()

        let input = try await document.openCell(containing: "*星号", raw: raw)
        let insertion = NSRange(location: raw.utf16.count, length: 0)
        input.insertText("追加", replacementRange: insertion)
        input.keyDown(with: try document.command(53, "\u{1b}"))
        let drafted = document.authored.replacingOccurrences(of: raw, with: raw + "追加")
        try await wait("Escape preserves a pending raw cell draft") {
            document.editor.text == drafted && document.window.firstResponder === document.source &&
                !document.editor.isEditingMarkdownCell
        }
        try document.assertOriginalBytes()

        let active = try await document.openCell(containing: "*星号追加", raw: raw + "追加")
        try check(active.performKeyEquivalent(with: document.command(6, "z", modifiers: .command)), "Cell undo was not routed")
        try await wait("document Undo restores the original author markup") {
            document.editor.text == document.authored && active.string == raw && document.window.firstResponder === active
        }
        try check(active.performKeyEquivalent(with: document.command(6, "z", modifiers: [.command, .shift])), "Cell redo was not routed")
        try await wait("document Redo restores the edited author markup") {
            document.editor.text == drafted && active.string == raw + "追加" && document.window.firstResponder === active
        }
        try check(active.performKeyEquivalent(with: document.command(6, "z", modifiers: .command)), "Final cell undo was not routed")
        try await wait("second Undo restores the original author markup") { document.editor.text == document.authored && active.string == raw }
        active.keyDown(with: try document.command(53, "\u{1b}"))
        try await wait("final Escape restores reading with unchanged source") {
            document.window.firstResponder === document.source && document.editor.text == document.authored &&
                document.table?.textView.string.contains("\\*星号") == false
        }
        try document.assertOriginalBytes()
        return ["reading": "*星号", "input": raw, "draftKeptByEscape": true, "undoRedoRestoredRawSource": true]
    }

    private static func verifyQuote(_ document: Document) async throws -> [String: Any] {
        let source = document.authored as NSString
        let tail = source.range(of: "末行").location
        try check(tail != NSNotFound, "Missing the final line of the common fixture")
        try document.clickSourceGlyph(at: tail)
        try await wait("quote and divider are rendered in the same native reading line") {
            document.source.selectedRange().location == tail + 1 &&
                document.glyphIsProjected(at: 0) && document.glyphIsProjected(at: 2) &&
                document.objectBounds(at: 2).width < document.container.containerSize.width / 2
        }
        let compactWidth = document.objectBounds(at: 2).width
        document.source.keyDown(with: try document.command(126, "\u{f700}", modifiers: .command))
        try await wait("document-start key reveals > and --- on the same source line") {
            document.source.selectedRange().location == 0 &&
                !document.glyphIsProjected(at: 0) && !document.glyphIsProjected(at: 2)
        }
        try document.clickSourceGlyph(at: tail + 1)
        try await wait("return to the last line restores both inline markers") {
            document.source.selectedRange().location == tail + 2 &&
                document.glyphIsProjected(at: 0) && document.glyphIsProjected(at: 2) &&
                document.objectBounds(at: 2).width == compactWidth
        }
        try check(document.editor.text == document.authored, "Revealing quote markup modified the raw draft")
        try document.assertOriginalBytes()
        return ["caretSequence": [tail + 1, 0, tail + 2], "readingDividerWidth": compactWidth, "sourceAtStart": "> ---"]
    }

    private static func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func check(_ passed: Bool, _ message: String) throws {
        guard passed else { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func wait(_ description: String, _ condition: () -> Bool) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Timed out waiting for " + description)
    }

    private static func emit(_ values: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: values, options: .sortedKeys), as: UTF8.self))
    }
}
