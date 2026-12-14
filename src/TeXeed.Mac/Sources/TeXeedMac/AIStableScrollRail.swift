import AppKit

@MainActor final class AIStableScrollRail: NSScroller {
    static let width: CGFloat = 14
    // The WPF theme's 48-DIP scrollbar button metric gives the track a 24-DIP minimum thumb.
    private static let minimumThumbLength: CGFloat = 24
    private var dark = true
    private var tracking: NSScroller.Part = .noPart
    private var hovered = false
    private var idle: Task<Void, Never>?
    private var idleDeadline: ContinuousClock.Instant?
    var onDragTo: ((Double) -> Void)?
    var onPage: ((Int) -> Void)?

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        width
    }

    override class var isCompatibleWithOverlayScrollers: Bool { false }

    override var doubleValue: Double {
        didSet {
            if doubleValue != oldValue { redrawGeometry() }
        }
    }

    override var knobProportion: CGFloat {
        didSet {
            if knobProportion != oldValue { redrawGeometry() }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { resetActivity() }
            if isEnabled != oldValue { redrawGeometry() }
        }
    }

    func applyTheme(dark: Bool) {
        self.dark = dark
        needsDisplay = true
    }

    var active: Bool { idleDeadline != nil }
    var tracksInNonactivatingPanel = false

    func noteMovement() {
        guard isEnabled, !isHidden else { return }
        if !active { needsDisplay = true }
        idleDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        guard idle == nil else { return }
        idle = Task { [weak self] in
            while let pending = self?.idleDeadline {
                do { try await Task.sleep(until: pending, clock: .continuous) }
                catch { return }
                guard let self, let deadline = idleDeadline else { return }
                if ContinuousClock.now >= deadline {
                    idle = nil
                    if tracking == .noPart || tracksInNonactivatingPanel { idleDeadline = nil; needsDisplay = true }
                    return
                }
            }
        }
    }

    private func resetActivity() {
        idle?.cancel()
        idle = nil
        idleDeadline = nil
        hovered = false
    }

    private func redrawGeometry() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetActivity() }
    }

    override func rect(for part: NSScroller.Part) -> NSRect {
        let track = bounds
        let length = min(track.height, max(Self.minimumThumbLength, track.height * knobProportion))
        let distance = (track.height - length) * max(0, min(1, doubleValue))
        let top = isFlipped ? track.minY + distance : track.maxY - distance - length
        let knob = NSRect(x: track.minX, y: top, width: track.width, height: length)
        switch part {
        case .knobSlot: return track
        case .knob: return knob
        case .decrementPage, .incrementPage:
            let startsAbove = (part == .decrementPage) == isFlipped
            let y = startsAbove ? track.minY : knob.maxY
            return NSRect(x: track.minX, y: y, width: track.width,
                          height: max(0, startsAbove ? knob.minY - y : track.maxY - y))
        default: return .zero
        }
    }

    override func testPart(_ location: NSPoint) -> NSScroller.Part {
        let point = convert(location, from: nil)
        for part: NSScroller.Part in [.knob, .decrementPage, .incrementPage] where rect(for: part).contains(point) {
            return part
        }
        return .noPart
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = dark
        let selected = hovered || tracking == .knob
        let track = theme ? Self.rgb(0x403838) : Self.rgb(0xd8dee4)
        let thumb = theme ? Self.rgb(selected && !active ? 0xfcdea0 : 0xf9cc6c) :
            Self.rgb(selected && !active ? 0x0550ae : 0x0969da)
        track.withAlphaComponent(0.25).setFill()
        bounds.fill()
        guard isEnabled else { return }
        let opacity = active ? (theme ? 0.75 : 0.58) : (selected ? (theme ? 0.55 : 0.70) : (theme ? 0.35 : 0.82))
        thumb.withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect: rect(for: .knob), xRadius: 2, yRadius: 2).fill()
    }

    override func updateTrackingAreas() {
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, tracksInNonactivatingPanel ? .activeInActiveApp : .activeInKeyWindow,
                      .mouseEnteredAndExited, .mouseMoved],
            owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) {
        if hovered { hovered = false; needsDisplay = true }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled, !isHidden { addCursorRect(rect(for: .knob), cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let part = testPart(event.locationInWindow)
        guard part != .noPart else { return }
        tracking = part
        needsDisplay = true
        defer {
            tracking = .noPart
            if active && !tracksInNonactivatingPanel { noteMovement() }
            needsDisplay = true
        }
        switch part {
        case .knob:
            let start = convert(event.locationInWindow, from: nil).y
            let value = doubleValue
            let available = bounds.height - rect(for: .knob).height
            guard available > 0 else { return }
            NSCursor.closedHand.push()
            defer { NSCursor.pop() }
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                              inMode: .eventTracking, dequeue: true), next.type == .leftMouseDragged {
                let local = convert(next.locationInWindow, from: nil).y
                let delta = (local - start) * (isFlipped ? 1 : -1)
                onDragTo?(max(0, min(1, value + delta / available)))
            }
        case .decrementPage, .incrementPage:
            let direction = part == .decrementPage ? -1 : 1
            var location = event.locationInWindow
            var nextRepeat = Date(timeIntervalSinceNow: max(0.1, NSEvent.keyRepeatDelay))
            onPage?(direction)
            // Repeat while held on the same side of the thumb. Reaching
            // the original press position stops movement, not capture.
            while isEnabled {
                if let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                               until: nextRepeat, inMode: .eventTracking, dequeue: true) {
                    if next.type == .leftMouseUp { break }
                    location = next.locationInWindow
                } else {
                    if testPart(location) == part { onPage?(direction) }
                    nextRepeat = Date(timeIntervalSinceNow: max(0.015, NSEvent.keyRepeatInterval))
                }
            }
        default: break
        }
    }

    private func updateHover(_ event: NSEvent) {
        let next = testPart(event.locationInWindow) == .knob
        if hovered != next { hovered = next; needsDisplay = true }
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
