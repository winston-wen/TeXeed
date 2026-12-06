import AppKit
import PDFKit

extension DockFocusProbe {
    static func checkSingleTab(_ path: String, fromDock: Bool, previous: Bool, workspace: WorkspaceView,
                               window: NSWindow, app: NSApplication, delegate: AppDelegate) async throws {
        try await compile(path, pages: 1, workspace: workspace, app: app, delegate: delegate)
        let source = WorkspaceView.sourceTabKey(path)
        let docks = workspace.additionalDocks
        let draft = "% unsaved document survives a rejected edge drop\n"
        if fromDock {
            workspace.layoutSubtreeIfNeeded()
            let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil)
            try drop(path, at: bottom, in: workspace, destination: .edge(.bottom))
            try await until("existing bottom dock showing original page") { docks.preview(for: path)?.pageCount == 1 }
        }
        try tab(source, in: workspace).performClick(nil)
        let editor = workspace.sourceEditor(in: .left)
        let input = try need(walk(editor).compactMap { $0 as? NSTextView }.first { $0.isEditable }, "Source editor not ready")
        input.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        try check(editor.text.hasPrefix(draft), "Could not seed the unsaved version")
        try commandW(app)
        try await until("only PDF tab remains") {
            let base = workspace.baseTabLayout.left.tabs + workspace.baseTabLayout.right.tabs
            return base + docks.paths == [path]
        }
        workspace.layoutSubtreeIfNeeded()
        let beforeBase = workspace.baseTabLayout
        let beforeDocks = docks.layoutState
        let beforeSelection = docks.selectedPath
        let beforeGroup = beforeDocks?.group(containing: path)
        try check((beforeGroup != nil) == fromDock && (beforeBase.group(owning: path) != nil) != fromDock,
                  "Sole PDF is in the wrong group")
        let preview = try need(fromDock ? docks.preview(for: path) : workspace.pdfPreview(in: .right), "Sole PDF missing")
        let viewer = try need(walk(preview).compactMap { $0 as? PDFView }.first, "Viewer missing")
        preview.restoreReadingState(PDFReadingState(page: 1, zoom: 0.93, fitWidth: false, x: nil, y: nil))
        try await until("manual viewing scale reached") { abs((preview.readingState()?.zoom ?? 0) - 0.93) < 0.001 }
        let hadResponder = window.makeFirstResponder(viewer)
        try await Task.sleep(for: .milliseconds(400))
        workspace.layoutSubtreeIfNeeded()
        let reading = preview.readingState()
        let readingDocument = viewer.document
        let previewRect = preview.frame
        let responder = window.firstResponder
        try check(abs((reading?.zoom ?? 0) - 0.93) < 0.001, "Settled PDF lost the test zoom")

