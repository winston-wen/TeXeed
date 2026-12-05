import AppKit

@MainActor private final class DockDrag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSource: Any?
    let draggingSequenceNumber = 1
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggedImage: NSImage? = nil
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(source: PDFDockTab, point: NSPoint) {
        draggingDestinationWindow = source.window
        draggingLocation = point
        draggingSource = source
        super.init()
        draggingPasteboard.setString(source.tabKey, forType: AdditionalPDFDocks.dragType)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@main @MainActor
private struct DockProbe {
    struct PersistedFixture: Codable {
        let layout: AdditionalPDFDocks.Layout
        let sourceGroup: WorkspaceTabGroup
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let window = try need(app.windows.first { $0.title == "TeXeed" }, "The app did not open its window")
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let files = ["article-alpha", "article-beta", "article-gamma"].map { project.appendingPathComponent("\($0).tex").path }
        let a = files[0], b = files[1], c = files[2]
        delegate.application(app, open: [URL(fileURLWithPath: a)])
        try await until("Opening the first file") { window.representedURL?.path == a }
        log("PASS isolated workspace opened")
        let workspace = try need(walk(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Workspace missing")
        window.setContentSize(NSSize(width: 1500, height: 960))
        let docks = workspace.additionalDocks
        if CommandLine.arguments.contains("--reopen") {
            let fixture = try JSONDecoder().decode(PersistedFixture.self, from: Data(contentsOf: project.appendingPathComponent("dock-state.json")))
            try await until("Reopening independent PDFs with both reading positions") {
                docks.layoutState == fixture.layout
                    && docks.preview(for: b)?.currentPageNumber == 2 && docks.preview(for: c)?.currentPageNumber == 3
                    && abs((docks.preview(for: b)?.readingState()?.zoom ?? 0) - 1.17) < 0.03
                    && abs((docks.preview(for: c)?.readingState()?.zoom ?? 0) - 1.28) < 0.03
            }
            try check(workspace.baseTabLayout.group(owning: WorkspaceView.sourceTabKey(c)) == fixture.sourceGroup,
                      "Reopening lost the source's base group")
            log("PASS fresh process restored outer layout/divider, independently selected PDF pages and scale, and source group")
            try Data().write(to: project.appendingPathComponent("reopened"))
            return
        }
        for (index, path) in files.enumerated() {
            if path != a { workspace.onOpenAsEntry?(path) }
            try await until("Opening \(path)") { (try? header(path, workspace)) != nil && window.representedURL?.path == path }
            try click(header(path, workspace))
            workspace.onBuild?()
            try await until("Compiling a fresh \(index + 1)-page PDF") { workspace.preview.pageCount == index + 1 }
            log("Compiled \(index + 1)-page \(URL(fileURLWithPath: path).lastPathComponent)")
        }
        try trigger("AI", "AI 设置")
        try await until("Opening AI Settings as a real preview tab") {
            walk(workspace).compactMap { $0 as? PDFDockTab }.contains { $0.title == "AI 设置" }
        }
        log("PASS three independent TeX builds created 1-, 2- and 3-page PDF previews and AI Settings opened in the tab strip")

        workspace.layoutSubtreeIfNeeded()
        let roomyTop = CGPoint(x: docks.bounds.midX, y: docks.bounds.maxY - 51)
        let belowTop = CGPoint(x: roomyTop.x, y: docks.bounds.maxY - 53)
        let leftCorner = CGPoint(x: 10, y: docks.bounds.maxY - 31)
        let topCorner = CGPoint(x: 32, y: docks.bounds.maxY - 9)
        try check(docks.destination(for: c, at: docks.convert(roomyTop, to: nil))?.destination == .edge(.top)
                  && docks.destination(for: c, at: docks.convert(belowTop, to: nil))?.destination != .edge(.top)
                  && docks.destination(for: c, at: docks.convert(leftCorner, to: nil))?.destination == .edge(.left)
                  && docks.destination(for: c, at: docks.convert(topCorner, to: nil))?.destination == .edge(.top),
                  "Workspace perimeter does not use the 52-point nearest-edge rule")
        try drop(c, at: docks.convert(roomyTop, to: nil), into: workspace)
        try check(docks.preview(for: c)?.pageCount == 3, "Top edge split failed to mount its own PDF")
        let topReturn = try need(workspace.preview.superview, "Missing base pane after top split")
        try drop(c, at: topReturn.convert(NSPoint(x: topReturn.bounds.midX, y: topReturn.bounds.midY), to: nil), into: workspace)
        try check(docks.paths.isEmpty, "Returning the only tab from the top left an empty pane")
        try drop(b, at: edge(docks, x: 0.7, y: 0.005), into: workspace)
        try await until("B creates an independent bottom group") { docks.preview(for: b)?.pageCount == 2 }
        let firstID = try need(docks.layoutState?.group(containing: b)?.id, "No group for B")
        let bPreview = try need(docks.preview(for: b), "No native 2-page view")
        let bChip = try need(try header(b, workspace).superview, "Missing B tab container")
        try drop(a, at: bChip.convert(NSPoint(x: bChip.bounds.midX - 1, y: bChip.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, b], active: a, in: docks)
        try await until("A appears and B background PDF is hidden") {
            docks.preview(for: a)?.pageCount == 1 && docks.preview(for: a)?.superview != nil && bPreview.superview == nil
        }
        let pane = try need(docks.preview(for: a)?.superview, "No drop pane for A")
        workspace.layoutSubtreeIfNeeded()
        try drop(c, at: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, b, c], active: c, in: docks)
        try await until("C body drop displays just its 3-page PDF") {
            docks.preview(for: c)?.pageCount == 3 && docks.preview(for: c)?.superview != nil && docks.preview(for: a)?.superview == nil
        }
        let cChip = try need(try header(c, workspace).superview, "Missing C tab container")
        let cTabRight = cChip.convert(NSPoint(x: cChip.bounds.midX + 1, y: cChip.bounds.midY), to: nil)
        try drop(b, at: cTabRight, into: workspace)
        try assertGroup(firstID, tabs: [a, c, b], active: b, in: docks)
        try check(docks.preview(for: b) === bPreview && bPreview.superview != nil, "Reorder lost the existing PDF view")
        log("PASS tab midpoint insertion, page-body append, same-group reorder, independent active page and hidden background PDF")

        workspace.layoutSubtreeIfNeeded()
        let oldLayout = docks.layoutState
        let away = DockDrag(source: try header(b, workspace), point: docks.convert(NSPoint(x: -10, y: 20), to: nil))
        try check(docks.draggingUpdated(away).isEmpty && !docks.performDragOperation(away) && oldLayout == docks.layoutState,
                  "Dropping beyond the workspace changed the layout")
        try drop(b, at: edge(docks, x: 0.005, y: 0.35), into: workspace)
        let secondID = try need(docks.layoutState?.group(containing: b)?.id, "No outer left group for B")
        try check(secondID != firstID && docks.preview(for: b) === bPreview, "Global left edge failed to split outside the existing bottom group")
        try assertGroup(firstID, tabs: [a, c], active: c, in: docks)
        workspace.layoutSubtreeIfNeeded()
        let restored = try need(docks.preview(for: c)?.superview, "Original group vanished")
        try drop(b, at: restored.convert(NSPoint(x: restored.bounds.midX, y: restored.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, c, b], active: b, in: docks)
        try check(docks.layoutState?.group(id: secondID) == nil, "Moving the last tab out left an empty grid")
        log("PASS global edge split, outside cancellation, return to existing pane and pruning the empty grid")

        for path in [a, b, c] {
            workspace.layoutSubtreeIfNeeded()
            let target = workspace.preview.superview!
            try drop(path, at: target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil), into: workspace)
        }
        try check(docks.paths.isEmpty && workspace.preview.pageCount == 3,
                  "Returning all PDFs to the primary pane did not close the last dock and activate C")
        try check(workspace.primaryPreviewOrder.suffix(3) == [a, b, c], "Primary body drop did not append in order")
        log("PASS return to the primary group, activation, PDF state and removal of the last grid")

        let sourceA = WorkspaceView.sourceTabKey(a)
        let sourceC = WorkspaceView.sourceTabKey(c)
        try click(header(sourceC, workspace))
        let oldEditor = workspace.sourceEditor(in: .left)
        let input = try need(walk(oldEditor).compactMap { $0 as? NSTextView }.first { $0.isEditable && $0.string.contains("article-gamma") },
                             "Source C has no live editor")
        let draft = "% Side-by-side draft\n"
        input.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        let rightTarget = try need(workspace.preview.superview, "Missing right group")
        try drop(sourceC, at: rightTarget.convert(NSPoint(x: rightTarget.bounds.midX, y: rightTarget.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .right) == sourceC && workspace.sourceEditor(in: .right).text.hasPrefix(draft),
                  "Cross-type drop lost the source document or its unsaved draft")
        try click(header(sourceA, workspace))
        try check(workspace.sourceEditor(in: .left).documentPath == a && workspace.sourceEditor(in: .right).documentPath == c,
                  "The two groups do not retain independently selected source documents")
        let leftTarget = try need(workspace.sourceEditor(in: .left).superview, "Missing left source group")
        try drop("texeed://ai-settings", at: leftTarget.convert(NSPoint(x: leftTarget.bounds.midX, y: leftTarget.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .left) == "texeed://ai-settings" && workspace.activeBaseTab(in: .right) == sourceC,
                  "AI Settings did not move to the left group independently of the active right source")
        let rightSource = workspace.sourceEditor(in: .right)
        try drop("texeed://ai-settings", at: rightSource.convert(NSPoint(x: rightSource.bounds.midX, y: rightSource.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .right) == "texeed://ai-settings", "AI Settings did not return to the right group")
        try click(header(sourceC, workspace))
        try check(workspace.sourceEditor(in: .right).text.hasPrefix(draft), "Returning to the source tab did not preserve its draft")
        log("PASS source-to-right drop preserves its draft and side-local editor; AI Settings moves in both directions")

        try trigger("AI", "AI 对话")
        try await until("Opening a conversation with a relations button") {
            workspace.activeBaseTab(in: .right) == "texeed://ai" && walk(workspace.aiPane)
                .compactMap { $0 as? NSButton }.contains { $0.toolTip == "会话关系" && $0.isEnabled }
        }
        let relationButton = try need(walk(workspace.aiPane).compactMap { $0 as? NSButton }.first { $0.toolTip == "会话关系" },
                                      "No conversation relations button")
        try click(relationButton)
        try await until("Opening the real relationship tab") {
            workspace.activeBaseTab(in: .right)?.hasPrefix("texeed://ai-relationships/") == true
        }
        let relationship = try need(workspace.activeBaseTab(in: .right), "No saved relationship tab key")
        for key in ["texeed://ai", relationship] {
            try drop(key, at: leftTarget.convert(NSPoint(x: leftTarget.bounds.midX, y: leftTarget.bounds.midY), to: nil), into: workspace)
            try check(workspace.activeBaseTab(in: .left) == key, "Moving \(key) left did not activate its frame")
            try drop(key, at: rightTarget.convert(NSPoint(x: rightTarget.bounds.midX, y: rightTarget.bounds.midY), to: nil), into: workspace)
            try check(workspace.activeBaseTab(in: .right) == key, "Moving \(key) right did not activate its frame")
        }
        log("PASS AI conversation and relationship tabs move and activate in both base groups")

        try drop(b, at: edge(docks, x: 0.7, y: 0.005), into: workspace)
        try drop(c, at: edge(docks, x: 0.995, y: 0.55), into: workspace)
        let secondPreview = try need(docks.preview(for: b), "Missing bottom PDF")
        let thirdPreview = try need(docks.preview(for: c), "Missing right PDF")
        try await until("Two independent PDFs remained present after nested splits") { secondPreview.pageCount == 2 && thirdPreview.pageCount == 3 }
        let extra = try need(secondPreview.superview, "The bottom PDF did not mount")
        let rejected = DockDrag(source: try header(sourceC, workspace),
                                point: extra.convert(NSPoint(x: extra.bounds.midX, y: extra.bounds.midY), to: nil))
        try check(docks.draggingEntered(rejected).isEmpty && !docks.performDragOperation(rejected), "An extra PDF group accepted a source")
        try click(header(b, workspace))
        secondPreview.restoreReadingState(.init(page: 2, zoom: 1.17, fitWidth: false, x: nil, y: nil))
        thirdPreview.restoreReadingState(.init(page: 3, zoom: 1.28, fitWidth: false, x: nil, y: nil))
        let outer = try need(docks.subviews.compactMap { $0 as? NSSplitView }.first, "No outer divider")
        let extent = outer.isVertical ? outer.bounds.width : outer.bounds.height
        outer.setPosition(extent * 0.64, ofDividerAt: 0)
        try await until("Moving the outer divider did not update persisted geometry") { abs((docks.layoutState?.outerRatio ?? 0) - 0.64) < 0.03 }
        let saved = try need(docks.layoutState, "No layout to reopen")
        let fixture = PersistedFixture(layout: saved, sourceGroup: .right)
        try JSONEncoder().encode(fixture).write(to: project.appendingPathComponent("dock-state.json"))
        try await Task.sleep(for: .milliseconds(500))
        UserDefaults.standard.synchronize()
        try Data().write(to: project.appendingPathComponent("verified"))
    }

    private static func header(_ path: String, _ workspace: WorkspaceView) throws -> PDFDockTab {
        try need(walk(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == path }, "No native tab for \(path)")
    }

    private static func edge(_ docks: AdditionalPDFDocks, x: Double, y: Double) -> CGPoint {
        docks.convert(CGPoint(x: docks.bounds.width * x, y: docks.bounds.height * y), to: nil)
    }

    private static func drop(_ path: String, at location: CGPoint, into workspace: WorkspaceView) throws {
        let source = try header(path, workspace)
        let event = DockDrag(source: source, point: location)
        let docks = workspace.additionalDocks
        log("Drop \(source.title) at \(location) → \(String(describing: docks.destination(for: path, at: location)?.destination))")
        try check(docks.draggingEntered(event) == .move, "Drag destination rejected \(path) at \(location)")
        try check(docks.performDragOperation(event), "Drop did not move \(path)")
        workspace.layoutSubtreeIfNeeded()
    }

    private static func assertGroup(_ id: String, tabs: [String], active: String, in docks: AdditionalPDFDocks) throws {
        let group = try need(docks.layoutState?.group(id: id), "No group \(id)")
        try check(group.tabs == tabs && group.active == active, "Unexpected group order/selection \(group.tabs), active \(group.active)")
    }

    private static func click(_ tab: NSButton) throws {
        let action = try need(tab.action, "The tab has no action")
        try check(NSApp.sendAction(action, to: tab.target, from: tab), "The tab did not activate")
    }

    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    private static func trigger(_ menu: String, _ title: String) throws {
        let item = try need(NSApp.mainMenu?.item(withTitle: menu)?.submenu?.item(withTitle: title), "Missing menu \(menu) / \(title)")
        let action = try need(item.action, "\(title) has no action")
        try check(NSApp.sendAction(action, to: item.target, from: item), "\(title) did not dispatch")
    }

    private static func walk(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { walk($0) }
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(28)
        while !condition() {
            if ContinuousClock.now > deadline { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
