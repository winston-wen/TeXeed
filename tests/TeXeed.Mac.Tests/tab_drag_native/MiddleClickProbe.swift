import AppKit

extension DockFocusProbe {
    static func checkMiddleClose(previous: Bool, document: URL, workspace: WorkspaceView, window: NSWindow,
                                 app: NSApplication, delegate: AppDelegate) async throws {
        let alpha = document.path
        let betaURL = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex")
        let beta = betaURL.path
        let sourceA = WorkspaceView.sourceTabKey(alpha)
        let sourceB = WorkspaceView.sourceTabKey(beta)
        let original = try Data(contentsOf: betaURL)
        let mtime = try betaURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let docks = workspace.additionalDocks

        try await compile(alpha, pages: 1, workspace: workspace, app: app, delegate: delegate)
        workspace.onOpenAsEntry?(beta)
        try await compile(beta, pages: 2, workspace: workspace, app: app, delegate: delegate)
        try tab(sourceB, in: workspace).performClick(nil)
        let editor = workspace.sourceEditor(in: .left)
        let editing = try need(walk(editor).compactMap { $0 as? NSTextView }.first { $0.isEditable }, "No source editor")
        let draft = "% middle click retains this draft\n"
        editing.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        try check(editor.text.hasPrefix(draft), "Source draft was not inserted")
        try tab(sourceA, in: workspace).performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let sourceOrder = workspace.baseTabLayout.left.tabs
        let previewOrder = workspace.baseTabLayout.right.tabs

        func confirmCurrentSource() throws {
            try check(workspace.activeBaseTab(in: .left) == sourceA && workspace.baseTabLayout.focused == .left,
                      "Background handling changed the foreground source")
            try check(workspace.baseTabLayout.right.tabs == previewOrder, "Background source closed a preview")
        }

        func reopenDraft() async throws {
            workspace.onRow?(SidebarRow(title: betaURL.lastPathComponent, path: beta))
            try await until("closed draft remains when reopening source") {
                workspace.baseTabLayout.group(owning: sourceB) == .left && editor.text.hasPrefix(draft)
            }
            try tab(sourceA, in: workspace).performClick(nil)
            workspace.layoutSubtreeIfNeeded()
        }

        let btab = try tab(sourceB, in: workspace)
        let tabBody = tabPoint(btab)
        let aBody = try tabPoint(tab(sourceA, in: workspace))
        let canceledAt = ContinuousClock.now
        try middleGesture(down: tabBody, moves: [aBody, tabBody], up: tabBody, window: window, app: app, expected: btab)
        let canceledMs = milliseconds(since: canceledAt)
        try middleGesture(down: tabBody, moves: [], up: tabBody, window: window, app: app, expected: btab, button: 4)
        try middleGesture(down: tabBody, moves: [], up: aBody, window: window, app: app, expected: btab)
        try check(workspace.baseTabLayout.left.tabs == sourceOrder, "Leaving the tab or using a side mouse button closed a tab")
        try confirmCurrentSource()

        let x = try siblingButton(of: tab(sourceB, in: workspace)) { $0.toolTip?.hasPrefix("关闭 ") == true }
        let xaction = try need(x.action, "Missing ordinary close target")
        let ordinaryHeap = heapInUse()
        let ordinaryStart = ContinuousClock.now
        try check(app.sendAction(xaction, to: x.target, from: x), "Normal button action was not accepted")
        workspace.layoutSubtreeIfNeeded()
        let ordinaryMs = milliseconds(since: ordinaryStart)
        try await Task.sleep(for: .milliseconds(380))
        workspace.layoutSubtreeIfNeeded()
        let ordinarySettledMs = milliseconds(since: ordinaryStart)
        let ordinaryHeapChange = heapInUse() - ordinaryHeap
        let ordinaryControls = countVisibleControls(workspace)
        try check(workspace.baseTabLayout.group(owning: sourceB) == nil, "Normal close failed in the matched comparison")
        try confirmCurrentSource()
        try await reopenDraft()

        let measuredTitle = try tab(sourceB, in: workspace)
        let measuredPoint = tabPoint(measuredTitle)
        let middleHeap = heapInUse()
        let middleStart = ContinuousClock.now
        try middleGesture(down: measuredPoint, moves: [], up: measuredPoint, window: window, app: app, expected: measuredTitle)
        workspace.layoutSubtreeIfNeeded()
        let middleMs = milliseconds(since: middleStart)
        try await Task.sleep(for: .milliseconds(380))
        workspace.layoutSubtreeIfNeeded()
        let middleSettledMs = milliseconds(since: middleStart)
        let middleHeapChange = heapInUse() - middleHeap
        let middleControls = countVisibleControls(workspace)
        try check((workspace.baseTabLayout.group(owning: sourceB) != nil) == previous,
                  "Middle release on a background title did not close the intended version's tab")
        try confirmCurrentSource()
        if !previous { try await reopenDraft() }

        let title = try tab(sourceB, in: workspace)
        let eye = try siblingButton(of: title) { $0.toolTip == "显示对应预览" }
        try middleGesture(down: tabPoint(eye), moves: [], up: tabPoint(eye), window: window, app: app, expected: eye)
        try check((workspace.baseTabLayout.group(owning: sourceB) != nil) == previous,
                  "Middle click on the eye did not route to the same tab closure")
        try confirmCurrentSource()
        if !previous { try await reopenDraft() }

        let marginTab = try tab(sourceB, in: workspace)
        let chip = try need(marginTab.superview, "Source tab has no rendered chip")
        let chipPoint = chip.convert(CGPoint(x: chip.bounds.minX + 2, y: chip.bounds.midY), to: nil)
        try middleGesture(down: chipPoint, moves: [], up: chipPoint, window: window, app: app, expected: chip)
        try check((workspace.baseTabLayout.group(owning: sourceB) != nil) == previous,
                  "Middle click on the tab margin did not route to its closure")
        try confirmCurrentSource()
        if !previous { try await reopenDraft() }

        let baseCross = try siblingButton(of: tab(sourceB, in: workspace)) { $0.toolTip?.hasPrefix("关闭 ") == true }
        try middleGesture(down: tabPoint(baseCross), moves: [], up: tabPoint(baseCross), window: window,
                          app: app, expected: baseCross)
        try check((workspace.baseTabLayout.group(owning: sourceB) != nil) == previous,
                  "Middle click on the source close glyph did not use the same target")
        try confirmCurrentSource()
        if !previous { try await reopenDraft() }

        let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil)
        try drop(alpha, at: bottom, in: workspace, destination: .edge(.bottom))
        try await until("docked A PDF mounted") { docks.preview(for: alpha)?.pageCount == 1 }
        let aPreview = try need(docks.preview(for: alpha), "No A preview")
        let group = try need(docks.layoutState?.group(containing: alpha), "No dock group")
        let groupPoint = tabPoint(aPreview)
        try drop(beta, at: groupPoint, in: workspace, destination: .dock(id: group.id, index: nil))
        try await until("two PDF tabs share the independent grid") { docks.preview(for: beta)?.pageCount == 2 }
        try tab(alpha, in: workspace).performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let bPDF = try tab(beta, in: workspace)
        let xPDF = try siblingButton(of: bPDF) { $0.toolTip == "关闭预览" }
        let extraStart = ContinuousClock.now
        try middleGesture(down: tabPoint(xPDF), moves: [], up: tabPoint(xPDF), window: window, app: app, expected: xPDF)
        workspace.layoutSubtreeIfNeeded()
        let extraMs = milliseconds(since: extraStart)
        let finalGroup = try need(docks.layoutState?.group(id: group.id), "Closing a background PDF removed its independent grid")
        try check(finalGroup.active == alpha && finalGroup.tabs == (previous ? [alpha, beta] : [alpha]) && docks.preview(for: alpha) === aPreview,
                  "Middle click on a docked glyph used the wrong target or lost the peer PDF")
        try check(workspace.baseTabLayout.group(owning: sourceB) == .left && workspace.activeBaseTab(in: .left) == sourceA,
                  "Closing a docked PDF changed its neighboring source grid")
        try tab(sourceB, in: workspace).performClick(nil)
        try check(try editor.text.hasPrefix(draft) && Data(contentsOf: betaURL) == original &&
                  betaURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == mtime,
                  "Closing tabs changed the source draft or disk file")

