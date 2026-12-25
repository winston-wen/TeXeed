import AppKit

@MainActor private final class GradeProbeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum GradeProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do { try await run(); exit(0) }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let followUp = "排队第二条，只说明下一步"
        let independentDraft = "保留暂不发送的主草稿"
        let pauseHeading = "待处理消息 · 已暂停"
        let pauseReason = "表单已重新开放，请检查答案后决定是否继续排队。"
        let notice = "表单已重新开放；排队已暂停，请检查答案后选择是否继续。"
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = GradeProbeWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 700),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        func mount() -> (AIWorkspaceView, AIWorkspaceController) {
            let pane = AIWorkspaceView(frame: window.contentLayoutRect)
            window.contentView = pane
            let controller = AIWorkspaceController(view: pane, window: window)
            controller.show(root: root, selecting: "root")
            return (pane, controller)
        }
        func requested(_ index: Int) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("request-\(index).json").path)
        }
        func label(_ title: String, in pane: AIWorkspaceView) -> NSTextField? {
            views(pane).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == title && !$0.isHiddenOrHasHiddenAncestor }
        }
        func statusNotice(in pane: AIWorkspaceView) -> NSView? {
            views(pane).first { view in
                let text = (view as? NSTextField)?.stringValue ?? view.accessibilityValue() as? String
                return text == notice && !view.isHiddenOrHasHiddenAncestor
            }
        }
        func report(_ pane: AIWorkspaceView) -> NSTextField? {
            let text = "AI 判定：错误\n请重新计算"
            guard let item = label("✕", in: pane), item.toolTip == text, item.accessibilityLabel() == text,
                  answer(pane)?.accessibilityHelp() == text else { return nil }
            return item
        }
        func answer(_ pane: AIWorkspaceView) -> NSTextField? {
            views(pane).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "answer" }
        }
        func heading(_ pane: AIWorkspaceView) -> NSTextField? {
            label(pauseHeading, in: pane)
        }
        func queueIsPaused(_ pane: AIWorkspaceView) -> Bool {
            heading(pane)?.toolTip == pauseReason && button("继续排队", in: pane) != nil
        }
        func composer(_ pane: AIWorkspaceView) throws -> NSTextView {
            try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                        "Missing native composer")
        }
        func write(_ text: String, to editor: NSTextView) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        }
        let (pane, controller) = mount()
        let draft = try composer(pane)
        try await until("the editable answer and existing draft") {
            pane.layoutSubtreeIfNeeded()
            return draft.string == independentDraft && answer(pane)?.stringValue == "9" && answer(pane)?.isEnabled == true
        }
        window.makeFirstResponder(draft)
        write("请批改这次练习", to: draft)
        try activate("发送", in: pane)
        try await until("the first native request holds the submitted answer") {
            requested(0) && answer(pane)?.isEnabled == false && draft.string.isEmpty
        }
        write(followUp, to: draft)
        try activate("排队作为下一轮", in: pane)
        try await until("an ordinary row is waiting while the grade is in flight") {
            draft.string.isEmpty && views(pane).compactMap { $0 as? NSTextField }
                .contains { $0.stringValue.hasSuffix(followUp) }
        }
        write(independentDraft, to: draft)
        try Data().write(to: folder.appendingPathComponent("release-grade"))
        try await until("the actual grade is visible, the field reopens, and the queue pauses") {
            report(pane) != nil && answer(pane)?.isEnabled == true && answer(pane)?.stringValue == "9" &&
                queueIsPaused(pane) && statusNotice(in: pane) != nil
        }
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first,
                                 "Missing native transcript")
        let viewport = try require(reader.enclosingScrollView?.contentView, "Missing reading viewport")
        let origin = viewport.bounds.origin
        func controlCount() -> Int {
            views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        }
        let reportedControlCount = controlCount()
        pane.showNotice("")
        pane.layoutSubtreeIfNeeded()
        let blankControlCount = controlCount()
        try check(reportedControlCount == blankControlCount && viewport.bounds.origin == origin,
                  "The notice changed the existing control count or reading position")
        pane.showNotice(notice)
        pane.layoutSubtreeIfNeeded()
        try check(viewport.bounds.origin == origin, "Restoring the notice moved the reader")
        try check((statusNotice(in: pane)?.bounds.width ?? 0) > 0, "The status label is collapsed")
        try await Task.sleep(for: .milliseconds(450))
        try check(!requested(1) && draft.string == independentDraft, "The queued message advanced or consumed the independent draft")

        controller.close()
        await controller.finishCleanup()
        let (reopened, resumed) = mount()
        let preservedDraft = try composer(reopened)
        try await until("the AppKit reopen restores the feedback, draft and queue pause") {
            reopened.layoutSubtreeIfNeeded()
            return report(reopened) != nil && answer(reopened)?.isEnabled == true &&
                preservedDraft.string == independentDraft && queueIsPaused(reopened)
        }
        try check(!requested(1), "Reopening the AI view auto-dispatched the queued message")
        try check(statusNotice(in: reopened) == nil && answer(reopened)?.stringValue == "9",
                  "Reopening replayed the one-time notice or changed the answer")
        try activate("继续排队", in: reopened)
        try await until("explicit continuation sends only the pending message") {
            guard let reader = views(reopened).compactMap({ $0 as? AIReadingTextView }).first else { return false }
            return requested(1) && !requested(2) && reader.string.contains("收到，请继续。") &&
                answer(reopened)?.isEnabled == false && button("继续排队", in: reopened) == nil
        }
        try check(preservedDraft.string == independentDraft, "Explicit queue resume changed the main draft")
        resumed.close()
        await resumed.finishCleanup()
        try check(NSApp.windows.allSatisfy { !$0.isVisible } && NSApp.activationPolicy() == .prohibited &&
                  front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The native probe changed the foreground")
        let evidence: [String: Any] = ["feedback": "✕", "feedbackHelp": "AI 判定：错误\n请重新计算", "heading": pauseHeading,
            "pauseReason": pauseReason, "notice": notice, "noticeReplayedOnReopen": false,
            "answerEnabledAfterGrade": true, "reopenedStillPaused": true, "pausedGatingMilliseconds": 450,
            "controlsWithNotice": reportedControlCount, "controlsWithoutNotice": blankControlCount,
            "noticeViewportOrigin": [origin.x, origin.y],
            "requestsBeforeResume": 1, "requestsAfterResume": 2, "draftPreserved": true, "foregroundChanged": false]
        print(String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]), as: UTF8.self))
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func button(_ name: String, in pane: NSView) -> NSButton? {
        views(pane).compactMap { $0 as? NSButton }.first {
            ($0.title == name || $0.accessibilityLabel() == name) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func activate(_ name: String, in pane: NSView) throws {
        let action = try require(button(name, in: pane), "Missing native action " + name)
        try check(action.isEnabled && action.sendAction(action.action, to: action.target), "Could not activate " + name)
    }

    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out waiting for " + message)
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(errorDescription: message) }
    }
}
