import AppKit

// AppKit otherwise shrinks the 727 pt fixture to fit the runner's visible desktop.
@MainActor private final class QueueTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor struct AIQueueProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.dropFirst(3).contains("--steering") {
                    try await runSteering()
                    print("PASS AppKit active steering, conversion, exact matching turn and independent draft")
                } else {
                    try await run()
                    print("PASS AppKit queue FIFO, live handoff, pause/resume and independent draft")
                }
                exit(0)
            }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let comparison = CommandLine.arguments.dropFirst(3).contains("--measurement")
        let started = clock()
        let initialHeap = heap()
        let window = QueueTestWindow(contentRect: NSRect(x: 80, y: 80, width: 876, height: 727), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        if ProcessInfo.processInfo.environment["TEXEED_QUEUE_OFFSCREEN"] == "1" { window.alphaValue = 0 }
        let view = AIWorkspaceView(frame: window.contentLayoutRect)
        view.applyTheme(dark: true)
        let controller = AIWorkspaceController(view: view, window: window)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        controller.show(root: project, selecting: "one")
        let composer = try textView("AI 对话输入", in: view)
        try await until("conversation opened in the native input view") { controller.currentConversationID == "one" && composer.isEditable }
        try check(queuePanel(view) == nil, "The idle composer allocated the hidden queue panel")
        var geometry: [String: Any] = [:]
        var measures = ["openMs": clock() - started, "openLiveBytes": Double(heap() - initialHeap),
                        "idleControls": Double(controls(view))]
        let queueAction = button("排队作为下一轮", in: view)
        if let queueAction { try check(!queueAction.isEnabled, "Queue action was available before a request") }
        let annotationOnly = CommandLine.arguments.contains("--annotation-only")
        if !annotationOnly { write("initial run", to: composer, in: window) }
        let send = try require("send action", button("发送", in: view))
        try check(send.isEnabled && composer.string == (annotationOnly ? "" : "initial run"), "Initial draft was not typed")
        let sendStart = clock()
        send.performClick(nil)
        do {
            try await until("first mocked response still active") {
                FileManager.default.fileExists(atPath: output.appendingPathComponent("request-0").path) && composer.string.isEmpty
            }
        } catch {
            print("Initial response state: \(visibleLabels(view)); draft=\(composer.string)")
            try? capture(view, to: output.appendingPathComponent("initial-failure.png"))
            throw error
        }
        measures["firstAcceptedMs"] = clock() - sendStart
        measures["activeLiveBytes"] = Double(heap() - initialHeap)
        measures["activeControls"] = Double(controls(view))
        if annotationOnly {
            try await until("pending count cleared while the response is held") {
                button("引用 · 0", in: view) != nil && button("停止", in: view) != nil
            }
            try Data().write(to: output.appendingPathComponent("release-0"))
            try await until("annotation-only answer saved") { button("停止", in: view) == nil && transcript(view).contains("mock: 0") }
            try store(measures, in: output)
            window.orderOut(nil)
            return
        }
        if comparison, queueAction == nil {
            try Data().write(to: output.appendingPathComponent("release-0"))
            try await until("historical normal send persisted") { button("停止", in: view) == nil && transcript(view).contains("mock: 0") }
            try store(measures, in: output)
            window.orderOut(nil)
            return
        }
        #if TAB_ACTIVITY
        try await verifyTabs(controller, view, window, project: project, output: output)
        #endif
        let queue = try require("queue action", queueAction)

        let draftA = "queued 1"
        let draftB = "queued 2"
        write(draftA, to: composer, in: window)
        try check(queue.isEnabled, "Queue action was disabled while running with a draft")
        let enqueueStart = clock()
        let enqueueHeap = heap()
        queue.performClick(nil)
        try await until("first message saved in the actual queue and draft cleared") { labels(view) == ["排队 · 等待  queued 1"] && composer.string.isEmpty }
        let panel = try require("native queue panel after the first item", queuePanel(view))
        geometry["one"] = geometryOfQueue(view)
        if !comparison {
            try validateQueueGeometry(geometry["one"], count: 1, paused: false)
            try capture(view, to: output.appendingPathComponent("waiting-one.png"))
        }
        measures["enqueueMs"] = clock() - enqueueStart
        measures["enqueueLiveBytes"] = Double(heap() - enqueueHeap)
        write(draftB, to: composer, in: window)
        queue.performClick(nil)
        try await until("both pending rows are visible") { labels(view) == ["排队 · 等待  queued 1", "排队 · 等待  queued 2"] }
        geometry["two"] = geometryOfQueue(view)
        if !comparison {
            try validateQueueGeometry(geometry["two"], count: 2, paused: false)
            let first = try require("first queued row", queueRow(draftA, in: view))
            let remove = try require("first delete", button("×", in: first))
            let boundary = try require("first up", button("上移", in: first))
            try check(window.makeFirstResponder(remove), "Could not focus first command")
            let tab = try require("tab key", NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
            remove.keyDown(with: tab)
            let next = button("转为引导", in: first) ?? button("下移", in: first)
            try check(window.firstResponder === next, "Tab must follow right docking order: \(String(describing: window.firstResponder))")
            if next?.title == "转为引导" {
                next?.keyDown(with: tab)
                try check(window.firstResponder === button("下移", in: first), "Tab from Convert did not reach Down")
            }
            try check(window.makeFirstResponder(boundary), "Could not focus boundary command")
            boundary.performClick(nil)
            try await until("boundary save settles") { composer.isEditable }
            try check(window.firstResponder === boundary && labels(view) == ["排队 · 等待  queued 1", "排队 · 等待  queued 2"],
                      "Boundary command dropped focus or reordered")
        }
        measures["twoRowControls"] = Double(controls(view))
        let second = try require("second queue row", queueRow(draftB, in: view))
        let reorderStart = clock()
        let move = try require("move up", button("上移", in: second))
        if !comparison { _ = window.makeFirstResponder(move) }
        move.performClick(nil)
        try await until("up moves the second draft before the first") { labels(view) == ["排队 · 等待  queued 2", "排队 · 等待  queued 1"] }
        measures["reorderMs"] = clock() - reorderStart
        if !comparison { try check(window.firstResponder === window, "A successful move did not restore window focus") }
        try require("move down", button("下移", in: require("queued row after reorder", queueRow(draftB, in: view)))).performClick(nil)
        try await until("down reverses the reorder") { labels(view) == ["排队 · 等待  queued 1", "排队 · 等待  queued 2"] }
        try require("edit queued text", button("编辑消息文字", in: require("queue row after moving", queueRow(draftB, in: view)))).performClick(nil)
        let inline = try textView("编辑排队消息", in: view)
        try check(window.firstResponder === inline && inline.string == draftB, "Queue editor did not open with its own draft and focus")
        geometry["inline"] = geometryOfQueue(view)
        if !comparison {
            guard let editor = (geometry["inline"] as? [String: Any])?["edit"] as? [Double] else { throw Failure(errorDescription: "Missing inline queue editor rectangle") }
            try check(abs(editor[3] - 45) < 0.3 && button("取消", in: panel) == nil, "Queue editor geometry or actions differ")
            try capture(view, to: output.appendingPathComponent("inline.png"))
        }
        write("queued 2 revised", to: inline, in: window)
        let editStart = clock()
        try require("save queued text", button("保存消息文字", in: view)).performClick(nil)
        try await until("queue edit saved without altering row order") { labels(view) == ["排队 · 等待  queued 1", "排队 · 等待  queued 2 revised"] }
        measures["editMs"] = clock() - editStart
        write("independent current draft", to: composer, in: window)
        try check(transcript(view).components(separatedBy: "initial run").count == 2 && !transcript(view).contains("程序中止"),
                  "A queue refresh duplicated the active question or showed an interruption during the live answer")
        if !comparison {
            try capture(view, to: output.appendingPathComponent("waiting.png"))
            window.setContentSize(NSSize(width: 390, height: 727))
            view.layoutSubtreeIfNeeded()
            let narrow = try require("narrow queued row", queueRow("queued 2 revised", in: view))
            let shown = walk(narrow).compactMap { $0 as? NSButton }
            let expectedControls = button("引导当前任务", in: view) == nil ? 4 : 5
            try check(shown.count == expectedControls && shown.allSatisfy { view.bounds.contains(view.convert($0.bounds, from: $0)) },
                      "The narrow queue clipped or hid a pending-row action")
            try check(composer.enclosingScrollView?.rulersVisible == true, "Queue layout detached Build 8's composer ruler")
            try capture(view, to: output.appendingPathComponent("waiting-narrow.png"))
            window.setContentSize(NSSize(width: 876, height: 727))
        }
        try scrollToHistoryTop(view)
        let handoffStart = clock()
        try Data().write(to: output.appendingPathComponent("release-0"))
        try await until("accepted turn left the queue and appeared in the actual transcript") {
            FileManager.default.fileExists(atPath: output.appendingPathComponent("request-1").path) &&
            labels(view) == ["排队 · 等待  queued 2 revised"] && transcript(view).contains(draftA)
        }
        try check(transcript(view).components(separatedBy: draftA).count == 2,
                  "The queued question appeared twice after it entered the transcript")
        if !comparison { try await until("automatic handoff reveals the new question before any response") { (try? readingOffset(view)) ?? 0 > 800 } }
        geometry["automaticReadingOffset"] = try readingOffset(view)
        measures["automaticHandoffMs"] = clock() - handoffStart
        if !comparison { try capture(view, to: output.appendingPathComponent("accepted.png")) }
        try require("stop queued response", button("停止", in: view)).performClick(nil)
        try await until("stop paused the remaining queue") {
            button("继续排队", in: view) != nil && visibleLabels(view).contains("待处理消息 · 已暂停")
        }
        #if TAB_ACTIVITY
        try await until("cancelled tab still breathing") { !controller.tabActivity.active }
        #endif
        try check(composer.string == "independent current draft", "Stopping replaced the independent composer draft")
        geometry["paused"] = geometryOfQueue(view)
        if !comparison {
            try validateQueueGeometry(geometry["paused"], count: 1, paused: true)
            try capture(view, to: output.appendingPathComponent("paused.png"))
        }
        try scrollToHistoryTop(view)
        try Data().write(to: output.appendingPathComponent("release-1"))
        let resumeStart = clock()
        try require("resume queue", button("继续排队", in: view)).performClick(nil)
        try await until("resume sent the revised row once") {
            FileManager.default.fileExists(atPath: output.appendingPathComponent("request-2").path) &&
            labels(view).isEmpty && transcript(view).contains("queued 2 revised")
        }
        if !comparison { try await until("manual resume reveals the new question before any response") { (try? readingOffset(view)) ?? 0 > 800 } }
        geometry["resumedReadingOffset"] = try readingOffset(view)
        measures["resumeHandoffMs"] = clock() - resumeStart
        #if TAB_ACTIVITY
        try check(controller.tabActivity.active, "resumed tab did not light")
        #endif
        try Data().write(to: output.appendingPathComponent("release-2"))
        try await until("resumed mock answer persisted") { button("停止", in: view) == nil && transcript(view).contains("mock: 2") }
        #if TAB_ACTIVITY
        try await until("finished tab still breathing") { !controller.tabActivity.active }
        #endif
        try check(composer.string == "independent current draft", "The accepted row consumed a later draft")
        try check(queuePanel(view) === panel && panel.isHidden, "The queue did not reuse and hide its panel after the final handoff")
        controller.close()
        await controller.finishCleanup()
        controller.show(root: project, selecting: "one")
        try await until("reopening restored the unchanged independent draft") { composer.string == "independent current draft" && labels(view).isEmpty }
        try check(transcript(view).components(separatedBy: "queued 2 revised").count == 2, "Reopening duplicated the resumed question")
        controller.show(root: project, selecting: "two")
        try await until("ambiguous legacy handoff prompts for review") {
            composer.string == "second conversation draft" && labels(view).contains("排队 · 结果未知  older question") &&
            button("继续排队", in: view) != nil
        }
        let legacy = try require("ambiguous queue row", queueRow("older question", in: view))
        try check(button("确认后再次发送", in: legacy) != nil && button("删除这条待处理消息", in: legacy) != nil &&
                  button("编辑消息文字", in: legacy) == nil, "Ambiguous queue item offered the wrong controls")
        try require("resume unknown recovery", button("继续排队", in: view)).performClick(nil)
        try await until("generic resume left the unknown row for review") {
            button("继续排队", in: view) == nil && labels(view).contains("排队 · 结果未知  older question")
        }
        try check(!FileManager.default.fileExists(atPath: output.appendingPathComponent("request-3").path), "Resume retried an ambiguous queue item without consent")
        controller.show(root: project, selecting: "one")
        try await until("switching back preserved the first conversation's draft") { composer.string == "independent current draft" }
        try store(measures, in: output)
        try JSONSerialization.data(withJSONObject: geometry, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("geometry.json"))
        window.orderOut(nil)
    }

    static func runSteering() async throws {
        let project = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let recording = CommandLine.arguments.contains("--record-handoff")
        let window = QueueTestWindow(contentRect: NSRect(x: 80, y: 80, width: 876, height: 727), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        if ProcessInfo.processInfo.environment["TEXEED_QUEUE_OFFSCREEN"] == "1" { window.alphaValue = 0 }
        let view = AIWorkspaceView(frame: window.contentLayoutRect)
        view.applyTheme(dark: true)
        let controller = AIWorkspaceController(view: view, window: window)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        controller.show(root: project, selecting: "one")
        let composer = try textView("AI 对话输入", in: view)
        try await until("conversation opened in native composer") { composer.isEditable }
        let steer = try require("native steering action", button("引导当前任务", in: view))
        let queue = try require("native queue action", button("排队作为下一轮", in: view))
        try check(!steer.isEnabled && steer.frame.midY > queue.frame.midY, "Idle steering availability or button order")
        var measures: [String: Double] = [:]
        for index in 0..<2 {
            let prompt = "request \(index)"
            write(prompt, to: composer, in: window)
            try require("native send action", button("发送", in: view)).performClick(nil)
            try await until("initial answer visible in the same native turn") {
                steer.isEnabled && composer.string.isEmpty && transcript(view).contains("partial \(index)")
            }
            try scrollToHistoryTop(view)
            let instruction = index == 0 ? "direct steering" : "converted steering"
            write(instruction, to: composer, in: window)
            var dispatchStart = clock()
            var dispatchHeap = heap()
            if index == 0 {
                steer.performClick(nil)
            } else {
                queue.performClick(nil)
                try await until("queued item waits while the original turn runs") { labels(view) == ["排队 · 等待  converted steering"] }
                let row = try require("queued row available for conversion", queueRow(instruction, in: view))
                view.layoutSubtreeIfNeeded()
                row.layoutSubtreeIfNeeded()
                let titles = walk(row).compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }.map(\.title)
                try check(titles == ["编辑", "↑", "↓", "转为引导", "×"], "WPF pending row commands are out of order: \(titles)")
                window.setContentSize(NSSize(width: 390, height: 727))
                view.layoutSubtreeIfNeeded()
                try check(walk(row).compactMap { $0 as? NSButton }.allSatisfy { view.bounds.contains(view.convert($0.bounds, from: $0)) },
                          "Narrow queue row clips its conversion controls")
                try capture(view, to: output.appendingPathComponent("waiting-narrow.png"))
                write("unsubmitted draft", to: composer, in: window)
                dispatchStart = clock()
                dispatchHeap = heap()
                try require("queue-to-steering action", button("转为引导", in: row)).performClick(nil)
            }
            try await until("native row reflects a real awaiting steering receipt") {
                visibleLabels(view).contains("引导 · 发送中  " + instruction) && composer.isEditable
            }
            let name = index == 0 ? "steer" : "convert"
            let dispatchY = try readingOffset(view)
            if !recording {
                try check(abs(dispatchY)<0.6, "Same-round \(name) moved to the bottom during handoff: \(dispatchY)")
            }
            measures[name + "DispatchY"] = dispatchY
            if let pending = queuePanel(view) {
                let delete = try require("visible dispatching delete control", button("×", in: pending))
                try check(!delete.isEnabled, "Dispatching delete became interactive")
            }
            measures[name + "DispatchMs"] = clock() - dispatchStart
            measures[name + "LiveBytes"] = Double(heap() - dispatchHeap)
            measures[name + "Controls"] = Double(controls(view))
            if index == 0 { try check(composer.string.isEmpty, "Durably staged steering left the submitted draft") }
            else { try check(composer.string == "unsubmitted draft", "Converting an earlier queued prompt consumed the live draft") }
            try check(transcript(view).contains("partial \(index)") && transcript(view).components(separatedBy: prompt).count == 2,
                      "Steering created a second turn or discarded the partial answer")
            try capture(view, to: output.appendingPathComponent("dispatching-\(index).png"))
            let notice = try require("composer notice", walk(view).compactMap { $0 as? AIComposerNotice }.first)
            let pending = try require("dispatching steering row", walk(view).first {
                $0.accessibilityIdentifier().hasPrefix("TeXeed.AI.FollowUp.") &&
                    visibleLabels($0).contains("引导 · 发送中  " + instruction)
            })
            let receipt = String(pending.accessibilityIdentifier().dropFirst("TeXeed.AI.FollowUp.".count))
            measures[name + "NoticeBeforeReceipt"] = notice.isHiddenOrHasHiddenAncestor ? 0 : 1
            if index == 1 { view.showNotice("独立提示") }
            let receiptStart = clock(), receiptHeap = heap()
            // Hold the loopback response while delivering the same receipt the bridge will send.
            view.acceptSteer(receipt)
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            measures[name + "ReceiptMs"] = clock() - receiptStart
            measures[name + "ReceiptLiveBytes"] = Double(heap() - receiptHeap)
            measures[name + "ReceiptControls"] = Double(controls(view))
            measures[name + "NoticeAfterReceipt"] = notice.isHiddenOrHasHiddenAncestor ? 0 : 1
            try check(steer.isEnabled, "The held response ended before the steering receipt was measured")
            if CommandLine.arguments.contains("--expect-handoff-notice") {
                try check(measures[name + "NoticeBeforeReceipt"] == 1, "Waiting steering notice was not visible")
                try check(index == 0 ? notice.text.isEmpty && notice.isHiddenOrHasHiddenAncestor : notice.text == "独立提示",
                          "The receipt left the steering notice or removed an unrelated notice: \(notice.text)")
            }
            try Data().write(to: output.appendingPathComponent("release-\(2 * index + 1)"))
            try await until("native bridge received the real receipt and ended that same turn") {
                !steer.isEnabled && visibleLabels(view).allSatisfy { !$0.hasPrefix("引导 · ") } &&
                    transcript(view).contains("done \(index)")
            }
            let finishedY = try readingOffset(view)
            if !recording {
                try check(abs(finishedY)<0.6, "Same-round \(name) jumped on reliable completion: \(finishedY)")
            }
            measures[name + "FinishedY"] = finishedY
            try check(transcript(view).contains("partial \(index)") && transcript(view).components(separatedBy: prompt).count == 2,
                      "Saved steering duplicated the question or discarded the earlier visible partial")
        }
        try check(composer.string == "unsubmitted draft", "New draft disappeared at the receipt")
        controller.close()
        await controller.finishCleanup()
        controller.show(root: project, selecting: "one")
        try await until("reopen keeps both turns and the unsubmitted draft") {
            composer.string == "unsubmitted draft" && transcript(view).contains("done 1")
        }
        try check(visibleLabels(view).allSatisfy { !$0.hasPrefix("引导 · ") }, "Reopen repeated an accepted steering message")
        try capture(view, to: output.appendingPathComponent("accepted.png"))
        try store(measures, in: output)
        window.orderOut(nil)
    }

    static func readingScroll(_ view: NSView) throws -> NSScrollView {
        try require("reader scroll view", textView("AI 回答阅读区", in: view).enclosingScrollView)
    }

    static func readingOffset(_ view: NSView) throws -> CGFloat { try readingScroll(view).contentView.bounds.minY }

    static func scrollToHistoryTop(_ view: NSView) throws {
        let reader = try readingScroll(view)
        let notifications = NotificationCenter.default
        notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: reader)
        reader.contentView.scroll(to: .zero)
        reader.reflectScrolledClipView(reader.contentView)
        notifications.post(name: NSScrollView.didLiveScrollNotification, object: reader)
        notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: reader)
        try check(abs(reader.contentView.bounds.minY) < 1 && (reader.documentView?.bounds.height ?? 0) > 1_100,
                  "Long history fixture did not put the reader away from the tail")
    }

    static func geometryOfQueue(_ view: NSView) -> [String: Any] {
        view.layoutSubtreeIfNeeded()
        func rect(_ node: NSView?) -> [Double]? {
            guard let node else { return nil }
            let frame = view.convert(node.bounds, from: node)
            return [frame.minX, view.isFlipped ? frame.minY : view.bounds.maxY - frame.maxY, frame.width, frame.height]
        }
        let panel = queuePanel(view)
        panel?.layoutSubtreeIfNeeded()
        let all = panel.map(walk) ?? []
        let rows = all.filter { $0.accessibilityIdentifier().hasPrefix("TeXeed.AI.FollowUp.") }
        func identifier(_ id: String) -> NSView? {
            walk(view).first { $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor }
        }
        var result: [String: Any] = ["rows": rows.compactMap(rect), "actions": rows.map {
            walk($0).compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }.compactMap { button in
                rect(button).map { ["title": button.title, "rect": $0] as [String: Any] }
            }
        }]
        result["viewport"] = rect(view)
        result["scale"] = Double(view.window?.backingScaleFactor ?? 1)
        result["dock"] = rect(panel)
        result["header"] = rect(identifier("TeXeed.AI.Queue.Header"))
        result["list"] = rect(identifier("TeXeed.AI.Queue.Scroll"))
        result["resume"] = rect(button("继续排队", in: view))
        result["composerEditor"] = rect(identifier("TeXeed.AI.ComposerEditor"))
        result["edit"] = rect((try? textView("编辑排队消息", in: view))?.enclosingScrollView)
        return result
    }

    static func validateQueueGeometry(_ value: Any?, count: Int, paused: Bool) throws {
        guard let sample = value as? [String: Any], let dock = sample["dock"] as? [Double],
              let header = sample["header"] as? [Double], let list = sample["list"] as? [Double],
              let rows = sample["rows"] as? [[Double]], let editor = sample["composerEditor"] as? [Double]
        else { throw Failure(errorDescription: "Incomplete native queue hierarchy: \(String(describing: value))") }
        func near(_ actual: Double, _ expected: Double) -> Bool { abs(actual - expected) < 0.31 }
        guard let viewport = sample["viewport"] as? [Double], let scale = sample["scale"] as? Double,
              scale > 0, viewport[2] == 876, viewport[3] == 727 else {
            throw Failure(errorDescription: "Expected an 876 × 727 queue viewport: \(sample)")
        }
        // Auto Layout snaps the outer stack to physical pixels. Rows retain fractional
        // point heights and are aligned six points above the lower composer guide.
        let height = (paused ? 21.29 : 15.96) + Double(count) * 22.29 + 11
        let dockHeight = scale == 1 ? height.rounded() : height
        try check(near(dock[0], 21) && near(dock[2], 840) && near(header[1]-dock[1], 5 + dockHeight - height) &&
                  near(header[3], paused ? 21.29 : 15.96) && near(list[1]-header[1]-header[3], 0) &&
                  near(list[3], Double(count)*22.29) && near(dock[3] + dock[1], editor[1]) &&
                  near(dock[3], dockHeight) && near(editor[1],607) && rows.count==count &&
                  rows.enumerated().allSatisfy { index,row in near(row[1]-list[1], 3+Double(index)*22.29) && near(row[3],19.29) },
                  "Queue docking or composer guides differ from KUMA: \(sample)")
        if paused {
            let resume = try require("resume button", sample["resume"] as? [Double])
            // The installed Chinese fallback and Microsoft YaHei UI have different advances.
            let title = Double(AIBranchNavigationTypography.advance("继续排队", size: 13))
            try check(near(resume[0] + resume[2], 858) && near(resume[2], title + 12) && near(resume[3], 21.29),
                      "Paused queue button axes differ: \(resume)")
        }
    }

    static func write(_ value: String, to text: NSTextView, in window: NSWindow) {
        window.makeFirstResponder(text)
        text.insertText(value, replacementRange: NSRange(location: 0, length: (text.string as NSString).length))
    }

    static func textView(_ name: String, in root: NSView) throws -> NSTextView {
        try require(name, walk(root).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == name && !$0.isHiddenOrHasHiddenAncestor })
    }

    static func button(_ name: String, in root: NSView) -> NSButton? {
        walk(root).compactMap { $0 as? NSButton }.first { ($0.accessibilityLabel() == name || $0.title == name) && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func visibleLabels(_ root: NSView) -> [String] {
        walk(root).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    static func labels(_ root: NSView) -> [String] { visibleLabels(root).filter { $0.hasPrefix("排队 · ") } }

    static func queuePanel(_ root: NSView) -> NSView? { walk(root).first { $0.accessibilityIdentifier() == "TeXeed.AI.FollowUps" } }

    static func queueRow(_ prompt: String, in root: NSView) -> NSView? {
        walk(root).first { $0.accessibilityIdentifier().hasPrefix("TeXeed.AI.FollowUp.") && labels($0).contains(where: { $0.hasSuffix(prompt) }) }
    }

    static func transcript(_ view: NSView) -> String {
        (try? textView("AI 回答阅读区", in: view))?.string ?? ""
    }

    #if TAB_ACTIVITY
    static func verifyTabs(_ running: AIWorkspaceController, _ view: AIWorkspaceView, _ window: NSWindow,
                           project: String, output: URL) async throws {
        let second = AIWorkspaceView(frame: view.bounds)
        let waiting = AIWorkspaceController(view: second, window: window)
        let first = PDFDockTab(path: "one", title: "生成中")
        let next = PDFDockTab(path: "three", title: "等待确认")
        let strip = NSView(frame: NSRect(x: 0, y: 0, width: 286, height: 32))
        strip.wantsLayer = true
        for (index, tab) in [first, next].enumerated() {
            tab.frame = NSRect(x: index * 136, y: 1, width: 134, height: 30)
            strip.addSubview(tab)
        }
        first.bindActivity(running.tabActivity)
        next.bindActivity(waiting.tabActivity)
        func lamp(_ tab: PDFDockTab) -> AIPracticeLamp? { tab.subviews.compactMap { $0 as? AIPracticeLamp }.first }
        try check(lamp(first) != nil && lamp(next) == nil, "tab light escaped its conversation")
        window.contentView = second
        second.addSubview(strip)
        waiting.show(root: project, selecting: "three")
        try await until("waiting tab and background tab") { lamp(first) != nil && lamp(next) != nil && button("结束本轮", in: second) != nil }
        for dark in [true, false] {
            let palette = Palette(dark: dark)
            strip.layer?.backgroundColor = palette.panel.cgColor
            for tab in [first, next] {
                tab.setTitleColor(palette.chatInk, lamp: palette.thinking)
                tab.layoutSubtreeIfNeeded()
                let indicator = try require("missing active lamp", lamp(tab))
                try check(indicator.frame.width == 10 && indicator.layer?.animation(forKey: "continuation") != nil,
                          "missing or unanimated tab activity")
            }
            try capture(strip, to: output.appendingPathComponent(dark ? "tabs-dark.png" : "tabs-light.png"))
        }
        try require("end waiting turn", button("结束本轮", in: second)).performClick(nil)
        try await until("end waiting turn without stopping the background conversation") { lamp(next) == nil && lamp(first) != nil }
        waiting.close()
        await waiting.finishCleanup()
        window.contentView = view
    }
    #endif

    static func capture(_ view: NSView, to url: URL) throws {
        view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure(errorDescription: "Could not capture native queue") }
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: message)
    }

    static func require<Value>(_ name: String, _ value: Value?) throws -> Value {
        guard let value else { throw Failure(errorDescription: "Missing \(name)") }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    static func heap() -> Int {
        var memory = malloc_statistics_t()
        malloc_zone_statistics(nil, &memory)
        return Int(memory.size_in_use)
    }

    static func controls(_ view: NSView) -> Int {
        walk(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    static func store(_ metrics: [String: Double], in output: URL) throws {
        try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]).write(to: output.appendingPathComponent("metrics.json"))
    }

    static func walk(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(walk) }
}