        let data: [String: Any] = ["previous": previous, "canceledMs": canceledMs, "middleMs": middleMs,
            "middleSettledMs": middleSettledMs, "middleHeapChange": middleHeapChange, "middleControls": middleControls,
            "ordinaryMs": ordinaryMs, "ordinarySettledMs": ordinarySettledMs, "ordinaryHeapChange": ordinaryHeapChange,
            "ordinaryControls": ordinaryControls, "extraMs": extraMs, "peerPDFRetained": true, "draftRetained": true]
        let serialized = try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
        try serialized.write(to: betaURL.deletingLastPathComponent().appendingPathComponent("middle-close.json"))
        print("PASS AppKit title, eye, chip margin, independent PDF cross, drag-out/return, non-middle button, and retained draft (previous=\(previous))")
    }

    static func checkMiddleGridFocus(previous: Bool, document: URL, workspace: WorkspaceView, window: NSWindow,
                                     app: NSApplication, delegate: AppDelegate) async throws {
        let alpha = document.path
        let beta = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex").path
        let sourceA = WorkspaceView.sourceTabKey(alpha)
        let sourceB = WorkspaceView.sourceTabKey(beta)
        let settings = "texeed://ai-settings"
        let docks = workspace.additionalDocks

        try await compile(alpha, pages: 1, workspace: workspace, app: app, delegate: delegate)
        workspace.onOpenAsEntry?(beta)
        try await compile(beta, pages: 2, workspace: workspace, app: app, delegate: delegate)
        try tab(sourceA, in: workspace).performClick(nil)
        try await openSettings(workspace, app: app)
        workspace.layoutSubtreeIfNeeded()
        let background = try tab(sourceB, in: workspace)
        let start = tabPoint(background)
        let outside = try tabPoint(tab(settings, in: workspace))
        try middleGesture(down: start, moves: [], up: start, window: window, app: app, expected: background, button: 4)
        try check(workspace.baseTabLayout.focused == .right, "Side mouse button moved workspace focus")
        try middleGesture(down: start, moves: [outside, start], up: start, window: window, app: app, expected: background)
        try check(workspace.activeBaseTab(in: .left) == sourceA && workspace.activeBaseTab(in: .right) == settings &&
                  workspace.baseTabLayout.group(owning: sourceB) == .left &&
                  workspace.baseTabLayout.focused == (previous ? .right : .left),
                  "Canceled middle press did not focus only its grid, or changed the selected content")
        try commandW(app)
        try check((workspace.baseTabLayout.group(owning: sourceA) != nil) == previous &&
                  (workspace.baseTabLayout.group(owning: settings) == nil) == previous,
                  "Command-W after an aborted middle gesture chose the wrong previously active tab")
        if !previous {
            try tab(settings, in: workspace).performClick(nil)
            try commandW(app)
            workspace.onRow?(SidebarRow(title: document.lastPathComponent, path: alpha))
            try await until("source A restored for independent grid check") {
                workspace.baseTabLayout.group(owning: sourceA) == .left
            }
        }

        workspace.layoutSubtreeIfNeeded()
        let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil)
        try drop(alpha, at: bottom, in: workspace, destination: .edge(.bottom))
        try await until("independent PDF A loaded") { docks.preview(for: alpha)?.pageCount == 1 }
        let aPreview = try need(docks.preview(for: alpha), "Independent PDF A absent")
        let group = try need(docks.layoutState?.group(containing: alpha), "No independent group")
        try drop(beta, at: tabPoint(aPreview), in: workspace, destination: .dock(id: group.id, index: nil))
        try await until("independent PDF B loaded") { docks.preview(for: beta)?.pageCount == 2 }
        try tab(alpha, in: workspace).performClick(nil)
        try tab(sourceA, in: workspace).performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let bPDF = try tab(beta, in: workspace)
        let target = tabPoint(bPDF)
        try middleGesture(down: target, moves: [], up: target, window: window, app: app, expected: bPDF)
        try check((docks.paths.contains(beta)) == previous && docks.layoutState?.group(id: group.id)?.active == alpha &&
                  workspace.activeBaseTab(in: .left) == sourceA,
                  "Middle release on a docked background tab changed the active document")
        try commandW(app)
        try check((docks.paths.contains(alpha)) == previous &&
                  (workspace.baseTabLayout.group(owning: sourceA) == nil) == previous,
                  "Command-W after a dock middle release did not close the dock's selected PDF")
        print("PASS separate grid focus on middle press without background selection, canceled/accepted keyboard targets (previous=\(previous))")
    }

    private static func tabPoint(_ view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    private static func siblingButton(of tab: PDFDockTab, _ matches: (NSButton) -> Bool) throws -> NSButton {
        try need(tab.superview?.subviews.compactMap { $0 as? NSButton }.first(where: matches), "Missing tab glyph")
    }

    private static func middleGesture(down: CGPoint, moves: [CGPoint], up: CGPoint, window: NSWindow,
                                      app: NSApplication, expected: NSView, button: Int64 = 2) throws {
        let content = try need(window.contentView, "Workspace is not mounted")
        let hitPoint = content.superview?.convert(down, from: nil) ?? down
        let hit = try need(content.hitTest(hitPoint), "No native hit at tab")
        let matches = hit === expected || (!(expected is NSStackView) && hit.isDescendant(of: expected))
        try check(matches, "The event missed the expected native tab control")
        func pointer(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            let native = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 1, clickCount: 1, pressure: 1), "Cannot create pointer event")
            let quartz = try need(native.cgEvent, "No Quartz backing for native pointer")
            quartz.setIntegerValueField(.mouseEventButtonNumber, value: button)
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            let event = try need(NSEvent(cgEvent: quartz), "No window-bound middle event")
            try check(event.buttonNumber == Int(button) && event.window === window, "Mislabeled mouse event")
            return event
        }
        let press = try pointer(.otherMouseDown, down)
        let follow = try moves.map { try pointer(.otherMouseDragged, $0) } + [pointer(.otherMouseUp, up)]
        for event in follow.reversed() { app.postEvent(event, atStart: true) }
        // Hidden windows cannot be WindowServer targets. Dispatch the actual AppKit hit view's responder, and
        // let the same window's event-tracking loop receive the real, button-specific drag and release.
        hit.otherMouseDown(with: press)
        app.discardEvents(matching: [.otherMouseDragged, .otherMouseUp], before: nil)
    }
}
