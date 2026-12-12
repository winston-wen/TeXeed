import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await run()
                let bytes = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: bytes, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let baseline = CommandLine.arguments.contains("--baseline")
        let formal = CommandLine.arguments.contains("--formal")
        let parentID = "stopped-fixture"
        let quote = "中止内容"
        let partial = "先给中止内容，选这几个字。"
        let draft = "保留这份主草稿"
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 30, width: 840, height: 740),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: try need(window.contentView, "Missing window content").bounds)
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: parentID)
        defer { controller.close(); window.close() }
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let composer = try need(views(pane).compactMap { $0 as? AIComposer }.first, "Missing composer")
        let send = try need(button("发送", in: pane), "Missing Send")
        let stop = try need(button("停止", in: pane), "Missing Stop")
        let expected = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落"]
        var results: [String: Any] = [:]

        func notebook() async throws -> AINotebook {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            request.conversationId = parentID
            request.preserveActiveConversation = true
            return try await Bridge.required(request)
        }
        func parent() async throws -> AIConversation? {
            try await notebook().conversations.first { $0.id == parentID }
        }
        func select(_ text: String) throws -> NSRange {
            let range = (reader.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "Missing rendered answer: " + text)
            reader.scrollRangeToVisible(range)
            reader.setSelectedRange(range)
            return range
        }
        func menu(for text: String, label: String, selectText: Bool = true) throws -> NSMenu? {
            let selected = try select(text)
            let first = NSRange(location: selected.location, length: 1)
            let rect = reader.firstRect(forCharacterRange: first, actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
            if !selectText { reader.setSelectedRange(NSRange(location: selected.location, length: 0)) }
            let event = try need(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing right-click event")
            let oldHeap = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let item = reader.menu(for: event)
            let time = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let commands = item?.items.filter { !$0.isSeparatorItem } ?? []
            let netHeap = heap() - oldHeap
            results[label] = ["titles": commands.map(\.title), "enabled": commands.map(\.isEnabled),
                              "selection": [reader.selectedRange().location, reader.selectedRange().length],
                              "milliseconds": time, "netLiveMallocBytes": netHeap,
                              "visibleControls": views(pane).filter {
                ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count]
            return item
        }
        func invoke(_ title: String, for text: String, label: String, selectText: Bool = true) throws {
            let context = try need(try menu(for: text, label: label, selectText: selectText), "Missing native menu for " + title)
            let item = try need(context.item(withTitle: title), "Missing native command " + title)
            try check(item.isEnabled, "Disabled native command " + title)
            context.performActionForItem(at: context.index(of: item))
        }
        func denied(_ selection: AIAnswerSelection, error expectedError: String) async throws -> Bool {
            var request = BridgeRequest("aiBookmarkAdd")
            request.root = root
            request.conversationId = parentID
            request.text = "不得落盘"
            request.answerSelection = selection
            do {
                let _: AINotebook = try await Bridge.required(request)
                return false
            } catch let error as BridgeError {
                return error.localizedDescription.contains(expectedError)
            }
        }
        func anchor(_ turn: AITurn, text: String) throws -> AIAnswerSelection {
            let part = try need(turn.segments.first { $0.text.contains(text) }, "No persisted segment for " + text)
            let offset = (part.text as NSString).range(of: text)
            return .init(turnId: turn.id, segmentId: part.id, offset: offset.location, length: offset.length,
                         quote: text, revision: part.revision)
        }

        _ = try await until("seeded notebook") {
            reader.string.contains("程序中止旧稿") && composer.isEditable ? true : nil
        }
        let stopped: AITurn
        if formal {
            stopped = try need(try await parent()?.turns.last, "Missing persisted user-stop fixture")
        } else {
            try check(window.makeFirstResponder(composer), "Missing composer focus")
            composer.insertText("给出可供选择的段落。", replacementRange: composer.selectedRange())
            try check(send.isEnabled, "Send is not available")
            send.performClick(nil)
            _ = try await until("streamed provisional answer") {
                reader.string.contains(partial) && !stop.isHidden ? true : nil
            }
            let live = try menu(for: quote, label: "live")
            try check(live?.items.contains(where: { expected.prefix(3).contains($0.title) && $0.isEnabled }) != true,
                      "Unsaved live response offered a source action")
            let checkpoint = try need(try await parent()?.turns.last, "No durable question checkpoint")
            let pending = AIAnswerSelection(turnId: checkpoint.id, segmentId: "not-yet-persisted", offset: 0,
                                            length: quote.utf16.count, quote: quote, revision: "live")
            let blockedLive = try await denied(pending, error: baseline ? "已完成的回答" : "已保存的回答")
            try check(blockedLive, "The bridge accepted an active response")
            try check(window.makeFirstResponder(composer), "Could not refocus composer during streaming")
            composer.insertText(draft, replacementRange: composer.selectedRange())
            _ = try await until("new draft during stream flushed") { try await parent()?.draft == draft ? true : nil }
            stop.performClick(nil)
            stopped = try await until("durable, user-stopped response") {
                let saved = try await parent()?.turns.last
                return saved?.endReason == "user" && saved?.segments.contains(where: { $0.text.contains(partial) }) == true
                    && stop.isHidden ? saved : nil
            }
            controller.close()
            await controller.finishCleanup()
            controller.show(root: root, selecting: parentID)
            _ = try await until("reopened partial answer and draft") {
                reader.string.contains(partial) && composer.string == draft ? true : nil
            }
        }

        let after = try need(try menu(for: quote, label: "stopped"), "Missing stopped answer right-click")
        let actions = after.items.filter { !$0.isSeparatorItem }
        try check(actions.map(\.title) == expected, "Stopped menu contains an unexpected item or a revision command")
        try check(actions.prefix(3).allSatisfy { $0.isEnabled != baseline },
                  "Unexpected availability of source commands on stopped answer")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        if formal { return results }

        let oldProgram = try need(try menu(for: "程序中止旧稿", label: "program-stopped"), "Missing old program-stop menu")
        try check(oldProgram.items.prefix(3).allSatisfy { $0.isEnabled != baseline }, "Unexpected program-stop command availability")
        for text in ["尚无结束时间的草稿片段", "仍在继续的练习原文"] {
            let dangling = try need(try menu(for: text, label: text), "Missing incomplete turn menu")
            try check(dangling.items.prefix(3).allSatisfy { !$0.isEnabled }, "An unfinalized turn offered source commands")
            let owner = try need(try await parent()?.turns.first { $0.segments.contains { $0.text.contains(text) } },
                                 "Missing unfinalized source")
            let blocked = try await denied(try anchor(owner, text: text), error: baseline ? "已完成的回答" : "已保存的回答")
            try check(blocked, "The bridge accepted a dangling or active attempt")
        }
        if baseline { return results }

        let selected = try anchor(stopped, text: quote)
        let obsolete = AIAnswerSelection(turnId: selected.turnId, segmentId: selected.segmentId, offset: selected.offset,
                                         length: selected.length, quote: selected.quote, revision: "obsolete-revision")
        let blockedStale = try await denied(obsolete, error: "选区已改变")
        try check(blockedStale, "A stale stopped-response selection was accepted")

        try invoke("批注到当前会话", for: quote, label: "start-marking", selectText: false)
        try check(reader.annotationMarking, "Source command on a stopped paragraph did not enter marking mode")
        pane.cancelAnnotation()
        try invoke("批注到当前会话", for: quote, label: "annotation")
        let popup = try await until("actual annotation editor") {
            let annotation = Mirror(reflecting: controller).descendant("annotationEditor") as? AIAnnotationEditor
            return annotation?.view.window?.isVisible == true ? annotation?.view : nil
        }
        let comment = try need(views(popup).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "批注文本" }, "Missing annotation text field")
        comment.insertText("中止后看这一句", replacementRange: comment.selectedRange())
        try need(button("✓ 完成", in: popup), "Missing annotation save action").performClick(nil)
        _ = try await until("saved answer annotation") {
            try await parent()?.references.first { $0.text == "中止后看这一句" && $0.answerAnchor?.quote == quote }
        }

        if !window.isVisible { window.orderBack(nil) }
        try invoke("添加标签", for: quote, label: "bookmark")
        let sheet = try await until("actual bookmark window") { (window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.AddBookmark" } ?? window.attachedSheet)?.contentView }
        let title = try need(views(sheet).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "标签名称" },
                             "Missing bookmark label input")
        if let editor = title.currentEditor() as? NSTextView {
            editor.insertText("中止回答中的标签", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        } else { title.stringValue = "中止回答中的标签" }
        try need(button("添加", in: sheet), "Missing bookmark save action").performClick(nil)
        _ = try await until("saved stopped-answer bookmark") {
            try await parent()?.bookmarks?.first { $0.label == "中止回答中的标签" && $0.anchor?.quote == quote }
        }

        try invoke("开辟新会话", for: quote, label: "branch")
        let child = try await until("saved follow-up") {
            try await notebook().conversations.first { $0.parentConversationId == parentID }
        }
        try check(child.branchAnchor?.quote == quote && child.branchAnchor?.turnId == stopped.id &&
                  child.branchAnchor?.segmentId == selected.segmentId && child.draft.isEmpty, "Follow-up lost its anchor")
        let returnButton = try await until("branch return link") {
            views(pane).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        returnButton.performClick(nil)
        _ = try await until("branch returned to the original saved selection") {
            let range = reader.selectedRange()
            let content = reader.string as NSString
            return NSMaxRange(range) <= content.length && content.substring(with: range) == quote &&
                composer.string == draft ? true : nil
        }
        let final = try need(try await parent(), "Missing final parent")
        let finalTurn = try need(final.turns.first { $0.id == stopped.id }, "Missing actual stopped turn")
        try check(final.draft == draft && finalTurn.answer == stopped.answer && finalTurn.segments == stopped.segments &&
                  finalTurn.endReason == "user" && final.turns.first?.answer == "这轮旧回答必须保留。",
                  "Source operations modified answer text, termination or main draft")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        results["persisted"] = ["branchTurn": child.branchAnchor?.turnId ?? "", "quote": quote, "draft": draft,
                                "answerUnchanged": true, "returnedToSource": true, "originalHistoryPreserved": true]
        return results
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.title == title || $0.accessibilityLabel() == title }
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func check(_ result: Bool, _ message: String) throws {
        guard result else { throw Failure(errorDescription: message) }
    }

    private static func need<T>(_ result: T?, _ message: String) throws -> T {
        guard let result else { throw Failure(errorDescription: message) }
        return result
    }

    private static func until<T>(_ label: String, _ read: () async throws -> T?) async throws -> T {
        for _ in 0..<170 {
            if let value = try await read() { return value }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure(errorDescription: "Timed out waiting for " + label)
    }
}
