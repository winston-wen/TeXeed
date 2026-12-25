import AppKit

@MainActor private final class TabContextObservation {
    var menu: NSMenu?
    var phase = "before"
    var openedPhase: String?
    var openedAt: ContinuousClock.Instant?
    var focusAtOpen: String?
    var usedFallback = false
    var escapeMethod: String?
    var escape: Timer?
    var fallback: Timer?

    func track(_ menu: NSMenu, focus: String) {
        self.menu = menu
        openedPhase = phase
        openedAt = .now
        focusAtOpen = focus
        let escape = Timer(timeInterval: 0.035, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                if CGPreflightPostEventAccess(),
                   let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false) {
                    self?.escapeMethod = "Quartz process event"
                    down.postToPid(ProcessInfo.processInfo.processIdentifier)
                    up.postToPid(ProcessInfo.processInfo.processIdentifier)
                    return
                }
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                    if NSApp.currentEvent?.type == .keyDown { return }
                    self?.escapeMethod = "AppKit posted event"
                    NSApp.postEvent(event, atStart: true)
                }
            }
        }
        let fallback = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.usedFallback = true
                self?.menu?.cancelTrackingWithoutAnimation()
            }
        }
        self.escape = escape
        self.fallback = fallback
        RunLoop.main.add(escape, forMode: .eventTracking)
        RunLoop.main.add(fallback, forMode: .eventTracking)
    }

    func reset() {
        escape?.invalidate()
        fallback?.invalidate()
        escape = nil
        fallback = nil
        menu = nil
        openedPhase = nil
        openedAt = nil
        focusAtOpen = nil
        usedFallback = false
        escapeMethod = nil
    }
}

extension DockFocusProbe {
    static func checkTabContextFocus(previous: Bool, keepsClickedGrid: Bool, document: URL, workspace: WorkspaceView,
                                     window: NSWindow, app: NSApplication, delegate: AppDelegate) async throws {
        let opensOnPress = previous && !keepsClickedGrid
        let closesSource = !keepsClickedGrid
        let alpha = document.path
        let beta = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex").path
        let source = WorkspaceView.sourceTabKey(alpha)
        let settings = "texeed://ai-settings"
        let permittedTitles = ["全部关闭", "关闭其他标签", "关闭左侧标签", "关闭右侧标签"]
        let docks = workspace.additionalDocks
        let observation = TabContextObservation()
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: nil) { notice in
            MainActor.assumeIsolated {
                guard let menu = notice.object as? NSMenu, menu.items.map(\.title) == permittedTitles else { return }
                observation.track(menu, focus: workspace.baseTabLayout.focused.rawValue)
            }
        }
        defer {
            observation.reset()
            NotificationCenter.default.removeObserver(tracking)
        }

        let live = try need(app.mainMenu?.item(withTitle: "排版")?.submenu?.item(withTitle: "实时预览"),
                            "The fixture has no live preview command")
        _ = delegate.validateMenuItem(live)
        if live.state == .on { try trigger("排版", "实时预览", app: app) }
        _ = delegate.validateMenuItem(live)
        try check(live.state == .off, "The fixture should keep its draft unsaved when tab focus changes")
        try await compile(alpha, pages: 1, workspace: workspace, app: app, delegate: delegate)
        workspace.onOpenAsEntry?(beta)
        try await compile(beta, pages: 2, workspace: workspace, app: app, delegate: delegate)
        try await openSettings(workspace, app: app)
        try tab(source, in: workspace).performClick(nil)
        try await until("same left source and right settings") {
            workspace.activeBaseTab(in: .left) == source && workspace.activeBaseTab(in: .right) == settings &&
                workspace.baseTabLayout.focused == .left
        }
        let staged = "% Right click keeps this source draft\n"
        let input = try need(walk(workspace.sourceEditor(in: .left)).compactMap { $0 as? NSTextView }.first { $0.isEditable },
                             "No editable left source")
        let onDisk = try Data(contentsOf: document)
        input.insertText(staged, replacementRange: NSRange(location: 0, length: 0))
        let variants = [false, true]
        var metrics: [String: Any] = [:]

        func point(_ view: NSView) -> CGPoint {
            view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }

