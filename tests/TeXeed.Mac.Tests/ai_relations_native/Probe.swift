import AppKit

@main @MainActor
private struct Probe {
    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    @MainActor private final class MenuWitness: NSObject, NSMenuDelegate {
        private(set) var opened = false
        func menuWillOpen(_ menu: NSMenu) { opened = true }
        @objc func cancel(_ timer: Timer) { (timer.userInfo as? NSMenu)?.cancelTracking() }
    }

    static let rootGraph = "texeed://ai-relationships/root"
    static let childGraph = "texeed://ai-relationships/child"
    static let missingGraph = "texeed://ai-relationships/missing"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run(app)
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    static func run(_ app: NSApplication) async throws {
        let path = CommandLine.arguments[2]
        let phase = CommandLine.arguments[1]
        let source = WorkspaceView.sourceTabKey(path)
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "live")
        if phase == "--seed" || phase == "--measure" {
            let layout = phase == "--seed" ? WorkspaceTabLayout(
                left: .init(tabs: [source, rootGraph], active: rootGraph),
                right: .init(tabs: [path, childGraph, missingGraph], active: path),
                focused: .left
            ) : WorkspaceTabLayout(
                left: .init(tabs: [source], active: source),
                right: .init(tabs: [path, "texeed://ai/root"], active: "texeed://ai/root"),
                focused: .right
            )
            defaults.set([path: ["baseTabs": try JSONEncoder().encode(layout), "tabs": [path], "active": path]],
                         forKey: "projectViews")
        }
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [URL(fileURLWithPath: path)])
        let window = try await component("project opened") { app.windows.first { $0.representedURL?.lastPathComponent == "Main.tex" } }
        window.setContentSize(NSSize(width: 1280, height: 795))
        let workspace = try require(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "no workspace")
        if phase == "--measure" {
            try await measureRelationship(in: workspace)
            return
        }
        let expectedLeft = phase == "--seed" ? rootGraph : source
        do {
            try await until("foreground and background slots restored from isolated project state") {
                workspace.activeBaseTab(in: .left) == expectedLeft &&
                    workspace.activeBaseTab(in: .right) == path && workspace.baseTabLayout.focused == (phase == "--seed" ? .left : .right) &&
                    workspace.baseTabLayout.group(owning: rootGraph) == .left &&
                    workspace.baseTabLayout.group(owning: childGraph) == .right &&
                    workspace.baseTabLayout.group(owning: missingGraph) == nil &&
                    workspace.pdfPreview(in: .right).pageCount == 3
            }
        } catch {
            print("Current layout: \(workspace.baseTabLayout), saved: \(String(describing: libraryLayout(defaults, path)))")
            print("PDF pages in left and right: \(workspace.pdfPreview(in: .left).pageCount), \(workspace.pdfPreview(in: .right).pageCount)")
            throw error
        }
        if phase == "--seed" {
            let canvas = try await visibleGraph("父会话 ROOT", in: workspace)
            try check(pdfStatusVisible(in: workspace), "visible PDF lost status when the other group showed the graph")
            canvas.mouseDown(with: mouse(at: nodePoint(0), view: canvas, clicks: 1, in: window))
            try check(window.firstResponder === canvas, "graph did not receive keyboard focus after selecting a node")
            try clickTab(source, in: workspace)
            try check(canvas.isHiddenOrHasHiddenAncestor && window.firstResponder !== canvas,
                      "inactive left graph retained visible content or keyboard focus")
            try clickTab(path, in: workspace)
            try check(workspace.baseTabLayout.focused == .right, "PDF did not take focus before closing")
            try await until("view snapshot written") {
                libraryLayout(defaults, path)?.focused == .right && libraryLayout(defaults, path)?.left.active == source
            }
            defaults.synchronize()
            print("PASS existing relationship restored in left foreground and right background with real PDF and status")
        } else {
            try check(views(workspace).allSatisfy { $0.accessibilityIdentifier() != "TeXeed.AIConversationGraph.Canvas" ||
                $0.isHiddenOrHasHiddenAncestor }, "reopening mounted an inactive graph in front of the PDF")
            try check(pdfStatusVisible(in: workspace), "reopening PDF lost its status")
            try clickTab(childGraph, in: workspace)
            let canvas = try await visibleGraph("子会话 CHILD", in: workspace)
            try check(workspace.pdfPreview(in: .right).isHiddenOrHasHiddenAncestor && !pdfStatusVisible(in: workspace),
                      "background PDF or status remained visible under the graph")
            canvas.mouseDown(with: mouse(at: nodePoint(1), view: canvas, clicks: 1, in: window))
            try clickTab(path, in: workspace)
            try check(canvas.isHiddenOrHasHiddenAncestor && window.firstResponder !== canvas && pdfStatusVisible(in: workspace),
                      "background graph retained focus or displaced the PDF status")
            try clickTab(childGraph, in: workspace)
            try clickTab(rootGraph, in: workspace)
            let rootCanvas = try await visibleGraph("父会话 ROOT", in: workspace)
            try openHistory()
            let history = try await component("history tab") {
                views(workspace).compactMap { $0 as? AIHistoryView }.first { !$0.isHiddenOrHasHiddenAncestor }
            }
            let title = try await component("rename child through the native AI history") {
                views(history).compactMap { $0 as? NSButton }.first { $0.title == "子会话 CHILD" && $0.identifier?.rawValue == "child" }
            }
            title.mouseDown(with: mouse(at: NSPoint(x: title.bounds.midX, y: title.bounds.midY), view: title, clicks: 2, in: window))
            let input = try await component("title editor") {
                views(history).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "AI 对话标题" }
            }
            if let editor = input.currentEditor() { editor.string = "子会话 已改名" }
            input.stringValue = "子会话 已改名"
            let accept = try require(views(history).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "提交标题" },
                                     "no rename confirmation")
            accept.performClick(nil)
            try await until("history rename updates the current graph in place") {
                let target = nodePoint(1)
                rootCanvas.mouseDown(with: mouse(at: target, view: rootCanvas, clicks: 1, in: window))
                return rootCanvas.accessibilityValue() as? String == "子会话 已改名"
            }
            try check(!rootCanvas.isHiddenOrHasHiddenAncestor, "history action replaced the graph in the other group")
            try check(canvas.isHiddenOrHasHiddenAncestor, "history did not hide the right relationship")
            rootCanvas.mouseDown(with: mouse(at: nodePoint(1), view: rootCanvas, clicks: 2, in: window))
            let conversation = "texeed://ai/child"
            try await until("double-click opens exact conversation and restores its separate draft") {
                let pane = views(workspace).compactMap { $0 as? AIWorkspaceView }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AIConversation.child" && !$0.isHiddenOrHasHiddenAncestor
                }
                return workspace.baseTabLayout[workspace.baseTabLayout.focused].active == conversation &&
                    views(pane).compactMap { $0 as? NSTextView }.contains { $0.isEditable && $0.string == "子会话草稿 C-29" }
            }
            print("PASS fresh process restored PDF focus, switches hid background pages/status, history renamed live graph, double-click retained conversation draft")
            try await verifyToolbar(in: workspace)
        }
    }

    struct Sample: Encodable {
        let synchronousMilliseconds: Double
        let heapBytesAtSettling: Int
        let visibleViews: Int
        let visibleControls: Int
        let retainedGraphs: Int
    }

    static func measureRelationship(in workspace: WorkspaceView) async throws {
        let root = try await component("root conversation for measurement") { conversation("root", in: workspace) }
        let trigger = try await component("relationship button for measurement") {
            views(root).compactMap { $0 as? NSButton }.first { $0.toolTip == "会话关系" && $0.isEnabled }
        }
        let action = try require(trigger.action, "relationship button has no action")
        let clock = ContinuousClock()
        func heap() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return Int(statistics.size_in_use)
        }
        var samples: [Sample] = []
        for index in 0..<9 {
            try clickTab("texeed://ai/root", in: workspace)
            try await Task.sleep(for: .milliseconds(150))
            let before = heap()
            let start = clock.now
            try check(NSApp.sendAction(action, to: trigger.target, from: trigger), "could not open the relationship tab")
            workspace.layoutSubtreeIfNeeded()
            let duration = start.duration(to: clock.now).components
            try await Task.sleep(for: .milliseconds(500))
            let hosted = views(workspace)
            let graphs = hosted.filter { $0.accessibilityIdentifier() == "TeXeed.AIConversationGraph" }
            try check(graphs.contains { !$0.isHiddenOrHasHiddenAncestor }, "relationship graph was not visible")
            let milliseconds = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
            if index >= 2 {
                let visible = hosted.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                samples.append(Sample(synchronousMilliseconds: milliseconds, heapBytesAtSettling: heap() - before,
                                      visibleViews: visible.count, visibleControls: visible.filter { $0 is NSControl }.count,
                                      retainedGraphs: graphs.count))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(decoding: try encoder.encode(samples), as: UTF8.self))
    }

    static func verifyToolbar(in workspace: WorkspaceView) async throws {
        let child = try await component("visible child conversation") { conversation("child", in: workspace) }
        let childButtons = try toolbarButtons(child)
        try check(childButtons.up.isEnabled && !childButtons.down.isEnabled, "leaf must enable upstream and disable downstream")
        childButtons.up.performClick(nil)
        let root = try await component("upstream toolbar opens its source") { conversation("root", in: workspace) }
        let rootButtons = try toolbarButtons(root)
        try await until("root disables upstream and enables downstream") { !rootButtons.up.isEnabled && rootButtons.down.isEnabled }
        let source = try await component("upstream selects the actual answer source") {
            views(root).compactMap { $0 as? NSTextView }.first { field in
                let range = field.selectedRange()
                guard range.length > 0, NSMaxRange(range) <= field.string.utf16.count else { return false }
                return (field.string as NSString).substring(with: range) == "Parent answer source marker 483."
            }
        }
        let window = try require(source.window, "upstream reader did not mount in a window")
        let scroll = try require(source.enclosingScrollView, "upstream reader has no viewport")
        let screenRect = source.firstRect(forCharacterRange: source.selectedRange(), actualRange: nil)
        let paragraph = source.convert(window.convertFromScreen(screenRect), from: nil)
        let viewport = source.convert(scroll.contentView.bounds, from: scroll.contentView)
        try check(abs(paragraph.midY - viewport.midY) < 2 && viewport.minY > 0, "upstream quote was not centered in the reader")
        print("Source quote relative Y: \(paragraph.midY - viewport.minY) of \(viewport.height) pt")
        try check(views(root).compactMap { $0 as? NSTextView }.contains { $0.isEditable && $0.string == "父会话草稿 R-17" },
                  "upstream navigation lost the parent draft")
        let menu = try require(rootButtons.down.menu, "downstream has no popup menu")
        try check(menu.items.map(\.title) == ["子会话 已改名"], "one child must still be an explicit renamed menu option")
        let witness = MenuWitness()
        menu.delegate = witness
        let cancel = Timer(timeInterval: 0.25, target: witness, selector: #selector(MenuWitness.cancel(_:)), userInfo: menu, repeats: false)
        RunLoop.main.add(cancel, forMode: .eventTracking)
        RunLoop.main.add(cancel, forMode: .common)
        rootButtons.down.performClick(nil)
        cancel.invalidate()
        try check(witness.opened, "the native popup did not enter menu tracking")
        try check(conversation("root", in: workspace) === root, "clicking downstream alone switched the conversation")
        let choice = try require(menu.items.first, "child disappeared from the menu")
        let action = try require(choice.action, "child menu action missing")
        try check(NSApp.sendAction(action, to: choice.target, from: choice), "child menu did not dispatch")
        try await until("selecting the sole menu choice opens its own conversation") { conversation("child", in: workspace) === child }
        print("PASS actual toolbar upstream source selection and explicit single downstream menu choice")
    }

    static func toolbarButtons(_ pane: AIWorkspaceView) throws -> (up: NSButton, down: NSButton) {
        let toolbar = try require(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AIBranchToolbar" }, "missing toolbar")
        let buttons = views(toolbar).compactMap { $0 as? NSButton }
        let shown = buttons.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title)
        try check(shown == ["↑ 上游会话", "↓ 下游会话", "会话关系"], "unexpected toolbar buttons: \(shown)")
        let up = try require(buttons.first { $0.title == "↑ 上游会话" }, "missing upstream button")
        let down = try require(buttons.first { $0.title == "↓ 下游会话" }, "missing downstream button")
        return (up, down)
    }

    static func conversation(_ id: String, in workspace: WorkspaceView) -> AIWorkspaceView? {
        views(workspace).compactMap { $0 as? AIWorkspaceView }.first {
            $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    static func nodePoint(_ index: Int) -> NSPoint { NSPoint(x: 222 + 42 * index, y: 51 + 78 * index) }

    static func pdfStatusVisible(in workspace: WorkspaceView) -> Bool {
        views(workspace).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "3 页 · PDFKit" && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    static func libraryLayout(_ defaults: UserDefaults, _ path: String) -> WorkspaceTabLayout? {
        guard let item = defaults.dictionary(forKey: "projectViews")?[path] as? [String: Any],
              let data = item["baseTabs"] as? Data else { return nil }
        return try? JSONDecoder().decode(WorkspaceTabLayout.self, from: data)
    }

    static func visibleGraph(_ title: String, in workspace: WorkspaceView) async throws -> NSView {
        try await component("visible graph \(title)") {
            views(workspace).first {
                $0.accessibilityIdentifier() == "TeXeed.AIConversationGraph.Canvas" &&
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityValue() as? String == title
            }
        }
    }

    static func clickTab(_ key: String, in workspace: WorkspaceView) throws {
        let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor },
                              "missing workspace tab \(key)")
        tab.performClick(nil)
    }

    static func openHistory() throws {
        let ai = NSApp.mainMenu?.item(withTitle: "AI")?.submenu
        let item = try require(ai?.item(withTitle: "AI 历史")?.submenu?.item(withTitle: "管理 AI 会话历史"), "missing manage history menu")
        let action = try require(item.action, "no manage history action")
        try check(NSApp.sendAction(action, to: item.target, from: item), "menu did not dispatch")
    }

    static func mouse(at point: NSPoint, view: NSView, clicks: Int, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
                           timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                           clickCount: clicks, pressure: 1)!
    }

    static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func until(_ name: String, _ condition: () -> Bool) async throws {
        _ = try await component(name) { condition() ? true : nil }
    }

    static func component<T>(_ name: String, _ value: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("timed out: " + name)
    }
}
