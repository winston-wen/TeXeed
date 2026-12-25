import AppKit
import Darwin

@MainActor private final class SearchProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func center() {}
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum ProjectSearchProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(app); print("PASS native project search"); exit(0) }
            catch { fputs("FAIL \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws {
        UserDefaults.standard.set(false, forKey: "live")
        let main = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let secondProject = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let project = main.deletingLastPathComponent()
        let unlisted = project.appendingPathComponent("extras/unlisted.tex")
        let other = project.appendingPathComponent("other.tex")
        let original = try Data(contentsOf: main)
        let window = SearchProbeWindow(contentRect: NSRect(x: -2500, y: 55, width: 1040, height: 675),
                                       styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        try await until("The native project did not open") { matches(window.representedURL, main) }
        let workspace = try need(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing sidebar")
        let table = try need(views(sidebar).compactMap { $0 as? NSTableView }.first, "Missing sidebar result table")
        let railButton = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.search" } as? NSButton,
                                  "Missing search rail control")
        let field = workspace.search

        func setQuery(_ value: String) throws {
            window.makeFirstResponder(field)
            let editor = try need(field.currentEditor() as? NSTextView, "The search field did not focus")
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        func labels(_ row: Int) -> [String] {
            views(table.view(atColumn: 0, row: row, makeIfNecessary: true)).compactMap { ($0 as? NSTextField)?.stringValue }
        }
        func source() throws -> NSTextView {
            try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor }, "Missing source editor")
        }
        func clickResult(_ row: Int) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let box = table.rect(ofRow: row)
            let local = NSPoint(x: box.midX, y: box.midY)
            try check(table.row(at: local) == row && table.visibleRect.contains(local), "Result row is not visible at its click point")
            let point = table.convert(local, to: nil)
            for type: NSEvent.EventType in [.leftMouseUp, .leftMouseDown] {
                let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                                     "Could not create a native sidebar click")
                // NSTableView tracks mouse-up in its own AppKit event loop.
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else { table.mouseDown(with: event) }
            }
        }

        railButton.performClick(nil)
        try check(workspace.mode == .search && window.firstResponder === field.currentEditor(), "Search rail did not focus its field")
        let measure = ProcessInfo.processInfo.environment["TEXEED_MEASURE_PROJECT_SEARCH"] == "1"
        func heap() -> Int {
            var metrics = malloc_statistics_t()
            malloc_zone_statistics(nil, &metrics)
            return Int(metrics.size_in_use)
        }
        let startHeap = measure ? heap() : 0
        let start = DispatchTime.now().uptimeNanoseconds
        try setQuery("cat")
        let sync = DispatchTime.now().uptimeNanoseconds
        if measure {
            for _ in 0..<500 {
                if table.numberOfRows == 2 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            try check(table.numberOfRows == 2, "Expected two measured results")
            window.contentView?.layoutSubtreeIfNeeded()
            let settled = DispatchTime.now().uptimeNanoseconds
            let nativeControls = views(sidebar).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let row: [String: Any] = ["syncMs": Double(sync - start) / 1e6, "settledMs": Double(settled - start) / 1e6,
                                      "heapBytes": heap() - startHeap, "visibleControls": nativeControls, "matches": table.numberOfRows]
            print(String(decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys), as: UTF8.self))
            return
        }
        try await until("Case-insensitive literal search did not find two source lines") { table.numberOfRows == 2 }
        try check(labels(0) == ["% cat Cat scatter cat CAT", "main.tex:4"], "Missing original line and basename:line")
        window.contentView?.layoutSubtreeIfNeeded()
        let firstCell = try need(table.view(atColumn: 0, row: 0, makeIfNecessary: true), "Missing first native row")
        try check(firstCell.toolTip == "main.tex", "Missing relative path tooltip")
        func sidebarRect(_ view: NSView) -> NSRect {
            let rect = view.convert(view.bounds, to: sidebar)
            return NSRect(x: rect.minX, y: sidebar.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let inputBounds = sidebarRect(field)
        let resultBounds = sidebarRect(firstCell)
        print("Search field \(inputBounds), first result \(resultBounds)")
        try check(abs(inputBounds.minX - 14) < 1 && abs(inputBounds.minY - 46) < 1
                  && abs(inputBounds.width - 224) < 1 && abs(inputBounds.height - 30.25) < 1,
                  "Search field geometry differed from the original")
        try check(abs(resultBounds.minX - 1) < 1 && abs(resultBounds.minY - 85.25) < 1
                  && abs(resultBounds.width - 250) < 1 && abs(resultBounds.height - 51.92) < 1,
                  "Search result row geometry differed from the original")
        try setQuery("scatter ")
        try await until("The literal query ending in one space did not match both sources") { table.numberOfRows == 2 }
        workspace.changeMode(.labels)
        try check(workspace.filterText == "scatter ", "Labels did not receive the original search text")
        workspace.changeMode(.search)
        try check(workspace.filterText == "scatter ", "Returning from labels changed the shared query")
        try setQuery("scatter  ")
        try await until("Two literal spaces did not eliminate the result") { table.numberOfRows == 0 }
        try await Task.sleep(for: .milliseconds(375))
        try check(table.numberOfRows == 0, "Query was trimmed before matching")

        try setQuery("cat")
        try await until("The two source lines did not return") { table.numberOfRows == 2 }
        try clickResult(0)
        try check(workspace.editor.location.line == 4 && workspace.editor.location.column == 1,
                  "A nearby result did not navigate to line 4")
        try check(try source().enclosingScrollView?.contentView.documentVisibleRect.minY == 0,
                  "The in-view result scrolled the source unexpectedly")
        try clickResult(1)
        try await until("One result click did not navigate to the other document") {
            workspace.editor.documentPath == other.path && table.selectedRow == -1
        }
        let otherEditor = try source()
        try check(workspace.editor.location.line == 1 && workspace.editor.location.column == 1 && otherEditor.selectedRange().length == 0,
                  "A result did not position a caret at the start of the matching line")
        try check(window.firstResponder === otherEditor, "Result navigation did not return focus to source")

        try setQuery("cap-sentinel")
        try await Task.sleep(for: .milliseconds(375))
        try check(table.numberOfRows == 0, "Unopened unlisted file appeared in results")
        workspace.onRow?(SidebarRow(title: unlisted.lastPathComponent, path: unlisted.path))
        try await until("Opening an unlisted text file did not update the active search") {
            workspace.editor.documentPath == unlisted.path && table.numberOfRows == 550
        }
        let filesMenu = try need(app.mainMenu?.item(withTitle: "文件")?.submenu, "Missing File menu")
        filesMenu.update()
        let close = try need(filesMenu.item(withTitle: "关闭当前标签"), "Missing source close command")
        let closeAction = try need(close.action, "Missing close action")
        try check(app.sendAction(closeAction, to: close.target, from: close), "Failed to close the unlisted source tab")
        try await until("The unlisted tab did not close") { workspace.editor.documentPath != unlisted.path }
        try setQuery("keyword-near-eof")
        try await until("Previously loaded file stopped being searchable after closing its tab") {
            table.numberOfRows == 1 && labels(0).contains("unlisted.tex:552")
        }
        try check(table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.toolTip == "extras/unlisted.tex", "Nested result lost its relative-path tooltip")
        let sourceViewport = try need(try source().enclosingScrollView?.contentView.bounds.height, "Missing source viewport height")
        let windowSize = try need(window.contentView?.bounds.size, "Missing workspace dimensions")
        window.setContentSize(NSSize(width: windowSize.width, height: windowSize.height + 551 - sourceViewport))
        window.contentView?.layoutSubtreeIfNeeded()
        try clickResult(0)
        try await until("The nested source result did not reach line 552") {
            workspace.editor.documentPath == unlisted.path && workspace.editor.location.line == 552
        }
        let distantEditor = try source()
        let selected = distantEditor.selectedRange()
        let visible = try need(distantEditor.enclosingScrollView?.contentView.documentVisibleRect, "Missing source viewport")
        let layout = try need(distantEditor.layoutManager, "Missing source layout manager")
        let glyph = layout.glyphIndexForCharacter(at: selected.location)
        let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let centerError = row.midY + distantEditor.textContainerOrigin.y - visible.midY
        let sourceOffset = visible.minY - distantEditor.textContainerOrigin.y
        print("Distant result viewport \(visible.height), source-relative offset \(sourceOffset), selection \(selected), line center difference \(centerError)")
        try check(selected == NSRange(location: 10475, length: 0) && abs(centerError) < 1
                  && abs(visible.height - 551) < 1 && abs(sourceOffset - 10065.125) < 1,
                  "The distant native result did not place a collapsed caret in the center of the source viewport")

        workspace.onRow?(SidebarRow(title: main.lastPathComponent, path: main.path))
        try await until("The main source was not reactivated") { workspace.editor.documentPath == main.path }
        try setQuery("draft-needle")
        let mainEditor = try source()
        window.makeFirstResponder(mainEditor)
        mainEditor.insertText("% draft-needle\n", replacementRange: NSRange(location: 0, length: 0))
        try await until("Editing source did not refresh project search without changing its query") {
            table.numberOfRows == 1 && labels(0).contains("% draft-needle")
        }
        mainEditor.undoManager?.undo()
        try await until("Undo did not remove the unsaved draft match") { table.numberOfRows == 0 }
        let saved = try Data(contentsOf: main)
        try check(original == saved, "Search or its navigation saved an unsaved draft")

        try setQuery("cap-sentinel")
        delegate.application(app, open: [secondProject])
        try await until("The second project did not open") { matches(window.representedURL, secondProject) }
        if workspace.mode != .search { railButton.performClick(nil) }
        try setQuery("other-project-needle")
        try await until("Only the current project should contribute results after a project switch") {
            table.numberOfRows == 1 && labels(0).contains("% other-project-needle")
        }
        try await Task.sleep(for: .milliseconds(350))
        try check(table.numberOfRows == 1 && labels(0).contains("% other-project-needle"), "A deferred request overwrote the current project results")
    }

    static func matches(_ actual: URL?, _ desired: URL) -> Bool {
        actual?.resolvingSymlinksInPath() == desired.resolvingSymlinksInPath()
    }

    static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<180 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(message)
    }

    static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
}
