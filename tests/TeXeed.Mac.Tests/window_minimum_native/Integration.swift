import AppKit
import Darwin

@MainActor private final class MinimumTestWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    var pointer = NSPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    override func center() { setFrameOrigin(NSPoint(x: -4500, y: 100)) }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum MinimumWindowTest {
    private struct Failure: LocalizedError { var errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let output = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let initial = NSRect(x: -4500, y: 100, width: 1040, height: 643)
        let window = MinimumTestWindow(contentRect: initial, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                       backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        let recents = (1...10).map { "/minimum-test/ResearchNote \($0)/main.tex" }
        UserDefaults.standard.setVolatileDomain(["live": false, "recentProjects": recents], forName: UserDefaults.argumentDomain)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.setFrameAutosaveName("")
        defer { window.orderOut(nil) }
        try check(window.minSize == NSSize(width: 280, height: 320), "Incorrect application frame minimum")
        let root = try need(window.contentView, "Content view missing")
        let welcome = try need(views(root).compactMap { $0 as? WelcomeView }.first, "Welcome view missing")
        let workspace = try need(views(root).compactMap { $0 as? WorkspaceView }.first, "Workspace missing")
        let file = try need(ProcessInfo.processInfo.environment["TEXEED_MINIMUM_PROJECT"], "Test project missing")

        func setOuter(_ width: CGFloat, _ height: CGFloat) {
            window.setFrame(NSRect(x: -4500, y: 100, width: width, height: height), display: true)
            root.layoutSubtreeIfNeeded()
        }

        func button(_ title: String, in parent: NSView) throws -> NSButton {
            try need(views(parent).compactMap { $0 as? NSButton }.first { $0.title == title }, "Missing \(title)")
        }

        func assertWholeButton(_ button: NSButton) throws {
            let visible = visibleRect(button, relativeTo: root)
            try check(visible.size == button.bounds.size, "Button clipped: \(button.title), available \(visible)")
        }

        var eventNumber = 0
        func click(_ control: NSView) throws {
            let rect = visibleRect(control, relativeTo: root)
            try check(!rect.isEmpty, "Click target is outside the window")
            let point = root.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let local = root.superview?.convert(point, from: nil) ?? point
            let target = root.hitTest(local)
            try check(target === control || target?.isDescendant(of: control) == true, "Click hits another view")
            window.pointer = point
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                eventNumber += 1
                return try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1),
                    "Cannot dispatch mouse event")
            }
            app.postEvent(try event(.leftMouseUp), atStart: true)
            app.sendEvent(try event(.leftMouseDown))
            while let pending = app.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                app.sendEvent(pending)
            }
            root.layoutSubtreeIfNeeded()
        }

        setOuter(750, 430)
        var descriptor = window.frameDescriptor.split(separator: " ").map(String.init)
        try check(descriptor.count >= 4, "Cannot read the saved AppKit window frame")
        descriptor[2] = "265"
        descriptor[3] = "305"
        window.setFrame(from: descriptor.joined(separator: " "))
        root.layoutSubtreeIfNeeded()
        try check(window.frame.size == window.minSize, "Frame restore did not clamp to 280 × 320: \(window.frame)")
        let restored = window.frame.size
        let pager = try need(views(welcome).compactMap { $0 as? NSSegmentedControl }.first, "Welcome pager missing")
        let recentList = try need(views(welcome).compactMap { $0 as? NSScrollView }
            .first { $0.accessibilityLabel() == "最近打开的项目" }, "Recent list missing")
        let tutorial = try need(views(welcome).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "LaTeX 教程" }?.enclosingScrollView, "Tutorial missing")
        let titles = ["打开文档", "新建文档", "AI 设置", "打开示例"]
        let sizes: [CGFloat] = [320, 480]
        var stages = [[String: Any]]()
        for height in sizes {
            setOuter(280, height)
            let buttons = try titles.map { try button($0, in: welcome) }
            for control in buttons { try assertWholeButton(control) }
            try check(visibleRect(recentList, relativeTo: root).height >= 40, "Recent viewport is too short")
            let firstRow = buttons.prefix(3).map { $0.convert($0.bounds, to: welcome) }
            try check(firstRow.allSatisfy { $0.minY == firstRow[0].minY }, "Primary actions no longer share a row")
            let example = buttons[3].convert(buttons[3].bounds, to: welcome)
            try check(example.minY >= firstRow[0].maxY, "Example overlaps the primary actions")
            let listHeight = visibleRect(recentList, relativeTo: root).height
            let openAI = try button("AI 设置", in: welcome)
            try click(openAI)
            let back = try button("← 返回欢迎页", in: root)
            try assertWholeButton(back)
            try click(back)
            try check(!welcome.isHiddenOrHasHiddenAncestor, "Returning from AI settings did not restore welcome")
            let pagerRect = visibleRect(pager, relativeTo: root)
            try check(!pagerRect.isEmpty, "Welcome pager inaccessible")
            pager.selectedSegment = 1
            if let action = pager.action { _ = app.sendAction(action, to: pager.target, from: pager) }
            root.layoutSubtreeIfNeeded()
            try check(visibleRect(tutorial, relativeTo: root).height > 0, "Tutorial not reachable")
            pager.selectedSegment = 0
            if let action = pager.action { _ = app.sendAction(action, to: pager.target, from: pager) }
            root.layoutSubtreeIfNeeded()
            stages.append(["windowHeight": height, "recentHeight": listHeight,
                           "buttons": buttons.map { $0.bounds.width }, "tutorialAndSettingsReturn": true])
        }

        setOuter(280, 320)
        delegate.application(app, open: [URL(fileURLWithPath: file)])
        for _ in 0..<250 where window.representedURL?.path != file {
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(window.representedURL?.path == file, "Project did not open from the minimum window")
        try await Task.sleep(for: .milliseconds(60))
        root.layoutSubtreeIfNeeded()
        let outline = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.outline" }, "Outline icon missing")
        let editor = workspace.sourceEditor(in: .left)
        try check(workspace.sidebarVisible && visibleRect(editor, relativeTo: root).isEmpty, "Expanded sidebar should clip the editor at width 280")
        try click(outline)
        try check(!workspace.sidebarVisible && visibleRect(editor, relativeTo: root).width == 238, "Sidebar rail did not recover the editor")
        let viewMenu = try need(app.mainMenu?.item(withTitle: "视图")?.submenu, "View menu missing")
        let workspaceMenu = try need(viewMenu.item(withTitle: "工作区"), "Workspace menu missing")
        let action = try need(workspaceMenu.action, "Workspace menu action missing")
        try check(app.sendAction(action, to: workspaceMenu.target, from: workspaceMenu), "Workspace menu did not dispatch")
        try check(workspace.sidebarVisible, "Workspace menu did not reopen sidebar at minimum width")
        setOuter(700, 675)
        try check(!visibleRect(editor, relativeTo: root).isEmpty, "Widening did not reveal the same source")
        return ["minFrame": [restored.width, restored.height], "welcome": stages, "railAndMenu": true,
                "expandedSidebar": workspace.sidebarVisible, "widenedEditorWidth": visibleRect(editor, relativeTo: root).width]
    }

    private static func visibleRect(_ view: NSView, relativeTo root: NSView) -> NSRect {
        guard !view.isHiddenOrHasHiddenAncestor else { return .zero }
        var visible = root.bounds.intersection(view.convert(view.bounds, to: root))
        var parent = view.superview
        while let ancestor = parent, ancestor !== root {
            visible = visible.intersection(ancestor.convert(ancestor.bounds, to: root))
            parent = ancestor.superview
        }
        return visible.isNull ? .zero : visible
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }

    private static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(errorDescription: message) }
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
