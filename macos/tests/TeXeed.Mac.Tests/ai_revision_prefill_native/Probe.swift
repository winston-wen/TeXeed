import AppKit

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let edition = args[2]
        let body = args[3] == "body"
        let checkUndo = args.contains("--undo")
        let compare = args.contains("--measure")
        let window = ProbeWindow(contentRect: NSRect(x: -2300, y: 100, width: 876, height: 727),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "window content")
        let pane = AIWorkspaceView(frame: content.bounds)
        pane.autoresizingMask = [.width, .height]
        content.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reading text")
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "composer")
        let manager = try require(reader.layoutManager, "layout")
        let container = try require(reader.textContainer, "text layout container")
        let viewport = try require(reader.enclosingScrollView, "reading viewport")
        controller.show(root: args[1], selecting: "prefill-fixture")
        try await until("completed and stopped answers loaded") {
            reader.string.contains("第二轮答复正文。") && reader.string.contains("第三轮已中止。")
        }
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let draft = composer.string
        let second = "请改写第 2 轮："
        let first = "请改写第 1 轮："
        let rest = draft.replacingOccurrences(of: "^请改写第 [0-9]+ 轮：", with: "", options: .regularExpression)
        let originalFirst = body ? reader : composer
        _ = window.makeFirstResponder(originalFirst)
        let initialCaret = min(3, (draft as NSString).length)
        composer.setSelectedRange(NSRange(location: initialCaret, length: 0))

        func rows(_ panel: NSWindow) -> [NSView] {
            panel.contentView.map { views($0).filter { $0.accessibilityRole() == .menuItem } } ?? []
        }
        func popup() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" }
        }
        func rightClick(_ range: NSRange) throws -> NSPoint {
            try check(range.location != NSNotFound, "missing fixture row: \(reader.string.debugDescription)")
            reader.scrollRangeToVisible(range)
            manager.ensureLayout(forCharacterRange: range)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
                              .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            let point = reader.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            return try rightClick(at: point)
        }
        func rightClick(at point: NSPoint) throws -> NSPoint {
            for kind: NSEvent.EventType in [.rightMouseDown, .rightMouseUp] {
                let event = try require(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "right-button event")
                NSApp.sendEvent(event)
            }
            return window.convertPoint(toScreen: point)
        }
        func press(_ code: UInt16, _ chars: String, location: NSWindow) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: location.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code), "key event")
            NSApp.sendEvent(event)
        }
        func selectSecond(_ range: NSRange, inspectMenu: Bool) throws -> [String: Any] {
            let point = try rightClick(range)
            let menu = try require(popup(), "reading popup")
            let labels = rows(menu).sorted { $0.frame.minY < $1.frame.minY }
            let active = try require(labels.first { $0.accessibilityLabel() == "请 AI 改这一轮" }, "revise menu row")
            let initiallyKeptOwner = window.firstResponder === originalFirst
            let initiallyEligible = menu.canBecomeKey
            let anchor = [menu.frame.minX - point.x, menu.frame.maxY - point.y]
            if inspectMenu && edition == "candidate" {
                try check(initiallyKeptOwner, "menu overwrote the source window's first responder")
                if !body { try check(!initiallyEligible, "reply popup can initially become key") }
                _ = active.accessibilityPerformPress()
            } else { _ = active.accessibilityPerformPress() }
            return ["menuSize": [menu.frame.width, menu.frame.height], "anchorDelta": anchor,
                    "rows": labels.map { $0.accessibilityLabel() ?? "" },
                    "initiallyKeptOwner": initiallyKeptOwner, "initiallyCanBecomeKey": initiallyEligible]
        }

        let text = reader.string as NSString
        let answer = text.range(of: "第二轮答复正文。")
        let afterQuestion = NSRange(location: NSMaxRange(answer), length: text.length - NSMaxRange(answer))
        let completed = text.range(of: "答复", options: [], range: afterQuestion)
        let target = body ? answer : completed
        let before = heap()
        let start = ContinuousClock.now
        var observation = try selectSecond(target, inspectMenu: !compare)
        let dispatchMs = ms(start)
        try await Task.sleep(for: .milliseconds(130))
        let adjustedMs = ms(start)
        let hasSheet = window.attachedSheet != nil
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let newControls = window.attachedSheet?.contentView.map { views($0).filter { $0 is NSControl }.count } ?? 0
        observation["activatedSheet"] = hasSheet
        observation["draft"] = composer.string
        observation["caret"] = composer.selectedRange().location
        observation["composerFocused"] = window.firstResponder === composer
        observation["scroll"] = viewport.contentView.bounds.minY
        observation["dispatchMs"] = dispatchMs
        observation["adjustedMs"] = adjustedMs
        observation["netHeapBytes"] = heap() - before
        observation["visibleControls"] = visible.filter { $0 is NSControl }.count + newControls
        if edition == "candidate" {
            try check(!hasSheet && popup() == nil && window.firstResponder === composer, "no primary composer focus")
            try check(composer.string == second + rest && composer.selectedRange().location == (composer.string as NSString).length,
                      "draft/caret did not match: \(composer.string)")
            if !compare {
                _ = try selectSecond(completed, inspectMenu: false)
                try check(composer.string == second + rest, "same target stacked the prefix")
                let stopped = (reader.string as NSString).range(of: "第三轮已中止。")
                reader.scrollRangeToVisible(NSRange(location: NSMaxRange(stopped) + 1, length: 1))
                try await until("visible stopped reply footer") {
                    views(reader).compactMap { $0 as? AIRetryReplyFooter }.contains { !$0.visibleRect.isEmpty }
                }
                let stoppedFooter = try require(views(reader).compactMap { $0 as? AIRetryReplyFooter }
                    .first { !$0.visibleRect.isEmpty }, "stopped reply footer")
                let stoppedPoint = stoppedFooter.convert(NSPoint(x: 20, y: stoppedFooter.bounds.midY), to: nil)
                _ = try rightClick(at: stoppedPoint)
                try check(popup() == nil && window.firstResponder === composer, "stopped reply opened menu")
                let transcript = reader.string as NSString
                let firstBody = transcript.range(of: "第一轮答复正文。")
                let lower = NSMaxRange(firstBody)
                let firstFooter = transcript.range(of: "答复", options: [], range: NSRange(location: lower, length: transcript.length - lower))
                let launch = try rightClick(firstFooter)
                let escape = try require(popup(), "first-turn reply popup")
                try check(!escape.canBecomeKey && window.firstResponder === composer, "reply menu initial focus")
                let firstRow = try require(rows(escape).first { $0.accessibilityLabel() == "整理这一轮" }, "first row")
                let p = firstRow.convert(NSPoint(x: firstRow.bounds.midX, y: firstRow.bounds.midY), to: nil)
                let hover = try require(NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: escape.windowNumber, context: nil,
                    eventNumber: 2, clickCount: 0, pressure: 0), "hover")
                NSApp.sendEvent(hover)
                try check(!escape.canBecomeKey && escape.firstResponder === firstRow && window.firstResponder === composer,
                          "hover did not move menu row focus")
                try press(53, "\u{1b}", location: window)
                try check(popup() == nil && window.firstResponder === composer && composer.string == second + rest, "Escape changed draft/focus")
                observation["hoverFocus"] = firstRow.accessibilityLabel()
                observation["escapeAt"] = [launch.x, launch.y]
                if checkUndo {
                    try check(composer.undoManager?.canUndo == true, "no draft undo")
                    composer.undoManager?.undo()
                    try check(composer.string == draft && composer.selectedRange().location == initialCaret,
                              "Undo lost original multiline draft or caret: \(composer.selectedRange())")
                    composer.undoManager?.redo()
                    try check(composer.string == second + rest, "Redo changed the command")
                }
                _ = try selectSecond(firstFooter, inspectMenu: false)
                try check(composer.string == first + rest && composer.selectedRange().location == (composer.string as NSString).length,
                          "changing target destroyed the original draft")
            }
        } else {
            try check(hasSheet && composer.string == draft, "historical application did not present its separate sheet")
            if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
        }
        observation["endingDraft"] = composer.string
        controller.close()
        await controller.finishCleanup()
        let data = try JSONSerialization.data(withJSONObject: observation, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let c = start.duration(to: .now).components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
    static func require<T>(_ value: T?, _ title: String) throws -> T {
        guard let value else { throw Failure(title) }
        return value
    }
    static func check(_ pass: @autoclosure () -> Bool, _ title: String) throws {
        if !pass() { throw Failure(title) }
    }
    static func until(_ title: String, _ test: () -> Bool) async throws {
        for _ in 0..<350 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure(title)
    }
}
