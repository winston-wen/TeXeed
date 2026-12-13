import AppKit
import PDFKit

extension DockFocusProbe {
    static func checkPDFOnlyLayout(_ mode: String, previous: Bool, document: URL, workspace: WorkspaceView,
                                   window: NSWindow, app: NSApplication, delegate: AppDelegate) async throws {
        let alpha = document.path
        let beta = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex").path
        let sourceA = WorkspaceView.sourceTabKey(alpha)
        let sourceB = WorkspaceView.sourceTabKey(beta)
        let docks = workspace.additionalDocks

        if mode == "--layout-cold" {
            try await until("persisted dock and its cached PDF") { docks.preview(for: alpha)?.pageCount == 1 }
            try await until("cold base visibility reaches its expected state") {
                (workspace.baseTabLayout.group(owning: sourceA) != nil) == previous
            }
            workspace.layoutSubtreeIfNeeded()
            try checkMountedGroups(workspace, count: 1, splits: previous ? 1 : 0, baseMounted: previous)
            if !previous {
                try commandW(app)
                try check(docks.paths.isEmpty && liveSidebar(workspace), "Closing the restored PDF did not bring back the empty base")
            }
            print("PASS cold saved-only-PDF project, restoredSource=\(previous)")
            return
        }

        try await compile(alpha, pages: 1, workspace: workspace, app: app, delegate: delegate)
        let nestedBase = mode == "--layout-mixed"
        let mixed = nestedBase || mode == "--layout-native-mixed"
        let grouped = mode == "--layout-grouped"
        if mixed || grouped {
            workspace.onOpenAsEntry?(beta)
            try await compile(beta, pages: 2, workspace: workspace, app: app, delegate: delegate)
        }
        let edge: AdditionalPDFDocks.Edge = switch mode {
        case "--layout-top": .top
        case "--layout-left": .left
        case "--layout-right": .right
        default: .bottom
        }
        workspace.layoutSubtreeIfNeeded()
        try drop(alpha, at: edgePoint(edge, in: docks), in: workspace, destination: .edge(edge))
        try await until("first independent PDF") { docks.preview(for: alpha)?.pageCount == 1 }
        if mixed {
            try drop(beta, at: edgePoint(.left, in: docks), in: workspace, destination: .edge(.left))
            try await until("second independent PDF") { docks.preview(for: beta)?.pageCount == 2 }
            // A supported saved-tree shape has its base above a group of two PDFs.
            // The horizontal divider then has stored route [true] even when it becomes the visible root.
            if nestedBase {
                let tree = try need(docks.layoutState, "Mixed dock has no tree")
                let a = try need(tree.group(containing: alpha), "Group A missing")
                let b = try need(tree.group(containing: beta), "Group B missing")
                docks.restoreLayout(.split(axis: .rows, ratio: 0.62, first: .workspace,
                                           second: .split(axis: .columns, ratio: 0.36, first: .group(b), second: .group(a))))
            }
        } else if grouped {
            let preview = try need(docks.preview(for: alpha), "Group anchor missing")
            let group = try need(docks.layoutState?.group(containing: alpha), "No group for A")
            let p = preview.convert(CGPoint(x: preview.bounds.midX, y: preview.bounds.midY), to: nil)
            try drop(beta, at: p, in: workspace, destination: .dock(id: group.id, index: nil))
            try await until("second active PDF in the same group") { docks.preview(for: beta)?.pageCount == 2 }
        }
        workspace.layoutSubtreeIfNeeded()
        let outer = try need(walk(docks).compactMap { $0 as? NSSplitView }.first, "Original divider missing")
        if !mixed { outer.setPosition((outer.isVertical ? outer.bounds.width : outer.bounds.height) * 0.61, ofDividerAt: 0) }
        if mixed || grouped {
            try tab(sourceB, in: workspace).performClick(nil)
            try commandW(app)
        }
        try tab(sourceA, in: workspace).performClick(nil)
        let editor = workspace.sourceEditor(in: .left)
        let draft = "% retain only-dock source draft\n"
        let inverse = mode == "--layout-inverse"
        let savePDF = mode == "--layout-save-pdf"
        let compiledText = "Saved from the only PDF."
        if mode != "--layout-save", !inverse {
            let input = try need(walk(editor).compactMap { $0 as? NSTextView }.first { $0.isEditable }, "Editor missing")
            input.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
            try check(editor.text.hasPrefix(draft), "Unsaved source was not recorded")
            if savePDF {
                let end = (editor.text as NSString).range(of: "\\end{document}")
                try check(end.location != NSNotFound, "Missing TeX end command")
                input.insertText(compiledText + "\n", replacementRange: NSRange(location: end.location, length: 0))
                try check(editor.text.contains(compiledText), "Missing the draft text before closing")
            }
        }

        let active = grouped ? beta : alpha
        let pdf = try need(docks.preview(for: active), "Active PDF missing")
        let viewer = try need(walk(pdf).compactMap { $0 as? PDFView }.first, "PDFKit viewer missing")
        let markingPoint: CGPoint?
        if mode == "--layout-marking" {
            pdf.applyAppearance(dark: false, invert: false, autoCrop: false)
            let text = try need(viewer.document?.findString("Some visible printed text.", withOptions: []).first, "No PDF text to mark")
            let page = try need(text.pages.first, "No page for the marked PDF text")
            let bounds = text.bounds(for: page)
            markingPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            markingPoint = nil
        }
        pdf.restoreReadingState(PDFReadingState(page: 1, zoom: 0.93, fitWidth: false,
                                               x: markingPoint.map { Double($0.x) }, y: markingPoint.map { Double($0.y) }))
        try await Task.sleep(for: .milliseconds(400))
        workspace.layoutSubtreeIfNeeded()
        let before = try need(docks.layoutState, "No canonical dock layout")
        let splitIdentity = walk(docks).compactMap { ($0 as? NSSplitView).map(ObjectIdentifier.init) }
        let reading = try need(pdf.readingState(), "PDF has no viewport")
        let pdfDocument = viewer.document
        if let markingPoint {
            try dragPDFRegion(around: markingPoint, pdf: pdf, viewer: viewer, window: window)
            try tab(sourceA, in: workspace).performClick(nil)
        }
        let beforeHeap = heapInUse()
        let closeStart = ContinuousClock.now
        try commandW(app)
        workspace.layoutSubtreeIfNeeded()
        let closeMs = milliseconds(since: closeStart)
        try await Task.sleep(for: .milliseconds(390))
        workspace.layoutSubtreeIfNeeded()
        let closeSettledMs = milliseconds(since: closeStart)
        let closeHeap = heapInUse() - beforeHeap
        let controlsPDFOnly = countVisibleControls(workspace)
        try check(workspace.baseTabLayout.left.tabs.isEmpty && workspace.baseTabLayout.right.tabs.isEmpty &&
                  docks.layoutState == before, "Closing the last source changed stored ownership or divider state")
        try checkMountedGroups(workspace, count: mixed ? 2 : 1, splits: (mixed ? 1 : 0) + (previous ? 1 : 0),
                               baseMounted: previous)
        let afterClose = try need(pdf.readingState(), "PDF lost viewport")
        let pdfOnlyFrame = pdf.frame
        let clipPDFOnly = viewer.documentView?.enclosingScrollView?.contentView.bounds.size ?? .zero
        try check(walk(docks).compactMap { ($0 as? NSSplitView).map(ObjectIdentifier.init) } == splitIdentity,
                  "Closing the base replaced a divider view")
        try check(docks.preview(for: active) === pdf && viewer.document === pdfDocument && afterClose.page == reading.page &&
                  abs(afterClose.zoom - reading.zoom) < 0.001, "PDF was replaced or its page/zoom changed")
        if mixed {
            let allowedRatio = try need(nestedBase ? before.outerRatio : trailingSplitRatio(before), "Hidden base divider ratio lost")
            let visible = try need(walk(docks).compactMap { $0 as? NSSplitView }.first { $0.isVertical }, "Mixed visible divider missing")
            visible.setPosition(visible.bounds.width * 0.44, ofDividerAt: 0)
            try await until("resized divider reached its canonical nested slot") {
                guard let tree = docks.layoutState, let outerRatio = tree.outerRatio,
                      let innerRatio = trailingSplitRatio(tree) else { return false }
                let visibleRatio = nestedBase ? innerRatio : outerRatio
                let hiddenRatio = nestedBase ? outerRatio : innerRatio
                return abs(hiddenRatio - allowedRatio) < 0.001 && abs(visibleRatio - 0.44) < 0.02
            }
        }

        if mode == "--layout-save" {
            try await until("saved empty base and dock focus") {
                let views = UserDefaults.standard.dictionary(forKey: "projectViews")
                guard let snapshot = views?[alpha] as? [String: Any] else { return false }
                return (snapshot["tabs"] as? [String])?.isEmpty == true &&
                    snapshot["focusedPDFDock"] as? String == before.group(containing: alpha)?.id
            }
            UserDefaults.standard.synchronize()
            print("PASS saved empty base workspace with its independent PDF")
            return
        }
        if savePDF {
            let original = try String(contentsOf: document, encoding: .utf8)
            try check(!original.contains(compiledText), "Source was already saved")
            let menu = try need(app.mainMenu?.item(withTitle: "文件")?.submenu, "File menu missing")
            let save = try need(menu.item(withTitle: "保存并编译"), "Save and compile menu missing")
            let quartz = try need(CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true), "No native Save key")
            quartz.flags = .maskCommand
            let key = try need(NSEvent(cgEvent: quartz), "Missing Command-S event")
            app.mainMenu?.update()
            menu.update()
            let menuEnabled = save.isEnabled
            let initialHeap = heapInUse()
            let start = ContinuousClock.now
            let dispatched = app.mainMenu?.performKeyEquivalent(with: key) == true
            let commandMs = milliseconds(since: start)
            try check(menuEnabled != previous && dispatched != previous, "Command-S availability differs from the expected version")
            if previous {
                try await Task.sleep(for: .milliseconds(390))
                let content = try String(contentsOf: document, encoding: .utf8)
                try check(content == original, "The previous build unexpectedly wrote the closed draft")
            } else {
                try await until("Cmd-S saves and recompiles the closed draft from its PDF") {
                    let printed = viewer.document?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    return (try? String(contentsOf: document, encoding: .utf8))?.contains(compiledText) == true &&
                        docks.preview(for: alpha) === pdf && printed?.contains(compiledText) == true
                }
            }
            let outcomeMs = milliseconds(since: start)
            try await Task.sleep(for: .milliseconds(150))
            try check(workspace.baseTabLayout.left.tabs.isEmpty && workspace.baseTabLayout.right.tabs.isEmpty &&
                      docks.layoutState == before, "Saving from the PDF changed the tab layout")
            let samples: [String: Any] = ["menuEnabled": menuEnabled, "dispatched": dispatched,
                "commandMs": commandMs, "outcomeMs": outcomeMs, "netLiveHeap": heapInUse() - initialHeap,
                "visibleControls": countVisibleControls(workspace)]
            let evidence = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
            try evidence.write(to: document.deletingLastPathComponent().appendingPathComponent("save-from-pdf.json"))
            print("PASS only PDF Command-S enabled=\(menuEnabled) dispatchMs=\(commandMs) elapsedMs=\(outcomeMs)")
            return
        }

