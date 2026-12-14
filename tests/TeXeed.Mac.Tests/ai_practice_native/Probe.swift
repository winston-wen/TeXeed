import AppKit
import CoreText

@MainActor private final class PracticeProbeWindow: TeXeedWindow {
    var onFocusChange: ((NSResponder?) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let previous = firstResponder
        let accepted = super.makeFirstResponder(responder)
        if firstResponder !== previous { onFocusChange?(firstResponder) }
        return accepted
    }
}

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
        let flags = Set(CommandLine.arguments.dropFirst(5))
        let width: CGFloat
        if flags.contains("--lamp-wrap") { width = 299 }
        else if flags.contains("--wrapped") { width = 300 }
        else if flags.contains("--compression-narrow") { width = 420 }
        else { width = flags.contains("--narrow") ? 479 : 876 }
        let window = PracticeProbeWindow(contentRect: NSRect(x: -2200, y: -1000, width: width, height: 727),
                                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let foreground = ProcessInfo.processInfo.environment["TEXEED_PRACTICE_FOREGROUND"] == "1" &&
            !flags.contains("--measure")
        let previousApp = NSWorkspace.shared.frontmostApplication
        defer {
            if foreground, previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp?.activate() }
        }
        let path = CommandLine.arguments[1]
        func mount(_ view: AIWorkspaceView) {
            if width > 300 {
                window.contentView = view
                return
            }
            // A split pane can stay narrower than the minimum fitting width of a content view.
            let surface = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 727))
            window.contentView = surface
            surface.addSubview(view)
        }
        func makeController(_ view: AIWorkspaceView) -> AIWorkspaceController {
            let controller = AIWorkspaceController(view: view, window: window)
            controller.onProjectTool = { request in
                guard request.name == .list, request.root == path else { return .failure("unexpected project tool") }
                return .inventory(.init(mainFile: "Main.tex", engine: "pdflatex", warnings: [], knownFiles: ["Main.tex"]))
            }
            return controller
        }
        let view = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: width, height: 727))
        mount(view)
        if foreground {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await until("native fixture becomes key") { window.isKeyWindow && NSApp.isActive }
        } else {
            window.orderFront(nil)
        }
        let controller = makeController(view)
        controller.show(root: path)
        trace("shown controller " + path)
        if flags.contains("--unlock-at-send") {
            try await verifyUnlockAtSend(path, view: view, window: window,
                                         recordOldUnlock: flags.contains("--record-unlock-at-send"))
            controller.close()
            await controller.finishCleanup()
            return
        }
        if flags.contains("--ordinary-exercise") {
            let expectedLocked = try await verifyOrdinaryExercise(path, view: view, window: window,
                baseline: flags.contains("--record-discussion"), stopping: flags.contains("--discussion-stop"),
                testUnlockTransition: flags.contains("--unlock-transition"), recordOldUnlock: flags.contains("--record-unlock-transition"))
            controller.close()
            await controller.finishCleanup()
            let reopened = AIWorkspaceView(frame: view.frame)
            mount(reopened)
            let reopenedController = makeController(reopened)
            reopenedController.show(root: path)
            try await until("the submitted form stays locked after reopening") {
                textField("filled", in: reopened)?.isEditable == false &&
                    textField("untouched", in: reopened)?.isEditable == !expectedLocked &&
                    textField("untouched", in: reopened)?.stringValue == "" &&
                    button("乙二", in: reopened)?.isEnabled == !expectedLocked
            }
            return
        }
        try await until("native practice and footer visible") {
            self.textField("answer", in: view) != nil && self.button("确认并继续", in: view) != nil
        }
        trace("native fields and footer found")
        if flags.contains("--end-waiting") {
            try await verifyWaitingStop(path, view: view, window: window)
            controller.close()
            await controller.finishCleanup()
            return
        }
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
        mount(resumed)
        let resumedController = makeController(resumed)
        resumedController.show(root: path)
        try await until("unconfirmed choices restore before any request") {
            textField("answer", in: resumed)?.stringValue == "首次确认文本" &&
                button("看例子", in: resumed)?.state == .on &&
                button("勾选确认", in: resumed)?.state == .on &&
                button("确认并继续", in: resumed)?.isEnabled == true
        }
        if flags.contains("--discussion-editing") {
            let expected = try await verifyDiscussionEditing(path, view: resumed, window: window,
                baseline: flags.contains("--record-discussion"), stopping: flags.contains("--discussion-stop"),
                attaching: flags.contains("--discussion-files"))
            resumedController.close()
            await resumedController.finishCleanup()
            let reopened = AIWorkspaceView(frame: view.frame)
            mount(reopened)
            let reopenedController = makeController(reopened)
            reopenedController.show(root: path)
            try await until("old question and latest draft restore after discussion") {
                textField("answer", in: reopened)?.stringValue == expected &&
                    button(expected == "首次确认文本" ? "看例子" : "看推导", in: reopened)?.state == .on &&
                    button("确认并继续", in: reopened)?.isEnabled == true
            }
            if flags.contains("--discussion-files") {
                precondition(button("旧题资料 · 添加附件 · 已选择 2 项", in: reopened) != nil)
            }
            return
        }
        let reader = views(resumed).compactMap { $0 as? AIReadingTextView }.first!
        let scroll = reader.enclosingScrollView!
        let outer = scroll.contentView
        let waiting = reader.string.components(separatedBy: "等待你确认答案").count - 1 + labels("等待你确认答案", in: reader).count
        let oldConfirm = button("确认并继续", in: resumed)!
        func activate(_ profile: String) async throws {
            var request = BridgeRequest("aiActivate")
            request.profileId = profile
            let profiles: AIProfiles = try await Bridge.required(request)
            precondition(profiles.activeProfileId == profile)
        }
        func checkWrongConnection(_ control: NSButton) async throws {
            try await activate("other")
            let before = await snapshot(path)?.conversations.first
            _ = window.makeFirstResponder(control)
            click(control)
            try await until("the original connection notice") {
                views(resumed).compactMap { $0 as? AIComposerNotice }.contains {
                    !$0.isHiddenOrHasHiddenAncestor && $0.text == "请在 AI 设置中重新激活本轮原先的连接后继续。"
                }
            }
            let after = await snapshot(path)?.conversations.first
            guard before?.turns == after?.turns, before?.draft == after?.draft, control.isEnabled,
                  labels("等待 AI 响应", in: reader).isEmpty else {
                throw BridgeError(message: "A failed connection check changed the form, draft or progress.")
            }
            try await activate("practice")
            resumed.showNotice("")
            resumed.layoutSubtreeIfNeeded()
        }
        let measuring = flags.contains("--measure")
        let recording = flags.contains("--record-retry")
        let modern = views(reader).contains { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeReplyFooter" }
        func frame(_ name: String) -> [Double]? {
            views(reader).first { $0.accessibilityIdentifier() == name && !$0.isHiddenOrHasHiddenAncestor }.map { target in
                let rect = target.convert(target.bounds, to: resumed)
                return [rect.minX, resumed.bounds.height - rect.maxY, rect.width, rect.height]
            }
        }
        if !measuring && width == 876 {
            resumed.layoutSubtreeIfNeeded()
            let rect = oldConfirm.convert(oldConfirm.bounds, to: resumed)
            let end = button("结束本轮", in: resumed).map { $0.convert($0.bounds, to: resumed) }
            let row = frame("TeXeed.AI.PracticeReplyRow"), rule = frame("TeXeed.AI.PracticeReplyRule")
            guard modern, let row, let rule, let end,
                  abs(row[0] - 56) < 0.35 && abs(row[2] - 802) < 0.35 && row[3] == 28,
                  abs(rect.minX - 175) < 0.35 && abs(rect.width - 95) < 0.35 && rect.height == 28,
                  abs(end.minX - 278) < 0.35 && abs(end.width - 80) < 0.35 && end.height == 28,
                  abs(rule[1] - row[1] - 44) < 0.35 && rule[3] == 1,
                  oldConfirm.toolTip == "提交这道题的答案，在本轮继续"
            else { throw BridgeError(message:"KUMA waiting footer mismatch: \(String(describing: row)), \(String(describing: rule)), \(rect), \(String(describing: end))") }
            if !flags.contains("--legacy-retry") {
                let table = views(reader).compactMap { $0 as? AIReadingTable }.first!
                let choice = button("勾选确认", in: resumed)!
                let tableBottom = resumed.bounds.height - table.convert(table.bounds, to: resumed).minY
                let choiceBox = choice.convert(choice.bounds, to: resumed)
                let choiceTop = resumed.bounds.height - choiceBox.maxY
                let choiceBottom = resumed.bounds.height - choiceBox.minY
                guard abs(choiceTop - tableBottom - 16) < 0.1, abs(row[1] - choiceBottom) < 0.1 else {
                    throw BridgeError(message: "Table, choice line, and footer gaps: \(tableBottom), \(choiceTop), \(choiceBottom), \(row[1])")
                }
            }
            trace("waiting footer row=\(row), rule=\(rule), primary x/w/h=\([rect.minX,rect.width,rect.height]), end x/w/h=\([end.minX,end.width,end.height])")
        }
        if flags.contains("--layout-evidence") {
            func region(_ local: NSRect, in child: NSView) -> [CGFloat] {
                let rect = child.convert(local, to: resumed)
                return [rect.minX, resumed.bounds.height - rect.maxY, rect.width, rect.height]
            }
            func text(_ phrase: String, in reader: NSTextView) -> [String: Any]? {
                let range = (reader.string as NSString).range(of: phrase)
                guard range.location != NSNotFound, let layout = reader.layoutManager else { return nil }
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let origin = reader.textContainerOrigin
                let baseline = fragment.minY + origin.y + layout.location(forGlyphAt: glyph).y
                let frame = window.convertFromScreen(reader.firstRect(forCharacterRange: range, actualRange: nil))
                let ink = reader.convert(frame, from: nil)
                return ["frame": region(ink, in: reader),
                        "line": region(fragment.offsetBy(dx: origin.x, dy: origin.y), in: reader),
                        "baseline": resumed.bounds.height - reader.convert(NSPoint(x: 0, y: baseline), to: resumed).y]
            }
            var geometry: [String: Any] = ["viewport": region(outer.bounds, in: outer), "scroll": outer.bounds.minY]
            geometry["footer"] = frame("TeXeed.AI.PracticeReplyFooter")
            for phrase in ["原题", "发送", "请确认后继续。"] { geometry[phrase] = text(phrase, in: reader) }
            for title in ["看推导", "看例子", "勾选确认"] {
                if let control = button(title, in: resumed) { geometry[title] = region(control.bounds, in: control) }
            }
            if let field = textField("answer", in: resumed) { geometry["answer"] = region(field.bounds, in: field) }
            if let table = views(reader).compactMap({ $0 as? AIReadingTable }).first {
                geometry["table"] = region(table.bounds, in: table)
                for phrase in ["控件", "值", "回答"] { geometry[phrase] = text(phrase, in: table.textView) }
            }
            let data = try JSONSerialization.data(withJSONObject: geometry, options: .sortedKeys)
            print("WAITING " + String(decoding: data, as: UTF8.self))
        }
        if flags.contains("--connection-binding") { try await checkWrongConnection(oldConfirm) }
        let recordsFocus = flags.contains("--focus-order")
        if recordsFocus {
            resumed.layoutSubtreeIfNeeded()
            let buttonTop = oldConfirm.convert(oldConfirm.bounds, to: reader).minY
            let target = outer.constrainBoundsRect(NSRect(x: 0, y: buttonTop - 210,
                                                         width: outer.bounds.width, height: outer.bounds.height))
            outer.scroll(to: target.origin)
            scroll.reflectScrolledClipView(outer)
            guard outer.bounds.minY > 100 else { throw BridgeError(message: "The confirmation fixture never scrolled.") }
        }
        let before = outer.bounds.origin.y
        func focusLabel(_ responder: NSResponder?) -> String {
            switch responder {
            case let button as NSButton: return button.accessibilityLabel() ?? button.title
            case let bar as AIPracticeDecisionBar: return "原轮页脚：" + bar.notice.text
            case is AIRetryReplyFooter: return "原轮页脚"
            case window: return "主窗口"
            default: return String(describing: responder)
            }
        }
        _ = window.makeFirstResponder(oldConfirm)
        var confirmationFocus: [String] = []
        if recordsFocus {
            confirmationFocus.append(focusLabel(window.firstResponder))
            window.onFocusChange = { confirmationFocus.append(focusLabel($0)) }
        }
        let initialBytes = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        if flags.contains("--space-confirm") {
            try pressSpace(oldConfirm, window: window, down: true)
            guard oldConfirm.isHighlighted else { throw BridgeError(message: "Space did not hold confirm") }
            try pressSpace(oldConfirm, window: window, down: false)
        } else {
            click(oldConfirm)
            click(oldConfirm)
        }
        if recordsFocus && !measuring {
            guard window.firstResponder === oldConfirm, labels("等待 AI 响应", in: reader).isEmpty else {
                throw BridgeError(message: "The source controls changed before continuation was accepted.")
            }
        }
        let inputMs = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        let entered = CommandLine.arguments[2], release = CommandLine.arguments[3]
        defer { _ = FileManager.default.createFile(atPath: release, contents: Data()) }
        try await until("first continuation reaches the held server request", interval: .milliseconds(8)) {
            FileManager.default.fileExists(atPath: entered)
        }
        try await Task.sleep(for: .milliseconds(40))
        window.onFocusChange = nil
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
            var sample: [String: Any] = ["inputMs": inputMs, "settledMs": settledMs, "liveHeapDeltaBytes": Double(bytes),
                          "visibleReaderControls": Double(visibleControls), "activeLights": Double(dots.count), "outerDelta": drift]
            if recordsFocus { sample["confirmationFocus"] = confirmationFocus; sample["scrollBefore"] = before }
            if flags.contains("--compression") {
                let phases = ["正在压缩工作上下文（已完成 1/3）",
                              "正在压缩工作上下文（已完成 0/3） · 第 2 段：网络连接中断，1 秒后重试 · 第 1 次",
                              "等待 AI 响应"]
                let original = reader.string
                var measurements: [[String: Any]] = []
                let epoch = ContinuousClock.now, memory = heapBytes()
                var sync = 0.0
                for phase in phases {
                    let start = ProcessInfo.processInfo.systemUptime
                    resumed.receive(.init(event: "status", id: nil, text: phase, append: nil, reset: nil))
                    sync += (ProcessInfo.processInfo.systemUptime - start) * 1000
                    try await Task.sleep(for: .milliseconds(110))
                    resumed.layoutSubtreeIfNeeded()
                    guard let row = frame("TeXeed.AI.PracticeReplyRow"),
                          let stamp = frame("TeXeed.AI.PracticeReplyStamp"),
                          let line = frame("TeXeed.AI.PracticeReplyRule"), let dot = dots.first,
                          labels(phase, in: reader).first === pending.first, reader.string == original else {
                        throw BridgeError(message: "Missing original continuation controls")
                    }
                    let lamp = dot.convert(dot.bounds, to: resumed)
                    measurements.append(["row":row, "stamp":stamp, "rule":line,
                        "lamp":[lamp.minX,resumed.bounds.height-lamp.maxY,lamp.width,lamp.height],
                        "focus":window.firstResponder === window, "offset":outer.bounds.minY-before])
                }
                let elapsed = epoch.duration(to: .now).components
                sample["phases"] = measurements
                sample["sync"] = sync
                sample["elapsed"] = Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15
                sample["heap"] = heapBytes() - memory
            }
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
        if recordsFocus {
            let expected = ["确认并继续", "原轮页脚：等待 AI 响应", "主窗口"]
            guard confirmationFocus == expected, !foreground || window.isKeyWindow else {
                throw BridgeError(message: "Confirmation focus: \(confirmationFocus), expected \(expected).")
            }
            trace("Confirmation focus: \(confirmationFocus); scroll \(before) → \(outer.bounds.minY)")
        }
        guard waiting == 1, pending.count == 1, outside.isEmpty, dots.count == 1, abs(drift) < 0.5,
              button("确认并继续", in: resumed) == nil, button("结束本轮", in: resumed) == nil,
              dots[0].bounds.size == NSSize(width: 13, height: 13),
              dots[0].layer?.animationKeys()?.isEmpty == false, window.firstResponder === window,
              let activeRow = frame("TeXeed.AI.PracticeReplyRow"), let rule = frame("TeXeed.AI.PracticeReplyRule"),
              activeRow[3] == 26.5, abs(rule[1] - activeRow[1] - 42.5) < 0.35 else {
            throw BridgeError(message: "The original turn lost its single, stable continuation status.")
        }
        if flags.contains("--continue-reading") {
            try await verifyContinuationReading(path: path, reader: reader, scroll: scroll, window: window)
            resumedController.close()
            await resumedController.finishCleanup()
            window.close()
            return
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
        if !recording {
            doubleClick(stamp, at: NSPoint(x: stamp.bounds.midX, y: stamp.bounds.midY))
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
            // Unfolding reveals the question. Bring the original footer into view before looking for its retry button.
            if let waitingStamp = labels("等待 AI 响应", in: reader).first {
                let row = waitingStamp.convert(waitingStamp.bounds, to: reader)
                var target = outer.bounds
                target.origin.y = row.midY - target.height / 2
                outer.scroll(to: outer.constrainBoundsRect(target).origin)
                scroll.reflectScrolledClipView(outer)
            }
        }
        let stoppedByUser = flags.contains("--user-stop")
        let oldFooter = flags.contains("--legacy-retry")
        func retryButton() -> NSButton? {
            button(oldFooter ? "重试继续" : "↻  重试", in: resumed)
        }
        let checkpoint = heapBytes(), interruptedAt = ProcessInfo.processInfo.systemUptime
        if stoppedByUser {
            let stop = button("停止", in: resumed)!
            _ = window.makeFirstResponder(stop)
            click(stop)
        } else {
            FileManager.default.createFile(atPath: release, contents: Data())
        }
        try await until("AppKit shows retry for the original turn", interval: .milliseconds(8)) { retryButton() != nil }
        let visibleMs = (ProcessInfo.processInfo.systemUptime - interruptedAt) * 1_000
        let visibleHeap = heapBytes() - checkpoint
        if stoppedByUser { FileManager.default.createFile(atPath: release, contents: Data()) }
        try await Task.sleep(for: .milliseconds(180))
        let settledHeap = heapBytes() - checkpoint
        let settledMs = (ProcessInfo.processInfo.systemUptime - interruptedAt) * 1_000
        let expectedReason = stoppedByUser ? "user" : "program"
        let settled = await snapshot(path)?.conversations.first
        guard let stopped = settled?.turns.first, stopped.form?.state == .retry,
              stopped.endReason == expectedReason, settled?.draft == "保留下一条问题草稿",
              let retry = retryButton(), let footer = retry.superview?.superview else {
            throw BridgeError(message: "Confirmed answers or the interruption record were lost.")
        }
        resumed.layoutSubtreeIfNeeded()
        func region(_ item: NSView) -> [Double] {
            let rect = item.convert(item.bounds, to: resumed)
            return [rect.minX, resumed.bounds.height - rect.maxY, rect.width, rect.height]
        }
        let prefix = oldFooter ? "TeXeed.AI.PracticeReply" : "TeXeed.AI.StoppedReply"
        let retryBox = region(retry)
        let rowBox = frame(prefix + "Row"), stampBox = frame(prefix + "Stamp"), ruleBox = frame(prefix + "Rule")
        let stoppedWindowFocus = window.firstResponder === window
        if !oldFooter {
            let target = retry.convert(NSPoint(x: retry.bounds.midX, y: retry.bounds.midY), to: footer.superview)
            func near(_ actual: Double, _ expected: Double) -> Bool { abs(actual - expected) < 0.1 }
            guard footer.accessibilityLabel() == stopped.answerTime, retry.accessibilityLabel() == "重试本轮",
                  footer.hitTest(target) === retry, labels("本轮已中止", in: reader).isEmpty,
                  !recording || stoppedWindowFocus,
                  let rowBox, let stampBox, let ruleBox,
                  near(rowBox[0], 56), near(rowBox[2], width - 74), near(retryBox[2], 50.793), near(retryBox[3], 16.9),
                  near(ruleBox[1] - rowBox[1] - rowBox[3], 16), ruleBox[3] == 1 else {
                throw BridgeError(message: "Stopped footer: size \(resumed.bounds), row \(String(describing: rowBox)), stamp \(String(describing: stampBox)), rule \(String(describing: ruleBox)), retry \(retryBox), hit \(footer.hitTest(target) === retry), focus \(window.firstResponder === window).")
            }
            let aligned = width <= 300
                ? near(retryBox[0], rowBox[0] + 12) && near(retryBox[1], rowBox[1] + stampBox[3]) && near(rowBox[3], 43.4)
                : near(retryBox[0], stampBox[0] + stampBox[2] + 12) && near(retryBox[1], rowBox[1] + 4.8) && near(rowBox[3], 26.5)
            guard aligned else { throw BridgeError(message: "Retry geometry differs from KUMA: \(rowBox), \(stampBox), \(retryBox)") }
        }
        let controls = views(reader).filter {
            ($0 is NSControl || $0 is NSTextView) && $0 !== reader && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
        var keyboard: [String] = []
        if !oldFooter {
            func tab(backward: Bool = false) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: backward ? [.shift] : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
                window.firstResponder?.keyDown(with: event)
                if window.firstResponder === footer { keyboard.append("页脚") }
                else if window.firstResponder === retry { keyboard.append("重试本轮") }
                else if window.firstResponder === reader,
                        reader.selectedRange().location == (reader.string as NSString).range(of: "另一个后来问题").location {
                    keyboard.append("下一轮题面")
                } else { keyboard.append(String(describing: window.firstResponder)) }
            }
            _ = window.makeFirstResponder(footer)
            tab(); tab(); tab(backward: true); tab(backward: true)
            guard keyboard == ["重试本轮", "下一轮题面", "重试本轮", "页脚"] else {
                throw BridgeError(message: "Stopped footer keyboard order: \(keyboard)")
            }
        }
        if recording {
            let sample: [String: Any] = ["width": width, "reason": expectedReason, "text": stopped.answerTime,
                "label": retry.title, "accessibleLabel": retry.accessibilityLabel() ?? "",
                "syntheticStamp": !labels("本轮已中止", in: reader).isEmpty,
                "windowFocus": stoppedWindowFocus, "button": retryBox, "footer": region(footer),
                "row": rowBox ?? [], "stamp": stampBox ?? [], "rule": ruleBox ?? [],
                "visibleMs": visibleMs, "settledMs": settledMs, "visibleHeap": visibleHeap, "settledHeap": settledHeap,
                "visibleControls": controls, "keyboard": keyboard]
            let encoded = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
            print(String(decoding: encoded, as: UTF8.self))
        }
        if flags.contains("--connection-binding") { try await checkWrongConnection(retry) }
        _ = window.makeFirstResponder(retry)
        var retryFocus: [String] = []
        if recordsFocus && !oldFooter {
            retryFocus.append(focusLabel(window.firstResponder))
            window.onFocusChange = { retryFocus.append(focusLabel($0)) }
        }
        click(retry)
        if !oldFooter, window.firstResponder !== footer {
            throw BridgeError(message: "Retry did not hand keyboard focus to its footer before sending.")
        }
        try await until("second native textarea appears in same turn") {
            let book = await snapshot(path)
            return book?.conversations.first?.turns.count == 2 &&
                book?.conversations.first?.turns.first?.form?.state == .waiting &&
                views(resumed).compactMap { $0 as? NSTextView }.contains { $0.accessibilityLabel() == "explain" }
        }
        window.onFocusChange = nil
        if recordsFocus && !oldFooter {
            let expected = ["重试本轮", "原轮页脚", "主窗口"]
            guard retryFocus == expected else { throw BridgeError(message: "Retry focus: \(retryFocus), expected \(expected).") }
            trace("Retry focus: \(retryFocus)")
        }
        trace("second same-round question visible")
        let second = views(resumed).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "explain" }!
        precondition(window.makeFirstResponder(second))
        second.insertText("后续确认文本\n第二行", replacementRange: second.selectedRange())
        try await until("second exercise can confirm") { button("确认并继续", in: resumed)?.isEnabled == true }
        click(button("确认并继续", in: resumed)!)
        try await until("the original footer switches from waiting to generation") {
            labels("正在生成回复", in: reader).count == 1 &&
                labels("正在生成回复", in: resumed).allSatisfy { $0.isDescendant(of: reader) }
        }
        try await Task.sleep(for: .milliseconds(160))
        guard !reader.string.contains("已完成原轮。") else {
            throw BridgeError(message: "Unpublished same-round output appeared before the bridge completed.")
        }
        FileManager.default.createFile(atPath: CommandLine.arguments[4], contents: Data())
        try await until("answer continues same round") {
            let b = await snapshot(path)
            let c = b?.conversations.first
            return c?.turns.map(\.id) == ["original-turn", "unrelated-turn"] &&
                   reader.string.contains("已完成原轮。") && labels("正在生成回复", in: reader).isEmpty &&
                   c?.turns.first?.answer.contains("已完成原轮。") == true && c?.draft == "保留下一条问题草稿"
        }
        trace("finished same round")
        resumedController.close()
        await resumedController.finishCleanup()
        let reopened = AIWorkspaceView(frame: view.frame)
        mount(reopened)
        let reopenedController = makeController(reopened)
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

    @MainActor private static func verifyUnlockAtSend(_ path: String, view: AIWorkspaceView,
                                                      window: NSWindow, recordOldUnlock: Bool) async throws {
        let entered = URL(fileURLWithPath: CommandLine.arguments[2])
        let finish = URL(fileURLWithPath: CommandLine.arguments[4])
        let files = FileManager.default
        let composer = views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }!
        let send = views(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "发送" }!
        let stop = views(view).compactMap { $0 as? NSButton }.first { $0.title == "停止" }!
        func prepare(_ text: String) {
            _ = window.makeFirstResponder(composer)
            composer.insertText(text, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        }
        func unlockButton() -> NSButton? {
            NSApp.windows.first { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlock" && $0.isVisible }?
                .contentView.flatMap { button("解锁本轮题目", in: $0) }
        }
        try await until("ready to submit both ordinary forms") { textField("untouched", in: view)?.isEditable == true && send.isEnabled }
        try Data().write(to: finish)
        prepare("先提交本次普通练习。")
        send.performClick(nil)
        try await until("first reply and submissions finished") {
            files.fileExists(atPath: entered.path) && stop.isHidden && textField("untouched", in: view)?.isEditable == false
        }
        try files.removeItem(at: entered)
        try files.removeItem(at: finish)
        prepare("再发一条独立的讨论。")
        let field = textField("untouched", in: view) as! AIPracticeReadOnlyField
        field.scrollToVisible(field.bounds)
        precondition(window.makeFirstResponder(field))
        field.onReadOnlyActivation?()
        try await until("idle unlock notice is available") { unlockButton()?.isEnabled == true }
        let original = unlockButton()!
        let originalFrame = original.window?.frame
        let focus = window.firstResponder
        let beforeHeap = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        send.performClick(nil)
        try await until("second ordinary discussion is held by the loopback", interval: .milliseconds(10)) {
            files.fileExists(atPath: entered.path) && !stop.isHidden
        }
        let heldMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let held = unlockButton()
        let heldHeap = heapBytes() - beforeHeap
        let remainedAtAnchor = held?.window?.frame == originalFrame && held != nil
        let focusedSource = window.firstResponder === focus && field.currentEditor() != nil
        let visibleControls = views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        if !recordOldUnlock {
            precondition(held === original && held?.isEnabled == true && remainedAtAnchor && focusedSource)
        }
        var commandFocusedAfterClick = false, clickDelivered = false
        if let held = held as? ActionButton, held.isEnabled, let popup = held.window {
            let point = held.convert(NSPoint(x: held.bounds.midX, y: held.bounds.midY), to: nil)
            func mouse(_ phase: NSEvent.EventType, pressure: Float) -> NSEvent {
                NSEvent.mouseEvent(with: phase, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: pressure)!
            }
            let action = held.fire
            held.fire = { clickDelivered = true; action?() }
            NSApp.postEvent(mouse(.leftMouseUp, pressure: 0), atStart: true)
            held.mouseDown(with: mouse(.leftMouseDown, pressure: 1))
            held.fire = action
            commandFocusedAfterClick = popup.firstResponder === held && window.firstResponder === focus
            if !recordOldUnlock { precondition(clickDelivered && commandFocusedAfterClick) }
        }
        let whileHeld = await snapshot(path)?.conversations.first
        precondition(whileHeld?.turns[1].form?.canUnlock == true)
        let survivedClick = unlockButton() === original
        let released = ProcessInfo.processInfo.systemUptime
        try Data().write(to: finish)
        try await until("second ordinary reply finished", interval: .milliseconds(10)) { stop.isHidden }
        try await Task.sleep(for: .milliseconds(120))
        let settled = unlockButton()
        if !recordOldUnlock {
            precondition(survivedClick && settled === original && settled?.isEnabled == true && settled?.window?.frame == originalFrame)
        }
        let settledHeap = heapBytes() - beforeHeap
        let settledMs = (ProcessInfo.processInfo.systemUptime - released) * 1000
        let metrics: [String: Any] = ["heldMs": heldMs, "heldHeapBytes": heldHeap, "settledMs": settledMs,
            "settledHeapBytes": settledHeap, "visibleControls": visibleControls, "popupControlsWhileHeld": held == nil ? 0 : 1,
            "sameButtonWhileHeld": held === original, "enabledWhileHeld": held?.isEnabled == true,
            "sameAnchorWhileHeld": remainedAtAnchor, "sourceFocusedWhileHeld": focusedSource,
            "popupSurvivedClick": survivedClick, "clickDelivered": clickDelivered, "commandFocusedAfterClick": commandFocusedAfterClick,
            "sameButtonAtEnd": settled === original,
            "enabledAtEnd": settled?.isEnabled == true]
        let saved = await snapshot(path)?.conversations.first
        precondition(saved?.turns.count == 4 && saved?.turns[1].form?.canUnlock == true && saved?.draft.isEmpty == true)
        print(String(decoding: try JSONSerialization.data(withJSONObject: metrics, options: .sortedKeys), as: UTF8.self))
    }

    @MainActor private static func verifyOrdinaryExercise(_ path: String, view: AIWorkspaceView,
                                                         window: NSWindow, baseline: Bool, stopping: Bool,
                                                         testUnlockTransition: Bool, recordOldUnlock: Bool) async throws -> Bool {
        let entered = CommandLine.arguments[2]
        let finish = URL(fileURLWithPath: CommandLine.arguments[4])
        try await until("two independently editable ordinary forms") {
            textField("filled", in: view)?.stringValue == "已填入并提交这份答案" &&
                textField("filled", in: view)?.isEditable == true && textField("untouched", in: view)?.isEditable == true
        }
        let composer = views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }!
        let send = views(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "发送" }!
        let stop = views(view).compactMap { $0 as? NSButton }.first { $0.title == "停止" }!
        try await until("ready to send an ordinary practice submission") { send.isEnabled }
        _ = window.makeFirstResponder(composer)
        composer.insertText("这是一轮独立的普通讨论。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        let beforeHeap = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        send.performClick(nil)
        let pollInterval: Duration = testUnlockTransition ? .milliseconds(10) : .milliseconds(95)
        try await until("ordinary submission reaches the held loopback", interval: pollInterval) {
            FileManager.default.fileExists(atPath: entered)
        }
        let heldMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let submitted = textField("filled", in: view)!
        let untouched = textField("untouched", in: view) as! AIPracticeReadOnlyField
        let submittedLocked = !submitted.isEditable, blankLocked = !untouched.isEditable
        let radioDisabled = button("乙二", in: view)?.isEnabled == false
        let visibleControls = views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let heldHeap = heapBytes() - beforeHeap
        let state = await snapshot(path)?.conversations.first
        precondition(state?.turns[0].form?.blocks.first?.fields.first?.locked == true)
        let blankSubmission = state?.turns[1].form?.canUnlock == true
        precondition(submittedLocked && blankLocked && radioDisabled && (baseline || blankSubmission))
        if testUnlockTransition {
            _ = window.makeFirstResponder(composer)
            composer.insertText("在回复期间保留的草稿", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        }
        func unlockButton() -> NSButton? {
            NSApp.windows.first { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlock" && $0.isVisible }?
                .contentView.flatMap { button("解锁本轮题目", in: $0) }
        }
        untouched.scrollToVisible(untouched.bounds)
        precondition(window.makeFirstResponder(untouched))
        untouched.onReadOnlyActivation?()
        if !baseline { try await until("the busy unlock command is visible and disabled") { unlockButton()?.isEnabled == false } }
        let popupWhileHeld = unlockButton()?.isEnabled == false
        let busyButton = testUnlockTransition ? unlockButton() : nil
        let busyFrame = busyButton?.window?.frame
        let busyFocus = testUnlockTransition ? window.firstResponder : nil
        func tab() {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
            window.sendEvent(event)
        }
        var busyTabKeptFocus = false
        if testUnlockTransition {
            tab()
            busyTabKeptFocus = window.firstResponder === busyFocus && untouched.currentEditor() != nil
            if !recordOldUnlock { precondition(busyTabKeptFocus && unlockButton()?.isEnabled == false) }
            if !busyTabKeptFocus {
                _ = window.makeFirstResponder(untouched)
                untouched.onReadOnlyActivation?()
            }
        }
        precondition(untouched.stringValue.isEmpty && button("乙二", in: view)?.state == .off)
        let released = ProcessInfo.processInfo.systemUptime
        if stopping { stop.performClick(nil) }
        else { try Data().write(to: finish) }
        try await until("ordinary form states persist after the discussion", interval: pollInterval) {
            guard stop.isHidden, let field = textField("untouched", in: view), field.isEditable == !blankSubmission,
                  textField("filled", in: view)?.isEditable == false else { return false }
            return (field.currentEditor()?.string ?? field.stringValue).isEmpty
        }
        try await Task.sleep(for: .milliseconds(120))
        let settledMs = (ProcessInfo.processInfo.systemUptime - released) * 1000
        let settledHeap = heapBytes() - beforeHeap
        let settledButton = testUnlockTransition ? unlockButton() : nil
        var metrics: [String: Any] = ["submittedLocked": submittedLocked, "blankSubmitted": blankSubmission,
            "heldMs": heldMs, "visibleControls": visibleControls, "heldHeapBytes": heldHeap,
            "replySettledMs": settledMs, "settledHeapBytes": settledHeap, "popupWhileHeld": popupWhileHeld]
        if testUnlockTransition {
            metrics["busyTabKeptFocus"] = busyTabKeptFocus
            metrics["popupSurvivesReply"] = settledButton != nil
            metrics["reusedCommand"] = busyButton != nil && settledButton === busyButton
            metrics["enabledBeforeReopen"] = settledButton?.isEnabled == true
            metrics["popupFrameUnchanged"] = busyFrame != nil && settledButton?.window?.frame == busyFrame
            metrics["sourceReused"] = textField("untouched", in: view) === untouched
            metrics["focusUnchanged"] = window.firstResponder === busyFocus
            if !recordOldUnlock {
                precondition(settledButton === busyButton && settledButton?.isEnabled == false && settledButton?.window?.frame == busyFrame)
                precondition(textField("untouched", in: view) === untouched && untouched.currentEditor() != nil && window.firstResponder === busyFocus)
            }
        }
        let reopening = ProcessInfo.processInfo.systemUptime
        if !baseline {
            if testUnlockTransition { tab() }
            else { (textField("untouched", in: view) as! AIPracticeReadOnlyField).onReadOnlyActivation?() }
            try await until("the unlock command is available after the discussion", interval: pollInterval) { unlockButton()?.isEnabled == true }
        }
        let saved = await snapshot(path)?.conversations.first?.turns[1].form?.blocks.first?.fields.first?.value == ""
        precondition(saved)
        metrics["blankPreserved"] = saved
        if testUnlockTransition {
            metrics["reactivationMs"] = (ProcessInfo.processInfo.systemUptime - reopening) * 1000
            precondition(unlockButton()?.window?.firstResponder === unlockButton() && window.firstResponder === busyFocus)
            let unlocking = ProcessInfo.processInfo.systemUptime
            unlockButton()?.performClick(nil)
            try await until("the selected exercise alone reopens", interval: pollInterval) {
                textField("untouched", in: view)?.isEditable == true &&
                    textField("filled", in: view)?.isEditable == false && unlockButton() == nil
            }
            let unlocked = await snapshot(path)?.conversations.first
            precondition(unlocked?.draft == "在回复期间保留的草稿" && unlocked?.turns[1].form?.canUnlock == false)
            metrics["selectedFormReopened"] = true
            metrics["unlockSettledMs"] = (ProcessInfo.processInfo.systemUptime - unlocking) * 1000
            metrics["unlockHeapBytes"] = heapBytes() - beforeHeap
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: metrics, options: .sortedKeys), as: UTF8.self))
        return blankSubmission && !testUnlockTransition
    }

    @MainActor private static func verifyDiscussionEditing(_ path: String, view: AIWorkspaceView,
                                                          window: NSWindow, baseline: Bool, stopping: Bool,
                                                          attaching: Bool) async throws -> String {
        let entered = CommandLine.arguments[2]
        let finish = URL(fileURLWithPath: CommandLine.arguments[4])
        let composer = views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }!
        let send = views(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "发送" }!
        let stop = views(view).compactMap { $0 as? NSButton }.first { $0.title == "停止" }!
        try await until("ready to start another discussion") { send.isEnabled }
        _ = window.makeFirstResponder(composer)
        composer.insertText("这是一轮独立的讨论。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        let beforeHeap = heapBytes()
        let start = ProcessInfo.processInfo.systemUptime
        send.performClick(nil)
        try await until("discussion enters the held loopback response") { FileManager.default.fileExists(atPath: entered) }
        let heldMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        view.layoutSubtreeIfNeeded()
        let field = textField("answer", in: view)!
        field.scrollToVisible(field.bounds)
        let option = button("看推导", in: view)!
        let confirm = button("确认并继续", in: view)!
        let editable = field.isEditable && option.isEnabled
        let canConfirm = confirm.isEnabled
        let canEnd = button("结束本轮", in: view)?.isEnabled == true
        let count = views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let heldHeap = heapBytes() - beforeHeap
        precondition(!canConfirm && !canEnd)
        if !baseline && !editable { throw BridgeError(message: "The earlier draft is locked during another discussion.") }

        func type(_ value: String) -> NSTextView {
            let field = textField("answer", in: view)!
            precondition(window.makeFirstResponder(field))
            let editor = field.currentEditor() as! NSTextView
            editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return editor
        }
        func answer(_ value: String) async -> Bool {
            let state = await snapshot(path)?.conversations.first?.turns.first?.form
            return state?.state == .waiting && state?.blocks.flatMap(\.fields).contains { $0.id == "answer" && $0.value == value } == true
        }
        let expected = editable ? "响应前最后一次作答" : "首次确认文本"
        var replyFocus: NSTextView?
        if editable {
            _ = type("响应等待中的作答")
            option.performClick(nil)
            try await until("earlier edits are saved while the reply stays held") {
                await answer("响应等待中的作答") && button("确认并继续", in: view)?.isEnabled == false
            }
            if attaching {
                let file = views(view).compactMap { $0 as? AIPracticeFileButton }.first!
                precondition(file.isEnabled && window.makeFirstResponder(file))
                file.performPickerSelection(.upload)
                try await until("the older question opens the project window's picker") { window.attachedSheet is NSOpenPanel }
                let picker = window.attachedSheet as! NSOpenPanel
                precondition(picker.sheetParent === window && picker.title == "选择要上传的文件")
                try await until("the chooser saves during-proof.txt in the older question", timeout: .seconds(55)) {
                    window.attachedSheet == nil && file.title.contains("已选择 2 项")
                }
                precondition(window.firstResponder === file)
            }
            replyFocus = type(expected)
        }
        let released = ProcessInfo.processInfo.systemUptime
        if stopping { stop.performClick(nil) }
        else { try Data().write(to: finish) }
        try await until("final reply and latest old draft are visible together") {
            let received = views(view).compactMap { $0 as? AIReadingTextView }.contains { $0.string.contains("讨论已完成。") }
            let text = textField("answer", in: view)
            let shown = text?.currentEditor()?.string ?? text?.stringValue
            return (stopping ? stop.toolTip == "停止等待并结束本轮" : received) && shown == expected &&
                button("确认并继续", in: view)?.isEnabled == true
        }
        try await Task.sleep(for: .milliseconds(120))
        let settled = (ProcessInfo.processInfo.systemUptime - released) * 1000
        let displayed = textField("answer", in: view)
        precondition((displayed?.currentEditor()?.string ?? displayed?.stringValue) == expected)
        let keptFocus = replyFocus != nil && window.firstResponder === replyFocus && displayed?.currentEditor() === replyFocus
        if editable && !stopping && !keptFocus {
            throw BridgeError(message: "The completed reply moved focus away from the earlier answer.")
        }
        precondition(button(editable ? "看推导" : "看例子", in: view)?.state == .on)
        let saved = await answer(expected)
        precondition(saved)
        let result: [String: Any] = ["textEditable": editable, "confirmEnabled": canConfirm, "endEnabled": canEnd,
            "heldMs": heldMs, "visibleControls": count, "heldHeapBytes": heldHeap, "replySettledMs": settled,
            "settledHeapBytes": heapBytes() - beforeHeap, "newestDraftSaved": saved, "keptFocus": keptFocus]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
        return expected
    }

    @MainActor private static func verifyContinuationReading(path: String, reader: AIReadingTextView,
                                                              scroll: NSScrollView, window: NSWindow) async throws {
        let outer = scroll.contentView
        let flags = Set(CommandLine.arguments.dropFirst(5))
        let recordBaseline = flags.contains("--record-continuation")
        let clock = ContinuousClock()
        let finish = URL(fileURLWithPath: CommandLine.arguments[4])
        let answerLandmark = "后来问题的第 18 段。"
        func landmarkY() -> CGFloat? {
            let range = (reader.string as NSString).range(of: answerLandmark)
            guard range.location != NSNotFound, let layout = reader.layoutManager else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + reader.textContainerOrigin.y - outer.bounds.minY
        }
        func wheelDown(_ distance: Int32) {
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -distance, wheel2: 0, wheel3: 0)
            if let wheel, let event = NSEvent(cgEvent: wheel) { scroll.scrollWheel(with: event) }
        }
        guard let landmark = landmarkY() else { throw BridgeError(message: "Later-turn paragraph missing.") }
        outer.scroll(to: NSPoint(x: 0, y: outer.bounds.minY + landmark - outer.bounds.height * 0.55))
        scroll.reflectScrolledClipView(outer)
        let prior = outer.bounds.minY
        wheelDown(68)
        try await until("wheel travels within the later turn", interval: .milliseconds(10)) { outer.bounds.minY > prior }
        try await Task.sleep(for: .milliseconds(160))
        guard let startY = landmarkY(), startY > 20, startY < outer.bounds.height - 20 else {
            throw BridgeError(message: "Later-turn paragraph outside the measured viewport.")
        }
        let initialHeap = heapBytes()
        let started = clock.now
        FileManager.default.createFile(atPath: finish.appendingPathExtension("emit").path, contents: Data())
        try await until("the held server flushes the reply fragment", interval: .milliseconds(10)) {
            FileManager.default.fileExists(atPath: finish.appendingPathExtension("sent").path)
        }
        try await Task.sleep(for: .milliseconds(160))
        let interimElapsed = started.duration(to: clock.now)
        let interimHeap = heapBytes() - initialHeap
        let unpublished = reader.string.contains("已完成原轮。")
        let interim = landmarkY() ?? 0
        wheelDown(38)
        let beforeRelease = landmarkY() ?? 0
        let focus = window.firstResponder
        let finalHeapStart = heapBytes()
        let released = clock.now
        FileManager.default.createFile(atPath: finish.path, contents: Data())
        try await until("answer continues same round", interval: .milliseconds(12)) {
            let b = await snapshot(path)
            let c = b?.conversations.first
            return c?.turns.map(\.id) == ["original-turn", "unrelated-turn"] &&
                   reader.string.contains("原轮续答的第 28 段。") && labels("正在生成回复", in: reader).isEmpty &&
                   views(reader).allSatisfy { $0.identifier?.rawValue != "AIPracticeContinuationIndicator" || $0.isHiddenOrHasHiddenAncestor } &&
                   c?.turns.first?.answer.contains("已完成原轮。") == true && c?.draft == "保留下一条问题草稿"
        }
        do {
            let displayed = released.duration(to: clock.now)
            try await Task.sleep(for: .milliseconds(160))
            let settled = released.duration(to: clock.now)
            let finalHeap = heapBytes() - finalHeapStart
            let final = landmarkY() ?? 0
            let visibleControls = views(reader).filter {
                ($0 is NSControl || $0 is NSTextView) && $0 !== reader && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            func milliseconds(_ span: Duration) -> Double {
                Double(span.components.seconds) * 1000 + Double(span.components.attoseconds) / 1e15
            }
            let focusStable = window.firstResponder === focus
            let sample: [String: Any] = ["partialInReadingArea": unpublished, "startY": startY, "streamY": interim,
                "beforeReleaseY": beforeRelease, "finalY": final, "focusStable": focusStable, "visibleControls": visibleControls,
                "streamSettledMs": milliseconds(interimElapsed), "finalVisibleMs": milliseconds(displayed),
                "finalSettledMs": milliseconds(settled), "streamHeapBytes": interimHeap, "finalHeapBytes": finalHeap]
            print(String(decoding: try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys), as: UTF8.self))
            if !recordBaseline, (abs(interim - startY) > 0.5 || interim - beforeRelease < 10 ||
                                 abs(final - beforeRelease) > 0.5 || !focusStable) {
                throw BridgeError(message: "Earlier continuation displaced later reading: \(startY), \(interim), \(beforeRelease), \(final), focus held: \(focusStable).")
            }
        }
        if !recordBaseline && unpublished {
            throw BridgeError(message: "Unpublished same-round output appeared before the bridge completed.")
        }
    }

    @MainActor static func pressSpace(_ button: NSButton, window: NSWindow, down: Bool) throws {
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ",
            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) else { throw BridgeError(message: "Space") }
        if down { button.keyDown(with: event) } else { button.keyUp(with: event) }
    }

    @MainActor static func verifyWaitingStop(_ path: String, view: AIWorkspaceView, window: NSWindow) async throws {
        let composer = views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }!
        func edit(_ text: String) {
            _ = window.makeFirstResponder(composer)
            composer.insertText(text, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        }
        func lamps() -> Int { views(view).filter { $0 is AIPracticeLamp && !$0.isHiddenOrHasHiddenAncestor }.count }
        guard lamps() == 2, button("发送", in: view) != nil else { throw BridgeError(message: "Missing pending exercises") }
        edit("  ")
        guard let stop = button("停止", in: view), stop.toolTip == "停止等待并结束本轮",
              button("发送", in: view) == nil else { throw BridgeError(message: "Whitespace should offer stop") }
        edit("独立的新问题")
        guard button("发送", in: view) != nil && button("停止", in: view) == nil else {
            throw BridgeError(message: "New message did not restore Send")
        }
        edit("")
        click(stop)
        try await until("only the latest waiting turn ends") {
            guard let turns = await snapshot(path)?.conversations.first?.turns else { return false }
            return turns.count == 3 && turns[0].form?.state == .waiting && turns[1].form?.state == .finished &&
                lamps() == 1 && button("停止", in: view) != nil
        }
        edit("结束时保留这份草稿")
        let end = button("结束本轮", in: view)!
        _ = window.makeFirstResponder(end)
        try pressSpace(end, window: window, down: true)
        _ = window.makeFirstResponder(composer)
        try pressSpace(end, window: window, down: false)
        guard lamps() == 1, !end.isHighlighted else { throw BridgeError(message: "Blur failed to cancel end") }
        _ = window.makeFirstResponder(end)
        try pressSpace(end, window: window, down: true)
        try pressSpace(end, window: window, down: false)
        try await until("remaining turn closed with draft preserved") {
            let c = await snapshot(path)?.conversations.first
            return c?.turns.first?.form?.state == .finished && c?.draft == composer.string &&
                composer.string == "结束时保留这份草稿" && lamps() == 0 && button("发送", in: view) != nil
        }
        print("PASS latest waiting turn, whitespace, draft, end on Space release and cancel on blur")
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

    @MainActor static func until(_ label: String, interval: Duration = .milliseconds(95), timeout: Duration = .seconds(8),
                                 _ condition: @MainActor () async -> Bool) async throws {
        let clock = ContinuousClock(), deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: interval)
        }
        throw BridgeError(message: "Timed out: " + label)
    }
}
