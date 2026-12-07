import AppKit

@main @MainActor
private struct AIHistoryNative {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run() }
            catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            exit(0)
        }
        app.run()
        exit(2)
    }

    private static func run() async throws {
        let root = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let window = NSWindow(contentRect: NSRect(x: -2800, y: 90, width: 830, height: 560),
                              styleMask: [.resizable, .titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = AIHistoryView(frame: window.contentView!.bounds)
        window.contentView = view
        view.applyAppearance(Palette(dark: true))
        var opened: [String] = []
        var changes: [AIHistoryMutation] = []
        view.openConversationIDs = { ["fixture-0"] }
        view.onOpenConversation = { opened.append($0) }
        view.onMutation = { changes.append($0) }
        view.beforeMutation = {
            var request = BridgeRequest("aiDraft")
            request.root = root
            request.conversationId = "fixture-0"
            request.text = "先刷新的主草稿"
            let _: AINotebook = try await Bridge.required(request)
        }
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        view.show(root: root)
        try await until("History did not open a first page") { titleButtons(view).count > 1 && labels(view).contains { $0.contains("75 条") } }
        try check(titleButtons(view).count < 25, "Created controls for hidden pages")
        let openCheck = try rowCheck("fixture-0", in: view)
        try check(!openCheck.isEnabled && openCheck.toolTip?.contains("关闭") == true, "The open conversation checkbox was eligible")
        try button("全选", in: view).performClick(nil)
        try check(labels(view).contains("已选中 74 条"), "Select all did not cover all eligible rows")
        try button("取消选择", in: view).performClick(nil)

        view.layoutSubtreeIfNeeded()
        let left = try rowTitle("fixture-0", in: view)
        let visibleCheck = try rowCheck("fixture-0", in: view)
        let checkRect = view.convert(visibleCheck.bounds, from: visibleCheck)
        let titleRect = view.convert(left.bounds, from: left)
        try check(abs(titleRect.minX - checkRect.minX - 28) < 1, "The title did not begin after the 28-point checkbox column: \(titleRect), \(checkRect)")
        try mouseClick(left, count: 1, in: window)
        try await until("Single click did not open the same conversation ID") { opened == ["fixture-0"] }
        try mouseClick(left, count: 1, in: window)
        try mouseClick(left, count: 2, in: window)
        let edit = try unwrap(all(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "AI 对话标题" },
                              "Double click did not open an inline rename field")
        edit.stringValue = "打开的会话改名"
        window.setContentSize(NSSize(width: 740, height: 440))
        view.layoutSubtreeIfNeeded()
        try check(edit.window === window && edit.stringValue == "打开的会话改名", "Resize replaced the unfinished title")
        try button("✓", in: view).performClick(nil)
        try await until("Rename did not commit the open conversation title") {
            changes.first?.renamed?.title == "打开的会话改名" && titleButtons(view).contains { $0.title == "打开的会话改名" }
        }
        try check(opened.count == 1, "Double clicking a title also opened the conversation")

        let search = try unwrap(all(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "搜索 AI 历史对话" },
                                "Missing history search field")
        search.stringValue = "回答_74"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try await until("Search did not match the last answer") {
            titleButtons(view).count == 1 && titleButtons(view).first?.identifier?.rawValue == "fixture-74"
        }
        search.stringValue = ""
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        try await until("Clearing history search did not restore the original page") { titleButtons(view).count > 1 }
        try button("→", in: view).performClick(nil)
        try await until("Paging did not move the viewport") { titleButtons(view).first?.identifier?.rawValue != "fixture-0" }
        let first = titleButtons(view).first?.identifier?.rawValue
        let smallerCapacity = titleButtons(view).count
        window.setContentSize(NSSize(width: 830, height: 560))
        view.layoutSubtreeIfNeeded()
        try check(titleButtons(view).first?.identifier?.rawValue == first, "Window resize scrolled away from the first item")
        try await until("The taller window did not expose more history rows") { titleButtons(view).count > smallerCapacity }
        try button("←", in: view).performClick(nil)
        try await until("Previous page did not return to the first item") { titleButtons(view).first?.identifier?.rawValue == "fixture-0" }

        try rowCheck("fixture-1", in: view).performClick(nil)
        try check(labels(view).contains("已选中 1 条"), "Single check did not select one closed conversation")
        try button("删除所选", in: view).performClick(nil)
        try await until("Explicit deletion did not remove the exact selected ID") {
            changes.last?.deletedIds == ["fixture-1"] && !titleButtons(view).contains { $0.identifier?.rawValue == "fixture-1" }
        }
        var notebookRequest = BridgeRequest("aiNotebook")
        notebookRequest.root = root
        let notebook: AINotebook = try await Bridge.required(notebookRequest)
        try check(notebook.conversations.count == 74 && !notebook.conversations.contains { $0.id == "fixture-1" },
                  "A fresh notebook load lost or retained the wrong conversation")
        let active = try unwrap(notebook.conversations.first { $0.id == "fixture-0" }, "The open conversation was lost")
        try check(active.draft == "先刷新的主草稿" && active.title == "打开的会话改名", "The open draft or renamed title was not preserved")

        if let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("ai-history.png"))
        }
        print("PASS native AI history pages, recent title identity, single open, inline rename, search, exact delete, and persistent draft")
    }

    private static func mouseClick(_ sender: NSButton, count: Int, in window: NSWindow) throws {
        let point = sender.convert(NSPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: nil)
        let event = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: count,
                                                  clickCount: count, pressure: 1), "Cannot make AppKit mouse event")
        sender.mouseDown(with: event)
    }

    private static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    private static func titleButtons(_ view: NSView) -> [NSButton] {
        all(view).compactMap { $0 as? NSButton }.filter { $0.toolTip != nil && $0.identifier?.rawValue.hasPrefix("fixture-") == true
            && $0.toolTip?.contains("关闭") != true && $0.toolTip != "选择此会话" }
    }

    private static func rowTitle(_ id: String, in view: NSView) throws -> NSButton {
        try unwrap(titleButtons(view).first { $0.identifier?.rawValue == id }, "Missing row title " + id)
    }

    private static func rowCheck(_ id: String, in view: NSView) throws -> NSButton {
        try unwrap(all(view).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == id
            && $0.accessibilityLabel()?.hasPrefix("选择对话") == true }, "Missing row checkbox " + id)
    }

    private static func labels(_ view: NSView) -> [String] { all(view).compactMap { ($0 as? NSTextField)?.stringValue } }

    private static func button(_ name: String, in view: NSView) throws -> NSButton {
        try unwrap(all(view).compactMap { $0 as? NSButton }.first { $0.title == name }, "Missing button " + name)
    }

    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<125 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(message)
    }

    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message) }
    }

    private static func unwrap<T>(_ literal: T?, _ message: String) throws -> T {
        guard let literal else { throw Failure(message) }
        return literal
    }
}
