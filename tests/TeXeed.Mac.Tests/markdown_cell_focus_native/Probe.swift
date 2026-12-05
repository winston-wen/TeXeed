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
        if let scenario = TabScenario.allCases.first(where: { CommandLine.arguments.contains($0.rawValue) }) {
            return try await checkTabSequence(fixture, original: original, bytes: bytes, scenario: scenario)
        }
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
    private enum TabScenario: String, CaseIterable {
        case fillingCells = "--tab-sequence"
        case leavingFirst = "--tab-leading"
        case crossingRow = "--tab-round-trip"
    }

    private static func checkTabSequence(_ file: URL, original: String, bytes: Data, scenario: TabScenario) async throws -> [String: Any] {
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 840, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 840, height: 640))
        window.contentView = editor
        editor.openDocument(path: file.path, text: original)
        editor.layoutSubtreeIfNeeded()
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document text view")
        try expect(window.makeFirstResponder(source), "Cannot focus the hidden document")
        func tables() -> [AIReadingTable] { views(editor).compactMap { $0 as? AIReadingTable } }
        try await until("both tables are visible in the live document") {
            ["First", "B11"].allSatisfy { marker in tables().contains { $0.textView.string.contains(marker) } }
        }
        let first = try need(tables().first { $0.textView.string.contains("First") }, "Missing first table")
        let text = first.textView
        let start = scenario == .crossingRow ? "Value" : "First"
        let firstHeader = (text.string as NSString).range(of: start)
        let point = try glyphPoint(text, range: firstHeader)
        text.mouseDown(with: try mouse(.leftMouseDown, point: point, window: window))
        let working = try need(window.firstResponder as? NSTextView, "The first cell did not receive input focus")
        try expect(working !== source && working.string == start, "The initial click did not enter \(start)")

        func sendKey(_ code: UInt16, _ characters: String, ignoringModifiers: String? = nil, shifted: Bool = false) throws {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try need(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: shifted ? .shift : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: false, keyCode: code),
                    "Cannot create a local keyboard event")
                window.sendEvent(event)
            }
        }
        func stepBack() throws { try sendKey(48, "\u{19}", ignoringModifiers: "\t", shifted: true) }
        func observeCell(_ value: String) throws -> (NSTextView, [String: Any]) {
            let input = try need(window.firstResponder as? NSTextView, "Tab did not focus a native cell")
            let selection = input.selectedRange()
            try expect(input !== source && input.string == value && selection == NSRange(location: 0, length: value.utf16.count),
                       "Tab reached the wrong input or selection: \(input.string), \(selection), expected \(value)")
            let local = window.convertFromScreen(input.firstRect(forCharacterRange: selection, actualRange: nil))
            return (input, ["cell": value, "selectionUTF16": [selection.location, selection.length],
                            "visibleSelectionRect": [local.minX, local.minY, local.width, local.height]])
        }
        func verifyUntouched() throws {
            try expect(editor.text == original && !editor.hasPendingMarkdownCell &&
                       tables().contains { $0.textView.string.contains("B11") && $0.textView.string.contains("Bravo") },
                       "Tab navigation changed outside content or its rendered table")
            try expect(try Data(contentsOf: file) == bytes && !window.isVisible && !NSApp.isActive &&
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                       "The navigation wrote the fixture or changed desktop focus")
        }
        if scenario == .leavingFirst {
            try stepBack()
            let expected = NSRange(location: NSMaxRange((original as NSString).range(of: "| A11 | Alpha |\n")), length: 0)
            let immediate = source.selectedRange()
            try expect(window.firstResponder === source && !editor.isEditingMarkdownCell && immediate == expected,
                       "Shift+Tab at the first cell returned to \(immediate); expected the document at \(expected)")
            try await Task.sleep(for: .milliseconds(300))
            let settled = source.selectedRange()
            try expect(window.firstResponder === source && !editor.isEditingMarkdownCell && settled == immediate,
                       "First-cell Shift+Tab failed to stay at its returned position")
            let local = window.convertFromScreen(source.firstRect(forCharacterRange: settled, actualRange: nil))
            try verifyUntouched()
            return ["clickedCell": start, "sourceFocusedImmediately": true, "activeCellEditor": false,
                    "immediateCaretUTF16": immediate.location, "settledCaretUTF16": settled.location,
                    "caretRect": [local.minX, local.minY, local.width, local.height], "draftUntouched": true, "diskUntouched": true]
        }
        if scenario == .crossingRow {
            try sendKey(48, "\t")
            let (_, forward) = try observeCell("A11")
            try stepBack()
            let (input, backward) = try observeCell("Value")
            try await Task.sleep(for: .milliseconds(300))
            let (settled, _) = try observeCell("Value")
            try expect(window.firstResponder === input && settled === input && editor.isEditingMarkdownCell,
                       "The returned header stopped owning the native selection")
            try verifyUntouched()
            return ["clickedCell": start, "forward": forward, "backward": backward, "activeCellEditor": true,
                    "returnedCellFocusAndSelectionRetained": true, "draftUntouched": true, "diskUntouched": true]
        }

        let keyCodes: [Character: UInt16] = [
            "a": 0, "d": 2, "h": 4, "v": 9, "w": 13, "e": 14, "t": 17, "1": 18,
            "-": 27, "o": 31, "i": 34, "p": 35, "l": 37, "n": 45
        ]
        func type(_ value: String) throws {
            for character in value {
                let lower = character.lowercased()
                let code = try need(lower.first.flatMap { keyCodes[$0] }, "The fixture key lacks an ANSI code")
                try sendKey(code, String(character), ignoringModifiers: lower, shifted: character.isUppercase)
            }
        }
        let fields = [("Value", "V-new"), ("A11", "A11-edited"), ("Alpha", "Alpha-done")]
        let gate = ProcessInfo.processInfo.environment["TEXEED_CELL_SAVE_GATE"].map { URL(fileURLWithPath: $0) }
        let release = gate?.appendingPathComponent("release")
        defer { if let release { try? Data().write(to: release) } }
        var stages = [[String: Any]]()
        let controlsBefore = controls(editor)
        let bytesBefore = heap()
        let began = clock()
        for (index, field) in fields.enumerated() {
            try sendKey(48, "\t")
            let (input, observation) = try observeCell(field.0)
            stages.append(observation)
            try type(field.1)
            try expect(window.firstResponder === input && input.string == field.1, "Typing did not replace \(field.0) in-place")
            if index == 0, let gate {
                let entered = gate.appendingPathComponent("entered.json")
                try await until("the first edit reached the blocked production bridge") { FileManager.default.fileExists(atPath: entered.path) }
                try expect(editor.hasPendingMarkdownCell && editor.text == original, "The bridge gate did not hold the first change")
            }
        }
        try sendKey(48, "\t")
        let dispatch = clock() - began
        let immediateCaret = source.selectedRange()
        let sourceFocusedImmediately = window.firstResponder === source && !editor.isEditingMarkdownCell
        try expect(sourceFocusedImmediately && immediateCaret.length == 0, "Tab at the last cell did not immediately return to the document")
        try expect(editor.hasPendingMarkdownCell && editor.text == original, "Not all four Tab events arrived before the table write")
        if let release { try Data().write(to: release) }
        await editor.flushMarkdownCell()
        try await Task.sleep(for: .milliseconds(300))
        editor.layoutSubtreeIfNeeded()
        let expected = original.replacingOccurrences(of: "| First | Value |", with: "| First | V-new |")
            .replacingOccurrences(of: "| A11 | Alpha |", with: "| A11-edited | Alpha-done |")
        try expect(editor.text == expected && !editor.hasPendingMarkdownCell, "Continuous Tab lost or moved a cell draft: \(editor.text)")
        let expectedCaret = NSMaxRange((expected as NSString).range(of: "| A11-edited | Alpha-done |\n"))
        let caret = source.selectedRange()
        let focusUnchanged = window.firstResponder === source && !editor.isEditingMarkdownCell
        try expect(caret == NSRange(location: expectedCaret, length: 0) && focusUnchanged,
                   "Table writes moved the final Tab focus or caret to \(caret); expected \(expectedCaret)")
        try expect(tables().contains { $0.textView.string.contains("B11") && $0.textView.string.contains("Bravo") },
                   "The neighboring table was not left rendered")
        try expect(try Data(contentsOf: file) == bytes, "The live cell changes unexpectedly wrote the document")
        try expect(!window.isVisible && !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                   "The Markdown probe changed the desktop focus")
        return ["tabs": stages, "focusedSourceImmediately": sourceFocusedImmediately, "finalCaretUTF16": caret.location,
                "immediateCaretUTF16": immediateCaret.location, "completeDraft": editor.text, "diskUntouched": true,
                "bridgeGateUsed": gate != nil, "dispatchMS": dispatch, "settledMS": clock() - began,
                "liveBytesChanged": heap() - bytesBefore, "visibleControlsBefore": controlsBefore, "visibleControls": controls(editor)]
    }

    private static func until(_ description: String, ready: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 8)
        while !ready() {
            try expect(Date() < deadline, "Timed out waiting for \(description)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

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
