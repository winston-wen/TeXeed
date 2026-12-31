import AppKit
import Darwin

@MainActor private final class ProbeApplication: NSApplication {
    weak var testingKeyWindow: NSWindow?
    override var keyWindow: NSWindow? { testingKeyWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { testingKeyWindow ?? super.mainWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = ProbeApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: encoded, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let environment = ProcessInfo.processInfo.environment
        let before = CommandLine.arguments.contains("--before")
        let phase = try require(environment["TEXEED_MARKDOWN_WORKSPACE_PHASE"], "No probe phase")
        let path = try require(environment["TEXEED_MARKDOWN_WORKSPACE_PROJECT"], "No project fixture")
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let main = root.appendingPathComponent("main.md")
        let sibling = root.appendingPathComponent("sibling.md")
        let asset = root.appendingPathComponent("assets/sample.txt")
        let original = try Data(contentsOf: main)
        let siblingOriginal = try Data(contentsOf: sibling)
        let originalAsset = try Data(contentsOf: asset)
        let savedAsset = Data("plain asset 独立保存\n".utf8)
        let mainTime = try main.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let siblingTime = try sibling.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let authored = String(decoding: original, as: UTF8.self)
        let edited = authored.replacingOccurrences(of: "正文", with: "新正文")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier

        UserDefaults.standard.set(false, forKey: "live")
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 1200, height: 760),
            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.alphaValue = 0
        if phase.hasPrefix("undo-") {
            (app as? ProbeApplication)?.testingKeyWindow = window
            try check(app.keyWindow === window, "Hidden source window is missing from menu routing")
        }
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [main])
        let workspace: WorkspaceView = try await until("standalone Markdown") {
            guard window.representedURL?.path == main.path else { return nil }
            return views(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }
        func editor() -> NSTextView? {
            views(workspace.editor).compactMap { $0 as? NSTextView }.first { !$0.isHiddenOrHasHiddenAncestor && $0.isEditable }
        }
        func tabs() -> [String] {
            views(workspace).compactMap { $0 as? PDFDockTab }.compactMap {
                WorkspaceView.sourcePath(forTabKey: $0.tabKey).map { URL(fileURLWithPath: $0).lastPathComponent }
            }
        }
        func activate(_ url: URL) throws {
            let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                $0.tabKey == WorkspaceView.sourceTabKey(url.path)
            }, "Actual source tab missing: " + url.lastPathComponent)
            let action = try require(tab.action, "Tab action missing")
            try check(NSApp.sendAction(action, to: tab.target, from: tab), "Tab action did not dispatch")
        }
        func insert(_ marker: String, at offset: Int) throws {
            let input = try require(editor(), "Editable source view missing")
            try check(window.makeFirstResponder(input), "Could not focus the source locally")
            let range = NSRange(location: offset, length: 0)
            input.setSelectedRange(range)
            input.insertText(marker, replacementRange: range)
        }
        func editMain() throws {
            if workspace.editor.isPresentingMarkdown { workspace.toggleSourceMarkdown() }
            let anchor = (authored as NSString).range(of: "正文").location
            try insert("新", at: anchor)
            try check(window.isDocumentEdited && workspace.editor.text == edited && editor()?.selectedRange().location == 8,
                      "Main did not hold the unsaved draft and the expected UTF-16 caret")
        }
        func checkMainDraft() throws {
            try check(window.representedURL?.path == main.path && workspace.editor.documentPath == main.path
                      && workspace.editor.text == edited && window.isDocumentEdited && editor()?.selectedRange().location == 8
                      && window.firstResponder === editor(), "Main draft, caret or source focus was lost")
        }
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func titles() -> [String] {
            rows().map { String(repeating: "  ", count: $0.indent) + $0.title }
        }
        func showFiles() throws -> NSView {
            let rail = try require(views(workspace).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.Sidebar.files"
            }, "Project File rail button missing")
            let action = try require(rail.action, "Project File rail action missing")
            try check(app.sendAction(action, to: rail.target, from: rail), "Project File rail did not dispatch")
            return try require(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" },
                               "Project File sidebar missing")
        }
        func filter(_ text: String, in panel: NSView) throws {
            let search = try require(views(panel).compactMap { $0 as? NSTextField }.first {
                $0.placeholderString == "搜索文件名…"
            }, "File search field missing")
            search.stringValue = text
            workspace.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            workspace.layoutSubtreeIfNeeded()
        }
        func clickRow(_ title: String, in table: NSTableView) throws {
            workspace.layoutSubtreeIfNeeded()
            let row = try require(rows().firstIndex { $0.title == title }, "Project row missing: " + title)
            let frame = table.rect(ofRow: row)
            let local = NSPoint(x: min(70, frame.midX), y: frame.midY)
            try check(table.visibleRect.contains(local) && table.row(at: local) == row, "Project row is clipped")
            let point = table.convert(local, to: nil)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "Could not form a native row click")
            }
            try check(window.makeFirstResponder(table), "The hidden file tree could not take focus")
            app.postEvent(try mouse(.leftMouseUp), atStart: true)
            table.mouseDown(with: try mouse(.leftMouseDown))
        }
        func saveItem() throws -> NSMenuItem {
            let fileMenu = try require(app.mainMenu?.item(withTitle: "文件")?.submenu, "File menu missing")
            let item = try require(fileMenu.items.first { $0.action == NSSelectorFromString("save") }, "Native Save item missing")
            try check(delegate.validateMenuItem(item) && item.title == "保存", "The Markdown workspace did not expose Save")
            return item
        }
        func saveWithKey() throws {
            _ = try saveItem()
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1), "Missing Command+S event")
            try check(app.mainMenu?.performKeyEquivalent(with: event) == true, "Command+S did not dispatch")
        }
        func key(_ code: CGKeyCode, modifiers: CGEventFlags = []) throws -> NSEvent {
            // Preserve the keyboard layout information that AppKit uses for shifted menu equivalents.
            let physical = try require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
                                       "Missing Quartz key event")
            physical.flags = modifiers
            return try require(NSEvent(cgEvent: physical), "Missing AppKit key event")
        }
        func mouse(_ kind: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "Missing AppKit pointer event")
        }
        func hasStatus(_ value: String) -> Bool {
            views(workspace).compactMap { $0 as? NSTextField }.contains { $0.stringValue == value }
        }
        func metric(late: Bool = false, _ activity: () async throws -> Void) async throws -> [String: Any] {
            let original = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try await activity()
            window.contentView?.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(70))
            window.contentView?.layoutSubtreeIfNeeded()
            let delta = heap() - original
            let controls = views(window.contentView).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            var result: [String: Any] = ["milliseconds": elapsed, "netLiveHeap": delta, "visibleControls": controls]
            if late {
                try await Task.sleep(for: .milliseconds(450))
                window.contentView?.layoutSubtreeIfNeeded()
                result["netLiveHeapAt520ms"] = heap() - original
            }
            return result
        }
        _ = try await until("the editable original source") {
            workspace.editor.documentPath == main.path && editor() != nil ? true : nil
        }
        try check(workspace.editor.isPresentingMarkdown, "Main Markdown did not open in place")
        var evidence: [String: Any] = ["phase": phase]
        switch phase {
        #if DIRECTORY_WORKSPACE
        case "directory":
            window.contentView?.layoutSubtreeIfNeeded()
            let footer = try require(views(window.contentView).compactMap { $0 as? SourceStatusLabel }
                .first { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.hasSuffix("Markdown") }, "Missing language")
            let line = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(footer.stringValue,
                                                                                        size: 11, ink: .labelColor))
            try check(footer.bounds.width >= CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)),
                      "Markdown status text truncated despite available space")
            try check(window.title == "project — TeXeed", "Default folder title missing: " + window.title)
            let bar = try require(window.standardWindowButton(.closeButton)?.superview, "No title bar")
            let point = bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: nil)
            let click = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 2, pressure: 1), "Cannot double click")
            window.sendEvent(click)
            let field = try require(views(bar).compactMap { $0 as? ProjectTitleEditor }.first, "Alias field missing")
            field.stringValue = "共用别名"
            field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
            _ = try await until("saved alias") { window.title == "共用别名 — TeXeed" ? true : nil }
            try editMain()
            let tex = root.appendingPathComponent("main.tex")
            try #"\documentclass{article}\begin{document}Test\end{document}"#.write(to: tex, atomically: true, encoding: .utf8)
            delegate.application(app, open: [tex])
            let state = try require(Mirror(reflecting: delegate).children.first { $0.label == "state" }?.value as? Workspace, "No workspace")
            _ = try await until("opening TeX") { state.opening ? nil : true }
            try check(workspace.editor.documentPath == tex.path, "TeX beside Markdown: \(state.status), active=\(state.activePath ?? "-"), shown=\(workspace.editor.documentPath ?? "-"), tabs=\(tabs())")
            try check(tabs().contains("main.md") && tabs().contains("main.tex") && window.title == "共用别名 — TeXeed",
                      "Directory tabs or alias missing")
            try activate(main)
            try check(workspace.editor.documentPath == main.path && workspace.editor.text == edited &&
                      window.isDocumentEdited && editor()?.selectedRange().location == 8, "Markdown draft lost after TeX")
            let ai = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 440, height: 600))
            ai.followSource("main.md")
            let chip = try require(views(ai).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.CurrentFile" }, "File selector missing")
            try check(!chip.isHidden && ai.activeSource == "main.md", "File selector hidden")
            chip.performClick(nil)
            ai.followSource("main.md")
            try check(ai.activeSource == nil, "Refresh reset excluded file")
            ai.followSource("main.tex")
            try check(ai.activeSource == "main.tex", "Switch did not follow file")
            evidence["sharedAliasAndDraft"] = true
            let markdown = try require(editor(), "Missing Markdown")
            let markdownPoint = markdown.convert(NSPoint(x: 30, y: 30), to: nil)
            let markdownMenu = try require(markdown.menu(for: mouse(.rightMouseDown, at: markdownPoint)), "Markdown menu")
            try check(!markdownMenu.items.contains { $0.title.contains("预览") }, "Markdown offered PDF preview")
            try activate(tex)
            let source = try require(editor(), "TeX source missing")
            func previewCommand(_ title: String) throws {
                let point = source.convert(NSPoint(x: 30, y: 30), to: nil)
                let menu = try require(source.menu(for: mouse(.rightMouseDown, at: point)), "TeX menu")
                let command = try require(menu.item(withTitle: title), "No \(title) among \(menu.items.map(\.title))")
                try check(command.toolTip == tex.path && command.isEnabled, "Preview command targeted a different entry")
                menu.performActionForItem(at: menu.index(of: command))
            }
            try previewCommand("显示已打开的预览")
            try check(state.mainPath == tex.path, "Wrong TeX entry")
            workspace.onCloseWorkspaceTabs?([tex.path])
            try activate(tex)
            try previewCommand("打开预览")
            try check(workspace.tabLocation(owning: tex.path) != nil, "Preview not restored")
            try activate(main)
            try check(workspace.editor.text == edited, "Menu discarded the draft")
            evidence["sourcePreview"] = true
        #endif
        case "catalogue":
            var panel: NSView?
            let directory = try await metric {
                panel = try showFiles()
                _ = try await until("the directory snapshot") {
                    let expected = before ? ["main.md · 主文件"] : ["assets", "main.md · 主文件", "sibling.md"]
                    return titles() == expected ? true : nil
                }
            }
            evidence["directory"] = directory
            evidence["unfilteredRows"] = titles()
            try filter("sibling", in: require(panel, "No sidebar after opening files"))
            try check(titles() == (before ? [] : ["sibling.md"]), "Sibling filter differed from the expected scope")
            evidence["siblingFilterRows"] = titles()
        case "open", "dirty-open":
            if phase == "dirty-open" { try editMain() }
            else { workspace.editor.focus() }
            let open = try await metric {
                delegate.application(app, open: [sibling])
                _ = try await until("same-root sibling") { workspace.editor.documentPath == sibling.path ? true : nil }
            }
            let project = window.representedURL?.lastPathComponent ?? ""
            let siblingFocus = window.firstResponder === editor()
            let opened = tabs()
            try check(workspace.editor.isPresentingMarkdown, "Sibling Markdown did not retain its in-place editor")
            if before {
                try check(project == "sibling.md" && opened == ["sibling.md"], "Unexpected baseline project replacement")
            } else {
                try check(project == "main.md" && opened == ["main.md", "sibling.md"] && siblingFocus,
                          "Ordinary Open did not retain the workspace, tabs and source focus")
                try activate(main)
                try check(workspace.editor.documentPath == main.path, "Main tab did not reactivate")
                if phase == "dirty-open" { try checkMainDraft() }
            }
            evidence["open"] = open
            evidence["representedDocument"] = project
            evidence["openedTabs"] = opened
            evidence["siblingEditorFocus"] = siblingFocus
        case "undo-edit", "undo-tabs":
            let menu = try require(app.mainMenu?.item(withTitle: "编辑")?.submenu, "Edit menu missing")
            let undoAction = NSSelectorFromString("undo:")
            let undo = try require(menu.items.first { $0.action == undoAction }, "Undo menu item missing")
            let redo = try require(menu.items.first { $0.action == NSSelectorFromString("redo:") }, "Redo menu item missing")
            let undoKey = try key(6, modifiers: .maskCommand)
            let redoKey = try key(6, modifiers: [.maskCommand, .maskShift])
            evidence["redoEventCharacters"] = redoKey.characters
            evidence["redoEventCharactersIgnoringModifiers"] = redoKey.charactersIgnoringModifiers
            menu.update()
            try check(!undo.isEnabled && !redo.isEnabled, "Undo or redo was enabled before any edit")
            try editMain()
            let mainEditor = try require(editor(), "Main editor missing")
            let history = try require(mainEditor.undoManager, "Main history missing")
            mainEditor.breakUndoCoalescing()
            let siblingText = String(decoding: siblingOriginal, as: UTF8.self)
            if phase == "undo-tabs" {
                delegate.application(app, open: [sibling])
                _ = try await until("sibling source") { workspace.editor.documentPath == sibling.path ? true : nil }
                let siblingEditor = try require(editor(), "Sibling editor missing")
                try check(siblingEditor.undoManager !== history && siblingEditor.undoManager?.canUndo == false,
                          "Sibling started with main's history")
                workspace.toggleSourceMarkdown()
                try insert("邻", at: 0)
                siblingEditor.breakUndoCoalescing()
                try activate(main)
                try checkMainDraft()
            }
            try check(editor() === mainEditor && window.firstResponder === mainEditor && history.canUndo && !history.canRedo,
                      "Main history was discarded before keyboard routing")
            menu.update()
            let target = app.target(forAction: undoAction, to: nil, from: undo) as AnyObject?
            try check(undo.isEnabled == !before && !redo.isEnabled && (before ? target === window : target === mainEditor),
                      "Undo menu enabled state or responder differs")
            evidence["undoMenuTargetsSource"] = target === mainEditor
            var keyDispatched = false
            evidence["shortcut"] = try await metric(late: true) {
                keyDispatched = app.mainMenu?.performKeyEquivalent(with: undoKey) == true
                if !before { try check(keyDispatched, "Command+Z was not dispatched") }
                try check(workspace.editor.text == (before ? edited : authored) && window.firstResponder === mainEditor,
                          "Command+Z produced unexpected source or focus")
            }
            evidence["undoShortcutDispatched"] = keyDispatched
            evidence["shortcutRestoredSource"] = !before
            if before { history.undo() }
            menu.update()
            try check(!undo.isEnabled && redo.isEnabled == !before, "Undo and redo availability after undo differs")
            let redoDispatched = app.mainMenu?.performKeyEquivalent(with: redoKey) == true
            if before {
                try check(workspace.editor.text == authored, "Baseline unexpectedly redid the draft by shortcut")
                history.redo()
            } else {
                try check(redoDispatched, "Command+Shift+Z was not dispatched")
            }
            try check(workspace.editor.text == edited && window.firstResponder === mainEditor, "Redo did not restore the main draft and focus")
            evidence["redoShortcutRestoredDraft"] = !before
            let point = mainEditor.convert(NSPoint(x: 12, y: 12), to: nil)
            let context = try require(mainEditor.menu(for: mouse(.rightMouseDown, at: point)), "Source right-click menu missing")
            let contextUndo = try require(context.item(withTitle: "撤销"), "Source right-click Undo missing")
            let contextAction = try require(contextUndo.action, "Context Undo has no action")
            try check(contextUndo.isEnabled && app.sendAction(contextAction, to: contextUndo.target, from: contextUndo)
                      && workspace.editor.text == authored, "Source right-click Undo failed")
            let after = try require(mainEditor.menu(for: mouse(.rightMouseDown, at: point)), "Source context menu missing after undo")
            let contextRedo = try require(after.item(withTitle: "重做"), "Source right-click Redo missing")
            let contextRedoAction = try require(contextRedo.action, "Context Redo has no action")
            try check(contextRedo.isEnabled && app.sendAction(contextRedoAction, to: contextRedo.target, from: contextRedo)
                      && workspace.editor.text == edited, "Source right-click Redo failed")
            evidence["contextUndoAndRedo"] = true
            if phase == "undo-tabs" {
                try activate(sibling)
                let siblingEditor = try require(editor(), "Sibling editor missing after return")
                try check(workspace.editor.text == "邻" + siblingText && siblingEditor.undoManager?.canUndo == true,
                          "Main undo or redo changed sibling's draft or history")
                if before { siblingEditor.undoManager?.undo() }
                else {
                    menu.update()
                    let siblingTarget = app.target(forAction: undoAction, to: nil, from: undo) as AnyObject?
                    try check(window.firstResponder === siblingEditor && siblingTarget === siblingEditor && undo.isEnabled,
                              "Edit menu did not follow sibling's source focus")
                    let siblingUndoKey = try key(6, modifiers: .maskCommand)
                    try check(app.mainMenu?.performKeyEquivalent(with: siblingUndoKey) == true, "Sibling Undo shortcut did not dispatch")
                }
                try check(workspace.editor.text == siblingText, "Sibling undo did not restore its own original")
                try activate(main)
                try check(workspace.editor.text == edited && window.firstResponder === mainEditor,
                          "Sibling undo changed main's draft or focus")
                evidence["independentHistories"] = true
            }
        case "undo-table", "undo-tab-order", "undo-tab-single", "undo-tab-save",
             "undo-cell-history-document", "undo-cell-history-cell", "undo-cell-selection-zero", "undo-cell-selection-above",
             "undo-cell-selection-below", "undo-cell-selection-range", "undo-cell-selection-active", "undo-cell-selection-fast",
             "undo-cell-rapid":
            let source = try require(editor(), "Markdown source missing")
            func cellPoint(_ text: String, in reading: NSTextView, atTextStart: Bool = false) throws -> NSPoint {
                let range = (reading.string as NSString).range(of: text)
                let layout = try require(reading.layoutManager, "Table layout manager missing")
                let container = try require(reading.textContainer, "Table text container missing")
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                let x = atTextStart ? box.minX + 0.1 : box.midX
                return NSPoint(x: reading.textContainerOrigin.x + x, y: reading.textContainerOrigin.y + box.midY)
            }
            func openCell(_ text: String, atTextStart: Bool = false) async throws -> NSTextView {
                let initial = try await until("visible table cell") {
                    views(source).compactMap { $0 as? AIReadingTable }.map(\.textView)
                        .first { !$0.visibleRect.isEmpty && $0.string.contains(text) }
                }
                let point = initial.convert(try cellPoint(text, in: initial, atTextStart: atTextStart), to: nil)
                initial.mouseDown(with: try mouse(.leftMouseDown, at: point))
                return try await until("the actual cell becomes focused") {
                    guard workspace.isEditingMarkdownTable, let cell = window.firstResponder as? NSTextView,
                          cell.string == text else { return nil }
                    return cell
                }
            }
            func nativeTab(_ url: URL) throws {
                window.contentView?.layoutSubtreeIfNeeded()
                let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                    $0.tabKey == WorkspaceView.sourceTabKey(url.path) && !$0.visibleRect.isEmpty
                }, "Visible source tab missing: " + url.lastPathComponent)
                let center = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
                app.postEvent(try mouse(.leftMouseUp, at: center), atStart: true)
                tab.mouseDown(with: try mouse(.leftMouseDown, at: center))
            }
            func typeCellCharacter(_ character: String, in input: NSTextView) throws {
                let event = try require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), "Missing Unicode key")
                let characters = Array(character.utf16)
                characters.withUnsafeBufferPointer { units in
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units.baseAddress)
                }
                input.keyDown(with: try require(NSEvent(cgEvent: event), "Missing AppKit Unicode key"))
            }
            if phase == "undo-cell-rapid" {
                let gate = URL(fileURLWithPath: try require(environment["TEXEED_MARKDOWN_WORKSPACE_GATE"], "Cell gate missing"))
                func gateReached(_ name: String) -> Bool {
                    FileManager.default.fileExists(atPath: gate.appendingPathComponent(name).path)
                }
                func document(_ cell: String) -> String {
                    authored.replacingOccurrences(of: "| 原样 |", with: "| \(cell) |")
                }
                let sourceSelection = NSRange(location: (authored as NSString).range(of: "正文").location, length: 2)
                source.setSelectedRange(sourceSelection)
                let input = try await openCell("原样")
                app.mainMenu?.item(withTitle: "编辑")?.submenu?.update()
                let selectAll = try key(0, modifiers: .maskCommand)
                try check(app.mainMenu?.performKeyEquivalent(with: selectAll) == true &&
                          input.selectedRange() == NSRange(location: 0, length: 2), "Command+A did not select the active cell")
                try typeCellCharacter("已", in: input)
                _ = try await until("first request is held before subsequent input") { gateReached("first-started") ? true : nil }
                try typeCellCharacter("测", in: input)
                try check(input.string == "已测", "Second native key did not enter the cell")
                try typeCellCharacter("完", in: input)
                try check(input.string == "已测完" && source.string == authored && !gateReached("third-seen"),
                          "Two further native edits must reach the focused cell before the first response")
                input.keyDown(with: try key(48))
                try check(window.firstResponder === input && input.string == "保留" && input.selectedRange() == NSRange(location: 0, length: 2),
                          "Tab did not enter the adjacent unchanged cell while the first edit was held")
                input.keyDown(with: try key(48, modifiers: .maskShift))
                try check(window.firstResponder === input && input.string == "已测完" && input.selectedRange() == NSRange(location: 0, length: 3),
                          "Shift+Tab did not restore the latest waiting cell value")
                input.moveRight(nil)
                let editingSelection = input.selectedRange()
                try check(editingSelection == NSRange(location: 3, length: 0), "The real editing point must be at the end of the draft")
                evidence["cellWrites"] = try await metric(late: true) {
                    try Data().write(to: gate.appendingPathComponent("first-release"))
                    await workspace.flushMarkdownTable()
                }
                try check(source.string == document("已测完") && workspace.editor.text == source.string && input.string == "已测完" &&
                          window.firstResponder === input && input.selectedRange() == editingSelection && source.selectedRange() == sourceSelection,
                          "Bridge reconciliation changed the last draft, either selection, or the active cell")
                try check(gateReached("third-seen") && before != gateReached("middle-seen"),
                          "Unexpected sequence of real cell requests")

                let history = try require(source.undoManager, "Missing document undo history")
                var expectedCaret = editingSelection.location
                func applyHistory(_ value: String, redo: Bool) async throws {
                    let event = try key(6, modifiers: redo ? [.maskCommand, .maskShift] : .maskCommand)
                    try check(input.performKeyEquivalent(with: event), "The focused cell did not dispatch the native history shortcut")
                    _ = try await until("one history step reaches both cell and source") {
                        workspace.editor.text == document(value) && source.string == document(value) && input.string == value ? true : nil
                    }
                    expectedCaret = min(expectedCaret, value.utf16.count)
                    try check(window.firstResponder === input && source.selectedRange() == sourceSelection &&
                              input.selectedRange() == NSRange(location: expectedCaret, length: 0),
                              "A history step changed the focused cell or a preserved selection")
                }
                let undoValues = before ? ["已", "原样"] : ["已测", "已", "原样"]
                evidence["firstUndo"] = try await metric(late: true) {
                    try await applyHistory(undoValues[0], redo: false)
                }
                for value in undoValues.dropFirst() { try await applyHistory(value, redo: false) }
                try check(!history.canUndo && history.canRedo && !window.isDocumentEdited, "Final Undo did not restore the clean original")
                let redoValues = Array(undoValues.dropLast().reversed()) + ["已测完"]
                for value in redoValues { try await applyHistory(value, redo: true) }
                let currentBytes = try Data(contentsOf: main)
                let currentTime = try main.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try check(history.canUndo && !history.canRedo && window.isDocumentEdited && currentBytes == original && currentTime == mainTime,
                          "Redo changed the persistent file or left the draft clean")
                evidence["undoValues"] = undoValues
                evidence["redoValues"] = redoValues
                evidence["middleRequestReached"] = gateReached("middle-seen")
                evidence["adjacentTabAndBack"] = true
                evidence["preservedDraftFocusSelectionAndDisk"] = true
                break
            }
            if phase.hasPrefix("undo-cell-history-") || phase.hasPrefix("undo-cell-selection-") {
                let checksSelection = phase.hasPrefix("undo-cell-selection-")
                let fast = phase == "undo-cell-selection-fast"
                let zeroSelection = phase == "undo-cell-selection-zero"
                let oldGrouping = before && !checksSelection
                let editMenu = try require(app.mainMenu?.item(withTitle: "编辑")?.submenu, "Edit menu missing")
                delegate.application(app, open: [sibling])
                _ = try await until("sibling opened") { workspace.editor.documentPath == sibling.path ? true : nil }
                try nativeTab(main)
                let clip = try require(source.enclosingScrollView?.contentView, "Document viewport missing")
                var originalSelection = source.selectedRange()
                if zeroSelection {
                    try check(originalSelection == NSRange(location: 0, length: 0), "Short fixture must start with the caret at zero")
                } else if checksSelection {
                    let text = source.string as NSString
                    let marker = phase == "undo-cell-selection-above" ? "正文上方锚点" : "正文下方锚点"
                    let offset = text.range(of: marker).location + 2
                    source.setSelectedRange(NSRange(location: offset, length: 0))
                    if phase == "undo-cell-selection-range" || phase == "undo-cell-selection-active" || fast {
                        for _ in 0..<2 { source.moveRightAndModifySelection(nil) }
                        try check(source.selectedRange() == NSRange(location: offset, length: 2),
                                  "Native selection extension did not select the two source characters")
                    }
                    originalSelection = source.selectedRange()
                    source.scrollRangeToVisible(text.range(of: "| 原样 |"))
                    let table = try await until("projected cell near the viewport") {
                        views(source).compactMap { $0 as? AIReadingTable }.map(\.textView)
                            .first { $0.string.contains("原样") }
                    }
                    let cell = clip.convert(try cellPoint("原样", in: table), from: table)
                    let centered = clip.bounds.offsetBy(dx: 0, dy: cell.y - clip.bounds.midY)
                    clip.scroll(to: clip.constrainBoundsRect(centered).origin)
                    clip.enclosingScrollView?.reflectScrolledClipView(clip)
                    try await Task.sleep(for: .milliseconds(70))
                    window.contentView?.layoutSubtreeIfNeeded()
                    let visibleCell = clip.convert(try cellPoint("原样", in: table), from: table)
                    try check(clip.bounds.contains(visibleCell), "The selected AppKit data cell was outside the source viewport")
                }
                let editingOrigin = clip.bounds.origin
                func checkEditingOrigin(after action: String) throws {
                    if checksSelection {
                        try check(hypot(clip.bounds.minX - editingOrigin.x, clip.bounds.minY - editingOrigin.y) < 1,
                                  "The source viewport moved after \(action) from \(editingOrigin) to \(clip.bounds.origin)")
                    }
                }
                let input = try await openCell("原样")
                editMenu.update()
                let selectAll = try key(0, modifiers: .maskCommand)
                try check(app.mainMenu?.performKeyEquivalent(with: selectAll) == true &&
                          input.selectedRange() == NSRange(location: 0, length: 2), "Command+A did not select the cell")
                try checkEditingOrigin(after: "opening the cell")
                if checksSelection { try check(source.selectedRange() == originalSelection, "Opening the cell moved the source selection") }
                let first = authored.replacingOccurrences(of: "| 原样 |", with: "| 已 |")
                let second = authored.replacingOccurrences(of: "| 原样 |", with: "| 已改 |")
                let gate = environment["TEXEED_MARKDOWN_WORKSPACE_GATE"].map { URL(fileURLWithPath: $0) }
                func gateReached(_ name: String) -> Bool {
                    guard let gate else { return false }
                    return FileManager.default.fileExists(atPath: gate.appendingPathComponent(name).path)
                }
                let afterFirstSelection = NSRange(
                    location: originalSelection.location - (checksSelection && !zeroSelection && phase != "undo-cell-selection-above" ? 1 : 0),
                    length: originalSelection.length)
                func typeCellCharacters() async throws {
                    try typeCellCharacter("已", in: input)
                    if fast {
                        _ = try await until("the first genuine bridge request is held") { gateReached("first-started") ? true : nil }
                    } else {
                        _ = try await until("first separate Unicode edit reaches the source") {
                            source.string == first && input.string == "已" ? true : nil
                        }
                        try checkEditingOrigin(after: "the first source edit")
                        if checksSelection && !before {
                            try check(source.selectedRange() == afterFirstSelection,
                                      "The first original cell write misplaced source selection")
                        }
                    }
                    try typeCellCharacter("改", in: input)
                    if fast {
                        try check(input.string == "已改" && source.string == authored, "Both inputs must precede the held patches")
                    } else {
                        _ = try await until("second separate Unicode edit reaches the source") {
                            source.string == second && input.string == "已改" ? true : nil
                        }
                        try checkEditingOrigin(after: "the second source edit")
                        if checksSelection && !before {
                            try check(source.selectedRange() == originalSelection,
                                      "The second original cell write misplaced source selection")
                        }
                    }
                }
                if checksSelection && !fast { evidence["cellWrites"] = try await metric(late: true, typeCellCharacters) }
                else { try await typeCellCharacters() }
                input.keyDown(with: try key(53))
                _ = try await until("Escape restores the Markdown source focus") {
                    !workspace.isEditingMarkdownTable && window.firstResponder === source ? true : nil
                }
                if fast {
                    let gate = try require(gate, "The fast Escape test needs a real bridge gate")
                    try check(source.string == authored, "Escape did not precede the first bridge response")
                    let explicit = NSRange(location: (authored as NSString).range(of: "正文上方锚点").location + 1, length: 1)
                    source.setSelectedRange(explicit)
                    let deferredOrigin = clip.bounds.origin
                    try Data().write(to: gate.appendingPathComponent("first-release"))
                    _ = try await until("first released edit reaches the source") {
                        source.string == first && gateReached("second-started") ? true : nil
                    }
                    try check(source.selectedRange() == explicit, "First deferred edit moved the newer explicit source selection")
                    try check(hypot(clip.bounds.minX - deferredOrigin.x, clip.bounds.minY - deferredOrigin.y) < 1,
                              "First deferred edit scrolled the source viewport")
                    try Data().write(to: gate.appendingPathComponent("second-release"))
                    _ = try await until("both cell edits reach the source") { source.string == second ? true : nil }
                    try check(source.selectedRange() == explicit, "Second deferred edit moved the newer explicit source selection")
                    try check(hypot(clip.bounds.minX - deferredOrigin.x, clip.bounds.minY - deferredOrigin.y) < 1,
                              "Second deferred edit scrolled the source viewport")
                    evidence["escapeBeforeEitherResponse"] = true
                    evidence["explicitSelectionAfterEscape"] = [explicit.location, explicit.length]
                    evidence["deferredEditsPreservedViewport"] = true
                }
                try nativeTab(sibling)
                _ = try await until("sibling selected through its tab") { workspace.editor.documentPath == sibling.path ? true : nil }
                try nativeTab(main)
                _ = try await until("main draft restored") {
                    workspace.editor.documentPath == main.path && workspace.editor.text == second ? true : nil
                }
                let cellHistory = phase == "undo-cell-history-cell" || phase == "undo-cell-selection-active"
                let active = cellHistory ? try await openCell("已改", atTextStart: true) : source
                let historyOrigin = clip.bounds.origin
                func selection() -> [Int] {
                    let selected = active.selectedRange()
                    return [selected.location, selected.length]
                }
                var selections = [selection()]
                var sourceSelections = [[source.selectedRange().location, source.selectedRange().length]]
                func applyHistory(redo: Bool, draft: String, cell: String) async throws -> Bool {
                    let event = try key(6, modifiers: redo ? [.maskCommand, .maskShift] : .maskCommand)
                    let dispatched: Bool
                    if active === source {
                        editMenu.update()
                        dispatched = app.mainMenu?.performKeyEquivalent(with: event) == true
                    } else {
                        dispatched = active.performKeyEquivalent(with: event)
                    }
                    _ = try await until("the app applies one native Undo/Redo command") {
                        workspace.editor.text == draft && window.firstResponder === active &&
                        (active === source || active.string == cell) ? true : nil
                    }
                    selections.append(selection())
                    sourceSelections.append([source.selectedRange().location, source.selectedRange().length])
                    if checksSelection && cellHistory {
                        try check(hypot(clip.bounds.minX - historyOrigin.x, clip.bounds.minY - historyOrigin.y) < 1,
                                  "In-cell history moved the source viewport")
                    }
                    return dispatched
                }
                evidence["firstUndo"] = try await metric(late: true) {
                    let dispatched = try await applyHistory(redo: false, draft: oldGrouping ? authored : first, cell: oldGrouping ? "原样" : "已")
                    try check(dispatched, "First Undo did not dispatch")
                }
                let history = try require(source.undoManager, "Missing source UndoManager")
                try check(history.canUndo == !oldGrouping, "The first Undo did not leave the expected remaining history")
                let nextUndo = try await applyHistory(redo: false, draft: authored, cell: "原样")
                if !oldGrouping { try check(nextUndo, "Second Undo did not dispatch") }
                let undoSelections = selections
                try check(!history.canUndo && history.canRedo && !window.isDocumentEdited, "The final Undo did not restore the original draft")
                let redoFirst = try await applyHistory(redo: true, draft: oldGrouping ? second : first, cell: oldGrouping ? "已改" : "已")
                try check(redoFirst, "First Redo did not dispatch")
                if !oldGrouping {
                    let redoSecond = try await applyHistory(redo: true, draft: second, cell: "已改")
                    try check(redoSecond, "Second Redo did not dispatch")
                }
                try check(window.isDocumentEdited && tabs() == ["main.md", "sibling.md"], "Redo changed project or tab state")
                evidence["undoValues"] = oldGrouping ? ["已改", "原样", "原样"] : ["已改", "已", "原样"]
                evidence["redoValues"] = oldGrouping ? ["原样", "已改"] : ["原样", "已", "已改"]
                evidence["sameFocusThroughHistory"] = true
                evidence["undoSelections"] = undoSelections
                evidence["redoSelections"] = Array(selections.dropFirst(undoSelections.count))
                if checksSelection {
                    let original = [originalSelection.location, originalSelection.length]
                    let translated = [afterFirstSelection.location, afterFirstSelection.length]
                    let expected = [translated, original, translated, original]
                    let restored = Array(sourceSelections.dropFirst())
                    try check(before ? restored != expected : restored == expected,
                              "Unexpected source selection history: \(restored), expected \(expected)")
                    if cellHistory {
                        try check(selections.allSatisfy { $0 == [0, 0] }, "Cell history changed its focused insertion point")
                    }
                    evidence["initialSourceSelection"] = original
                    evidence["sourceSelectionAfterEachHistoryStep"] = restored
                    evidence["openingAndEditingPreservedViewport"] = true
                }
                break
            }
            if phase.hasPrefix("undo-tab-") {
                let gate = URL(fileURLWithPath: try require(environment["TEXEED_MARKDOWN_WORKSPACE_GATE"], "Cell gate missing"))
                let fileManager = FileManager.default
                let state = try require(Mirror(reflecting: delegate).children.first { $0.label == "state" }?.value as? Workspace,
                                        "Workspace model missing")
                func gateReached(_ name: String) -> Bool { fileManager.fileExists(atPath: gate.appendingPathComponent(name).path) }
                delegate.application(app, open: [sibling])
                _ = try await until("sibling tab available") { workspace.editor.documentPath == sibling.path ? true : nil }
                try nativeTab(main)
                _ = try await until("main selected through its tab") { workspace.editor.documentPath == main.path ? true : nil }
                let cell = try await openCell("原样")
                app.mainMenu?.item(withTitle: "编辑")?.submenu?.update()
                let selectAll = try key(0, modifiers: .maskCommand)
                try check(app.mainMenu?.performKeyEquivalent(with: selectAll) == true &&
                          cell.selectedRange() == NSRange(location: 0, length: 2), "Command+A did not select the cell alone")
                cell.insertText("已", replacementRange: NSRange(location: NSNotFound, length: 0))
                _ = try await until("first cell request in flight") { gateReached("first-started") ? true : nil }
                cell.insertText("改", replacementRange: NSRange(location: NSNotFound, length: 0))
                try check(cell.string == "已改", "Native cell did not receive both character commits")
                cell.keyDown(with: try key(53))
                _ = try await until("Escape returns to the source") { window.firstResponder === source ? true : nil }
                let saveRequested = phase == "undo-tab-save"
                if saveRequested { try saveWithKey() }
                try nativeTab(sibling)
                try check(state.activePath == main.path, "The first tab request did not wait for the native cell")
                try Data().write(to: gate.appendingPathComponent("first-release"))
                _ = try await until("first edit applied and second still blocked") {
                    source.string.contains("| 已 |") && gateReached("second-started") ? true : nil
                }
                evidence["visibleDuringSecondRequest"] = workspace.editor.documentPath.map { URL(fileURLWithPath: $0).lastPathComponent }
                evidence["modelDuringSecondRequest"] = state.activePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                try check(workspace.editor.documentPath == (before ? sibling.path : main.path) && state.activePath == main.path,
                          "Unexpected editor/model during the pending edit")
                let single = phase == "undo-tab-single"
                if !single { try nativeTab(main) }
                try check(!source.string.contains("| 已改 |"), "Both edits completed before the second tab choice")
                let final = before || single ? sibling : main
                let draft = authored.replacingOccurrences(of: "| 原样 |", with: "| 已改 |")
                evidence["navigation"] = try await metric {
                    try Data().write(to: gate.appendingPathComponent("second-release"))
                    _ = try await until("complete cell draft and stable tab request") {
                        workspace.editor.documentPath == final.path && state.activePath == final.path && source.string == draft ? true : nil
                    }
                }
                try await Task.sleep(for: .milliseconds(180))
                try check(workspace.editor.documentPath == final.path && state.activePath == final.path,
                          "An obsolete tab selection changed the editor after settlement")
                try check(source.string == draft && tabs() == ["main.md", "sibling.md"], "Edits or workspace tabs were lost")
                evidence["finalSource"] = final.lastPathComponent
                evidence["allCellChangesPreserved"] = true
                evidence["tabSelections"] = single ? ["sibling.md"] : ["sibling.md", "main.md"]
                evidence["sourceCaret"] = source.selectedRange().location
                if saveRequested {
                    if !before {
                        _ = try await until("the separate pending save reaches disk") {
                            (try? Data(contentsOf: main)) == Data(draft.utf8) && !window.isDocumentEdited ? true : nil
                        }
                    }
                    let after = try Data(contentsOf: main)
                    try check(after == original || after == Data(draft.utf8), "The independent save lost part of the cell edit")
                    evidence["savedOnDisk"] = after == Data(draft.utf8)
                }
                break
            }
            let cell = try await openCell("原样")
            let end = NSRange(location: cell.string.utf16.count, length: 0)
            cell.insertText("改", replacementRange: end)
            let drafted = authored.replacingOccurrences(of: "| 原样 |", with: "| 原样改 |")
            _ = try await until("table's raw draft") { workspace.editor.text == drafted ? true : nil }
            let escape = try key(53)
            cell.keyDown(with: escape)
            _ = try await until("Escape returns to the Markdown document") {
                !workspace.isEditingMarkdownTable && window.firstResponder === source ? true : nil
            }
            try saveWithKey()
            _ = try await until("saved original table bytes") {
                (try? Data(contentsOf: main)) == Data(drafted.utf8) && !window.isDocumentEdited ? true : nil
            }
            delegate.application(app, open: [sibling])
            _ = try await until("sibling after cell save") { workspace.editor.documentPath == sibling.path ? true : nil }
            try activate(main)
            let savedCell = try await openCell("原样改")
            let undoKey = try key(6, modifiers: .maskCommand)
            let redoKey = try key(6, modifiers: [.maskCommand, .maskShift])
            try check(savedCell.performKeyEquivalent(with: undoKey), "Cell Undo did not dispatch")
            _ = try await until("cell document Undo after save and tab switch") {
                workspace.editor.text == authored && savedCell.string == "原样" && window.firstResponder === savedCell ? true : nil
            }
            try check(savedCell.performKeyEquivalent(with: redoKey), "Cell Redo did not dispatch")
            _ = try await until("cell document Redo preserved cell focus") {
                workspace.editor.text == drafted && savedCell.string == "原样改" && window.firstResponder === savedCell ? true : nil
            }
            try check(!window.isDocumentEdited, "Redo did not restore the saved cell baseline")
            evidence["cellUndoRedoAndFocus"] = true
        case "save", "save-attribution":
            try editMain()
            // Exercise the existing editor route independently of Markdown catalog discovery.
            workspace.onRow?(SidebarRow(title: "sample.txt", path: asset.path, indent: 1))
            _ = try await until("plain-text source") { workspace.editor.documentPath == asset.path ? true : nil }
            try insert(" 独立保存", at: originalAsset.count - 1)
            let attribution = phase == "save-attribution"
            let partial = "保存完成 · 仍有更新的未保存修改"
            func measureSave(expected: Data) async throws -> [String: Any] {
                try await metric(late: attribution) {
                    try saveWithKey()
                    if !before {
                        _ = try await until("plain-text save") {
                            (try? Data(contentsOf: asset)) == expected && (!attribution || hasStatus(partial)) ? true : nil
                        }
                    }
                }
            }
            if attribution { try await Task.sleep(for: .milliseconds(650)) }
            let save = try await measureSave(expected: savedAsset)
            let after = try Data(contentsOf: asset)
            try check(after == (before ? originalAsset : savedAsset), "Save affected unexpected disk bytes")
            if !before { try check(hasStatus(partial), "The status lost the unsaved main draft") }
            if attribution {
                let text = String(decoding: savedAsset, as: UTF8.self)
                try insert(" 再存", at: (text as NSString).length - 1)
                let next = Data((text.dropLast() + " 再存\n").utf8)
                try await Task.sleep(for: .milliseconds(650))
                evidence["repeatDiskSave"] = try await measureSave(expected: next)
                let afterRepeat = try Data(contentsOf: asset)
                try check(afterRepeat == (before ? originalAsset : next), "Second asset save changed unexpected bytes")
                if !before {
                    let modification = try asset.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    evidence["emptySnapshot"] = try await measureSave(expected: next)
                    let afterEmptySave = try asset.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    try check(afterEmptySave == modification, "Empty asset save rewrote the file")
                }
            }
            try activate(main)
            try checkMainDraft()
            evidence["save"] = save
            evidence["assetWritten"] = after != originalAsset
            evidence["saveMenu"] = "保存"
            evidence["status"] = hasStatus(partial) ? partial as Any : NSNull()
            evidence["mainCaret"] = editor()?.selectedRange().location
        case "tree":
            try editMain()
            let panel = try showFiles()
            let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "Native file table missing")
            _ = try await until("complete standalone Markdown directory") {
                titles() == ["assets", "main.md · 主文件", "sibling.md"] ? true : nil
            }
            try filter("sibling", in: panel)
            try check(titles() == ["sibling.md"], "Sibling was missing from the native filter")
            try clickRow("sibling.md", in: table)
            _ = try await until("sibling through the tree") { workspace.editor.documentPath == sibling.path ? true : nil }
            try check(window.firstResponder === table && window.representedURL?.path == main.path && tabs() == ["main.md", "sibling.md"],
                      "Opening a tree row changed its focus or the primary project")
            try activate(main)
            try checkMainDraft()
            try filter("", in: panel)
            try clickRow("assets", in: table)
            try check(titles() == ["assets", "  sample.txt", "main.md · 主文件", "sibling.md"], "Folder click did not show the asset")
            try clickRow("sample.txt", in: table)
            _ = try await until("plain text through the tree") { workspace.editor.documentPath == asset.path ? true : nil }
            try check(window.firstResponder === table, "Plain-text row lost the project tree focus")
            try insert(" 独立保存", at: originalAsset.count - 1)
            try saveWithKey()
            _ = try await until("asset-only save status") {
                (try? Data(contentsOf: asset)) == savedAsset && hasStatus("保存完成 · 仍有更新的未保存修改") ? true : nil
            }
            try activate(main)
            try checkMainDraft()
            let markdownBytes = try Data(contentsOf: main)
            try check(markdownBytes == original, "Asset save included the original Markdown draft")
            let added = root.appendingPathComponent("new.md")
            try Data("# Added\n".utf8).write(to: added)
            _ = try await until("watcher adding a Markdown sibling") { titles().contains("new.md") ? true : nil }
            try FileManager.default.removeItem(at: added)
            _ = try await until("watcher removing a Markdown sibling") { titles().contains("new.md") ? nil : true }
            try checkMainDraft()
            try check(titles().contains("  sample.txt"), "Watcher refresh collapsed the assets folder")
            try saveWithKey()
            _ = try await until("main source save status") {
                (try? Data(contentsOf: main)) == Data(edited.utf8) && hasStatus("所有修改已保存") ? true : nil
            }
            try check(!window.isDocumentEdited, "The two saves left the window dirty")
            let modification = try main.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try saveWithKey()
            try check(hasStatus("所有修改已保存"), "Empty save did not keep the all-saved status")
            let afterEmptySave = try main.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try check(afterEmptySave == modification, "Empty save rewrote the main file")
            evidence["treeRetainedFocus"] = true
            evidence["returnedMainCaret"] = editor()?.selectedRange().location
            evidence["watcherAddAndRemove"] = true
            evidence["assetOnlySave"] = true
            evidence["mainSavedSeparately"] = true
            evidence["emptySaveUnchanged"] = true
        case "race":
            let gate = URL(fileURLWithPath: try require(environment["TEXEED_MARKDOWN_WORKSPACE_GATE"], "Read gate missing"))
            let files = FileManager.default
            try editMain()
            workspace.onRow?(SidebarRow(title: "sibling.md", path: sibling.path))
            _ = try await until("an occupied read gate") { files.fileExists(atPath: gate.appendingPathComponent("started").path) ? true : nil }
            try activate(main)
            try Data().write(to: gate.appendingPathComponent("release"))
            _ = try await until("the old bridge response") { files.fileExists(atPath: gate.appendingPathComponent("responded").path) ? true : nil }
            let state = try require(Mirror(reflecting: delegate).children.first { $0.label == "state" }?.value as? Workspace,
                                    "No workspace model for the delayed selection")
            if before {
                _ = try await until("the baseline stale tab") { tabs().contains("sibling.md") ? true : nil }
            } else {
                try await Task.sleep(for: .milliseconds(170))
                try checkMainDraft()
                try check(tabs() == ["main.md"], "The obsolete response opened its tab")
            }
            evidence["staleReadOpenedTab"] = tabs().contains("sibling.md")
            evidence["activeEditorAfterStaleRead"] = workspace.editor.documentPath.map { URL(fileURLWithPath: $0).lastPathComponent }
            evidence["activeModelAfterStaleRead"] = state.activePath.map { URL(fileURLWithPath: $0).lastPathComponent }
            if !before {
                try check(state.activePath == main.path, "The obsolete response changed the active source model")
                delegate.application(app, open: [sibling])
                _ = try await until("fresh sibling request") { workspace.editor.documentPath == sibling.path ? true : nil }
            }
            try activate(main)
            try checkMainDraft()
            evidence["freshSiblingOpened"] = tabs().contains("sibling.md")
        default:
            throw Failure(errorDescription: "Unknown phase " + phase)
        }

        let mainNow = try main.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let siblingNow = try sibling.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let mainBytes = try Data(contentsOf: main)
        let siblingBytes = try Data(contentsOf: sibling)
        if phase == "tree" {
            try check(mainBytes == Data(edited.utf8) && siblingBytes == siblingOriginal && siblingTime == siblingNow,
                      "Saving main touched a Markdown sibling or lost its edit")
        } else if phase == "undo-tab-save" {
            try check(siblingBytes == siblingOriginal && siblingTime == siblingNow, "The separate save changed a sibling")
        } else if phase == "undo-table" {
            let expected = authored.replacingOccurrences(of: "| 原样 |", with: "| 原样改 |")
            try check(mainBytes == Data(expected.utf8) && siblingBytes == siblingOriginal && siblingTime == siblingNow,
                      "Cell undo or redo wrote to disk unexpectedly")
            evidence["tableSaveBytesPreserved"] = true
        } else {
            try check(mainBytes == original && siblingBytes == siblingOriginal && mainTime == mainNow && siblingTime == siblingNow,
                      "The two source Markdown files changed on disk")
            evidence["markdownDiskUnchanged"] = true
        }
        try check(!window.isVisible && app.activationPolicy() == .prohibited, "Test window was visible")
        evidence["foregroundUnchanged"] = front == NSWorkspace.shared.frontmostApplication?.processIdentifier
        return evidence
    }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    private static func until<T>(_ reason: String, _ read: () -> T?) async throws -> T {
        for _ in 0..<300 {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "Timed out waiting for " + reason)
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func require<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(errorDescription: error) }
        return value
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ error: String) throws {
        guard condition() else { throw Failure(errorDescription: error) }
    }
}
