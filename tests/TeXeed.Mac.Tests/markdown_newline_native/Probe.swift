import AppKit
import Darwin

@MainActor private final class MarkdownProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func order(_ place: OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let samples = try await (CommandLine.arguments.contains("--windows-fixtures") ? compareWindowsFixtures(app) : run(app))
                let data = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--before")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let original = try Data(contentsOf: file)
        let bom = Data([0xEF, 0xBB, 0xBF])
        let authored = try need(String(data: original.dropFirst(bom.count), encoding: .utf8), "Missing UTF-8 fixture")
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 1100, height: 760),
                                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.openMarkdownIndentFixture(file.path)
        let workspace: WorkspaceView = try await until("standalone Markdown document") {
            guard window.representedURL?.path == file.path else { return nil }
            return views(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }
        let editor = workspace.editor
        let textView = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing actual Markdown editor")
        try check(editor.isPresentingMarkdown && exact(textView.string, authored), "The native document did not retain its exact original source")
        let menus = NSApp.mainMenu
        if CommandLine.arguments.contains("--paragraphs") {
            return try await paragraphKeys(editor, window: window, baseline: baseline)
        }
        let returnKey = try key(36, "\r", window: window)
        let switchKey = try key(44, "/", modifiers: .command, window: window)
        func switchMode(_ live: Bool) throws {
            try check(menus?.performKeyEquivalent(with: switchKey) == true && editor.isPresentingMarkdown == live,
                      "The command-slash key did not switch the same Markdown document")
            try check(window.firstResponder === textView, "Mode change moved focus to a different editor")
        }
        func save(_ expected: String) async throws {
            let files = menus?.item(withTitle: "文件")?.submenu
            files?.update()
            let save = try need(files?.item(withTitle: "保存"), "Missing actual document Save")
            try check(NSApp.sendAction(try need(save.action, "Missing Save action"), to: save.target, from: save),
                      "The document save action did not run")
            _ = try await until("matching saved UTF-8 BOM and line endings") {
                try Data(contentsOf: file) == bom + Data(expected.utf8) ? true : nil
            }
        }
        func diskEquals(_ data: Data) throws -> Bool { try Data(contentsOf: file) == data }
        func ready(_ fragment: String) async throws {
            let storage = try need(textView.layoutManager, "Missing AppKit layout manager")
            _ = try await until("layout glyphs at " + fragment) { () -> Bool? in
                let range = (textView.string as NSString).range(of: fragment)
                guard range.location != NSNotFound else { return nil }
                storage.ensureLayout(forCharacterRange: range)
                return storage.isValidGlyphIndex(storage.glyphIndexForCharacter(at: range.location)) ? true : nil
            }
        }

        try await ready("子项")
        try await waitForMarkdownLayout(editor, view: textView)
        let childEnd = NSMaxRange((authored as NSString).range(of: "  - 子项"))
        let caretBefore = NSRange(location: childEnd, length: 0)
        try check(window.makeFirstResponder(textView), "Could not focus the original document")
        textView.setSelectedRange(caretBefore)
        let nativeEOL = "\r\n"
        let indent = CommandLine.arguments.contains("--indent-only") ? "  " : "  - "
        let insert = nativeEOL + indent
        let afterReturn = (authored as NSString).replacingCharacters(in: caretBefore, with: insert)
        let caretAfter = NSRange(location: childEnd + insert.utf16.count, length: 0)
        let startBytes = mallocBytes()
        let started = DispatchTime.now().uptimeNanoseconds
        textView.keyDown(with: returnKey)
        try check(exact(textView.string, afterReturn) && textView.selectedRange() == caretAfter,
                  "Live Return lost the line ending, indentation or caret: \(String(reflecting: textView.string)), \(textView.selectedRange())")
        // Include the delayed reparse and glyph refresh in the measurement.
        try await waitForMarkdownLayout(editor, view: textView)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        let liveBytes = mallocBytes() - startBytes
        let controls = views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let timing: [String: Any] = ["baseline": baseline, "inPlaceNewline": insert, "caretBefore": caretBefore.location,
            "caretAfter": caretAfter.location, "millisecondsThroughTextAndLayout": elapsed,
            "netLiveMallocBytes": liveBytes, "visibleSourceControls": controls]
        if CommandLine.arguments.contains("--measure") {
            return timing.merging(["otherEditors": try checkOtherEditors()]) { _, value in value }
        }
        let undo = try need(textView.undoManager, "Missing shared document undo")
        undo.undo()
        try check(exact(textView.string, authored) && (baseline || textView.selectedRange() == caretBefore),
                  "One undo did not restore the original text and caret")
        undo.redo()
        try check(exact(textView.string, afterReturn) && (baseline || textView.selectedRange() == caretAfter),
                  "One redo did not restore the complete newline and indent")
        let inserted = CommandLine.arguments.contains("--indent-only") ? "- 新子项" : "新子项"
        textView.insertText(inserted, replacementRange: caretAfter)
        let firstSaved = (afterReturn as NSString).replacingCharacters(in: caretAfter, with: inserted)
        try check(try exact(textView.string, firstSaved) && diskEquals(original),
                  "Editing the nested list changed the file before Save")
        try await save(firstSaved)
        let firstBytes = bom + Data(firstSaved.utf8)

        try switchMode(false)
        let mixed = (firstSaved as NSString).range(of: "混排")
        try check(mixed.location != NSNotFound, "Missing mixed Tab and space line")
        textView.setSelectedRange(mixed)
        let replacement = baseline ? "\n" : "\r\n \t  "
        let replacedRange = NSRange(location: mixed.location, length: mixed.length + (baseline ? 0 : 3))
        let afterMixed = (firstSaved as NSString).replacingCharacters(in: replacedRange, with: replacement)
        let mixedCaret = NSRange(location: mixed.location + replacement.utf16.count, length: 0)
        textView.keyDown(with: returnKey)
        try check(exact(textView.string, afterMixed) && textView.selectedRange() == mixedCaret,
                  "Raw mode Return lost mixed Tab whitespace, selection replacement or the caret: \(String(reflecting: textView.string))")
        try await Task.sleep(for: .milliseconds(20))
        try switchMode(true)
        try await waitForMarkdownLayout(editor, view: textView)
        let beforeUndo = textView.string
        undo.undo()
        try check(exact(textView.string, firstSaved),
                  "Undo after mode switch. Before: \(String(reflecting: beforeUndo)). After: \(String(reflecting: textView.string))")
        if !baseline { try check(textView.selectedRange() == mixed, "Undo did not restore the exact selected text range") }
        undo.redo()
        let mixedRedo = baseline ? mixedCaret : NSRange(location: mixed.location, length: 2)
        try check(exact(textView.string, afterMixed) && textView.selectedRange() == mixedRedo,
                  "Redo after switching mode lost the atomic newline or its selection")
        try check(try diskEquals(firstBytes), "Raw selection replacement wrote before the second Save")
        try await save(afterMixed)

        let table: MarkdownNativeTable = try await until("native table in the same project") {
            views(editor).compactMap { $0 as? MarkdownNativeTable }.first
        }
        let tableText = try need(views(table).compactMap { $0 as? NSTextView }.first, "Missing read-only native table")
        let cell = (tableText.string as NSString).range(of: "cell-A")
        let screen = tableText.firstRect(forCharacterRange: cell, actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        let click = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                             "Could not create the cell click")
        tableText.mouseDown(with: click)
        let input = try need(window.firstResponder as? NSTextView, "The cell did not focus its original native input")
        try check(input !== textView && input.string == "cell-A", "The ordinary Return handler took the cell focus")
        input.keyDown(with: returnKey)
        _ = try await until("table Return restores document focus") { window.firstResponder === textView ? true : nil }
        try check(exact(textView.string, afterMixed), "Returning from the native cell inserted a source newline")
        let boundaries = try checkOtherEditors()
        if !baseline { try await checkLiveKeys() }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && app.activationPolicy() == .prohibited,
                  "The test changed the foreground")
        return ["baseline": baseline, "inPlaceNewline": insert, "rawSelectionReplacement": replacement,
                "caretBefore": caretBefore.location, "caretAfter": caretAfter.location,
                "modeSwitch": true, "undoRedo": true, "bothSaveStages": true, "tableExit": true, "otherEditors": boundaries,
                "millisecondsThroughTextAndLayout": elapsed, "netLiveMallocBytes": liveBytes, "visibleSourceControls": controls]
    }

    private static func compareWindowsFixtures(_ app: NSApplication) async throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let beforeRedo = CommandLine.arguments.contains("--redo-before")
        let bom = Data([0xef, 0xbb, 0xbf])
        let fixtures = [
            ("A", "- 父项\r\n  - 子项\r\n\r\n末行\r\n", "子项", "- 父项\r\n  - 子项\r\n  - 新子项\r\n\r\n末行\r\n"),
            ("B", "上段\r\n\t  混合缩进\r\n结束准则\r\n", "混合", "上段\r\n\t  \r\n\t  缩进\r\n结束准则\r\n"),
            ("B-LF", "上段\n\t  混合缩进\n结束准则\n", "混合", "上段\n\t  \n\t  缩进\n结束准则\n")
        ]
        var data: [String: Any] = [:]
        for (name, original, mark, expected) in fixtures {
            let file = folder.appendingPathComponent(name + ".md")
            let authored = bom + Data(original.utf8)
            let exported = bom + Data(expected.utf8)
            try check(try Data(contentsOf: file) == authored, "Wrong Windows fixture " + name)
            let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 1100, height: 760),
                                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.alphaValue = 0
            let delegate = AppDelegate(window: window)
            delegate.openMarkdownIndentFixture(file.path)
            let editor: SourceEditor = try await until("Windows fixture " + name) {
                guard window.representedURL?.path == file.path else { return nil }
                return views(window.contentView).compactMap { $0 as? WorkspaceView }.first?.editor
            }
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing native Markdown text")
            window.makeFirstResponder(view)
            let keyModifiers: NSEvent.ModifierFlags = name == "A" ? [] : .shift
            let enter = try key(36, "\r", modifiers: keyModifiers, window: window)
            let toggle = try key(44, "/", modifiers: .command, window: window)
            let target = (original as NSString).range(of: mark)
            var redo: [String: Any] = [:]
            if name == "A" {
                try await waitForMarkdownLayout(editor, view: view)
                view.setSelectedRange(NSRange(location: NSMaxRange(target), length: 0))
                view.keyDown(with: enter)
                view.insertText(CommandLine.arguments.contains("--redo-before") ? "- 新子项" : "新子项", replacementRange: view.selectedRange())
                try check(app.mainMenu?.performKeyEquivalent(with: toggle) == true && !editor.isPresentingMarkdown,
                          "The A capture could not inspect the source")
            } else {
                try check(app.mainMenu?.performKeyEquivalent(with: toggle) == true && !editor.isPresentingMarkdown,
                          "The B capture did not enter source mode")
                view.setSelectedRange(target)
                view.keyDown(with: enter)
                let afterReturn = view.selectedRange()
                let undo = try need(view.undoManager, "Missing document undo for B")
                undo.undo()
                try check(exact(view.string, original) && view.selectedRange() == target,
                          "Undo did not restore B's original selection and byte content")
                let beforeBytes = mallocBytes()
                let start = DispatchTime.now().uptimeNanoseconds
                undo.redo()
                editor.layoutSubtreeIfNeeded()
                if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let bytes = mallocBytes() - beforeBytes
                let controls = views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                let delimiter = name == "B-LF" ? "\n" : "\r\n"
                let selected = view.selectedRange()
                let expected = beforeRedo ? afterReturn : NSRange(location: target.location, length: delimiter.utf16.count)
                try check(selected == expected, "Redo restored \(selected), expected \(expected)")
                let selectedText = (view.string as NSString).substring(with: selected)
                try check(selectedText == (beforeRedo ? "" : delimiter), "Redo selected text outside the line break")
                let activeEnd = NSMaxRange(selected)
                if !beforeRedo {
                    view.keyDown(with: try key(124, "\u{F703}", window: window))
                    try check(view.selectedRange() == NSRange(location: activeEnd, length: 0),
                              "A right arrow did not collapse the line break selection at its right end")
                }
                redo = ["rangeUTF16": [selected.location, selected.length], "activeEndUTF16": activeEnd,
                        "selectedText": selectedText, "rightArrowCaretUTF16": view.selectedRange().location,
                        "millisecondsThroughLayout": elapsed, "netLiveMallocBytes": bytes, "visibleSourceControls": controls]
            }
            try check(try exact(view.string, expected) && Data(contentsOf: file) == authored,
                      "The native edit did not leave the expected document and original on-disk bytes for " + name)
            let files = app.mainMenu?.item(withTitle: "文件")?.submenu
            files?.update()
            let save = try need(files?.item(withTitle: "保存"), "Missing real Save command")
            try check(NSApp.sendAction(try need(save.action, "Missing Save selector"), to: save.target, from: save),
                      "Could not save Windows fixture " + name)
            _ = try await until("the exact Windows saved bytes for " + name) {
                try Data(contentsOf: file) == exported ? true : nil
            }
            data[name] = ["savedUTF8BOM": true, "savedLineEnding": name == "B-LF" ? "LF" : "CRLF",
                          "after": expected, "caret": view.selectedRange().location,
                          "sourceSelectionUTF16": [target.location, target.length], "redo": redo]
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "The compatibility fixtures changed the foreground")
        return data
    }

    private static func checkOtherEditors() throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4300, y: 30, width: 640, height: 380),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        let original = "  One\n    Two"
        editor.openDocument(path: "/fixture/unchanged.tex", text: original)
        func currentTextView() throws -> NSTextView {
            try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing auxiliary source text view")
        }
        let tex = try currentTextView()
        window.makeFirstResponder(tex)
        let keyEvent = try key(36, "\r", window: window)
        tex.setSelectedRange(NSRange(location: 5, length: 0))
        tex.keyDown(with: keyEvent)
        try check(exact(tex.string, "  One\n\n    Two"), "Markdown Return changed regular TeX Return")
        editor.text = original
        tex.setSelectedRange(NSRange(location: 5, length: 0))
        let last = (original as NSString).length - 1
        let screen = tex.firstRect(forCharacterRange: NSRange(location: last, length: 1), actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.maxX - 0.5, y: screen.midY))
        func optionClick(_ type: NSEvent.EventType) throws -> NSEvent {
            try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .option, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                "Missing multi-caret pointer")
        }
        tex.mouseDown(with: try optionClick(.leftMouseDown))
        tex.mouseUp(with: try optionClick(.leftMouseUp))
        try check(editor.probeAdditionalCarets, "The regular TeX editor did not create its additional caret")
        tex.keyDown(with: keyEvent)
        try check(exact(tex.string, "  One\n  \n    Two\n    "), "Markdown Return changed TeX multi-caret text: \(tex.string)")

        editor.openDocument(path: "/fixture/composition.md", text: "  稿")
        let markdown = try currentTextView()
        window.makeFirstResponder(markdown)
        markdown.setSelectedRange(NSRange(location: 3, length: 0))
        markdown.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: markdown.selectedRange())
        try check(markdown.hasMarkedText(), "The native Markdown input did not create marked text")
        markdown.keyDown(with: keyEvent)
        return ["texSingle": true, "texMultiple": true, "compositionResult": markdown.string,
                "compositionRetainedMark": markdown.hasMarkedText()]
    }

    private static func paragraphKeys(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let timing = CommandLine.arguments.contains("--measure")
        let controls = { views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count }
        let keys: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}", 51: "\u{7f}", 117: "\u{f728}"]
        var records = [[String: Any]]()
        for count in 1...5 {
            let newline = count.isMultiple(of: 2) ? "\r\n" : "\n"
            let text = "甲乙" + String(repeating: newline, count: count + 1) + "丙丁"
            editor.openDocument(path: "/fixture/gap-\(count).md", text: text)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing gap view")
            _ = window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            let manager = try need(view.layoutManager, "Missing layout")
            let container = try need(view.textContainer, "Missing text container")
            let unit = newline.utf16.count
            let target = text.utf16.count - 2
            func place(_ offset: Int) { view.setSelectedRange(NSRange(location: offset, length: 0)) }
            func press(_ code: UInt16) throws {
                view.keyDown(with: try key(code, keys[code]!, window: window))
            }
            func frame(_ offset: Int) -> NSRect {
                manager.ensureLayout(for: container)
                return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            }
            place(2)
            let heights = ([0] + (1...count).map { 2 + $0 * unit } + [target]).map { frame($0).height }
            let expected = [2] + (count > 2 ? (2..<count).map { 2 + $0 * unit } : []) + [target]
            let bytes = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            var stops = [2]
            for pass in 0..<(timing ? 10 : 1) {
                place(2)
                for code: UInt16 in [124, 123] {
                    for _ in 1..<expected.count {
                        try press(code)
                        if pass == 0 { stops.append(view.selectedRange().location) }
                    }
                }
            }
            editor.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let delta = mallocBytes() - bytes
            records.append(["blankLines": count, "heights": heights, "stops": stops, "milliseconds": elapsed,
                            "netLiveMallocBytes": delta, "controls": controls()])
            if baseline { continue }
            try check(stops == expected + expected.dropLast().reversed(), "Gap \(count) stops \(stops), expected \(expected)")
            try check(heights == [27] + (1...count).map { $0 == 1 || $0 == count ? CGFloat(24) : 27 } + [27],
                      "Gap \(count) heights \(heights)")
            if timing { continue }
            for index in 1...count {
                let offset = 2 + index * unit
                let y = frame(offset).midY + view.textContainerOrigin.y
                let point = view.convert(NSPoint(x: view.textContainerOrigin.x + 7, y: y), to: nil)
                func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
                    try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing mouse event")
                }
                place(0)
                NSApp.postEvent(try pointer(.leftMouseUp), atStart: true)
                view.mouseDown(with: try pointer(.leftMouseDown))
                let destination = index == 1 ? 2 : index == count ? target : offset
                try check(view.selectedRange().location == destination, "Click \(count) row \(index) got \(view.selectedRange()) wanted \(destination)")
            }
            place(1)
            try press(125)
            try check(view.selectedRange().location == (count > 2 ? expected[1] : target + 1), "Down \(count) \(view.selectedRange())")
            place(target + 1)
            try press(126)
            try check(view.selectedRange().location == (count > 2 ? expected[expected.count - 2] : 1), "Up \(count) \(view.selectedRange())")
            editor.toggleMarkdownPresentation()
            place(2 + unit)
            editor.toggleMarkdownPresentation()
            try check(view.selectedRange().location == 2 && view.string == text, "Mode gap \(count)")
            if count > 2 {
                place(expected[1])
                editor.toggleMarkdownPresentation()
                editor.toggleMarkdownPresentation()
                try check(view.selectedRange().location == expected[1], "Mode lost empty paragraph")
            }
            for backward in [true, false] {
                let origin = backward ? target : 2
                place(origin)
                try press(backward ? 51 : 117)
                let remaining = count < 3 ? 0 : count == 3 ? 2 : count
                let joined = "甲乙" + String(repeating: newline, count: remaining) + "丙丁"
                try check(exact(view.string, joined), "Join \(count) back=\(backward) got \(String(reflecting:view.string))")
                view.undoManager?.undo()
                try check(exact(view.string, text) && view.selectedRange().location == origin, "Undo gap \(count)")
            }
        }
        if !baseline && !timing {
            let text = "甲\n\n~~~\nx\n~~~\n\n乙"
            editor.openDocument(path: "/fixture/edge.md", text: text)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing edge view")
            _ = window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            for offset in [2, text.utf16.count - 2] {
                let range = NSRange(location: offset, length: 0)
                view.setSelectedRange(range)
                view.insertText("新段", replacementRange: range)
                try check(view.string == (text as NSString).replacingCharacters(in: range, with: "\n新段\n") &&
                          view.selectedRange().location == offset + 3, "Code edge \(offset) \(String(reflecting:view.string))")
                view.undoManager?.undo()
                try check(view.string == text && view.selectedRange() == range, "Code edge undo")
                try await waitForMarkdownLayout(editor, view: view)
            }
        }
        return ["paragraphs": records]
    }

    private static func checkLiveKeys() async throws {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 900, height: 660),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        let cases: [(String, String, UInt16, NSEvent.ModifierFlags)] = [
            ("甲│乙\n", "甲\n\n│乙\n", 36, []),
            ("甲│\n\n\n乙", "甲\n\n│\n\n乙", 36, []),
            ("- [x] 甲\n  Z\n  Q│乙", "- [x] 甲\n  Z\n  Q\n- [ ] │乙", 36, []),
            ("> - 正文│\n", "> - 正文\n>   │\n", 36, .shift),
            ("999999999. a│\n", "999999999. a\n1. │\n", 36, []),
            ("甲│乙\n", "甲\n│乙\n", 36, .shift),
            ("## 甲│乙\n", "## 甲\n\n## │乙\n", 36, .shift),
            ("9) 一│二\n", "9) 一\n10) │二\n", 36, []),
            ("- [x] 好│\n", "- [x] 好\n- [ ] │\n", 36, []),
            ("- [x] 好│\n", "- [x] 好\n  │\n", 36, .shift),
            ("- 甲\n- │", "- 甲\n│", 36, []),
            ("10. a\n11. b│\n    - c\n      1. d\n        * e\n尾", "10. a\n    1. b│\n       - c\n         1. d\n           * e\n尾", 48, []),
            ("10. a\n    1. b│\n       - c", "10. a\n11. b│\n    - c", 48, .shift),
            ("$$│\n", "$$\n│\n$$\n", 36, []),
            ("\\[│\\]\n", "\\[\n│\n\\]\n", 36, []),
            ("~~~swift│\n", "~~~swift\n│\n~~~\n", 36, []),
            ("~~~\n- a│\n~~~", "~~~\n- a\n│\n~~~", 36, [])
        ]
        let source = "## 标题文字\n\n~~~swift\nlet value = 1\n~~~\n\n尾"
        editor.openDocument(path: "/fixture/visibility.md", text: source)
        let body = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing live body")
        window.makeFirstResponder(body)
        try await waitForMarkdownLayout(editor, view: body)
        let manager = try need(body.layoutManager, "Missing layout")
        func hidden(_ offset: Int) -> Bool {
            manager.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
            return manager.propertyForGlyph(at: manager.glyphIndexForCharacter(at: offset)).contains(.null)
        }
        body.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        try await until("inactive heading") { hidden(0) ? true : nil }
        try check(!hidden((source as NSString).range(of: "~~~").location) &&
                  !hidden((source as NSString).range(of: "~~~", options: .backwards).location), "Hidden code fences")
        body.setSelectedRange(NSRange(location: 6, length: 0))
        try await until("heading at text caret") { !hidden(0) ? true : nil }
        for (index, sample) in cases.enumerated() {
            let (input, output, code, modifiers) = sample
            let original = input.replacingOccurrences(of: "│", with: "")
            let expected = output.replacingOccurrences(of: "│", with: "")
            let start = NSRange(location: (input as NSString).range(of: "│").location, length: 0)
            let end = NSRange(location: (output as NSString).range(of: "│").location, length: 0)
            editor.openDocument(path: "/fixture/keys-\(index).md", text: original)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing editor")
            window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            view.setSelectedRange(start)
            view.keyDown(with: try key(code, code == 36 ? "\r" : modifiers.isEmpty ? "\t" : "\u{19}", modifiers: modifiers, window: window))
            try check(exact(view.string, expected) && view.selectedRange() == end,
                      "Case \(index) got \(String(reflecting: view.string)) \(view.selectedRange()), expected \(output)")
            let undo = try need(view.undoManager, "Missing undo")
            undo.undo()
            try check(exact(view.string, original) && view.selectedRange() == start, "Undo failed for \(index)")
            undo.redo()
            try check(exact(view.string, expected) && view.selectedRange() == end, "Redo failed for \(index)")
            if input == "- 甲\n- │" {
                view.insertText("乙", replacementRange: end)
                try check(view.string == "- 甲\n\n乙", "List exit lost its separator")
                undo.undo()
                try check(view.string == expected && view.selectedRange() == end, "List exit undo failed")
                view.insertText("丙\n丁", replacementRange: end)
                try check(view.string == "- 甲\n\n丙\n丁", "List exit history lost its pending separator")
            }
        }
    }

    private static func waitForMarkdownLayout(_ editor: SourceEditor, view: NSTextView) async throws {
        // The native presentation debounces parse requests. Its completed layout is the readiness witness.
        _ = try await until("updated Markdown layout") { () -> Bool? in
            editor.layoutSubtreeIfNeeded()
            return editor.probeMarkdownLayoutReady && view.layoutManager != nil ? true : nil
        }
    }

    private static func until<T>(_ reason: String, _ read: () throws -> T?) async throws -> T {
        for _ in 0..<250 {
            if let result = try read() { return result }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw Failure(errorDescription: "Timed out waiting for " + reason)
    }

    private static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Failure(errorDescription: reason) }
    }

    private static func exact(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(views)
    }

    private static func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) throws -> NSEvent {
        try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code), "Missing native key event")
    }

    private static func mallocBytes() -> Int {
        var sample = malloc_statistics_t()
        malloc_zone_statistics(nil, &sample)
        return sample.size_in_use
    }
}
