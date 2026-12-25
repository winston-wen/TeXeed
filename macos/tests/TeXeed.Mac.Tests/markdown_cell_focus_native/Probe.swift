import AppKit
import Darwin

@MainActor private final class HiddenMarkdownWorkspaceWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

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
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let bytes = try Data(contentsOf: fixture)
        let bom = Data([0xef, 0xbb, 0xbf])
        let content = bytes.starts(with: bom) ? bytes.dropFirst(bom.count) : bytes
        let original = try need(String(data: content, encoding: .utf8), "Fixture must be UTF-8")
#if MARKDOWN_SOURCE_HISTORY
        if CommandLine.arguments.contains("--body-order") {
            return try await checkBodyOrder(fixture, original: original, bytes: bytes)
        }
        if let mode = ["--source-keyboard", "--source-context"].first(where: CommandLine.arguments.contains) {
            return try await checkPostEscape(fixture, original: original, bytes: bytes, mode: mode)
        }
#endif
        if CommandLine.arguments.contains("--cross-table-history") {
            return try await checkCrossTableHistory(fixture, original: original, bytes: bytes)
        }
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

    private static func checkCrossTableHistory(_ file: URL, original: String, bytes: Data) async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--baseline")
        let earlyUndo = CommandLine.arguments.contains("--undo-while-pending")
        let ordered = CommandLine.arguments.contains("--ordered-input")
        let closesTab = CommandLine.arguments.contains("--close-table-tab")
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let directory = try need(ProcessInfo.processInfo.environment["TEXEED_TABLE_HISTORY_GATE"], "Missing bridge gate")
        let gate = URL(fileURLWithPath: directory, isDirectory: true)
        let release = gate.appendingPathComponent("release")
        defer { try? Data().write(to: release) }
        func reached(_ name: String) -> Bool { FileManager.default.fileExists(atPath: gate.appendingPathComponent(name).path) }
        let window = HiddenMarkdownWorkspaceWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 960, height: 640),
                                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let editor: SourceEditor
        var delegate: AppDelegate?
        var workspace: WorkspaceView?
        let sibling = file.deletingLastPathComponent().appendingPathComponent("sibling.md")
        func tab(_ url: URL) -> PDFDockTab? {
            guard let workspace else { return nil }
            return views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == WorkspaceView.sourceTabKey(url.path) }
        }
        if closesTab {
            try Data("# 同一项目的另一份稿件\n".utf8).write(to: sibling)
            let app = NSApplication.shared
            let owner = AppDelegate(window: window)
            delegate = owner
            owner.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
            owner.application(app, open: [file])
            try await until("project workspace opens the table draft") {
                guard let root = window.contentView else { return false }
                workspace = views(root).compactMap { $0 as? WorkspaceView }.first
                return workspace?.editor.documentPath == file.path
            }
            editor = try need(workspace?.editor, "Missing workspace editor")
            owner.application(app, open: [sibling])
            try await until("sibling tab opened") { editor.documentPath == sibling.path }
            try need(tab(file), "Original tab missing").performClick(nil)
            try await until("source tab can be selected again") { editor.documentPath == file.path }
        } else {
            editor = SourceEditor(frame: window.contentView!.bounds)
            window.contentView = editor
            editor.openDocument(path: file.path, text: original)
        }
        editor.layoutSubtreeIfNeeded()
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing native source view")
        try expect(window.makeFirstResponder(source), "Cannot focus source")
        func table(_ text: String) -> NSTextView? {
            views(editor).compactMap { ($0 as? AIReadingTable)?.textView }.first { $0.string.contains(text) }
        }
        func openCell(_ text: String) throws -> NSTextView {
            let reading = try need(table(text), "Missing drawn table for \(text)")
            let range = (reading.string as NSString).range(of: text)
            reading.mouseDown(with: try mouse(.leftMouseDown, point: glyphPoint(reading, range: range), window: window))
            let input = try need(window.firstResponder as? NSTextView, "Missing active cell for \(text)")
            try expect(input !== source && input.string == text, "Click targeted the wrong cell")
            return input
        }
        func type(_ value: String, in input: NSTextView) throws {
            input.selectAll(nil)
            let event = try need(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), "Missing Unicode key")
            let characters = Array(value.utf16)
            characters.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            input.keyDown(with: try need(NSEvent(cgEvent: event), "Missing native Unicode key"))
            try expect(input.string == value, "Actual cell typing did not immediately update the draft")
        }
        func history(_ input: NSTextView, redo: Bool = false) throws {
            let event = try need(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true), "Missing history key")
            event.flags = redo ? [.maskShift, .maskCommand] : .maskCommand
            try expect(input.performKeyEquivalent(with: try need(NSEvent(cgEvent: event), "Missing native history shortcut")),
                       "Cell did not handle the AppKit history shortcut")
        }
        func draft(_ a: Bool, _ b: Bool) -> String {
            original.replacingOccurrences(of: "| A11 |", with: a ? "| 已 |" : "| A11 |")
                .replacingOccurrences(of: "| B11 |", with: b ? "| 后 |" : "| B11 |")
        }
        func observe() -> [String] { [editor.text.contains("| 已 |") ? "已" : "A11", editor.text.contains("| 后 |") ? "后" : "B11"] }
        try await until("both real tables are drawn") { table("A11") != nil && table("B11") != nil }
        let first = try openCell("A11")
        try type("已", in: first)
        try await until("first table request reaches the held real bridge") { reached("first-started") }
        if ordered {
            try Data().write(to: release)
            await editor.flushMarkdownCell()
        }
        var second = try openCell("B11")
        if earlyUndo { try history(second) }
        else { try type("后", in: second) }
        try await Task.sleep(for: .milliseconds(250))
        if !ordered && baseline && !earlyUndo {
            try await until("later table commits before the held earlier table") { editor.text == draft(false, true) }
        } else if ordered {
            try await until("both ordered drafts reach source") { editor.text == draft(true, true) }
        }
        let expectedBefore = ordered ? draft(true, true) : draft(false, baseline && !earlyUndo)
        try expect(reached("second-started") == (ordered || (baseline && !earlyUndo)) && editor.text == expectedBefore,
                   "Unexpected draft before gate release: \(observe())")
        let beforeRelease = observe()
        var separateDocumentFinished = false
        if closesTab {
            let otherWindow = HiddenMarkdownWorkspaceWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
            let otherEditor = SourceEditor(frame: otherWindow.contentView!.bounds)
            otherWindow.contentView = otherEditor
            otherEditor.openDocument(path: sibling.deletingLastPathComponent().appendingPathComponent("independent.md").path, text: original)
            otherEditor.layoutSubtreeIfNeeded()
            func independentTable() -> NSTextView? {
                views(otherEditor).compactMap { ($0 as? AIReadingTable)?.textView }.first { $0.string.contains("A11") }
            }
            try await until("independent Markdown table visible") { independentTable() != nil }
            let reading = try need(independentTable(), "Missing independent table")
            let marker = (reading.string as NSString).range(of: "A11")
            reading.mouseDown(with: try mouse(.leftMouseDown, point: glyphPoint(reading, range: marker), window: otherWindow))
            let input = try need(otherWindow.firstResponder as? NSTextView, "Missing independent cell")
            try type("另", in: input)
            let independentDraft = original.replacingOccurrences(of: "| A11 |", with: "| 另 |")
            try await until("an unrelated draft commits while the first document remains held") { otherEditor.text == independentDraft }
            try history(input)
            try await until("independent undo") { otherEditor.text == original && input.string == "A11" }
            try expect(!reached("release") && editor.text == expectedBefore, "Independent action released the first document")
            separateDocumentFinished = true
            let originalTab = try need(tab(file), "Missing source tab close target")
            let close = try need(originalTab.superview?.subviews.compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel()?.hasPrefix("关闭 ") == true
            }, "Missing actual close-tab button")
            close.performClick(nil)
            try expect(editor.documentPath == file.path && tab(file) != nil, "Closing the tab discarded an incomplete edit")
        }
        let reversed = baseline && !ordered
        let started = clock()
        let beforeHeap = heap()
        if !ordered { try Data().write(to: release) }
        await editor.flushMarkdownCell()
        if let delegate {
            try await until("pending close completes after both edits") { tab(file) == nil && editor.documentPath == sibling.path }
            delegate.application(NSApplication.shared, open: [file])
            try await until("closed source reopens with both unsaved table edits") { editor.documentPath == file.path && editor.text == draft(true, true) }
            let reopened = try need(views(editor).compactMap { $0 as? NSTextView }.first { $0.string == editor.text },
                                    "Missing reopened source view")
            window.contentView?.layoutSubtreeIfNeeded()
            let row = (reopened.string as NSString).range(of: "| 后 |")
            reopened.scrollRangeToVisible(row)
            editor.layoutSubtreeIfNeeded()
            if table("后") == nil {
                // Re-enter in-place mode through the existing workspace action in the hidden window.
                if editor.isPresentingMarkdown { workspace?.toggleSourceMarkdown() }
                workspace?.toggleSourceMarkdown()
            }
            try await until("reopened source projects the edited table (Markdown \(editor.isPresentingMarkdown), viewport \(reopened.visibleRect))") {
                table("后") != nil
            }
            second = try openCell("后")
            try await until("reopened table keeps actual formula attachment") {
                guard let storage = table("Bravo")?.textStorage else { return false }
                return (0..<storage.length).contains { storage.attribute(.attachment, at: $0, effectiveRange: nil) != nil }
            }
        }
        try await until("model applies pending text and history") { editor.text == (earlyUndo ? draft(baseline, false) : draft(true, true)) }
        let settle = clock() - started
        var steps = [observe()]
        let undoStart = clock()
        if !earlyUndo {
            try history(second)
            try await until("first undo targets the actual event order") { editor.text == draft(!reversed, reversed) && second.string == (reversed ? "后" : "B11") }
        }
        let undoTime = clock() - undoStart
        if !earlyUndo {
            steps.append(observe())
            try history(second)
            try await until("second undo returns both original cells") { editor.text == original && second.string == "B11" }
            steps.append(observe())
            try history(second, redo: true)
            try await until("first redo restores the earlier history operation") { editor.text == draft(!reversed, reversed) && second.string == (reversed ? "后" : "B11") }
            steps.append(observe())
            try history(second, redo: true)
            try await until("second redo restores both cells") { editor.text == draft(true, true) && second.string == "后" }
            steps.append(observe())
        }
        try await Task.sleep(for: .milliseconds(300))
        try expect(window.firstResponder === second && editor.isEditingMarkdownCell && (try Data(contentsOf: file)) == bytes &&
                   !window.isVisible && !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                   "History changed the new cell focus, original file, or desktop")
        return ["beforeGateRelease": beforeRelease, "undoThenRedo": steps, "settlementMS": settle, "firstUndoMS": undoTime,
                "netLiveHeapAfter300MS": heap() - beforeHeap, "visibleControls": controls(editor), "secondCellRetainedFocus": true,
                "closedAndReopenedTab": closesTab, "independentDocumentFinishedBeforeRelease": separateDocumentFinished]
    }