        func visibleControls() -> Int {
            walk(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        func send(_ type: NSEvent.EventType, at location: CGPoint, control: Bool) throws {
            let event = try need(NSEvent.mouseEvent(with: type, location: location, modifierFlags: control ? .control : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "Missing native tab secondary event")
            try check(event.window === window, "Tab secondary event was bound to a different window")
            app.sendEvent(event)
        }

        func secondary(_ key: String, control: Bool) async throws -> (NSMenu, [String: Any]) {
            observation.reset()
            window.contentView?.layoutSubtreeIfNeeded()
            let title = try tab(key, in: workspace)
            let expectedMenu = title.menu
            let location = point(title)
            let content = try need(window.contentView, "Missing tab context host")
            let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
            try check(hit === title || hit?.isDescendant(of: title) == true, "Secondary press missed its tab")
            let controlsBefore = visibleControls()
            let before = heapInUse()
            observation.phase = "press"
            let down = ContinuousClock.now
            try send(control ? .leftMouseDown : .rightMouseDown, at: location, control: control)
            let focusAtDown = workspace.baseTabLayout.focused.rawValue
            let dockAtDown = docks.selectedPath
            let afterDown = ContinuousClock.now
            observation.phase = "release"
            let up = ContinuousClock.now
            try send(control ? .leftMouseUp : .rightMouseUp, at: location, control: control)
            try await until("actual NSMenu tracking for workspace tab") { observation.menu != nil }
            let menu = try need(observation.menu, "The workspace tab opened no menu")
            try check(menu === expectedMenu, "A different menu opened")
            let phase = try need(observation.openedPhase, "No captured menu opening phase")
            let started = try need(observation.openedAt, "Missing recorded start of AppKit tracking")
            let onset = phase == "press" ? down : up
            let duration = onset.duration(to: started).components
            let openMilliseconds = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            let usedFallback = observation.usedFallback
            let escapeMethod = observation.escapeMethod
            if CommandLine.arguments.contains("--require-native-menu-escape") {
                try check(escapeMethod == "Quartz process event" && !usedFallback, "Escape did not cancel native menu tracking")
            }
            try await Task.sleep(for: .milliseconds(410))
            window.contentView?.layoutSubtreeIfNeeded()
            let row: [String: Any] = ["menuOpenedOn": phase, "escapeUsedFallback": usedFallback,
                "escapeMethod": escapeMethod as Any? ?? NSNull(),
                "baseGroupAfterPress": focusAtDown, "visibleDockSelectionAfterPress": dockAtDown as Any? ?? NSNull(),
                "baseGroupAtMenu": observation.focusAtOpen as Any? ?? NSNull(), "menuCommands": menu.items.map(\.title),
                "controlsBefore": controlsBefore, "visibleControls": visibleControls(),
                "pressReturnedMs": Double(down.duration(to: afterDown).components.attoseconds) / 1e15,
                "menuOnsetMs": openMilliseconds, "finishedMs": milliseconds(since: down),
                "netLiveMallocBytes": heapInUse() - before]
            try check(phase == (opensOnPress ? "press" : "release"), "The tab menu opened on the wrong pointer phase")
            print("MENU control=\(control) phase=\(phase) fallback=\(usedFallback) focus=\(focusAtDown)")
            return (menu,row)
        }

        for control in variants {
            try tab(source, in: workspace).performClick(nil)
            try check(window.makeFirstResponder(input), "The original document did not acquire keyboard focus")
            let (_, row) = try await secondary(beta, control: control)
            try check(workspace.activeBaseTab(in: .right) == settings && workspace.activeBaseTab(in: .left) == source &&
                      workspace.baseTabLayout.focused == (keepsClickedGrid ? .right : .left) && window.firstResponder === input,
                      "Secondary press changed the background tab or retained the wrong grid")
            if !opensOnPress {
                try check(row["baseGroupAfterPress"] as? String == "right" &&
                    row["baseGroupAtMenu"] as? String == (keepsClickedGrid ? "right" : "left"),
                    "The clicked grid should receive focus on press before the actual menu opens")
            }
            metrics[control ? "baseControl" : "baseRight"] = row
        }
        try commandW(app)
        try check((workspace.baseTabLayout.group(owning: source) == nil) == closesSource &&
                  (workspace.baseTabLayout.group(owning: settings) == nil) != closesSource,
                  "The real close shortcut chose the unexpected group after context dismissal")
        if closesSource {
            workspace.onRow?(SidebarRow(title: document.lastPathComponent, path: alpha))
            try await until("source reopened after baseline close") { workspace.baseTabLayout.group(owning: source) != nil }
        } else {
            try await openSettings(workspace, app: app)
        }
        try tab(source, in: workspace).performClick(nil)
        if !opensOnPress {
            let button = try need(walk(workspace).compactMap { $0 as? NSButton }
                .first { $0.title == "新建连接向导" && !$0.isHiddenOrHasHiddenAncestor }, "No visible AI settings button")
            try check(window.makeFirstResponder(button), "The non-editor settings control did not acquire keyboard focus")
            let (_, observation) = try await secondary(beta, control: false)
            var row = observation
            row["sameSettingsResponder"] = window.firstResponder === button
            row["baseGroupAfterMenu"] = workspace.baseTabLayout.focused.rawValue
            if !keepsClickedGrid {
                try check(workspace.baseTabLayout.focused == .right && window.firstResponder === button,
                          "The menu did not preserve non-document keyboard focus and the clicked grid")
            }
            metrics["settingsResponder"] = row
            try tab(source, in: workspace).performClick(nil)
        }
        let (range, _) = try await secondary(beta, control: true)
        let oldRight = workspace.baseTabLayout.right.tabs
        let betaIndex = try need(oldRight.firstIndex(of: beta), "Missing PDF in close-range test")
        try check(Array(oldRight.dropFirst(betaIndex + 1)) == [settings], "Settings was not the last tab at the right of the clicked PDF")
        let closeRight = try need(range.item(withTitle: "关闭右侧标签"), "Scope command missing")
        try check(closeRight.isEnabled, "Scope command disabled for a nonempty range")
        range.performActionForItem(at: range.index(of: closeRight))
        try check(workspace.baseTabLayout.right.tabs == Array(oldRight.prefix(betaIndex + 1)) &&
                  workspace.activeBaseTab(in: .left) == source, "Scope command modified the wrong grid or range")

        workspace.layoutSubtreeIfNeeded()
        let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 8), to: nil)
        try drop(alpha, at: bottom, in: workspace, destination: .edge(.bottom))
        try await until("docked PDF A displayed") { docks.preview(for: alpha)?.pageCount == 1 }
        let alphaPreview = try need(docks.preview(for: alpha), "No independently mounted PDF")
        let group = try need(docks.layoutState?.group(containing: alpha), "No independent grid")
        try drop(beta, at: point(alphaPreview), in: workspace, destination: .dock(id: group.id, index: nil))
        try await until("docked PDF B displayed") { docks.preview(for: beta)?.pageCount == 2 }
        try tab(alpha, in: workspace).performClick(nil)
        for control in variants {
            try tab(source, in: workspace).performClick(nil)
            try check(window.makeFirstResponder(input), "The original document did not reacquire keyboard focus")
            let (_, row) = try await secondary(beta, control: control)
            try check(docks.layoutState?.group(id: group.id)?.active == alpha && workspace.activeBaseTab(in: .left) == source &&
                      window.firstResponder === input,
                      "Secondary press changed the independent grid's active tab")
            metrics[control ? "dockControl" : "dockRight"] = row
        }
        try commandW(app)
        try check(docks.paths.contains(alpha) == closesSource && docks.paths.contains(beta) &&
                  (workspace.baseTabLayout.group(owning: source) == nil) == closesSource,
                  "The real close shortcut chose the wrong active tab after independent-grid dismissal")
        if closesSource {
            workspace.onRow?(SidebarRow(title: document.lastPathComponent, path: alpha))
            try await until("reopen the original left draft") { workspace.baseTabLayout.group(owning: source) != nil }
        }
        try check(try workspace.sourceEditor(in: .left).text.hasPrefix(staged) && Data(contentsOf: document) == onDisk,
                  "Closing a tab or moving focus lost or saved the unsent draft")
        metrics["draftPreserved"] = true
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        try data.write(to: document.deletingLastPathComponent().appendingPathComponent("tab-context-focus.json"))
        print("PASS secondary tab menu, focus, dismissal, close shortcut, bulk scope and draft (previous=\(previous), retainsGrid=\(keepsClickedGrid))")
    }
}