        let stored = docks.layoutState
        if inverse {
            let text = try need(viewer.document?.findString("Some visible printed text.", withOptions: []).first,
                                "Missing real PDF text for inverse synchronization")
            let page = try need(text.pages.first, "Text selection has no page")
            let bounds = text.bounds(for: page)
            let point = viewer.convert(viewer.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: page), to: nil)
            let event = try dockPDFMouse(.leftMouseDown, at: point, window: window, modifiers: .command)
            try check(pdf.handlePreviewEvent(event), "Command-click missed the projected PDF view")
            try await until("real inverse synchronization reopens source at line 3") {
                workspace.baseTabLayout.group(owning: sourceA) == .left && editor.location.line == 3 && liveSidebar(workspace)
            }
            print("PASS projected PDF Command-click reopened the base at SyncTeX line 3")
            return
        }

        let reopenedHeap = heapInUse()
        let reopenStart = ContinuousClock.now
        delegate.application(app, open: [document])
        workspace.layoutSubtreeIfNeeded()
        let reopenMs = milliseconds(since: reopenStart)
        try await until("open document restores the source tab and its draft") {
            workspace.baseTabLayout.group(owning: sourceA) == .left && editor.text.hasPrefix(draft) && liveSidebar(workspace)
        }
        try await Task.sleep(for: .milliseconds(390))
        workspace.layoutSubtreeIfNeeded()
        let reopenSettledMs = milliseconds(since: reopenStart)
        let reopenHeap = heapInUse() - reopenedHeap
        let controlsWithSource = countVisibleControls(workspace)
        try checkMountedGroups(workspace, count: mixed ? 2 : 1, splits: mixed ? 2 : 1, baseMounted: true)
        try check(docks.layoutState == stored && docks.preview(for: active) === pdf && viewer.document === pdfDocument &&
                  workspace.sourceEditor(in: .left) === editor && workspace.baseTabLayout.focused == .left,
                  "Returning the editor lost divider state, PDF or source focus")
        try check(walk(docks).compactMap { ($0 as? NSSplitView).map(ObjectIdentifier.init) } == splitIdentity,
                  "Returning the base replaced a divider view")
        let frame = pdf.frame
        let clipWithSource = viewer.documentView?.enclosingScrollView?.contentView.bounds.size ?? .zero
        if let markingPoint {
            try await captureDockPDFRegion(markingPoint, pdf: pdf, viewer: viewer, root: document.deletingLastPathComponent())
            try tab(sourceA, in: workspace).performClick(nil)
            try commandW(app)
            workspace.layoutSubtreeIfNeeded()
            try dragPDFRegion(around: markingPoint, pdf: pdf, viewer: viewer, window: window)
            try await captureDockPDFRegion(markingPoint, pdf: pdf, viewer: viewer, root: document.deletingLastPathComponent())
            print("PASS PDF region dragged before reparent captured after return; new drag captured in the expanded sole PDF")
        }
        let data: [String: Any] = ["pdfWidthWithSource": frame.width, "pdfHeightWithSource": frame.height,
            "pdfWidthPDFOnly": pdfOnlyFrame.width, "pdfHeightPDFOnly": pdfOnlyFrame.height,
            "clipPDFOnly": [clipPDFOnly.width, clipPDFOnly.height], "clipWithSource": [clipWithSource.width, clipWithSource.height],
            "closeMs": closeMs, "closeSettledMs": closeSettledMs, "closeHeap": closeHeap, "controlsPDFOnly": controlsPDFOnly,
            "reopenMs": reopenMs, "reopenSettledMs": reopenSettledMs, "reopenHeap": reopenHeap, "controlsWithSource": controlsWithSource,
            "baseMountedPDFOnly": previous, "expectedDividerCountPDFOnly": (mixed ? 1 : 0) + (previous ? 1 : 0)]
        let encoded = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
        try encoded.write(to: document.deletingLastPathComponent().appendingPathComponent("dock-layout.json"))
        print("PASS \(mode) baseMounted=\(previous) PDF-only, layout and draft restored through open document")
    }

    private static func trailingSplitRatio(_ tree: AdditionalPDFDocks.Layout) -> Double? {
        guard case let .split(_, _, _, inner) = tree else { return nil }
        return inner.outerRatio
    }

    private static func dockPDFMouse(_ type: NSEvent.EventType, at point: CGPoint, window: NSWindow,
                                     modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing PDF event")
    }

    private static func dragPDFRegion(around point: CGPoint, pdf: PDFPreview, viewer: PDFView, window: NSWindow) throws {
        let page = try need(viewer.currentPage, "Missing PDF page")
        let visible = viewer.convert(page.bounds(for: viewer.displayBox), from: page).intersection(viewer.bounds)
        let middle = viewer.convert(point, from: page)
        try check(visible.insetBy(dx: 24, dy: 22).contains(middle), "PDF glyph has too little visible area for the actual drag")
        let center = viewer.convert(middle, to: nil)
        let drag: [(NSEvent.EventType, CGPoint)] = [
            (.leftMouseDown, CGPoint(x: center.x - 24, y: center.y + 22)),
            (.leftMouseDragged, center),
            (.leftMouseUp, CGPoint(x: center.x + 24, y: center.y - 22)),
        ]
        for (type, point) in drag {
            try check(try pdf.handlePreviewEvent(dockPDFMouse(type, at: point, window: window)), "PDF did not accept its actual drag path")
        }
    }

    private static func captureDockPDFRegion(_ location: CGPoint, pdf: PDFPreview, viewer: PDFView, root: URL) async throws {
        let page = try need(viewer.currentPage, "Cannot return to original PDF page")
        let local = viewer.convert(location, from: page)
        try check(viewer.bounds.contains(local), "Marked page point moved offscreen")
        let menu = pdf.contextMenu(at: viewer.convert(local, to: nil))
        let mark = try need(menu.item(withTitle: "AI 圈点"), "Missing native AI area command")
        let index = menu.index(of: mark)
        try check(index >= 0 && mark.isEnabled, "Native PDF area command disabled")
        var request = BridgeRequest("aiPendingDocumentAnnotations")
        request.root = root.path
        let original: AIPendingDocumentAnnotations = try await Bridge.required(request)
        let earlier = Set(original.entries.map(\.id))
        menu.performActionForItem(at: index)
        var added: (String, AIPendingDocumentAnnotations.Entry)?
        for _ in 0..<35 {
            let saved: AIPendingDocumentAnnotations = try await Bridge.required(request)
            if let conversation = saved.conversationId,
               let entry = saved.entries.first(where: { !earlier.contains($0.id) && $0.pdfRegion != nil }) {
                added = (conversation, entry)
                break
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        let (conversation, entry) = try need(added, "PDF area did not reach the project notebook at \(location). Preview anchor: \(String(describing: pdf.annotationAnchor))")
        var detailRequest = BridgeRequest("aiAnnotationDetail")
        detailRequest.root = root.path
        detailRequest.conversationId = conversation
        detailRequest.referenceId = entry.id
        let detail: AIAnnotationDetail = try await Bridge.required(detailRequest)
        let quote = try need(detail.reference.pdfBlocks.first, "Missing persisted quote")
        let data = try need(detail.pdfPreviewImage.flatMap { Data(base64Encoded: $0) }, "Invalid persisted PNG")
        let image = try need(NSBitmapImageRep(data: data), "Unreadable captured PNG")
        let ink = (0..<image.pixelsHigh).contains { y in
            (0..<image.pixelsWide).contains { x in
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.redComponent < 0.7
            }
        }
        try check(detail.reference.pdfBlocks.count == 1 && quote.page == 1 && quote.width > 1 && quote.height > 1 && ink,
                  "PDF region did not save the marked glyph on the original page")
        if let field = NSApp.windows.flatMap({ walk($0.contentView) }).compactMap({ $0 as? NSTextView })
            .first(where: { $0.accessibilityLabel() == "批注文本" }),
           let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                                       timestamp: 0, windowNumber: field.window?.windowNumber ?? 0, context: nil,
                                       characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            try check(field.performKeyEquivalent(with: event), "Local annotation confirmation did not dispatch")
        }
    }

    private static func edgePoint(_ edge: AdditionalPDFDocks.Edge, in view: NSView) -> CGPoint {
        let bounds = view.bounds
        let point: CGPoint = switch edge {
        case .left: CGPoint(x: bounds.minX + 8, y: bounds.midY)
        case .right: CGPoint(x: bounds.maxX - 8, y: bounds.midY)
        case .top: CGPoint(x: bounds.midX, y: bounds.maxY - 8)
        case .bottom: CGPoint(x: bounds.midX, y: bounds.minY + 8)
        }
        return view.convert(point, to: nil)
    }

    private static func liveSidebar(_ workspace: WorkspaceView) -> Bool {
        walk(workspace).contains { $0.accessibilityIdentifier() == "TeXeed.SidebarRail" && $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    private static func checkMountedGroups(_ workspace: WorkspaceView, count: Int, splits: Int, baseMounted: Bool) throws {
        let docks = workspace.additionalDocks
        let mounted = walk(docks)
        try check(mounted.filter { $0.accessibilityIdentifier() == "TeXeed.PreviewGroup" }.count == count,
                  "Mounted PDF group count disagrees")
        let visibleDividers = mounted.compactMap { $0 as? NSSplitView }.filter {
            $0.delegate?.splitView?($0, shouldHideDividerAt: 0) != true
        }
        try check(visibleDividers.count == splits, "An empty branch took space or a real divider was removed")
        #if OUTER_DOCKS
        let wrapsSidebar = docks.layoutState?.outerChild != nil
        try check(liveSidebar(workspace) == (baseMounted || !wrapsSidebar), "Wrong sidebar visibility")
        #elseif LOCAL_SPLITS
        try check(liveSidebar(workspace), "The sidebar disappeared with the last base tab")
        #else
        try check(liveSidebar(workspace) == baseMounted, "Wrong base workspace visibility")
        #endif
        if !baseMounted, count == 1 {
            let group = try need(mounted.first { $0.accessibilityIdentifier() == "TeXeed.PreviewGroup" }, "Mounted group missing")
            try check(group.convert(group.bounds, to: docks) == docks.bounds, "Sole group does not occupy the available surface")
        }
    }
}
