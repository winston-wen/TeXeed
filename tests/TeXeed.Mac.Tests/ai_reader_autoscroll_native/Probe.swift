import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let baseline = CommandLine.arguments.contains("--baseline")
        let window = ProbeWindow(contentRect: NSRect(x: -2600, y: 50, width: 850, height: 700),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = NSView()
        let pane = AIWorkspaceView(frame: .zero)
        pane.autoresizingMask = [.width, .height]
        window.contentView = host
        pane.frame = host.bounds
        host.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: CommandLine.arguments[1], selecting: "windows-replay")
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing AI transcript")
        let scroll = try need(reader.enclosingScrollView, "Missing reader scroll")
        let composer = try need(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                "Missing composer")
        let clip = scroll.contentView
        try await until("same 30-turn Windows fixture") { reader.string.contains("Question 29") && clip.documentRect.height > 3500 }
        try check(window.makeFirstResponder(composer) && composer.string == "unsent draft", "Composer fixture lost its real focus or draft")
        let recordedSource = "Readable synthetic text for scrolling."
        let startY: CGFloat = 2519.423
        func place(_ y: CGFloat) {
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            let proposal = NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)
            clip.scroll(to: clip.constrainBoundsRect(proposal).origin)
            scroll.reflectScrolledClipView(clip)
            pane.layoutSubtreeIfNeeded()
        }
        place(startY)
        try await sleep(50)
        let center = clip.convert(NSPoint(x: clip.bounds.maxX - 23, y: clip.bounds.midY), to: nil)
        let container = try need(reader.textContainer, "Missing transcript layout container")
        let layout = try need(reader.layoutManager, "Missing transcript layout")
        let transcriptOrigin = reader.textContainerOrigin
        let firstPoint = NSPoint(x: 0, y: reader.convert(center, from: nil).y - transcriptOrigin.y)
        let firstCharacter = layout.characterIndexForGlyph(at: layout.glyphIndex(for: firstPoint, in: container))
        let source = reader.string as NSString
        let line = source.range(of: recordedSource, options: [], range: NSRange(location: firstCharacter, length: source.length - firstCharacter))
        try check(line.location != NSNotFound, "Missing visible fixture paragraph")
        let lineGlyph = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        func paragraphY() -> CGFloat {
            let rect = layout.boundingRect(forGlyphRange: lineGlyph, in: container)
            return reader.convert(NSPoint(x: 0, y: rect.midY + transcriptOrigin.y), to: nil).y
        }
        let display = CGDisplayBounds(CGMainDisplayID())
        func mouse(_ type: CGEventType, dx: CGFloat = 0, dy: CGFloat = 0, button: CGMouseButton = .center,
                   at point: NSPoint? = nil, flags: CGEventFlags = []) throws {
            let source = point ?? center
            let screen = window.convertPoint(toScreen: NSPoint(x: source.x + dx, y: source.y - dy))
            let event = try need(CGEvent(mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: CGPoint(x: screen.x, y: display.maxY - screen.y), mouseButton: button), "Missing Quartz pointer event")
            event.flags = flags
            NSApp.sendEvent(try need(NSEvent(cgEvent: event), "Missing AppKit pointer event"))
        }
        func key(_ code: UInt16, _ text: String) throws {
            NSApp.sendEvent(try need(NSEvent.keyEvent(with: .keyDown, location: center, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code), "Missing native key"))
        }
        func marker() -> NSView? { scroll.subviews.first { String(describing: type(of: $0)) == "AutoScrollIndicator" } }
        func arm(at point: NSPoint? = nil) throws {
            try mouse(.otherMouseDown, at: point)
            try mouse(.otherMouseUp, at: point)
        }
        func visibleControls() -> Int {
            views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        var rows: [String: Any] = ["viewport": [clip.bounds.width, clip.bounds.height], "source": recordedSource]
        let initial = clip.bounds.minY
        let initialParagraph = paragraphY()
        let heapBefore = heap()
        let started = ProcessInfo.processInfo.systemUptime
        try arm()
        let armed = marker() != nil
        let armedMilliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
        let armBytes = heap() - heapBefore
        let firstViews = visibleControls()
        try check(armed != baseline, "Unexpected middle click marker state")
        try mouse(.mouseMoved, dy: 8)
        try await sleep(75)
        let dead8 = clip.bounds.minY - initial
        try mouse(.mouseMoved, dy: 12)
        try await sleep(75)
        let dead12 = clip.bounds.minY - initial
        try mouse(.mouseMoved, dy: 13)
        try await sleep(240)
        let firstMovement = clip.bounds.minY - initial
        try mouse(.mouseMoved, dy: 100)
        try await sleep(240)
        let down = clip.bounds.minY
        let paragraphDown = paragraphY()
        try mouse(.mouseMoved, dy: -100)
        try await sleep(240)
        let up = clip.bounds.minY
        let paragraphUp = paragraphY()
        try mouse(.mouseMoved, dy: 8)
        try await sleep(75)
        try check(abs(clip.bounds.minY - up) < 0.25, "Returning to the dead zone did not hold the text still")
        try key(53, "\u{1b}")
        try check(marker() == nil && window.firstResponder === composer && composer.string == "unsent draft", "Escape or scrolling changed the draft or focus")
        rows["measure"] = ["armMs": armedMilliseconds, "settledMs": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                           "armHeapBytes": armBytes, "netHeapBytes": heap() - heapBefore, "visibleViewsWhileArmed": firstViews,
                           "visibleViewsAfterExit": visibleControls(), "initialY": initial, "move8": dead8, "move12": dead12,
                           "move13": firstMovement, "moveDown": down - initial - firstMovement, "moveUp": up - down,
                           "paragraphY": initialParagraph, "paragraphDownY": paragraphDown, "paragraphUpY": paragraphUp]
        try check(abs(dead8) < 0.25 && abs(dead12) < 0.25, "Pointer moved the transcript in the dead zone")
        try check(abs((paragraphDown - initialParagraph) - (down - initial)) < 0.75 &&
                  abs((paragraphUp - paragraphDown) - (up - down)) < 0.75,
                  "The actual paragraph did not move with the reading offset")
        if baseline {
            try check(abs(up - initial) < 0.25, "Baseline unexpectedly scrolled")
        } else {
            try check(firstMovement > 0.15 && down - initial > 50 && up < down - 50,
                      "Expected native scroll rates at +13/+100/−100, got \(firstMovement), \(down-initial), \(up-down)")
            try arm()
            let ordinary = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                            wheel1: -36, wheel2: 0, wheel3: 0), "Missing wheel event")
            let screen = window.convertPoint(toScreen: center)
            ordinary.location = CGPoint(x: screen.x, y: display.maxY - screen.y)
            let wheel = try need(NSEvent(cgEvent: ordinary), "Missing native wheel")
            let beforeWheel = clip.bounds.minY
            if wheel.window == nil {
                // An offscreen window does not receive WindowServer hit assignment.
                // Run the local monitors and then deliver the same wheel to its AppKit control.
                NSApp.sendEvent(wheel)
                if clip.bounds.minY == beforeWheel { scroll.scrollWheel(with: wheel) }
            } else { NSApp.sendEvent(wheel) }
            try await until("ordinary wheel moves the reader") { clip.bounds.minY > beforeWheel + 2 }
            try check(marker() != nil, "Ordinary wheel disarmed AI")
            rows["wheelY"] = clip.bounds.minY - beforeWheel
            try mouse(.leftMouseDown, button: .left)
            try check(marker() == nil && window.firstResponder === composer, "Click cancellation changed focus or left the indicator")
            let originalY = clip.bounds.minY
            place(clip.documentRect.maxY)
            try arm()
            try check(marker() != nil && NSCursor.current === NSCursor.arrow, "Armed AI cursor is not an arrow")
            NSApp.sendEvent(wheel)
            try check(marker() == nil, "Wheeling downward at the bottom did not end AI autoscroll")
            place(originalY)
            try mouse(.otherMouseDown)
            try mouse(.otherMouseDragged, dy: 50)
            try await sleep(150)
            try mouse(.otherMouseUp, dy: 50)
            try check(marker() == nil, "Middle drag release did not stop")
            try arm()
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            try check(marker() == nil, "The window losing key status did not cancel")
            try arm()
            host.isHidden = true
            try check(marker() == nil, "Hiding the owning pane did not cancel immediately")
            host.isHidden = false
            try arm()
            try check(marker() != nil, "The newly visible pane did not regain middle-click routing")
            try mouse(.otherMouseDown)
            try check(marker() == nil, "A second middle click did not cancel")
            try arm(at: composer.convert(NSPoint(x: composer.bounds.midX, y: composer.bounds.midY), to: nil))
            try check(marker() == nil, "An editable composer started reader scrolling")

            pane.setActivity("generating", sending: true, retrying: "autoscroll-turn-29")
            try await until("preview follows while waiting") { value("followsLiveReply", in: pane, as: Bool.self) == true }
            try arm()
            try mouse(.mouseMoved, dy: 100)
            try await sleep(50)
            try check(value("followsLiveReply", in: pane, as: Bool.self) == true, "Arming at a blocked edge claimed reading")
            try mouse(.mouseMoved, dy: -100)
            try await until("first effective movement ends live follow") { value("followsLiveReply", in: pane, as: Bool.self) == false }
            try key(53, "\u{1b}")
            pane.setActivity("", sending: false)

            try arm()
            controller.show(root: CommandLine.arguments[1], selecting: "windows-table")
            try await until("shared nested table variant") {
                value("current", in: pane, as: AIConversation.self)?.id == "windows-table"
                    && reader.string.contains("Question 12")
            }
            try check(marker() == nil, "Switching conversations retained the previous scroll anchor")
            let question = (reader.string as NSString).range(of: "Question 12")
            guard question.location != NSNotFound else {
                throw Failure("Missing nested Windows table position")
            }
            layout.ensureLayout(forCharacterRange: question)
            let glyph = layout.glyphRange(forCharacterRange: question, actualCharacterRange: nil)
            let target = layout.boundingRect(forGlyphRange: glyph, in: container).minY + reader.textContainerOrigin.y
            place(target - 50)
            try await until("native wide table mounted") {
                views(reader).compactMap { $0 as? AIReadingTable }.contains { $0.hasHorizontalScroller && !$0.visibleRect.isEmpty }
            }
            let table = try need(views(reader).compactMap { $0 as? AIReadingTable }.first { $0.hasHorizontalScroller }, "Missing scrolling table")
            let nested = table.contentView
            let atTable = nested.convert(NSPoint(x: nested.bounds.midX, y: nested.bounds.midY), to: nil)
            try arm(at: atTable)
            try check(marker() == nil, "Middle click in a genuinely overflowing table armed the outer reader")
            rows["nestedWidth"] = [nested.documentRect.width, nested.bounds.width]

            controller.show(root: CommandLine.arguments[1], selecting: "mac-controls")
            try await until("supplemental native form and link") { reader.string.contains("Fixture link") }
            place(0)
            try await until("form editor mounted") {
                views(reader).compactMap { $0 as? NSTextField }.contains { $0.accessibilityLabel() == "field" && !$0.visibleRect.isEmpty }
            }
            let input = try need(views(reader).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "field" },
                                 "Missing genuine practice field")
            try arm(at: input.convert(NSPoint(x: input.bounds.midX, y: input.bounds.midY), to: nil))
            try check(marker() == nil, "A practice input armed the outer reader")
            let link = (reader.string as NSString).range(of: "Fixture link")
            let linkGlyph = layout.glyphRange(forCharacterRange: link, actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: linkGlyph, in: container).offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            try arm(at: reader.convert(NSPoint(x: box.midX, y: box.midY), to: nil))
            try check(marker() == nil, "A Markdown link armed the outer reader")
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), as: UTF8.self))
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func value<T>(_ key: String, in object: Any, as type: T.Type) -> T? {
        Mirror(reflecting: object).children.first { $0.label == key }?.value as? T
    }
    static func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await sleep(20)
        }
        throw Failure("Timed out while waiting for \(label)")
    }
}