        let top = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.maxY - 8), to: nil)
        let drag = DockDrag(source: try tab(path, in: workspace), point: top)
        let cue = try need(docks.subviews.first { String(describing: type(of: $0)) == "DockDropCue" }, "Missing AppKit drag overlay")
        let target = docks.destination(for: path, at: top)
        try check(target?.destination == .edge(.top), "Fixture missed the top outer edge")
        let controlsBefore = countVisibleControls(workspace)
        let heapBefore = heapInUse()
        let hoverStarted = ContinuousClock.now
        let move = docks.draggingEntered(drag)
        let hoverMs = milliseconds(since: hoverStarted)
        let cueFrame = cue.frame
        try check(move == .move && !cue.isHidden && cueFrame == target?.frame.insetBy(dx: 3, dy: 3),
                  "Sole-tab hover did not show the original half-pane cue")
        let dropStarted = ContinuousClock.now
        let accepted = docks.performDragOperation(drag)
        workspace.layoutSubtreeIfNeeded()
        let dropMs = milliseconds(since: dropStarted)
        try await Task.sleep(for: .milliseconds(380))
        workspace.layoutSubtreeIfNeeded()
        let dropSettledMs = milliseconds(since: dropStarted)
        let postDropHeapChange = heapInUse() - heapBefore
        let controlsAfter = countVisibleControls(workspace)
        let afterGroup = docks.layoutState?.group(containing: path)
        try check(cue.isHidden, "Drag cue remained after release")
        try check(accepted == previous, "The single-tab drop return value differs from the expected version")
        if previous {
            try check(afterGroup?.id != beforeGroup?.id && afterGroup?.active == path &&
                      workspace.baseTabLayout.group(owning: path) == nil, "Baseline no longer miscreates an extra PDF grid")
        } else {
            try check(workspace.baseTabLayout == beforeBase && docks.layoutState == beforeDocks && docks.selectedPath == beforeSelection,
                      "Single-tab release changed grid ownership, layout or focus")
            try check(preview.frame == previewRect, "The same PDF view resized after rejected release")
            try check(preview.readingState() == reading, "PDF reading viewport changed: \(String(describing: reading)) -> \(String(describing: preview.readingState()))")
            try check(viewer.document === readingDocument, "The mounted PDF document was replaced")
            try check(!hadResponder || window.firstResponder === responder, "PDF first responder changed")
        }
        var data: [String: Any] = ["fromDock": fromDock, "hoverWasVisible": true, "releaseAccepted": accepted,
            "topCuePoints": [cueFrame.minX, cueFrame.minY, cueFrame.width, cueFrame.height],
            "beforeBaseLeft": beforeBase.left.tabs.count, "beforeBaseRight": beforeBase.right.tabs.count,
            "beforeDockGroups": beforeDocks?.groups.count ?? 0, "afterDockGroups": docks.layoutState?.groups.count ?? 0,
            "sameGroup": afterGroup?.id == beforeGroup?.id, "hoverMs": hoverMs, "dropMs": dropMs,
            "dropSettledMs": dropSettledMs, "previewPointsBefore": [previewRect.width, previewRect.height],
            "zoomBefore": reading?.zoom ?? 0, "pageBefore": reading?.page ?? 0,
            "postDropHeapChange": postDropHeapChange, "controlsBefore": controlsBefore, "controlsAfter": controlsAfter]

        workspace.onRow?(SidebarRow(title: URL(fileURLWithPath: path).lastPathComponent, path: path))
        try await until("old source draft restored as second tab") {
            workspace.baseTabLayout.group(owning: source) == .left && editor.text.hasPrefix(draft)
        }
        // The old single-tab drop already moved the PDF. Start the positive timing with matching geometry.
        workspace.layoutSubtreeIfNeeded()
        if fromDock {
            let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil)
            try drop(path, at: bottom, in: workspace, destination: .edge(.bottom))
        } else {
            let sourceMiddle = editor.convert(CGPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
            try drop(path, at: sourceMiddle, in: workspace, destination: .base(group: .left, index: nil, split: false))
            let right = docks.convert(CGPoint(x: docks.bounds.maxX - 8, y: docks.bounds.midY), to: nil)
            try drop(path, at: right, in: workspace, destination: .base(group: .right, index: nil, split: true))
        }
        try await until("two-tab starting geometry restored") {
            let activePreview = fromDock ? docks.preview(for: path) : workspace.pdfPreview(in: .right)
            return activePreview?.pageCount == 1 && activePreview?.isHiddenOrHasHiddenAncestor == false
        }
        try await Task.sleep(for: .milliseconds(400))
        workspace.layoutSubtreeIfNeeded()
        let oldDock = docks.layoutState?.group(containing: path)?.id
        let positiveHeap = heapInUse()
        let positiveStarted = ContinuousClock.now
        try drop(path, at: top, in: workspace, destination: .edge(.top))
        data["twoTabDropMs"] = milliseconds(since: positiveStarted)
        try await until("same top edge creates another eligible two-tab grid") {
            docks.layoutState?.group(containing: path)?.id != oldDock && docks.preview(for: path)?.pageCount == 1
        }
        try check(workspace.baseTabLayout.group(owning: source) == .left && editor.text.hasPrefix(draft),
                  "Allowed drop lost source ownership or its unsaved draft")
        try await Task.sleep(for: .milliseconds(380))
        workspace.layoutSubtreeIfNeeded()
        data["twoTabSettledMs"] = milliseconds(since: positiveStarted)
        data["twoTabHeapChange"] = heapInUse() - positiveHeap
        data["twoTabControls"] = countVisibleControls(workspace)
        data["secondTabAllowed"] = true
        let json = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
        try json.write(to: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("edge.json"))
        print("PASS sole \(fromDock ? "dock" : "base") PDF, half-pane hover, accepted=\(accepted), same original group=\(afterGroup?.id == beforeGroup?.id), second tab allows same edge")
    }

    static func countVisibleControls(_ view: NSView) -> Int {
        walk(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }
}
