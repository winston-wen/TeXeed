import AppKit
import Darwin

@main @MainActor
private enum SidebarContextProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let output = try await run(app, baseline: CommandLine.arguments.contains("--before"))
                print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: .sortedKeys), as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication, baseline: Bool) async throws -> [String: Any] {
        let size = NSRect(x: 0, y: 0, width: 1040, height: 675)
        let window = TeXeedWindow(contentRect: size, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: size)
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        workspace.restoreSidebar(visible: true, width: 250)
        let margin = String(repeating: "阅读长标题和标记 ", count: 10) + "唯一结尾"
        let large = SidebarRow(title: margin, group: "outline", expanded: true)
        let small = SidebarRow(title: "短标题", indent: 1)
        let panel = try unwrap(views(in: workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" },
                               "Missing sidebar panel")
        let table = try unwrap(views(in: panel).compactMap { $0 as? NSTableView }.first, "Missing sidebar table")
        var clicks: [SidebarRow] = []
        workspace.onRow = { clicks.append($0) }

        func point(at row: Int) -> CGPoint {
            table.convert(CGPoint(x: 75, y: table.rect(ofRow: row).midY), to: nil)
        }

        func click(_ type: NSEvent.EventType, row: Int, flags: NSEvent.ModifierFlags = []) throws {
            let event = try unwrap(NSEvent.mouseEvent(with: type, location: point(at: row), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing mouse event")
            app.sendEvent(event)
        }

        func label(at row: Int, title: String) throws -> NSTextField {
            let cell = try unwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true), "Missing sidebar row")
            return try unwrap(views(in: cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == title },
                              "Missing sidebar title")
        }

        func visibleControls() -> Int {
            views(in: panel).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        func visualOffset(_ label: NSTextField) -> Double {
            Double(label.layer?.presentation()?.transform.m41 ?? 0)
        }

        func marqueeCases(_ mode: SidebarMode, modifiers: NSEvent.ModifierFlags = []) async throws -> [String: Any] {
            workspace.changeMode(mode, notify: false)
            workspace.setRows([large, small], empty: "")
            workspace.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await Task.sleep(for: .milliseconds(35))
            let long = try label(at: 0, title: large.title)
            let short = try label(at: 1, title: small.title)
            let original = try unwrap(long.superview, "Missing initial title container")
            let originalWidth = long.frame.width
            let longWidth = long.intrinsicContentSize.width
            try require(longWidth > originalWidth && short.intrinsicContentSize.width < short.frame.width,
                        "The fixture must contain both clipped and unclipped titles")

            let controls = visibleControls()
            let initialBytes = allocated()
            let beginning = DispatchTime.now().uptimeNanoseconds
            let down: NSEvent.EventType = modifiers.isEmpty ? .rightMouseDown : .leftMouseDown
            let up: NSEvent.EventType = modifiers.isEmpty ? .rightMouseUp : .leftMouseUp
            try click(down, row: 0, flags: modifiers)
            let pressedMS = elapsed(beginning)
            try await Task.sleep(for: .milliseconds(190))
            try require(abs(visualOffset(long)) < 0.5, "The title moved during the initial pause")
            try await Task.sleep(for: .milliseconds(560))
            let offset = visualOffset(long)
            let heldBytes = allocated() - initialBytes
            let held = visibleControls()
            if baseline {
                try require(offset == 0 && long.superview === original, "The baseline unexpectedly reveals a title")
            } else {
                try require(offset < -9 && offset > -33 && long.superview !== original,
                            "The visible title did not slide at the expected rate (offset \(offset))")
                try require(long.superview?.clipsToBounds == true && abs((long.superview?.frame.width ?? 0) - originalWidth) < 0.5,
                            "The moving title did not stay clipped to its original bounds")
            }
            let releasing = DispatchTime.now().uptimeNanoseconds
            // Releasing over another row must restore the pressed row.
            try click(up, row: 1, flags: modifiers)
            let releasedMS = elapsed(releasing)
            try await Task.sleep(for: .milliseconds(45))
            try require(long.superview === original && abs(long.frame.width - originalWidth) < 0.5 && visualOffset(long) == 0,
                        "Releasing the secondary press did not restore ellipsis layout")
            try require(table.selectedRow == 1 && clicks.isEmpty, "Secondary press selected or expanded an outline row")

            let shortParent = short.superview
            try click(down, row: 1, flags: modifiers)
            try require(short.superview === shortParent, "An unclipped title started revealing")
            try click(up, row: 1, flags: modifiers)
            return ["pressMilliseconds": pressedMS, "releaseMilliseconds": releasedMS, "translationAfter750ms": offset,
                    "liveHeapChangeWhileHeld": heldBytes, "liveHeapChangeAfterRelease": allocated() - initialBytes,
                    "visibleControlsBefore": controls, "visibleControlsWhileHeld": held]
        }

        let outline = try await marqueeCases(.outline)
        let bookmarks = try await marqueeCases(.bookmarks, modifiers: .control)

        workspace.changeMode(.labels, notify: false)
        workspace.setRows([large, small], empty: "")
        workspace.layoutSubtreeIfNeeded()
        let normal = try label(at: 0, title: large.title)
        let parent = normal.superview
        try click(.rightMouseDown, row: 0)
        try require(normal.superview === parent, "Label index unexpectedly reveals titles")
        try click(.rightMouseUp, row: 0)

        let adjacent = try adjacentMenus(app, frame: size)
        return ["outlineSecondaryClick": outline, "bookmarkControlClick": bookmarks, "adjacentMenus": adjacent]
    }

    private static func adjacentMenus(_ app: NSApplication, frame: NSRect) throws -> [String: [String]] {
        let window = TeXeedWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let welcome = WelcomeView(frame: frame)
        let path = "/tmp/TeXeed-isolated-context-fixture/main.tex"
        welcome.onRemoveRecents = { _ in }
        welcome.update(recents: [path], dark: true)
        window.contentView = welcome
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        welcome.layoutSubtreeIfNeeded()

        var captured: [[String]] = []
        let monitor = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: nil) { notice in
            MainActor.assumeIsolated {
                guard let menu = notice.object as? NSMenu else { return }
                captured.append(menu.items.map { $0.isSeparatorItem ? "—" : $0.title })
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(monitor) }

        func click(_ label: String, in content: NSView) throws -> [String] {
            let control = try unwrap(views(in: content).first { $0.accessibilityLabel() == label }, "Missing \(label)")
            let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            captured.removeAll()
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                let event = try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing native right click")
                app.sendEvent(event)
            }
            return captured.flatMap { $0 }
        }
        let recent = try click("打开项目：\(path)", in: welcome)
        let selection = try click("选择记录：\(path)", in: welcome)
        try require(recent.isEmpty && selection.isEmpty, "Welcome recents unexpectedly opened a context menu")

        let pane = AIWorkspaceView(frame: frame)
        let fixture = """
        {"activeConversationId":"context","conversations":[{"id":"context","title":"合成测试","draft":"测试输入文字",
        "turns":[],"permission":"readOnly","references":[],"attachments":[],"children":[]}]}
        """
        pane.show(try JSONDecoder().decode(AINotebook.self, from: Data(fixture.utf8)))
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        let plus = try click("添加附件", in: pane)
        let permission = try click("会话权限", in: pane)
        try require(permission.isEmpty, "AI permission button unexpectedly opened a right-click menu")
        try require(plus == ["上传文件", "引用文件", "引用文件夹", "—", "添加圈点说明", "全选圈点", "清理已完成圈点", "—", "刷新模型", "AI 设置"],
                    "Unexpected AI plus menu: \(plus)")
        return ["welcomeRecent": recent, "welcomeCheckbox": selection, "aiPlus": plus, "aiPermission": permission]
    }

    private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views(in:))
    }

    private static func allocated() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
