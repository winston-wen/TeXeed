import AppKit
import Darwin

@MainActor private final class UnlockProbeWindow: TeXeedWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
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
        scroll(to: box.minY + reader.textContainerOrigin.y - 100)

        func textField(_ id: String) -> NSTextField? {
            views(in: reader).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == id }
        }
        func fieldY() -> CGFloat? {
            textField("first").map { $0.convert($0.bounds, to: reader).minY - clip.bounds.minY }
        }
        func requested(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: gate.appendingPathComponent(file).path)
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
            let panels: [String: AIPracticePanel] = try require(stored("practicePanels", in: pane), "live practice panels")
            let panel = try require(panels["source"], "source practice panel")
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
            textField("first") != nil && textField("second") != nil && requested("formula-requested")
        }
        let initialY = try require(fieldY(), "field position before matching the WPF viewport")
        scroll(to: clip.bounds.minY + initialY - 180)
        try await until("first field aligned to the WPF start") {
            fieldY().map { abs($0 - 180) < 2 } == true
        }
        try check(locked("first") && textField("first")?.stringValue == "保留答案",
                  "submitted value lost or field initially unlocked")
        if mode == "measure" {
            try await until("warm-up formula attached") { hasResolvedFormula(in: reader) }
        }
        #if PRACTICE_UNLOCK_POPUP
        if mode != "measure" {
            window.routesFocusInProbe = true
            defer { window.routesFocusInProbe = false }
            let field = try require(textField("first"), "first read-only field")
            try check(field.isEnabled && !field.isEditable, "Submitted text must be read-only but stay enabled")
            let shown = try showUnlock("first", byFocus: true)
            let popup = try require(shown.object as? AIPracticeUnlockPopup, "new notice")
            let target = window.convertToScreen(field.convert(field.bounds, to: nil))
            let button = try require(controls(shown).compactMap { $0 as? NSButton }.first, "unlock button")
            let sourceFocus = window.firstResponder
            try check(abs(popup.frame.minX - target.minX) < 0.35 && abs(popup.frame.maxY - target.minY) < 0.35 &&
                      popup.frame.size == NSSize(width: 208, height: 40.5) &&
                      button.frame == NSRect(x: 73, y: 6, width: 124, height: 28.5) && hasLabel("已锁定", in: shown),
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
        let positionBeforeUnlock = fieldY()
        let started = ContinuousClock.now
        let heapBefore = heap()
        let popup = try showUnlock("first")
        #if PRACTICE_UNLOCK_POPUP
        try activate("解锁本轮题目", in: popup)
        #else
        try activate("解锁后重新填写", in: popup)
        #endif
        let commandMilliseconds = milliseconds(since: started)
        var observations: [String: Any] = ["mode": mode]
        if mode == "baseline" {
            try await until("B47 writes unlock while its formula request is held") { requested("unlocks") }
            try await until("B47 reopened the field") { !locked("first") }
            try check(!hasResolvedFormula(in: reader), "baseline formula had already resolved before the write")
            observations["wroteWhileFormulaPending"] = true
            try release("success")
        } else if mode != "measure" {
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
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor &&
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
