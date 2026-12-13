import AppKit
import Darwin
import PDFKit

@MainActor final class HiddenDockWindow: TeXeedWindow {
    var allowsBackgroundOrdering = false
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if allowsBackgroundOrdering { super.order(place, relativeTo: otherWin) }
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsBackgroundOrdering ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

@main @MainActor struct DockFocusProbe {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                try await run(app)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = HiddenDockWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1500, height: 960),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        // This fixture starts with the two desktop grids, independent of host display size.
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.setContentSize(NSSize(width: 1500, height: 960))
        let document = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL.resolvingSymlinksInPath()
        let path = document.path
        let original = try Data(contentsOf: document)
        let mtime = try document.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let arguments = CommandLine.arguments
        let needsWindow = arguments.contains("--tab-context-focus") || arguments.contains("--layout-marking")
        if needsWindow {
            window.alphaValue = 0
            window.allowsBackgroundOrdering = true
            window.setFrameOrigin(NSPoint(x: -30000, y: 40))
            window.orderBack(nil)
        }
        delegate.application(app, open: [document])
        try await until("first source file") { window.representedURL?.path == path }
        let workspace = try need(walk(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Workspace missing")
        #if LOCAL_SPLITS
        workspace.additionalDocks.dragModifiers = { [.shift] }
        #endif
        let docks = workspace.additionalDocks
        let settings = "texeed://ai-settings"

        if let mode = arguments.first(where: { $0.hasPrefix("--layout-") }) {
            try await checkPDFOnlyLayout(mode, previous: arguments.contains("--previous"), document: document,
                                         workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains("--tab-context-focus") {
            try await checkTabContextFocus(previous: arguments.contains("--previous"),
                                           keepsClickedGrid: arguments.contains("--context-keeps-grid"), document: document,
                                            workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains("--tab-grip") {
            try await checkTabGrip(previous: arguments.contains("--previous"), document: document,
                                   workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains("--middle-focus") {
            try await checkMiddleGridFocus(previous: arguments.contains("--previous"), document: document,
                                           workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains("--middle-close") {
            try await checkMiddleClose(previous: arguments.contains("--previous"), document: document,
                                       workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains(where: { $0.contains("sole-") }) {
            try await checkSingleTab(path, fromDock: arguments.contains(where: { $0.hasSuffix("sole-dock") }),
                                     previous: arguments.contains(where: { $0.hasPrefix("--previous") }),
                                     workspace: workspace, window: window, app: app, delegate: delegate)
        } else if arguments.contains("--reopen") {
            try await until("persisted settings and independent PDF") {
                workspace.activeBaseTab(in: .right) == settings && docks.preview(for: path)?.pageCount == 1
            }
            try commandW(app)
            try check(!docks.paths.contains(path) && workspace.activeBaseTab(in: .right) == settings,
                      "Reopening did not restore the extra grid's focus")
            print("PASS reopened project retained the focused PDF and left AI Settings open")
        } else {
            try await compile(path, pages: 1, workspace: workspace, app: app, delegate: delegate)
            let second = document.deletingLastPathComponent().appendingPathComponent("article-beta.tex").path
            if arguments.contains("--flows") {
                workspace.onOpenAsEntry?(second)
                try await compile(second, pages: 2, workspace: workspace, app: app, delegate: delegate)
            }
            try await openSettings(workspace, app: app)
            let wizard = try need(button("新建连接向导", in: workspace), "Settings wizard button missing")
            wizard.performClick(nil)
            try check(button("返回连接列表", in: workspace) != nil, "Settings wizard did not open")
            workspace.layoutSubtreeIfNeeded()

            let target = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 4), to: nil)
            let heapBefore = heapInUse()
            let started = ContinuousClock.now
            try drop(path, at: target, in: workspace, destination: .edge(.bottom))
            let dropMilliseconds = milliseconds(since: started)
            try await until("PDF newly docked") { docks.selectedPath == path && docks.preview(for: path)?.pageCount == 1 }
            try check(workspace.activeBaseTab(in: .right) == settings && button("返回连接列表", in: workspace) != nil,
                      "Docking did not retain the settings wizard in its original pane")
            let docked = try need(docks.preview(for: path), "Docked PDF missing")
            try check(!docked.isHiddenOrHasHiddenAncestor && !docked.visibleRect.isEmpty, "Docked PDF was not visible")
            let controls = walk(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            try await Task.sleep(for: .milliseconds(380))
            workspace.layoutSubtreeIfNeeded()
            let settled = milliseconds(since: started)
            let heapDelta = heapInUse() - heapBefore
            print("AFTER DROP dockSelected=\(docks.selectedPath == path) baseFocused=\(workspace.activeBaseTab(in: workspace.baseTabLayout.focused) ?? "nil") controls=\(controls)")

            if arguments.contains("--persist") {
                let group = try need(docks.layoutState?.group(containing: path), "No saved group for PDF")
                try await until("focused dock saved after layout") {
                    let views = UserDefaults.standard.dictionary(forKey: "projectViews")
                    let snapshot = views?[path] as? [String: Any]
                    return snapshot?["focusedPDFDock"] as? String == group.id
                }
                print("PASS focused PDF grid ID was saved")
            } else if arguments.contains("--flows") {
                try await checkFlows(path, second: second, workspace: workspace, app: app)
            } else {
                let viaButton = arguments.contains("--close-button")
                let closeButton: NSButton? = if viaButton {
                    try need(try tab(path, in: workspace).superview?.subviews.compactMap { $0 as? NSButton }
                        .first { $0.toolTip == "关闭预览" }, "Dock close button missing")
                } else { nil }
                let closeHeap = heapInUse()
                let closeStart = ContinuousClock.now
                if let closeButton, let action = closeButton.action {
                    try check(app.sendAction(action, to: closeButton.target, from: closeButton), "Dock close button did not dispatch")
                } else {
                    try commandW(app)
                }
                workspace.layoutSubtreeIfNeeded()
                let closeMs = milliseconds(since: closeStart)
                let closeHeapChange = heapInUse() - closeHeap
                let closeControls = walk(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                let settingsRetained = workspace.baseTabLayout.group(owning: settings) != nil
                let pdfRetained = docks.paths.contains(path)
                let baseline = arguments.contains("--previous")
                print("AFTER CMD-W AISettingsRetained=\(settingsRetained) PDFRetained=\(pdfRetained)")
                try check(settingsRetained != baseline && pdfRetained == baseline, "Unexpected close target")
                if !baseline {
                    try check(button("返回连接列表", in: workspace) != nil, "Closing PDF lost the open AI Settings wizard")
                    if !viaButton {
                        let source = WorkspaceView.sourceTabKey(path)
                        try check(workspace.activeBaseTab(in: .left) == source && workspace.baseTabLayout.focused == .left,
                                  "Closing the last extra tab did not return focus to the left base pane")
                    }
                }
                let values: [String: Any] = ["dropMs": dropMilliseconds, "settledMs": settled,
                                             "heapChange": heapDelta, "controls": controls, "closeMs": closeMs,
                                             "closeHeapChange": closeHeapChange, "controlsAfterClose": closeControls,
                                             "settingsRetained": settingsRetained, "pdfRetained": pdfRetained]
                let json = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
                try json.write(to: document.deletingLastPathComponent().appendingPathComponent("focus.json"))
            }
        }
        let content = try Data(contentsOf: document)
        let modified = try document.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if arguments.contains("--layout-save-pdf") && !arguments.contains("--previous") {
            try check(content != original && modified != mtime, "Explicit save did not write the source")
        } else {
            try check(content == original && modified == mtime, "Source bytes or timestamp changed")
        }
        let finalForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let transparentOffscreen = needsWindow && window.alphaValue == 0 &&
            NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) }
        try check(!app.isActive && (!window.isVisible || transparentOffscreen) &&
                  finalForeground != ProcessInfo.processInfo.processIdentifier, "Probe took over the foreground")
        if finalForeground != foreground { print("System foreground changed while the probe remained hidden") }
    }

    static func checkFlows(_ first: String, second: String, workspace: WorkspaceView, app: NSApplication) async throws {
        let docks = workspace.additionalDocks
        let settings = "texeed://ai-settings"
        let firstSource = WorkspaceView.sourceTabKey(first)
        let docked = try need(docks.preview(for: first), "First PDF missing")
        let firstGroup = try need(docks.layoutState?.group(containing: first), "First dock missing")

        try tab(settings, in: workspace).performClick(nil)
        try commandW(app)
        try check(docks.paths == [first] && workspace.baseTabLayout.group(owning: settings) == nil,
                  "Clicking AI Settings did not make it the close target")
        try trigger("AI", "AI 设置", app: app)
        try await until("reopened AI Settings wizard in the right pane") {
            workspace.activeBaseTab(in: .right) == settings && button("返回连接列表", in: workspace) != nil
        }

        let target = docked.convert(CGPoint(x: docked.bounds.midX, y: docked.bounds.midY), to: nil)
        try drop(second, at: target, in: workspace, destination: .dock(id: firstGroup.id, index: nil))
        try await until("second PDF visible in the common group") {
            docks.layoutState?.group(id: firstGroup.id)?.active == second && docks.preview(for: second)?.pageCount == 2
        }
        try commandW(app)
        try check(docks.layoutState?.group(id: firstGroup.id)?.active == first && workspace.activeBaseTab(in: .right) == settings,
                  "Closing in a populated dock did not retain its adjacent active PDF")
        try await until("first PDF reappeared") { !docked.isHiddenOrHasHiddenAncestor && !docked.visibleRect.isEmpty }

        try tab(settings, in: workspace).performClick(nil)
        let dockHost = try need(docked.superview, "PDF dock host missing")
        let count = try need(walk(dockHost).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "TeXeed.PDF.Total" && !$0.isHiddenOrHasHiddenAncestor },
                             "PDF status label missing")
        try clickPDFPaneLabel(count)
        try commandW(app)
        try check(docks.paths.isEmpty && workspace.activeBaseTab(in: .right) == settings && workspace.baseTabLayout.focused == .left,
                  "Clicking the currently displayed separate PDF did not return its group focus")

        try trigger("排版", "显示项目主文件预览", app: app)
        try await until("first base PDF reopened") { workspace.baseTabLayout.group(owning: first) != nil }
        try tab(settings, in: workspace).performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let bottom = docks.convert(CGPoint(x: docks.bounds.midX, y: docks.bounds.minY + 4), to: nil)
        try drop(first, at: bottom, in: workspace, destination: .edge(.bottom))
        try await until("first independent PDF remounted") { docks.preview(for: first)?.pageCount == 1 }
        try tab(firstSource, in: workspace).performClick(nil)
        let sourceEditor = workspace.sourceEditor(in: .left)
        let input = try need(walk(sourceEditor).compactMap { $0 as? NSTextView }.first { $0.isEditable },
                             "Source editor missing")
        let draft = "% preserve unsaved source when the PDF returns\n"
        input.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        let sourceCenter = sourceEditor.convert(CGPoint(x: sourceEditor.bounds.midX, y: sourceEditor.bounds.midY), to: nil)
        try drop(first, at: sourceCenter, in: workspace, destination: .base(group: .left, index: nil, split: false))
        try check(docks.paths.isEmpty && workspace.activeBaseTab(in: .left) == first && workspace.baseTabLayout.focused == .left,
                  "Returning the PDF to its base grid did not move its focus")
        let beforeClose = workspace.baseTabLayout.left.tabs
        let closingIndex = try need(beforeClose.firstIndex(of: first), "Returned PDF missing from its base strip")
        let neighbors = beforeClose.filter { $0 != first }
        let next = neighbors[min(closingIndex, neighbors.count - 1)]
        try commandW(app)
        try check(workspace.baseTabLayout.group(owning: first) == nil &&
                  workspace.activeBaseTab(in: .left) == next && workspace.activeBaseTab(in: .right) == settings,
                  "Closing the returned PDF lost a different tab or its adjacent selection")
        try tab(firstSource, in: workspace).performClick(nil)
        try check(sourceEditor.text.hasPrefix(draft), "Closing the returned PDF lost the unsaved source draft")
        print("PASS explicit settings click, existing-grid drop, adjacent fallback, dock footer click, and return to base")
    }

    static func compile(_ path: String, pages: Int, workspace: WorkspaceView, app: NSApplication, delegate: AppDelegate) async throws {
        let build = try need(app.mainMenu?.item(withTitle: "排版")?.submenu?.item(withTitle: "编译文档"), "Build menu missing")
        try await until("real PDF header, fully open") {
            (try? tab(path, in: workspace)) != nil && delegate.validateMenuItem(build)
        }
        try tab(path, in: workspace).performClick(nil)
        workspace.onBuild?()
        try await until("compiled PDF \(pages) page(s)") { workspace.preview.pageCount == pages }
    }

    static func openSettings(_ workspace: WorkspaceView, app: NSApplication) async throws {
        try trigger("AI", "AI 设置", app: app)
        try await until("AI Settings selected and loaded") {
            workspace.activeBaseTab(in: .right) == "texeed://ai-settings" && button("新建连接向导", in: workspace) != nil
        }
    }

    static func trigger(_ menu: String, _ title: String, app: NSApplication) throws {
        let item = try need(app.mainMenu?.item(withTitle: menu)?.submenu?.item(withTitle: title), "Missing menu item " + title)
        let action = try need(item.action, "Missing menu action " + title)
        try check(app.sendAction(action, to: item.target, from: item), "Menu did not launch " + title)
    }

    static func clickPDFPaneLabel(_ label: NSTextField) throws {
        let window = try need(label.window, "PDF footer has no window")
        let point = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil)
        let content = try need(window.contentView, "PDF window content missing")
        let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        try check(hit === label || hit === label.superview, "PDF footer click is outside the mounted pane")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: 0), "Could not create PDF footer click")
            window.sendEvent(event)
        }
    }

    static func commandW(_ app: NSApplication) throws {
        let menu = try need(app.mainMenu?.item(withTitle: "文件")?.submenu, "File menu missing")
        let closeItem = try need(menu.item(withTitle: "关闭当前标签"), "Close menu missing")
        let quartz = try need(CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: true), "No Quartz keyboard event")
        quartz.flags = .maskCommand
        let key = try need(NSEvent(cgEvent: quartz), "No native key event")
        app.mainMenu?.update()
        menu.update()
        try check(closeItem.isEnabled && app.mainMenu?.performKeyEquivalent(with: key) == true, "Command-W was not dispatched")
    }

    static func drop(_ path: String, at point: CGPoint, in workspace: WorkspaceView, destination: AdditionalPDFDocks.Destination) throws {
        workspace.layoutSubtreeIfNeeded()
        let docks = workspace.additionalDocks
        let drag = DockDrag(source: try tab(path, in: workspace), point: point)
        #if LOCAL_SPLITS
        let savedModifiers = docks.dragModifiers
        defer { docks.dragModifiers = savedModifiers }
        if case .edge = destination { docks.dragModifiers = { [.shift] } }
        else { docks.dragModifiers = { [] } }
        #endif
        let actual = docks.destination(for: path, at: drag.draggingLocation)?.destination
        try check(actual == destination, "Expected \(destination), saw \(String(describing: actual))")
        try check(docks.draggingEntered(drag) == .move && docks.performDragOperation(drag), "Registered destination rejected the tab")
        workspace.layoutSubtreeIfNeeded()
    }

    static func tab(_ key: String, in workspace: WorkspaceView) throws -> PDFDockTab {
        try need(walk(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor },
                 "No visible tab for " + key)
    }

    static func button(_ title: String, in workspace: WorkspaceView) -> NSButton? {
        walk(workspace).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func need<T>(_ object: T?, _ label: String) throws -> T {
        guard let object else { throw Failure(description: label) }
        return object
    }

    static func heapInUse() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    static func until(_ label: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<320 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        throw Failure(description: "Timed out: \(label)")
    }
    static func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        if try !value() { throw Failure(description: label) }
    }
    static func walk(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { walk($0) }
    }
}
