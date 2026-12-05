import AppKit

@main struct IntegratedPractice {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run(); exit(0) }
            catch { trace(error.localizedDescription); exit(1) }
        }
        app.run()
    }

    static func trace(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    @MainActor static func run() async throws {
        trace("start native form host")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let path = CommandLine.arguments[1]
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFrontRegardless()
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: path)
        trace("shown controller " + path)
        try await until("native practice and footer visible") {
            self.textField("answer", in: view) != nil && self.button("确认并继续", in: view) != nil
        }
        trace("native fields and footer found")
        let confirm = button("确认并继续", in: view)!
        precondition(!confirm.isEnabled)
        let initial = await snapshot(path)
        precondition(initial?.conversations.first?.draft == "保留下一条问题草稿")
        let answer = textField("answer", in: view)!
        let transcript = views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 回答阅读区" }!
        let table = views(transcript).compactMap { $0 as? AIReadingTable }.first { answer.isDescendant(of: $0.textView) }!
        precondition(!transcript.string.contains("{{text:answer}}") && !table.textView.string.contains("{{text:answer}}"))
        let storage = table.textView.textStorage!
        let range = (storage.string as NSString).range(of: "回答")
        let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
        precondition(style?.textBlocks.contains(where: { $0 is NSTextTableBlock }) == true)
        precondition(window.makeFirstResponder(answer))
        let editor = answer.currentEditor() as! NSTextView
        editor.insertText("首次确认文本", replacementRange: editor.selectedRange())
        let blue = button("看例子", in: view)!
        click(blue)
        let flag = button("勾选确认", in: view)!
        flag.state = .on
        click(flag)
        trace("typed native controls")
        try await until("local saved answer and readiness") {
            let state = await snapshot(path)
            return state?.conversations.first?.turns.first?.form?.canConfirm == true && confirm.isEnabled
        }
        precondition(answer.currentEditor() === editor || answer.stringValue == "首次确认文本")
        trace("local answer and readiness saved")
        controller.close()
        await controller.finishCleanup()
        let resumed = AIWorkspaceView(frame: view.frame)
        window.contentView = resumed
        let resumedController = AIWorkspaceController(view: resumed, window: window)
        resumedController.show(root: path)
        try await until("unconfirmed choices restore before any request") {
            textField("answer", in: resumed)?.stringValue == "首次确认文本" &&
                button("看例子", in: resumed)?.state == .on &&
                button("勾选确认", in: resumed)?.state == .on &&
                button("确认并继续", in: resumed)?.isEnabled == true
        }
        click(button("确认并继续", in: resumed)!)
        try await until("C# accepts confirmed reply and AppKit shows retry") {
            let book = await snapshot(path)
            return book?.conversations.first?.turns.first?.form?.state == .retry && button("重试继续", in: resumed) != nil
        }
        trace("retry reachable")
        let retry = button("重试继续", in: resumed)!
        click(retry)
        try await until("second native textarea appears in same turn") {
            let book = await snapshot(path)
            return book?.conversations.first?.turns.count == 1 &&
                book?.conversations.first?.turns.first?.form?.state == .waiting &&
                views(resumed).compactMap { $0 as? NSTextView }.contains { $0.accessibilityLabel() == "explain" }
        }
        trace("second same-round question visible")
        let second = views(resumed).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "explain" }!
        precondition(window.makeFirstResponder(second))
        second.insertText("后续确认文本\n第二行", replacementRange: second.selectedRange())
        try await until("second exercise can confirm") { button("确认并继续", in: resumed)?.isEnabled == true }
        click(button("确认并继续", in: resumed)!)
        try await until("answer continues same round") {
            let b = await snapshot(path)
            let c = b?.conversations.first
            return c?.turns.count == 1 && c?.turns.first?.id == "original-turn" &&
                   c?.turns.first?.answer.contains("已完成原轮。") == true && c?.draft == "保留下一条问题草稿"
        }
        trace("finished same round")
        resumedController.close()
        await resumedController.finishCleanup()
        let reopened = AIWorkspaceView(frame: view.frame)
        window.contentView = reopened
        let reopenedController = AIWorkspaceController(view: reopened, window: window)
        reopenedController.show(root: path)
        try await until("both confirmed answers restored as locked native controls") {
            let field = textField("answer", in: reopened)
            let other = views(reopened).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "explain" }
            return field?.stringValue == "首次确认文本" && field?.isEnabled == false &&
                   other?.string.contains("后续确认文本") == true && other?.isEditable == false
        }
        print("PASS native TextKit table and standalone practice controls, actual bridge confirmation/failure/retry, second question in same round, reopen retains both answers and unsent draft")
        reopenedController.close()
        await reopenedController.finishCleanup()
        window.close()
    }

    @MainActor static func click(_ button: NSButton) {
        if let action = button.action { NSApp.sendAction(action, to: button.target, from: button) }
    }

    @MainActor static func views(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views)
    }

    @MainActor static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    @MainActor static func textField(_ name: String, in view: NSView) -> NSTextField? {
        views(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == name && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func snapshot(_ path: String) async -> AINotebook? {
        var request = BridgeRequest("aiNotebook")
        request.root = path
        return try? await Bridge.required(request)
    }

    @MainActor static func until(_ label: String, _ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<90 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(95))
        }
        throw BridgeError(message: "Timed out: " + label)
    }
}
