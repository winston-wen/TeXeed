import AppKit
import Darwin

@MainActor private final class WorkspaceTestWindow: TeXeedWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor
struct WorkspaceMenuProbe {
    static var projectNameExport: String?
    static var seedProjectNamePDF: ((AppDelegate, String) -> Void)?
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        let fileFilter = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_FILTER"]
        let filenameOrdinal = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILENAME_ORDINAL"]
        let fileOrder = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_ORDER"]
        let sidebarFocus = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_SIDEBAR_FOCUS"]
        let sidebarSplitFocus = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_SIDEBAR_SPLIT_FOCUS"]
        let fileTreeKeyboard = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_TREE_KEYBOARD"]
        let projectName = ProcessInfo.processInfo.environment["TEXEED_PROJECT_NAME_PROBE"]
        let offscreen = [fileFilter, filenameOrdinal, fileOrder, sidebarFocus, sidebarSplitFocus, fileTreeKeyboard, projectName]
            .contains { $0 != nil }
        app.setActivationPolicy(offscreen ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                try await run(app)
                print("PASS workspace native probe complete")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
        FileHandle.standardError.write(Data("FAIL: AppKit left the event loop before verification completed\n".utf8))
        exit(1)
    }

    static func run(_ app: NSApplication) async throws {
        let renameOnly = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_RENAME"] == "1"
        let catalogueMode = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_CATALOGUE"]
        let fileFilter = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_FILTER"]
        let filenameOrdinal = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILENAME_ORDINAL"]
        let fileOrder = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_ORDER"]
        let sidebarFocus = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_SIDEBAR_FOCUS"]
        let sidebarSplitFocus = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_SIDEBAR_SPLIT_FOCUS"]
        let fileTreeKeyboard = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILE_TREE_KEYBOARD"]
        let projectName = ProcessInfo.processInfo.environment["TEXEED_PROJECT_NAME_PROBE"]
        let projectCatalogue = catalogueMode != nil || fileFilter != nil || filenameOrdinal != nil || fileOrder != nil
        let sidebarKeyboard = sidebarFocus != nil || sidebarSplitFocus != nil || fileTreeKeyboard != nil
        let historyTarget = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_DIVIDER_HISTORY"]
        if renameOnly || projectCatalogue || historyTarget != nil || sidebarKeyboard || projectName != nil {
            UserDefaults.standard.set(false, forKey: "live")
        }
        let workspaceWindow = WorkspaceTestWindow(contentRect: NSRect(x: -2500, y: 60, width: 1260, height: 767),
                                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: workspaceWindow)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let window = try require(app.windows.first { $0.title == "TeXeed" }, "Welcome window missing")
        if let projectName, let path = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE"] {
            try await projectNameWorkflow(app, delegate: delegate, window: window, path: path, mode: projectName)
            return
        }
        if !renameOnly && !projectCatalogue && historyTarget == nil && !sidebarKeyboard {
            try await layoutSettings(window)
            try await aiSettings(window, workspace: nil)
        }
        guard let configuredFile = ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE"] else { return }
        let file = projectCatalogue || sidebarKeyboard ? URL(fileURLWithPath: configuredFile).standardizedFileURL.path : configuredFile
        delegate.application(app, open: [URL(fileURLWithPath: file)])
        try await until("Workspace fixture did not open") { window.representedURL?.path == file }
        let workspace = try require(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "No workspace view")
        if let sidebarFocus {
            try await sidebarFocusWorkflow(window, workspace: workspace, baseline: sidebarFocus == "before")
            return
        }
        if let sidebarSplitFocus {
            try await sidebarSplitFocusWorkflow(window, workspace: workspace, main: file, baseline: sidebarSplitFocus == "before")
            return
        }
        if let fileTreeKeyboard {
            try await fileTreeKeyboardWorkflow(window, workspace: workspace, main: file, baseline: fileTreeKeyboard == "before")
            return
        }
        if let historyTarget {
            try await dividerHistory(app, delegate: delegate, window: window, workspace: workspace, first: file, second: historyTarget)
            return
        }
        if let filenameOrdinal {
            try await filenameOrdinalWorkflow(window, workspace: workspace, mode: filenameOrdinal, file: file)
            return
        }
        if let fileOrder {
            try await fileOrderWorkflow(window, workspace: workspace, baseline: fileOrder == "before")
            return
        }
        if let comparison = catalogueMode ?? fileFilter {
            window.setFrameOrigin(NSPoint(x: -2500, y: 60))
            try await catalogueWorkflow(window, workspace: workspace, baseline: comparison == "before", file: file,
                                        researchNote: fileFilter != nil)
            return
        }
        if renameOnly {
            workspace.changeMode(.files)
            try await renameWorkflow(window, workspace: workspace, main: file)
            return
        }
        window.setFrameAutosaveName("")
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1260, height: 795)), display: true)
        let rail = try identified("TeXeed.SidebarRail", in: workspace)
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        let divider = try identified("TeXeed.SidebarDivider", in: workspace)
        let outline = try require(try identified("TeXeed.Sidebar.outline", in: workspace) as? NSButton, "Outline button missing")
        let files = try require(try identified("TeXeed.Sidebar.files", in: workspace) as? NSButton, "Files button missing")
        try await until("Sidebar did not reach its initial expanded width") {
            window.contentView?.layoutSubtreeIfNeeded()
            return abs(workspace.sidebarWidth() - 294) < 1
        }
        let initial = workspace.sidebarWidth()
        try check(!panel.isHidden && abs(rail.frame.width - 42) < 0.5, "Expanded workspace lost its fixed rail")

        try await until("Sidebar outline has not been populated") { (try? outlineCell(in: panel)) != nil }
        let originalCell = try outlineCell(in: panel)
        let originalLabel = try require(views(originalCell).compactMap { $0 as? NSTextField }.first, "Outline cell has no label")
        let before = originalLabel.frame.width
        print("Sidebar before widening: \(sidebarGeometry(panel: panel, cell: originalCell, label: originalLabel))")
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1440, height: 828)), display: true)
        workspace.layoutSubtreeIfNeeded()
        try check(abs(workspace.sidebarWidth() - initial) < 1, "Window widening grew the sidebar")
        let edge = divider.convert(NSPoint(x: 0, y: divider.bounds.midY), to: nil)
        let wider = NSPoint(x: edge.x + 80, y: edge.y)
        divider.mouseDown(with: try mouse(.leftMouseDown, at: edge, in: window))
        divider.mouseDragged(with: try mouse(.leftMouseDragged, at: wider, in: window))
        divider.mouseUp(with: try mouse(.leftMouseUp, at: wider, in: window))
        workspace.layoutSubtreeIfNeeded()
        if let cell = try? outlineCell(in: panel), let label = views(cell).compactMap({ $0 as? NSTextField }).first {
            print("Sidebar after widening: \(sidebarGeometry(panel: panel, cell: cell, label: label))")
        }
        try await until("Sidebar row did not use the added width") {
            workspace.layoutSubtreeIfNeeded()
            guard let cell = try? outlineCell(in: panel), let label = views(cell).compactMap({ $0 as? NSTextField }).first else { return false }
            return label.frame.width >= before + 65
        }

        let expanded = workspace.sidebarWidth()
        outline.performClick(nil)
        try await until("Active icon did not collapse the workspace to the rail width") {
            window.contentView?.layoutSubtreeIfNeeded()
            let sourceOrigin = workspace.editor.convert(NSPoint.zero, to: workspace)
            return panel.isHidden && !workspace.sidebarVisible && abs(sourceOrigin.x - 42) <= 2
        }
        files.performClick(nil)
        try await until("Another icon did not reopen its panel") { workspace.sidebarVisible && workspace.mode == .files }
        try check(abs(workspace.sidebarWidth() - expanded) < 1, "Reopen forgot the expanded width")
        try trigger("视图", "工作区")
        try await until("View menu did not collapse sidebar") { !workspace.sidebarVisible }
        let mouse = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: rail.convert(NSPoint(x: 10, y: 8), to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 2, pressure: 1), "Cannot make rail event")
        rail.mouseDown(with: mouse)
        try await until("Double-clicking blank rail did not restore sidebar") { workspace.sidebarVisible }
        try await layoutSettings(window)
        try await aiSettings(window, workspace: workspace)
        try await openHistory(window, workspace: workspace)
        try sourceMenus(window, workspace: workspace)
        print("PASS ResearchNote: rail toggles, preserved 42pt rail, flexible sidebar rows, layout settings, AI settings tab and source menus")
        try await renameWorkflow(window, workspace: workspace, main: file)
    }

    static func sidebarFocusWorkflow(_ window: NSWindow, workspace: WorkspaceView, baseline: Bool) async throws {
        let rail = try identified("TeXeed.SidebarRail", in: workspace)
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        let outline = try identified("TeXeed.Sidebar.outline", in: workspace)
        let searchButton = try identified("TeXeed.Sidebar.search", in: workspace)
        let source = try require(views(workspace.editor).compactMap { $0 as? NSTextView }.first, "No source editor")
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: "b", charactersIgnoringModifiers: "b",
                                                isARepeat: false, keyCode: 11), "No workspace shortcut event")
        func toggle() throws {
            try check(NSApp.mainMenu?.performKeyEquivalent(with: event) == true, "Workspace shortcut did not dispatch")
            workspace.layoutSubtreeIfNeeded()
        }
        func liveHeap() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return stats.size_in_use
        }
        workspace.restoreSidebar(visible: true, width: 374)
        try await until("Sidebar outline missing") { (try? outlineCell(in: panel)) != nil }
        for index in 0...7 {
            workspace.changeMode(.outline, notify: false)
            try check(window.makeFirstResponder(outline), "Could not focus the outline button")
            try toggle()
            try check(panel.isHidden && (window.firstResponder as? NSView)?.isDescendant(of: rail) == true,
                      "Collapse moved focus off the selected sidebar icon")
            let heapBefore = liveHeap()
            let started = DispatchTime.now().uptimeNanoseconds
            try toggle()
            let dispatch = DispatchTime.now().uptimeNanoseconds
            let outlineFocus = (window.firstResponder as? NSView)?.isDescendant(of: panel) == true
            try check(workspace.sidebarVisible && workspace.sidebarWidth() == 374 && outlineFocus != baseline,
                      "Outline focus after reopening was \(String(describing: window.firstResponder))")
            try await Task.sleep(for: .milliseconds(60))
            let settled = DispatchTime.now().uptimeNanoseconds
            let heapDelta = liveHeap() - heapBefore
            let visibleControls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count

            workspace.changeMode(.search, notify: false)
            try check(window.makeFirstResponder(searchButton), "Could not focus the search button")
            try toggle()
            try toggle()
            let searchFocus = workspace.search.currentEditor() != nil && window.firstResponder === workspace.search.currentEditor()
            try check(searchFocus != baseline, "Search focus after reopening was \(String(describing: window.firstResponder))")
            try check(window.makeFirstResponder(workspace.search), "Could not focus the sidebar field editor")
            try toggle()
            try check(window.firstResponder === source, "Collapsing the focused field did not restore the source editor")
            try toggle()
            try check(window.firstResponder === source, "Reopening from the source stole its keyboard focus")
            if index > 0 {
                print("SIDEBAR_FOCUS \(index) \(outlineFocus) \(searchFocus) \(Double(dispatch - started) / 1e6) \(Double(settled - started) / 1e6) \(heapDelta) \(visibleControls)")
            }
        }
        try check(!window.isVisible && !NSApp.isActive, "Sidebar probe activated the desktop")
    }

    static func sidebarSplitFocusWorkflow(_ window: NSWindow, workspace: WorkspaceView, main: String, baseline: Bool) async throws {
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        let divider = try identified("TeXeed.SidebarDivider", in: workspace)
        let rail = try identified("TeXeed.SidebarRail", in: workspace)
        let searchButton = try require(try identified("TeXeed.Sidebar.search", in: workspace) as? NSButton, "Search button missing")
        let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "Search results missing")
        let child = URL(fileURLWithPath: main).deletingLastPathComponent().appendingPathComponent("sections/introduction.tex").path
        let leftKey = WorkspaceView.sourceTabKey(main), rightKey = WorkspaceView.sourceTabKey(child)

        let toggle = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, characters: "b", charactersIgnoringModifiers: "b",
                                                  isARepeat: false, keyCode: 11), "No sidebar keyboard event")
        func keyboardToggle() throws {
            try check(NSApp.mainMenu?.performKeyEquivalent(with: toggle) == true, "Sidebar shortcut did not dispatch")
            workspace.layoutSubtreeIfNeeded()
        }
        func input(in group: WorkspaceTabGroup) throws -> NSTextView {
            try require(views(workspace.sourceEditor(in: group)).compactMap { $0 as? NSTextView }
                .first { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }, "Missing visible source in \(group)")
        }
        func prepare(_ text: NSTextView, name: String) throws -> (text: String, selection: NSRange) {
            try check(window.makeFirstResponder(text), "Cannot focus " + name)
            let draft = "% sidebar focus draft in \(name)\n"
            text.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
            try check(text.string.hasPrefix(draft), "The source draft did not enter " + name)
            let selection = NSRange(location: 2, length: 7)
            text.setSelectedRange(selection)
            return (text.string, selection)
        }
        func search() throws {
            if !workspace.sidebarVisible || workspace.mode != .search { searchButton.performClick(nil) }
            try check(window.makeFirstResponder(workspace.search), "Cannot focus the native search field")
            try check(window.firstResponder === workspace.search.currentEditor(), "The active focus is not the search field editor")
        }
        func collapsed() throws {
            try check(!workspace.sidebarVisible && panel.isHidden && divider.isHidden && abs(rail.frame.width - 42) < 0.5 &&
                      abs(workspace.sidebarWidth() - 374) < 0.5, "Collapsing changed the 42 point rail or remembered width")
        }
        func memory() -> Int {
            var bytes = malloc_statistics_t()
            malloc_zone_statistics(nil, &bytes)
            return Int(bytes.size_in_use)
        }
        func milliseconds(_ start: ContinuousClock.Instant) -> Double {
            let elapsed = (ContinuousClock.now - start).components
            return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        }

        workspace.restoreSidebar(visible: true, width: 374)
        try await until("ResearchNote was not ready for compilation") {
            workspace.sourceEditor(in: .left).documentPath == main && workspace.sourceEditor(in: .left).isEditable
        }
        workspace.onBuild?()
        try await until("ResearchNote PDF never opened") { workspace.preview.pageCount > 0 }
        let pages = workspace.preview.pageCount
        let left = try input(in: .left)
        let leftOriginal = try String(contentsOfFile: main, encoding: .utf8)
        let rightOriginal = try String(contentsOfFile: child, encoding: .utf8)
        let leftDraft = try prepare(left, name: "left")
        workspace.onRow?(.init(title: "introduction.tex", path: child))
        try await until("Project did not open its input file") { workspace.baseTabLayout.group(owning: rightKey) != nil }
        try check(workspace.onPreviewDock?(rightKey, .base(group: .right, index: 0, split: false)) == true,
                  "Workspace refused its normal right tab target")
        try await until("Both source tabs were not visible together") {
            workspace.activeBaseTab(in: .left) == leftKey && workspace.activeBaseTab(in: .right) == rightKey
        }
        let right = try input(in: .right)
        let rightDraft = try prepare(right, name: "right")
        try search()
        let field = try require(workspace.search.currentEditor() as? NSTextView, "Missing working search input")
        field.insertText("Introduction", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try await until("Real search produced no results") { workspace.filterText == "Introduction" && table.numberOfRows > 0 }
        try keyboardToggle()
        try collapsed()
        try check(window.firstResponder === right, "Closing with both visible source tabs did not return to the last source")

        let pdfTab = try require(views(workspace).compactMap { $0 as? PDFDockTab }
            .first { $0.tabKey == main && !$0.isHiddenOrHasHiddenAncestor }, "Missing actual PDF tab in the right group")
        pdfTab.performClick(nil)
        try await until("The right PDF tab never hid its source") {
            workspace.activeBaseTab(in: .right) == main && workspace.sourceEditor(in: .right).isHiddenOrHasHiddenAncestor &&
            !workspace.sourceEditor(in: .left).isHiddenOrHasHiddenAncestor
        }
        let runs = 8
        for sample in 0..<runs {
            try search()
            try check(workspace.filterText == "Introduction" && table.numberOfRows > 0, "Reopened sidebar lost the search")
            let heap = memory()
            let start = ContinuousClock.now
            try keyboardToggle()
            let dispatch = milliseconds(start)
            try collapsed()
            let focus = window.firstResponder
            try check((focus === left) != baseline, "The visible left source did not get the expected keyboard focus: \(String(describing: focus))")
            try check(left.string == leftDraft.text && left.selectedRange() == leftDraft.selection &&
                      right.string == rightDraft.text && right.selectedRange() == rightDraft.selection,
                      "Folding the sidebar changed a document draft or text selection")
            try await Task.sleep(for: .milliseconds(60))
            workspace.layoutSubtreeIfNeeded()
            let controls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
            if sample > 0 {
                let focusType = focus.map { String(describing: type(of: $0)) } ?? "nil"
                print("SIDEBAR_SPLIT_FOCUS \(sample) \(focus === left) \(focusType) \(dispatch) \(milliseconds(start)) \(memory() - heap) \(controls)")
            }
        }

        // Repeated activation of the active search icon uses the same collapse route.
        try search()
        searchButton.performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        try collapsed()
        try check(left.string == leftDraft.text && left.selectedRange() == leftDraft.selection,
                  "Same-icon collapse changed the left draft or selection")
        try search()
        workspace.onCloseWorkspaceTabs?([leftKey, rightKey])
        try await until("Only the PDF tab should remain visible") {
            workspace.baseTabLayout.group(owning: leftKey) == nil && workspace.baseTabLayout.group(owning: rightKey) == nil &&
            workspace.activeBaseTab(in: .right) == main && workspace.pdfPreview(in: .right).pageCount == pages
        }
        try search()
        try keyboardToggle()
        try collapsed()
        if !baseline {
            let visible = (window.firstResponder as? NSView).map { !$0.isHiddenOrHasHiddenAncestor } ?? true
            try check(visible && window.firstResponder !== left && window.firstResponder !== right &&
                      workspace.search.currentEditor() == nil,
                      "Folding an all-PDF workspace sent keyboard focus to a hidden source or search field")
        }
        try check(try String(contentsOfFile: main, encoding: .utf8) == leftOriginal &&
                  String(contentsOfFile: child, encoding: .utf8) == rightOriginal,
                  "The sidebar operation wrote unsaved drafts to disk")
        try check(!window.isVisible && !NSApp.isActive, "Sidebar test activated the desktop")
        print("PASS sidebar collapse with both sources, only the left source, and a PDF-only workspace")
    }

    static func fileTreeKeyboardWorkflow(_ window: NSWindow, workspace: WorkspaceView, main: String, baseline: Bool) async throws {
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "Project tree missing")
        let original = try Data(contentsOf: URL(fileURLWithPath: main))
        let originalText = String(decoding: original, as: UTF8.self)
        try await until("The original source was not editable") {
            workspace.editor.documentPath == main && workspace.editor.text == originalText && workspace.editor.isEditable
        }
        let draft = "% 键盘导航草稿\n"
        workspace.editor.replaceText(draft + originalText)
        try check(workspace.editor.text == draft + originalText, "Could not seed an unsaved draft")
        workspace.changeMode(.files)
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func index(_ title: String) throws -> Int {
            try require(rows().firstIndex(where: { $0.title == title }), "Missing file tree row \(title)")
        }
        func selectedTitle() -> String? {
            let current = rows()
            return current.indices.contains(table.selectedRow) ? current[table.selectedRow].title : nil
        }
        func press(_ code: UInt16, _ character: Unicode.Scalar) throws -> Double {
            let text = String(character)
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, characters: text, charactersIgnoringModifiers: text,
                                                    isARepeat: false, keyCode: code), "Missing project keyboard event")
            let started = DispatchTime.now().uptimeNanoseconds
            window.sendEvent(event)
            workspace.layoutSubtreeIfNeeded()
            return Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        }
        func heap() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return statistics.size_in_use
        }
        try await until("Project files did not load the sections folder") { rows().contains { $0.title == "sections" } }
        try check(window.makeFirstResponder(table), "Could not give the project list keyboard focus")
        table.selectRowIndexes(IndexSet(integer: try index("sections")), byExtendingSelection: false)
        let beforeHeap = heap()
        let rightMS = try press(124, "\u{F703}")
        let expanded = rows().contains { $0.title == "introduction.tex" }
        try check(expanded != baseline && selectedTitle() == "sections", "Right changed neither the expected folder state nor focus")
        try await Task.sleep(for: .milliseconds(60))
        let rightHeap = heap() - beforeHeap
        let rightControls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        if baseline {
            workspace.onRow?(rows()[try index("sections")])
            table.selectRowIndexes(IndexSet(integer: try index("sections")), byExtendingSelection: false)
        }
        let downMS = try press(125, "\u{F701}")
        try check(selectedTitle() == "introduction.tex", "The native Down key did not select the first file")
        if baseline {
            try check(workspace.editor.documentPath == main, "Old project selection already opened the file")
        } else {
            try await until("Down moved the row but did not open its file") { workspace.editor.documentPath?.hasSuffix("/sections/introduction.tex") == true }
            _ = try press(125, "\u{F701}")
            try await until("The next Down did not open method.tex") { workspace.editor.documentPath?.hasSuffix("/sections/method.tex") == true }
            _ = try press(123, "\u{F702}")
            try check(selectedTitle() == "sections" && workspace.editor.documentPath?.hasSuffix("/sections/method.tex") == true,
                      "Left on the child did not select its parent folder or changed the document")
            _ = try press(124, "\u{F703}")
            try await until("Right on the expanded directory did not open the first child") {
                selectedTitle() == "introduction.tex" && workspace.editor.documentPath?.hasSuffix("/sections/introduction.tex") == true
            }
            _ = try press(123, "\u{F702}")
            _ = try press(123, "\u{F702}")
            try check(selectedTitle() == "sections" && !rows().contains { $0.title == "introduction.tex" },
                      "Left did not collapse the parent after returning to it")
        }
        print("FILE_TREE_KEYBOARD \(expanded) \(rightMS) \(downMS) \(rightHeap) \(rightControls)")
        workspace.onRow?(rows()[try index("main.tex · 主文件")])
        try await until("The original unsaved source draft did not return") { workspace.editor.text == draft + originalText }
        try check(try Data(contentsOf: URL(fileURLWithPath: main)) == original, "Keyboard navigation implicitly saved the source")
        try check(!window.isVisible && !NSApp.isActive, "Project tree probe activated the desktop")
    }

    static func dividerHistory(_ app: NSApplication, delegate: AppDelegate, window: NSWindow,
                               workspace: WorkspaceView, first: String, second: String) async throws {
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1260, height: 675))
        workspace.layoutSubtreeIfNeeded()
        let defaults = UserDefaults.standard
        func saved(_ path: String) -> [String: Any]? {
            defaults.dictionary(forKey: "projectViews")?[path] as? [String: Any]
        }
        func open(_ path: String) async throws {
            delegate.application(app, open: [URL(fileURLWithPath: path)])
            try await until("Project did not open: \(path)") { window.representedURL?.path == path }
            try await Task.sleep(for: .milliseconds(70))
        }
        try check(saved(second) == nil, "Second project already has history")
        let firstWidth = 333.0
        let secondWidth = 402.0
        let firstFraction = 0.61
        let secondFraction = 0.43
        workspace.restoreSidebar(visible: true, width: firstWidth)
        workspace.restoreBaseSplitLeftFraction(firstFraction)
        workspace.onWorkspaceGeometry?()
        try await until("First divider geometry did not save") {
            abs((saved(first)?["baseSplitLeftFraction"] as? Double ?? 0) - firstFraction) < 0.001
        }
        try await open(second)
        try check(abs(workspace.sidebarWidth() - firstWidth) < 0.01 &&
                  abs(workspace.baseSplitLeftFraction - firstFraction) < 0.001,
                  "Opening a project without history discarded the current divider layout")
        workspace.restoreSidebar(visible: true, width: secondWidth)
        workspace.restoreBaseSplitLeftFraction(secondFraction)
        workspace.onWorkspaceGeometry?()
        try await until("Second divider geometry did not save") {
            abs((saved(second)?["baseSplitLeftFraction"] as? Double ?? 0) - secondFraction) < 0.001
        }
        try await open(first)
        try check(abs(workspace.sidebarWidth() - firstWidth) < 0.01 &&
                  abs(workspace.baseSplitLeftFraction - firstFraction) < 0.001,
                  "First project did not restore its own saved divider layout")
        try await open(second)
        try check(abs(workspace.sidebarWidth() - secondWidth) < 0.01 &&
                  abs(workspace.baseSplitLeftFraction - secondFraction) < 0.001,
                  "Second project did not restore its own saved divider layout")
        print("PASS new projects inherit current dividers and saved projects restore their own widths")
    }

    static func fileOrderWorkflow(_ window: NSWindow, workspace: WorkspaceView, baseline: Bool) async throws {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func titles() -> [String] {
            rows().map { String(repeating: "  ", count: $0.indent) + $0.title }
        }
        workspace.changeMode(.files)
        try await until("Project file order did not load") { rows().contains { $0.title == "dir2" } }
        workspace.layoutSubtreeIfNeeded()
        let ordinary = titles()
        let expected = ["dir10", "dir2", "chapter10.tex", "chapter2.tex", "main.tex · 主文件",
                        "Λ-order.tex", "µ-order.tex", "\u{E000}-plane.tex", "𐐀-plane.tex"]
        if !baseline { try check(ordinary == expected, "Unexpected root project order: \(ordinary)") }
        let folder = try require(rows().first { $0.title == "dir2" && $0.group != nil }, "Missing dir2")
        workspace.onRow?(folder)
        let manuallyExpanded = titles()
        let search = try require(views(panel).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "搜索文件名…" },
                                 "Missing project file search")
        func filter(_ query: String) {
            search.stringValue = query
            workspace.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            workspace.layoutSubtreeIfNeeded()
        }
        filter("chapter")
        let numericSearch = titles()
        filter("order")
        let bmpSearch = titles()
        filter("plane")
        let planeSearch = titles()
        filter("")
        let cleared = titles()
        try check(cleared == manuallyExpanded, "Clearing the filter lost the prior directory expansion")
        if !baseline {
            try check(numericSearch == ["dir10", "  chapter10.tex", "dir2", "  chapter2.tex", "chapter10.tex", "chapter2.tex"],
                      "Directory or file order changed during the numeric basename search")
            try check(bmpSearch == ["Λ-order.tex", "µ-order.tex"], "The equality key was used to order the micro sign")
            try check(planeSearch == ["\u{E000}-plane.tex", "𐐀-plane.tex"], "A supplementary-plane file sorted ahead of BMP")
        }
        try check(!window.isVisible && NSApp.activationPolicy() == .prohibited &&
                  front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The native order probe changed the foreground")
        let evidence = ["ordinary": ordinary, "chapter": numericSearch, "order": bmpSearch, "plane": planeSearch, "cleared": cleared]
        print("FILE_ORDER " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys), as: UTF8.self))
    }

    static func filenameOrdinalWorkflow(_ window: NSWindow, workspace: WorkspaceView, mode: String, file: String) async throws {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func titles() -> [String] { rows().map(\.title) }
        func filter(_ query: String) throws {
            let search = try require(views(panel).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "搜索文件名…" },
                                     "Missing project file search")
            search.stringValue = query
            workspace.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            workspace.layoutSubtreeIfNeeded()
        }
        func visible(_ text: String) -> Bool {
            views(panel).compactMap { $0 as? NSTextField }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == text
            }
        }
        func heap() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.size_in_use)
        }
        func measure(_ action: () throws -> Void) async throws -> [String: Any] {
            let bytes = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            workspace.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(70))
            workspace.layoutSubtreeIfNeeded()
            let liveHeap = heap() - bytes
            let controls = views(panel).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            return ["milliseconds": elapsed, "netLiveHeap": liveHeap, "visibleControls": controls, "rows": rows().count]
        }
        var evidence: [String: Any]
        if mode == "measure" {
            let enter = try await measure { workspace.changeMode(.files) }
            try await until("Filename measure directory did not load") { titles().contains("names") }
            let folder = try require(rows().first { $0.title == "names" && $0.group != nil }, "Missing fixture directory")
            workspace.onRow?(folder)
            try check(rows().filter { $0.path != nil }.count == 1800, "Catalog must contain 1,800 actual file rows")
            workspace.onRow?(folder)
            let hit = try await measure { try filter("method") }
            try check(rows().count == 451, "The ASCII query did not find the 450 fixture files")
            let miss = try await measure { try filter("missing") }
            try check(rows().isEmpty && visible("没有匹配的文件"), "The no-matches state disappeared")
            let clear = try await measure { try filter("") }
            try check(titles() == ["names", "main.tex · 主文件"], "Clearing did not restore the collapsed directory")
            evidence = ["files": 1800, "enter": enter, "hit": hit, "miss": miss, "clear": clear]
        } else {
            workspace.changeMode(.files)
            try await until("Filename probe directory did not load") { titles().contains("names") }
            let checks: [(String, String?)] = [
                ("STRASSE", nil),
                ("STRAẞE ESSAY", nil),
                ("CAFÉ DRAFT", nil),
                ("CAFE", "Cafe\u{0301} draft.txt"),
                ("cafe\u{0301} draft", "Cafe\u{0301} draft.txt"),
                ("ID", "id plain.txt"),
                ("  ID PLAIN\u{3000}", "id plain.txt"),
                ("SCOPE", nil),
                ("Kelvin meter", nil),
                ("𐐀 notes", "𐐨 notes.txt"),
                ("Μ symbol", "µ symbol.txt"),
                ("\u{200B}", "\u{200B}Marker.txt"),
                ("\u{1C89} tangent", nil),
                ("\u{1C8A} tangent", "\u{1C8A} tangent.txt"),
            ]
            var actual: [[String: Any]] = []
            for (query, name) in checks {
                try filter(query)
                let result = titles()
                if mode == "check" {
                    let expected = name.map { ["names", $0] } ?? []
                    try check(result == expected, "File query \(query.debugDescription) produced \(result), expected \(expected)")
                    if let name {
                        try check(result[1].unicodeScalars.elementsEqual(name.unicodeScalars), "The actual filename scalar sequence changed")
                    }
                }
                actual.append(["query": query, "rows": result])
            }
            try filter("")
            let root = URL(fileURLWithPath: file).deletingLastPathComponent()
            try FileManager.default.removeItem(at: root.appendingPathComponent("names"))
            let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
            try check(remaining == ["main.tex"] && window.representedURL?.path == file,
                      "The empty-directory anchor must have a loaded main as the sole visible project file")
            try FileManager.default.removeItem(at: URL(fileURLWithPath: file))
            try await Task.sleep(for: .milliseconds(4150))
            try filter("")
            let emptyLabel = mode == "check" ? "目录为空" : "暂无条目"
            try await until("An empty unfiltered directory lost its message or its loaded project") {
                rows().isEmpty && visible(emptyLabel) && window.representedURL?.path == file
            }
            evidence = ["queries": actual, "emptyDirectoryLabel": emptyLabel, "loadedMainStillOpen": true]
        }
        try check(!window.isVisible && NSApp.activationPolicy() == .prohibited &&
                  front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The native directory probe changed the foreground")
        print("FILENAME_ORDINAL " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys), as: UTF8.self))
    }

    static func catalogueWorkflow(_ window: NSWindow, workspace: WorkspaceView, baseline: Bool, file: String,
                                  researchNote: Bool) async throws {
        let panel = try identified("TeXeed.SidebarPanel", in: workspace)
        let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "No native project table")
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func named(_ name: String) -> SidebarRow? { rows().first { $0.title == name } }
        func activateRow(_ name: String) throws {
            let row = try require(rows().firstIndex { $0.title == name }, "Missing file tree row \(name)")
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "Missing native directory Return key event")
            workspace.keyDown(with: event)
            workspace.layoutSubtreeIfNeeded()
        }
        func filter(_ query: String) throws {
            let search = try require(views(panel).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "搜索文件名…" }, "Missing project search")
            search.stringValue = query
            workspace.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            workspace.layoutSubtreeIfNeeded()
        }
        func heap() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.size_in_use)
        }
        func measure(_ action: () throws -> Void) async throws -> [String: Any] {
            let bytes = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            workspace.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(70))
            workspace.layoutSubtreeIfNeeded()
            let liveHeap = heap() - bytes
            let controls = views(panel).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            return ["layoutMilliseconds": elapsed, "netLiveHeap": liveHeap, "visibleControls": controls]
        }

        if researchNote {
            let root = URL(fileURLWithPath: file).deletingLastPathComponent()
            let method = root.appendingPathComponent("sections/method.tex").path
            let other = root.appendingPathComponent("other.tex").path
            func selectEntry(_ path: String) throws {
                let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                    $0.tabKey == path && !$0.isHiddenOrHasHiddenAncestor
                }, "Missing main-file preview tab \(path)")
                let action = try require(tab.action, "Main-file preview tab has no action")
                try check(NSApp.sendAction(action, to: tab.target, from: tab), "Main-file preview tab did not dispatch")
            }
            func fileNames() -> [String] { rows().map(\.title) }
            func selectedName() -> String? { rows().indices.contains(table.selectedRow) ? rows()[table.selectedRow].title : nil }
            func editorIsEditable() -> Bool {
                views(workspace.editor).contains { ($0 as? NSTextView)?.isEditable == true && !$0.isHiddenOrHasHiddenAncestor }
            }
            workspace.changeMode(.files)
            try await until("ResearchNote directory did not load") { named("sections") != nil }
            try activateRow("sections")
            try activateRow("method.tex")
            try await until("Method source did not open") { workspace.editor.documentPath == method && editorIsEditable() }
            workspace.editor.go(toLine: 7, column: 3)
            let original = fileNames()
            let originalSelection = selectedName()
            try check(originalSelection == "method.tex", "Opening the file did not select its project row")
            let folderQuery = try await measure { try filter("sections") }
            let folderResults = fileNames()
            let folderSelection = selectedName()
            let emptyMessage = views(panel).compactMap { $0 as? NSTextField }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == "没有匹配的文件"
            } != nil
            try check(folderResults == (baseline ? ["sections", "introduction.tex", "method.tex"] : []),
                      "Wrong rows for a directory-name query: \(folderResults)")
            try check(emptyMessage == !baseline, "Wrong no-matches state")
            let fileQuery = try await measure { try filter("method.tex") }
            let fileResults = fileNames()
            let fileSelection = selectedName()
            try check(fileResults == ["sections", "method.tex"] && named("method.tex")?.indent == 1
                      && named("sections")?.expanded == true, "Filename search did not preserve just the matching file and its parent")
            let clear = try await measure { try filter("") }
            let caret = workspace.editor.location
            let clearSelection = selectedName()
            try check(fileNames() == original && workspace.editor.documentPath == method
                      && caret.line == 7 && caret.column == 3, "Clearing changed expanded folders, the active source, or its caret")
            try filter(" METHOD.TEX ")
            try check(fileNames() == fileResults, "Filename search lost trimming or case insensitivity")
            var evidence: [String: Any] = ["folderRows": folderResults, "fileRows": fileResults, "clearedRows": original,
                                           "sourceCaret": [caret.line, caret.column], "emptyMessage": emptyMessage,
                                           "folderQuery": folderQuery, "fileQuery": fileQuery, "clear": clear,
                                           "treeSelection": [originalSelection, folderSelection, fileSelection, clearSelection]
                                               .map { $0.map { $0 as Any } ?? NSNull() }]
            if !baseline {
                try check(folderSelection == nil && fileSelection == nil && clearSelection == nil,
                          "The project tree reselected a file after its row was filtered away")
            }
            if ProcessInfo.processInfo.environment["TEXEED_WORKSPACE_PROBE_FILTER_PERFORMANCE"] != "1" {
                workspace.onOpenAsEntry?(other)
                try await until("Second main file did not finish opening") {
                    window.representedURL?.path == other && fileNames() == fileResults && editorIsEditable()
                }
                try selectEntry(file)
                try await until("Returning to ResearchNote lost the filter") {
                    window.representedURL?.path == file && fileNames() == fileResults
                }
                try selectEntry(other)
                try await until("Returning to the second main file lost the filter") {
                    window.representedURL?.path == other && fileNames() == fileResults
                }
                try filter("")
                let switched = fileNames()
                try check(switched.filter { $0.hasSuffix(" · 主文件") } == ["other.tex · 主文件"]
                          && named("sections")?.expanded == true && named("method.tex") != nil,
                          "Changing the main file lost the directory state or showed the wrong main file")
                evidence["secondMainRows"] = switched
            }
            print("FILE_FILTER " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys), as: UTF8.self))
            return
        }

        let outside = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("outside/outside-only.tex")
        let originalOutside = try Data(contentsOf: outside)
        let enter = try await measure { workspace.changeMode(.files) }
        try await until("Project catalogue did not include the sections folder") { named("sections") != nil }
        let initiallyExpanded = named("sections")?.expanded == true
        if initiallyExpanded { try activateRow("sections") }
        let expand = try await measure { try activateRow("sections") }
        try check(named("opened.tex") != nil && named("readonly.tex") != nil, "Loaded and read-only TeX rows were not catalogued")
        let visible = rows().map(\.title)
        let search = try await measure { try filter("opened") }
        try check(named("opened.tex") != nil && named("readonly.tex") == nil, "Exact filename search did not show the matching file")
        let clear = try await measure { try filter("") }
        let evidence: [String: Any] = ["visibleRows": visible, "initiallyExpanded": initiallyExpanded,
                                       "enter": enter, "expand": expand, "search": search, "clear": clear]
        print("CATALOGUE " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: .sortedKeys), as: UTF8.self))
        if baseline { return }
        for name in ["empty", "junction", "local-link"] {
            try check(named(name)?.group != nil && named(name)?.path == nil && named(name)?.expanded == false,
                      "\(name) is missing or has file-only commands")
            let beforeExpansion = rows().count
            try activateRow(name)
            try check(named(name)?.expanded == true && rows().count == beforeExpansion,
                      "Expanding \(name) catalogued descendants")
        }
        try check(!initiallyExpanded, "The directory should start collapsed like the Windows tree")
        try check(named("outside-only.tex") == nil && named("inside-only.tex") == nil, "A linked target leaked into the tree")
        try activateRow("inside")
        try check(rows().filter { $0.title == "inside-only.tex" }.count == 1, "Internal file must appear under its physical directory only")

        try activateRow("sections")
        try check(named("opened.tex") == nil, "The sections folder did not collapse")
        try filter("opened")
        try check(named("sections")?.expanded == true && named("opened.tex") != nil && named("empty") == nil,
                  "Filtering did not temporarily reveal only the matching file and its ancestor")
        try filter("outside-only")
        try check(rows().isEmpty, "Search discovered an external linked file")
        try filter("")
        try check(named("sections")?.expanded == false && named("opened.tex") == nil, "Clearing search lost the manual collapse")
        try activateRow("sections")
        try check(named("empty")?.expanded == true && named("junction")?.expanded == true, "Parent collapse lost its children's expansion")
        workspace.changeMode(.outline)
        workspace.changeMode(.files)
        try check(named("junction")?.expanded == true && named("inside-only.tex") != nil, "Switching sidebar modes lost tree expansion")
        workspace.onExpandGroups?(false)
        try check(named("sections")?.expanded == false, "Collapse All did not collapse the project tree")
        workspace.onExpandGroups?(true)
        try check(named("junction")?.expanded == true && named("outside-only.tex") == nil, "Expand All traversed or lost a link")
        let outsideAfter = try Data(contentsOf: outside)
        try check(outsideAfter == originalOutside, "The external fixture changed")
        print("PASS native empty and linked directories, terminal links, search and expansion restoration")
    }

    static func projectNameWorkflow(_ app: NSApplication, delegate: AppDelegate, window: NSWindow,
                                    path: String, mode: String) async throws {
        let main = URL(fileURLWithPath: path).standardizedFileURL
        let root = main.deletingLastPathComponent()
        let metadata = root.appendingPathComponent(".texeed/project.json")
        let folder = root.lastPathComponent
        let sourceBytes = try Data(contentsOf: main)
        func settings() async throws -> NSView {
            try trigger("排版", "设置…")
            try await until("Missing typesetting sheet") { window.attachedSheet?.contentView != nil }
            return try require(window.attachedSheet?.contentView, "No settings content")
        }
        func nameField(_ view: NSView) -> NSTextField? {
            views(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "项目名称" }
        }
        func finish(_ name: String, in view: NSView) async throws {
            try press(name, in: view)
            try await until("Naming sheet did not close on \(name)") { window.attachedSheet == nil }
        }
        func open(_ file: URL) async throws {
            delegate.application(app, open: [file])
            try await until("Project fixture did not load") { window.representedURL?.path == file.path }
        }
        func savedName() throws -> String? {
            let document = try JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: String]
            return document?["Name"]
        }
        func heapSize() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return statistics.size_in_use
        }
        let welcome = try await settings()
        try check(nameField(welcome) == nil, "Welcome showed project name")
        try await finish("取消", in: welcome)
        try await open(main)
        try check(window.title == folder + " — TeXeed", "Opening caption did not use default directory")
        let mallocBefore = heapSize()
        let started = DispatchTime.now().uptimeNanoseconds
        let first = try await settings()
        first.layoutSubtreeIfNeeded()
        let immediate = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        try await Task.sleep(for: .milliseconds(36))
        first.layoutSubtreeIfNeeded()
        let settled = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
        let visibleControls = views(first).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        let bytes = heapSize() - mallocBefore
        print("NAME_STAGE \(immediate) \(settled) \(bytes) \(visibleControls)")
        if mode == "before" || mode == "measure" {
            try check((nameField(first) != nil) == (mode == "measure"), "Unexpected availability of project naming")
            try await finish("取消", in: first)
            return
        }
        let initial = try require(nameField(first), "Missing project name")
        try check(initial.stringValue.isEmpty, "Default project name was not blank")
        try press("使用 \\title", in: first)
        try check(initial.stringValue == "A Small Research Note", "Saved title was not previewed")
        try await finish("取消", in: first)
        try check(!FileManager.default.fileExists(atPath: metadata.path), "Cancel wrote project metadata")
        let host = try require(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing project workspace")
        host.changeMode(.files)
        func sidebarShows(_ name: String) -> Bool {
            views(host).compactMap { $0 as? NSTextField }.contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == name
            }
        }
        let original = String(decoding: sourceBytes, as: UTF8.self)
        let editor = try require(views(host.editor).compactMap { $0 as? NSTextView }.first { $0.string == original }, "Missing original source")
        let old = (editor.string as NSString).range(of: "\\title{A Small Research Note}")
        try check(old.location != NSNotFound, "No title in the fixture")
        editor.insertText("\\title{密码协议与 \\textbf{LaTeX} 排版}", replacementRange: old)
        let draft = editor.string
        let fromTitle = try await settings()
        let sourceTitle = try require(nameField(fromTitle), "No project name after editing source")
        let useTitle = try require(views(fromTitle).compactMap { $0 as? NSButton }.first { $0.title == "使用 \\title" }, "No title action")
        try await until("The live TeX title did not become available") { useTitle.isEnabled }
        let sheet = try require(window.attachedSheet, "No sheet before type selection")
        try check(sheet.makeFirstResponder(sourceTitle), "The project name field could not take focus")
        sourceTitle.currentEditor()?.string = "未保存临时名称"
        useTitle.performClick(nil)
        try check(sourceTitle.stringValue == "密码协议与 LaTeX 排版" &&
                  (sourceTitle.currentEditor()?.string ?? sourceTitle.stringValue) == "密码协议与 LaTeX 排版",
                  "Using title did not replace the project name with the unsaved main source")
        try await finish("保存", in: fromTitle)
        let origin = try savedName()
        let unchanged = try Data(contentsOf: main)
        try check(origin == "密码协议与 LaTeX 排版" && window.title == "密码协议与 LaTeX 排版 — TeXeed" &&
                  sidebarShows("密码协议与 LaTeX 排版") && editor.string == draft && unchanged == sourceBytes,
                  "Using title lost data or changed the source file")
        let next = try await settings()
        let manual = try require(nameField(next), "Saved project title field did not reopen")
        try check(manual.stringValue == origin, "Saved project name was not restored")
        manual.stringValue = "  手工项目名  "
        try await finish("保存", in: next)
        let explicitName = try savedName()
        try check(explicitName == "手工项目名" && window.title == "手工项目名 — TeXeed" && sidebarShows("手工项目名"),
                  "Manual name did not take precedence")
        let alternate = root.appendingPathComponent("alternate.tex")
        try await open(alternate)
        try check(window.title == "手工项目名 — TeXeed", "Alternate entry lost the project name")
        let seedPDF = try require(seedProjectNamePDF, "Missing project export fixture")
        seedPDF(delegate, root.appendingPathComponent("alternate.pdf").path)
        try trigger("文件", "导出 PDF…")
        try check(projectNameExport == "手工项目名.pdf", "Alternate-entry export did not use the project display name")
        let clear = try await settings()
        let named = try require(nameField(clear), "Alternate entry lost the project field")
        try check(named.stringValue == "手工项目名", "Alternate entry did not use the name override")
        named.stringValue = ""
        try await finish("保存", in: clear)
        let resetName = try savedName()
        seedPDF(delegate, root.appendingPathComponent("alternate.pdf").path)
        try trigger("文件", "导出 PDF…")
        try check(resetName == "" && window.title == folder + " — TeXeed" && projectNameExport == folder + ".pdf",
                  "Reset did not restore directory name and PDF suggestion")
        try await open(main)
        let recovered = try require(views(host.editor).compactMap { $0 as? NSTextView }.first { $0.string == draft },
                                    "Changing entry lost the original unsaved TeX title")
        recovered.insertText(original, replacementRange: NSRange(location: 0, length: draft.utf16.count))
        let finalSource = try Data(contentsOf: main)
        try check(finalSource == sourceBytes, "Project naming wrote the TeX document")
        try await open(root.deletingLastPathComponent().appendingPathComponent("Standalone.md"))
        let markdown = try await settings()
        try check(nameField(markdown) == nil, "Standalone Markdown showed project naming")
        try await finish("取消", in: markdown)
        print("PASS real settings name, canceled metadata write, unsaved TeX title, manual override, alternate entry, export, reset and standalone Markdown")
    }

    static func layoutSettings(_ window: NSWindow) async throws {
        for menu in ["TeXeed", "排版"] {
            try trigger(menu, "设置…")
            try await until("\(menu) menu did not present 排版设置") {
                views(window.attachedSheet?.contentView).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "排版设置" }
            }
            let cancel = try require(views(window.attachedSheet?.contentView).compactMap { $0 as? NSButton }.first { $0.title == "取消" },
                                     "Layout settings missing cancel")
            cancel.performClick(nil)
            try await until("Layout settings did not close") { window.attachedSheet == nil }
        }
        print("PASS TeXeed and 排版 menus opened the layout settings and closed cleanly")
    }

    static func aiSettings(_ window: NSWindow, workspace: WorkspaceView?) async throws {
        try trigger("AI", "AI 设置")
        var view: AISettingsView?
        try await until("AI menu did not present a settings tab") {
            view = views(window.contentView).compactMap { $0 as? AISettingsView }.first { !$0.isHiddenOrHasHiddenAncestor }
            return view != nil
        }
        let settings = try require(view, "Settings view missing")
        try check(window.attachedSheet == nil, "AI settings presented a sheet")
        try await until("AI settings controls did not lay out inside their tab") {
            window.contentView?.layoutSubtreeIfNeeded()
            return views(settings).compactMap { $0 as? NSButton }.contains {
                $0.title == "新建连接向导" && $0.frame.width > 70 && !$0.visibleRect.isEmpty
            }
        }
        if let workspace {
            try check(settings.isDescendant(of: workspace), "AI settings is outside the project workspace")
            try check(views(workspace).contains { ($0 as? NSButton)?.title == "AI 设置" && !$0.isHiddenOrHasHiddenAncestor },
                      "No AI settings tab in the workspace tab strip")
            try check(workspace.aiPane.isHidden, "Settings did not replace the active contents")
        }
        try press("新建连接向导", in: settings)
        try press("Magpie", in: settings)
        let name = try require(try identified("TeXeed.AISettings.ConnectionName", in: settings) as? NSTextField,
                               "Settings form has no connection name")
        name.stringValue = "Probe connection"
        try press("保存", in: settings)
        try await until("Settings could not save an inactive connection") {
            views(settings).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Probe connection" }
                && views(settings).contains { $0.accessibilityLabel() == "激活「Probe connection」" }
        }
        try press("删除", in: settings)
        func deletionWindow() -> NSWindow? { window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.DeleteConnection" } }
        try await until("Connection deletion did not ask for confirmation") { deletionWindow() != nil }
        let cancelWindow = try require(deletionWindow(), "Deletion window disappeared")
        let cancelKey = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: cancelWindow.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "No native Return key")
        cancelWindow.sendEvent(cancelKey)
        try await until("Default Return did not cancel deletion") { deletionWindow() == nil }
        try check(views(settings).contains { $0.accessibilityLabel() == "激活「Probe connection」" }, "Default Return deleted the connection")
        try press("删除", in: settings)
        try await until("Connection deletion did not reopen") { deletionWindow() != nil }
        let confirm = try require(deletionWindow()?.contentView, "Deletion window has no content")
        try press("删除", in: confirm)
        try await until("Confirmed deletion did not clear the connection list") {
            deletionWindow() == nil && views(settings).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "尚未添加连接。" }
        }
        try trigger("文件", "关闭当前标签")
        try await until("Closing AI settings did not return to the document or home page") {
            settings.isHiddenOrHasHiddenAncestor
        }
        print("PASS AI settings opened as a tab; inactive connection saved, deletion confirmed, and close restored the workspace")
    }

    static func sourceMenus(_ window: NSWindow, workspace: WorkspaceView) throws {
        let editor = try require(views(workspace.editor).compactMap { $0 as? NSTextView }.first { $0.string.contains("documentclass") },
                                 "No loaded TeX source editor")
        let click = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: editor.convert(NSPoint(x: 30, y: 15), to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Cannot make right click")
        let menu = try require(editor.menu(for: click), "No source context menu")
        let labels = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        try check(labels == ["批注到当前会话", "撤销", "重做", "剪切", "复制", "粘贴", "全选", "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"],
                  "Source context menu differs from Windows: \(labels)")
        let tab = try require(views(workspace).compactMap { $0 as? NSButton }.first { $0.title == "main.tex" }, "Source tab missing")
        let tabMenu = try require(tab.menu, "Source tab context menu missing")
        try check(tabMenu.items.map(\.title) == ["全部关闭", "关闭其他标签", "关闭左侧标签", "关闭右侧标签"],
                  "Source tab context menu differs from Windows")
        try check(tabMenu.items.map(\.isEnabled) == [true, false, false, false], "Source tab close scopes disagree with a one-tab strip")
    }

    static func openHistory(_ window: NSWindow, workspace: WorkspaceView) async throws {
        let recent = try require(NSApp.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 历史")?.submenu,
                                 "Missing AI history submenu")
        try check(recent.item(withTitle: "暂无发送记录") != nil, "Unsent project populated the history's recent menu")
        let manage = try require(recent.item(withTitle: "管理 AI 会话历史"), "Missing management command")
        try check(NSApp.sendAction(try require(manage.action, "Missing history action"), to: manage.target, from: manage),
                  "History command did not dispatch")
        var history: AIHistoryView?
        try await until("Management command did not mount the actual history tab") {
            history = views(workspace).compactMap { $0 as? AIHistoryView }.first { !$0.isHiddenOrHasHiddenAncestor }
            return history != nil && workspace.activeBaseTab(in: .right) == "texeed://ai-history"
        }
        try check(window.attachedSheet == nil, "History opened a modal sheet")
        try trigger("文件", "关闭当前标签")
        try await until("History did not close as the active tab") { history?.isHiddenOrHasHiddenAncestor != false }
        print("PASS AI history submenu and management tab opened and closed through the real workspace")
    }

    static func renameWorkflow(_ window: NSWindow, workspace: WorkspaceView, main: String) async throws {
        let root = URL(fileURLWithPath: main).deletingLastPathComponent()
        let original = root.appendingPathComponent("sections/method.tex")
        let renamed = root.appendingPathComponent("sections/method-renamed.tex")
        let originalText = try String(contentsOf: original, encoding: .utf8)
        let marker = "% 未保存的重命名验证草稿\n"
        let buildMenu = NSApp.mainMenu?.item(withTitle: "排版")?.submenu
        buildMenu?.update()
        if buildMenu?.item(withTitle: "实时预览")?.state == .on {
            try trigger("排版", "实时预览")
        }
        var read = BridgeRequest("aiNotebook")
        read.root = root.path
        let notebook: AINotebook = try await Bridge.required(read)
        var quote = BridgeRequest("aiAnnotationAdd")
        quote.root = root.path
        quote.conversationId = notebook.activeConversationId
        quote.annotation = .init(kind: "source", sources: [.init(file: "sections/method.tex", startLine: 1, endLine: 1,
                                    offset: 0, text: String(originalText.prefix(12)), revision: String(repeating: "A", count: 64))])
        let _: AINotebook = try await Bridge.required(quote)

        workspace.onPriority?(original.path, true)
        let favorite = try require(views(workspace).compactMap { $0 as? NSButton }.first { $0.title == "method.tex" && $0.menu?.item(withTitle: "重命名") != nil },
                                   "Prioritized path has no rename menu")
        favorite.performClick(nil)
        try await until("Renamed file fixture did not open in the editor") { workspace.editor.text == originalText }
        let editor = try require(views(workspace.editor).compactMap { $0 as? NSTextView }.first { $0.string == originalText }, "Source session missing")
        editor.insertText(marker, replacementRange: NSRange(location: 0, length: 0))
        try await until("Project did not become idle for rename") { workspace.canRenameFile?() == true }
        let menu = try require(favorite.menu, "Missing favorite file menu")
        workspace.menuNeedsUpdate(menu)
        let item = try require(menu.item(withTitle: "重命名"), "Rename command missing")
        try check(item.isEnabled, "Rename command unavailable for an idle project")
        try check(NSApp.sendAction(try require(item.action, "Rename command has no action"), to: item.target, from: item), "Rename command did not dispatch")
        let incumbent = root.appendingPathComponent("sections/introduction.tex")
        let incumbentBytes = try Data(contentsOf: incumbent)
        try await enterRename(incumbent.lastPathComponent, in: window)
        let sheet = try require(window.attachedSheet, "Conflicting name closed the rename sheet")
        try await until("Conflicting name did not produce the inline Windows message") {
            views(sheet.contentView).compactMap { $0 as? NSTextField }.contains {
                $0.accessibilityIdentifier() == "TeXeed.RenameError" && $0.stringValue == "同名文件或文件夹已存在。"
            }
        }
        let unchanged = try Data(contentsOf: incumbent) == incumbentBytes
        let collisionInput = views(sheet.contentView).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "文件名" }
        try check(window.attachedSheet === sheet && unchanged && collisionInput?.stringValue == incumbent.lastPathComponent
                  && workspace.editor.text == marker + originalText, "Collision changed file bytes or discarded the edit state")
        try await enterRename(renamed.lastPathComponent, in: window)
        try await until("Native rename did not move the file and retarget the open tab") {
            FileManager.default.fileExists(atPath: renamed.path) && !FileManager.default.fileExists(atPath: original.path)
                && views(workspace).compactMap { $0 as? NSButton }.contains { $0.title.contains(renamed.lastPathComponent) }
        }
        try check(workspace.editor.text == marker + originalText && views(workspace.editor).contains { $0 === editor },
                  "Rename lost the active source session or unpublished draft")
        let renamedBytes = try String(contentsOf: renamed, encoding: .utf8)
        try check(renamedBytes == originalText, "Rename implicitly saved the source draft")
        let preferences = ExplorerPreferences(root: root)
        try check(preferences.loadPriority() == [renamed.path], "Priority preference did not follow file rename")
        let after: AINotebook = try await Bridge.required(read)
        let sources = after.conversations.first { $0.id == notebook.activeConversationId }?.references.flatMap(\.sources) ?? []
        try check(sources.contains { $0.file == "sections/method-renamed.tex" }, "Saved AI source quote did not follow rename")

        let renamedMain = root.appendingPathComponent("renamed-main.tex")
        try await until("Project did not become idle for active-entry rename") { workspace.canRenameFile?() == true }
        workspace.onRenameFile?(main)
        try await enterRename(renamedMain.lastPathComponent, in: window)
        try await until("Active main entry did not follow rename") { window.representedURL?.path == renamedMain.path }
        try check(workspace.editor.text == marker + originalText, "Renaming the main entry lost an unrelated open draft")
        print("PASS native rename: inline collision correction and successful move, current and child entries, file bytes, live draft/editor, priority and AI reference")
    }

    static func enterRename(_ name: String, in window: NSWindow) async throws {
        try await until("Rename naming sheet did not open") { window.attachedSheet?.contentView != nil }
        let content = try require(window.attachedSheet?.contentView, "Rename naming sheet missing content")
        let input = try require(views(content).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "文件名" },
                                "Rename naming sheet missing field")
        input.stringValue = name
        try press("确定", in: content)
    }

    static func press(_ title: String, in view: NSView) throws {
        try require(views(view).compactMap { $0 as? NSButton }.first { $0.title == title }, "Missing button \(title)").performClick(nil)
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: 1), "Cannot create \(type) event")
    }

    static func trigger(_ menu: String, _ title: String) throws {
        let item = try require(NSApp.mainMenu?.item(withTitle: menu)?.submenu?.item(withTitle: title), "Missing menu \(menu) / \(title)")
        let action = try require(item.action, "\(title) has no action")
        try check(NSApp.sendAction(action, to: item.target, from: item), "\(title) did not dispatch")
    }

    static func outlineCell(in panel: NSView) throws -> NSView {
        let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "Sidebar has no list")
        if table.numberOfRows < 2 { throw Failure("Sidebar outline has not been populated") }
        return try require(table.view(atColumn: 0, row: 1, makeIfNecessary: true), "Sidebar row not attached")
    }

    static func sidebarGeometry(panel: NSView, cell: NSView, label: NSTextField) -> String {
        let table = views(panel).compactMap { $0 as? NSTableView }.first
        let split = panel.superview as? NSSplitView
        let panes = split?.arrangedSubviews.map(\.frame.width) ?? []
        let divider = "\(split?.minPossiblePositionOfDivider(at: 0) ?? -1)...\(split?.maxPossiblePositionOfDivider(at: 0) ?? -1)"
        return "panes=\(panes), divider=\(divider), panel=\(panel.frame.width), clip=\(table?.enclosingScrollView?.contentSize.width ?? 0), table=\(table?.frame.width ?? 0), column=\(table?.tableColumns.first?.width ?? 0), cell=\(cell.frame.width), label=\(label.frame.width)"
    }

    static func identified(_ id: String, in root: NSView) throws -> NSView {
        try require(views(root).first { $0.accessibilityIdentifier() == id }, "Could not find \(id)")
    }

    static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<350 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message)
    }
}
