import AppKit
import CoreText

@main struct IntegratedPractice {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { trace(error.localizedDescription); exit(1) }
        }
        app.run()
    }

    static func trace(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    @MainActor static func run() async throws {
        trace("start native form host")
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1000, width: 876, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let path = CommandLine.arguments[1]
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFront(nil)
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
        let reader = views(resumed).compactMap { $0 as? AIReadingTextView }.first!
        let outer = reader.enclosingScrollView!.contentView
        let before = outer.bounds.origin.y
        let waiting = reader.string.components(separatedBy: "等待你确认答案").count - 1 + labels("等待你确认答案", in: reader).count
        let oldConfirm = button("确认并继续", in: resumed)!
        let measuring = CommandLine.arguments.contains("--measure")
        let modern = views(reader).contains { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeReplyFooter" }
        func frame(_ name: String) -> [Double]? {
            views(reader).first { $0.accessibilityIdentifier() == name && !$0.isHiddenOrHasHiddenAncestor }.map { target in
                let rect = target.convert(target.bounds, to: resumed)
                return [rect.minX, resumed.bounds.height - rect.maxY, rect.width, rect.height]
            }
        }
        if !measuring {
            resumed.layoutSubtreeIfNeeded()
            let rect = oldConfirm.convert(oldConfirm.bounds, to: resumed)
            let end = button("结束本轮", in: resumed).map { $0.convert($0.bounds, to: resumed) }
            let row = frame("TeXeed.AI.PracticeReplyRow"), rule = frame("TeXeed.AI.PracticeReplyRule")
            guard modern, let row, let rule, let end,
                  abs(row[0] - 56) < 0.35 && abs(row[2] - 780) < 0.35 && row[3] == 28,
                  abs(rect.minX - 155) < 0.35 && abs(rect.width - 95) < 0.35 && rect.height == 28,
                  abs(end.minX - 258) < 0.35 && abs(end.width - 78) < 0.35 && end.height == 28,
                  abs(rule[1] - row[1] - 44) < 0.35 && rule[3] == 1,
                  oldConfirm.toolTip == "提交这道题的答案，在本轮继续"
            else { throw BridgeError(message:"KUMA waiting footer mismatch: \(String(describing: row)), \(String(describing: rule)), \(rect), \(String(describing: end))") }
            trace("waiting footer row=\(row), rule=\(rule), primary x/w/h=\([rect.minX,rect.width,rect.height]), end x/w/h=\([end.minX,end.width,end.height])")
        }
        _ = window.makeFirstResponder(oldConfirm)
        let initialBytes = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        click(oldConfirm)
        click(oldConfirm)
        let inputMs = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        let entered = CommandLine.arguments[2], release = CommandLine.arguments[3]
        defer { _ = FileManager.default.createFile(atPath: release, contents: Data()) }
        try await until("first continuation reaches the held server request", interval: .milliseconds(8)) {
            FileManager.default.fileExists(atPath: entered)
        }
        try await Task.sleep(for: .milliseconds(40))
        let pending = labels("等待 AI 响应", in: reader)
        let outside = labels("等待 AI 响应", in: resumed).filter { !$0.isDescendant(of: reader) }
        let dots = views(reader).filter { $0.identifier?.rawValue == "AIPracticeContinuationIndicator" && !$0.isHiddenOrHasHiddenAncestor }
        let drift = outer.bounds.origin.y - before
        trace("waitingLabels=\(waiting) pendingInside=\(pending.count) pendingOutside=\(outside.count) activeLights=\(dots.count) outerDelta=\(drift)")
        if measuring {
            let visibleControls = views(reader).filter {
                ($0 is NSControl || $0 is NSTextView) && $0 !== reader && !$0.isHiddenOrHasHiddenAncestor &&
                    reader.visibleRect.intersects($0.convert($0.bounds, to: reader))
            }.count
            let settledMs = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            let bytes = heapBytes() - initialBytes
            let sample = ["inputMs": inputMs, "settledMs": settledMs, "liveHeapDeltaBytes": Double(bytes),
                          "visibleReaderControls": Double(visibleControls), "activeLights": Double(dots.count), "outerDelta": drift]
            let formatted = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
            print(String(decoding: formatted, as: UTF8.self))
            FileManager.default.createFile(atPath: release, contents: Data())
            try await until("settle the held request before retiring the probe") {
                await snapshot(path)?.conversations.first?.turns.first?.form?.state == .retry
            }
            resumedController.close()
            await resumedController.finishCleanup()
            window.close()
            return
        }
        guard waiting == 1, pending.count == 1, outside.isEmpty, dots.count == 1, abs(drift) < 0.5,
              button("确认并继续", in: resumed) == nil, button("结束本轮", in: resumed) == nil,
              dots[0].bounds.size == NSSize(width: 13, height: 13),
              dots[0].layer?.animationKeys()?.isEmpty == false, window.firstResponder === window,
              let activeRow = frame("TeXeed.AI.PracticeReplyRow"), let rule = frame("TeXeed.AI.PracticeReplyRule"),
              activeRow[3] == 26.5, abs(rule[1] - activeRow[1] - 42.5) < 0.35 else {
            throw BridgeError(message: "The original turn lost its single, stable continuation status.")
        }
        let stamp = pending[0]
        let mark = CTLineCreateWithAttributedString(AIConversationIntroText.label("等待 AI 响应", size: 13, color: .white))
        let ink = CTLineGetBoundsWithOptions(mark, .useGlyphPathBounds)
        let stampY = AILiveReplyStatus.baseline - ink.midY
        let visibleInkAxis = stamp.convert(NSPoint(x: 0, y: stampY), to: reader).y
        let lightAxis = dots[0].convert(NSPoint(x: dots[0].bounds.midX, y: dots[0].bounds.midY), to: reader).y
        guard abs(visibleInkAxis - lightAxis) < 0.6 else {
            throw BridgeError(message: "Continuation light axis \(lightAxis) misses visible ink axis \(visibleInkAxis).")
        }
        let statusView = stamp
        doubleClick(statusView, at: NSPoint(x: statusView.bounds.midX, y: statusView.bounds.midY))
        try await until("folding the owner detaches and stops its status light") {
            labels("等待 AI 响应", in: reader).isEmpty && dots[0].layer?.animationKeys() == nil
        }
        let folded = (reader.string as NSString).range(of: "[1]")
        let foldedRect = reader.firstRect(forCharacterRange: folded, actualRange: nil)
        let row = window.convertFromScreen(foldedRect)
        doubleClick(reader, at: reader.convert(NSPoint(x: row.midX, y: row.midY), from: nil))
        try await until("unfolding restores only the original turn's live light") {
            labels("等待 AI 响应", in: reader).count == 1 && dots[0].layer?.animationKeys()?.isEmpty == false
        }
        trace("13pt footer ink-axis drift \(abs(visibleInkAxis - lightAxis)); outer drift 0; active fold and unfold stop and restore exactly one light")
        FileManager.default.createFile(atPath: release, contents: Data())
        try await until("C# accepts confirmed reply and AppKit shows retry") {
            let book = await snapshot(path)
            return book?.conversations.first?.turns.first?.form?.state == .retry && button("重试继续", in: resumed) != nil
        }
        trace("retry reachable")
        let retry = button("重试继续", in: resumed)!
        click(retry)
        try await until("second native textarea appears in same turn") {
            let book = await snapshot(path)
            return book?.conversations.first?.turns.count == 2 &&
                book?.conversations.first?.turns.first?.form?.state == .waiting &&
                views(resumed).compactMap { $0 as? NSTextView }.contains { $0.accessibilityLabel() == "explain" }
        }
        trace("second same-round question visible")
        let second = views(resumed).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "explain" }!
        precondition(window.makeFirstResponder(second))
        second.insertText("后续确认文本\n第二行", replacementRange: second.selectedRange())
        try await until("second exercise can confirm") { button("确认并继续", in: resumed)?.isEnabled == true }
        click(button("确认并继续", in: resumed)!)
        try await until("the original footer switches from waiting to streamed generation") {
            labels("正在生成回复", in: reader).count == 1 && reader.string.contains("已完成原轮。") &&
                labels("正在生成回复", in: resumed).allSatisfy { $0.isDescendant(of: reader) }
        }
        FileManager.default.createFile(atPath: CommandLine.arguments[4], contents: Data())
        try await until("answer continues same round") {
            let b = await snapshot(path)
            let c = b?.conversations.first
            return c?.turns.map(\.id) == ["original-turn", "unrelated-turn"] &&
                   views(reader).allSatisfy { $0.identifier?.rawValue != "AIPracticeContinuationIndicator" || $0.isHiddenOrHasHiddenAncestor } &&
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
            return field?.stringValue == "首次确认文本" && field?.isEnabled == true && field?.isEditable == false &&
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

    @MainActor static func doubleClick(_ view: NSView, at point: NSPoint) {
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
            context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
        view.mouseDown(with: click)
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

    @MainActor static func labels(_ text: String, in view: NSView) -> [NSView] {
        views(view).filter { item in
            !item.isHiddenOrHasHiddenAncestor && ((item as? NSTextField)?.stringValue == text ||
                (item.accessibilityIdentifier() == "TeXeed.AI.PracticeReplyStamp" && item.accessibilityLabel() == text))
        }
    }

    static func snapshot(_ path: String) async -> AINotebook? {
        var request = BridgeRequest("aiNotebook")
        request.root = path
        return try? await Bridge.required(request)
    }

    static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    @MainActor static func until(_ label: String, interval: Duration = .milliseconds(95),
                                 _ condition: @MainActor () async -> Bool) async throws {
        let clock = ContinuousClock(), deadline = clock.now + .seconds(8)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: interval)
        }
        throw BridgeError(message: "Timed out: " + label)
    }
}
