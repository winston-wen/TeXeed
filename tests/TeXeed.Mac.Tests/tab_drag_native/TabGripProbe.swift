import AppKit

// run_focus.py intercepts the handoff to WindowServer for this hidden window.
@MainActor enum TabGripCapture {
    static var source: PDFDockTab?
    static var payload: String?
    static var bitmapCount = 0
    static var imageCount = 0
    static var componentCount = 0
    static var dragFrame: NSRect?
    static var dragLocation: NSPoint?

    static func begin(_ tab: PDFDockTab, item: NSDraggingItem, event: NSEvent) {
        source = tab
        payload = (item.item as? NSPasteboardItem)?.string(forType: AdditionalPDFDocks.dragType)
        dragFrame = item.draggingFrame
        dragLocation = event.locationInWindow
        let components = item.imageComponents ?? []
        let images = components.compactMap { $0.contents as? NSImage }
        imageCount = images.count
        componentCount = components.count
        bitmapCount = images.flatMap(\.representations).filter { $0 is NSBitmapImageRep }.count
    }
}

extension DockFocusProbe {
    static func checkTabGrip(previous: Bool, document: URL, workspace: WorkspaceView, window: NSWindow,
                             app: NSApplication, delegate: AppDelegate) async throws {
        let firstPDF = document.path
        let otherURL = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex")
        let secondPDF = otherURL.path
        let sourceOnDisk = try Data(contentsOf: otherURL)
        let firstSource = WorkspaceView.sourceTabKey(firstPDF)
        let secondSource = WorkspaceView.sourceTabKey(secondPDF)
        let docks = workspace.additionalDocks
        let expectBitmap = CommandLine.arguments.contains("--expect-tab-bitmap")
        let expectNoImage = CommandLine.arguments.contains("--expect-no-tab-image")
        try await compile(firstPDF, pages: 1, workspace: workspace, app: app, delegate: delegate)
        workspace.onOpenAsEntry?(secondPDF)
        try await compile(secondPDF, pages: 2, workspace: workspace, app: app, delegate: delegate)
        workspace.layoutSubtreeIfNeeded()

        func point(_ view: NSView) -> CGPoint {
            view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }

        func hit(at point: CGPoint) -> NSView? {
            guard let content = window.contentView else { return nil }
            return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        }

        func margin(of chip: WorkspaceTabChip, left: Bool) -> CGPoint {
            chip.convert(CGPoint(x: left ? chip.bounds.minX + 2 : chip.bounds.maxX - 2, y: chip.bounds.midY), to: nil)
        }

        func edges() -> (bottom: CGPoint, above: CGPoint) {
            (docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil),
             docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.maxY - 8), to: nil))
        }

        func chips(_ path: String) throws -> (PDFDockTab, WorkspaceTabChip) {
            window.contentView?.layoutSubtreeIfNeeded()
            let title = try tab(path, in: workspace)
            try check(title.bounds.width >= 1 && title.bounds.height >= 1, "Visible title has not been laid out")
            return (title, try need(title.superview as? WorkspaceTabChip, "Rendered tab has no chip"))
        }

        func visibleControls() -> Int {
            walk(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        func pointer(_ type: NSEvent.EventType, _ location: NSPoint) throws -> NSEvent {
            let native = try need(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                    clickCount: 1, pressure: 1), "Missing mouse event")
            let quartz = try need(native.cgEvent, "Mouse event is missing Quartz backing")
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            let event = try need(NSEvent(cgEvent: quartz), "Missing window-bound AppKit pointer")
            try check(event.window === window && event.buttonNumber == 0, "Mouse event targeted the wrong native window or button")
            return event
        }

        func gesture(from start: CGPoint, expecting source: NSView, movedTo landing: CGPoint?) throws -> PDFDockTab? {
            let actual = try need(hit(at: start), "No native hit at \(start)")
            try check(actual === source || (!(source is WorkspaceTabChip) && actual.isDescendant(of: source)),
                      "Mouse at \(start) hit \(type(of: actual)) \(actual.frame); expected \(type(of: source)) \(source.frame)")
            TabGripCapture.source = nil
            TabGripCapture.payload = nil
            TabGripCapture.bitmapCount = 0
            TabGripCapture.imageCount = 0
            TabGripCapture.componentCount = 0
            TabGripCapture.dragFrame = nil
            TabGripCapture.dragLocation = nil
            let release = try pointer(.leftMouseUp, landing ?? start)
            app.postEvent(release, atStart: true)
            if let landing { app.postEvent(try pointer(.leftMouseDragged, landing), atStart: true) }
            actual.mouseDown(with: try pointer(.leftMouseDown, start))
            // NSWindow may leave the release queued after starting the drag. The inactive test
            // window has no WindowServer session to drain it, so discard any trailing events.
            app.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
            if let tab = TabGripCapture.source {
                try check(TabGripCapture.payload == tab.tabKey, "Wrong workspace tab in the drag pasteboard")
                if expectBitmap || expectNoImage {
                    try check(TabGripCapture.dragFrame == tab.bounds && TabGripCapture.dragLocation == landing,
                              "Changing drag imagery changed its frame or pointer")
                    try check(expectNoImage ? TabGripCapture.componentCount == 0 :
                              TabGripCapture.imageCount == 1 && TabGripCapture.bitmapCount == 1,
                              "The AppKit item did not carry the expected bitmap/no-image state")
                }
            }
            return TabGripCapture.source
        }

        func dropGrip(_ tab: PDFDockTab, at point: CGPoint, destination: AdditionalPDFDocks.Destination) throws {
            let event = DockDrag(source: tab, point: point)
            try check(docks.destination(for: tab.tabKey, at: point)?.destination == destination,
                      "Pointer did not hit the expected destination")
            try check(docks.draggingEntered(event) == .move && docks.performDragOperation(event),
                      "AppKit destination rejected the tab")
            workspace.layoutSubtreeIfNeeded()
        }

        func measureGrip(_ name: String, point from: CGPoint, source: NSView, path: String,
                         destination: AdditionalPDFDocks.Destination, at target: CGPoint,
                         shouldStart: Bool) async throws -> [String: Any] {
            let beforeControls = visibleControls()
            let focusedBefore = workspace.baseTabLayout.focused.rawValue
            let beforeBytes = heapInUse()
            let start = ContinuousClock.now
            let started = try gesture(from: from, expecting: source, movedTo: target)
            let launchMs = milliseconds(since: start)
            try check((started != nil) == shouldStart, "\(name) launched=\(started != nil), expected \(shouldStart)")
            if let started {
                try check(started.tabKey == path, "Started a different tab")
                try dropGrip(started, at: target, destination: destination)
            }
            let immediateMs = milliseconds(since: start)
            try await Task.sleep(for: .milliseconds(410))
            workspace.layoutSubtreeIfNeeded()
            return ["started": started != nil, "dragBitmapCount": TabGripCapture.bitmapCount,
                    "dragComponentCount": TabGripCapture.componentCount, "launchMs": launchMs, "syncThroughDropMs": immediateMs,
                    "settledMs": milliseconds(since: start), "netLiveMallocBytes": heapInUse() - beforeBytes,
                    "baseFocusBefore": focusedBefore, "controlsBefore": beforeControls, "visibleControls": visibleControls()]
        }

        let (firstTitle, firstChip) = try chips(firstSource)
        let eye = try need(firstChip.arrangedSubviews.compactMap { $0 as? NSButton }
            .first { $0.toolTip == "显示对应预览" }, "Preview glyph missing")
        let cross = try need(firstChip.arrangedSubviews.last as? NSButton, "Close glyph missing")
        let leftActive = workspace.activeBaseTab(in: .left)
        try tab(firstPDF, in: workspace).performClick(nil)
        try await until("PDF group focused before the padding click") { workspace.baseTabLayout.focused == .right }
        print("CHECK left source padding click at \(margin(of: firstChip, left: true))")
        try check(try gesture(from: margin(of: firstChip, left: true), expecting: firstChip, movedTo: nil) == nil,
                  "Padding click launched a drag")
        try check(workspace.activeBaseTab(in: .left) == leftActive && workspace.baseTabLayout.focused == (previous ? .right : .left),
                  "Padding click switched tabs or used the wrong group")
        let bottom = edges().bottom
        print("CHECK preview eye at \(point(eye)) and close glyph at \(point(cross))")
        try check(try gesture(from: point(eye), expecting: eye, movedTo: bottom) == nil, "Preview button launched a drag")
        try check(try gesture(from: point(cross), expecting: cross, movedTo: bottom) == nil, "Close button launched a drag")
        try check(workspace.baseTabLayout.group(owning: firstTitle.tabKey) == .left, "Dragging from the close glyph closed the tab")
        try check(firstChip.menu?.items.contains { $0.title == "关闭其他标签" } == true, "Tab context menu missing")

        try tab(firstPDF, in: workspace).performClick(nil)
        try await until("same selected PDF and grid before measurement") {
            workspace.activeBaseTab(in: .right) == firstPDF && workspace.baseTabLayout.focused == .right
        }
        try await Task.sleep(for: .milliseconds(410))
        var metrics: [String: Any] = ["previous": previous, "paddingClickFocusedGroup": !previous, "iconsDidNotDrag": true]
        for zone in ["title", "leftPadding", "rightPadding"] {
            let (title, chip) = try chips(firstPDF)
            let startPoint = zone == "title" ? point(title) : margin(of: chip, left: zone == "leftPadding")
            let expected = zone == "title" || !previous
            print("CHECK \(zone) at \(startPoint)")
            metrics[zone] = try await measureGrip(zone, point: startPoint, source: zone == "title" ? title : chip,
                                                  path: firstPDF, destination: .edge(.bottom), at: edges().bottom,
                                                  shouldStart: expected)
            try check(docks.paths.contains(firstPDF) == expected, "\(zone) split the wrong number of grids")
            if expected {
                try await until("split PDF displays its first document") { docks.preview(for: firstPDF)?.pageCount == 1 }
                let returnBody = try need(workspace.preview.superview, "Missing base preview body")
                try drop(firstPDF, at: point(returnBody), in: workspace, destination: .base(group: .right, index: nil, split: false))
                try check(docks.paths.isEmpty && workspace.activeBaseTab(in: .right) == firstPDF,
                          "Returning from the split left a vacant grid or changed the selected PDF")
            }
        }

        try drop(firstPDF, at: edges().bottom, in: workspace, destination: .edge(.bottom))
        try await until("independent PDF mounted") { docks.preview(for: firstPDF)?.pageCount == 1 }
        let (dockTitle, dockChip) = try chips(firstPDF)
        let dockGap = try need((1..<Int(dockChip.bounds.height)).lazy.map { y in
            dockChip.convert(CGPoint(x: dockTitle.frame.midX, y: CGFloat(y)), to: nil)
        }.first { hit(at: $0) === dockChip }, "Docked tab has no selectable padding outside its child controls")
        print("CHECK dock padding at \(dockGap)")
        metrics["dockPadding"] = try await measureGrip("dockPadding", point: dockGap, source: dockChip,
                                                      path: firstPDF, destination: .edge(.top), at: edges().above,
                                                      shouldStart: !previous)
        let dockPreview = try need(docks.preview(for: firstPDF), "Moved PDF lost its view")
        try check(docks.layoutState?.groups.count == 1 && dockPreview.pageCount == 1, "Moving a lone dock tab left a vacant grid")

        let edited = workspace.sourceEditor(in: .left)
        try tab(secondSource, in: workspace).performClick(nil)
        let editor = try need(walk(edited).compactMap { $0 as? NSTextView }.first { $0.isEditable }, "Source editor missing")
        let draft = "% left tab padding retains this edit\n"
        editor.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        let (_, sourceChip) = try chips(secondSource)
        let targetBody = try need(workspace.preview.superview, "Right group no longer displays a PDF")
        metrics["sourceIntoExisting"] = try await measureGrip("sourceIntoExisting", point: margin(of: sourceChip, left: true),
            source: sourceChip, path: secondSource, destination: .base(group: .right, index: nil, split: false),
            at: point(targetBody), shouldStart: !previous)
        try check(workspace.activeBaseTab(in: previous ? .left : .right) == secondSource &&
                  workspace.sourceEditor(in: previous ? .left : .right).text.hasPrefix(draft) &&
                  Data(contentsOf: otherURL) == sourceOnDisk, "Dragging took the wrong tab or lost its source draft")
        metrics["preservedDraftAndDisk"] = true
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        try data.write(to: document.deletingLastPathComponent().appendingPathComponent("tab-grip.json"))
        print("PASS native title and padding launch, icon controls, edge split and return, source draft (previous=\(previous))")
    }
}
