import AppKit
import Darwin

private let currencySuite = ProcessInfo.processInfo.environment["TEXEED_CURRENCY_SUITE"] ?? UUID().uuidString
let currencyProbeDefaults = UserDefaults(suiteName: currencySuite)!

private final class EquationWheelEvent: NSEvent {
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { nil }
    var point = NSPoint.zero
    var dx: CGFloat = 0
    override var locationInWindow: NSPoint { point }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { 0 }
}

@MainActor private final class MarkdownProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func order(_ place: OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        if CommandLine.arguments.contains("--reopen-currency") {
            let view = AIComposer()
            view.insertText("￥", replacementRange: NSRange(location: 0, length: 0))
            currencyProbeDefaults.removePersistentDomain(forName: currencySuite)
            exit(view.string == "$" ? 0 : 3)
        }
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
        if CommandLine.arguments.contains("--table-size") {
            return try await tableSize(editor, window: window, delegate: delegate, view: textView, baseline: baseline)
        }
        if CommandLine.arguments.contains("--local-links") {
            defer { withExtendedLifetime(delegate) {} }
            return try await localLinks(workspace, window: window, file: file, delegate: delegate, baseline: baseline)
        }
        let menus = NSApp.mainMenu
        if CommandLine.arguments.contains(where: { $0 == "--repair-picture" || $0 == "--picture-upward" || $0.hasPrefix("--continuation") || $0.hasPrefix("--listed") || $0.hasPrefix("--guides") || $0.hasPrefix("--web") || $0.hasPrefix("--pictures") || $0.hasPrefix("--transfer") }) { return try await pictureInput(baseline: baseline) }
        if CommandLine.arguments.contains("--boundary-nested") {
            return try await nestedBoundary(editor, window: window, baseline: baseline)
        }
        if CommandLine.arguments.contains("--boundary") || CommandLine.arguments.contains("--boundary-warm") {
            return try await boundaryKeys(editor, window: window, baseline: baseline)
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--math") || $0 == "--footnote" || $0 == "--word-click" || $0.hasPrefix("--display-") || $0.hasPrefix("--equation-") || $0 == "--inline-edge" || $0 == "--inline-code" || $0 == "--checkbox" }) { return try await mathInput(baseline: baseline) }
        if CommandLine.arguments.contains("--split") { return try await split(baseline: baseline) }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--emphasis") }) {
            return try await emphasis(baseline: baseline)
        }
        if CommandLine.arguments.contains("--pan-table") || CommandLine.arguments.contains("--pan-selection") || CommandLine.arguments.contains("--pan-source") || CommandLine.arguments.contains("--menu") || CommandLine.arguments.contains("--menu-pan") || CommandLine.arguments.contains("--menu-nested") || CommandLine.arguments.contains("--menu-indent") {
            return try await codeMenu(baseline: baseline)
        }
        if CommandLine.arguments.contains("--colors") || CommandLine.arguments.contains("--colors-warm") {
            return try await codeColors(baseline: baseline)
        }
        if CommandLine.arguments.contains("--pairs") || CommandLine.arguments.contains("--pairs-warm") {
            return try await pairKeys(baseline: baseline)
        }
        if CommandLine.arguments.contains("--embedded-tables") || CommandLine.arguments.contains("--table-header") {
            return try await embeddedTables(editor, window: window, baseline: baseline)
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
        if CommandLine.arguments.contains("--currency") || CommandLine.arguments.contains("--currency-off") {
            defer { SourceEditor.menuBoard.releaseGlobally() }
            defer { withExtendedLifetime(delegate) {} }
            let option = "replaceCurrencySymbols"
            let measuring = CommandLine.arguments.contains("--measure")
            let enabled = CommandLine.arguments.contains("--currency") && !baseline
            func setting(_ initial: Bool, _ save: Bool) async throws {
                let item = try need(menus?.item(withTitle: "排版")?.submenu?.item(withTitle: "设置…"), "No settings")
                try check(NSApp.sendAction(try need(item.action, "Missing action"), to: item.target, from: item), "Open settings")
                let sheet = try await until("settings") { window.attachedSheet }
                let buttons = views(sheet.contentView).compactMap { $0 as? NSButton }
                let toggle = try need(buttons.first { $0.accessibilityIdentifier() == "TeXeed.Settings.ReplaceCurrencySymbols" }, "No option")
                try check(toggle.state == (initial ? .on : .off) && !toggle.visibleRect.isEmpty, "Currency switch initial state")
                toggle.performClick(nil)
                try need(buttons.first { $0.title == (save ? "保存" : "取消") }, "No close").performClick(nil)
                _ = try await until("settings close") { window.attachedSheet == nil ? true : nil }
                try await Task.sleep(for: .milliseconds(50))
                try check(currencyProbeDefaults.bool(forKey: option) == (save ? !initial : initial), "Currency persistence")
            }
            let symbols = "￥¥€£₿₩₹＄\u{11FDD}", dollars = String(repeating: "$", count: 9)
            let board = SourceEditor.menuBoard
            board.clearContents()
            board.setString(symbols, forType: .string)
            let host = MarkdownProbeWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
            let composer = AIComposer(frame: host.contentLayoutRect)
            host.contentView = composer
            composer.isRichText = false
            composer.allowsUndo = true
            host.makeFirstResponder(composer)
            if measuring {
                currencyProbeDefaults.set(enabled, forKey: option)
                defer { currencyProbeDefaults.removePersistentDomain(forName: currencySuite) }
                composer.insertText("￥", replacementRange: composer.selectedRange())
                try check(composer.string == (enabled ? "$" : "￥"), "Preference load")
            } else {
                composer.insertText("￥", replacementRange: composer.selectedRange())
                try check(composer.string == "￥", "Currency default")
                if enabled {
                    try await setting(false, false)
                    try await setting(false, true)
                }
            }
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            try await waitForMarkdownLayout(editor, view: textView)
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: authored.utf16.count, length: 0))
            let opened = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            // Compare the same rendered formulas when the older version needs literal dollars.
            let reference = baseline && CommandLine.arguments.contains("--currency")
            let phrase = reference ? ["设", "$", "x", "$", "为整数。"] : ["设", "￥", "x", "€", "为整数。"]
            for _ in 0..<20 {
                for part in phrase { textView.insertText(part, replacementRange: textView.selectedRange()) }
            }
            let sync = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
            try await waitForMarkdownLayout(editor, view: textView)
            textView.displayIfNeeded()
            let total = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
            let net = mallocBytes() - heap
            let count = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let data: [String: Any] = ["milliseconds": opened, "netLiveMallocBytes": heap - initial, "controls": count,
                                       "typeMS": total, "typeBytes": net, "immediateMS": sync]
            let expected = authored + String(repeating: enabled ? "设$x$为整数。" : phrase.joined(), count: 20)
            try check(exact(textView.string, expected) && textView.selectedRange().location == expected.utf16.count, "Live currency \(textView.string.suffix(40))")
            if measuring || !enabled { return data }
            textView.paste(nil)
            try check(exact(textView.string, expected + symbols), "Paste changed currency")
            try await save(expected + symbols)
            editor.toggleMarkdownPresentation()
            textView.setSelectedRange(NSRange(location: 0, length: 2))
            textView.insertText(NSAttributedString(string: "￥x￥"), replacementRange: textView.selectedRange())
            try check(textView.string.hasPrefix("$x$父"), "Raw Markdown currency \(textView.string.prefix(8))")
            let source = SourceEditor(frame: host.contentLayoutRect)
            host.contentView = source
            func open(_ path: String, _ text: String) throws -> NSTextView {
                source.openDocument(path: "/fixture/" + path, text: text)
                let view = try need(views(source).compactMap { $0 as? NSTextView }.first, "Missing source")
                host.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
                return view
            }
            for ext in ["sty", "bib", "cls", "txt", "TeX", "MD", "markdown"] {
                let view = try open("test." + ext, "已有￥")
                let allowed = ["TeX", "MD", "markdown"].contains(ext)
                view.insertText(symbols + "元$😀", replacementRange: view.selectedRange())
                let result = "已有￥" + (allowed ? dollars : symbols) + "元$😀"
                try check(view.string == result, "Source \(ext) \(view.string)")
                view.undoManager?.undo()
                try check(view.string == "已有￥", "Undo \(ext)")
                view.undoManager?.redo()
                try check(view.string == result, "Redo \(ext)")
            }
            let renamed = try open("rename.tex", "")
            source.renameSession("/fixture/rename.tex", to: "/fixture/rename.sty")
            renamed.insertText("£", replacementRange: renamed.selectedRange())
            source.renameSession("/fixture/rename.sty", to: "/fixture/rename.tex")
            renamed.insertText("€", replacementRange: renamed.selectedRange())
            try check(renamed.string == "£$", "Renamed source")
            let tex = try open("multi.tex", "A\nB")
            tex.setSelectedRange(NSRange(location: 1, length: 0))
            let glyph = tex.firstRect(forCharacterRange: NSRange(location: 2, length: 1), actualRange: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = try need(NSEvent.mouseEvent(with: type, location: host.convertPoint(fromScreen: .init(x: glyph.maxX - 0.5, y: glyph.midY)),
                    modifierFlags: .option, timestamp: 0, windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Multi")
                if type == .leftMouseDown { tex.mouseDown(with: e) } else { tex.mouseUp(with: e) }
            }
            try check(source.probeAdditionalCarets, "No additional caret")
            tex.insertText("£", replacementRange: tex.selectedRange())
            try check(tex.string == "A$\nB$", "Multi \(tex.string)")
            tex.setMarkedText("€", selectedRange: NSRange(location: 1, length: 0), replacementRange: tex.selectedRange())
            tex.unmarkText()
            try check(tex.string == "A$$\nB$$", "Multi IME \(tex.string)")
            let blocks = try open("blocks.md", "| A | B |\n| --- | --- |\n| 原文 | B |\n\n```txt\nabc\n```\n\n末尾")
            try await waitForMarkdownLayout(source, view: blocks)
            blocks.setSelectedRange((blocks.string as NSString).range(of: "abc"))
            blocks.insertText("£", replacementRange: blocks.selectedRange())
            try check(blocks.string.contains("\n$\n"), "Code")
            try await waitForMarkdownLayout(source, view: blocks)
            let table = try await until("currency table") { views(source).compactMap { $0 as? MarkdownNativeTable }.first }
            table.focusFirstCell(header: false)
            let cell = try need(host.firstResponder as? NSTextView, "Missing table input")
            cell.selectAll(nil)
            cell.insertText("€", replacementRange: cell.selectedRange())
            try check(cell.string == "$" && blocks.string.contains("| $ |"), "Table \(blocks.string)")
            cell.selectAll(nil)
            try check(cell.readSelection(from: board, type: .string) && cell.string == symbols, "Table paste")
            for view in [composer, AICommentTextView(), currencyRevisionProbe(), NSTextView()] {
                host.contentView = view
                view.isRichText = false
                host.makeFirstResponder(view)
                view.string = "原文￥"
                view.setSelectedRange(NSRange(location: 0, length: 2))
                view.insertText("￥x￥", replacementRange: view.selectedRange())
                if type(of: view) == NSTextView.self {
                    try check(view.string == "￥x￥￥", "Unrelated editor")
                    continue
                }
                try check(view.string == "$x$￥" && view.selectedRange().location == 3, "AI \(type(of: view)) \(view.string)")
                if view === composer {
                    view.undoManager?.undo()
                    try check(view.string == "原文￥", "Undo AI \(view.string)")
                    view.undoManager?.redo()
                    try check(view.string == "$x$￥", "Redo AI")
                }
                view.setSelectedRange(NSRange(location: 1, length: 1))
                view.setMarkedText("€", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                try check(view.hasMarkedText() && view.string == "$€$￥", "Marked text \(view.string)")
                view.insertText("£", replacementRange: view.markedRange())
                try check(view.string == "$$$￥", "IME commit \(view.string)")
                view.setMarkedText("€", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
                view.unmarkText()
                try check(view.string == "$$$$￥", "Unmark \(view.string)")
                view.selectAll(nil)
                try check(view.readSelection(from: board, type: .string) && view.string == symbols, "Paste \(type(of: view)) \(view.string)")
            }
            try check(currencyProbeDefaults.synchronize(), "Settings flush")
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            relaunch.arguments = ["--reopen-currency"]
            try relaunch.run()
            relaunch.waitUntilExit()
            try check(relaunch.terminationStatus == 0, "Currency setting restart")
            try await setting(true, true)
            currencyProbeDefaults.removePersistentDomain(forName: currencySuite)
            host.contentView = composer
            composer.selectAll(nil)
            composer.insertText("￥", replacementRange: composer.selectedRange())
            try check(composer.string == "￥", "Live disable")
            return data
        }


        if CommandLine.arguments.contains("--cells") {
            return try await cellKeys(editor, window: window, baseline: baseline)
        }
        if CommandLine.arguments.contains("--code") {
            return try await codeKeys(editor, window: window, baseline: baseline)
        }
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

    private static func localLinks(_ workspace: WorkspaceView, window: NSWindow, file: URL, delegate: AppDelegate, baseline: Bool) async throws -> [String: Any] {
        func active(_ name: String) async throws -> NSTextView {
            let view: NSTextView = try await until("activate " + name) {
                guard workspace.editor.documentPath?.hasSuffix("/" + name) == true else { return nil }
                return views(workspace.editor).compactMap { $0 as? NSTextView }.first
            }
            try await waitForMarkdownLayout(workspace.editor, view: view)
            return view
        }
        func click(_ view: NSTextView, _ word: String, fraction: CGFloat = 0.5) throws {
            let range = (view.string as NSString).range(of: word)
            try check(range.location != NSNotFound, "Missing " + word)
            view.scrollRangeToVisible(range)
            workspace.layoutSubtreeIfNeeded()
            let manager = try need(view.layoutManager, "layout")
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: try need(view.textContainer, "container"))
            let origin = view.textContainerOrigin
            let point = view.convert(NSPoint(x: origin.x + box.minX + box.width * fraction, y: origin.y + box.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Link event")
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            view.mouseDown(with: try event(.leftMouseDown))
            workspace.layoutSubtreeIfNeeded()
        }
        let name = file.lastPathComponent
        let first = try await active(name)
        let original = first.string
        first.insertText("草稿", replacementRange: NSRange(location: original.utf16.count, length: 0))
        try await waitForMarkdownLayout(workspace.editor, view: first)
        let source = first.string as NSString
        let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
        try click(first, "本篇")
        try await waitForMarkdownLayout(workspace.editor, view: first)
        let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(workspace.editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let heading = source.range(of: "# First Section").location
        if !baseline && !CommandLine.arguments.contains("--measure") {
            try check(first.selectedRange().location == heading, "First prefix match \(first.selectedRange()) vs \(heading)")
            try click(first, "公式")
            try check(first.selectedRange().location == source.range(of: "$$").location, "Formula anchor")
            try click(first, "前缀", fraction: -0.2)
            try check(first.selectedRange().location != heading, "Adjacent space followed link")
            try click(first, "前缀", fraction: 0.04)
            try check(first.selectedRange().location == heading, "Hyphenated prefix")
            try click(first, "越界")
            try click(first, "替身")
            try await Task.sleep(for: .milliseconds(100))
            try check(workspace.editor.documentPath == file.path, "Outside project")
        }
        let bytes2 = mallocBytes(), start2 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<20 {
            first.setSelectedRange(NSRange(location: 0, length: 0))
            try click(first, "本篇")
            try check(first.selectedRange().location == heading, "Repeated heading")
        }
        let repeatMS = Double(DispatchTime.now().uptimeNanoseconds - start2) / 1_000_000
        let repeatBytes = mallocBytes() - bytes2
        let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
        if baseline {
            delegate.probeSelectSource(file.deletingLastPathComponent().appendingPathComponent("child note.md").path)
        } else { try click(first, "跨文件") }
        let second = try await active("child note.md")
        if baseline { workspace.editor.go(toLine: 85) }
        workspace.layoutSubtreeIfNeeded()
        do {
            let target = (second.string as NSString).range(of: "Deep **").location
            try check(second.selectedRange().location == target, "Setext anchor \(second.selectedRange()) vs \(target)")
            let rect = second.firstRect(forCharacterRange: NSRange(location: target, length: 1), actualRange: nil)
            try check(window.frame.intersects(rect), "Offscreen target \(rect)")
        }
        try await Task.sleep(for: .milliseconds(100))
        workspace.layoutSubtreeIfNeeded()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
        let live = mallocBytes() - heap
        let targetControls = views(workspace.editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        if !baseline {
            second.insertText("新增\n\n", replacementRange: NSRange(location: 0, length: 0))
            try await waitForMarkdownLayout(workspace.editor, view: second)
            let child = second.string
            try click(second, "回去")
            let restored = try await active(name)
            try check(exact(restored.string, original + "草稿") && restored.selectedRange().location == heading, "Source draft")
            try click(restored, "跨文件")
            let again = try await active("child note.md")
            try check(exact(again.string, child) && again.selectedRange().location == (child as NSString).range(of: "Deep **").location, "Target draft")
        }
        return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls, "typeMS": duration, "typeBytes": net,
                "repeatMS": repeatMS, "repeatBytes": repeatBytes, "targetControls": targetControls]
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

    private static func pairKeys(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 900, height: 660),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        var serial = 0
        func place(_ marked: String) async throws -> NSTextView {
            serial += 1
            let parts = marked.components(separatedBy: "|")
            editor.openDocument(path: "/fixture/pairs\(serial).md", text: parts.joined())
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Markdown editor")
            window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            view.setSelectedRange(NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0))
            return view
        }
        func expect(_ view: NSTextView, _ marked: String) throws {
            let parts = marked.components(separatedBy: "|")
            let range = NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0)
            try check(exact(view.string, parts.joined()) && view.selectedRange() == range,
                      "Expected \(marked.prefix(80)), got \(view.string.prefix(80)) \(view.selectedRange())")
        }
        func type(_ view: NSTextView, _ chars: String) throws {
            let codes: [Character: UInt16] = ["(":25, ")":29, "[":33, "]":30, "{":33, "}":30, "\"":39, "'":39, "\r":36, "\u{7f}":51]
            for c in chars {
                view.keyDown(with: try key(codes[c] ?? 0, String(c), modifiers: "(){}\"".contains(c) ? .shift : [], window: window))
            }
        }
        if CommandLine.arguments.contains("--pairs-warm") {
            let warm = try await place("~~~js\r\nfunction f() {|}\r\n~~~")
            try type(warm, "\r")
            try await waitForMarkdownLayout(editor, view: warm)
        }
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let first = try await place("~~~js\r\nfunction f() {|}\r\n~~~")
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        let bytes = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        try type(first, "\r")
        try await waitForMarkdownLayout(editor, view: first)
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": typed, "typeBytes": net, "source": first.string]
        if baseline { return data }
        try expect(first, "~~~js\r\nfunction f() {\r\n    |\r\n}\r\n~~~")
        if CommandLine.arguments.contains("--measure") { return data }
        first.undoManager?.undo()
        try check(first.string == "~~~js\r\nfunction f() {}\r\n~~~", "Undo expansion")
        for (language, input, output) in [
            ("js", "function f() {|}", "function f() {\n    |\n}"),
            ("json", "    \"items\": [|]", "    \"items\": [\n        |\n    ]"),
            ("py", "if ok: # note|", "if ok: # note\n    |"),
            ("python", "if ok:\n\tif x:|", "if ok:\n\tif x:\n        |"),
            ("python", "def f():\n    return x|", "def f():\n    return x\n|"),
            ("python", "out = f(a,|", "out = f(a,\n        |"),
            ("python", "if ok:|  run()", "if ok:\n    |run()"),
            ("python", "    # if x:|", "    # if x:\n    |"),
            ("cpp", "void f() {\n    if (ok) { // yes|", "void f() {\n    if (ok) { // yes\n        |"),
            ("c", "f(|)", "f(\n|)"),
            ("js", "const r = /{/;|", "const r = /{/;\n|"),
            ("js", "/* multi\n  if(x) {|", "/* multi\n  if(x) {\n  |"),
            ("js", "if (x) {|old|", "if (x) {\n    |"),
            ("", "\titems = [|]", "\titems = [\n\t|\n\t]"),
            ("text", "  alpha|", "  alpha\n  |"),
        ] {
            let header = "~~~" + language + "\n"
            let view = try await place(header + input + "\n~~~")
            try type(view, "\r")
            try expect(view, header + output + "\n~~~")
        }
        for (input, keys, output) in [
            ("甲| 乙", "(", "甲(|) 乙"), ("甲(|) 乙", "\u{7f}", "甲| 乙"),
            ("Ab|", "((x))", "Ab((x))|"), ("甲|乙|丙", "[", "甲[|乙|]丙"),
            ("- |", "[x](x)", "- [x](x)|"), ("- 正文|", "[x](x)", "- 正文[x](x)|"),
            ("~~~js\nf|;\n~~~", "(", "~~~js\nf(|);\n~~~"),
            ("~~~js\nx = |\n~~~", "\"", "~~~js\nx = \"|\"\n~~~"),
            ("~~~py\nx = \"a|\"\n~~~", "\"", "~~~py\nx = \"a\"|\n~~~"),
            ("~~~js\n|a\nb|\n~~~", "{", "~~~js\n{|a\nb|}\n~~~"),
            ("A|b", "(", "A(|b"), ("甲|，乙", "[", "甲[|，乙"), ("A\\|", "(", "A\\(|"),
            ("甲 $a| + b$ 乙", "(", "甲 $a(| + b$ 乙"), ("甲 [a| b](x) 乙", "(", "甲 [a(| b](x) 乙")
        ] {
            let view = try await place(input)
            try type(view, keys)
            try expect(view, output)
        }
        let erase = try await place("甲| 乙")
        try type(erase, "(\u{7f}")
        try expect(erase, "甲| 乙")
        erase.undoManager?.undo()
        try expect(erase, "甲(|) 乙")
        erase.undoManager?.undo()
        try expect(erase, "甲| 乙")
        let tail = String(repeating: "\r\n\r\n后文 " + String(repeating: "x", count: 90), count: 180)
        for (prefix, keys) in [("正文", "((x))"), ("- 正文", "[x](x)"), ("> 正文", "![a](a.png)"), ("# 正文", "\\(x\\)")] {
            let view = try await place(prefix + "|" + tail)
            try type(view, keys)
            try await waitForMarkdownLayout(editor, view: view)
            try expect(view, prefix + keys + "|" + tail)
        }
        _ = try await place("- 正文[x](x)\n- [x] done\n- [x](x) test\n- 正文[x]|")
        let kinds = editor.probeInlineKinds
        try check(kinds.filter { $0 == "task" }.count == 1 && kinds.filter { $0 == "link" }.count == 2, "Task links \(kinds)")
        return data
    }

    private static func nestedBoundary(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var result: [String: Any] = [:]
        let cases = [
            ("bullet", "- ", "  ", "", "\r\n"), ("quote", "> ", "> ", ">", "\n"),
            ("ordered", "1. ", "   ", "", "\n"), ("deep", "- Parent\n  1. ", "     ", "", "\n"),
            ("double", "> > ", "> > ", "> >", "\r\n"), ("siblings", "- ", "  ", "", "\n"),
            ("digits", "9. ", "    ", "", "\r\n"), ("nested-items", "- Parent\n  1. ", "     ", "", "\n"),
            ("child-table", "- ", "     ", "", "\n"), ("four-level", "- Root\r\n  1. Branch\r\n     - ", "          ", "", "\r\n"),
            ("child-quote", "> ", "> > ", ">", "\n"), ("outer-quote", "> > ", "> ", ">", "\r\n"),
            ("plain-around", "", "> ", "", "\n"), ("quote-around", "> ", "", "", "\r\n")]
        for (name, lead, indent, gap, nl) in cases {
            let (marker, next) = ["siblings": ("- ", "- "), "digits": ("10. ", "11. "),
                "nested-items": ("  2. ", "  3. "), "child-table": ("  1. ", "- "),
                "four-level": ("       1. ", "- "), "child-quote": (indent, "> "), "outer-quote": (indent, "> > "),
                "plain-around": (indent, ""), "quote-around": (indent, "> ")][name] ?? (indent, indent)
            let between = ["siblings", "child-table", "four-level"].contains(name) ? nl : nl + gap + nl
            let continuation = ["digits": "   ", "child-table": "  ", "four-level": "       ", "child-quote": "> ",
                                "quote-around": "> ", "outer-quote": "> > ", "plain-around": ""][name] ?? indent
            let original = "Intro" + nl + nl + lead + "List" + between + marker + "| A | B |" + nl
                + indent + "|---|---|" + nl + indent + "| Alpha | Bravo |" + between + next + "Next" + nl + nl + "End"
            let anchor = (original as NSString).range(of: "List").location + 3
            let initial = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            editor.openDocument(path: "/fixture/nested-\(name).md", text: original)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document")
            func place(_ offset: Int) {
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: offset, length: 0))
            }
            func focused() throws -> NSTextView {
                try need(window.firstResponder as? NSTextView, "No text focus")
            }
            func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .shift) throws {
                let keys: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}", 51: "\u{7f}"]
                try focused().keyDown(with: key(code, keys[code]!, modifiers: flags, window: window))
            }
            func copy() throws -> String {
                board.clearContents()
                let input = try focused()
                _ = input.writeSelection(to: board, types: input.writablePasteboardTypes)
                return board.string(forType: .string) ?? ""
            }
            func undo() async throws {
                editor.undoMarkdownTableEdit(redo: false)
                try await waitForMarkdownLayout(editor, view: view)
                try check(view.string == original, "Joint undo \(view.string)")
            }
            func point(_ text: NSTextView, _ index: Int) -> NSPoint {
                let box = text.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
                return window.convertPoint(fromScreen: NSPoint(x: box.minX + 0.5, y: box.midY))
            }
            func mouse(_ kind: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 1, pressure: 1), "Pointer")
            }
            func table() async throws -> MarkdownNativeTable {
                try await until("\(name) grid") {
                    views(editor).compactMap { $0 as? MarkdownNativeTable }.first { !$0.visibleRect.isEmpty }
                }
            }
            func markerPixels(_ grid: MarkdownNativeTable, phase: String) throws -> [Int] {
                let view = try need(grid.superview as? NSTextView, "Document")
                let rect = view.visibleRect
                let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Bitmap")
                view.cacheDisplay(in: rect, to: bitmap)
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(phase).png"))
                let surface = try need(views(grid).compactMap { $0 as? NSTextView }.first, "Table")
                let range = (surface.string as NSString).range(of: "B")
                let header = view.convert(window.convertFromScreen(surface.firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
                let scale = CGFloat(bitmap.pixelsWide) / rect.width
                func ink(x: CGFloat, width: CGFloat) throws -> ([Int], CGFloat) {
                    let x0 = Int((x - rect.minX) * scale)
                    let y0 = Int((grid.frame.minY - rect.minY) * scale)
                    var pixels = [Int](), rows = [Int]()
                    for y in 0..<Int(32 * scale) {
                        for dx in 0..<Int(width * scale) {
                            guard let color = bitmap.colorAt(x: x0 + dx, y: y0 + y)?.usingColorSpace(.sRGB) else { continue }
                            pixels.append(Int(color.greenComponent * 255))
                            if color.greenComponent > 0.6 { rows.append(y) }
                        }
                    }
                    let first = try need(rows.first, "\(name) \(phase) no ink at \(x) \(grid.frame)")
                    return (pixels, CGFloat(first + rows.last!) / (2 * scale))
                }
                let label = try ink(x: grid.frame.minX - 35, width: 34)
                let title = try ink(x: header.minX, width: header.width)
                try check(abs(label.1 - title.1) <= 2, "\(name) \(phase) marker \(label.1) header \(title.1)")
                return label.0
            }
            place(anchor)
            try await waitForMarkdownLayout(editor, view: view)
            _ = try await table()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            for paste in [false, true] {
                let grid = try await table()
                if marker != indent && !paste { _ = try markerPixels(grid, phase: "idle") }
                grid.focusFirstCell(header: true)
                let field = try focused()
                try check(field.string == "A", "\(name) header")
                field.setSelectedRange(NSRange(location: 1, length: 0))
                try await waitForMarkdownLayout(editor, view: view)
                let bytes = mallocBytes()
                let begin = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<4 { try press(123) }
                let copied = try copy()
                try await waitForMarkdownLayout(editor, view: view)
                let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                let net = mallocBytes() - bytes
                if result.isEmpty {
                    let count = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                    result = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": count,
                              "typeMS": typed, "typeBytes": net, "copied": copied]
                    if baseline { return result }
                }
                try check(copied == "t\r\nA", "\(name) reverse [\(copied)]")
                if CommandLine.arguments.contains("--measure") { return result }
                if marker != indent && !paste { _ = try markerPixels(grid, phase: "editing") }
                try press(124)
                try press(124)
                try check(try copy() == "A", "\(name) retract [\(try copy())]")
                try press(123)
                try press(123)
                if paste {
                    board.clearContents()
                    board.setString("甲\r\n乙", forType: .string)
                    try check(grid.pasteCells(from: board), "\(name) paste")
                } else { try press(51, []) }
                try await waitForMarkdownLayout(editor, view: view)
                let expected = original.replacingOccurrences(of: "List", with: paste ? "Lis甲" + nl + continuation + "乙" : "Lis")
                    .replacingOccurrences(of: "| A |", with: "|  |")
                try check(view.string == expected, "\(name) reverse edit [\(view.string)]")
                try await undo()
            }
            place((original as NSString).range(of: "Next").location)
            try press(123, [])
            let last = try focused()
            try check(last.string == "Bravo", "\(name) enter from Next [\(last.string)]")
            last.setSelectedRange(NSRange(location: 4, length: 0))
            for _ in 0..<4 { try press(124) }
            try check(try copy() == "o\r\nN", "\(name) forward [\(try copy())]")
            last.insertText("X", replacementRange: last.selectedRange())
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == original.replacingOccurrences(of: "Bravo", with: "BravX")
                .replacingOccurrences(of: "Next", with: "ext"), "\(name) forward edit [\(view.string)]")
            try await undo()
            place(anchor)
            for _ in 0..<3 { try press(124) }
            try check(try copy() == "t\r\nA", "\(name) enter [\(try copy())]")
            try press(123)
            try press(123)
            try check(window.firstResponder === view && view.selectedRange() == NSRange(location: anchor, length: 1), "\(name) return \(view.selectedRange()) expected \(anchor),1 body=\(window.firstResponder === view) field=\(try focused().selectedRange())")
            place(anchor)
            let surface = try need(views(try await table()).compactMap { $0 as? NSTextView }.first, "Grid surface")
            let from = point(view, anchor)
            let to = point(surface, (surface.string as NSString).range(of: "B").location)
            NSApp.postEvent(try mouse(.leftMouseUp, to), atStart: true)
            NSApp.postEvent(try mouse(.leftMouseDragged, to), atStart: true)
            view.mouseDown(with: try mouse(.leftMouseDown, from))
            try check(try copy() == "t\r\nA\t", "\(name) drag [\(try copy())]")
            try press(123, [])
            try check(window.firstResponder === view && view.selectedRange() == NSRange(location: anchor, length: 0), "\(name) collapse")
            if name == "siblings" {
                let numbered = "Intro\n\n1. List\n2. | A | B |\n   |---|---|\n   | Alpha | Bravo |\n3. Next\n\nEnd"
                let repeated = numbered.replacingOccurrences(of: "2.", with: "1.").replacingOccurrences(of: "3.", with: "1.")
                editor.openDocument(path: "/fixture/numbers.md", text: numbered)
                let document = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Numbers document")
                window.makeFirstResponder(document)
                func pixels(_ phase: String) async throws -> [Int] {
                    document.setSelectedRange(NSRange(location: 0, length: 0))
                    try await waitForMarkdownLayout(editor, view: document)
                    return try markerPixels(try await table(), phase: phase)
                }
                let expected = try await pixels("numbers")
                let clip = SourceEditor.menuBoard
                defer { clip.releaseGlobally() }
                func replace(_ range: NSRange, with text: String) {
                    document.setSelectedRange(range)
                    clip.clearContents()
                    clip.setString(text, forType: .string)
                    document.paste(nil)
                }
                replace(NSRange(location: 0, length: numbered.utf16.count), with: repeated)
                let same = try await pixels("repeated")
                try check(document.string == repeated && same == expected, "Repeated list numbering")
                replace(NSRange(location: (repeated as NSString).range(of: "1.").location, length: 1), with: "6")
                let changed = try await pixels("changed")
                try check(changed != expected, "List start")
                document.undoManager?.undo()
                let restored = try await pixels("undo")
                try check(document.string == repeated && restored == expected, "Number undo \(document.string)")
                document.undoManager?.undo()
                try await waitForMarkdownLayout(editor, view: document)
                try check(document.string == numbered, "Original numbers")
            }
        }
        result["cases"] = cases.count
        return result
    }

    private static func boundaryKeys(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let original = "Intro\r\n\r\n| Head1 | Head2 | Head3 |\r\n| --- | --- | --- |\r\n| Golf seven | Hotel eight | India nine |\r\n\r\nEnd"
        let length = original.utf16.count
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        editor.openDocument(path: "/fixture/table-boundary.md", text: original)
        let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document")
        func place(_ offset: Int) {
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: offset, length: 0))
        }
        place(4)
        try await waitForMarkdownLayout(editor, view: view)
        let grid: MarkdownNativeTable = try await until("mounted grid") {
            views(editor).compactMap { $0 as? MarkdownNativeTable }.first { !$0.visibleRect.isEmpty }
        }
        let surface = try need(views(grid).compactMap { $0 as? NSTextView }.first, "Grid surface")
        if CommandLine.arguments.contains("--boundary-warm") {
            let box = surface.firstRect(forCharacterRange: (surface.string as NSString).range(of: "Head1"), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: box.midX, y: box.midY))
            let down = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 1, pressure: 1), "Warm click")
            surface.mouseDown(with: down)
            let input = try need(window.firstResponder as? NSTextView, "Cell focus")
            try check(input.string == "Head1", "Warm header")
            input.keyDown(with: try key(36, "\r", window: window))
            place(4)
        }
        func focused() throws -> NSTextView {
            try need(window.firstResponder as? NSTextView, "No text focus")
        }
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .shift) throws {
            let keys: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}", 51: "\u{7f}"]
            try focused().keyDown(with: key(code, keys[code]!, modifiers: flags, window: window))
        }
        func copy() throws -> String {
            board.clearContents()
            let input = try focused()
            _ = input.writeSelection(to: board, types: input.writablePasteboardTypes)
            return board.string(forType: .string) ?? ""
        }
        func undo() async throws {
            editor.undoMarkdownTableEdit(redo: false)
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == original, "Joint undo \(view.string)")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        try press(124)
        let bytes = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        try press(124)
        try press(124)
        let copied = try copy()
        try await waitForMarkdownLayout(editor, view: view)
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": typed, "typeBytes": net, "copied": copied]
        if baseline { return data }
        try check(copied == "o\r\nH" && window.firstResponder !== view, "Entry [\(copied)] \(view.selectedRange())")
        try press(123)
        try press(123)
        try check(window.firstResponder === view && view.selectedRange() == NSRange(location: 4, length: 1), "Return to Intro")
        for _ in 0..<8 { try press(124) }
        try check(try copy() == "o\r\nHead1\tH", "Across headers [\(try copy())]")
        try press(51, [])
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original.replacingOccurrences(of: "Intro", with: "Intr")
            .replacingOccurrences(of: "Head1", with: "").replacingOccurrences(of: "Head2", with: "ead2"),
                  "Delete before \(view.string)")
        try await undo()
        place(length - 2)
        try press(123)
        try press(123)
        try check(try copy() == "India nine\r\nE", "Backward [\(try copy())]")
        try press(123)
        try press(123, [.control, .shift])
        try check(try copy() == "eight\tIndia nine\r\nE", "Word [\(try copy())]")
        try press(124, [.control, .shift])
        try press(124)
        try press(124)
        try check(try copy() == "ndia nine\r\nE", "Retract [\(try copy())]")
        try press(51, [])
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original.replacingOccurrences(of: "India nine", with: "I").replacingOccurrences(of: "End", with: "nd"),
                  "Delete after \(view.string)")
        try await undo()
        place(5)
        try press(124, [])
        try check(try focused().string == "Head1", "Body to header")
        try focused().setSelectedRange(NSRange(location: 1, length: 0))
        for _ in 0..<3 { try press(123) }
        try check(try copy() == "o\r\nH", "Back to Intro [\(try copy())]")
        board.clearContents()
        board.setString("甲\n乙", forType: .string)
        try check(try focused().readSelection(from: board, type: .string), "Body paste")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original.replacingOccurrences(of: "Intro", with: "Intr甲\r\n乙")
            .replacingOccurrences(of: "Head1", with: "ead1") && window.firstResponder === view, "Paste \(view.string)")
        try await undo()
        place(length - 3)
        try press(123, [])
        try check(try focused().string == "India nine", "Body to last cell")
        try focused().setSelectedRange(NSRange(location: 5, length: 0))
        for _ in 0..<7 { try press(124) }
        try check(try copy() == " nine\r\nE", "End copy [\(try copy())]")
        let input = try focused()
        input.insertText("X", replacementRange: input.selectedRange())
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string.contains("IndiaX |") && view.string.hasSuffix("\r\n\r\nnd") && window.firstResponder === input, "End edit \(view.string)")
        try await undo()
        let full = "o\r\nHead1\tHead2\tHead3\r\nGolf seven\tHotel eight\tIndia nine\r\nE"
        for forward in [true, false] {
            place(forward ? 4 : length - 2)
            for _ in 0..<65 {
                try press(forward ? 124 : 123)
                if try copy() == full { break }
            }
            try check(try copy() == full, "Through \(forward) [\(try copy())]")
            try press(51, [])
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == "Intrnd", "Whole-table deletion \(view.string)")
            try await undo()
        }
        place(length - 3)
        try press(123, [])
        try focused().setSelectedRange(NSRange(location: 3, length: 0))
        try press(125)
        try check(try copy() == "ia nine\r\nEnd", "Vertical exit [\(try copy())]")
        try press(126)
        try check(try focused().selectedRange() == NSRange(location: 3, length: 0), "Vertical return \(try focused().selectedRange())")
        for before in [true, false] {
            let origin = before ? 5 : length - 1
            place(origin)
            let down: UInt16 = before ? 125 : 126, up: UInt16 = before ? 126 : 125
            try press(down)
            let entry = try copy()
            try check(before ? entry.hasPrefix("\r\nHe") : entry == "India nine\r\nEn", "Vertical entry [\(entry)]")
            try press(down)
            try check(try copy() == (before ? "\r\nHead1\t" : "Hotel eight\tIndia nine\r\nEn"), "Next vertical [\(try copy())]")
            try press(up)
            try check(try copy() == entry, "Return to entry [\(try copy())]")
            try press(up)
            try check(window.firstResponder === view && view.selectedRange() == NSRange(location: origin, length: 0), "Return to body")
        }
        func point(_ text: NSTextView, _ index: Int) -> NSPoint {
            let box = text.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: box.minX + 0.5, y: box.midY))
        }
        func mouse(_ kind: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 3, clickCount: 1, pressure: 1), "Pointer")
        }
        place(5)
        try press(124, [])
        let field = try focused()
        field.mouseDown(with: try mouse(.leftMouseDown, point(field, 1)))
        field.mouseDragged(with: try mouse(.leftMouseDragged, point(view, 4)))
        field.mouseUp(with: try mouse(.leftMouseUp, point(view, 4)))
        try check(try copy() == "o\r\nH", "Drag to body [\(try copy())]")
        try press(123, [])
        try check(window.firstResponder === view, "Collapse drag")
        let current = try need(views(editor).compactMap { $0 as? MarkdownNativeTable }.first, "Missing grid")
        let restored = try need(views(current).compactMap { $0 as? NSTextView }.first, "Grid surface")
        for through in [false, true] {
            let from = point(view, 4)
            let to = through ? point(view, length - 2) : point(restored, (restored.string as NSString).range(of: "Head1").location + 1)
            NSApp.postEvent(try mouse(.leftMouseUp, to), atStart: true)
            NSApp.postEvent(try mouse(.leftMouseDragged, to), atStart: true)
            view.mouseDown(with: try mouse(.leftMouseDown, from))
            try check(try copy() == (through ? full : "o\r\nH"), "Drag from prose [\(try copy())]")
            try press(123, [])
        }
        return data
    }

    private static func tableSize(_ editor: SourceEditor, window: NSWindow, delegate: AppDelegate,
                                  view: NSTextView, baseline: Bool) async throws -> [String: Any] {
        let original = view.string
        let offset = (original as NSString).range(of: "末行").location + 2
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: offset, length: 0))
        try await waitForMarkdownLayout(editor, view: view)
        let edit = try need(NSApp.mainMenu?.item(withTitle: "编辑")?.submenu, "Edit menu")
        let command = edit.item(withTitle: "插入表格…")
        func choose() async throws -> NSView {
            let sheet: NSWindow = try await until("picker sheet") { window.attachedSheet }
            let picker: NSView = try await until("table size grid") {
                views(sheet.contentView).first { String(describing: type(of: $0)) == "MarkdownTableSize" }
            }
            try await Task.sleep(for: .milliseconds(100))
            return picker
        }
        func show() async throws -> NSView {
            let item = try need(command, "Insert menu item")
            try check(item.keyEquivalent == "t" && item.keyEquivalentModifierMask == .control &&
                delegate.validateMenuItem(item) && !item.isHidden && NSApp.sendAction(item.action!, to: item.target, from: item), "Insert action")
            return try await choose()
        }
        func fields(_ picker: NSView) throws -> [NSTextField] {
            let fields = picker.subviews.compactMap { $0 as? NSTextField }.filter { $0.isEditable }.sorted { $0.frame.minX < $1.frame.minX }
            try check(fields.count == 2, "Size fields")
            return fields
        }
        func set(_ picker: NSView, _ c: String, _ r: String) throws {
            let fields = try fields(picker)
            picker.window?.makeFirstResponder(nil)
            fields[0].stringValue = c
            fields[1].stringValue = r
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: fields[1])
            fields[1].delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: fields[1]))
        }
        func button(_ title: String) throws -> NSButton {
            try need(views(window.attachedSheet?.contentView).compactMap { $0 as? NSButton }.first { $0.title == title }, title)
        }
        func close() async throws {
            _ = try await until("sheet closed") { window.attachedSheet == nil ? true : nil }
            try await Task.sleep(for: .milliseconds(35))
        }
        func click(_ picker: NSView, col: Int, row: Int) throws {
            let sheet = try need(picker.window, "Picker parent")
            let loc = picker.convert(NSPoint(x: col * 40 - 20, y: 242 - row * 21 + 10), to: nil)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: 0,
                    windowNumber: sheet.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Mouse")
            }
            picker.mouseMoved(with: try mouse(.mouseMoved))
            picker.mouseDown(with: try mouse(.leftMouseDown))
            picker.mouseUp(with: try mouse(.leftMouseUp))
        }
        func capture(_ picker: NSView, _ name: String) throws {
            let box = picker.bounds
            let rep = try need(picker.bitmapImageRepForCachingDisplay(in: box), "Picker bitmap")
            picker.cacheDisplay(in: box, to: rep)
            let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
        let picker = baseline ? nil : try await show()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - bytes
        let controls = views(window.attachedSheet?.contentView).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        let blank = "|  |  |  |\r\n| --- | --- | --- |\r\n|  |  |  |\r\n|  |  |  |"
        let expected = (original as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: "\r\n\r\n" + blank)
        if let picker {
            try check(try fields(picker).map(\.stringValue) == ["3", "2"], "Default")
            try capture(picker, "picker")
            try set(picker, "2", "4999")
            try check(try button("确定").isEnabled, "10000 limit")
            try set(picker, "2", "5000")
            try check(try !button("确定").isEnabled, "Oversize")
            try set(picker, "0", "1")
            try check(try !button("确定").isEnabled, "Zero columns")
            try set(picker, "3", "2")
        }
        let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
        if baseline { view.insertText("\r\n\r\n" + blank, replacementRange: view.selectedRange()) }
        else { try button("确定").performClick(nil); try await close() }
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, expected), "Insert \(view.string.debugDescription)")
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000, "typeBytes": mallocBytes() - heap]
        if baseline { return data }
        let input = try need(window.firstResponder as? NSTextView, "Header focus")
        try check(input !== view && input.string.isEmpty, "Header focus")
        if CommandLine.arguments.contains("--measure") { return data }
        input.insertText("题目", replacementRange: input.selectedRange())
        try await waitForMarkdownLayout(editor, view: view)
        let titled = view.string
        try check(titled.contains("| 题目 |  |  |"), "First header")
        func resize() async throws -> NSView {
            let event = try key(0, "a", window: window)
            let item = try need(input.menu(for: event)?.item(withTitle: "表格")?.submenu?.item(withTitle: "调整表格大小…"), "Resize item")
            try check(NSApp.sendAction(item.action!, to: item.target, from: item), "Resize action")
            return try await choose()
        }
        let resizeTool = try need(views(editor).compactMap { $0 as? NSButton }.first { $0.toolTip == "调整表格大小" }, "Resize toolbar")
        resizeTool.performClick(nil)
        let smaller = try await choose()
        try set(smaller, "2", "1")
        try check(smaller.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("删除") }, "Shrink warning")
        try capture(smaller, "shrink")
        try button("取消").performClick(nil)
        try await close()
        try check(exact(view.string, titled) && window.firstResponder === input, "Cancel lost focus or changed document")
        let grid = try await resize()
        try click(grid, col: 2, row: 1)
        try await close()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string.contains("| 题目 |  |\r\n| --- | --- |\r\n|  |  |"), "Resize \(view.string.debugDescription)")
        for state in [titled, expected, original] {
            editor.undoMarkdownTableEdit(redo: false)
            try await waitForMarkdownLayout(editor, view: view)
            try check(exact(view.string, state), "Undo \(view.string.debugDescription)")
        }
        window.makeFirstResponder(view)
        let end = (original as NSString).range(of: "父项").location + 2
        view.setSelectedRange(NSRange(location: end, length: 0))
        editor.toggleMarkdownPresentation()
        edit.delegate?.menuNeedsUpdate?(edit)
        try check(command?.isHidden == true, "Insert visible in source mode")
        editor.toggleMarkdownPresentation()
        try await waitForMarkdownLayout(editor, view: view)
        view.setSelectedRange(NSRange(location: end, length: 0))
        try check(view.performKeyEquivalent(with: key(17, "t", modifiers: .control, window: window)), "Control-T after mode switch")
        let list = try await choose()
        edit.delegate?.menuNeedsUpdate?(edit)
        try check(command?.isHidden == false, "Missing insert command")
        try click(list, col: 2, row: 2)
        try await close()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string.hasPrefix("- 父项\r\n\r\n  |  |  |\r\n  | --- | --- |\r\n  |  |  |\r\n  |  |  |"), "List \(view.string.debugDescription)")
        editor.undoMarkdownTableEdit(redo: false)
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, original), "List undo")
        window.makeFirstResponder(view)
        let anchor = (original as NSString).range(of: "末行").location + 1
        view.setSelectedRange(NSRange(location: anchor, length: 0))
        let middle = try await show()
        try click(middle, col: 1, row: 1)
        try await close()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string.contains("末\r\n\r\n|  |\r\n| --- |\r\n|  |\r\n\r\n行"), "Split paragraph \(view.string.debugDescription)")
        editor.undoMarkdownTableEdit(redo: false)
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, original), "Paragraph undo")
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: anchor, length: 0))
        let stale = try await show()
        view.insertText("改", replacementRange: view.selectedRange())
        let draft = view.string
        try click(stale, col: 1, row: 1)
        try await close()
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, draft) && draft.contains("末改行"), "Stale dialog overwrote the draft")
        return data
    }

    private static func embeddedTables(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let cases: [(String, String, String, String, Int)] = [
            ("> Quoted\n>\n", "> ", ">", "> ", 0),
            ("> > Quoted\n> >\n", "> > ", "> >", "> > ", 0),
            ("- 列表\n\n", "  ", "  ", "  ", 1),
            ("1. 列表\n\n", "   ", "   ", "   ", 1),
            ("- 父项\n  1. 子项\n\n", "     ", "     ", "     ", 2),
            ("- 一级\n  1. 二级\n     - 三级\n       1. 四级\n\n", "          ", "          ", "          ", 4),
            ("", "- ", "  ", "  ", 1), ("", "3. ", "   ", "   ", 1),
            ("", "> - ", ">   ", ">   ", -1), ("", "- > ", "  >", "  > ", -1)
        ]
        var result: [String: Any] = [:]
        let measuring = CommandLine.arguments.contains("--measure")
        if CommandLine.arguments.contains("--table-header") {
            let rows = cases + [("", "", "", "", 0), ("", "1. ", "   ", "   ", 1)]
            for (i, (lead, head, _, prefix, _)) in rows.enumerated() {
                let nl = i % 2 == 0 ? "\r\n" : "\n"
                let doc = ("Intro\n\n" + lead + head + "| A\\|B | C |").replacingOccurrences(of: "\n", with: nl)
                let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
                editor.openDocument(path: "/fixture/header-\(i).md", text: doc)
                let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "No body")
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: doc.utf16.count, length: 0))
                try await waitForMarkdownLayout(editor, view: view)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let live = mallocBytes() - bytes
                let before = DispatchTime.now().uptimeNanoseconds, heap = mallocBytes()
                view.keyDown(with: try key(36, "\r", window: window))
                let immediate = window.firstResponder as? NSTextView
                if !baseline {
                    try check(immediate != nil && immediate !== view && immediate?.string == "", "Header focus \(i) \(view.string.debugDescription)")
                }
                let current = try need(immediate, "Focus")
                current.insertText("新", replacementRange: current.selectedRange())
                try await waitForMarkdownLayout(editor, view: view)
                let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                result = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                          "typeMS": Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000, "typeBytes": mallocBytes() - heap]
                if baseline { return result }
                let blank = doc + nl + prefix + "| --- | --- |" + nl + prefix + "|  |  |"
                try check(exact(view.string, blank.replacingOccurrences(of: "|  |  |", with: "| 新 |  |")), "Header typing \(i) \(view.string.debugDescription)")
                if measuring { return result }
                for expected in [blank, doc] {
                    editor.undoMarkdownTableEdit(redo: false)
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(exact(view.string, expected), "Undo header \(i): \(view.string.debugDescription)")
                }
            }
            for (i, value) in ["~~~\n| a | b |", "    | A | B |", "普通行 | A |", "| A \\|"].enumerated() {
                editor.openDocument(path: "/fixture/not-header-\(i).md", text: value)
                let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Body")
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: value.utf16.count, length: 0))
                try await waitForMarkdownLayout(editor, view: view)
                view.keyDown(with: try key(36, "\r", window: window))
                try await waitForMarkdownLayout(editor, view: view)
                try check(!view.string.contains("---") && window.firstResponder === view, "Unexpected table \(view.string)")
            }
            return result
        }
        for (i, (lead, head, divider, prefix, depth)) in cases.enumerated() {
            let nl = i % 2 == 0 ? "\r\n" : "\n"
            let raw = "Intro\n\n" + lead + head + "| Head1 | Head2 | Head3 |\n" + divider + "| --- | --- | --- |\n" +
                prefix + "| Alpha | Bravo | Charlie |\n" + (depth == 0 ? divider + "\n" + prefix + "End\n" : "") + "\nLast"
            let doc = raw.replacingOccurrences(of: "\n", with: nl)
            let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            editor.openDocument(path: "/fixture/embedded-\(i).md", text: doc)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "No body")
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            try await waitForMarkdownLayout(editor, view: view)
            try await Task.sleep(for: .milliseconds(40))
            editor.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - bytes
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let grids = views(editor).compactMap { $0 as? MarkdownNativeTable }
            let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<6 { view.needsDisplay = true; view.displayIfNeeded() }
            result = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls, "tables": grids.count,
                      "typeMS": Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000, "typeBytes": mallocBytes() - heap]
            if baseline { return result }
            let table = try need(grids.first, "No table \(i): \(doc)")
            let text = try need(views(table).compactMap { $0 as? NSTextView }.first, "No table view")
            let cell = (text.string as NSString).range(of: "Bravo")
            try check(cell.location != NSNotFound && grids.count == 1, "Bad table \(i): \(text.string)")
            if depth >= 0 {
                let base = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
                var expect = base + CGFloat(depth * 36)
                if depth == 0 {
                    let quoted = (doc as NSString).range(of: "Quoted")
                    expect = view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: quoted, actualRange: nil)), from: nil).minX
                }
                try check(abs(table.frame.minX - expect) < 1.1, "Inset \(i) \(table.frame) expected \(expect)")
            }
            if measuring { return result }
            func capture(_ tag: String) throws {
                let rect = view.visibleRect
                let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Bitmap")
                view.cacheDisplay(in: rect, to: bitmap)
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("table-\(i)-\(tag).png"))
            }
            try capture("read")
            let screen = text.firstRect(forCharacterRange: cell, actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
            let click = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Click")
            text.mouseDown(with: click)
            let input = try need(window.firstResponder as? NSTextView, "No cell input")
            try check(input.string == "Bravo", "Bad cell \(i): \(input.string)")
            input.insertText("X", replacementRange: NSRange(location: 5, length: 0))
            try await waitForMarkdownLayout(editor, view: view)
            let revised = doc.replacingOccurrences(of: "Bravo", with: "BravoX")
            try check(exact(view.string, revised), "Edit \(i): \(view.string)")
            input.keyDown(with: try key(36, "\r", modifiers: .control, window: window))
            try await waitForMarkdownLayout(editor, view: view)
            try check(input.string.isEmpty, "New row \(i): \(input.string)")
            input.insertText("新", replacementRange: input.selectedRange())
            try await waitForMarkdownLayout(editor, view: view)
            let expected = revised.replacingOccurrences(of: "Charlie |", with: "Charlie |" + nl + prefix + "| 新 |  |  |")
            try check(exact(view.string, expected), "Insert \(i): \(view.string.debugDescription)")
            try capture("active")
            for step in 0..<3 {
                let target = try need(window.firstResponder as? NSTextView, "Undo focus \(i) \(step)")
                if target === view { editor.undoMarkdownTableEdit(redo: false) }
                else { try check(target.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Undo \(i) \(step)") }
                try await waitForMarkdownLayout(editor, view: view)
                if step == 1 { try check(exact(view.string, revised), "Structure undo \(i): \(view.string)") }
            }
            try check(exact(view.string, doc), "Undo \(i): \(view.string)")
        }
        return result
    }

    private static func cellKeys(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let original = "| A | B |\n| --- | --- |\n| 纸笔 | 前<BR/>后 |\n| " + "\u{60}<br>\u{60}" + " | \\<br> |\n\n末行"
        let bytes = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        editor.openDocument(path: "/fixture/cells.md", text: original)
        let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing editor")
        window.makeFirstResponder(view)
        try await waitForMarkdownLayout(editor, view: view)
        let table: MarkdownNativeTable = try await until("native table in the same project") {
            views(editor).compactMap { $0 as? MarkdownNativeTable }.first
        }
        let tableText = try need(views(table).compactMap { $0 as? NSTextView }.first, "Missing read-only native table")
        let cell = (tableText.string as NSString).range(of: "纸笔")
        let screen = tableText.firstRect(forCharacterRange: cell, actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        let click = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                             "Could not create the cell click")
        tableText.mouseDown(with: click)
        let input = try need(window.firstResponder as? NSTextView, "The cell did not focus its original native input")
        try check(input.string == "纸笔", "Wrong cell \(input.string)")
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - bytes
        let controls = views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--tools") }) || CommandLine.arguments.contains("--structure") || CommandLine.arguments.contains("--range") {
            func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
                let keys: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}",
                    36: "\r", 48: flags == .shift ? "\u{19}" : "\t", 51: "\u{7f}"]
                input.keyDown(with: try key(code, keys[code]!, modifiers: flags, window: window))
            }
            func menu(_ title: String) throws {
                let item = try need(input.menu(for: click)?.item(withTitle: "表格")?.submenu?.item(withTitle: title), title)
                try check(item.isEnabled && NSApp.sendAction(item.action!, to: item.target, from: item), "Unavailable \(title)")
            }
            if CommandLine.arguments.contains("--range") {
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                func copy() throws -> String {
                    board.clearContents()
                    let accepted = input.writeSelection(to: board, types: input.writablePasteboardTypes)
                    if !baseline { try check(accepted, "Range copy") }
                    return board.string(forType: .string) ?? ""
                }
                func undo() async throws {
                    try check(input.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Undo range")
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(view.string == original, "Undo range changed fields \(view.string)")
                }
                input.setSelectedRange(NSRange(location: 1, length: 0))
                let before = mallocBytes()
                let typed = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<3 { try press(124, .shift) }
                let text = try copy()
                try await waitForMarkdownLayout(editor, view: view)
                var data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                    "typeMS": Double(DispatchTime.now().uptimeNanoseconds - typed) / 1_000_000,
                    "typeBytes": mallocBytes() - before, "copied": text]
                if baseline {
                    try check(!text.contains("\t"), "Unexpected cross-cell copy in preceding version")
                    return data
                }
                try check(text == "笔\t前" && board.string(forType: .html)?.contains("<td>前</td>") == true, "Partial copy \(text)")
                try press(123, .shift)
                try check(try copy() == "笔\t", "Contract to boundary")
                try press(124, .shift)
                input.insertText("甲", replacementRange: input.selectedRange())
                try await waitForMarkdownLayout(editor, view: view)
                try check(view.string == original.replacingOccurrences(of: "纸笔 | 前", with: "纸甲 | "), "Replace \(view.string)")
                try await undo()
                try press(48)
                input.setSelectedRange(NSRange(location: 1, length: 0))
                for _ in 0..<3 { try press(123, .shift) }
                try check(try copy() == "笔\t前", "Reverse copy")
                try press(51)
                try check(view.string.contains("| 纸 | <BR/>后 |"), "Delete partial \(view.string)")
                try await undo()
                input.setSelectedRange(NSRange(location: 1, length: 0))
                for _ in 0..<3 { try press(124, .shift) }
                input.setMarkedText("mo", selectedRange: NSRange(location: 2, length: 0),
                                    replacementRange: NSRange(location: NSNotFound, length: 0))
                try check(view.string == original, "Unconfirmed composition changed source")
                input.insertText("墨", replacementRange: NSRange(location: NSNotFound, length: 0))
                try check(view.string.contains("| 纸墨 | <BR/>后 |") && !input.hasMarkedText(), "IME range \(view.string)")
                try await undo()
                try press(48)
                input.setSelectedRange(NSRange(location: 7, length: 0))
                for _ in 0..<3 { try press(124, .shift) }
                try check(try copy() == "后\r\n\u{60}" && board.string(forType: .html) == nil, "Ragged range")
                try press(123)
                try press(48, .shift)
                input.setSelectedRange(NSRange(location: 1, length: 1))
                board.clearContents()
                board.setString("<table><tr><td><b>一</b></td><td>二|</td></tr><tr><td>三</td><td>四</td></tr></table>", forType: .html)
                board.setString("fallback", forType: .string)
                let pasteBytes = mallocBytes()
                let paste = DispatchTime.now().uptimeNanoseconds
                try check(input.readSelection(from: board, type: .html), "Grid paste refused")
                try await waitForMarkdownLayout(editor, view: view)
                data["pasteMS"] = Double(DispatchTime.now().uptimeNanoseconds - paste) / 1_000_000
                data["pasteBytes"] = mallocBytes() - pasteBytes
                try check(view.string.contains("| 纸**一** | 二\\|前<BR/>后 |") && view.string.contains("| 三\u{60}<br>\u{60} | 四\\<br> |")
                    && input.selectedRange().location == 1 && input.string.hasPrefix("四"), "Grid paste \(view.string) \(input.string)")
                try await undo()
                board.clearContents()
                board.setString("<table><tr><td colspan='2'>不可合并</td></tr></table>", forType: .html)
                board.setString("普通", forType: .string)
                input.selectAll(nil)
                try check(input.readSelection(from: board, type: .html) && input.string == "普通", "Plain fallback")
                try await undo()
                try press(36)
                func box(_ word: String) throws -> NSRect {
                    let index = (tableText.string as NSString).range(of: word).location
                    try check(index != NSNotFound, "Missing \(word) \(tableText.string)")
                    let manager = try need(tableText.layoutManager, "Missing table layout")
                    let style = try need(tableText.textStorage?.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle, "Style")
                    let block = try need(style.textBlocks.first as? NSTextTableBlock, "Block")
                    let bounds = manager.boundsRect(for: block, at: manager.glyphIndexForCharacter(at: index), effectiveRange: nil)
                    return tableText.convert(bounds.offsetBy(dx: tableText.textContainerOrigin.x, dy: tableText.textContainerOrigin.y), to: nil)
                }
                func drag(_ from: NSPoint, _ to: NSPoint) throws {
                    func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1), "Drag")
                    }
                    tableText.mouseDown(with: try event(.leftMouseDown, from))
                    tableText.mouseDragged(with: try event(.leftMouseDragged, to))
                    tableText.mouseUp(with: try event(.leftMouseUp, to))
                }
                let a = try box("A"), b = try box("B")
                try drag(.init(x: a.midX, y: a.maxY - 2), .init(x: b.midX, y: b.midY))
                try check(view.string.hasPrefix("| B | A |"), "Drag column \(view.string)")
                try await undo()
                try press(36)
                let r = try box("纸笔"), below = try box("<br>")
                try drag(.init(x: r.minX + 2, y: r.midY), .init(x: below.midX, y: below.midY))
                try check(view.string.hasSuffix("| 纸笔 | 前<BR/>后 |\n\n末行"), "Drag row \(view.string)")
                try await undo()
                try press(36)
                let origin = try box("纸笔"), destination = try box("前")
                try drag(.init(x: origin.minX + 8, y: origin.midY), .init(x: destination.maxX - 14, y: destination.midY))
                let dragged = try copy()
                try check(dragged.contains("纸笔\t前"), "Mouse range \(dragged)")
                return data
            }
            if CommandLine.arguments.contains("--tools-warm") {
                try press(48)
                try press(48, .shift)
                view.displayIfNeeded()
                try await waitForMarkdownLayout(editor, view: view)
            }
            let initial = mallocBytes()
            let begin = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<4 {
                try press(48)
                try check(input.string == "前<BR/>\n后", "Next cell")
                try press(48, .shift)
                try check(input.string == "纸笔", "Previous cell")
            }
            try await waitForMarkdownLayout(editor, view: view)
            var result: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000, "typeBytes": mallocBytes() - initial]
            if CommandLine.arguments.contains("--tools-warm") { return result }
            if baseline { return result }
            if CommandLine.arguments.contains("--tools") {
                func tool(_ label: String) throws -> NSButton {
                    let matches = views(editor).compactMap { $0 as? NSButton }.filter { $0.toolTip == label }
                    let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Tool document")
                    let button = try need(matches.first, "Missing \(label)")
                    let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
                    try check(matches.count == 1 && !button.visibleRect.isEmpty && button.image != nil &&
                              view.hitTest(view.convert(center, to: view.superview)) === button, "Unreachable \(label) \(center)")
                    return button
                }
                let left = try tool("左对齐")
                let bar = try need(left.superview, "Tool host")
                try check(bar.frame.minX == table.frame.minX && bar.frame.width == table.frame.width &&
                          !bar.frame.intersects(table.frame), "Bar \(bar.frame) table \(table.frame)")
                for name in ["居中对齐", "右对齐", "更多表格操作", "删除表格", "调整表格大小"] { _ = try tool(name) }
                let clip = SourceEditor.menuBoard
                defer { clip.releaseGlobally() }
                var opened = [String]()
                let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated {
                        guard let menu = note.object as? NSMenu else { return }
                        opened = menu.items.map(\.title)
                        let dismiss = Timer(timeInterval: 0.025, repeats: false) { _ in
                            MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                        }
                        RunLoop.main.add(dismiss, forMode: .eventTracking)
                    }
                }
                try tool("更多表格操作").performClick(nil)
                NotificationCenter.default.removeObserver(observer)
                try check(opened.contains("复制表格") && opened.contains("在左侧插入列") && window.firstResponder === input,
                          "More menu \(opened)")
                try menu("复制表格")
                try check(clip.string(forType: .string) == original.components(separatedBy: "\n\n")[0], "Table Markdown copy")
                try press(48)
                input.setSelectedRange(NSRange(location: 0, length: 0))
                for _ in 0..<2 { try press(123, .shift) }
                let commands = try need(input.menu(for: click)?.item(withTitle: "表格")?.submenu, "Range menu")
                try check(commands.item(withTitle: "删除第 1 列") != nil && commands.item(withTitle: "删除第 2 行") != nil,
                          "Reverse range target \(commands.items.map(\.title))")
                for (name, marker) in [("左对齐", ":---"), ("居中对齐", ":---:"), ("右对齐", "---:")] {
                    let button = try tool(name)
                    button.performClick(nil)
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(window.firstResponder === input && input.string == "纸笔" &&
                              view.string == original.replacingOccurrences(of: "| --- | --- |", with: "| \(marker) | --- |"),
                              "\(name) target \(view.string)")
                    try check(button.contentTintColor == Palette(dark: true).accent && button.superview === bar, "Highlight \(name)")
                }
                let rect = view.visibleRect
                let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Toolbar bitmap")
                view.cacheDisplay(in: rect, to: bitmap)
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("tools.png"))
                try menu("默认对齐")
                try check(view.string == original, "Reset alignment")
                try press(36)
                try check(bar.superview == nil && window.firstResponder === view, "Tools linger after exit")
                table.focusFirstCell(header: true)
                try check(try tool("左对齐") === left, "Tools recreated")
                try tool("删除表格").performClick(nil)
                try await waitForMarkdownLayout(editor, view: view)
                try check(view.string == "\n\n末行" && bar.superview == nil && window.firstResponder === view, "Delete table")
                editor.undoMarkdownTableEdit(redo: false)
                try await waitForMarkdownLayout(editor, view: view)
                try check(view.string == original, "Undo delete table")
                let pair = "Intro\n\n" + original + "\n\n" + original
                editor.openDocument(path: "/fixture/pair.md", text: pair)
                let document = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Pair document")
                window.makeFirstResponder(document)
                try await waitForMarkdownLayout(editor, view: document)
                let grids: [MarkdownNativeTable] = try await until("Two tables") {
                    let list = views(editor).compactMap { $0 as? MarkdownNativeTable }.sorted { $0.frame.minY < $1.frame.minY }
                    return list.count == 2 ? list : nil
                }
                grids[0].focusFirstCell(header: true)
                let first = try tool("左对齐")
                for grid in grids {
                    grid.focusFirstCell(header: true)
                    try await waitForMarkdownLayout(editor, view: document)
                    let current = try tool("左对齐")
                    try check(current === first && current.superview?.frame.maxY == grid.frame.minY, "Toolbar ownership")
                }
                editor.toggleMarkdownPresentation()
                try check(first.window == nil, "Tools in source mode")
                try check(document.string == pair, "Switch changed source")
                return result
            }
            input.setSelectedRange(NSRange(location: 2, length: 0))
            try press(124)
            try check(input.string == "前<BR/>\n后" && input.selectedRange().location == 0, "Right edge")
            try press(125)
            try check(input.string == "前<BR/>\n后" && input.selectedRange().location >= 7, "Down inside \(input.selectedRange())")
            try press(125)
            try check(input.string == "\\<br>", "Down across cells \(input.string)")
            try press(126)
            try check(input.string == "前<BR/>\n后" && input.selectedRange().location == 8, "Up across cells")
            try press(126, .control)
            try check(input.string == "纸笔", "Reading order")
            input.setSelectedRange(NSRange(location: 0, length: 1))
            let moveStart = DispatchTime.now().uptimeNanoseconds
            let moveBytes = mallocBytes()
            try press(124, .option)
            try await waitForMarkdownLayout(editor, view: view)
            result["moveMS"] = Double(DispatchTime.now().uptimeNanoseconds - moveStart) / 1_000_000
            result["moveBytes"] = mallocBytes() - moveBytes
            try check(input.string == "纸笔" && input.selectedRange() == NSRange(location: 0, length: 1) &&
                      view.string.contains("| B | A |") && view.string.contains("| 前<BR/>后 | 纸笔 |"), "Move column \(view.string)")
            try press(123, .option)
            try check(view.string == original, "Round trip \(view.string)")
            try press(125, .option)
            try check(view.string.hasSuffix("| 纸笔 | 前<BR/>后 |\n\n末行"), "Move row \(view.string)")
            try press(126, .option)
            try check(view.string == original, "Restore row")
            try press(48)
            try press(36, .control)
            try check(input.string.isEmpty && view.string.contains("|  |  |\n"), "Insert row \(view.string)")
            input.insertText("新", replacementRange: input.selectedRange())
            try check(view.string.contains("| 新 |  |"), "New row focus \(view.string)")
            try press(51, [.control, .shift])
            try check(view.string == original, "Delete row")
            try menu("在左侧插入列")
            try check(view.string.contains("|  | A | B |"), "Insert column \(view.string)")
            try check(input.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Undo column")
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == original && input.string.contains("<br>"), "Undo shape \(input.string)")
            try check(input.performKeyEquivalent(with: key(6, "z", modifiers: [.command, .shift], window: window)), "Redo column")
            try await waitForMarkdownLayout(editor, view: view)
            try check(input.string.isEmpty && view.string.contains("|  | A | B |"), "Redo shape")
            try menu("删除列")
            try check(view.string == original, "Remove column")
            try menu("居中对齐")
            try check(view.string.contains("| :---: | --- |"), "Align column")
            try menu("默认对齐")
            try menu("格式化表格源码")
            try check(view.string.contains("前<BR/>后") && view.string.contains("\\<br>"), "Format lost fields")
            try press(48)
            try press(48)
            try check(input.string.isEmpty && view.string.hasSuffix("|  |  |\n\n末行"), "Tab append \(view.string)")
            try menu("删除行")
            try menu("删除表格")
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == "\n\n末行" && window.firstResponder === view, "Delete table \(view.string)")
            return result
        }
        let before = mallocBytes()
        let typed = DispatchTime.now().uptimeNanoseconds
        let literal = CommandLine.arguments.contains("--literal")
        input.insertText(literal ? "甲|乙<br />丙" : "甲|乙\r\n丙", replacementRange: NSRange(location: 0, length: 2))
        try await waitForMarkdownLayout(editor, view: view)
        var data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": Double(DispatchTime.now().uptimeNanoseconds - typed) / 1_000_000, "typeBytes": mallocBytes() - before,
            "savedTag": view.string.contains("甲\\|乙<br />丙")]
        if literal || CommandLine.arguments.contains("--repeat") {
            let resident = mallocBytes()
            let from = DispatchTime.now().uptimeNanoseconds
            for i in 0..<8 {
                input.insertText("甲|乙" + (literal ? "<br />" : "\r\n") + "\(i)",
                                 replacementRange: NSRange(location: 0, length: input.string.utf16.count))
                try await waitForMarkdownLayout(editor, view: view)
            }
            data["repeatMS"] = Double(DispatchTime.now().uptimeNanoseconds - from) / 1_000_000
            data["repeatBytes"] = mallocBytes() - resident
            try check(view.string.contains("甲\\|乙<br />7") || (baseline && !literal), "Repeated writes")
            return data
        }
        if baseline { return data }
        try check(view.string == original.replacingOccurrences(of: "纸笔", with: "甲\\|乙<br />丙"), "Paste \(view.string)")
        try check(input.string == "甲|乙<br />\n丙", "Projected paste \(input.string)")
        try check(input.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Undo")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original && input.string == "纸笔", "Undo \(input.string) \(view.string)")
        input.setSelectedRange(NSRange(location: 1, length: 0))
        input.keyDown(with: try key(36, "\r", modifiers: .shift, window: window))
        try check(input.string == "纸<br />\n笔" && input.selectedRange().location == 8, "Break \(input.string)")
        input.keyDown(with: try key(51, "\u{7f}", window: window))
        try check(input.string == "纸笔" && view.string == original, "Backspace \(input.string)")
        input.insertText("<bR>", replacementRange: NSRange(location: 1, length: 0))
        try check(input.string == "纸<bR>\n笔" && input.selectedRange().location == 6, "Typed tag \(input.string)")
        input.setSelectedRange(NSRange(location: 5, length: 0))
        input.keyDown(with: try key(117, "\u{f728}", window: window))
        try check(input.string == "纸笔" && view.string == original, "Forward delete")
        input.insertText("纸<br />\n墨笔", replacementRange: NSRange(location: 0, length: 2))
        input.keyDown(with: try key(48, "\t", window: window))
        try check(input.string == "前<BR/>\n后", "Tag spelling \(input.string)")
        input.keyDown(with: try key(36, "\r", window: window))
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original.replacingOccurrences(of: "纸笔", with: "纸<br />墨笔"), "Exit \(view.string)")
        try check(tableText.string.contains("纸↵\u{2028}墨笔") && tableText.string.filter { $0 == "↵" }.count == 2,
                  "Table preview \(tableText.string)")
        return data
    }

    private static func pictureInput(baseline: Bool) async throws -> [String: Any] {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4300, y: 50, width: 820, height: 730),
                                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func fixture(_ name: String, width: Int, height: Int = 60) throws -> Data {
            let bitmap = try need(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32), "Fixture bitmap")
            for y in 0..<height {
                for x in 0..<width {
                    let p = bitmap.bitmapData!.advanced(by: (y * width + x) * 4)
                    p[0] = 25; p[1] = UInt8(80 + x * 100 / width); p[2] = 170; p[3] = 255
                }
            }
            let data = try need(bitmap.representation(using: .png, properties: [:]), "PNG")
            try data.write(to: folder.appendingPathComponent(name))
            return data
        }
        let pixels = try fixture("key.png", width: 180)
        let small = CommandLine.arguments.contains("--pictures-small")
        let line = try fixture("line.png", width: small ? 180 : 536)
        var serial = 0
        func open(_ text: String, _ position: Int) async throws -> NSTextView {
            serial += 1
            editor.openDocument(path: folder.appendingPathComponent("case\(serial).md").path, text: text)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "No image editor")
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: position, length: 0))
            try await waitForMarkdownLayout(editor, view: view)
            return view
        }
        func capture(_ view: NSTextView, _ name: String) throws {
            let rect = view.visibleRect
            let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "No picture bitmap")
            view.cacheDisplay(in: rect, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        func click(_ view: NSTextView, _ frame: NSRect, command: Bool = false) throws {
            let point = view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            if CommandLine.arguments.contains("--pictures-blocks") {
                NSApp.postEvent(try need(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                    timestamp: 0.1, windowNumber: window.windowNumber, context: nil, eventNumber: 2,
                    clickCount: 1, pressure: 0), "Release"), atStart: true)
            }
            view.mouseDown(with: try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                modifierFlags: command ? .command : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "Click picture"))
        }
        if CommandLine.arguments.contains("--pictures-blocks") {
            let cases = [("- 列表", "  ", 1), ("1. 列表", "   ", 1), ("- 父项\n  1. 子项", "     ", 2),
                         ("- 一级\n  1. 二级\n     - 三级\n       1. 四级", "          ", 4),
                         ("> 引用", "> ", 0), ("- > 嵌套", "  > ", 0)]
            var data: [String: Any] = [:]
            for (i, (lead, prefix, depth)) in cases.enumerated() {
                let nl = i % 2 == 0 ? "\r\n" : "\n"
                let gap = prefix.contains(">") ? prefix : ""
                let rows = ["Intro", "", lead, gap, prefix + "| A | B |", prefix + "|---|---|", prefix + "| Alpha | Bravo |", gap,
                            prefix + "$$", prefix + "x^2+y^2", prefix + "$$", gap, prefix + "![示例](line.png)", "", "- Next", "", "End"]
                let doc = rows.joined(separator: "\n").replacingOccurrences(of: "\n", with: nl)
                let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
                let view = try await open(doc, 0)
                if !baseline || editor.probeDisplayValue == "x^2+y^2" {
                    try check(editor.probeDisplayValue == "x^2+y^2", "Formula \(i) [\(editor.probeDisplayValue)]")
                    _ = try await until("formula") { editor.resolvedDisplay("x^2+y^2") && editor.probePictures.count == 2 ? true : nil }
                }
                editor.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let live = mallocBytes() - bytes
                let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                let initial = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<6 { view.needsDisplay = true; view.displayIfNeeded() }
                data = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                        "typeMS": Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000, "typeBytes": mallocBytes() - initial]
                if baseline { return data }
                let table = try need(views(editor).compactMap { $0 as? MarkdownNativeTable }.first, "Table \(i)")
                let frames = editor.probePictures
                let base = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
                let x = table.frame.minX
                if !CommandLine.arguments.contains("--measure") { try capture(view, "blocks-\(i)") }
                try check((depth == 0 || abs(x - base - CGFloat(depth * 36)) < 1) &&
                          frames.allSatisfy { abs($0.minX - x) < 1 } && abs(frames[1].width - 536) < 1,
                          "Edges \(i) \(frames) vs \(x), base \(base)")
                if CommandLine.arguments.contains("--measure") { return data }
                if depth == 0 {
                    let rect = view.visibleRect
                    let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Quote blocks")
                    view.cacheDisplay(in: rect, to: bitmap)
                    let scale = CGFloat(bitmap.pixelsWide) / rect.width
                    let guide = Int((base + (i == 4 ? 48.9 : 34.5) - rect.minX) * scale)
                    let first = (doc as NSString).range(of: lead)
                    let top = view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: first, actualRange: nil)), from: nil).midY
                    let y0 = Int((top - rect.minY) * scale)
                    let end = Int((frames[1].midY - rect.minY) * scale)
                    var sample = [Int](repeating: 0, count: bitmap.samplesPerPixel)
                    bitmap.getPixel(&sample, atX: guide, y: y0)
                    let reference = sample
                    bitmap.getPixel(&sample, atX: guide + Int(scale * 4), y: y0)
                    try check(sample != reference && end > y0, "Missing guide \(i)")
                    for y in y0...end {
                        bitmap.getPixel(&sample, atX: guide, y: y)
                        try check(sample == reference, "Block guide \(i) broken at \(y)")
                    }
                }
                try click(view, frames[1])
                try check(view.selectedRange() == (doc as NSString).range(of: "示例"), "Alt \(i) \(view.selectedRange())")
                view.insertText("新图", replacementRange: view.selectedRange())
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, doc.replacingOccurrences(of: "示例", with: "新图")), "Image edit")
                view.undoManager?.undo()
                view.setSelectedRange(NSRange(location: 0, length: 0))
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, doc), "Image undo")
                try click(view, try need(editor.probePictures.first, "Formula frame"))
                try check(view.selectedRange().location == (doc as NSString).range(of: "x^").location, "Math caret \(i) \(view.selectedRange())")
                try check(abs((editor.probePreview?.minX ?? -1) - x) < 1, "Preview alignment")
                view.keyDown(with: try key(36, "\r", window: window))
                try check(exact(view.string, doc.replacingOccurrences(of: "x^", with: nl + prefix + "x^")), "Split \(i) \(view.string.debugDescription)")
                view.undoManager?.undo()
                try check(exact(view.string, doc), "Math undo")
                let head = String(doc.prefix(while: { $0 != "$" }))
                for (marker, close) in [("$$", "$$"), ("\\[", "\\]")] {
                    let opening = head + marker
                    let fresh = try await open(opening, opening.utf16.count)
                    fresh.keyDown(with: try key(36, "\r", window: window))
                    try check(exact(fresh.string, opening + nl + prefix + nl + prefix + close) &&
                              fresh.selectedRange().location == (opening + nl + prefix).utf16.count,
                              "Completion \(i) \(fresh.string.debugDescription)")
                    fresh.insertText("x\\label{item}", replacementRange: fresh.selectedRange())
                    if case let .native(engine) = MarkdownCellEditing.shared {
                        try check(engine.anchorTarget(fresh.string, key: "item") == opening.components(separatedBy: nl).count,
                                  "Formula label \(fresh.string.debugDescription)")
                    } else { try check(false, "Missing native equation lookup") }
                }
            }
            let direct = "Intro\n\n- $$"
            let view = try await open(direct, direct.utf16.count)
            view.keyDown(with: try key(36, "\r", window: window))
            try check(exact(view.string, direct + "\n  \n  $$"), "Direct list completion")
            view.undoManager?.undo()
            try check(exact(view.string, direct), "Direct list undo")
            for prefix in ["", "> ", "  > "] {
                let text = (prefix + "$$\n" + prefix + "> 1\n" + prefix + "$$") as NSString
                try check(MarkdownEditing.displayPrefixLength(text, opening: 0, body: prefix.utf16.count + 3) == prefix.utf16.count,
                          "The TeX relation was consumed as a quote prefix")
            }
            data["cases"] = cases.count
            return data
        }
        if CommandLine.arguments.contains("--repair-picture") {
            _ = try fixture("small.png", width: 160)
            let prefix = "Intro\r\n\r\n", suffix = "\r\n\r\nEnd"
            let broken = "![chart](mall.png)"
            let doc = prefix + broken + suffix
            let initial = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let target = try await open(doc, 1)
            let manager = try need(target.layoutManager, "Layout")
            let container = try need(target.textContainer, "Container")
            manager.ensureLayout(for: container)
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            func rect(_ view: NSTextView, _ offset: Int) -> NSRect {
                let glyph = view.layoutManager!.glyphIndexForCharacter(at: offset)
                return view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer!)
                    .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            }
            func row(_ view: NSTextView) -> CGFloat {
                rect(view, (view.string as NSString).range(of: "End").location).minY - view.visibleRect.minY
            }
            func point(_ view: NSTextView, _ offset: Int) -> NSPoint {
                let box = rect(view, offset)
                return view.convert(NSPoint(x: box.minX + 1, y: box.midY), to: nil)
            }
            func select(_ view: NSTextView, _ offset: Int, length: Int = 0) throws {
                func mouse(_ type: NSEvent.EventType, _ at: Int) throws -> NSEvent {
                    try need(NSEvent.mouseEvent(with: type, location: point(view, at), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 1), "Image source event")
                }
                NSApp.postEvent(try mouse(.leftMouseUp, offset + length), atStart: true)
                if length > 0 {
                    for step in (1...length).reversed() { NSApp.postEvent(try mouse(.leftMouseDragged, offset + step), atStart: true) }
                }
                view.mouseDown(with: try mouse(.leftMouseDown, offset))
                editor.layoutSubtreeIfNeeded()
                try check(view.selectedRange() == NSRange(location: offset, length: length), "Path \(offset) + \(length) got \(view.selectedRange())")
            }
            func verify(_ view: NSTextView, _ expected: String, valid: Bool) throws {
                try check(exact(view.string, expected) && editor.probePictures.count == (valid ? 1 : 0) &&
                          editor.probeUnreadable == (valid ? 0 : 1), "Image \(view.string) valid \(valid), \(editor.probePictures.count), \(editor.probeUnreadable)")
            }
            let path = (doc as NSString).range(of: "mall.png").location
            let before = row(target)
            let heap = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            // Match the source position on both versions. A real click on
            // this path cannot reach that position in the old renderer.
            if CommandLine.arguments.contains("--measure") { target.setSelectedRange(NSRange(location: path, length: 0)) }
            else {
                try verify(target, doc, valid: false)
                try select(target, path)
                try check(abs(row(target) - before) <= 1, "Moved after click")
            }
            target.insertText("s", replacementRange: target.selectedRange())
            let immediate = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await waitForMarkdownLayout(editor, view: target)
            if !baseline { try check(editor.probePreview != nil || editor.probePictures.count == 1, "Repair preview") }
            target.setSelectedRange(NSRange(location: 1, length: 0))
            manager.ensureLayout(for: container)
            editor.layoutSubtreeIfNeeded()
            let total = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let net = mallocBytes() - heap
            let data: [String: Any] = ["milliseconds": duration, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": total, "typeBytes": net, "immediateMS": immediate, "images": editor.probePictures.count]
            let repaired = doc.replacingOccurrences(of: "mall.png", with: "small.png")
            if baseline { return data }
            try verify(target, repaired, valid: true)
            if CommandLine.arguments.contains("--measure") { return data }
            target.undoManager?.undo()
            try await waitForMarkdownLayout(editor, view: target)
            try verify(target, doc, valid: false)
            target.undoManager?.redo()
            try await waitForMarkdownLayout(editor, view: target)
            target.setSelectedRange(NSRange(location: 1, length: 0))
            try verify(target, repaired, valid: true)
            for (i, fragment) in [broken, "Before " + broken + " after", "> > ![图](mall.png)",
                                  "![](very-long-" + String(repeating: "a", count: 180) + "/mall.png)", broken + "  "].enumerated() {
                let original = prefix + fragment + suffix
                let view = try await open(original, 1)
                let at = (original as NSString).range(of: "mall.png").location
                try verify(view, original, valid: false)
                try capture(view, "repair-\(i)")
                if i == 3 { try check(rect(view, at).minY - rect(view, prefix.utf16.count).minY >= 26, "Long path not wrapped") }
                try select(view, at + 3)
                let origin = row(view)
                for n in 1...4 {
                    view.insertText("z", replacementRange: view.selectedRange())
                    try check(abs(row(view) - origin) <= 1, "Path jumped during typing")
                    try await waitForMarkdownLayout(editor, view: view)
                    try verify(view, (original as NSString).replacingCharacters(in: NSRange(location: at + 3, length: 0),
                        with: String(repeating: "z", count: n)), valid: false)
                    try check(abs(row(view) - origin) <= 1, "Path jumped after typing")
                }
                view.setSelectedRange(NSRange(location: 1, length: 0))
                try select(view, at, length: 5)
                try check((view.string as NSString).substring(with: view.selectedRange()) == "malzz", "Path drag")
            }
            return data
        }
        if CommandLine.arguments.contains("--picture-upward") {
            _ = try fixture("picture-upward.png", width: 860, height: 500)
            let body = (1...80).map { "第 \($0) 段文字。\r\n\r\n" }.joined()
            let original = body + "![图](picture-upward.png)\r\n\r\n图后第一段\r\n\r\n图后第二段\r\n\r\n图后标记\r\n\r\n" + body
            let marker = (original as NSString).range(of: "图后标记")
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(original, 0)
            let scroll = try need(view.enclosingScrollView, "Missing scroll")
            let manager = try need(view.layoutManager, "Missing layout")
            let glyph = manager.glyphIndexForCharacter(at: marker.location)
            let y = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y - 8))
            scroll.reflectScrolledClipView(scroll.contentView)
            editor.layoutSubtreeIfNeeded()
            func row() -> CGFloat {
                let rect = view.firstRect(forCharacterRange: marker, actualRange: nil)
                return view.convert(window.convertFromScreen(rect), from: nil).minY - view.visibleRect.minY
            }
            let origin = row(), initialY = view.visibleRect.minY
            try check((0...16).contains(origin) && editor.probePictures.first?.maxY ?? .infinity < initialY, "Initial marker \(origin)")
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            var frames = [CGFloat](), peak: CGFloat = 0
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            for direction: Int32 in [1, -1] {
                for _ in 0..<8 {
                    let event = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                 wheel1: direction * 40, wheel2: 0, wheel3: 0), "Wheel")
                    scroll.scrollWheel(with: try need(NSEvent(cgEvent: event), "Wheel event"))
                    for _ in 0..<3 {
                        editor.layoutSubtreeIfNeeded()
                        let current = row()
                        peak = max(peak, abs(current - origin - (initialY - view.visibleRect.minY)))
                        frames.append(current)
                        try await Task.sleep(for: .milliseconds(8))
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
                if direction == 1 {
                    let picture = try need(editor.probePictures.first, "Missing image")
                    try check(picture.intersection(view.visibleRect).height > 150 && row() - origin > 280,
                              "No wheel approach \(picture) in \(view.visibleRect), \(row())")
                    if !CommandLine.arguments.contains("--measure") { try capture(view, "upward") }
                }
            }
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let net = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            try check(peak <= 1 && abs(row() - origin) <= 1 && exact(view.string, original), "Upward shift \(peak) samples \(frames)")
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls, "typeMS": duration, "typeBytes": net,
                    "peak": peak, "frames": frames]
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--continuation") }) {
            let board = SourceEditor.menuBoard
            defer { board.releaseGlobally() }
            let file = folder.appendingPathComponent("wide-paste.png")
            let original = try fixture(file.lastPathComponent, width: 720)
            let pair = "![甲](wide-paste.png) ![乙](wide-paste.png)"
            let url = file.absoluteString
            let link = "![wide-paste](\(url))"
            let marker = "待插图"
            let source = "# 周报\r\n\r\n" + String(repeating: "记录一次独立更新，保留已有正文和选区。\r\n\r\n", count: 800) +
                "附录" + marker + "上文\r\n\r\n普通正文"
            let at = (source as NSString).range(of: marker).location
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let target = try await open(source, at)
            let scroll = try need(target.enclosingScrollView, "Missing scroll view")
            let manager = try need(target.layoutManager, "Missing manager")
            let container = try need(target.textContainer, "Missing container")
            func settle() async throws {
                try await waitForMarkdownLayout(editor, view: target)
                manager.ensureLayout(for: container)
                editor.layoutSubtreeIfNeeded()
            }
            func caretBox(_ offset: Int) -> NSRect {
                let glyph = manager.glyphIndexForCharacter(at: offset)
                return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    .offsetBy(dx: target.textContainerOrigin.x, dy: target.textContainerOrigin.y)
            }
            func place(_ reverse: Bool, _ length: Int = 3) async throws {
                editor.probeSelect(reverse ? at + length : at, reverse ? at : at + length)
                try await settle()
                let bottom = caretBox(at).maxY
                scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom - scroll.contentSize.height + 6))
                scroll.reflectScrolledClipView(scroll.contentView)
                editor.layoutSubtreeIfNeeded()
                try check(abs(target.visibleRect.maxY - bottom - 6) < 1 && target.selectedRange() == NSRange(location: at, length: length),
                          "Starting position \(bottom) vs \(target.visibleRect)")
            }
            try await place(false)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            var data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls]
            let measure = CommandLine.arguments.contains("--measure")
            let cases = [("picture", pair, pair), ("text", "进度已更新", "进度已更新"),
                         ("lines", "第一行\r\n第二行", "第一行\r\n第二行"), ("html", "<p><strong>保留</strong>正文</p>", "**保留**正文"),
                         ("files", "", link + link), ("html-image", "<img src='\(url)' alt='甲'> <img src='\(url)' alt='乙'>", "![甲](\(url)) ![乙](\(url))")]
            for reverse in [false, true] {
                for (name, text, expected) in cases {
                    if measure && name != (CommandLine.arguments.contains("--continuation-text") ? "text" : "picture") { continue }
                    try await place(reverse)
                    board.clearContents()
                    if name == "files" { try check(board.writeObjects([file, file] as [NSURL]), "File drop") }
                    else if name.hasPrefix("html") { board.setString("<html><!--StartFragment-->" + text + "<!--EndFragment--></html>", forType: .html) }
                    else { board.setString(text, forType: .string) }
                    let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                    target.paste(nil)
                    let sync = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                    try await settle()
                    let end = at + expected.utf16.count
                    let changed = source.replacingOccurrences(of: marker, with: expected)
                    let pictures = expected.contains("![")
                    func verify(_ stage: String, typed: Bool = false) throws {
                        let offset = end + (typed ? 1 : 0)
                        let desired = typed ? (changed as NSString).replacingCharacters(in: NSRange(location: end, length: 0), with: "Z") : changed
                        let box = caretBox(offset)
                        let visible = target.visibleRect
                        try check(exact(target.string, desired) && target.selectedRange() == NSRange(location: offset, length: 0) &&
                            box.minY >= visible.minY - 1 && box.maxY <= visible.maxY + 1,
                            "\(name) \(stage) \(reverse) match \(exact(target.string, desired)), \(target.selectedRange()) vs \(offset), \(box) in \(visible)")
                        if pictures {
                            let frames = editor.probePictures
                            try check(frames.count == 2 && frames[1].minY > frames[0].minY && frames[1].maxY <= visible.maxY + 1,
                                "\(name) \(stage) clipped \(frames) in \(visible)")
                        }
                    }
                    let clip = caretBox(end).maxY - target.visibleRect.maxY
                    let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                    let bytes = mallocBytes() - heap
                    data["typeMS"] = duration
                    data["immediateMS"] = sync
                    data["typeBytes"] = bytes
                    data["clip"] = clip
                    if baseline { return data }
                    try verify("paste")
                    if measure { return data }
                    target.undoManager?.undo()
                    try await settle()
                    try check(exact(target.string, source) && target.selectedRange() == NSRange(location: at, length: 3) &&
                        editor.probeAnchor == (reverse ? at + 3 : at), "\(name) undo \(reverse) \(target.selectedRange()) \(String(describing: editor.probeAnchor))")
                    target.undoManager?.redo()
                    try await settle()
                    try verify("redo")
                    let top = target.visibleRect.minY
                    target.insertText("Z", replacementRange: target.selectedRange())
                    try await settle()
                    try verify("type", typed: true)
                    if pictures { try check(abs(top - target.visibleRect.minY) <= 1, "Typing moved \(name)") }
                    if pictures && reverse { try capture(target, "continue-" + name) }
                    target.undoManager?.undo()
                    try check(exact(target.string, changed), "Undo type \(name)")
                    target.undoManager?.undo()
                    try await settle()
                    try check(exact(target.string, source), "Undo paste \(name)")
                }
            }
            try await place(false, 0)
            board.clearContents()
            board.setString(pair, forType: .string)
            target.paste(nil)
            target.insertText("Z", replacementRange: target.selectedRange())
            try await settle()
            let end = at + pair.utf16.count + 1
            try check(exact(target.string, (source as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: pair + "Z")) &&
                target.selectedRange().location == end && caretBox(end).maxY <= target.visibleRect.maxY + 1, "Immediate paste")
            target.undoManager?.undo()
            target.undoManager?.undo()
            try await settle()
            try check(exact(target.string, source), "Immediate undo")
            try await place(false)
            target.paste(nil)
            let wheel = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 240, wheel2: 0, wheel3: 0), "Wheel")
            scroll.scrollWheel(with: try need(NSEvent(cgEvent: wheel), "Wheel event"))
            try await settle()
            try await Task.sleep(for: .milliseconds(150))
            try check(caretBox(end - 1).maxY > target.visibleRect.maxY, "Paste jumped after wheel")
            target.undoManager?.undo()
            let bytes = try Data(contentsOf: file)
            try check(exact(target.string, source) && bytes == original, "File changed")
            return data
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--guides") }) {
            let long = CommandLine.arguments.contains("--guides-long")
            let measuring = CommandLine.arguments.contains("--measure")
            var result = [String: Any]()
            for (name, nl, nested, wrap, dark) in [
                ("nested", "\n", true, false, true), ("crlf", "\r\n", true, false, false),
                ("single", "\n", false, false, true), ("wrap", "\r\n", true, true, true)
            ] {
                editor.darkTheme = dark
                let extra = wrap ? String(repeating: "换行文字", count: 32) : ""
                let rows = nested ? ["正文", "", "> Alpha 引用的第一行" + extra, "没有大于号的第二行", ">",
                                     "> > Bravo 嵌套", "> > Charlie 末尾", "", "后文"]
                                  : ["正文", "", "> First", "> Second", "", "后文"]
                let sample = rows.joined(separator: nl)
                let body = long ? Array(repeating: sample, count: 300).joined(separator: nl + nl) : sample
                let source = body as NSString
                if CommandLine.arguments.contains("--guides-warm") {
                    let prior = try await open(body, 0)
                    prior.displayIfNeeded()
                }
                let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                let view = try await open(body, 0)
                view.displayIfNeeded()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                let live = mallocBytes() - heap
                func box(_ word: String) -> NSRect {
                    let start = source.range(of: word).location
                    return view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: start, length: 0), actualRange: nil)), from: nil)
                }
                let first = box(nested ? "Alpha" : "First")
                let second = box(nested ? "没有" : "Second")
                let last = nested ? box("Charlie") : second
                let inner = nested ? box("Bravo") : second
                let origin = box("正文")
                if !baseline && !measuring {
                    try check(first.minX - origin.minX >= 45 && abs(first.minX - second.minX) <= 1 &&
                              (!nested || (14...24).contains(inner.minX - first.minX) && abs(last.minX - inner.minX) <= 1),
                              "\(name) margins \(origin) \(first) \(second) \(inner) \(last)")
                    if wrap {
                        try check(second.minY - first.minY > 54, "Quote did not wrap")
                        let layout = try need(view.layoutManager, "Wrap layout")
                        let glyphs = layout.glyphRange(forCharacterRange: source.range(of: extra), actualCharacterRange: nil)
                        var edges = [CGFloat]()
                        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, container, _, _ in
                            edges.append(view.textContainerOrigin.x + used.minX + container.lineFragmentPadding)
                        }
                        try check(edges.count > 1 && edges.allSatisfy { abs($0 - first.minX) < 1 }, "Wrapped margins \(edges)")
                    }
                    let rect = view.visibleRect
                    let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Quote pixels")
                    view.cacheDisplay(in: rect, to: bitmap)
                    let scale = CGFloat(bitmap.pixelsWide) / rect.width
                    let png = try need(bitmap.representation(using: .png, properties: [:]), "Guide PNG")
                    try png.write(to: folder.appendingPathComponent("guide-" + name + ".png"))
                    let pixels = try need(NSBitmapImageRep(data: png), "Guide raster")
                    let color = Palette(dark: dark).guide
                    let expected = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
                    var sample = [Int](repeating: 0, count: pixels.samplesPerPixel)
                    func ink(_ x: Int, _ y: Int) -> Bool {
                        pixels.getPixel(&sample, atX: x, y: y)
                        return (0..<3).allSatisfy { abs(sample[$0] - expected[$0]) <= 3 }
                    }
                    func middle(_ line: NSRect) -> Int { Int((line.midY - rect.minY) * scale) }
                    func guide(_ left: CGFloat, _ right: CGFloat, _ line: NSRect) throws -> Int {
                        let a = Int((left - rect.minX) * scale), b = Int((right - rect.minX) * scale)
                        let pixels = (a..<b).filter { ink($0, middle(line)) }
                        try check((2...4).contains(CGFloat(pixels.count) / scale), "\(name) guide width \(pixels.count) at \(line) \(sample) expected \(expected) rect \(rect)")
                        return pixels[pixels.count / 2]
                    }
                    let outer = try guide(origin.minX, first.minX, first)
                    for y in middle(first)...middle(last) {
                        try check(ink(outer, y), "\(name) outer break at \(y)")
                    }
                    try check(!ink(outer, middle(origin)) && !ink(outer, middle(box("后文"))), "\(name) guide outside quote")
                    if nested {
                        let x = try guide(first.minX - 5, inner.minX, inner)
                        for y in middle(inner)...middle(last) { try check(ink(x, y), "\(name) inner break at \(y)") }
                    }
                }
                if !nested { continue }
                let pos = NSMaxRange(source.range(of: "Charlie 末尾"))
                view.setSelectedRange(NSRange(location: pos, length: 0))
                let bytes = mallocBytes(), timing = DispatchTime.now().uptimeNanoseconds
                view.insertNewline(nil)
                let immediate = Double(DispatchTime.now().uptimeNanoseconds - timing) / 1_000_000
                try await waitForMarkdownLayout(editor, view: view)
                view.displayIfNeeded()
                let ms = Double(DispatchTime.now().uptimeNanoseconds - timing) / 1_000_000
                let net = mallocBytes() - bytes
                if result.isEmpty {
                    let count = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                    result = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": count,
                              "typeMS": ms, "typeBytes": net, "immediateMS": immediate,
                              "columns": [first.minX, second.minX, inner.minX, last.minX]]
                }
                if baseline { return result }
                func inserted(_ at: Int, _ text: String) -> String { source.replacingCharacters(in: NSRange(location: at, length: 0), with: text) }
                try check(exact(view.string, inserted(pos, nl + "> >" + nl + "> > ")), "\(name) paragraph \(view.string.prefix(160))")
                if measuring || long { return result }
                for value in [nl + ">" + nl + "> ", nl + nl] {
                    view.insertNewline(nil)
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(exact(view.string, inserted(pos, value)), "\(name) exit \(view.string.debugDescription)")
                }
                for _ in 0..<3 { view.undoManager?.undo() }
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, body), "\(name) undo \(view.string.debugDescription)")
                let lazy = NSMaxRange(source.range(of: "没有大于号的第二行"))
                view.setSelectedRange(NSRange(location: lazy, length: 0))
                view.insertNewline(nil)
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, inserted(lazy, nl + ">" + nl + "> ")), "\(name) continuation \(view.string.debugDescription)")
                view.undoManager?.undo()
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, body), "\(name) continuation undo")
            }
            return result
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--listed") }) {
            let clip = SourceEditor.menuBoard
            defer { clip.releaseGlobally() }
            _ = try fixture("quote-item.png", width: 360)
            window.setContentSize(NSSize(width: 820, height: 960))
            let original = "开头\n\n- > 首行 \u{60}abc\u{60} $x+1$\n  > 续行\n  >\n  > ![图](quote-item.png)\n\n" +
                "隔开\n\n- > > 两层\n  > > 继续\n\n隔开\n\n- 父项\n  - > 子项\n    > 第二行\n\n" +
                "隔开\n\n10. > 有序\n省略标记\n\n隔开\n\n> - > 内外\n>   > 末行\n\n末段"
            let long = CommandLine.arguments.contains("--listed-long")
            let body = original + (long ? String(repeating: "\n\n普通段落\n\n- > 引用文字\n  > 继续说明", count: 300) : "")
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(body, 0)
            _ = try await until("Quote formula") { !editor.probeMathFrames.isEmpty ? true : nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            func point(_ word: String) -> NSPoint {
                let range = (body as NSString).range(of: word)
                let rect = view.firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
                return view.convert(window.convertFromScreen(rect), from: nil).origin
            }
            let pairs = [("首行", "续行"), ("两层", "继续"), ("子项", "第二行"), ("有序", "省略标记"), ("内外", "末行")]
            let columns = pairs.map { (a,b) in [point(a).x, point(b).x, point(b).y - point(a).y] }
            let picture = try need(editor.probePictures.first(where: { abs($0.width - (baseline ? 366 : 360)) < 1 }), "Missing quote image")
            let measure = CommandLine.arguments.contains("--measure")
            if !measure { try capture(view, "quote") }
            let left = columns[0][0]
            if !baseline {
                try check(columns.allSatisfy { abs($0[0] - $0[1]) <= 1 && abs($0[2] - 27) <= 1 } &&
                          left > 36 && columns[1][0] > left && abs(columns[2][0] - left - 36) <= 1 &&
                          abs(columns[3][0] - left) <= 1 && columns[4][0] > left && abs(picture.minX - left) <= 1,
                          "Quote columns \(columns) image \(picture.minX)")
            }
            let at = (body as NSString).range(of: "首行").location + 1
            view.setSelectedRange(NSRange(location: at, length: 0))
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            view.insertNewline(nil)
            view.insertText("Z", replacementRange: view.selectedRange())
            let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            try await waitForMarkdownLayout(editor, view: view)
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let bytes = mallocBytes() - heap
            if !baseline { try check(view.string == body.replacingOccurrences(of: "首行", with: "首\n  >\n  > Z行"), "Listed Return \(view.string.prefix(65))") }
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": duration, "typeBytes": bytes, "immediateMS": immediate, "columns": columns, "pictureX": picture.minX]
            if baseline || measure { return data }
            var count = 0
            var errors = [String]()
            for (head, prefix, outdent, afterBack) in [
                ("- > ", "  > ", "\n\n  ", "- "),
                ("1. > ", "   > ", "\n\n   ", "1. "),
                ("- > > ", "  > > ", "\n  >\n  > ", "- > "),
                ("> - ", ">   ", "\n>\n> ", "> "),
                ("- > 前文\n  > ", "  > ", "\n  \n  ", "- > 前文"),
                ("- 之前\n\n  > ", "  > ", "\n  \n  ", "- 之前\n\n  ")
            ] {
                let item = head == "> - "
                let paragraph = item ? "\n> - " : "\n" + String(prefix.dropLast()) + "\n" + prefix
                for (action, result) in [
                    ("Enter", head + "ABC" + paragraph + "ZDEF"),
                    ("Soft", head + "ABC\n" + prefix + "ZDEF"),
                    ("Home", head + "ZABCDEF"),
                    ("HomeBack", afterBack + "ZABCDEF"),
                    ("EndExit", head + "ABCDEF" + outdent + "Z"),
                    ("Paste", head + "ABC甲\n" + prefix + "乙" + (item ? "\n> - " : "") + "DEF"),
                    ("EndPaste", head + "ABCDEF" + paragraph + "甲\n" + prefix + "乙"),
                    ("EndExitPaste", head + "ABCDEF" + outdent + "甲\n" + outdent.components(separatedBy: "\n").last! + "乙")
                ] {
                    let nl = count % 2 == 0 ? "\r\n" : "\n"
                    count += 1
                    func document(_ body: String) -> String { ("开头\n\n" + body + "\n\n末尾").replacingOccurrences(of: "\n", with: nl) }
                    let source = document(head + "ABCDEF"), expected = document(result)
                    let offset = (source as NSString).range(of: "DEF").location + (action.hasPrefix("End") ? 3 : 0)
                    let target = try await open(source, offset)
                    if action.hasPrefix("Home") {
                        target.keyDown(with: try key(115, "\u{f729}", window: window))
                        if action == "HomeBack" { target.deleteBackward(nil) }
                    } else if action != "Paste" {
                        if action == "Soft" { target.keyDown(with: try key(36, "\r", modifiers: .shift, window: window)) }
                        else { target.insertNewline(nil) }
                        if action.hasPrefix("EndExit") {
                            try await waitForMarkdownLayout(editor, view: target)
                            target.insertNewline(nil)
                        }
                    }
                    try await waitForMarkdownLayout(editor, view: target)
                    if action.hasSuffix("Paste") {
                        clip.clearContents()
                        clip.setString("甲\n乙", forType: .string)
                        target.paste(nil)
                    } else { target.insertText("Z", replacementRange: target.selectedRange()) }
                    try await waitForMarkdownLayout(editor, view: target)
                    let caret = (expected as NSString).range(of: action.hasSuffix("Paste") ? "乙" : "Z").location + 1
                    if !exact(target.string, expected) || target.selectedRange() != NSRange(location: caret, length: 0) {
                        errors.append("\(count) \(action) \(target.string.debugDescription) @\(target.selectedRange()) vs \(expected.debugDescription) @\(caret)")
                        continue
                    }
                    var steps = 0
                    while !exact(target.string, source), steps < 3, target.undoManager?.canUndo == true {
                        target.undoManager?.undo()
                        steps += 1
                    }
                    if !exact(target.string, source) { errors.append("\(count) \(action) undo"); continue }
                    for _ in 0..<steps { target.undoManager?.redo() }
                    try await waitForMarkdownLayout(editor, view: target)
                    if !exact(target.string, expected) { errors.append("\(count) \(action) redo") }
                }
            }
            try check(count == 48 && errors.isEmpty, errors.joined(separator: "\n"))
            return data
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--web") }) {
            struct WebCase: Decodable {
                let input, html, result: String
                let resume: Bool
            }
            let cases = try JSONDecoder().decode([WebCase].self, from: Data(contentsOf: folder.appendingPathComponent("web-code.json")))
            try check(cases.count == 40, "Missing Windows web cases")
            let clip = SourceEditor.menuBoard
            defer { clip.releaseGlobally() }
            let file = folder.appendingPathComponent("key.png").absoluteString
            let image = "<img alt='图示' src='\(file)'>"
            let reference = "![图示](\(file.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")))"
            let rich = "<p>甲 <a href='#参考'>\(image)</a> 与 <code>x + y</code>。</p><p>乙<strong>重点</strong><br>见<a href='sub dir/a(1).md#图'>说明</a></p>"
            let expected = "甲 [\(reference)](#参考) 与 \u{60}x + y\u{60}。\n\n乙**重点**\n见[说明](sub%20dir/a%281%29.md#图)"
            func paste(_ target: NSTextView, _ html: String, plain: Bool = true, bounded: Bool = true, bitmap: Bool = false) {
                clip.clearContents()
                clip.setString(bounded ? "<html><!--StartFragment-->" + html + "<!--EndFragment--></html>" : html, forType: .html)
                if plain { clip.setString("纯文本备选", forType: .string) }
                if bitmap { clip.setData(pixels, forType: .png) }
                target.paste(nil)
            }
            let code = CommandLine.arguments.contains("--web-code")
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let target = try await open("前文\n\n甲换乙\n\n后文", 5)
            target.setSelectedRange(NSRange(location: 5, length: 1))
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            paste(target, code ? cases[0].html : rich)
            let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            try await waitForMarkdownLayout(editor, view: target)
            let count = code ? editor.probeCodeCount : editor.probePictures.count
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let bytes = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            var data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": duration, "typeBytes": bytes, "immediateMS": immediate, "objects": count]
            let body = baseline ? "甲纯文本备选乙" : code ? cases[0].result.replacingOccurrences(of: "|", with: "") : "甲" + expected + "乙"
            try check(target.string == "前文\n\n" + body + "\n\n后文" && count == (baseline ? 0 : 1), "Web sample \(target.string), objects \(count)")
            if CommandLine.arguments.contains("--web-series") {
                var series = [[String: Any]]()
                for kind in ["image", "text", "image"] {
                    let fragment = kind == "image" ? rich : rich.replacingOccurrences(of: image, with: "图示")
                    for _ in 0..<10 {
                        target.undoManager?.undo()
                        try await waitForMarkdownLayout(editor, view: target)
                        try check(target.string == "前文\n\n甲换乙\n\n后文", "Series undo")
                        let before = mallocBytes()
                        paste(target, fragment)
                        try await waitForMarkdownLayout(editor, view: target)
                        let boxes = editor.probePictures.count
                        let after = mallocBytes()
                        try check(boxes == (kind == "image" ? 1 : 0) && target.string.contains("**重点**"), "Series paste")
                        series.append(["kind": kind, "before": before, "after": after, "delta": after - before])
                    }
                }
                data["series"] = series
                return data
            }
            if CommandLine.arguments.contains("--measure") {
                target.undoManager?.undo()
                try await waitForMarkdownLayout(editor, view: target)
                target.setSelectedRange(NSRange(location: 5, length: 1))
                let before = mallocBytes(), again = DispatchTime.now().uptimeNanoseconds
                paste(target, code ? cases[0].html : rich)
                let second = Double(DispatchTime.now().uptimeNanoseconds - again) / 1_000_000
                try await waitForMarkdownLayout(editor, view: target)
                let objects = code ? editor.probeCodeCount : editor.probePictures.count
                let total = Double(DispatchTime.now().uptimeNanoseconds - again) / 1_000_000
                let net = mallocBytes() - before
                try check(target.string == "前文\n\n" + body + "\n\n后文" && objects == count, "Warm web paste")
                data["repeatMS"] = total
                data["repeatBytes"] = net
                data["repeatSyncMS"] = second
                return data
            }
            if baseline { return data }
            try capture(target, code ? "web-code" : "web")
            if !code {
                target.setSelectedRange((target.string as NSString).range(of: "x + y"))
                try capture(target, "web-selection")
            }
            for nl in ["\n", "\r\n"] {
                let head = "前文" + nl + nl, tail = nl + nl + "后文"
                let runs = code ? cases : [
                    WebCase(input: "甲|换|乙", html: rich, result: "甲" + expected + "|乙", resume: true),
                    WebCase(input: "甲|换|乙", html: "<figure>\(image)<figcaption>图注</figcaption></figure>", result: "甲" + reference + "图注|乙", resume: false),
                    WebCase(input: "甲|换|乙", html: "<p>按 <a href='#参考'>编号</a> 用 <code>a &#96; b</code></p>", result: "甲按 [编号](#参考) 用 \u{60}\u{60}a \u{60} b\u{60}\u{60}|乙", resume: false),
                    WebCase(input: "甲|换|乙", html: "前文" + image + "后文", result: "甲前文" + reference + "后文|乙", resume: true)
                ]
                for (i, test) in runs.enumerated() {
                    let input = test.input.components(separatedBy: "|")
                    let source = head + input.joined() + tail
                    let selection = NSRange(location: head.utf16.count + input[0].utf16.count, length: input[1].utf16.count)
                    let result = test.result.replacingOccurrences(of: "\n", with: nl).components(separatedBy: "|")
                    let changed = head + result.joined() + tail
                    let caret = NSRange(location: head.utf16.count + result[0].utf16.count, length: 0)
                    let view = try await open(source, selection.location)
                    view.setSelectedRange(selection)
                    paste(view, test.html, bounded: nl == "\n", bitmap: !code)
                    try await waitForMarkdownLayout(editor, view: view)
                    let label = "Web \(i+1) nl \(nl.utf16.count)"
                    try check(exact(view.string, changed), "\(label) \(view.string.debugDescription) vs \(changed.debugDescription)")
                    try check(view.selectedRange() == caret, "\(label) caret \(view.selectedRange()) vs \(caret)")
                    let fenced = changed.contains(String(repeating: "\u{60}", count: 3)) || changed.contains("~~~")
                    try check(editor.probeCodeCount == (fenced ? 1 : 0), "\(label) code panels \(editor.probeCodeCount)")
                    if test.html.contains("<img") { try check(editor.probePictures.count == 1, "\(label) missing image") }
                    view.undoManager?.undo()
                    try check(exact(view.string, source) && view.selectedRange() == selection, "\(label) undo")
                    view.undoManager?.redo()
                    try check(exact(view.string, changed) && view.selectedRange() == caret, "\(label) redo")
                    if test.resume {
                        try await waitForMarkdownLayout(editor, view: view)
                        view.insertText("Z", replacementRange: view.selectedRange())
                        try check(exact(view.string, (changed as NSString).replacingCharacters(in: caret, with: "Z")), "\(label) resume")
                        view.undoManager?.undo()
                        try check(exact(view.string, changed), "\(label) typing undo")
                    }
                    view.undoManager?.undo()
                    try check(exact(view.string, source), "\(label) final undo")
                }
            }
            let deep = String(repeating: "<blockquote>", count: 33) + "深" + String(repeating: "</blockquote>", count: 33)
            for invalid in ["前文\(image)<iframe></iframe>", "<b>断开</i>", "<a href='javascript:void(0)'>链接</a>",
                            "<a href='file://server/private'>链接</a>", "<a href='//server/share'>链接</a>",
                            "前文<img src='https://example.org/p.png'>", "<pre>open", "<pre><code>x</pre>", "<pre><img src='file:///bad'></pre>",
                            "<pre><script>hidden</script></pre>", "<pre> </pre>", "<li>游离</li>", "<ol>漏项</ol>", "<ul><li>截断</ul>",
                            "<blockquote><a href='javascript:test'>链接</a></blockquote>", "<div><h2>正文</h2><script>hidden</script></div>",
                            "<h3>开头</h2>", deep] {
                let view = try await open("甲乙", 1)
                paste(view, invalid, bitmap: true)
                try check(view.string == "甲纯文本备选乙", "Partial paste \(invalid)")
            }
            for source in ["甲\u{60}inline\u{60}乙", "甲$x+1$乙", "甲[示例](#目标)乙"] {
                let view = try await open(source, 3)
                paste(view, rich)
                try check(view.string == (source as NSString).replacingCharacters(in: NSRange(location: 3, length: 0), with: "纯文本备选"), "Protected \(source)")
            }
            let safe = try await open("保留", 0)
            let range = NSRange(location: 0, length: 2)
            safe.setSelectedRange(range)
            var problem = ""
            editor.onMarkdownError = { problem = $0 }
            paste(safe, "前文\(image)<table><tr><td>值</td></tr></table>", plain: false, bitmap: true)
            try check(!problem.isEmpty && safe.string == "保留" && safe.selectedRange() == range &&
                !FileManager.default.fileExists(atPath: folder.appendingPathComponent("assets").path), "Incomplete mixed fallback")
            return data
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--transfer") }) {
            let clip = SourceEditor.menuBoard
            defer { clip.releaseGlobally() }
            let bitmap = CommandLine.arguments.contains("--transfer-bitmap")
            let source = "甲原文乙\r\n第二行\r\n# 标题\r\n\r\n结束。"
            let key = folder.appendingPathComponent("key.png")
            let extra = folder.appendingPathComponent("图 [A](&).png")
            try line.write(to: extra)
            func files(_ urls: [URL]) throws {
                clip.clearContents()
                try check(clip.writeObjects(urls as [NSURL]), "File board")
            }
            if bitmap {
                clip.clearContents()
                clip.setData(pixels, forType: .png)
            } else { try files([key, extra]) }
            clip.setString("纯文本", forType: .string)
            let initial = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            let target = try await open(source, 1)
            let selection = NSRange(location: 1, length: 2)
            target.setSelectedRange(selection)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            target.paste(nil)
            let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            try await waitForMarkdownLayout(editor, view: target)
            let boxes = editor.probePictures
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let bytes = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": duration, "typeBytes": bytes, "immediateMS": immediate, "images": boxes.count]
            if baseline {
                try check(target.string.hasPrefix("甲纯文本乙"), "Old paste \(target.string)")
                return data
            }
            let assets = folder.appendingPathComponent("assets")
            let fm = FileManager.default
            let pasted = target.string
            let caret = target.selectedRange()
            let first = "![key](\(key.absoluteString))"
            try check(boxes.count == (bitmap ? 1 : 2), "Pasted \(boxes.count) images \(pasted)")
            try check(caret == NSRange(location: pasted.utf16.count - source.utf16.count + 3, length: 0), "Paste caret \(caret)")
            if bitmap {
                let names = try fm.contentsOfDirectory(atPath: assets.path)
                try check(names.count == 1 && pasted.hasPrefix("甲![图片](assets/\(names[0]))乙") &&
                    (try? Data(contentsOf: assets.appendingPathComponent(names[0]))).flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 180, "Snapshot \(pasted)")
            } else {
                try check(pasted.hasPrefix("甲\(first)![图 &#91;A&#93;(&amp;)](") &&
                    pasted.contains("%28%26%29.png)乙") && !fm.fileExists(atPath: assets.path), "Reference \(pasted)")
            }
            if CommandLine.arguments.contains("--measure") { return data }
            target.undoManager?.undo()
            try await waitForMarkdownLayout(editor, view: target)
            try check(exact(target.string, source) && target.selectedRange() == selection, "Paste undo")
            target.undoManager?.redo()
            try await waitForMarkdownLayout(editor, view: target)
            try check(exact(target.string, pasted) && target.selectedRange() == caret && editor.probePictures.count == boxes.count, "Paste redo")
            if bitmap {
                let original = folder.appendingPathComponent("existing")
                try fm.moveItem(at: assets, to: original)
                try fm.createSymbolicLink(at: assets, withDestinationURL: original)
                var problem = ""
                editor.onMarkdownError = { problem = $0 }
                let guarded = try await open("保留", 1)
                guarded.paste(nil)
                let after = try fm.contentsOfDirectory(atPath: original.path)
                try check(!problem.isEmpty && guarded.string == "保留" && after.count == 1, "Followed assets link")
                try fm.removeItem(at: assets)
                clip.clearContents()
                clip.setData(NSBitmapImageRep(data: pixels)?.tiffRepresentation, forType: .tiff)
                guarded.paste(nil)
                try await waitForMarkdownLayout(editor, view: guarded)
                try check(editor.probePictures.count == 1, "TIFF \(guarded.string)")
                return data
            }
            for (text, offset) in [("甲 \u{60}code\u{60} 乙", 4), ("甲 [链接](#目标)", 4), ("甲 $a+b$ 乙", 4),
                                   ("甲 ![key](key.png) 乙", 5), ("~~~\n代码\n~~~", 5)] {
                let protected = try await open(text, offset)
                protected.paste(nil)
                try check(protected.string == (text as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: "纯文本"), "Markup \(protected.string)")
            }
            try files([key, extra, key])
            let drag = try await open(source, 0)
            let rect = drag.firstRect(forCharacterRange: NSRange(location: 1, length: 0), actualRange: nil)
            let hit = drag.convert(window.convertFromScreen(rect), from: nil)
            let point = NSPoint(x: hit.minX + 0.5, y: hit.midY)
            try check(editor.probeDrop(point, .move, false).isEmpty, "Move offered")
            try check(editor.probeDrop(point, [.copy, .link], false) == .link && drag.string == source, "Hover")
            try check(editor.probeDrop(point, .copy, true) == .copy, "Drop")
            let second = String(pasted.dropFirst(first.count + 1).prefix(while: { $0 != "乙" }))
            let one = "甲\(first)原文乙\r\n第二行"
            let suffix = "\r\n# 标题\r\n\r\n结束。"
            let two = one + "\r\n\r\n" + second
            let three = two + "\r\n\r\n" + first
            try await waitForMarkdownLayout(editor, view: drag)
            try check(exact(drag.string, three + suffix) && drag.selectedRange().location == three.utf16.count - 1, "Multi drop \(drag.string)")
            for expected in [two + suffix, one + suffix, source] {
                drag.undoManager?.undo()
                try check(exact(drag.string, expected), "Separate undo \(drag.string)")
            }
            for _ in 0..<3 { drag.undoManager?.redo() }
            try await waitForMarkdownLayout(editor, view: drag)
            try check(exact(drag.string, three + suffix) && drag.selectedRange().location == three.utf16.count - 1,
                      "Drop redo source \(drag.string) caret \(drag.selectedRange())")
            try check(editor.probePreview != nil && editor.probePictures.count == 2, "Drop preview \(editor.probePictures.count)")
            drag.setSelectedRange(NSRange(location: 0, length: 0))
            _ = try await until("three images after leaving destination") { editor.probePictures.count == 3 ? true : nil }
            clip.clearContents()
            clip.setString(key.path, forType: .texeedProjectFile)
            let project = try await open(source, 0)
            try check(editor.probeDrop(point, .link, true) == .link && project.string == one + suffix, "Explorer drop")
            project.undoManager?.undo()
            editor.toggleMarkdownPresentation()
            try check(!editor.isPresentingMarkdown && project.registeredDraggedTypes.contains(.texeedProjectFile), "Raw drag registration")
            let raw = project.convert(window.convertFromScreen(project.firstRect(forCharacterRange: NSRange(location: 1, length: 0), actualRange: nil)), from: nil)
            try check(editor.probeDrop(NSPoint(x: raw.minX + 0.5, y: raw.midY), .link, true) == .link &&
                      exact(project.string, one + suffix), "Raw drop \(project.string)")
            let unchanged = try Data(contentsOf: key) == pixels && Data(contentsOf: extra) == line
            try check(unchanged, "Source files changed")
            return data
        }
        let img = "![进度图](line.png)"
        let original = "开头\n\n甲\(img)乙\n\n- 列表 \(img) 末尾\n\n前文 [\(img)](#说明) 后文\n\n# 说明\n\n结束。"
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let view = try await open(original, 0)
        let frames = editor.probePictures
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        try check(frames.count == 3, "Expected three images, got \(frames)")
        if !baseline { try check(frames.allSatisfy { abs($0.width - (small ? 186 : 542)) <= 1 }, "Natural size \(frames)") }
        let measure = CommandLine.arguments.contains("--measure")
        if !measure { try capture(view, "wide") }
        let bytes = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        window.setContentSize(NSSize(width: 470, height: 730))
        editor.layoutSubtreeIfNeeded()
        let narrow = editor.probePictures
        try check(narrow.count == 3, "Missing narrow images")
        let resize = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        try click(view, narrow[0])
        let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let selection = view.selectedRange()
        if !baseline { try check(selection == (original as NSString).range(of: "进度图"), "Picture label \(selection)") }
        view.insertText("更新", replacementRange: selection)
        try await waitForMarkdownLayout(editor, view: view)
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        var data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "resizeMS": resize, "typeMS": typed, "immediateMS": immediate, "typeBytes": net, "source": view.string,
            "wide": frames.map(\.width), "narrow": narrow.map(\.width)]
        if !baseline {
            try check(exact(view.string, (original as NSString).replacingCharacters(in: selection, with: "更新")), "Picture label replace")
            let sizeOK = small ? narrow.allSatisfy { abs($0.width - 186) < 1 } :
                narrow[0].width > 340 && abs(narrow[0].width - narrow[1].width - 36) < 1
            try check(sizeOK && narrow.allSatisfy {
                abs(($0.width - 6) * 60 / (small ? 180 : 536) - $0.height) < 1 && $0.maxX <= view.visibleRect.maxX
            }, "Image limits \(narrow)")
            if !measure { try capture(view, "editing") }
            try check(editor.probePreview != nil, "No retained picture")
        }
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original, "Picture undo")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let heap = mallocBytes()
        let toggle = DispatchTime.now().uptimeNanoseconds
        editor.toggleMarkdownPresentation()
        editor.toggleMarkdownPresentation()
        let firstFrame = editor.probePictures.count
        data["firstFrame"] = firstFrame
        data["switchSyncMS"] = Double(DispatchTime.now().uptimeNanoseconds - toggle) / 1_000_000
        if !baseline { try check(firstFrame == 3, "Pictures missing on return") }
        _ = try await until("three restored pictures") { editor.probePictures.count == 3 ? true : nil }
        data["switchMS"] = Double(DispatchTime.now().uptimeNanoseconds - toggle) / 1_000_000
        data["switchBytes"] = mallocBytes() - heap
        if measure || baseline { return data }
        try capture(view, "narrow")
        for width in [623, 748, 820] {
            window.setContentSize(NSSize(width: CGFloat(width), height: 730))
            editor.layoutSubtreeIfNeeded()
            let boxes = editor.probePictures
            try check(boxes.count == 3 && boxes.allSatisfy { $0.maxX <= view.visibleRect.maxX + 0.5 }, "Edge \(width): \(boxes)")
        }
        try click(view, editor.probePictures[2], command: true)
        try check(view.selectedRange().location == (original as NSString).range(of: "# 说明").location, "Local image link")
        let a = "![甲图](key.png)", b = "![乙图](key.png)"
        func send(_ target: NSTextView, _ keys: String) throws {
            for k in keys {
                let code: UInt16 = switch k {
                case "←", "L", "l", "<": 123
                case "→", "R", "r", ">": 124
                case "↑", "U": 126
                case "↓", "D": 125
                case "B", "b": 51
                default: 117
                }
                let text = code == 51 ? "\u{7f}" : code == 117 ? "\u{f728}" : String(UnicodeScalar([123:0xf702,124:0xf703,125:0xf701,126:0xf700][Int(code)]!)!)
                var mods: NSEvent.ModifierFlags = []
                if "LRUD<>".contains(k) { mods.insert(.shift) }
                if "lr<>BX".contains(k) { mods.insert(.control) }
                target.keyDown(with: try key(code, text, modifiers: mods, window: window))
            }
        }
        func run(_ input: String, _ keys: String, _ expected: String, _ selected: String = "", reverse: String = "") async throws {
            let source = input.replacingOccurrences(of: "|", with: "")
            let start = (input as NSString).range(of: "|").location
            let target = try await open(source, start)
            try check(!editor.probePictures.isEmpty || editor.probePreview != nil, "Setup \(input)")
            try send(target, keys)
            let sel = target.selectedRange()
            let actual = (target.string as NSString).substring(with: sel)
            try check(exact(actual, selected), "Selected \(input) \(keys) got \(actual.debugDescription) wanted \(selected.debugDescription)")
            if selected == a || selected == a+b {
                board.clearContents()
                let copied = target.writeSelection(to: board, types: target.writablePasteboardTypes)
                try check(board.string(forType: .string) == selected, "Copy \(keys) \(copied) \(String(describing: board.string(forType: .string)))")
                if source == "甲" + a + b + "乙" && (keys == "R" || keys == "RR") {
                    try check(editor.probePictures.count == 2, "Selection hid an image")
                    try capture(target, "selected-" + keys)
                }
            }
            if !reverse.isEmpty {
                try send(target, reverse)
                try check(target.selectedRange() == NSRange(location: start, length: 0), "Reverse \(input) \(keys)")
                try send(target, keys)
            }
            let deleted = !exact(target.string, source)
            target.insertText("Z", replacementRange: target.selectedRange())
            try check(exact(target.string, expected) && target.selectedRange().location == (expected as NSString).range(of: "Z").location + 1,
                      "Input \(input) \(keys) got \(target.string.debugDescription) wanted \(expected.debugDescription)")
            target.undoManager?.undo()
            if deleted { target.undoManager?.undo() }
            try check(exact(target.string, source), "Undo \(input) \(keys) got \(target.string)")
            target.undoManager?.redo()
            if deleted { target.undoManager?.redo() }
            try check(exact(target.string, expected), "Redo \(input) \(keys)")
        }
        for gap in ["", " ", "  ", "，", "-", "和", "a", "1"] {
            let pair = a + gap + b
            let rest = ["和", "a", "1"].contains(gap) ? gap + b : ""
            try await run("甲|" + pair + "乙", "X", "甲Z" + rest + "乙")
            try await run("甲|" + pair + "乙", ">", "甲Z" + rest + "乙", rest.isEmpty ? pair : a)
            try await run("甲|" + pair + "乙", "><", "甲Z" + pair + "乙")
        }
        let front = "甲|" + a + b + "乙", back = "甲" + a + b + "|乙"
        let after = "甲" + a + b + "Z乙"
        try await run(front, "R", "甲Z" + b + "乙", a)
        try await run(front, "RR", "甲Z乙", a+b)
        try await run(front, ">L", "甲Z" + b + "乙", a)
        try await run(front, "RL", "甲Z" + a+b + "乙")
        try await run(front, "→", "甲" + a + "Z" + b + "乙")
        for k in ["r", ">→"] { try await run(front, k, after) }
        try await run(front, ">←", "甲Z" + a+b + "乙")
        for k in ["L", "<>", "B", "←→"] { try await run(back, k, after) }
        for k in ["←←", "l"] { try await run(back, k, "甲" + a + b.dropLast() + "Z)乙") }
        try await run(back, "b", "甲" + a + b.dropLast() + "Z乙")
        try await run(front, "x", "甲Z" + a.dropFirst() + b + "乙")
        try await run("甲![甲|图](key.png)乙", "R", "甲![甲Z](key.png)乙", "图")
        try await run("甲![甲图](key.|png)乙", "R", "甲![甲图](key.Zng)乙", "p")
        for prefix in ["> 甲", "- 甲", "开头\r\n\r\n甲"] {
            try await run(prefix + "|" + a + "乙", "R", prefix + "Z乙", a)
        }
        for suffix in ["[链接](note.md)", "$x$"] { try await run("甲|" + a + suffix, ">", "甲Z" + suffix, a) }
        try await run("甲|" + a + "乙\n\n后文", "R>r", "甲" + a + "乙\n\nZ后文")
        try await run("甲|" + a + "乙\r\n\r\n后文", "RR→", "甲" + a + "乙Z\r\n\r\n后文")
        let left = "文甲乙丙丁戊己", right = "另甲乙丙丁戊己庚辛壬癸"
        for gap in ["\r\n\r\n", "\n\n"] {
            let l = left + gap, r = gap + right
            try await run(left + "|" + gap + a + r, "x", left + "Z" + a + r)
            for k in ["b", "B"] { try await run(l + a + gap + "|" + right, k, l + a + "Z" + right) }
            for k in ["→", "r", "↓"] { try await run(left + "|" + gap + a + r, k, l + "![Z](key.png)" + r, "甲图") }
            for k in ["←", "l", "↑"] { try await run(l + a + gap + "|" + right, k, l + "![Z](key.png)" + r, "甲图") }
            try await run(left + "|" + gap + a + r, "R", left + "Z" + a + r, gap, reverse: "L")
            try await run(l + a + gap + "|" + right, "L", l + a + "Z" + right, gap, reverse: "R")
            for x in [0, 2, 4] {
                let head = String(left.prefix(x)), tail = String(right.dropFirst(x))
                let selected = String(left.dropFirst(x)) + gap + a + gap + String(right.prefix(x))
                try await run(head + "|" + left.dropFirst(x) + gap + a + r, "D", head + "Z" + tail, selected, reverse: "U")
                try await run(l + a + gap + right.prefix(x) + "|" + tail, "U", head + "Z" + tail, selected, reverse: "D")
            }
            for (tail, content) in [("", ""), ("## 标题 **重**", "标题 **重**"), ("- 项目", "项目"), ("1. 有序", "有序"),
                                    ("- [ ] 任务", "任务"), ("> 引用", "引用"), (b,b)] {
                try await run(left + "|" + gap + a + (tail.isEmpty ? "" : gap + tail), "X", left + "Z" + content)
            }
            for alt in ["", "图[甲]乙"] {
                try await run(left + "|" + gap + "![\(alt)](key.png)" + r, "→", l + "![Z](key.png)" + r, alt)
            }
        }
        let lead = String(repeating: "这是一个很长的段落。\r\n\r\n", count: 1500) + "结尾\r\n\r\n之前正文"
        let end = "\r\n\r\n后续正文"
        let long = try await open(lead + "\r\n\r\n" + a + end, lead.utf16.count)
        long.scrollRangeToVisible(long.selectedRange())
        try send(long, "x")
        long.insertText("Z", replacementRange: long.selectedRange())
        try await waitForMarkdownLayout(editor, view: long)
        let box = try need(editor.probePictures.first, "Missing joined image")
        let caret = long.convert(window.convertFromScreen(long.firstRect(forCharacterRange: long.selectedRange(), actualRange: nil)), from: nil)
        try check(long.string == lead + "Z" + a + end && abs(caret.midY - box.midY) < 5 &&
                  box.midY > long.visibleRect.minY + 10 && box.midY < long.visibleRect.maxY - 10,
                  "Image at bottom \(box) caret \(caret) in \(long.visibleRect)")
        long.insertText("甲乙", replacementRange: long.selectedRange())
        try await waitForMarkdownLayout(editor, view: long)
        try capture(long, "bottom")
        try click(long, try need(editor.probePictures.first, "Image after typing"))
        try check(long.selectedRange() == NSRange(location: lead.utf16.count + 5, length: 2), "Label after join \(long.selectedRange())")
        let saved = try Data(contentsOf: folder.appendingPathComponent("key.png"))
        let savedLine = try Data(contentsOf: folder.appendingPathComponent("line.png"))
        try check(saved == pixels && savedLine == line, "Image file changed")
        return data
    }

    private static func mathInput(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4300, y: 50, width: 900, height: 700),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        var serial = 0
        let board = SourceEditor.menuBoard
        defer { board.releaseGlobally() }
        func open(_ source: String) async throws -> NSTextView {
            serial += 1
            editor.openDocument(path: "/fixture/math\(serial).md", text: source)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "No math editor")
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            try await waitForMarkdownLayout(editor, view: view)
            return view
        }
        let tab = try key(48, "\t", window: window)
        func paste(_ view: NSTextView, _ value: String) {
            board.clearContents()
            board.setString(value, forType: .string)
            view.paste(nil)
        }
        func capture(_ target: NSTextView, _ name: String) throws {
            let rect = target.visibleRect
            let bitmap = try need(target.bitmapImageRepForCachingDisplay(in: rect), "No formula bitmap")
            target.cacheDisplay(in: rect, to: bitmap)
            let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        if CommandLine.arguments.contains("--math-middle") || CommandLine.arguments.contains("--math-middle-wide") {
            let wide = CommandLine.arguments.contains("--math-middle-wide")
            let sum = (1...32).map { "a_{\($0)}^2" }.joined(separator: "+")
            let intro = "引言\r\n\r\n"
            let doc = intro + (wide ? "$$\r\n" + sum + "\\tag{A}\r\n$$\r\n\r\n" : "") +
                (1...100).map { "第 \($0) 段正文" }.joined(separator: "\r\n\r\n")
            let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(doc)
            if wide { _ = try await until("middle formula") { editor.resolvedDisplay(sum) && !editor.probePictures.isEmpty ? true : nil } }
            editor.layoutSubtreeIfNeeded()
            let scroll = try need(view.enclosingScrollView, "No outer scroll")
            let clip = scroll.contentView
            let selection = NSRange(location: 0, length: 2)
            editor.probeSelect(2, 0)
            clip.scroll(to: .zero)
            view.displayIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - bytes
            func count() -> Int { views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count }
            let controls = count()
            var anchor = view.convert(NSPoint(x: 180, y: 100), to: nil)
            if wide {
                let frame = try need(editor.probePictures.first, "No display frame")
                anchor = view.convert(NSPoint(x: frame.minX + 200, y: frame.minY + 12), to: nil)
            }
            func marker() -> Bool { scroll.subviews.contains { String(describing: type(of: $0)) == "AutoScrollIndicator" } }
            var receiver = view
            func pointer(_ type: NSEvent.EventType, x: CGFloat = 0, y: CGFloat = 0, flags: NSEvent.ModifierFlags = []) throws {
                let point = NSPoint(x: anchor.x + x, y: anchor.y - y)
                let screen = window.convertPoint(toScreen: point)
                let quartz = CGPoint(x: screen.x, y: CGDisplayBounds(CGMainDisplayID()).maxY - screen.y)
                let kind: CGEventType = switch type {
                case .otherMouseDown: .otherMouseDown
                case .otherMouseUp: .otherMouseUp
                case .otherMouseDragged: .otherMouseDragged
                default: .mouseMoved
                }
                let raw = try need(CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: quartz, mouseButton: .center), "Middle event")
                raw.flags = flags.contains(.shift) ? .maskShift : []
                let event = try need(NSEvent(cgEvent: raw), "AppKit middle event")
                if ReadingAutoScroll.consume(event) { return }
                if type == .otherMouseDown {
                    try check(event.buttonNumber == 2, "Button \(event.buttonNumber)")
                    receiver.otherMouseDown(with: event)
                }
            }
            func arm() throws { try pointer(.otherMouseDown); try pointer(.otherMouseUp) }
            func distance() -> CGFloat { wide ? editor.probeOffset : clip.bounds.minY }
            let origin = distance()
            let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
            try arm()
            let armMS = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            let armBytes = mallocBytes() - heap
            let activeViews = count()
            try check(marker() != baseline, "Middle activation wide=\(wide), visible=\(view.visibleRect), point=\(anchor)")
            try pointer(.mouseMoved, x: 6, y: 6)
            ReadingAutoScroll.probeAdvance(0.1)
            try check(!ReadingAutoScroll.probeTimer && distance() == origin, "Drift")
            try pointer(.mouseMoved, x: wide ? 92 : 0, y: wide ? 0 : 92)
            ReadingAutoScroll.probeAdvance(0.1)
            try pointer(.mouseMoved)
            try await Task.sleep(for: .milliseconds(120))
            view.displayIfNeeded()
            let moved = distance() - origin
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "armMS": armMS, "armBytes": armBytes, "activeViews": activeViews, "distance": moved,
                "typeMS": Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000, "typeBytes": mallocBytes() - heap]
            if baseline { return data }
            try check(abs(moved - 32) <= 1 && marker() && !ReadingAutoScroll.probeTimer &&
                view.selectedRange() == selection && window.firstResponder === view && editor.probeAnchor == 2 &&
                exact(doc, view.string) && (!wide || clip.bounds.minY == 0), "Middle movement \(data)")
            if !CommandLine.arguments.contains("--measure") {
                let rect = scroll.bounds
                let bitmap = try need(scroll.bitmapImageRepForCachingDisplay(in: rect), "Marker capture")
                scroll.cacheDisplay(in: rect, to: bitmap)
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("middle.png"))
            }
            if wide { try arm() }
            else { _ = ReadingAutoScroll.consume(try key(53, "\u{1b}", window: window)) }
            try check(!marker(), "Middle stop")
            if CommandLine.arguments.contains("--measure") { return data }
            try pointer(.otherMouseDown, flags: .shift)
            try check(!marker(), "Modified click")
            try pointer(.otherMouseDown)
            try pointer(.otherMouseDragged, x: wide ? 100 : 0, y: wide ? 0 : 100)
            try await Task.sleep(for: .milliseconds(140))
            try pointer(.otherMouseUp)
            try check(!marker() && distance() > origin + moved, "Hold and drag \(distance())")
            try arm()
            _ = ReadingAutoScroll.consume(EquationWheelEvent())
            try check(!marker(), "Wheel did not stop")
            try arm()
            editor.toggleMarkdownPresentation()
            try check(!marker(), "Mode cleanup")
            editor.toggleMarkdownPresentation()
            try await waitForMarkdownLayout(editor, view: view)
            try arm()
            try check(marker(), "Re-arm before switching")
            _ = try await open("Other")
            try check(!marker() && exact(view.string, doc), "Switch cleanup")
            if !wide {
                let code = "Intro\n\n> > ~~~js\n" + String(repeating: "> > const x = '" + String(repeating: "x", count: 190) + "';\n", count: 60) + "> > ~~~\n\nEnd"
                let target = try await open(code)
                let outer = try need(target.enclosingScrollView, "Code scroller")
                anchor = target.convert(NSPoint(x: 220, y: 165), to: nil)
                receiver = target
                try arm()
                try pointer(.mouseMoved, x: 92, y: 92)
                ReadingAutoScroll.probeAdvance(0.1)
                try check(abs(editor.probeCodeX - 32) <= 1 && abs(outer.contentView.bounds.minY - 32) <= 1, "Diagonal code movement")
                try pointer(.mouseMoved, x: -92, y: -92)
                ReadingAutoScroll.probeAdvance(0.1)
                ReadingAutoScroll.probeAdvance(0.1)
                try check(!ReadingAutoScroll.probeTimer && editor.probeCodeX == 0 && outer.contentView.bounds.minY == 0 &&
                          exact(target.string, code), "Stop at both limits")
                _ = ReadingAutoScroll.consume(try key(53, "\u{1b}", window: window))
                let links = "Link [local](#target)\n\n" + doc
                let link = try await open(links)
                let hit = link.firstRect(forCharacterRange: (links as NSString).range(of: "local"), actualRange: nil)
                anchor = window.convertPoint(fromScreen: NSPoint(x: hit.midX, y: hit.midY))
                receiver = link
                try arm()
                try check(!ReadingAutoScroll.probeTimer && link.enclosingScrollView?.subviews.contains {
                    String(describing: type(of: $0)) == "AutoScrollIndicator"
                } == false, "Middle click on link")
            }
            return data
        }
        if CommandLine.arguments.contains("--checkbox") {
            let body = "前文\r\n\r\n- [ ] 第一项\r\n  - [X] 子项\r\n- [x](x) 链接\r\n\r\n> - [ ] 引用\r\n\r\n1. [x] 有序"
            let initial = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let view = try await open(body)
            let layout = try need(view.layoutManager, "Task layout")
            let container = try need(view.textContainer, "Task container")
            layout.ensureLayout(for: container)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            func mouse(_ start: Int, _ type: NSEvent.EventType) throws {
                let glyph = layout.glyphIndexForCharacter(at: start)
                let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let point = view.convert(NSPoint(x: rect.midX + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y), to: nil)
                let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Task click")
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
            let anchor = NSRange(location: 0, length: 1)
            view.setSelectedRange(anchor)
            let heap = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            for marker in ["- [ ] 第一", "- [X]", "- [ ] 引用", "1. [x]"] {
                let at = (body as NSString).range(of: marker).location
                let offset = at + (marker as NSString).range(of: "[").location + 1
                let range = NSRange(location: offset, length: 1)
                let value = (body as NSString).character(at: offset) == 32 ? "x" : " "
                if baseline {
                    view.insertText(value, replacementRange: range)
                    view.setSelectedRange(anchor)
                } else {
                    try mouse(at, .leftMouseDown)
                    try check(exact(view.string, body), "Task changed on press")
                    try mouse(at, .leftMouseUp)
                }
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, (body as NSString).replacingCharacters(in: range, with: value)) &&
                          view.selectedRange() == anchor, "Toggle \\(marker): \\(view.string) \\(view.selectedRange())")
                view.undoManager?.undo()
                view.setSelectedRange(anchor)
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, body), "Checkbox undo")
            }
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                                       "typeMS": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, "typeBytes": mallocBytes() - heap]
            if !baseline {
                let at = (body as NSString).range(of: "- [ ]").location
                try mouse(at, .leftMouseDown)
                try mouse((body as NSString).range(of: "- [X]").location, .leftMouseUp)
                try check(exact(view.string, body), "Released over another task")
                try mouse(at, .leftMouseDown)
                editor.isEditable = false
                try mouse(at, .leftMouseUp)
                try check(exact(view.string, body), "Read-only task changed")
                editor.isEditable = true
                try capture(view, "tasks")
            }
            return data
        }
        if CommandLine.arguments.contains("--inline-code") {
            let samples = ["甲`abc\ndef`乙", "甲``abc\nq\ndef``乙", "> 甲`abc\n> def`乙",
                           "- 甲`abc\n  def`乙", "> - 甲`abc\n>   def`乙", "- > 甲`abc\n  > def`乙"]
            let body = "前文\n\n" + samples.joined(separator: "\n\n") + "\n\n甲`" + String(repeating: "word ", count: 32) + "end`乙"
            let initial = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let target = try await open(body)
            let manager = try need(target.layoutManager, "Code layout")
            let container = try need(target.textContainer, "Code container")
            manager.ensureLayout(for: container)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let heap = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<12 {
                for offset in [5, 9, 0] {
                    target.setSelectedRange(NSRange(location: offset, length: 0))
                    manager.ensureLayout(for: container)
                    target.displayIfNeeded()
                }
            }
            let total = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                                       "typeMS": total, "typeBytes": mallocBytes() - heap]
            if CommandLine.arguments.contains("--measure") { return data }
            try capture(target, "inline-code")
            for nl in ["\n", "\r\n"] {
                for sample in samples {
                    let value = ("前文\n\n" + sample + "\n\n后文").replacingOccurrences(of: "\n", with: nl)
                    let view = try await open(value)
                    let layout = try need(view.layoutManager, "Layout")
                    let text = value as NSString
                    for word in ["abc", "def"] {
                        let at = text.range(of: word).location
                        let mark = word == "abc" ? text.range(of: "`").location : at + 3
                        let width = sample.contains("``") ? 2 : 1
                        func advance() -> CGFloat {
                            let first = layout.glyphIndexForCharacter(at: mark)
                            let after = layout.glyphIndexForCharacter(at: mark + width)
                            return layout.location(forGlyphAt: after).x - layout.location(forGlyphAt: first).x
                        }
                        let pad = advance()
                        try check(abs(pad - 4.25) < 0.1, "Preview padding \\(pad) \\(sample) \\(word)")
                        try check(view.textStorage?.attribute(.backgroundColor, at: at, effectiveRange: nil) != nil, "Missing code shade")
                        view.setSelectedRange(NSRange(location: at + 1, length: 0))
                        try check(advance() > 4.25, "Missing delimiter")
                        view.insertText("X", replacementRange: view.selectedRange())
                        try check(view.string == text.replacingCharacters(in: NSRange(location: at + 1, length: 0), with: "X"), "Code insertion")
                        view.undoManager?.undo()
                        try check(exact(view.string, value), "Code undo")
                        view.setSelectedRange(NSRange(location: 0, length: 0))
                        try await waitForMarkdownLayout(editor, view: view)
                    }
                }
            }
            let original = "前文\r\n\r\n甲`abc\r\ndef`乙\r\n\r\n后文"
            for soft in [false, true] {
                let view = try await open(original)
                view.setSelectedRange(NSRange(location: (original as NSString).range(of: "ef").location, length: 0))
                if soft { view.keyDown(with: try key(36, "\r", modifiers: .shift, window: window)) }
                else { view.insertNewline(nil) }
                try check(exact(view.string, original.replacingOccurrences(of: "def", with: soft ? "d`\r\n`ef" : "d`\r\n\r\n`ef")), "Code split \\(view.string)")
                view.undoManager?.undo()
                try check(exact(view.string, original), "Code split undo")
            }
            let view = try await open(original)
            view.setSelectedRange((original as NSString).range(of: "bc\r\nde"))
            paste(view, "\nZ\n")
            try check(exact(view.string, original.replacingOccurrences(of: "bc\r\nde", with: "Z")), "Code paste")
            view.undoManager?.undo()
            try check(exact(view.string, original), "Code paste undo")
            return data
        }
        if CommandLine.arguments.contains("--inline-edge") {
            let prefix = "Intro\r\n\r\n"
            let rows: [(String, Bool, Bool, Bool)] = [
                ("A |`Alpha` B", false, false, false),
                ("A [Alpha](demo.md)| B", true, false, false),
                ("|**Alpha**", false, false, false),
                ("[**Alpha**](demo.md)|", true, false, false),
                ("A [Beta](demo.md)|[Alpha](next.md) B", false, false, false),
                ("A **Alpha**|`next` B", true, false, false),
                ("A `|Alpha` B", false, true, false),
                ("A [Alpha|](demo.md) B", true, true, false),
                ("## |Alpha", false, false, false),
                ("A [**Alpha**](demo.md)| B", true, false, true),
                ("A |__Alpha__ B", false, false, true),
                ("A [Alpha](demo.md)| B", true, false, true)
            ]
            let measuring = CommandLine.arguments.contains("--measure")
            let initial = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let doc = prefix + rows.map { $0.0.replacingOccurrences(of: "|", with: "") }.joined(separator: "\r\n\r\n") + "\r\n\r\nEnd"
            let target = try await open(doc)
            let manager = try need(target.layoutManager, "Missing layout")
            let container = try need(target.textContainer, "Missing container")
            manager.ensureLayout(for: container)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            var passed = 0, failures = [String]()
            let heap = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<(measuring ? 3 : 1) {
                var position = prefix.utf16.count
                for (marked, right, expanded, twice) in rows {
                    let row = marked.replacingOccurrences(of: "|", with: "")
                    let expected = position + (marked as NSString).range(of: "|").location
                    let word = position + (row as NSString).range(of: "Alpha").location
                    target.setSelectedRange(NSRange(location: expanded ? word + 2 : 1, length: 0))
                    editor.layoutSubtreeIfNeeded()
                    let run = manager.glyphRange(forCharacterRange: NSRange(location: word + (right ? 4 : 0), length: 1), actualCharacterRange: nil)
                    let box = manager.boundingRect(forGlyphRange: run, in: container)
                    try check(box.width > 0, "Missing glyph \(marked)")
                    let point = target.convert(NSPoint(x: box.minX + box.width * (right ? 0.78 : 0.22) + target.textContainerOrigin.x,
                                                       y: box.midY + target.textContainerOrigin.y), to: nil)
                    func click(_ count: Int) throws {
                        func event(_ type: NSEvent.EventType) throws -> NSEvent {
                            try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, eventNumber: count, clickCount: count, pressure: 1), "Edge mouse")
                        }
                        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                        target.mouseDown(with: try event(.leftMouseDown))
                        editor.layoutSubtreeIfNeeded()
                    }
                    var columns = [Int]()
                    if !measuring {
                        editor.onSelectionChange = { [weak editor] in
                            if let editor { columns.append(editor.location.column) }
                        }
                    }
                    try click(1)
                    editor.onSelectionChange = nil
                    let result = target.selectedRange()
                    if !measuring {
                        try check(columns.last == expected - position + 1 && editor.location.column == columns.last,
                                  "Stale column \(marked): \(columns), final \(editor.location.column)")
                    }
                    if twice { try click(2) }
                    let edit = NSRange(location: twice ? word : expected, length: twice ? 5 : 0)
                    if result == NSRange(location: expected, length: 0), target.selectedRange() == edit,
                       window.firstResponder === target { passed += 1 }
                    else { failures.append("\(marked) got \(result.location - position), second \(target.selectedRange()) expected \(edit)") }
                    position += row.utf16.count + 4
                    if !measuring && target.selectedRange() == edit {
                        target.insertText("Z", replacementRange: edit)
                        try await waitForMarkdownLayout(editor, view: target)
                        try check(exact(target.string, (doc as NSString).replacingCharacters(in: edit, with: "Z")), "Replace \(marked)")
                        target.undoManager?.undo()
                        try await waitForMarkdownLayout(editor, view: target)
                        try check(exact(target.string, doc), "Undo \(marked)")
                    }
                }
            }
            let total = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let net = mallocBytes() - heap
            if !baseline { try check(failures.isEmpty, failures.prefix(12).joined(separator: "\n")) }
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                    "typeMS": total, "typeBytes": net, "correct": passed, "failures": Array(failures.prefix(12))]
        }
        if CommandLine.arguments.contains("--footnote") {
            let doc = "开头\n\n[文内](#摘要) 和脚注[^a] 及公式 $\\eqref{eq:one}$\n\n" +
                "##   摘要在前\n\n# 摘要\n\n`[^a]` 和 `\\eqref{eq:one}`\n\n~~~\n[^a]: 假脚注\n$$\nx=2\\label{eq:one}\n$$\n~~~\n\n[^A]: 说明第一行\n    说明第二行\n\n" +
                "转义\\[^a] 和空引用[^m]\n\n" + String(repeating: "占位\n\n", count: 58) + "$$\nx=1\\label{eq:one}\\tag{7}\n$$\n\n尾部"
            let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(doc)
            _ = try await until("Footnote formula") { editor.probeMathFrames.isEmpty ? nil : true }
            let manager = try need(view.layoutManager, "Layout")
            let container = try need(view.textContainer, "Container")
            manager.ensureLayout(for: container)
            editor.layoutSubtreeIfNeeded()
            let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let net = mallocBytes() - bytes
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            func point(_ text: String, _ offset: Int = 0) -> NSPoint {
                let index = (doc as NSString).range(of: text).location + offset
                let glyph = manager.glyphIndexForCharacter(at: index)
                let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                return NSPoint(x: view.textContainerOrigin.x + box.midX, y: view.textContainerOrigin.y + box.midY)
            }
            func event(_ type: NSEvent.EventType, _ at: NSPoint) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: type, location: view.convert(at, to: nil), modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Footnote event")
            }
            func click(_ at: NSPoint) throws {
                NSApp.postEvent(try event(.leftMouseUp, at), atStart: true)
                view.mouseDown(with: try event(.leftMouseDown, at))
                view.displayIfNeeded()
            }
            let at = point("脚注[^a]", 4)
            let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
            try click(at)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            let live = mallocBytes() - heap
            let data: [String: Any] = ["milliseconds": duration, "netLiveMallocBytes": net, "controls": controls,
                                       "typeMS": elapsed, "typeBytes": live]
            if baseline { return data }
            let expected = "说明第一行\n说明第二行"
            try check(editor.probeNote == expected, "Bad footnote: \(editor.probeNote) at \(at)")
            try capture(view, "footnote")
            if CommandLine.arguments.contains("--measure") { return data }
            editor.probeMove(try event(.mouseMoved, point("开头")))
            try check(editor.probeNote.isEmpty, "Stale tip")
            for item in [("`[^a]", 3), ("转义\\[^a]", 5), ("[^m]", 2), ("[^A]:", 2), ("[^a]: 假", 2)] {
                try click(point(item.0, item.1))
                try check(editor.probeNote.isEmpty, "Unexpected note on " + item.0)
            }
            view.setSelectedRange(NSRange(location: 0, length: 0))
            editor.probeMove(try event(.mouseMoved, point("脚注[^a]", 4)))
            _ = try await until("note hover") { editor.probeNote == expected ? true : nil }
            let formula = try need(editor.probeMathFrames.first, "Equation")
            try click(NSPoint(x: formula.midX, y: formula.midY))
            try check(editor.probeNote.isEmpty && exact(view.string, doc) && view.visibleRect.minY > 0, "Scroll and dismiss")
            return data
        }
        if CommandLine.arguments.contains("--equation-wide") {
            let sum = (1...32).map { "a_{\($0)}^2" }.joined(separator: "+")
            let doc = "开头\r\n\r\n$$\r\n" + sum + "\\tag{A}\r\n$$\r\n\r\n结束"
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(doc)
            try await waitForMarkdownLayout(editor, view: view)
            _ = try await until("wide display") {
                editor.resolvedDisplay(sum) && !editor.probePictures.isEmpty ? true : nil
            }
            editor.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            func drag(_ box: NSRect, reverse: Bool) throws {
                func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
                    let point = view.convert(NSPoint(x: x, y: box.maxY - 6), to: nil)
                    return try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Thumb drag")
                }
                let x = reverse ? box.minX : box.maxX
                NSApp.postEvent(try event(.leftMouseUp, x), atStart: true)
                view.mouseDown(with: try event(.leftMouseDown, reverse ? box.midX : box.minX + 6))
                view.mouseDragged(with: try event(.leftMouseDragged, x))
                view.mouseUp(with: try event(.leftMouseUp, x))
                view.displayIfNeeded()
            }
            let frame = try need(editor.probePictures.first, "Long formula")
            let selection = view.selectedRange()
            try capture(view, "wide-left")
            let before = DispatchTime.now().uptimeNanoseconds, bytes = mallocBytes()
            try drag(frame, reverse: false)
            let duration = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            let net = mallocBytes() - bytes
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": duration, "typeBytes": net, "offset": editor.probeOffset]
            if baseline { return data }
            let offset = editor.probeOffset
            try check(offset > 100 && view.selectedRange() == selection, "Drag \(offset) \(frame) \(view.selectedRange())")
            try capture(view, "wide-right")
            view.setSelectedRange((doc as NSString).range(of: "a_"))
            editor.layoutSubtreeIfNeeded()
            let preview = try need(editor.probePreview, "Long formula preview")
            try check(editor.probeOffset == offset, "Lost offset on reveal")
            try drag(preview, reverse: true)
            try check(editor.probeOffset == 0 && exact(view.string, doc), "Preview drag")
            try capture(view, "wide-preview")
            let wheel = EquationWheelEvent()
            wheel.point = view.convert(NSPoint(x: preview.midX, y: preview.midY), to: nil)
            wheel.dx = -48
            view.scrollWheel(with: wheel)
            try check(editor.probeOffset == 48, "Preview wheel")
            let plain = try await open("开头\n\n$$\n" + sum + "\n$$\n\n结束")
            try await waitForMarkdownLayout(editor, view: plain)
            let box = try await until("untagged display") {
                editor.probeOffset >= 0 ? editor.probePictures.first : nil
            }
            wheel.point = plain.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            plain.scrollWheel(with: wheel)
            try check(editor.probeOffset == 48, "Display wheel")
            wheel.dx = 96
            plain.scrollWheel(with: wheel)
            try check(editor.probeOffset == 0, "Clamp at left")
            return data
        }
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--equation-") }) {
            let control = CommandLine.arguments.contains("--equation-control")
            let lead = "前文 $\\eqref{foo}$ 和 $\\ref{foo}$、$\\Z$\r\n\r\n正文 \\eqref{foo}"
            let body = "\\begin{align}a&=1\\\\\r\n\r\nb&=2\\end{align}\\label{foo}\\tag{A}"
            let gap = String(repeating: "\r\n\r\n隔行", count: 30)
            let tagged = lead + gap + "\r\n\r\n$$\r\n" + body + "\r\n$$\r\n\r\n下文" + gap
            let expected = "\\begin{aligned}a&=1\\\\\nb&=2\\end{aligned}"
            let ready = "前文 $\\text{(A)}$ 和 $\\text{A}$、$\\mathbb{Z}$\r\n\r\n正文 \\eqref{foo}"
            let doc = control ? ready + gap + "\r\n\r\n$$\r\n" + expected + "\r\n$$\r\n\r\n下文" + gap : tagged
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(doc)
            let manager = try need(view.layoutManager, "Missing layout")
            let container = try need(view.textContainer, "Missing container")
            let at = (doc as NSString).range(of: "$$").location
            func frame(_ index: Int) -> NSRect {
                let glyph = manager.glyphIndexForCharacter(at: index)
                return manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            }
            func jump(_ index: Int) throws {
                let box = frame(index)
                let point = view.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
                func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                    try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .command,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Reference click")
                }
                NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
                view.mouseDown(with: try mouse(.leftMouseDown))
                editor.layoutSubtreeIfNeeded()
            }
            func settle(_ tag: String) async throws {
                try await waitForMarkdownLayout(editor, view: view)
                _ = try await until("display and inline assets " + tag) {
                    editor.resolvedDisplay(editor.probeDisplayValue) && editor.probeMathFrames.count >= 3 ? true : nil
                }
                manager.ensureLayout(for: container)
                editor.layoutSubtreeIfNeeded()
                if !baseline {
                    try check(editor.probeDisplayValue.replacingOccurrences(of: "\r\n", with: "\n") == expected &&
                        editor.probeTag == (control ? "" : tag) && editor.probeInlineMath == ["\\text{(" + tag + ")}", "\\text{" + tag + "}", "\\mathbb{Z}"],
                        "Projection \(editor.probeDisplayValue.debugDescription) \(editor.probeTag) \(editor.probeInlineMath)")
                }
            }
            try await settle("A")
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let marker = (doc as NSString).range(of: "A}")
            let bytes = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
            let selection = control ? NSRange(location: 0, length: ready.utf16.count) : NSRange(location: marker.location, length: 1)
            let replacement = control ? ready.replacingOccurrences(of: "A", with: "B") : "B"
            view.setSelectedRange(selection)
            view.insertText(replacement, replacementRange: selection)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            try await settle("B")
            let duration = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            let net = mallocBytes() - bytes
            try check(exact(view.string, (doc as NSString).replacingCharacters(in: selection, with: replacement)), "Equation tag edit altered source")
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": duration, "typeBytes": net, "tag": editor.probeTag]
            if control || baseline || CommandLine.arguments.contains("--measure") { return data }
            view.undoManager?.undo()
            view.setSelectedRange(NSRange(location: 0, length: 0))
            try await settle("A")
            try check(exact(view.string, doc), "Undo tag")
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
            editor.layoutSubtreeIfNeeded()
            try capture(view, "reference")
            for index in [(doc as NSString).range(of: "$\\eqref").location, (doc as NSString).range(of: "正文").location + 5] {
                view.scrollRangeToVisible(NSRange(location: 0, length: 0))
                try check(!frame(at).intersects(view.visibleRect), "Display must start offscreen")
                try jump(index)
                try check(frame(at).intersects(view.visibleRect) && exact(view.string, doc), "Reference failed at \(index) to \(frame(at)) in \(view.visibleRect)")
                try capture(view, "jump-\(index)")
            }
            let single = "前文\n\n$$\nU=x^2\n\\label{eq:float-random}$$\n\n后文"
            let other = try await open(single)
            _ = try await until("same-line tag") { editor.resolvedDisplay("U=x^2") ? true : nil }
            try check(editor.probeTag == "eq:float-random" && exact(other.string, single), "Same-line display label")
            try capture(other, "same-line")
            return data
        }
        if CommandLine.arguments.contains("--display-preview") {
            let start = DispatchTime.now().uptimeNanoseconds, initial = mallocBytes()
            let doc = "前文\r\n\r\n$$\r\nx\r\n$$\r\n\r\n下文"
            let view = try await open(doc)
            _ = try await until("initial display") { editor.resolvedDisplay("x") ? true : nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let manager = try need(view.layoutManager, "Missing layout")
            let container = try need(view.textContainer, "Missing container")
            func row(_ word: String) -> NSRect {
                let offset = (view.string as NSString).range(of: word).location
                return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
                    .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            }
            let heap = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
            view.setSelectedRange((doc as NSString).range(of: "x"))
            view.insertText("x^2", replacementRange: view.selectedRange())
            let sync = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            try await waitForMarkdownLayout(editor, view: view)
            _ = try await until("edited display") { editor.resolvedDisplay("x^2") ? true : nil }
            manager.ensureLayout(for: container)
            editor.layoutSubtreeIfNeeded()
            let duration = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
            let net = mallocBytes() - heap
            let box = editor.probePreview
            if !baseline {
                let frame = try need(box, "Missing display preview")
                try check(frame.minY >= row("x^2").maxY && frame.maxY <= row("下文").minY && frame.height > 5,
                          "Preview overlaps source or next paragraph \(frame)")
                try check(exact(view.string, doc.replacingOccurrences(of: "x", with: "x^2")), "Preview altered text")
                if !CommandLine.arguments.contains("--measure") {
                    try capture(view, "display-preview")
                    view.setSelectedRange(NSRange(location: 0, length: 0))
                    try check(editor.probePreview == nil, "Stale display preview")
                    view.undoManager?.undo()
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(exact(view.string, doc), "Undo edited display")
                }
            }
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                    "typeMS": duration, "typeBytes": net, "immediateMS": sync, "preview": box != nil]
        }
        if CommandLine.arguments.contains("--display-enter") || CommandLine.arguments.contains("--display-warm") {
            let measuring = CommandLine.arguments.contains("--measure")
            var count = 0
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let base = try await open("正文\r\n\r\n$$\r\n\r\n下文")
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let live = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let enter = try key(36, "\r", window: window)
            var data: [String: Any] = ["milliseconds": duration, "netLiveMallocBytes": live, "controls": controls]
            for raw in [true, false] {
                for marker in ["$$", "\\["] {
                    let close = marker == "$$" ? marker : "\\]"
                    for nl in ["\r\n", "\n"] {
                        for paired in [false, true] {
                            let prefix = "正文" + nl + nl + marker
                            let tail = nl + nl + "下文"
                            let doc = prefix + (paired ? close : "") + tail
                            let view = count == 0 ? base : try await open(doc)
                            if raw { editor.toggleMarkdownPresentation() }
                            let start = prefix.utf16.count
                            view.setSelectedRange(NSRange(location: start, length: 0))
                            if measuring && CommandLine.arguments.contains("--display-warm") {
                                view.keyDown(with: enter)
                                view.undoManager?.undo()
                                try check(exact(view.string, doc), "Warm-up changed text")
                                view.setSelectedRange(NSRange(location: start, length: 0))
                                editor.layoutSubtreeIfNeeded()
                            }
                            let bytes = mallocBytes(), before = DispatchTime.now().uptimeNanoseconds
                            view.keyDown(with: enter)
                            if !raw { try await waitForMarkdownLayout(editor, view: view) }
                            editor.layoutSubtreeIfNeeded()
                            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - before) / 1_000_000
                            let net = mallocBytes() - bytes
                            count += 1
                            let ok = exact(view.string, prefix + nl + nl + close + tail) &&
                                view.selectedRange() == NSRange(location: start + nl.utf16.count, length: 0)
                            if !baseline { try check(ok, "Completion raw=\(raw) \(doc.debugDescription) got \(view.string.debugDescription), \(view.selectedRange())") }
                            if measuring {
                                data["typeMS"] = elapsed
                                data["typeBytes"] = net
                                data["complete"] = ok
                                return data
                            }
                            view.undoManager?.undo()
                            try check(exact(view.string, doc), "Undo \(doc.debugDescription)")
                            if raw { editor.toggleMarkdownPresentation() }
                            try await waitForMarkdownLayout(editor, view: view)
                        }
                    }
                }
                for (doc, offset) in [("$$\nx\n$$", 7), ("$$\nx\n$$", 2), ("~~~\n$$\n~~~", 6), ("文中 $$", 5), ("$x$", 3)] {
                    let view = try await open(doc)
                    if raw { editor.toggleMarkdownPresentation() }
                    view.setSelectedRange(NSRange(location: offset, length: 0))
                    view.keyDown(with: enter)
                    try check(view.string.filter { $0 == "$" }.count == doc.filter { $0 == "$" }.count,
                              "Duplicate delimiters \(view.string.debugDescription)")
                    if raw { editor.toggleMarkdownPresentation() }
                    try await waitForMarkdownLayout(editor, view: view)
                    count += 1
                }
            }
            let liveView = try await open("")
            for character in "$$" { liveView.insertText(String(character), replacementRange: liveView.selectedRange()) }
            liveView.keyDown(with: enter)
            try await waitForMarkdownLayout(editor, view: liveView)
            let skeleton = liveView.string.replacingOccurrences(of: "\r\n", with: "\n")
            try check(skeleton == "$$\n\n$$" && editor.probePreview == nil, "Empty display \(skeleton.debugDescription)")
            liveView.insertText("x", replacementRange: liveView.selectedRange())
            try await waitForMarkdownLayout(editor, view: liveView)
            let box = try await until("live display x") { editor.resolvedDisplay("x") ? editor.probePreview : nil }
            let manager = try need(liveView.layoutManager, "Display layout")
            let glyph = manager.glyphIndexForCharacter(at: (liveView.string as NSString).range(of: "x").location)
            let body = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(
                dx: liveView.textContainerOrigin.x, dy: liveView.textContainerOrigin.y)
            try check(box.minY >= body.maxY && box.height > 5 && liveView.visibleRect.contains(box) &&
                      liveView.string.replacingOccurrences(of: "\r\n", with: "\n") == "$$\nx\n$$", "Display \(box) vs \(body)")
            try capture(liveView, "display-enter")
            data["cases"] = count
            return data
        }
        if CommandLine.arguments.contains("--word-click") {
            let prefix = "Intro\r\n\r\n"
            var rows: [(String, String, Int, CGFloat, Bool)] = [
                ("请检查公式编号", "公式", 1, 0.30, false),
                ("修改Markdown文档", "Markdown", 4, 0.30, false),
                ("前面有两个变量 B", "变量", 0, 0.30, false),
                ("甲**检查公式编号**乙", "检查", 0, 0.22, false),
                ("甲`检查公式编号`乙", "公式", 0, 0.30, false),
                ("甲[另见](a.md)[检查公式编号](b.md)[下文](next.md)乙", "编号", 1, 0.78, false),
                ("甲[**检查公式编号**](demo.md)乙", "公式", 1, 0.30, true),
                ("> 请检查公式编号", "公式", 0, 0.30, false)
            ]
            let measuring = CommandLine.arguments.contains("--measure")
            let initial = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            if !measuring {
                rows += [("__Alpha__ B", "Alpha", 0, 0.25, false),
                         ("__file_name__ B", "file_name", 3, 0.25, false),
                         ("# 检查公式编号", "检查", 1, 0.75, false),
                         ("正文[公式](test.md)编号", "公式", 0, 0.25, false)]
            }
            let doc = prefix + rows.map { $0.0 }.joined(separator: "\r\n\r\n") + "\r\n\r\nEnd"
            let target = try await open(doc)
            let manager = try need(target.layoutManager, "Missing layout")
            let container = try need(target.textContainer, "Missing container")
            manager.ensureLayout(for: container)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            var passed = 0, failures = [String]()
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<(measuring ? 5 : 1) {
                var position = prefix.utf16.count
                for (row, word, index, fraction, expanded) in rows {
                    let local = (row as NSString).range(of: word)
                    let desired = NSRange(location: position + local.location, length: local.length)
                    position += row.utf16.count + 4
                    target.setSelectedRange(NSRange(location: expanded ? desired.location + 1 : 0, length: 0))
                    editor.layoutSubtreeIfNeeded()
                    let run = manager.glyphRange(forCharacterRange: NSRange(location: desired.location + index, length: 1), actualCharacterRange: nil)
                    let box = manager.boundingRect(forGlyphRange: run, in: container)
                    try check(box.width > 0, "Missing glyph \(row)")
                    let point = target.convert(NSPoint(x: box.minX + box.width * fraction + target.textContainerOrigin.x,
                                                       y: box.midY + target.textContainerOrigin.y), to: nil)
                    func event(_ type: NSEvent.EventType, _ count: Int, _ shift: CGFloat = 0) throws -> NSEvent {
                        try need(NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x + shift, y: point.y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: count, clickCount: count, pressure: 1), "Word pointer")
                    }
                    NSApp.postEvent(try event(.leftMouseUp, 1), atStart: true)
                    target.mouseDown(with: try event(.leftMouseDown, 1))
                    editor.layoutSubtreeIfNeeded()
                    try check(target.selectedRange().length == 0, "Unexpected single selection")
                    NSApp.postEvent(try event(.leftMouseUp, 2, 1), atStart: true)
                    NSApp.postEvent(try event(.leftMouseDragged, 2, 1), atStart: true)
                    if !measuring { SourceEditor.wordSelections = [] }
                    target.mouseDown(with: try event(.leftMouseDown, 2))
                    if let held = SourceEditor.wordSelections {
                        SourceEditor.wordSelections = nil
                        if held.isEmpty || !held.allSatisfy({ $0 == desired }) { failures.append("Held \(row) \(held) vs \(desired)") }
                    }
                    editor.layoutSubtreeIfNeeded()
                    let result = target.selectedRange()
                    if result == desired && window.firstResponder === target { passed += 1 }
                    else { failures.append("\(row) got \(result) \((doc as NSString).substring(with: result)) expected \(desired)"); continue }
                    if !measuring {
                        if row == rows[0].0 {
                            NSApp.postEvent(try event(.leftMouseUp, 3), atStart: true)
                            target.mouseDown(with: try event(.leftMouseDown, 3))
                            let line = (doc as NSString).substring(with: target.selectedRange())
                            try check(line.trimmingCharacters(in: .newlines) == row, "Triple click \(line.debugDescription)")
                            target.setSelectedRange(result)
                        }
                        target.insertText("Z", replacementRange: result)
                        try await waitForMarkdownLayout(editor, view: target)
                        try check(exact(target.string, (doc as NSString).replacingCharacters(in: desired, with: "Z")), "Replace \(word)")
                        target.undoManager?.undo()
                        try await waitForMarkdownLayout(editor, view: target)
                        try check(exact(target.string, doc), "Restore \(word)")
                    }
                }
            }
            let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let net = mallocBytes() - heap
            if !baseline { try check(failures.isEmpty, failures.prefix(8).joined(separator: "\n")) }
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                    "typeMS": duration, "typeBytes": net, "correct": passed, "failures": Array(failures.prefix(8))]
        }
        if CommandLine.arguments.contains("--math-words") {
            let measuring = CommandLine.arguments.contains("--measure")
            let original = "甲$p+q$乙\\(x+y\\)丙"
            let heap = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let base = try await open(original)
            _ = try await until("render formulas") { editor.probeMathFrames.count == 2 ? true : nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let left = try key(123, "\u{f702}", modifiers: [.option], window: window)
            let right = try key(124, "\u{f703}", modifiers: [.option], window: window)
            if measuring {
                let bytes = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                var correct = 0
                for _ in 0..<20 {
                    for (offset, event, expected) in [(6, left, 1), (7, right, 14)] {
                        base.setSelectedRange(NSRange(location: offset, length: 0))
                        base.keyDown(with: event)
                        editor.layoutSubtreeIfNeeded()
                        if base.selectedRange() == NSRange(location: expected, length: 0) { correct += 1 }
                    }
                }
                try await waitForMarkdownLayout(editor, view: base)
                let duration = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                let used = mallocBytes() - bytes
                if !baseline { try check(correct == 40, "Correct moves: \(correct)") }
                return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls, "typeMS": duration, "typeBytes": used, "correct": correct]
            }
            var count = 0
            func move(_ input: String, _ expected: String, _ event: NSEvent, sourceMode: Bool = false) async throws {
                count += 1
                let source = input.replacingOccurrences(of: "|", with: "")
                let view = try await open(source)
                if sourceMode { editor.toggleMarkdownPresentation() }
                let start = (input as NSString).range(of: "|").location
                let end = (expected as NSString).range(of: "|").location
                let selected = event.modifierFlags.contains(.shift) ? 1 : 0
                view.setSelectedRange(NSRange(location: start, length: 0))
                view.keyDown(with: event)
                editor.layoutSubtreeIfNeeded()
                try check(window.firstResponder === view && exact(view.string, source) && view.selectedRange() == NSRange(location: end, length: selected),
                          "Move \(count) \(input) → \(expected), got \(view.selectedRange())")
                view.insertText("Z", replacementRange: view.selectedRange())
                if !sourceMode { try await waitForMarkdownLayout(editor, view: view) }
                try check(exact(view.string, expected.replacingOccurrences(of: "|", with: "Z")), "Typing after move \(count)")
                view.undoManager?.undo()
                if !sourceMode { try await waitForMarkdownLayout(editor, view: view) }
                try check(exact(view.string, source), "Undo move \(count)")
            }
            for formula in ["$p+q$", "$$p+q$$", "\\(p+q\\)", "\\[p+q\\]"] {
                let prefix = "第一段\r\n\r\n甲" + formula + "，"
                try await move(prefix + formula + "|乙", prefix + "|" + formula + "乙", left)
                try await move("甲" + formula.replacingOccurrences(of: "+", with: "+|"), "甲|" + formula, left)
                let forward = formula.hasPrefix("$") ? formula.replacingOccurrences(of: "p", with: "|p") : formula + "|"
                try await move("|" + formula + "乙", forward + "乙", right)
            }
            for (input, output) in [
                ("甲\\(p|+q\\)乙", "甲\\(p+q\\)|乙"), ("甲$p|+q$乙", "甲$p+|q$乙"),
                ("甲$p| + q$乙", "甲$p + q$|乙"), ("甲$a|+b+c$乙", "甲$a+|b+c$乙"),
                ("甲$a|+b+c+d$乙", "甲$a+b+c+d$|乙"), ("甲$|a+b+c$乙", "甲$a+b+c$|乙"),
                ("甲$a|/b/c/d$乙", "甲$a/|b/c/d$乙"), ("甲$x|^{a+b+c+d}$乙", "甲$x^{|a+b+c+d}$乙"),
                ("甲$\\|frac{a+b}{c+d}$乙", "甲$\\frac|{a+b}{c+d}$乙")
            ] { try await move(input, output, right) }
            try await move("甲$p+q$|乙", "甲$p+q|$乙", key(123, "\u{f702}", window: window))
            try await move("甲$p+q$|乙", "甲$p+q|乙", key(123, "\u{f702}", modifiers: [.option, .shift], window: window))
            try await move("> 甲$p+q$|乙", "> 甲|$p+q$乙", key(123, "\u{f702}", modifiers: [.control], window: window))
            try await move("- 甲|\\[p+q\\]乙", "- 甲\\[p+q\\]|乙", right)
            let wide = "\\(" + Array(repeating: "x_{n}^2", count: 27).joined(separator: "+") + "\\)"
            try await move("甲|" + wide + "乙", "甲" + wide + "|乙", right)
            try await move("甲" + wide + "|乙", "甲|" + wide + "乙", left)
            try await move("甲$p+q$|乙", "甲$p+q|$乙", left, sourceMode: true)
            return ["cases": count]
        }
        let single = CommandLine.arguments.contains("--math-line")
        let original = single ? "前文\r\n\r\n甲 $x+y$ 乙和 $z+w$ 丙\r\n\r\n后文" : "前文\r\n\r\n甲$x+\r\ny$乙和$z+\r\nw$丙\r\n\r\n后文"
        let selected = (original as NSString).range(of: single ? "z+w" : "z+\r\nw")
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let view = try await open(original)
        if single || !baseline {
            _ = try await until("two rendered formulas") { editor.probeMathFrames.count == 2 ? true : nil }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        if !baseline && !CommandLine.arguments.contains("--measure") { try capture(view, "read") }
        let bytes = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        if single || !baseline {
            let rects = editor.probeMathFrames
            try check(rects[1].minX > rects[0].maxX && abs(rects[1].midY - rects[0].midY) < 3, "Row mismatch \(rects)")
            let point = view.convert(NSPoint(x: rects[1].midX, y: rects[1].midY), to: nil)
            let event = try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Math click")
            view.mouseDown(with: event)
            if !baseline { try check(view.selectedRange() == selected, "Click \(view.selectedRange()) expected \(selected)") }
        } else { view.setSelectedRange(selected) }
        if !baseline && !CommandLine.arguments.contains("--measure") {
            try capture(view, "tip")
            let (frame, pieces) = editor.probeTip
            try check(!frame.isEmpty && pieces > 0 && view.visibleRect.contains(frame), "No rendered TeX tip \(frame), \(pieces)")
        }
        let click = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        view.keyDown(with: tab)
        let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        try await waitForMarkdownLayout(editor, view: view)
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "clickMS": click, "typeMS": typed, "immediateMS": immediate, "typeBytes": net, "source": view.string]
        if baseline { return data }
        try check(exact(view.string, (original as NSString).replacingCharacters(in: selected, with: "\t")), "Tab \(view.string.debugDescription)")
        if single || CommandLine.arguments.contains("--measure") { return data }
        view.undoManager?.undo()
        try check(exact(view.string, original) && view.selectedRange() == selected, "Multiline undo")
        try await waitForMarkdownLayout(editor, view: view)
        paste(view, "\nx^2\r\n")
        try check(exact(view.string, (original as NSString).replacingCharacters(in: selected, with: "x^2")), "Multiline paste")
        for nl in ["\r\n", "\n"] {
            for (left, right) in [("$","$"), ("$$","$$"), ("\\(","\\)"), ("\\[","\\]"), ("`","`")] {
                let input = "前文" + nl + nl + "甲$a$乙" + left + "p+q" + right + "丙" + nl + nl + "后文"
                let body = (input as NSString).range(of: "p+q")
                let target = try await open(input)
                func replace(_ offset: Int, _ length: Int, _ clipboard: String?, _ expected: String) async throws {
                    let selection = NSRange(location: body.location + offset, length: length)
                    target.setSelectedRange(selection)
                    if let clipboard { paste(target, clipboard) } else { target.keyDown(with: tab) }
                    let changed = (input as NSString).replacingCharacters(in: selection, with: expected)
                    try check(exact(target.string, changed) && target.selectedRange() == NSRange(location: selection.location + expected.utf16.count, length: 0),
                        "Replace \(left) \(selection) \(String(describing: clipboard)) got \(target.string.debugDescription) \(target.selectedRange())")
                    if length == 0 && expected.isEmpty { return }
                    target.undoManager?.undo()
                    try check(exact(target.string, input) && target.selectedRange() == selection, "Undo \(left) \(selection)")
                    target.undoManager?.redo()
                    try check(exact(target.string, changed), "Redo \(left)")
                    target.undoManager?.undo()
                    try await waitForMarkdownLayout(editor, view: target)
                }
                if left != "`" {
                    try await replace(0, 3, nil, "\t")
                    try await replace(3, 0, nil, "\t")
                }
                try await replace(0, 3, "\r\n\nx^2\r\r\n", "x^2")
                try await replace(0, 0, "\ny", "y")
                try await replace(3, 0, "z\r", "z")
                try await replace(2, 1, "\n u\n v \n", " u" + nl + " v ")
                try await replace(0, 1, "\r\n", "")
                try await replace(0, 3, "\n\n", "")
                try await replace(1, 0, "\r", "")
            }
            for (row, body) in [("> 甲$x+\n> y$乙", "x+\n> y"), ("- 甲$x+\n  y$乙", "x+\n  y"),
                                ("甲$$x+\ny$$乙", "x+\ny"), ("甲`x+\ny`乙", "x+\ny")] {
                let source = ("前文\n\n" + row + "\n\n后文").replacingOccurrences(of: "\n", with: nl)
                let range = (source as NSString).range(of: body.replacingOccurrences(of: "\n", with: nl))
                let target = try await open(source)
                if !row.contains("`") {
                    _ = try await until("formula \(row)") { editor.probeMathFrames.count == 1 ? true : nil }
                }
                target.setSelectedRange(range)
                paste(target, "\r\nx+y\n")
                try check(exact(target.string, (source as NSString).replacingCharacters(in: range, with: "x+y")), "Spanning \(row)")
                target.undoManager?.undo()
                try check(exact(target.string, source) && target.selectedRange() == range, "Spanning undo \(row)")
            }
        }
        window.setContentSize(NSSize(width: 495, height: 650))
        let sum = (1...32).map { "a_{\($0)}^2" }.joined(separator: "+")
        let text = "开头\n\n这里的展开式为 $" + sum + "$，下文是解释。\n\n解释文字\n\n结束"
        let long = try await open(text)
        _ = try await until("long formula") { editor.probeMathFrames.count > 1 ? true : nil }
        let body = (text as NSString).range(of: sum)
        let frames = editor.probeMathFrames
        try check(frames.last!.minY > frames.first!.minY && frames.allSatisfy { long.visibleRect.contains($0) }, "Read slices \(frames)")
        let point = long.convert(NSPoint(x: frames.last!.midX, y: frames.last!.midY), to: nil)
        long.mouseDown(with: try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Long math click"))
        try check(long.selectedRange() == body, "Last slice selected \(long.selectedRange())")
        try capture(long, "long")
        let (box, count) = editor.probeTip
        try check(count > 1 && box.height > 45 && long.visibleRect.contains(box), "Long preview \(box) with \(count) pieces")
        let note = long.firstRect(forCharacterRange: (text as NSString).range(of: "解释文字"), actualRange: nil)
        let local = long.convert(window.convertFromScreen(note), from: nil)
        try check(!box.intersects(local), "Preview \(box) covers prose \(local)")
        long.setSelectedRange(NSRange(location: 0, length: 0))
        try capture(long, "closed")
        try check(editor.probeTip.0.isEmpty, "Tip did not close")
        return data
    }

    // Windows CheckInlineBreaksAsync uses bars for UTF-16 selection and caret positions.
    private static func split(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4300, y: 50, width: 900, height: 700),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        var serial = 0
        func replay(_ before: String, _ after: String, _ soft: Bool = false, rapid: Bool = false, directUndo: Bool = false) async throws -> [String: Any] {
            serial += 1
            let nl = serial % 2 == 0 ? "\n" : "\r\n"
            let tail = nl + nl + (rapid ? String(repeating: "春", count: 16300) : "尾段")
            let parts = before.components(separatedBy: "|")
            let original = parts.joined().replacingOccurrences(of: "\n", with: nl) + tail
            let expected = after.replacingOccurrences(of: "\n", with: nl) + tail
            let initial = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            editor.openDocument(path: "/fixture/split\(serial).md", text: original)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing split editor")
            window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            view.setSelectedRange(NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0))
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - initial
            let event = try key(36, "\r", modifiers: soft ? .shift : [], window: window)
            let bytes = mallocBytes()
            let begin = DispatchTime.now().uptimeNanoseconds
            if rapid { view.insertText("K", replacementRange: view.selectedRange()) }
            view.keyDown(with: event)
            let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            try await waitForMarkdownLayout(editor, view: view)
            let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let net = mallocBytes() - bytes
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": typed, "immediateMS": immediate, "typeBytes": net, "source": view.string]
            if baseline { return data }
            let caret = (expected as NSString).range(of: "|").location
            let result = expected.replacingOccurrences(of: "|", with: "")
            try check(exact(view.string, result) && view.selectedRange() == NSRange(location: caret, length: 0),
                "Split \(before) expected \(expected.prefix(90).debugDescription) got \(view.string.prefix(90).debugDescription) \(view.selectedRange())")
            if CommandLine.arguments.contains("--measure") { return data }
            if !directUndo {
                view.insertText("Z", replacementRange: view.selectedRange())
                try check(exact(view.string, expected.replacingOccurrences(of: "|", with: "Z")), "Input after \(before)")
                view.undoManager?.undo()
                try check(exact(view.string, result), "Undo typing after \(before) got \(view.string.prefix(80).debugDescription)")
            }
            view.undoManager?.undo()
            let restored = rapid ? before.replacingOccurrences(of: "|", with: "K") + tail : original
            try check(exact(view.string, restored), "Undo split \(before) got \(view.string.prefix(75).debugDescription)")
            return data
        }
        let data = try await replay("A [`be|ta`](demo.md) B", "A [`be`](demo.md)\n\n[`|ta`](demo.md) B")
        if baseline || CommandLine.arguments.contains("--measure") { return data }
        let cases: [(String, String, Bool)] = [
            ("**Alp|ha $x$ Br|avo**", "**Alp**\n\n**|avo**", false),
            ("*Alp|ha Br|avo*", "*Alp*\n\n*|avo*", false),
            ("~~Alp|ha Br|avo~~", "~~Alp~~\n\n~~|avo~~", false),
            ("<u>Alp|ha Br|avo</u>", "<u>Alp</u>\n\n<u>|avo</u>", false),
            ("**Alp|ha** [Br|avo](demo.md)", "**Alp\n\n|avo](demo.md)", false),
            ("Alp|ha `Br|avo`", "Alp\n\n|avo`", false),
            ("甲 **ab|cd** 乙", "甲 **ab**\n\n**|cd** 乙", false),
            ("甲 **ab|cd** 乙", "甲 **ab**\n|**cd** 乙", true),
            ("> *ab|cd*", "> *ab*\n> |*cd*", true),
            ("- `ab|cd`", "- `ab`\n  |`cd`", true),
            ("甲 `ab|`", "甲 `ab`\n|", true),
            ("~~ab|cd~~", "~~ab~~\n|~~cd~~", true),
            ("<u>ab|cd</u>", "<u>ab</u>\n|<u>cd</u>", true),
            ("## ab|cd", "## ab\n\n## |cd", true),
            ("[ab|cd](demo.md)", "[ab](demo.md)\n|[cd](demo.md)", true),
            ("A `a|bc|d` B", "A `a`\n|`d` B", true),
            ("甲 `be|ta` 乙", "甲 `be`\n\n`|ta` 乙", false),
            ("`be|ta`", "`be`\n\n`|ta`", false),
            ("A `|beta` B", "A \n\n|`beta` B", false),
            ("A `beta|` B", "A `beta`\n\n| B", false),
            ("A `|beta|` B", "A \n\n| B", false),
            ("A `|be|ta` B", "A \n\n`|ta` B", false),
            ("A `be|ta|` B", "A `be`\n\n| B", false),
            ("A `b|et|a` B", "A `b`\n\n`|a` B", false),
            ("甲 ``ab|`cd`` 乙", "甲 ``ab``\n\n`` |`cd `` 乙", false),
            ("甲 ``ab`|cd`` 乙", "甲 `` ab` ``\n\n``|cd`` 乙", false),
            ("A **`be|ta`** B", "A **`be`**\n\n**`|ta`** B", false),
            ("A [`be|ta`](demo.md) B", "A [`be`](demo.md)\n\n[`|ta`](demo.md) B", false),
            ("> > 甲 `be|ta`", "> > 甲 `be`\n> >\n> > `|ta`", false),
            ("9. A `be|ta`", "9. A `be`\n10. `|ta`", false),
            ("> - [x] A `b|et|a`", "> - [x] A `b`\n> - [ ] `|a`", false),
            ("A [li|nk](demo.md) B", "A [li](demo.md)\n\n[|nk](demo.md) B", false),
            ("A [|link](demo.md) B", "A \n\n[|link](demo.md) B", false),
            ("A [link|](demo.md) B", "A [link](demo.md)\n\n[|](demo.md) B", false),
            ("A [|link|](demo.md) B", "A \n\n[|](demo.md) B", false),
            ("A [l|in|k](demo.md) B", "A [l](demo.md)\n\n[|k](demo.md) B", false),
            ("A [li|nk]() B", "A [li]()\n\n[|nk]() B", false),
            ("A [link](de|mo.md) B", "A [link](demo.md)\n\n| B", false),
            ("A [link](de|mo|.md) B", "A [link](de.md)\n\n| B", false),
            ("A [link](|demo.md|) B", "A [link]()\n\n| B", false),
            ("[a\\|]b](#local)", "[a](#local)\n\n[|\\]b](#local)", false),
            ("[**li|nk**](x.md)", "[**li**](x.md)\n\n[**|nk**](x.md)", false),
            ("> - [x] [li|nk](#local)", "> - [x] [li](#local)\n> - [ ] [|nk](#local)", false),
            ("A [li|nk](<a b.md> \"T\")", "A [li](<a b.md> \"T\")\n\n[|nk](<a b.md> \"T\")", false),
            ("[li|nk][ref]\n\n[ref]: demo.md", "[li][ref]\n\n[|nk][ref]\n\n[ref]: demo.md", false),
            ("[re|f][]\n\n[ref]: demo.md", "[re][ref]\n\n[|f][ref]\n\n[ref]: demo.md", false),
        ]
        for (input, result, soft) in cases { _ = try await replay(input, result, soft) }
        _ = try await replay("> - [x] A **`be|ta`** B", "> - [x] A **`beK`**\n> - [ ] **`|ta`** B", rapid: true)
        _ = try await replay("> - [x] A **[li|nk](demo.md)** B", "> - [x] A **[liK](demo.md)**\n> - [ ] **[|nk](demo.md)** B", rapid: true)
        _ = try await replay("甲 **ab|cd**", "甲 **abK**\n\n**|cd**", rapid: true, directUndo: true)
        return data
    }

    private static func emphasis(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4300, y: 50, width: 900, height: 700),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        var serial = 0
        func open(_ text: String, _ start: Int = 0, _ length: Int = 0) async throws -> NSTextView {
            serial += 1
            editor.openDocument(path: "/fixture/format\(serial).md", text: text)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing format editor")
            window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            view.setSelectedRange(NSRange(location: start, length: length))
            return view
        }
        func toggle(_ view: NSTextView, _ letter: String, direct: Bool = false) throws {
            let event = try key(letter == "b" ? 11 : letter == "i" ? 34 : 32, letter, modifiers: .control, window: window)
            if direct { view.keyDown(with: event); return }
            let handled = view.performKeyEquivalent(with: event)
            try check(baseline || handled, "Unhandled Ctrl+\(letter) \(view.string.prefix(45))")
        }
        let cells = CommandLine.arguments.contains(where: { $0.hasPrefix("--emphasis-grid") })
        let blocks = "## 标题一\r\n\r\n> 引文\r\n\r\n- [ ] 练习内容"
        let grid = "示例 <u>正文*斜体*和**加粗**</u>，正常文字\r\n\r\n| 姓名 | 说明 |\r\n| :--- | ---: |\r\n| abcdef | ghi |\r\n| mno | pqrstu |"
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let view = try await open(cells ? grid : blocks, 0, cells ? 0 : blocks.utf16.count - 2)
        var field = view
        var surface: NSTextView?
        func extend(_ input: NSTextView, right: Bool, times: Int) throws {
            for _ in 0..<times {
                input.keyDown(with: try key(right ? 124 : 123, right ? "\u{f703}" : "\u{f702}", modifiers: .shift, window: window))
            }
        }
        if cells {
            let table: MarkdownNativeTable = try await until("format grid") { views(editor).compactMap { $0 as? MarkdownNativeTable }.first }
            let text = try need(views(table).compactMap { $0 as? NSTextView }.first, "Grid surface")
            surface = text
            let screen = text.firstRect(forCharacterRange: (text.string as NSString).range(of: "abcdef"), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
            text.mouseDown(with: try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Grid click"))
            field = try need(window.firstResponder as? NSTextView, "Grid focus")
            try check(field.string == "abcdef", "Wrong field \(field.string)")
            field.setSelectedRange(NSRange(location: 2, length: 0))
            try extend(field, right: true, times: 7)
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        if CommandLine.arguments.contains(where: { $0.hasSuffix("-warm") }) {
            for _ in 0..<2 {
                try toggle(field, "u")
                try await waitForMarkdownLayout(editor, view: view)
            }
            try check(exact(view.string, cells ? grid : blocks), "Warm round trip changed source")
            if !cells { view.setSelectedRange(NSRange(location: 0, length: blocks.utf16.count - 2)) }
        }
        let bytes = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        try toggle(field, "u")
        let immediate = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        try await waitForMarkdownLayout(editor, view: view)
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - bytes
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": typed, "immediateMS": immediate, "typeBytes": net, "source": view.string]
        if baseline { return data }
        let expected = cells ? grid.replacingOccurrences(of: "abcdef | ghi", with: "ab<u>cdef</u> | <u>gh</u>i")
                             : "## <u>标题一</u>\r\n\r\n> <u>引文</u>\r\n\r\n- [ ] <u>练习</u>内容"
        try check(exact(view.string, expected), "Expected \(expected), got \(view.string) field \(field.selectedRange())")
        if CommandLine.arguments.contains("--measure") { return data }
        if cells {
            try check(view.textStorage?.attribute(.underlineStyle, at: 6, effectiveRange: nil) != nil, "Missing nested underline")
            try toggle(field, "u")
            try await waitForMarkdownLayout(editor, view: view)
            try check(exact(view.string, grid), "Repeated cross-cell toggle \(view.string)")
            try check(field.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Grid undo")
            try await waitForMarkdownLayout(editor, view: view)
            try check(exact(view.string, expected), "Grid undo source \(view.string)")
            try check(field.performKeyEquivalent(with: key(6, "z", modifiers: [.command, .shift], window: window)), "Grid redo")
            try await waitForMarkdownLayout(editor, view: view)
            try check(exact(view.string, grid), "Grid redo \(view.string)")
            field.keyDown(with: try key(48, "\t", window: window))
            try check(field.string == "ghi", "Tab after redo \(field.string)")
            field.setSelectedRange(NSRange(location: 2, length: 0))
            try extend(field, right: false, times: 7)
            try toggle(field, "b")
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == grid.replacingOccurrences(of: "abcdef | ghi", with: "ab**cdef** | **gh**i") && field.string == "**gh**i",
                      "Backwards range \(view.string) \(field.string)")
            try toggle(field, "b")
            try await waitForMarkdownLayout(editor, view: view)
            try check(view.string == grid, "Remove bold \(view.string)")
            field.keyDown(with: try key(48, "\u{19}", modifiers: .shift, window: window))
            field.setSelectedRange(NSRange(location: 2, length: 2))
            for (letter, body) in [("b","ab**cd**ef"), ("i","ab***cd***ef"), ("b","ab*cd*ef"), ("i","abcdef"),
                                   ("u","ab<u>cd</u>ef"), ("i","ab<u>*cd*</u>ef"), ("u","ab*cd*ef"), ("i","abcdef"),
                                   ("u","ab<u>cd</u>ef"), ("i","ab<u>*cd*</u>ef")] {
                try toggle(field, letter, direct: true)
                try check(field.string == body && (field.string as NSString).substring(with: field.selectedRange()) == "cd",
                          "Cell \(body) got \(field.string) \(field.selectedRange())")
            }
            field.keyDown(with: try key(36, "\r", window: window))
            try await waitForMarkdownLayout(editor, view: view)
            let rendered = try need(surface, "Surface")
            let index = (rendered.string as NSString).range(of: "abcdef").location
            try check(index != NSNotFound && rendered.textStorage?.attribute(.underlineStyle, at: index + 2, effectiveRange: nil) != nil,
                      "Missing formatted cell \(rendered.string)")
            let font = try need(rendered.textStorage?.attribute(.font, at: index + 2, effectiveRange: nil) as? NSFont, "Missing nested font")
            let oblique = rendered.textStorage?.attribute(.obliqueness, at: index + 2, effectiveRange: nil) as? NSNumber
            try check(NSFontManager.shared.traits(of: font).contains(.italicFontMask) || (oblique?.doubleValue ?? 0) > 0,
                      "Cell italic absent: \(font.fontName)")
            let regular = (view.string as NSString).range(of: "加粗").location
            let strong = try need(view.textStorage?.attribute(.font, at: regular, effectiveRange: nil) as? NSFont, "Missing bold")
            try check(NSFontManager.shared.traits(of: strong).contains(.boldFontMask), "Nested bold absent: \(strong.fontName)")
            let rect = view.visibleRect
            let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "No format bitmap")
            view.cacheDisplay(in: rect, to: bitmap)
            let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("formatted.png"))
            return data
        }
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, blocks), "One-step undo \(view.string)")
        view.undoManager?.redo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, expected), "Multi-line redo \(view.string)")
        let single = try await open("abcdef ghi", 2, 2)
        for (letter, body) in [("b","ab**cd**ef"), ("i","ab***cd***ef"), ("b","ab*cd*ef"), ("i","abcdef"),
                               ("u","ab<u>cd</u>ef"), ("i","ab<u>*cd*</u>ef"), ("u","ab*cd*ef"), ("i","abcdef")] {
            try toggle(single, letter, direct: true)
            try check(single.string == body + " ghi" && (single.string as NSString).substring(with: single.selectedRange()) == "cd",
                      "Toggle \(body) got \(single.string) \(single.selectedRange())")
        }
        for (text, offset, length, letter, formatted) in [
            ("abcdef ghi",2,0,"b","**abcdef** ghi"), ("例子：测一下",2,0,"b","**例子**：测一下"),
            ("x_1",2,0,"b","**x_1**"), ("abc-def",2,0,"b","**abc**-def"), ("a  bb",2,0,"b","a **** bb"),
            ("",0,0,"b","****"), ("",0,0,"u","<u></u>"), ("**word**",1,0,"i","**word**"),
            ("ab<u>cd</u>ef",5,7,"u","ab<u>cde</u>f"), ("<u>ab</u>cd<u>ef</u>",4,11,"u","<u>abcdef</u>"),
            ("<u>abcdef</u> ghi",5,2,"u","abcdef ghi"), ("**abcdef** ghi",4,2,"b","abcdef ghi")
        ] {
            let input = try await open(text, offset, length)
            try toggle(input, letter)
            try check(input.string == formatted, "Word \(text) -> \(input.string), expected \(formatted)")
            if length == 0 && text != formatted {
                try await waitForMarkdownLayout(editor, view: input)
                try toggle(input, letter)
                try check(input.string == text, "Undo marker \(input.string)")
            }
        }
        for text in ["a \u{60}token\u{60} b", "a $token$ b", "a [x](token) b", "a <https://token.test> b", "a https://token.test b", "~~~js\ntoken\n~~~"] {
            let input = try await open(text, (text as NSString).range(of: "token").location + 2)
            try toggle(input, "b")
            try toggle(input, "u")
            try check(input.string == text, "Protected syntax \(input.string)")
        }
        let typing = try await open("abc  def", 4)
        try toggle(typing, "u")
        typing.keyDown(with: try key(0, "a", window: window))
        try check(typing.string == "abc <u>a</u> def", "Typing into underline \(typing.string)")
        let identifier = try await open("甲🇨🇳abc例子", 6)
        try toggle(identifier, "b")
        try check(identifier.string == "甲🇨🇳**abc**例子" && identifier.selectedRange().location == 8, "Word grapheme \(identifier.string)")
        let literal = try await open("\u{60}<u>code</u>\u{60} \\<u>escaped</u>\n\n<u>unclosed")
        try check(!editor.probeInlineKinds.contains("underline"), "Literal tag")
        literal.isEditable = false
        try toggle(literal, "b")
        try check(literal.string.hasPrefix("\u{60}<u>"), "Read-only")
        return data
    }

    private static func codeMenu(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 30, width: 760, height: 720),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        defer { SourceEditor.menuBoard.releaseGlobally() }
        let content = "function f(){\r\nreturn 3;\r\n}"
        let fence = "~~~js\r\n" + content + "\r\n~~~"
        let source = "前文\r\n\r\n" + fence + "\r\n\r\n后文"
        let word = (source as NSString).range(of: "return")
        var serial = 0
        func open(_ text: String) async throws -> NSTextView {
            serial += 1
            editor.openDocument(path: "/fixture/code-menu\(serial).md", text: text)
            let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing menu editor")
            window.makeFirstResponder(view)
            try await waitForMarkdownLayout(editor, view: view)
            return view
        }
        func menu(_ view: NSTextView, _ offset: Int, control: Bool = false) throws -> NSMenu {
            let box = view.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: box.midX, y: box.midY))
            let event = try need(NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown, location: point,
                modifierFlags: control ? [.control] : [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Context menu event")
            let target = try need(view as? TeXeedWindowContextMenu, "Context menu target")
            target.prepareWindowContextMenu(for: event)
            return try need(target.windowContextMenu(at: point), "Code menu")
        }
        func choose(_ menu: NSMenu, _ title: String) throws {
            let item = try need(menu.item(withTitle: title), "No \(title) in \(menu.items.map(\.title))")
            try check(item.isEnabled, "Disabled \(title)")
            menu.performActionForItem(at: menu.index(of: item))
        }
        func selected(_ view: NSTextView) -> String { (view.string as NSString).substring(with: view.selectedRange()) }
        if CommandLine.arguments.contains("--pan-table") {
            let atom = #"$\frac{a}{b}$"#
            let header = (0..<14).map { "H\($0)" }.joined(separator: " | ")
            let source = "Intro\n\n| " + header + " |\n|" + String(repeating: " --- |", count: 14) +
                         "\n| Alpha | Beta | " + atom + " |" + String(repeating: " text |", count: 10) + " $a+b+c+d+e+f+g+h+i+j+k+l$ |\n\nEnd"
            let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(source)
            let grid: MarkdownNativeTable = try await until("wide table") {
                views(editor).compactMap { $0 as? MarkdownNativeTable }.first { !$0.visibleRect.isEmpty }
            }
            let scroll = try need(views(grid).compactMap { $0 as? AIReadingTable }.first, "No table scroll")
            let surface = try need(scroll.documentView as? NSTextView, "No table surface")
            try await Task.sleep(for: .milliseconds(250))
            editor.layoutSubtreeIfNeeded()
            editor.probeSelect(1, 4)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - bytes
            try check(baseline || scroll.hasHorizontalScroller, "Table fits \(scroll.contentView.documentRect)")
            func point(_ label: String) throws -> NSPoint {
                let range = (surface.string as NSString).range(of: label)
                try check(range.location != NSNotFound, "Missing \(label) \(surface.string)")
                let rect = surface.firstRect(forCharacterRange: range, actualRange: nil)
                let row = surface.firstRect(forCharacterRange: (surface.string as NSString).range(of: "Beta"), actualRange: nil)
                return window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: row.midY))
            }
            var data = [String: Any]()
            for right in [false, true] {
                let initialX = scroll.contentView.bounds.minX
                var p = try point("H2")
                func send(_ type: NSEvent.EventType, _ dx: CGFloat = 0) throws {
                    let event = try need(NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x - dx, y: p.y),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Table pan")
                    // The offscreen window does not dispatch ordinary left clicks to AppKit views.
                    if type == .leftMouseDown || type == .leftMouseUp {
                        if window.handleReadingDrag(event) { return }
                        if type == .leftMouseDown { surface.mouseDown(with: event) }
                        else { surface.mouseUp(with: event) }
                    } else {
                        window.sendEvent(event)
                    }
                }
                let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                try send(right ? .rightMouseDown : .leftMouseDown)
                try send(right ? .leftMouseDown : .rightMouseDown)
                let claimed = window.readingDragOwnsRelease
                if claimed {
                    try check(!grid.isEditing, "Pan exposed formula source")
                    for i in 1...4 { try send(right ? .leftMouseDragged : .rightMouseDragged, CGFloat(i) * 11.5) }
                    try send(.leftMouseUp, 46)
                    try send(.rightMouseUp, 46)
                } else if baseline {
                    window.cancelReadingDrag()
                }
                let movedX = scroll.contentView.bounds.minX
                let sync = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                try await Task.sleep(for: .milliseconds(120))
                editor.displayIfNeeded()
                let distance = p.x - (try point("H2")).x
                let total = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                let net = mallocBytes() - heap
                if data.isEmpty {
                    let count = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                    data = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": count, "typeMS": total,
                            "typeBytes": net, "immediateMS": sync, "distance": distance, "editing": grid.isEditing]
                }
                if baseline { return data }
                try check(claimed && abs(distance - 46) < 1 && !grid.isEditing && window.firstResponder === view &&
                          selected(view) == "ntr" && exact(view.string, source),
                          "Table pan x=\(initialX)→\(movedX)→\(scroll.contentView.bounds.minX) right=\(right) claimed=\(claimed) p=\(p) distance=\(distance) editing=\(grid.isEditing) selection=\(view.selectedRange())")
                if CommandLine.arguments.contains("--measure") { return data }
                if right {
                    _ = try await until("wide formula column") {
                        guard let storage = surface.textStorage else { return nil as Bool? }
                        var found = false
                        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                            if let formula = value as? NSTextAttachment, formula.bounds.width > 180 {
                                found = scroll.documentWidth >= 13 * 108 + formula.bounds.width + 18
                            }
                        }
                        return found ? true : nil
                    }
                    try check(abs(scroll.contentView.bounds.minX - 92) < 1, "Scrolled back after TeX")
                    p = try point("H2")
                    try send(.leftMouseDown)
                    try send(.leftMouseUp)
                    let input = window.firstResponder as? NSTextView
                    try check(grid.isEditing && input?.string == atom, "Formula click \(String(describing: input?.string))")
                }
            }
            return data
        }

        if CommandLine.arguments.contains("--pan-selection") || CommandLine.arguments.contains("--pan-source") {
            let source = String(repeating: "相邻文字 abcdef\r\n\r\n", count: 40)
            let measuring = CommandLine.arguments.contains("--measure")
            let rawFirst = CommandLine.arguments.contains("--pan-source")
            var data = [String: Any]()
            for raw in [rawFirst, !rawFirst] {
                let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
                let view = try await open(source)
                if raw {
                    editor.toggleMarkdownPresentation()
                }
                let scroll = try need(view.enclosingScrollView, "No outer scroll")
                view.displayIfNeeded()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let live = mallocBytes() - bytes
                func top() {
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                    view.displayIfNeeded()
                }
                func point(_ row: Int) -> NSPoint {
                    let offset = (source as NSString).range(of: "相邻文字").location + (row - 1) / 2 * "相邻文字 abcdef\r\n\r\n".utf16.count
                    let box = view.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
                    return window.convertPoint(fromScreen: NSPoint(x: box.minX + 100, y: box.midY))
                }
                let seventh = 3 * "相邻文字 abcdef\r\n\r\n".utf16.count + 1
                for right in [false, true] {
                    for reverse in [false, true] {
                        let selection = NSRange(location: reverse ? seventh : 1, length: 3)
                        let anchor = reverse ? NSMaxRange(selection) : selection.location
                        editor.probeSelect(anchor, reverse ? selection.location : NSMaxRange(selection))
                        top()
                        let origin = point(11), y = point(9).y
                        func event(_ type: NSEvent.EventType, _ step: Int = 0) throws -> NSEvent {
                            let p = NSPoint(x: origin.x, y: origin.y + CGFloat(step) * 7)
                            return try need(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Pan")
                        }
                        let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
                        if measuring || baseline {
                            _ = window.handleReadingDrag(try event(.leftMouseDown))
                            _ = window.handleReadingDrag(try event(.rightMouseDown))
                        } else if right {
                            window.sendEvent(try event(.rightMouseDown))
                            window.sendEvent(try event(.leftMouseDown))
                        } else {
                            NSApp.postEvent(try event(.leftMouseUp, 12), atStart: true)
                            NSApp.postEvent(try event(.rightMouseDown), atStart: true)
                            window.sendEvent(try event(.leftMouseDown))
                            if !window.readingDragOwnsRelease,
                               let e = NSApp.nextEvent(matching: .rightMouseDown, until: .distantPast, inMode: .default, dequeue: true) {
                                window.sendEvent(e)
                            }
                            _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
                        }
                        let claimed = window.readingDragOwnsRelease
                        func move(_ type: NSEvent.EventType, _ step: Int) throws {
                            let e = try event(type, step)
                            if measuring || baseline { _ = window.handleReadingDrag(e) } else { window.sendEvent(e) }
                        }
                        for step in 1...12 { try move(right ? .leftMouseDragged : .rightMouseDragged, step) }
                        try move(right ? .rightMouseUp : .leftMouseUp, 12)
                        try move(right ? .leftMouseUp : .rightMouseUp, 12)
                        let sync = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                        try await Task.sleep(for: .milliseconds(120))
                        view.displayIfNeeded()
                        let distance = point(9).y - y
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                        let net = mallocBytes() - heap
                        if data.isEmpty {
                            let count = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                            data = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": count,
                                    "typeMS": ms, "typeBytes": net, "immediateMS": sync, "distance": distance]
                        }
                        if baseline { return data }
                        try check(abs(distance - 84) < 1 && editor.probeAnchor == anchor && view.selectedRange() == selection &&
                                  selected(view) == "邻文字" && window.firstResponder === view && exact(view.string, source),
                                  "Pan raw=\(raw) right=\(right) reverse=\(reverse) dy=\(distance) claimed=\(claimed) origin=\(origin) clip=\(scroll.contentView.bounds) doc=\(scroll.contentView.documentRect) selection=\(view.selectedRange()) anchor=\(String(describing: editor.probeAnchor))")
                        if measuring { return data }
                        view.insertText("Z", replacementRange: view.selectedRange())
                        try check(exact(view.string, (source as NSString).replacingCharacters(in: selection, with: "Z")), "Pan replacement")
                        view.undoManager?.undo()
                        if !raw { try await waitForMarkdownLayout(editor, view: view) }
                        try check(exact(view.string, source), "Pan undo")
                    }
                }
                for inside in [true, false] {
                    top()
                    editor.probeSelect(seventh, seventh + 3)
                    _ = try menu(view, inside ? seventh + 1 : seventh + 1 + "相邻文字 abcdef\r\n\r\n".utf16.count)
                    try check(selected(view) == (inside ? "邻文字" : ""), "Context raw=\(raw), inside=\(inside)")
                }
            }
            return data
        }
        if CommandLine.arguments.contains("--menu-pan") {
            let text = "Intro\n\n> > ~~~js\n" + String(repeating: "> > const x = '" + String(repeating: "x", count: 190) + "';\n", count: 60) + "> > ~~~\n\nEnd"
            let bytes = mallocBytes(), start = DispatchTime.now().uptimeNanoseconds
            let view = try await open(text)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.displayIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let live = mallocBytes() - bytes
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let scroll = try need(view.enclosingScrollView, "No scroll")
            let point = view.convert(NSPoint(x: 240, y: 190), to: nil)
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            func send(_ type: NSEvent.EventType, _ step: Int = 0) throws {
                let p = NSPoint(x: point.x - CGFloat(step) * 64 / 6, y: point.y + CGFloat(step) * 35 / 6)
                let event = try need(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Pan event")
                _ = window.handleReadingDrag(event)
            }
            try send(.rightMouseDown)
            try send(.leftMouseDown)
            for i in 1...6 { try send(.leftMouseDragged, i); view.displayIfNeeded() }
            try send(.rightMouseUp, 6)
            try send(.leftMouseUp, 6)
            let sync = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            try await Task.sleep(for: .milliseconds(120))
            view.displayIfNeeded()
            let x = editor.probeCodeX, y = scroll.contentView.bounds.minY
            if !baseline { try check(abs(x - 64) <= 1 && abs(y - 35) <= 1, "Measured pan \(x) \(y)") }
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls, "x": x, "y": y, "syncMS": sync,
                    "typeMS": Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000, "typeBytes": mallocBytes() - heap]
        }
        if CommandLine.arguments.contains("--menu-nested") {
            let doc = "前文\n\n> 引用\n>\n> ~~~js\n> let x = 1;\n>x++;\n> ~~~\n\n- 列表\n\n  ~~~\n  first\n  second\n  ~~~\n\n后文"
            let heap = mallocBytes(), begin = DispatchTime.now().uptimeNanoseconds
            let view = try await open(doc)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.displayIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let live = mallocBytes() - heap
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let bytes = mallocBytes(), redraw = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<8 { view.needsDisplay = true; view.displayIfNeeded() }
            let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                "typeMS": Double(DispatchTime.now().uptimeNanoseconds - redraw) / 1_000_000, "typeBytes": mallocBytes() - bytes]
            if baseline { return data }
            try check(editor.probeCodeCount == 2, "Expected two nested fences")
            func capture(_ target: NSTextView, _ name: String) throws {
                let rect = target.visibleRect
                let bitmap = try need(target.bitmapImageRepForCachingDisplay(in: rect), "Missing bitmap")
                target.cacheDisplay(in: rect, to: bitmap)
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            }
            if !CommandLine.arguments.contains("--measure") { try capture(view, "nested") }
            for (first, last, prefix) in [("let x = 1;", "x++;", "> "), ("first", "second", "  ")] {
                let a = (doc as NSString).range(of: first), b = (doc as NSString).range(of: last)
                func left(_ at: Int) -> CGFloat {
                    let box = view.firstRect(forCharacterRange: NSRange(location: at, length: 1), actualRange: nil)
                    return view.convert(window.convertFromScreen(box), from: nil).minX
                }
                let marker = (doc as NSString).range(of: "~~~", options: .backwards, range: NSRange(location: 0, length: a.location)).location
                let closer = (doc as NSString).range(of: "~~~", range: NSRange(location: b.location, length: doc.utf16.count - b.location)).location
                let edges = [marker, a.location, b.location, closer].map(left)
                try check(edges[0] > view.textContainerOrigin.x + 40 && edges.allSatisfy { abs($0 - edges[0]) < 1.1 }, "Fence columns \(edges)")
                if CommandLine.arguments.contains("--measure") { continue }
                view.setSelectedRange(a)
                view.selectAll(nil)
                try check(view.selectedRange() == NSRange(location: a.location, length: NSMaxRange(b) - a.location), "Body selection \(view.selectedRange())")
                view.copy(nil)
                let board = SourceEditor.menuBoard
                try check(board.string(forType: .string) == first + "\n" + last, "Body copy \(board.string(forType: .string) ?? "-")")
                try choose(menu(view, a.location + 1), "全选（含定界符）")
                try check(view.selectedRange() == NSRange(location: marker, length: closer + 3 - marker), "Fence selection")
                view.setSelectedRange(NSRange(location: NSMaxRange(a), length: 0))
                view.moveRight(nil)
                try check(view.selectedRange().location == b.location, "Right across prefix")
                view.moveLeft(nil)
                try check(view.selectedRange().location == NSMaxRange(a), "Left across prefix")
                view.deleteForward(nil)
                try check(view.string.contains(first + last), "Join \(view.string.debugDescription)")
                view.undoManager?.undo()
                try await waitForMarkdownLayout(editor, view: view)
                try check(exact(view.string, doc), "Join undo")
                for paste in [false, true] {
                    view.setSelectedRange(NSRange(location: NSMaxRange(a), length: 0))
                    if paste {
                        board.clearContents()
                        board.setString("\r\nmore", forType: .string)
                        view.paste(nil)
                    } else { view.insertText("\nmore", replacementRange: view.selectedRange()) }
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(exact(view.string, doc.replacingOccurrences(of: first, with: first + "\n" + prefix + "more")), "Nested insertion \(view.string.debugDescription)")
                    view.undoManager?.undo()
                    try await waitForMarkdownLayout(editor, view: view)
                    try check(exact(view.string, doc), "Insertion undo")
                }
            }
            if CommandLine.arguments.contains("--measure") { return data }
            for (lead, prefix, nl) in [("", "> ", "\r\n"), ("", "> > ", "\n"), ("- 列表\n\n", "  ", "\n")] {
                for fence in ["~~~", String(repeating: "\u{60}", count: 3)] {
                    let start = "前文" + nl + nl + lead + prefix
                    let tail = nl + prefix + "正文" + nl + prefix + fence + nl + prefix + "later" + nl + prefix + fence + nl + nl + "末尾"
                    let target = try await open(start + (lead.isEmpty ? tail : String(tail.dropFirst(1 + prefix.count))))
                    target.setSelectedRange(NSRange(location: start.utf16.count, length: 0))
                    for ch in fence + "js" { target.insertText(String(ch), replacementRange: target.selectedRange()) }
                    try await waitForMarkdownLayout(editor, view: target)
                    try check(editor.probeCodeCount == 1 && target.selectedRange().location == start.utf16.count + 5, "Draft \(target.string.debugDescription)")
                    target.insertNewline(nil)
                    try await waitForMarkdownLayout(editor, view: target)
                    let left = start + fence + "js" + nl + prefix
                    let right = nl + prefix + fence + tail
                    try check(exact(target.string, left + right) && editor.probeCodeCount == 2, "New block \(target.string.debugDescription), expected \((left + right).debugDescription)")
                    target.insertText("ok", replacementRange: target.selectedRange())
                    try check(exact(target.string, left + "ok" + right), "Focus \(target.string.debugDescription)")
                }
            }
            for label in ["- ", "1. "] {
                let start = "前文\n\n" + label
                let target = try await open(start)
                target.setSelectedRange(NSRange(location: start.utf16.count, length: 0))
                target.insertText("~~~js", replacementRange: target.selectedRange())
                target.insertNewline(nil)
                try await waitForMarkdownLayout(editor, view: target)
                let pad = String(repeating: " ", count: label.count)
                try check(exact(target.string, start + "~~~js\n" + pad + "\n" + pad + "~~~") && editor.probeCodeCount == 1, "Direct \(target.string.debugDescription)")
                try capture(target, "direct-\(label.count)")
            }
            let tall = "Intro\n\n> > ~~~js\n" + String(repeating: "> > const x = '" + String(repeating: "x", count: 190) + "';\n", count: 60) + "> > ~~~\n\nEnd"
            for right in [true, false] {
                let target = try await open(tall)
                let scroll = try need(target.enclosingScrollView, "No outer scroll")
                let selection = NSRange(location: 1, length: 3)
                editor.probeSelect(NSMaxRange(selection), selection.location)
                scroll.contentView.scroll(to: .zero)
                target.displayIfNeeded()
                let start = target.convert(NSPoint(x: 240, y: 190), to: nil)
                func event(_ type: NSEvent.EventType, _ step: Int = 0) throws -> NSEvent {
                    let p = NSPoint(x: start.x - CGFloat(step) * 64 / 6, y: start.y + CGFloat(step) * 35 / 6)
                    return try need(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Pan event")
                }
                if right {
                    window.sendEvent(try event(.rightMouseDown))
                    window.sendEvent(try event(.leftMouseDown))
                } else {
                    NSApp.postEvent(try event(.leftMouseUp, 6), atStart: true)
                    NSApp.postEvent(try event(.rightMouseDown), atStart: true)
                    window.sendEvent(try event(.leftMouseDown))
                    if !window.readingDragOwnsRelease {
                        if let down = NSApp.nextEvent(matching: .rightMouseDown, until: .distantPast, inMode: .default, dequeue: true) {
                            window.sendEvent(down)
                        }
                    }
                    _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
                }
                try check(window.readingDragOwnsRelease, "Missing chord right=\(right)")
                for step in 1...6 { window.sendEvent(try event(right ? .leftMouseDragged : .rightMouseDragged, step)) }
                window.sendEvent(try event(right ? .rightMouseUp : .leftMouseUp, 6))
                window.sendEvent(try event(right ? .leftMouseUp : .rightMouseUp, 6))
                try await Task.sleep(for: .milliseconds(120))
                try check(!window.readingDragOwnsRelease && abs(editor.probeCodeX - 64) <= 1 &&
                          abs(scroll.contentView.bounds.minY - 35) <= 1 && target.selectedRange() == selection &&
                          editor.probeAnchor == NSMaxRange(selection) && window.firstResponder === target && exact(target.string, tall),
                          "Pan right=\(right) x=\(editor.probeCodeX) y=\(scroll.contentView.bounds.minY) selection=\(target.selectedRange()) anchor=\(String(describing: editor.probeAnchor))")
                try capture(target, "nested-pan-\(right)")
            }
            return data
        }
        let initial = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let view = try await open(source)
        view.setSelectedRange(word)
        let first = try menu(view, word.location + 2)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - initial
        let before = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        if CommandLine.arguments.contains("--menu-indent") {
            let available = first.item(withTitle: "为选中内容调整缩进")?.isEnabled == true
            if available { try choose(first, "为选中内容调整缩进") }
            try await waitForMarkdownLayout(editor, view: view)
            let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
            let net = mallocBytes() - before
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            if !baseline {
                try check(available && selected(view) == "    return" && view.string == source.replacingOccurrences(of: "return 3;", with: "    return 3;"),
                          "Timed indentation changed source or selection")
            }
            return ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
                    "typeMS": typed, "typeBytes": net, "available": available, "selected": selected(view)]
        }
        try choose(first, "全选")
        let next = try menu(view, word.location + 1, control: true)
        try choose(next, "全选")
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - before
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let data: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": typed, "typeBytes": net, "menuItems": first.items.count, "selected": selected(view)]
        if baseline { return data }
        try check(selected(view) == content && view.string == source, "Selected \(selected(view))")
        for modifier: NSEvent.ModifierFlags in [.command, .control] {
            try check(view.performKeyEquivalent(with: try key(0, "a", modifiers: modifier, window: window)) && selected(view) == content,
                      "Shortcut \(modifier) selected \(selected(view))")
        }
        try choose(try menu(view, word.location + 2), "全选（含定界符）")
        try check(selected(view) == fence, "Fence \(String(reflecting: selected(view)))")
        view.setSelectedRange(word)
        let copy = try menu(view, word.location + 2)
        try choose(copy, "复制代码块内容")
        try check(SourceEditor.menuBoard.string(forType: .string) == content && selected(view) == "return" && view.string == source, "Copy body")
        if CommandLine.arguments.contains("--measure") { return data }
        var opened: [[String]] = []
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, menu.items.contains(where: { $0.target === view }) else { return }
                opened.append(menu.items.map(\.title))
                let dismiss = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        view.keyDown(with: try key(109, "\u{f70d}", modifiers: [.shift, .function], window: window))
        try check(opened.count == 1 && opened[0].contains("复制代码块内容"), "Keyboard menu \(opened)")
        view.isEditable = false
        let readOnly = try menu(view, word.location + 2)
        try check(readOnly.item(withTitle: "为整个代码块调整缩进")?.isEnabled == false, "Writable read-only menu")
        view.isEditable = true
        view.setSelectedRange(word)
        let indented = source.replacingOccurrences(of: "return 3;", with: "    return 3;")
        try choose(try menu(view, word.location + 2), "为选中内容调整缩进")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == indented && selected(view) == "    return", "Selection indentation \(view.string) \(view.selectedRange())")
        try choose(try menu(view, word.location + 6), "撤销")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == source, "Selection undo")
        try choose(try menu(view, word.location + 2), "重做")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == indented, "Selection redo")
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        view.setSelectedRange(NSRange(location: word.location + 3, length: 0))
        try choose(try menu(view, word.location + 3), "为整个代码块调整缩进")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == indented && view.selectedRange().location == word.location + 7,
                  "Caret moved \(view.selectedRange()) expected \(word.location + 7)")
        try choose(try menu(view, word.location + 7), "撤销")
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == source, "Block undo")
        try check(try menu(view, 0).item(withTitle: "复制代码块内容") == nil, "Body menu over prose")
        let template = try await open("a\n\n~~~js\nconst s = \u{60}one\n two\u{60};\n~~~\n\nb")
        try check(try menu(template, 10).item(withTitle: "为整个代码块调整缩进")?.isEnabled == false, "Unsafe template")
        let spaces = "\n  alpha  \n\n  beta \n"
        let raw = "before\n\n~~~~txt\n" + spaces + "\n~~~~\n\nafter"
        let txt = try await open(raw)
        let inner = (raw as NSString).range(of: "alpha").location
        try choose(try menu(txt, inner), "全选")
        try check(selected(txt) == spaces, "Trimmed whitespace")
        try choose(try menu(txt, inner), "复制代码块内容")
        try check(SourceEditor.menuBoard.string(forType: .string) == spaces, "Copy trimmed whitespace")
        let both = source + "\r\n\r\n" + raw
        let multiple = try await open(both)
        multiple.setSelectedRange(word)
        let otherMenu = try menu(multiple, (both as NSString).range(of: "alpha").location)
        try choose(otherMenu, "复制代码块内容")
        try check(SourceEditor.menuBoard.string(forType: .string) == spaces && multiple.selectedRange().length == 0, "Wrong click target")
        let stale = try menu(multiple, word.location)
        let insertion = multiple.selectedRange()
        multiple.insertText("x", replacementRange: insertion)
        multiple.setSelectedRange(insertion)
        let snapshot = multiple.string
        try choose(stale, "为整个代码块调整缩进")
        try check(exact(multiple.string, snapshot), "Stale menu wrote to document")
        let nested = "~~~js\nfunction f(){\nconst r = /[{/]/;\nif (a) { // }\n  \nrun(\"{}\");\n}\n}\n~~~"
        let nestedView = try await open(nested)
        try choose(try menu(nestedView, 10), "为整个代码块调整缩进")
        try await waitForMarkdownLayout(editor, view: nestedView)
        try check(nestedView.string == "~~~js\nfunction f(){\n    const r = /[{/]/;\n    if (a) { // }\n  \n        run(\"{}\");\n    }\n}\n~~~",
                  "Nested indentation \(nestedView.string)")
        let quote = try await open("> ~~~js\n> if (a) {\n> go();\n> }\n> ~~~")
        try choose(try menu(quote, 12), "为整个代码块调整缩进")
        try await waitForMarkdownLayout(editor, view: quote)
        try check(quote.string == "> ~~~js\n> if (a) {\n>     go();\n> }\n> ~~~", "Quote indentation \(quote.string)")
        return data
    }

    private static func codeColors(baseline: Bool) async throws -> [String: Any] {
        let window = MarkdownProbeWindow(contentRect: NSRect(x: -4200, y: 30, width: 760, height: 1580),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        editor.darkTheme = true
        let cases = [
            ("ts", "const s: string = \u{60}中文\u{60}", "//"), ("go", "var s = \u{60}中文\u{60}", "//"),
            ("rust", "let s = r#\"中文\"#", "//"), ("sh", "echo \"中文\"", "#"),
            ("csharp", "string s = \"中文\";", "//"), ("cpp", "const char* s = \"中文\";", "//"),
            ("py", "print(\"中文\")", "#"), ("sql", "SELECT '中文'", "--"), ("asm", "MOV eax, \"中文\"", ";")
        ]
        var text = "Intro\r\n\r\n"
        var rows: [(Int, Int, Int, Int, Int)] = []
        for (label, code, comment) in cases {
            let marker = label == "sql" || label == "cpp" ? "~~~" : String(repeating: "\u{60}", count: 3)
            let head = text.utf16.count
            text += marker + label + "\r\n"
            let start = text.utf16.count
            text += code + "  " + comment + " 说明\r\n"
            rows.append((head, start, start + (code as NSString).range(of: "中").location, text.utf16.count - 4, text.utf16.count))
            text += marker + "\r\n\r\n"
        }
        text += "~~~c\r\n\tint count = 1;\r\n    int total = 2;\r\n~~~\r\n\r\nEnd"
        let bytes = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        editor.openDocument(path: "/fixture/theme.md", text: text)
        let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing color test view")
        window.makeFirstResponder(view)
        try await waitForMarkdownLayout(editor, view: view)
        let manager = try need(view.layoutManager, "Layout")
        let container = try need(view.textContainer, "Container")
        let storage = try need(view.textStorage, "Storage")
        let caret = NSRange(location: rows[0].2, length: 0)
        view.setSelectedRange(caret)
        func render() throws -> NSBitmapImageRep {
            manager.ensureLayout(for: container)
            let rect = view.visibleRect
            let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Missing bitmap")
            view.cacheDisplay(in: rect, to: bitmap)
            return bitmap
        }
        func ink(_ index: Int) -> NSColor {
            (manager.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor)
                ?? (storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor) ?? .clear
        }
        func luminance(_ value: NSColor) -> CGFloat {
            let rgb = value.usingColorSpace(NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)!
            return rgb.redComponent * 0.2126 + rgb.greenComponent * 0.7152 + rgb.blueComponent * 0.0722 + 0.05
        }
        func validate(_ dark: Bool, _ bitmap: NSBitmapImageRep) throws {
            guard !baseline else { return }
            if !CommandLine.arguments.contains("--measure") {
                let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(dark ? "dark.png" : "light.png"))
            }
            let plain = ink(0)
            let gold = NSColor(srgbRed: dark ? 249.0/255 : 10.0/255, green: dark ? 204.0/255 : 48.0/255, blue: dark ? 108.0/255 : 105.0/255, alpha: 1)
            let bg = luminance(Palette(dark: dark).panel)
            for (i, (head, word, literal, note, tail)) in rows.enumerated() {
                try check(ink(head+3) == plain && ink(tail) == plain && ink(word) != plain && ink(literal) == gold &&
                          ink(note) != plain && ink(note) != gold, "Tokens \(cases[i].0) dark=\(dark) \(ink(word)) \(ink(literal)) \(ink(note)) plain \(plain)")
                for j in word..<tail {
                    let fg = luminance(ink(j))
                    try check(max(fg / bg, bg / fg) >= 4.5, "Contrast \(j) theme \(dark)")
                }
            }
            try check(view.selectedRange() == caret && exact(view.string, text), "Theme changed source or caret")
        }
        let first = try render()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let live = mallocBytes() - bytes
        try validate(true, first)
        if CommandLine.arguments.contains("--colors-warm") {
            editor.darkTheme = false
            _ = try render()
            editor.darkTheme = true
            _ = try render()
        }
        let before = mallocBytes()
        let begin = DispatchTime.now().uptimeNanoseconds
        editor.darkTheme = false
        let second = try render()
        let typed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
        let net = mallocBytes() - before
        let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try validate(false, second)
        let result: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": live, "controls": controls,
            "typeMS": typed, "typeBytes": net, "colored": rows.filter { ink($0.2) != ink(0) }.count]
        if baseline || CommandLine.arguments.contains("--measure") { return result }
        func x(_ word: String) -> CGFloat {
            let glyph = manager.glyphIndexForCharacter(at: (text as NSString).range(of: word).location)
            return manager.location(forGlyphAt: glyph).x
        }
        try check(abs(x("int count") - x("int total")) <= 1 && x("int count") > 0, "Tab \(x("int count")) spaces \(x("int total"))")
        let tab = (text as NSString).range(of: "\t")
        view.setSelectedRange(NSRange(location: tab.location, length: 0))
        view.keyDown(with: try key(124, "\u{f703}", modifiers: .shift, window: window))
        try check(view.selectedRange() == tab, "Shift-Right did not select one tab")
        view.insertText(" ", replacementRange: tab)
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, text.replacingOccurrences(of: "\t", with: " ")), "Tab replacement")
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, text), "Tab undo")
        view.setSelectedRange(caret)
        view.insertText("a", replacementRange: caret)
        try await waitForMarkdownLayout(editor, view: view)
        _ = try render()
        try check(ink(caret.location) == ink(caret.location+1) && ink(caret.location) != ink(0), "Lost template color")
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(exact(view.string, text), "Color undo")
        let label = NSRange(location: rows[0].0+3, length: 2)
        view.setSelectedRange(label)
        view.insertText("xx", replacementRange: label)
        try await waitForMarkdownLayout(editor, view: view)
        _ = try render()
        try check(ink(caret.location) == ink(0) && ink(rows[1].2) != ink(0), "Stale language")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        for char in "~~~" { view.insertText(String(char), replacementRange: view.selectedRange()) }
        try await waitForMarkdownLayout(editor, view: view)
        _ = try render()
        try check(ink(3) == ink(0) && ink(rows[1].2 + 3) != ink(0), "Draft above tabbed code")
        let long = "~~~ts\n" + String(repeating: "const message = \"中\" // note\n", count: 650) + "/* 多行\nconst x */\nconst last = 123\n~~~"
        editor.openDocument(path: "/fixture/long.ts.md", text: long)
        let large = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Long code editor")
        window.makeFirstResponder(large)
        try await waitForMarkdownLayout(editor, view: large)
        let layout = try need(large.layoutManager, "Large layout")
        func color(_ index: Int) -> NSColor? {
            layout.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }
        func redraw() throws {
            let rect = large.visibleRect
            let bitmap = try need(large.bitmapImageRepForCachingDisplay(in: rect), "Long bitmap")
            large.cacheDisplay(in: rect, to: bitmap)
        }
        let last = (long as NSString).range(of: "const last")
        let comment = (long as NSString).range(of: "const x")
        _ = try await until("asynchronous tokenization") {
            try redraw()
            return color(6)
        }
        try check(color(last.location) == nil, "Offscreen tokens applied")
        large.setSelectedRange(last)
        large.scrollRangeToVisible(last)
        try redraw()
        try check(color(last.location) != nil && color(comment.location) != nil && color(last.location) != color(comment.location),
                  "Missing last line or multiline comment")
        large.scroll(.zero)
        try redraw()
        try check(color(6) == color(last.location) && exact(large.string, long) && large.selectedRange() == last, "Scroll changed code")
        return result
    }

    private static func codeKeys(_ editor: SourceEditor, window: NSWindow, baseline: Bool) async throws -> [String: Any] {
        let long = "let longLine = " + String(repeating: "0123456789", count: 26)
        let lines = ["上段", "", "~~~swift", "let first = 123", long, "let last = 456", "~~~", "", "下段",
                     "", "~~~", "例子", "~~~", "", "结尾"]
        let original = lines.joined(separator: "\n")
        let offsets = lines.indices.map { lines.prefix($0).reduce(0) { $0 + $1.utf16.count + 1 } }
        let bytes = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        editor.openDocument(path: "/fixture/code.md", text: original)
        let view = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing code editor")
        _ = window.makeFirstResponder(view)
        try await waitForMarkdownLayout(editor, view: view)
        let manager = try need(view.layoutManager, "Missing layout manager")
        let container = try need(view.textContainer, "Missing text container")
        func frame(_ line: Int) -> NSRect {
            manager.ensureLayout(for: container)
            return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offsets[line]), effectiveRange: nil)
        }
        func capture(_ name: String) throws {
            let rect = view.visibleRect
            let bitmap = try need(view.bitmapImageRepForCachingDisplay(in: rect), "Missing bitmap")
            view.cacheDisplay(in: rect, to: bitmap)
            let folder = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scroll(.zero)
        let frames = lines.indices.map(frame)
        try capture("code")
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let delta = mallocBytes() - bytes
        let controls = views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let codeFont = try need(view.textStorage?.attribute(.font, at: offsets[3], effectiveRange: nil) as? NSFont, "Missing code font")
        let middle = NSRange(location: offsets[3] + 4, length: 0)
        view.setSelectedRange(middle)
        let before = mallocBytes()
        let typed = DispatchTime.now().uptimeNanoseconds
        view.insertText("edited_", replacementRange: middle)
        try await waitForMarkdownLayout(editor, view: view)
        manager.ensureLayout(for: container)
        let typedMS = Double(DispatchTime.now().uptimeNanoseconds - typed) / 1_000_000
        let typedBytes = mallocBytes() - before
        try check(view.string == (original as NSString).replacingCharacters(in: middle, with: "edited_"), "Code source changed outside input")
        view.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original, "Code undo failed")
        let result: [String: Any] = ["milliseconds": elapsed, "netLiveMallocBytes": delta, "controls": controls,
            "typeMS": typedMS, "typeBytes": typedBytes, "font": codeFont.fontName, "size": codeFont.pointSize,
            "lines": frames.map { [$0.minX, $0.minY, $0.height] }]
        if baseline { return result }
        try check(frames[2].minX > frames[0].minX + 30 && frames[6].minX == frames[2].minX,
                  "Missing gutter \(frames)")
        try check(abs(frames[5].minY - frames[4].maxY) < 0.5, "Long line wrapped \(frames)")
        try check(frames[4].height < 27 && frames[8].height == 27, "Code and prose heights \(frames)")
        let origin = view.textContainerOrigin
        let y = origin.y + frames[6].midY
        let x = origin.x + container.size.width * 0.32
        func send(_ type: NSEvent.EventType, _ x: CGFloat) throws {
            let point = view.convert(NSPoint(x: x, y: y), to: nil)
            let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing mouse event")
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        NSApp.postEvent(try need(NSEvent.mouseEvent(with: .leftMouseUp, location: view.convert(NSPoint(x: x, y: y), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 0), "Missing mouse up"), atStart: true)
        try send(.leftMouseDown, x)
        try send(.leftMouseDragged, x + 150)
        try send(.leftMouseUp, x + 150)
        try capture("dragged")
        try check(frame(4).minX < frames[4].minX - 40 && frame(8) == frames[8] && frame(11) == frames[11],
                  "Horizontal drag moved wrong lines \(frame(4)), \(frame(8)), \(frame(11))")
        view.setSelectedRange(NSRange(location: offsets[4] + long.utf16.count, length: 0))
        manager.ensureLayout(for: container)
        editor.layoutSubtreeIfNeeded()
        try capture("caret")
        let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        let point = view.convert(window.convertPoint(fromScreen: caret.origin), from: nil)
        let glyph = manager.glyphIndexForCharacter(at: view.selectedRange().location)
        let pen = manager.location(forGlyphAt: glyph)
        let geometry = "caret=\(caret) view=\(view.visibleRect) window=\(window.frame) rect=\(frame(4)) pen=\(pen) focus=\(window.firstResponder === view) viewFrame=\(view.frame) origin=\(view.textContainerOrigin) used=\(manager.usedRect(for: container)) selected=\(view.selectedRange())"
        try check(point.x <= origin.x + container.size.width && point.x > origin.x + 25, "Hidden caret \(point) \(geometry)")
        editor.toggleMarkdownPresentation()
        try check(view.string == original && frame(3).minX < 5, "Source mode retained gutter")
        editor.toggleMarkdownPresentation()
        try await waitForMarkdownLayout(editor, view: view)
        try check(view.string == original, "Mode switch rewrote code")
        let following = "后文\n\n~~~js\nexisting();\n~~~"
        let preamble = "前文\n\n"
        editor.openDocument(path: "/fixture/guard.md", text: preamble + following)
        let guarded = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing draft editor")
        _ = window.makeFirstResponder(guarded)
        try await waitForMarkdownLayout(editor, view: guarded)
        func gutter(_ text: String, _ view: NSTextView) -> CGFloat {
            let index = (view.string as NSString).range(of: text).location
            let layout = view.layoutManager!
            layout.ensureLayout(for: view.textContainer!)
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minX
        }
        let insertion = preamble.utf16.count
        guarded.setSelectedRange(NSRange(location: insertion, length: 0))
        for char in "~~~" { guarded.insertText(String(char), replacementRange: guarded.selectedRange()) }
        try await waitForMarkdownLayout(editor, view: guarded)
        guarded.setSelectedRange(NSRange(location: 0, length: 0))
        try check(gutter("existing();", guarded) > 30 && gutter("后文", guarded) < 5, "Draft swallowed next block: \(gutter("existing();", guarded)), \(gutter("后文", guarded)) \(String(reflecting: guarded.string))")
        guarded.setSelectedRange(NSRange(location: insertion + 3, length: 0))
        guarded.keyDown(with: try key(36, "\r", window: window))
        try await waitForMarkdownLayout(editor, view: guarded)
        let paired = preamble + "~~~\n\n~~~\n" + following
        try check(guarded.string == paired && guarded.selectedRange().location == insertion + 4 &&
                  gutter("existing();", guarded) > 30 && gutter("后文", guarded) < 5 && gutter("~~~", guarded) > 30,
                  "Fence split failed \(String(reflecting: guarded.string)) \(guarded.selectedRange())")
        guarded.undoManager?.undo()
        try await waitForMarkdownLayout(editor, view: guarded)
        try check(guarded.string == preamble + "~~~" + following && gutter("existing();", guarded) > 30, "Fence undo damaged later block")
        guarded.undoManager?.redo()
        try await waitForMarkdownLayout(editor, view: guarded)
        try check(guarded.string == paired && gutter("existing();", guarded) > 30, "Fence redo damaged later block")

        let tall = "上文\n\n~~~swift\n" + (1...110).map { "let v\($0) = \($0)" }.joined(separator: "\n") + "\n~~~\n\n后文"
        editor.openDocument(path: "/fixture/tall.md", text: tall)
        let tallView = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing tall view")
        _ = window.makeFirstResponder(tallView)
        try await waitForMarkdownLayout(editor, view: tallView)
        let scroll = try need(tallView.enclosingScrollView, "Missing document scroll")
        func screenY(_ word: String) -> CGFloat {
            let index = (tall as NSString).range(of: word).location
            let layout = tallView.layoutManager!
            layout.ensureLayout(for: tallView.textContainer!)
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minY - tallView.visibleRect.minY
        }
        let bottom = screenY("后文")
        try check(bottom > 2 * scroll.contentSize.height, "Tall code folded")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom - scroll.contentSize.height + 180))
        let last = screenY("let v110")
        let after = screenY("后文")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: tallView.visibleRect.minY + 55))
        let moved = last - screenY("let v110")
        try check(abs(moved - 55) < 1 && abs(moved - (after - screenY("后文"))) < 0.1, "Tall code drift \(moved)")
        return result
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