#if MARKDOWN_SOURCE_HISTORY
    private static func checkPostEscape(_ file: URL, original: String, bytes: Data, mode: String) async throws -> [String: Any] {
        let earlier = CommandLine.arguments.contains("--earlier")
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let directory = try need(ProcessInfo.processInfo.environment["TEXEED_TABLE_HISTORY_GATE"], "Missing bridge gate")
        let gate = URL(fileURLWithPath: directory, isDirectory: true)
        let release = gate.appendingPathComponent("release")
        defer { try? Data().write(to: release) }
        let frame = NSRect(x: -30_000, y: -30_000, width: 960, height: 640)
        let window = HiddenMarkdownWorkspaceWindow(contentRect: frame, styleMask: [.titled, .closable],
                                                   backing: .buffered, defer: false)
        let owner = AppDelegate(window: window)
        owner.configureMenu()
        let editor = SourceEditor(frame: window.contentView!.bounds)
        window.contentView = editor
        editor.openDocument(path: file.path, text: original)
        editor.layoutSubtreeIfNeeded()
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first { $0.string == original },
                              "Missing actual document NSTextView")
        try expect(window.makeFirstResponder(source), "Cannot focus source")
        let undo = try need(source.undoManager, "No document history")
        undo.removeAllActions()
        let tail = "Final paragraph."
        if earlier {
            let range = (original as NSString).range(of: tail)
            try expect(range.location != NSNotFound, "Original paragraph missing")
            source.insertText("Old ", replacementRange: NSRange(location: range.location, length: 0))
            source.breakUndoCoalescing()
            try expect(undo.canUndo && editor.text == original.replacingOccurrences(of: tail, with: "Old "+tail),
                       "Previous normal paragraph edit was not installed")
        }
        func readTable(_ marker: String) -> NSTextView? {
            views(editor).compactMap { ($0 as? AIReadingTable)?.textView }.first { $0.string.contains(marker) }
        }
        func openCell(_ marker: String) throws -> NSTextView {
            let reader = try need(readTable(marker), "Missing drawn table for \(marker)")
            let range = (reader.string as NSString).range(of: marker)
            reader.mouseDown(with: try mouse(.leftMouseDown, point: glyphPoint(reader, range: range), window: window))
            let input = try need(window.firstResponder as? NSTextView, "Missing first responder")
            try expect(input !== source && input.string == marker && editor.isEditingMarkdownCell, "Cell did not become first responder")
            return input
        }
        try await until("both in-place tables are visible") { readTable("A11") != nil && readTable("B11") != nil }
        let input = try openCell("A11")
        input.selectAll(nil)
        let unicode = try need(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), "No Unicode event")
        let units = Array("已".utf16)
        units.withUnsafeBufferPointer { unicode.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
        try input.keyDown(with: need(NSEvent(cgEvent: unicode), "No AppKit unicode event"))
        try expect(input.string == "已", "Genuine native input did not insert the Chinese character")
        try await until("first table bridge blocked") { FileManager.default.fileExists(atPath: gate.appendingPathComponent("first-started").path) }
        func snapshot(_ focus: NSTextView) -> [String: Any] {
            ["newCellInSource": editor.text.contains("| 已 |"), "olderParagraphStillEdited": editor.text.contains("Old "+tail),
             "canUndo": undo.canUndo, "canRedo": undo.canRedo, "pending": editor.hasPendingMarkdownCell,
             "requestedResponder": window.firstResponder === focus, "sourceResponder": window.firstResponder === source]
        }
        let escape = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                             charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "No Esc event")
        input.keyDown(with: escape)
        let focus = source
        try expect(window.firstResponder === source && !editor.isEditingMarkdownCell, "Esc did not return to the source responder")
        let before = snapshot(focus)
        try expect(editor.hasPendingMarkdownCell && !editor.text.contains("| 已 |"), "Did not hold the real document operation")
        let key = try need(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true), "No Quartz key")
        key.flags = .maskCommand
        let keyEvent = try need(NSEvent(cgEvent: key), "No native Cmd+Z")
        var diagnostics = [String: Any]()
        if mode == "--source-context" {
            let marker = (source.string as NSString).range(of: tail)
            let contextEvent = try mouse(.rightMouseDown, point: glyphPoint(source, range: marker), window: window)
            let context = try need(source.menu(for: contextEvent), "No actual source context menu")
            let item = try need(context.item(withTitle: "撤销"), "Source menu omits Undo")
            let action = try need(item.action, "No action in actual source menu")
            diagnostics["enabled"] = item.isEnabled
            diagnostics["handled"] = item.isEnabled && NSApp.sendAction(action, to: item.target, from: item)
        } else {
            let edit = try need(NSApp.mainMenu?.item(withTitle: "编辑")?.submenu, "App main edit menu missing")
            let item = try need(edit.item(withTitle: "撤销"), "App main undo menu missing")
            let target = NSApp.target(forAction: item.action!, to: item.target, from: item) as AnyObject?
            if target !== source { item.target = source }
            diagnostics["offscreenTargetAssigned"] = target !== source
            edit.update()
            diagnostics["enabled"] = item.isEnabled
            diagnostics["appKeyWindow"] = NSApp.keyWindow === window
            diagnostics["targetResolvedBeforeKey"] = NSApp.target(forAction: item.action!, to: item.target, from: item) as AnyObject? === source
            diagnostics["handled"] = NSApp.mainMenu?.performKeyEquivalent(with: keyEvent) == true
            if diagnostics["handled"] as? Bool != true {
                diagnostics["textShortcutHandled"] = source.performKeyEquivalent(with: keyEvent)
            }
        }
        try await Task.sleep(for: .milliseconds(75))
        let during = snapshot(focus)
        try Data().write(to: release)
        await editor.flushMarkdownCell()
        try await Task.sleep(for: .milliseconds(240))
        try expect(try Data(contentsOf: file) == bytes, "Unsaved changes reached disk")
        try expect(!window.isVisible && !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                   "Hidden probe changed desktop focus")
        return ["mode": mode, "hadOlderParagraphStep": earlier, "input": diagnostics, "before": before,
                "during": during, "after": snapshot(focus), "diskUntouched": true]
    }

    private static func checkBodyOrder(_ file: URL, original: String, bytes: Data) async throws -> [String: Any] {
        let ordered = CommandLine.arguments.contains("--ordered-input")
        let native = CommandLine.arguments.contains("--native-commit")
        let wide = CommandLine.arguments.contains("--wide-table")
        let unavailable = CommandLine.arguments.contains("--missing-compiler")
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let directory = try need(ProcessInfo.processInfo.environment["TEXEED_TABLE_HISTORY_GATE"], "Missing bridge gate")
        let gate = URL(fileURLWithPath: directory, isDirectory: true)
        let release = gate.appendingPathComponent("release")
        defer { try? Data().write(to: release) }
        let frame = NSRect(x: -30_000, y: -30_000, width: 960, height: 640)
        let window = HiddenMarkdownWorkspaceWindow(contentRect: frame, styleMask: [.titled, .closable],
                                                   backing: .buffered, defer: false)
        let owner = AppDelegate(window: window)
        owner.configureMenu()
        let editor = SourceEditor(frame: window.contentView!.bounds)
        window.contentView = editor
        let opened = clock()
        editor.openDocument(path: file.path, text: original)
        editor.layoutSubtreeIfNeeded()
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first { $0.string.utf16.elementsEqual(original.utf16) },
                              "Missing actual document NSTextView")
        try expect(window.makeFirstResponder(source), "Cannot focus source")
        let undo = try need(source.undoManager, "No document history")
        undo.removeAllActions()
        let beforeTable = CommandLine.arguments.contains("--body-before-table")
        let tail = beforeTable ? "Two tables" : "Final paragraph."
        func readTable(_ marker: String) -> NSTextView? {
            views(editor).compactMap { ($0 as? AIReadingTable)?.textView }.first { $0.string.contains(marker) }
        }
        func openCell(_ marker: String) throws -> NSTextView {
            let reader = try need(readTable(marker), "Missing drawn table for \(marker)")
            let range = (reader.string as NSString).range(of: marker)
            reader.mouseDown(with: try mouse(.leftMouseDown, point: glyphPoint(reader, range: range), window: window))
            let input = try need(window.firstResponder as? NSTextView, "Missing first responder")
            try expect(input !== source && input.string == marker && editor.isEditingMarkdownCell, "Cell did not become first responder")
            return input
        }
        try await until("fixture is projected for the actual first click") { readTable("A11") != nil && (wide || readTable("B11") != nil) }
        let coldFirstTableMS = clock() - opened
        if unavailable {
            let reader = try need(readTable("A11"), "Missing readable table after compiler failure")
            let range = (reader.string as NSString).range(of: "A11")
            let point = try glyphPoint(reader, range: range)
            NSApp.postEvent(try mouse(.leftMouseUp, point: point, window: window), atStart: true)
            reader.mouseDown(with: try mouse(.leftMouseDown, point: point, window: window))
            try expect(!editor.isEditingMarkdownCell && source.string.utf16.elementsEqual(original.utf16),
                       "Missing table compiler enabled a table write")
            editor.toggleMarkdownPresentation()
            try expect(!editor.isPresentingMarkdown && window.makeFirstResponder(source), "Raw Markdown edit is unavailable")
            source.setSelectedRange(NSRange(location: 0, length: 0))
            source.insertText("新", replacementRange: source.selectedRange())
            try expect(source.string.utf16.elementsEqual(("新" + original).utf16), "Missing compiler blocked raw Markdown input")
            return ["tableReadOnlyAfterLoadFailure": true, "rawSourceEditable": true]
        }
        let input = try openCell("A11")
        if wide {
            input.selectAll(nil)
            input.insertText("前", replacementRange: input.selectedRange())
            await editor.flushMarkdownCell()
            try await until("warm table edit completes") { editor.text.contains("| 前 |") }
            let warmUndo = try need(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true), "Missing warm history key")
            warmUndo.flags = .maskCommand
            try expect(input.performKeyEquivalent(with: try need(NSEvent(cgEvent: warmUndo), "Missing warm AppKit undo")),
                       "Warm edit undo did not dispatch")
            try await until("warm Undo restores the same field") { input.string == "A11" && editor.text.utf16.elementsEqual(original.utf16) }
            await editor.flushMarkdownCell()
        }
        let beforeHeap = heap()
        let cellOnly = original.replacingOccurrences(of: "| A11 |", with: "| 已 |")
        input.selectAll(nil)
        let cellEvent = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, characters: "已", charactersIgnoringModifiers: "已",
                                                 isARepeat: false, keyCode: 0), "Missing actual cell key")
        let began = clock()
        window.sendEvent(cellEvent)
        let tableKeyMS = clock() - began
        let tableGrouping = undo.groupingLevel
        try expect(input.string == "已", "Genuine native input did not insert the Chinese character")
        let started = gate.appendingPathComponent("first-started").path
        if native {
            try expect(editor.text.utf16.elementsEqual(cellOnly.utf16) && undo.canUndo && !editor.hasPendingMarkdownCell &&
                       !FileManager.default.fileExists(atPath: started), "First cell key did not commit before returning")
        } else {
            try await until("first table bridge blocked") { FileManager.default.fileExists(atPath: started) }
        }
        if wide {
            if !native { try Data().write(to: release); await editor.flushMarkdownCell() }
            try expect(editor.text.utf16.elementsEqual(cellOnly.utf16), "Wide table draft did not settle")
            let commitMS = clock() - began
            try await Task.sleep(for: .milliseconds(300))
            try expect(window.firstResponder === input && input.string == "已", "Wide table lost cell focus")
            return ["coldFirstTableMS": coldFirstTableMS, "tableKeyMS": tableKeyMS, "commitMS": commitMS,
                    "netLiveHeapAfter300MS": heap() - beforeHeap, "visibleControls": controls(editor)]
        }
        // The next physical key arrives through a separate AppKit event.
        try await Task.sleep(for: .milliseconds(12))
        let nextEventGrouping = undo.groupingLevel
        let escape = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                             charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "No Esc event")
        window.sendEvent(escape)
        try expect(window.firstResponder === source && !editor.isEditingMarkdownCell, "Esc did not return to the source responder")
        func snapshot() -> [String: Any] {
            let parts = ["A": editor.text.contains("| 已 |") ? "已" : "A11",
                         "B": editor.text.contains("| B11 | Bravo |") ? "B11" : "damaged",
                         "tail": editor.text.contains(tail+"新") ? tail+"新" : tail]
            return ["observed": parts, "source": editor.text, "canUndo": undo.canUndo, "canRedo": undo.canRedo,
                    "pending": editor.hasPendingMarkdownCell, "sourceResponder": window.firstResponder === source,
                    "caretUTF16": source.selectedRange().location, "undoGroupingLevel": undo.groupingLevel]
        }
        let afterEscape = snapshot()
        if !native {
            if ordered {
                try Data().write(to: release)
                await editor.flushMarkdownCell()
                try expect(editor.text.utf16.elementsEqual(cellOnly.utf16), "Baseline control did not commit the table first")
                // The dual-version control measures the same Undo target with a closed table group.
                source.breakUndoCoalescing()
                if undo.groupingLevel == 1 { undo.endUndoGrouping() }
            } else {
                try expect(editor.hasPendingMarkdownCell && !editor.text.contains("| 已 |"), "The real table edit was not blocked")
            }
        }
        let paragraph = (source.string as NSString).range(of: tail)
        try expect(paragraph.location != NSNotFound, "Missing later visible paragraph")
        source.setSelectedRange(NSRange(location: NSMaxRange(paragraph), length: 0))
        let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: "新", charactersIgnoringModifiers: "新",
                                            isARepeat: false, keyCode: 0), "No actual body key")
        let bodyStart = clock()
        window.sendEvent(event)
        let bodyKeyMS = clock() - bodyStart
        try expect(source.string.contains(tail+"新"), "Real key did not insert the newer paragraph content")
        let afterTyping = snapshot()
        if !ordered && !native {
            try expect(editor.hasPendingMarkdownCell && !editor.text.contains("| 已 |"),
                       "The newer paragraph input was not performed while the table bridge stayed blocked")
            try Data().write(to: release)
            await editor.flushMarkdownCell()
        }
        // AppKit closes the typing event's Undo group at the next run loop turn.
        try await Task.sleep(for: .milliseconds(30))
        let settled = snapshot()
        let bodyOnly = original.replacingOccurrences(of: tail, with: tail+"新")
        let both = cellOnly.replacingOccurrences(of: tail, with: tail+"新")
        try expect(editor.text == both, "Settling changed one draft or unrelated source")
        let menu = try need(NSApp.mainMenu?.item(withTitle: "编辑")?.submenu, "App edit menu missing")
        func history(redo: Bool = false) throws {
            let item = try need(menu.item(withTitle: redo ? "重做" : "撤销"), "App history item missing")
            if NSApp.target(forAction: item.action!, to: item.target, from: item) as AnyObject? !== source { item.target = source }
            let key = try need(CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true), "No Quartz key")
            key.flags = redo ? [.maskCommand, .maskShift] : .maskCommand
            let event = try need(NSEvent(cgEvent: key), "No native history key")
            menu.update()
            try expect(item.isEnabled && NSApp.mainMenu?.performKeyEquivalent(with: event) == true, "Source history menu did not dispatch")
        }
        let firstExpected = native || ordered ? cellOnly : bodyOnly
        let undoBegan = clock()
        try history()
        try expect(editor.text.utf16.elementsEqual(firstExpected.utf16),
                   "First Undo produced \(snapshot()) from \(settled), groups after table \(tableGrouping), next event \(nextEventGrouping), after Esc \(afterEscape), body \(afterTyping)")
        if native && beforeTable {
            let start = (cellOnly as NSString).range(of: tail)
            try expect(source.selectedRange() == NSRange(location: NSMaxRange(start), length: 0),
                       "Body Undo did not restore the caret before the table")
        }
        let firstUndoMS = clock() - undoBegan
        let afterFirst = snapshot()
        try history()
        try await until("second undo restores the original") { editor.text.utf16.elementsEqual(original.utf16) }
        let afterSecond = snapshot()
        try history(redo: true)
        try await until("first redo restores the earlier history entry") { editor.text.utf16.elementsEqual(firstExpected.utf16) }
        try history(redo: true)
        try await until("second redo restores both changes") { editor.text.utf16.elementsEqual(both.utf16) }
        try await Task.sleep(for: .milliseconds(300))
        try expect(window.firstResponder === source, "History moved the original source responder")
        try expect(try Data(contentsOf: file) == bytes, "Unsaved changes reached disk")
        try expect(!window.isVisible && !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                   "Hidden probe changed desktop focus")
        return ["firstUndo": native || ordered ? "body" : "table", "afterEsc": afterEscape, "afterTyping": afterTyping,
                "settled": settled, "afterFirstUndo": afterFirst, "afterSecondUndo": afterSecond, "redoRestoredBoth": true,
                "bodyBeforeTable": beforeTable,
                "afterTableGrouping": tableGrouping, "nextEventGrouping": nextEventGrouping,
                "coldFirstTableMS": coldFirstTableMS, "tableKeyMS": tableKeyMS, "bodyKeyMS": bodyKeyMS, "firstUndoMS": firstUndoMS,
                "netLiveHeapAfter300MS": heap() - beforeHeap, "visibleControls": controls(editor), "diskUntouched": true]
    }
#endif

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
        let expected = original.replacingOccurrences(of: "| First | Value |", with: "| First | V-new |")
            .replacingOccurrences(of: "| A11 | Alpha |", with: "| A11-edited | Alpha-done |")
        let committedImmediately = !editor.hasPendingMarkdownCell
        try expect(editor.text == (committedImmediately ? expected : original), "Unexpected draft after all four Tab events")
        if let release { try Data().write(to: release) }
        await editor.flushMarkdownCell()
        try await Task.sleep(for: .milliseconds(300))
        editor.layoutSubtreeIfNeeded()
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
                "bridgeGateUsed": gate != nil, "committedImmediately": committedImmediately, "dispatchMS": dispatch, "settledMS": clock() - began,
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
