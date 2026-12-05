import AppKit
import Darwin

@MainActor @main private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited), !app.isActive else { exit(2) }
        Task {
            do {
                let result = try await run()
                let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let bytes = try Data(contentsOf: fixture)
        let original = try need(String(data: bytes, encoding: .utf8), "Fixture must be UTF-8")
        let historical = CommandLine.arguments.contains("--historical")
        let results = try await [
            check(fixture, original: original, exitKey: 53, exitCharacter: "\u{1b}", newer: .otherTable, historical: historical),
            check(fixture, original: original, exitKey: 36, exitCharacter: "\r", newer: .paragraph, historical: historical),
            check(fixture, original: original, exitKey: 53, exitCharacter: "\u{1b}", newer: .none, historical: historical)
        ]
        try expect(try Data(contentsOf: fixture) == bytes, "An unsaved draft changed the fixture bytes")
        return ["escapeThenSecondTable": results[0], "returnThenParagraph": results[1], "escapeAlone": results[2]]
    }

    private enum Navigation { case otherTable, paragraph, none }

    private static func check(_ file: URL, original: String, exitKey: UInt16, exitCharacter: String,
                              newer: Navigation, historical: Bool) async throws -> [String: Any] {
        let frame = NSRect(x: -30_000, y: -30_000, width: 840, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = editor
        editor.openDocument(path: file.path, text: original)
        editor.layoutSubtreeIfNeeded()
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document text view")
        try expect(window.makeFirstResponder(source), "Cannot focus the hidden source view")
        var tables: [AIReadingTable] { views(editor).compactMap { $0 as? AIReadingTable } }
        let deadline = Date(timeIntervalSinceNow: 8)
        while !["A11", "B11"].allSatisfy({ text in tables.contains { $0.textView.string.contains(text) } }) {
            try expect(Date() < deadline, "Both rendered Markdown tables did not appear")
            try await Task.sleep(for: .milliseconds(10))
        }

        func clickCell(_ marker: String) throws -> NSTextView {
            let table = try need(tables.first { $0.textView.string.contains(marker) }, "Missing cell \(marker)")
            let text = table.textView
            let range = (text.string as NSString).range(of: marker)
            text.mouseDown(with: try mouse(.leftMouseDown, point: glyphPoint(text, range: range), window: window))
            let input = try need(window.firstResponder as? NSTextView, "No native cell now owns focus")
            try expect(input !== source && input.string == marker && editor.isEditingMarkdownCell, "Click did not enter \(marker)")
            return input
        }

        let input = try clickCell("A11")
        let controlsBefore = controls(editor)
        let bytesBefore = heap()
        let began = clock()
        input.insertText("-edited", replacementRange: NSRange(location: input.string.utf16.count, length: 0))
        try expect(editor.hasPendingMarkdownCell && editor.text == original, "The key sequence did not start with an unfinished cell edit")
        let key = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: exitCharacter,
                                           charactersIgnoringModifiers: exitCharacter, isARepeat: false, keyCode: exitKey),
                           "Cannot make the local return key")
        input.keyDown(with: key)
        let afterExit = window.firstResponder === source
        var nextInput: NSTextView?
        var clickedParagraphColumn: Int?
        let paragraph = "Final paragraph."
        switch newer {
        case .otherTable:
            nextInput = try clickCell("B11")
        case .paragraph:
            let start = (source.string as NSString).range(of: paragraph).location
            let point = try glyphPoint(source, range: NSRange(location: start + 8, length: 1))
            try expect(window.makeFirstResponder(source), "The paragraph click did not get its first responder")
            NSApp.postEvent(try mouse(.leftMouseUp, point: point, window: window), atStart: true)
            source.mouseDown(with: try mouse(.leftMouseDown, point: point, window: window))
            let column = source.selectedRange().location - (source.string as NSString).range(of: paragraph).location
            try expect(window.firstResponder === source && (0...paragraph.utf16.count).contains(column),
                       "The second click did not place the document caret in its paragraph: column \(column), at \(point)")
            clickedParagraphColumn = column
        case .none:
            break
        }

        let dispatch = clock() - began
        await editor.flushMarkdownCell()
        try await Task.sleep(for: .milliseconds(300))
        editor.layoutSubtreeIfNeeded()
        let expected = original.replacingOccurrences(of: "A11", with: "A11-edited")
        try expect(editor.text == expected && !editor.hasPendingMarkdownCell, "The first cell draft did not settle or another part changed")
        let caret = source.selectedRange().location
        let paragraphColumn = caret - (source.string as NSString).range(of: paragraph).location
        var keptDestination: Bool
        switch newer {
        case .otherTable:
            keptDestination = nextInput != nil && window.firstResponder === nextInput && nextInput?.string == "B11" && editor.isEditingMarkdownCell
        case .paragraph:
            keptDestination = window.firstResponder === source && paragraphColumn == clickedParagraphColumn
        case .none:
            let expectedCaret = NSMaxRange((source.string as NSString).range(of: "| A11-edited | Alpha |\n"))
            keptDestination = window.firstResponder === source && caret == expectedCaret && !editor.isEditingMarkdownCell
        }
        try expect(!window.isVisible && !NSApp.isActive, "A probe made a live desktop window active")
        if !historical { try expect(afterExit && keptDestination, "A pending cell write changed focus or the new caret: \(newer), caret \(caret)") }
        return ["dispatchMS": dispatch, "settledMS": clock() - began, "liveBytesChanged": heap() - bytesBefore,
                "visibleControlsBefore": controlsBefore, "visibleControls": controls(editor),
                "sourceFocusedImmediately": afterExit, "newDestinationKept": keptDestination,
                "caretUTF16": caret, "draft": "A11-edited", "diskUntouched": true]
    }

    private static func glyphPoint(_ text: NSTextView, range: NSRange) throws -> CGPoint {
        let manager = try need(text.layoutManager, "Missing native text layout manager")
        let container = try need(text.textContainer, "Missing native text container")
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = text.textContainerOrigin
        return text.convert(CGPoint(x: origin.x + rect.midX, y: origin.y + rect.midY), to: nil)
    }

    private static func mouse(_ type: NSEvent.EventType, point: CGPoint, window: NSWindow) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                    clickCount: 1, pressure: 1), "Cannot create a local text click")
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    private static func controls(_ root: NSView) -> Int {
        views(root).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }
    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func expect(_ condition: Bool, _ error: String) throws {
        guard condition else { throw Failure(errorDescription: error) }
    }
    private static func need<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(errorDescription: error) }
        return value
    }
}
