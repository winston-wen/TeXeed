import AppKit
import Darwin

@MainActor private final class UnlockProbeWindow: TeXeedWindow {
    var ordersForKeyboardEvents = false
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if ordersForKeyboardEvents { super.order(place, relativeTo: otherWin) }
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    #if PRACTICE_UNLOCK_POPUP
    var routesFocusInProbe = false
    override var isKeyWindow: Bool { routesFocusInProbe || super.isKeyWindow }
    #endif
}

@main @MainActor private enum UnlockProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else {
            fputs("FAIL: could not prohibit application activation\n", stderr)
            exit(2)
        }
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let gate = URL(fileURLWithPath: CommandLine.arguments[2])
        let mode = CommandLine.arguments[3]
        let keyboardCase = mode == "keyboard-space" || mode == "keyboard-enter"
        let measuring = mode == "measure" || mode == "measure-multiline"
        let window = UnlockProbeWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 700),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "root")
        let reader = try require(views(in: pane).compactMap { $0 as? AIReadingTextView }.first, "main reading surface")
        let scrolling = try require(reader.enclosingScrollView, "reading viewport")
        try await until("the real bridge loads the fixture") { reader.string.contains("前文 24：继续阅读。") }
        let marker = (reader.string as NSString).range(of: "前文 24：继续阅读。")
        let layout = try require(reader.layoutManager, "TextKit layout")
        let container = try require(reader.textContainer, "TextKit container")
        let clip = scrolling.contentView
        layout.ensureLayout(forCharacterRange: marker)
        let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: marker, actualCharacterRange: nil),
                                      in: container)
        func scroll(to y: CGFloat) {
            let target = NSRect(x: 0, y: y, width: clip.bounds.width, height: clip.bounds.height)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scrolling.reflectScrolledClipView(clip)
        }
        let tableApproach = box.minY + reader.textContainerOrigin.y - 100
        scroll(to: tableApproach)

        func textField(_ id: String) -> NSTextField? {
            views(in: reader).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == id }
        }
        func fieldY() -> CGFloat? {
            textField("first").map { $0.convert($0.bounds, to: reader).minY - clip.bounds.minY }
        }
        func requested(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: gate.appendingPathComponent(file).path)
        }
        func practicePanel() throws -> AIPracticePanel {
            let panels: [String: AIPracticePanel] = try require(stored("practicePanels", in: pane), "live practice panels")
            return try require(panels["source"], "source practice panel")
        }
        typealias Popup = (object: AnyObject, contents: NSView)
        func showUnlock(_ field: String, byFocus: Bool = false) throws -> Popup {
            let input = try require(textField(field), "real practice field " + field)
            let host = try require(views(in: reader).compactMap { $0 as? AIPracticeControl }.first { input.isDescendant(of: $0) },
                                   "locked field hit target")
            if byFocus { try check(window.makeFirstResponder(input), "Read-only text refused keyboard focus") }
            else {
                let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
                host.mouseDown(with: try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                    "local mouse event"))
            }
            let panel = try practicePanel()
            #if PRACTICE_UNLOCK_POPUP
            let popup: AIPracticeUnlockPopup = try require(stored("unlockPopup", in: panel), "field-local notice")
            return (popup, popup.contentView)
            #else
            let popup: NSPopover = try require(stored("unlockPopover", in: panel), "field-local popover")
            return (popup, try require(popup.contentViewController?.view, "popover contents"))
            #endif
        }
        func controls(_ popover: Popup) -> [NSView] { views(in: popover.contents) }
        func activate(_ label: String, in popover: Popup) throws {
            let button = try require(controls(popover).compactMap { $0 as? ActionButton }.first { $0.title == label },
                                     "popover action " + label)
            try require(button.fire, "button action")()
        }
        func hasLabel(_ label: String, in popover: Popup) -> Bool {
            controls(popover).compactMap { $0 as? NSTextField }.contains { $0.stringValue == label }
        }
        func locked(_ id: String) -> Bool {
            textField(id).map { !$0.isEnabled || !$0.isEditable } == true
        }
        func release(_ result: String) throws {
            try Data(result.utf8).write(to: gate.appendingPathComponent("release"), options: .atomic)
        }

        try await until("practice table visible and delayed formula requested") {
            if textField("first") != nil && textField("second") != nil && requested("formula-requested") { return true }
            if abs(clip.bounds.minY - tableApproach) > 2 { scroll(to: tableApproach) }
            return false
        }
        let initialY = try require(fieldY(), "field position before matching the WPF viewport")
        scroll(to: clip.bounds.minY + initialY - 180)
        try await until("first field aligned to the WPF start") {
            fieldY().map { abs($0 - 180) < 2 } == true
        }
        try check(locked("first") && textField("first")?.stringValue == "保留答案",
                  "submitted value lost or field initially unlocked")
        if measuring {
            try await until("warm-up formula attached") { hasResolvedFormula(in: reader) }
        }
        #if PRACTICE_UNLOCK_POPUP
        if keyboardCase {
            window.ordersForKeyboardEvents = true
            window.routesFocusInProbe = true
            window.alphaValue = 0
            window.order(.below, relativeTo: 0)
            try check(window.isVisible && !NSApp.isActive, "offscreen owner must accept events without activation")
        }
        if !measuring && !keyboardCase {
            window.routesFocusInProbe = true
            defer { window.routesFocusInProbe = false }
            let field = try require(textField("first"), "first read-only field")
            try check(field.isEnabled && !field.isEditable, "Submitted text must be read-only but stay enabled")
            let shown = try showUnlock("first", byFocus: true)
            let popup = try require(shown.object as? AIPracticeUnlockPopup, "new notice")
            let target = window.convertToScreen(field.convert(field.bounds, to: nil))
            let button = try require(controls(shown).compactMap { $0 as? NSButton }.first, "unlock button")
            let caption = try require(controls(shown).compactMap { $0 as? NSTextField }.first, "lock caption")
            let sourceFocus = window.firstResponder
            try check(abs(popup.frame.minX - target.minX) < 0.35 && abs(popup.frame.maxY - target.minY) < 0.35 &&
                      popup.frame.size == NSSize(width: 208, height: 40.5) &&
                      button.frame == NSRect(x: 73, y: 6, width: 124, height: 28.5) &&
                      caption.frame == NSRect(x: 8, y: 9, width: 54, height: 22.5) && caption.stringValue == "已锁定",
                      "Incorrect KUMA unlock panel: \(popup.frame), \(target), \(button.frame)")
            func key(_ code: UInt16, text: String) throws -> NSEvent {
                try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: code), "unlock keyboard event")
            }
            let tab = try key(48, text: "\t")
            let escape = try key(53, text: "\u{1b}")
            try check(!popup.routeKey(escape) && !popup.isCommandFocused,
                      "Esc in the source field should not dismiss the notice")
            let origin = clip.bounds.minY
            let openedAt = popup.frame
            scroll(to: origin + 48)
            try check(popup.frame == openedAt && textField("first") != nil, "The notice moved with the reader")
            scroll(to: origin + 900)
            try await Task.sleep(for: .milliseconds(45))
            try check(popup.frame == openedAt && textField("first") != nil && window.firstResponder === sourceFocus,
                      "Scrolling the source out of view lost the notice or keyboard target")
            scroll(to: origin)
            _ = window.makeFirstResponder(reader)
            try check(popup.frame == openedAt && hasLabel("已锁定", in: shown),
                      "Moving focus to the reader closed the field notice")
            _ = window.makeFirstResponder(field)
            try check(popup.routeKey(tab) && popup.isCommandFocused &&
                      window.firstResponder === sourceFocus, "Tab missed the command or moved native focus")
            try check(popup.routeKey(escape) && !popup.isCommandFocused &&
                      window.firstResponder === sourceFocus && !requested("unlocks"), "Esc changed the answer or focus")
        }
        #endif
        var observations: [String: Any] = ["mode": mode]
        #if PRACTICE_UNLOCK_POPUP
        if keyboardCase {
            func key(_ code: UInt16, _ text: String, _ type: NSEvent.EventType = .keyDown, throughOwner: Bool = false) async throws {
                let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: code), "native keyboard event")
                if throughOwner { window.sendEvent(event) }
                else { NSApp.postEvent(event, atStart: false) }
                try await Task.sleep(for: .milliseconds(24))
            }
            func currentPopup(_ stage: String) throws -> AIPracticeUnlockPopup {
                try require(stored("unlockPopup", in: try practicePanel()), "keyboard notice for " + stage)
            }
            let multiline = try require(views(in: reader).compactMap { $0 as? AIPracticeMultiline }.first, "multiline answer")
            try check(window.makeFirstResponder(multiline.editor), "locked multiline refused focus")
            let multilinePopup = try currentPopup("multiline")
            let multilineButton = try require(views(in: multilinePopup.contentView).compactMap { $0 as? NSButton }.first,
                                              "multiline command")
            let multilineCaption = try require(views(in: multilinePopup.contentView).compactMap { $0 as? NSTextField }.first,
                                               "multiline caption")
            let multilineBorder = window.convertToScreen(multiline.convert(multiline.bounds, to: nil))
            let textViewport = try require(multiline.editor.enclosingScrollView, "multiline text viewport")
            let multilineTarget = window.convertToScreen(textViewport.convert(textViewport.bounds, to: nil))
            try check(abs(multilineTarget.minX - multilineBorder.minX - 18) < 0.35 &&
                      abs(multilineTarget.height - 81) < 0.35 &&
                      abs(multilinePopup.frame.minX - multilineTarget.minX) < 0.35 &&
                      abs(multilinePopup.frame.maxY - multilineTarget.minY) < 0.35 &&
                      abs(multilinePopup.frame.maxY - multilineBorder.minY - 1) < 0.35 &&
                      multilinePopup.frame.size == NSSize(width: 208, height: 43) &&
                      multilineButton.frame == NSRect(x: 73, y: 6, width: 124, height: 31) &&
                      multilineCaption.frame == NSRect(x: 8, y: 9, width: 54, height: 25), "incorrect multiline geometry")
            try await key(48, "\t")
            try check(multilinePopup.isCommandFocused, "multiline Tab missed the command")
            try await key(53, "\u{1b}")
            try check(window.firstResponder === multiline.editor && multilinePopup.contentView.window?.isVisible == false,
                      "multiline Esc did not restore the source")
            let choice = try require(views(in: reader).compactMap { $0 as? AIPracticeChoice }.first { $0.title == "方案甲" },
                                     "selected radio option")
            let choiceHost = try require(choice.superview as? AIPracticeControl, "locked radio focus host")
            try check(window.makeFirstResponder(choiceHost) && choice.state == .on, "locked radio lost selection or host focus")
            try await key(49, " ")
            let choicePopup = try currentPopup("locked radio")
            try check(choicePopup.isCommandFocused, "radio Space missed the command")
            try await key(49, " ", .keyUp)
            try await key(53, "\u{1b}")
            try check(window.firstResponder === window && choice.state == .on && choicePopup.contentView.window?.isVisible == false,
                      "radio Esc changed the selection or missed the owner root")
            let field = try require(textField("first"), "locked keyboard source")
            let shown = try showUnlock("first", byFocus: true)
            let sourceFocus = window.firstResponder
            let button = try require(controls(shown).compactMap { $0 as? NSButton }.first, "unlock command")
            let popup = try currentPopup("single-line")
            let auxiliary = try require(popup.contentView.window, "auxiliary window")
            try check(auxiliary.isVisible && !auxiliary.isKeyWindow && !auxiliary.isMainWindow, "unlock notice activated")
            try await key(48, "\t")
            try check(popup.isCommandFocused && window.firstResponder === sourceFocus, "Tab missed the command")
            try await key(49, " ")
            try check(button.isHighlighted && !hasLabel("正在排版，稍后解锁", in: shown), "Space down started unlock")
            try await key(53, "\u{1b}")
            try check(!button.isHighlighted && !auxiliary.isVisible && window.firstResponder === sourceFocus,
                      "Esc did not clear the pressed button and restore the source")
            try await key(48, "\t", throughOwner: true)
            let reopened = try currentPopup("reopened single-line")
            try check(reopened.isCommandFocused && reopened.contentView.window?.isVisible == true,
                      "Tab did not reopen the dismissed notice")
            try await key(49, " ", .keyUp)
            let active = (object: reopened as AnyObject, contents: reopened.contentView)
            try check(hasLabel("已锁定", in: active) && !requested("unlocks"), "stale Space up started another notice")
            let space = mode == "keyboard-space"
            let code: UInt16 = space ? 49 : 36
            let text = space ? " " : "\r"
            try await key(code, text)
            try check(hasLabel("正在排版，稍后解锁", in: active) == !space, "keyboard activation used the wrong event phase")
            try await key(code, text, .keyUp)
            try check(hasLabel("正在排版，稍后解锁", in: active) && locked("first"), "keyboard did not enter layout wait")
            let activeButton = try require(controls(active).compactMap { $0 as? NSButton }.first, "active unlock button")
            let file = gate.appendingPathComponent("hold-unlock")
            try Data().write(to: file)
            try release("success")
            try await until("unlock bridge is held") { requested("unlocks") }
            try check(reopened.contentView.window?.isVisible == true && !activeButton.isEnabled && !field.isEditable &&
                      window.firstResponder === sourceFocus, "the owner focus or prompt changed before the write completed")
            try await key(36, "\r")
            try check(locked("first"), "repeat Return unlocked during the write")
            let result = gate.appendingPathComponent("release-unlock")
            if !space {
                try Data("fail".utf8).write(to: result, options: .atomic)
                try await until("failed write restores the same command") { activeButton.isEnabled }
                try check(reopened.contentView.window?.isVisible == true && locked("first") &&
                          window.firstResponder === sourceFocus, "failed write changed focus or removed the locked prompt")
                try FileManager.default.removeItem(at: file)
                try await key(36, "\r")
            } else {
                try Data("success".utf8).write(to: result, options: .atomic)
            }
            try await until("saved keyboard unlock is applied") { !locked("first") }
            try check(reopened.contentView.window?.isVisible == false && window.firstResponder === window && !NSApp.isActive,
                      "successful unlock did not return to the owner")
            window.orderOut(nil)
            window.routesFocusInProbe = false
            observations["keyboardWriteGate"] = true
            observations["unlockRequests"] = true
            await controller.finishCleanup()
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys]))
            return
        }
        #endif
        let positionBeforeUnlock = fieldY()
        let started = ContinuousClock.now
        let heapBefore = heap()
        let popup: Popup
        #if PRACTICE_UNLOCK_POPUP
        if mode == "measure-multiline" {
            window.routesFocusInProbe = true
            let field = try require(views(in: reader).compactMap { $0 as? AIPracticeMultiline }.first, "multiline answer")
            try check(window.makeFirstResponder(field.editor), "multiline field refused timing focus")
            let notice: AIPracticeUnlockPopup = try require(stored("unlockPopup", in: try practicePanel()), "multiline notice")
            popup = (notice, notice.contentView)
        } else {
            popup = try showUnlock("first")
        }
        try activate("解锁本轮题目", in: popup)
        #else
        popup = try showUnlock("first")
        try activate("解锁后重新填写", in: popup)
        #endif
        let commandMilliseconds = milliseconds(since: started)
        if mode == "baseline" {
            try await until("B47 writes unlock while its formula request is held") { requested("unlocks") }
            try await until("B47 reopened the field") { !locked("first") }
            try check(!hasResolvedFormula(in: reader), "baseline formula had already resolved before the write")
            observations["wroteWhileFormulaPending"] = true
            try release("success")
        } else if !measuring {
            try check(hasLabel("正在排版，稍后解锁", in: popup), "missing cancellable formula wait")
            try check(!requested("unlocks") && locked("first"), "form unlocked before layout")
            observations["lockedDuringWait"] = true
            switch mode {
            case "cancel":
                let secondPopup = try showUnlock("second")
                try check(secondPopup.object === popup.object && hasLabel("正在排版，稍后解锁", in: secondPopup),
                          "switching fields canceled the same form's pending unlock")
                try activate("取消", in: secondPopup)
                try release("success")
                try await until("shared formula still completed after cancel") { hasResolvedFormula(in: reader) }
                try check(!requested("unlocks") && locked("first"),
                          "cancel still wrote an unlock")
                observations["sameFormWaitRetained"] = true
            #if PRACTICE_UNLOCK_POPUP
            case "send-during-layout":
                pane.setActivity("等待 AI 响应", sending: true, keepPracticeUnlockNotice: true)
                let panel = try practicePanel()
                let notice: AIPracticeUnlockPopup? = stored("unlockPopup", in: panel)
                try check(notice == nil, "sending kept the cancellable layout notice")
                try release("success")
                try await until("shared formula finished during the next reply") { hasResolvedFormula(in: reader) }
                let reopened: AIPracticeUnlockPopup? = stored("unlockPopup", in: panel)
                try check(reopened == nil && !requested("unlocks") && locked("first"),
                          "the old layout completion reopened or unlocked the exercise")
                observations["waitCancelledBySend"] = true
            #endif
            case "fail":
                try release("fail")
                try await until("render error is shown") { hasLabel("公式排版失败，题目仍锁定", in: popup) }
                try check(!requested("unlocks") && locked("first"),
                          "formula failure wrote an unlock")
            case "success":
                scroll(to: clip.bounds.minY + 50)
                let prior = try require(fieldY(), "scrolled field position")
                try release("success")
                try await until("the bridge reliably saves and reloads the form") {
                    requested("unlocks") && !locked("first")
                }
                var positions: [CGFloat] = []
                for _ in 0..<15 {
                    try await Task.sleep(for: .milliseconds(16))
                    positions.append(try require(fieldY(), "visible field after unlock"))
                }
                let displacement = positions.map { abs($0 - prior) }.max() ?? 0
                try check(displacement <= 2 && textField("first")?.stringValue == "保留答案",
                          "yielding to actual layout moved the field or lost its value: \(positions) from \(prior)")
                observations["fieldYBeforeRelease"] = prior
                observations["fieldYAfterRelease"] = positions
            default:
                throw Failure("Unknown case: " + mode)
            }
        } else {
            try await until("the bridge reliably saves with ready layout") { !locked("first") }
            let end = milliseconds(since: started)
            try await Task.sleep(for: .milliseconds(65))
            if let queueExpectation = ProcessInfo.processInfo.environment["TEXEED_UNLOCK_QUEUE_EXPECTATION"] {
                let dock = try require(views(in: pane).compactMap { $0 as? AIFollowUpQueueView }.first, "queue panel")
                let controls = views(in: dock)
                let heading = try require(controls.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("待处理消息") },
                                          "queue heading")
                let resume = try require(controls.compactMap { $0 as? NSButton }.first { $0.title == "继续排队" },
                                         "resume queue action")
                let paused = queueExpectation != "ordinary"
                let expectedHeading = paused ? "待处理消息 · 已暂停" : "待处理消息"
                try check(heading.stringValue == expectedHeading && resume.isHidden != paused,
                          "the rendered queue did not match the saved pause state")
                let notice = views(in: pane).contains { view in
                    let text = (view as? NSTextField)?.stringValue ?? view.accessibilityValue() as? String
                    return text == "题目已解锁，排队已暂停；填写后可继续。" && !view.isHiddenOrHasHiddenAncestor
                }
                try check(notice == (queueExpectation == "paused"), "the status text did not match the manual unlock result")
                let before = try require(positionBeforeUnlock, "field position before opening")
                let after = try require(fieldY(), "field position after opening")
                try check(abs(before - after) <= 2, "queue presentation displaced the exercise")
                observations["queueHeading"] = heading.stringValue
                observations["continueVisible"] = !resume.isHidden
                observations["pauseNoticeVisible"] = notice
                observations["fieldYBefore"] = before
                observations["fieldYAfter"] = after
            }
            observations["pressMilliseconds"] = commandMilliseconds
            observations["savedMilliseconds"] = end
            observations["settledMilliseconds"] = milliseconds(since: started) - 65
            observations["heapDeltaBytes"] = heap() - heapBefore
            let visibleDocument = scrolling.documentVisibleRect
            observations["visibleControls"] = views(in: reader).filter {
                let observedField = $0 is NSControl || (mode == "measure-multiline" && $0.accessibilityLabel() == "work")
                return observedField && !$0.isHiddenOrHasHiddenAncestor &&
                    visibleDocument.intersects($0.convert($0.bounds, to: reader))
            }.count
        }
        observations["unlockRequests"] = requested("unlocks")
        try check(NSApp.windows.allSatisfy { !$0.isVisible } && NSApp.activationPolicy() == .prohibited,
                  "probe activated or ordered a window")
        await controller.finishCleanup()
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys]))
    }

    static func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("Missing " + name) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func stored<T>(_ key: String, in object: Any) -> T? {
        guard let value = Mirror(reflecting: object).children.first(where: { $0.label == key })?.value else { return nil }
        return value as? T ?? Mirror(reflecting: value).children.first?.value as? T
    }

    static func hasResolvedFormula(in reader: AIReadingTextView) -> Bool {
        guard let storage = reader.textStorage else { return false }
        var found = false
        storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let group = value as? AIFormulaGroup, group.specification.source == "z^2" { found = group.isResolved }
        }
        return found
    }

    static func until(_ description: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<450 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Timed out: " + description)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
