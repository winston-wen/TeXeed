import AppKit
import Darwin

@MainActor private final class ProbeApplication: NSApplication {
    weak var probeWindow: NSWindow?
    override var keyWindow: NSWindow? { probeWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { probeWindow ?? super.mainWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private struct Oracle: Decodable {
        struct TestCase: Decodable {
            struct Result: Decodable {
                let source: String
                let cells: [[String]]
            }
            let row: Int
            let column: Int
            let value: String
            let result: Result
        }
        let cases: [String: TestCase]
        let tableCopies: [String]
        let tail: String
    }

    static func main() {
        let app = ProbeApplication.shared
        guard app.setActivationPolicy(.prohibited), !app.isActive else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let oraclePath = URL(fileURLWithPath: CommandLine.arguments[2])
        let caseName = CommandLine.arguments[3]
        let model = try JSONDecoder().decode(Oracle.self, from: Data(contentsOf: oraclePath))
        let test = try require(model.cases[caseName], "Missing oracle case \(caseName)")
        let bytes = try Data(contentsOf: path)
        let bom = Data([0xEF, 0xBB, 0xBF])
        let fileTime = try path.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try check(bytes.starts(with: bom), "Fixture lost UTF-8 BOM")
        let original = try require(String(data: bytes.dropFirst(bom.count), encoding: .utf8), "Fixture is not UTF-8")
        let expected = original.replacingOccurrences(of: model.tableCopies[0], with: test.result.source)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -30000, y: -30000, width: 960, height: 720),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        (app as? ProbeApplication)?.probeWindow = window
        let editor = SourceEditor(frame: window.contentView!.bounds)
        window.contentView = editor
        editor.openDocument(path: path.path, text: original)
        editor.layoutSubtreeIfNeeded()
        let source = try require(views(editor).compactMap { $0 as? NSTextView }.first { $0.string == original },
                                 "Missing real Markdown NSTextView")
        try check(window.makeFirstResponder(source), "Source did not focus")
        let history = try require(source.undoManager, "Missing document UndoManager")
        history.removeAllActions()
        let sourceMarker = (original as NSString).range(of: model.tail)
        let documentSelection = NSRange(location: sourceMarker.location + 2, length: 2)
        source.setSelectedRange(documentSelection)

        func reading(_ marker: String) -> NSTextView? {
            views(editor).compactMap { ($0 as? AIReadingTable)?.textView }.first { $0.string.contains(marker) }
        }
        try await until("both actual tables projected") { reading("A11") != nil && reading("B11") != nil }
        let checksFormula = caseName == "new-tex" || caseName == "complex-tex"
        func formulaPixels() -> Data? {
            guard let projected = reading("B11") == nil ? nil : reading("A11"), let storage = projected.textStorage else { return nil }
            var image: Data?
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
                guard let picture = (value as? NSTextAttachment)?.image, picture.size.width > 1 else { return }
                image = picture.tiffRepresentation
                stop.pointee = true
            }
            return image
        }
        if checksFormula { try await until("original actual TeX attachment") { formulaPixels() != nil } }
        let oldMath = checksFormula ? formulaPixels() : nil
        let marker: String
        switch caseName {
        case "missing-cell": marker = "保持"
        case "literal-pipe": marker = "保留末格"
        case "literal-readback": marker = "原样 | 引用"
        case "odd-tail-backslash": marker = "adjacent"
        case "cleared-final-edge": marker = "ClearMe"
        case "new-tex", "complex-tex": marker = "A11"
        default: marker = "A11"
        }
        let table = try require(reading(marker), "Could not locate cell \(marker)")
        table.mouseDown(with: try pointer(table, marker: marker, window: window))
        let field = try require(window.firstResponder as? NSTextView, "Missing actual native cell field")
        try check(field !== source && field !== table && editor.isEditingMarkdownCell, "The click did not enter a real table cell")
        if caseName == "missing-cell" || caseName == "new-tex" || caseName == "complex-tex" {
            try field.keyDown(with: key(48, "\t", window: window))
            if caseName == "missing-cell" { try check(field.string.isEmpty, "Tab did not reach the actual missing cell") }
            else { try check(field.string == "$x^{2}$", "Tab did not reach exact authored TeX") }
        }
        try check(window.firstResponder === field, "Native field lost initial focus")
        try check(source.selectedRange() == documentSelection, "Opening a table cell changed the underlying selection")
        field.selectAll(nil)
        var ime = [String: Bool]()
        if caseName == "ime-commit" {
            // Let the click event finish mounting the new native field before composing.
            try await Task.sleep(for: .milliseconds(100))
            field.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: field.selectedRange())
            try check(field.hasMarkedText() && field.string == "pin", "Native marked text failed to start")
            field.setMarkedText("pin yin", selectedRange: NSRange(location: 7, length: 0), replacementRange: field.markedRange())
            try check(field.hasMarkedText() && field.string == "pin yin", "Native marked text failed to update")
            try await Task.sleep(for: .milliseconds(100))
            try check(source.string == original && !editor.hasPendingMarkdownCell && !history.canUndo,
                      "Provisional native composition leaked into the document or Undo")
            field.insertText(test.value, replacementRange: field.markedRange())
            try check(!field.hasMarkedText() && field.string == test.value, "Native marked-text commit did not replace its marked range")
            ime = ["nativeMarkedText": true, "provisionalSourceUntouched": true, "explicitNativeCommit": true]
        } else if test.value.isEmpty {
            try field.keyDown(with: key(51, "\u{7f}", window: window))
            try check(field.string.isEmpty, "Delete did not clear the actual cell")
        } else {
            let event = try require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), "Missing native Unicode key")
            let characters = Array(test.value.utf16)
            characters.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            try field.keyDown(with: require(NSEvent(cgEvent: event), "Missing native NSTextView input event"))
            try check(field.string == test.value, "Actual native cell input lost characters")
        }
        let nativeCaret = field.selectedRange()
        let immediate = source.string.utf16.elementsEqual(expected.utf16)
        if CommandLine.arguments.contains("--require-immediate") {
            try check(immediate, "Canonical source did not commit in the same native input callback")
        }
        await editor.flushMarkdownCell()
        try await until("canonical raw source settled") { source.string.utf16.elementsEqual(expected.utf16) }
        try check(window.firstResponder === field && field.selectedRange() == nativeCaret, "Reprojection moved the active field or caret")
        let delta = expected.utf16.count - original.utf16.count
        let revisedSelection = NSRange(location: documentSelection.location + delta, length: documentSelection.length)
        try check(source.selectedRange() == revisedSelection, "Canonical replacement moved the underlying source selection incorrectly")
        try check(reading("B11")?.string.contains("Bravo") == true, "Second table lost its projected content")
        try check(source.string.contains(model.tableCopies[1]), "Second table source changed")
        if checksFormula {
            try field.keyDown(with: key(48, "\t", window: window))
            try check(field.string == "保留末格" && window.firstResponder === field, "Formula projection disrupted the neighboring cell")
            try await until("new formula has different rendered glyphs") {
                let image = formulaPixels()
                return image != nil && image != oldMath
            }
        }
        if expected != original {
            let undoEvent = try key(6, "z", window: window, flags: .command)
            try check(field.performKeyEquivalent(with: undoEvent), "Actual focused AppKit Ctrl/Cmd+Z was not handled")
            try await until("one Undo restores the complete original") { source.string.utf16.elementsEqual(original.utf16) }
            try check(window.firstResponder === field && source.selectedRange() == documentSelection,
                      "Undo failed to restore native focus or underlying selection")
            try check(!history.canUndo && history.canRedo, "Canonical input registered more than one Undo step")
        } else {
            try check(!history.canUndo, "A normalized no-op registered document history")
        }
        let currentTime = try path.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try check(try Data(contentsOf: path) == bytes && currentTime == fileTime,
                  "Unsaved table editing or history touched on-disk bytes or mtime")
        try check(!window.isVisible && !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                  "Hidden AppKit probe changed desktop focus")
        return ["case":caseName, "immediateSource":immediate, "changed":expected != original,
                "actualCRLFCount":expected.components(separatedBy:"\r\n").count-1,
                "utf16Caret":nativeCaret.location,"ime":ime,"renderedFormulaCompared":checksFormula,"secondTableUnchanged":true,"diskUntouched":true]
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    private static func key(_ code: UInt16, _ character: String, window: NSWindow,
                            flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: character,
                                     charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "Could not make a local AppKit key")
    }
    private static func pointer(_ table: NSTextView, marker: String, window: NSWindow) throws -> NSEvent {
        let text = table.string as NSString
        let range = text.range(of: marker)
        let manager = try require(table.layoutManager, "Missing TextKit table layout")
        let container = try require(table.textContainer, "Missing TextKit table container")
        manager.ensureLayout(forCharacterRange: range)
        let glyph = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyph, in: container)
        let origin = table.textContainerOrigin
        let middle = table.convert(NSPoint(x: origin.x + box.midX, y: origin.y + box.midY), to: nil)
        return try require(NSEvent.mouseEvent(with: .leftMouseDown, location: middle, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                           "Could not make a local AppKit click")
    }
    private static func until(_ label: String, ready: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 7)
        while !ready() {
            try check(Date() < deadline, "Timed out \(label)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    private static func require<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(errorDescription: label) }
        return value
    }
    private static func check(_ value: Bool, _ label: String) throws {
        if !value { throw Failure(errorDescription: label) }
    }
}
