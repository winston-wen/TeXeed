import AppKit

@MainActor private final class QuestionWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum QuestionProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run() async throws -> [[String: Any]] {
        let root = CommandLine.arguments[1]
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let baseline = CommandLine.arguments.contains("--baseline")
        let measuring = CommandLine.arguments.contains("--measurement")
        let hasHistory = CommandLine.arguments.contains("--history")
        let independentDraft = "暂存下一条，不发送。"
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = QuestionWindow(contentRect: NSRect(x: -4200, y: 70, width: 820, height: 690),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.onKeyDown = { [weak window] event in
            guard let window else { return false }
            return AIWorkspaceView.handleBookmarkShortcut(event, in: window)
        }
        window.alphaValue = 0
        window.orderBack(nil)
        var metrics: [[String: Any]] = []
        for (index, session) in ["plain", "cited"].enumerated() {
            let view = AIWorkspaceView(frame: window.contentLayoutRect)
            window.contentView = view
            let controller = AIWorkspaceController(view: view, window: window)
            controller.show(root: root, selecting: session)
            let composer = try need(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                    "Missing composer")
            let reader = try need(views(view).compactMap { $0 as? AIReadingTextView }.first, "Missing reading view")
            try await wait("Conversation loaded") { controller.currentConversationID == session && composer.isEditable }
            let prompt = index == 0 ? "请核对实时提问中的选中文字。" : "请结合引文核对带引用的提问。"
            let quote = index == 0 ? "选中文字" : "带引用的提问"
            let submitted = hasHistory && index == 1 ? prompt + "  " : prompt
            window.makeFirstResponder(composer)
            composer.insertText(submitted, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            let send = try need(button("发送", in: view), "Missing send")
            try check(send.isEnabled, "Send stayed disabled")
            let clock = ContinuousClock()
            let beforeHeap = heap()
            let start = clock.now
            send.performClick(nil)
            let beforeMenu = clock.now
            let before = try openMenu(prefix: prompt, quote: quote, in: reader, window: window)
            let checkpointMenuMS = ms(beforeMenu.duration(to: clock.now))
            if !baseline {
                try menuContainsWinItems(before)
                let label = try need(before?.items.first, "Missing pending bookmark command")
                try check(!label.isEnabled && label.toolTip == "提问正在保存，请稍后添加标签。", "Pending question offered unsaved bookmark")
            }
            let anchor = hasHistory && index == 1 ? try selectOldText(in: reader) : nil
            try await wait("Response request reached the server and the checkpoint was acknowledged") {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent("request-\(index)").path) && composer.string.isEmpty
            }
            let acceptedMS = ms(start.duration(to: clock.now))
            let controlsAtAcknowledgement = views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let acceptedHeap = heap() - beforeHeap
            var anchorMotion: CGFloat?
            if let (range, previousY) = anchor {
                try await Task.sleep(for: .milliseconds(85))
                let motion = reader.firstRect(forCharacterRange: range, actualRange: nil).midY - previousY
                try check(abs(motion) <= 1 && reader.selectedRange() == range,
                          "Citation checkpoint moved previously visible text or replaced its selection: \(motion)")
                anchorMotion = motion
            }
            let after = try openMenu(prefix: prompt, quote: quote, in: reader, window: window)
            var selectedCitedQuestion: String?
            if !baseline {
                try menuContainsWinItems(after)
                let label = try need(after?.items.first, "Missing accepted bookmark command")
                if index == 0 {
                    try check(label.isEnabled && label.toolTip == nil, "Saved plain question did not offer a bookmark")
                } else {
                    try check(!label.isEnabled && label.toolTip == "带圈点的实时提问请在本轮结束后添加标签。",
                              "Sent references lost their in-flight guard")
                    if !measuring {
                        let selectAll = try need(after?.item(withTitle: "全选"), "Missing cited Select All")
                        let action = try need(selectAll.action, "Missing cited Select All handler")
                        try check(NSApp.sendAction(action, to: selectAll.target, from: selectAll), "Cited Select All did not dispatch")
                        let selected = (reader.string as NSString).substring(with: reader.selectedRange())
                        try check(selected.trimmingCharacters(in: .newlines) == prompt + "\n1. 参照这一句",
                                  "Live Select All skipped the sent citation or selected the turn number: \(selected)")
                        selectedCitedQuestion = selected
                    }
                }
                if index == 0 && !measuring {
                    window.makeFirstResponder(composer)
                    composer.insertText(independentDraft, replacementRange: composer.selectedRange())
                    let action = try need(label.action, "Missing bookmark handler")
                    if !window.isVisible { window.orderBack(nil) }
                    try check(NSApp.sendAction(action, to: label.target, from: label), "Bookmark command did not dispatch")
                    func bookmarkWindow() -> NSWindow? {
                        window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.AddBookmark" } ?? window.attachedSheet
                    }
                    try await wait("Bookmark window opened") { bookmarkWindow() != nil }
                    let sheet = try need(bookmarkWindow(), "Missing bookmark window")
                    sheet.alphaValue = 0
                    let field = try need(sheet.contentView.flatMap { views($0).compactMap { $0 as? NSTextField }
                        .first { $0.accessibilityLabel() == "标签名称" } }, "Missing bookmark name field")
                    if let editor = field.currentEditor() as? NSTextView {
                        editor.insertText("实时提问标签", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    } else { field.stringValue = "实时提问标签" }
                    try need(sheet.contentView.flatMap { button("添加", in: $0) }, "Missing Add action").performClick(nil)
                    try await wait("Bookmark window closed") { bookmarkWindow() == nil }
                    let durable = try await waitForBookmark(root)
                    try check(durable.bookmarks?.first?.anchor?.quote == quote && durable.turns.last?.incomplete == true,
                              "The bookmark was not saved on the still-running durable question")
                    window.makeFirstResponder(reader)
                    window.sendEvent(try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5),
                        "Missing real bookmark shortcut"))
                    try await wait("Bookmark appears while reply is running") {
                        views(view).compactMap { $0 as? NSTableView }.contains { $0.accessibilityIdentifier() == "TeXeed.AIBookmarkList" && $0.numberOfRows == 1 }
                    }
                    let search = try need(views(view).compactMap { $0 as? NSTextField }.first {
                        $0.accessibilityIdentifier() == "TeXeed.AIBookmarkSearch" && !$0.isHiddenOrHasHiddenAncestor
                    }, "Missing active bookmark search")
                    let searchInput = try need(search.currentEditor() as? NSTextView, "Search did not take focus")
                    searchInput.keyDown(with: try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                        "Missing bookmark Enter"))
                    // Closing the bookmark list leaves keyboard focus on the project window.
                    // Verify the visible quote independently of the keyboard responder.
                    try await wait("Bookmark closed with window focus") {
                        search.isHiddenOrHasHiddenAncestor && window.firstResponder === window
                    }
                    try await Task.sleep(for: .milliseconds(120))
                    let range = (reader.string as NSString).range(of: quote, options: .backwards)
                    try check(range.location != NSNotFound, "The bookmarked words disappeared")
                    let screen = reader.firstRect(forCharacterRange: range, actualRange: nil)
                    let visible = reader.convert(reader.visibleRect, to: nil)
                    try check(visible.contains(window.convertFromScreen(screen)) && composer.string == independentDraft &&
                              window.firstResponder === window, "The live bookmark lost its visible quote, draft or window focus")
                }
            }
            try Data().write(to: folder.appendingPathComponent("release-\(index)"))
            try await wait("Finished turn available") {
                reader.string.contains("测试答复 \(index)") && !send.isHiddenOrHasHiddenAncestor
            }
            if !baseline && index == 1 {
                let finished = try openMenu(prefix: prompt, quote: quote, in: reader, window: window)
                try menuContainsWinItems(finished)
                try check(finished?.items.first?.isEnabled == true, "Completed cited question did not regain bookmark action")
            }
            var sample: [String: Any] = [
                "session": session, "acceptedMs": acceptedMS, "netHeapAtAcknowledgement": acceptedHeap,
                "controlsAtAcknowledgement": controlsAtAcknowledgement, "preCheckpointMenuMs": checkpointMenuMS,
                "pendingContextMenu": before?.items.map(\.title) ?? [],
                "acceptedContextMenu": after?.items.map(\.title) ?? []
            ]
            sample["selectedCitedQuestion"] = selectedCitedQuestion
            sample["historicalTextMovement"] = anchorMotion
            metrics.append(sample)
            controller.close()
            await controller.finishCleanup()
            if index == 0 && !baseline && !measuring {
                let durable = try await waitForBookmark(root)
                try check(durable.draft == independentDraft && durable.bookmarks?.count == 1,
                          "Finished reply did not retain the draft and the one live bookmark")
            }
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive, "Probe changed the foreground")
        return metrics
    }

    private static func selectOldText(in reader: AIReadingTextView) throws -> (NSRange, CGFloat) {
        let range = (reader.string as NSString).range(of: "早期正文定位标记")
        let scroll = try need(reader.enclosingScrollView, "Missing reading scroll view")
        try check(range.location != NSNotFound, "Missing historical anchor in real transcript")
        reader.scrollRangeToVisible(range)
        let before = scroll.contentView.bounds.minY
        let wheel = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 80,
                                    wheel2: 0, wheel3: 0), "Missing historical native scroll")
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        scroll.scrollWheel(with: try need(NSEvent(cgEvent: wheel), "Missing native wheel NSEvent"))
        try check(scroll.contentView.bounds.minY < before && reader.bounds.maxY - scroll.documentVisibleRect.maxY > 400,
                  "Historical wheel did not move the native viewport away from the pending question")
        reader.setSelectedRange(range)
        return (range, reader.firstRect(forCharacterRange: range, actualRange: nil).midY)
    }

    private static func openMenu(prefix: String, quote: String, in reader: AIReadingTextView, window: NSWindow) throws -> NSMenu? {
        let source = reader.string as NSString
        let question = source.range(of: prefix, options: .backwards)
        try check(question.location != NSNotFound, "Missing pending text in the actual transcript")
        let local = (prefix as NSString).range(of: quote)
        let selection = NSRange(location: question.location + local.location, length: local.length)
        reader.scrollRangeToVisible(selection)
        reader.setSelectedRange(selection)
        let screen = reader.firstRect(forCharacterRange: NSRange(location: selection.location, length: 1), actualRange: nil)
        let rect = window.convertFromScreen(screen)
        let event = try need(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing native right-click")
        return reader.menu(for: event)
    }

    private static func menuContainsWinItems(_ menu: NSMenu?) throws {
        try check(menu?.items.map(\.title) == ["为所选内容添加标签", "复制", "全选"] &&
                  menu?.items.dropFirst().allSatisfy(\.isEnabled) == true, "Wrong question context menu")
    }

    private static func waitForBookmark(_ root: String) async throws -> AIConversation {
        for _ in 0..<25 {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            request.conversationId = "plain"
            let notebook: AINotebook = try await Bridge.required(request)
            if let conversation = notebook.conversations.first(where: { $0.id == "plain" }),
               conversation.bookmarks?.first?.label == "实时提问标签" { return conversation }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: "Bookmark was not persisted")
    }

    private static func button(_ title: String, in root: NSView) -> NSButton? {
        views(root).compactMap { $0 as? NSButton }.first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.title == title || $0.accessibilityLabel() == title)
        }
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func ms(_ time: Duration) -> Double {
        Double(time.components.seconds) * 1000 + Double(time.components.attoseconds) / 1e15
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func wait(_ name: String, ready: () -> Bool) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "Timed out: \(name)")
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func check(_ success: Bool, _ message: String) throws {
        if !success { throw Failure(errorDescription: message) }
    }
}
