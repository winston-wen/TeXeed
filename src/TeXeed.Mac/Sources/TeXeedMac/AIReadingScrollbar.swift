import AppKit

/// WPF's Track has one full-width thumb and two nonpainting page regions.
@MainActor final class AIReadingScrollbar: NSScroller {
    enum Axis { case horizontal, vertical }

    static let verticalWidth: CGFloat = 14
    static let horizontalHeight: CGFloat = 12
    private static let minimumThumb: CGFloat = 24
    // The original reader's page buttons repeat at the KUMA WPF cadence.
    private static let pageRepeatDelay: TimeInterval = 0.5
    private static let pageRepeatInterval: TimeInterval = 0.046

    private let axis: Axis
    private let allowsKeyboardFocus: Bool
    private weak var owner: NSScrollView?
    var isAnswerMarking: (() -> Bool)?
    private(set) var drawingPointer: AIReadingPointer = .arrow
    private var themeIsDark = true
    private var hoveringThumb = false
    private var hoverLocation: NSPoint?
    private var capturedPart: Part = .noPart
    private var hoverArea: NSTrackingArea?
    private var lastOffset: CGFloat?
    private var lastScroll: ContinuousClock.Instant?
    private var idle: Task<Void, Never>?
    var hasScrollHighlight: Bool { lastScroll != nil }

    init(axis: Axis, owner: NSScrollView, allowsKeyboardFocus: Bool = true) {
        self.axis = axis
        self.allowsKeyboardFocus = allowsKeyboardFocus
        self.owner = owner
        super.init(frame: axis == .horizontal ? NSRect(x: 0, y: 0, width: 50, height: Self.horizontalHeight)
                                             : NSRect(x: 0, y: 0, width: Self.verticalWidth, height: 50))
        setAccessibilityIdentifier(axis == .horizontal ? "TeXeed.AI.Scrollbar.Horizontal" : "TeXeed.AI.Scrollbar.Vertical")
    }

    required init?(coder: NSCoder) { nil }
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override var acceptsFirstResponder: Bool { allowsKeyboardFocus && super.acceptsFirstResponder }

    override var doubleValue: Double { didSet { if oldValue != doubleValue { geometryChanged() } } }
    override var knobProportion: CGFloat { didSet { if oldValue != knobProportion { geometryChanged() } } }
    override var isEnabled: Bool {
        didSet {
            if !isEnabled { clearActivity() }
            if oldValue != isEnabled { geometryChanged() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clearActivity(); lastOffset = nil }
    }

    func applyTheme(dark: Bool) {
        guard themeIsDark != dark else { return }
        themeIsDark = dark
        needsDisplay = true
    }

    /// Only movement of this rail's owner and axis counts, including jumps that were not wheel input.
    func reflectOrigin(_ origin: NSPoint) {
        let offset = axis == .horizontal ? origin.x : origin.y
        defer { lastOffset = offset }
        if let previous = lastOffset, previous != offset { noteMovement() }
    }

    private func noteMovement() {
        guard isEnabled, !isHidden else { return }
        if lastScroll == nil { needsDisplay = true }
        lastScroll = .now
        scheduleIdle()
    }

    private func scheduleIdle() {
        guard idle == nil, capturedPart == .noPart, lastScroll != nil else { return }
        idle = Task { [weak self] in
            while let due = self?.lastScroll?.advanced(by: .milliseconds(500)) {
                do { try await Task.sleep(until: due, clock: .continuous) }
                catch { return }
                guard let self, let latest = lastScroll else { return }
                if capturedPart != .noPart { idle = nil; return }
                if ContinuousClock.now >= latest.advanced(by: .milliseconds(500)) {
                    idle = nil
                    lastScroll = nil
                    needsDisplay = true
                    return
                }
            }
        }
    }

    private func clearActivity() {
        idle?.cancel()
        idle = nil
        lastScroll = nil
        hoveringThumb = false
        hoverLocation = nil
    }

    private func geometryChanged() {
        if let hoverLocation { updateHover(hoverLocation) }
        needsDisplay = true
    }

    override func rect(for part: Part) -> NSRect {
        let track = bounds
        if part == .knobSlot { return track }
        guard isEnabled, knobProportion < 1 else { return .zero }
        let extent = axis == .horizontal ? track.width : track.height
        let length = min(extent, max(Self.minimumThumb, extent * knobProportion))
        let reversed = axis == .vertical && !isFlipped
        let fraction = reversed ? 1 - doubleValue : doubleValue
        let start = (extent - length) * min(1, max(0, fraction))
        var offset: CGFloat = start
        var span = length
        switch part {
        case .knob: break
        case .decrementPage, .incrementPage:
            if (part == .decrementPage) != reversed { offset = 0; span = start }
            else { offset = start + length; span = extent - offset }
        default: return .zero
        }
        if axis == .horizontal {
            return NSRect(x: track.minX + offset, y: track.minY, width: span, height: track.height)
        }
        return NSRect(x: track.minX, y: track.minY + offset, width: track.width, height: span)
    }

    override func testPart(_ location: NSPoint) -> Part {
        let point = convert(location, from: nil)
        if rect(for: .knob).contains(point) { return .knob }
        if rect(for: .decrementPage).contains(point) { return .decrementPage }
        if rect(for: .incrementPage).contains(point) { return .incrementPage }
        return .noPart
    }

    override func draw(_ dirtyRect: NSRect) {
        drawKnobSlot(in: bounds, highlight: false)
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        let track = themeIsDark ? Self.darkTrack : Self.lightTrack
        track.setFill()
        bounds.fill()
    }

    override func drawKnob() {
        let thumb = rect(for: .knob)
        guard !thumb.isEmpty else { return }
        let hover = hoveringThumb || capturedPart == .knob
        let paint = themeIsDark ? Self.darkThumb : Self.lightThumb
        let swatch = hasScrollHighlight ? paint.active : hover ? paint.hover : paint.idle
        swatch.setFill()
        NSBezierPath(roundedRect: thumb, xRadius: 2, yRadius: 2).fill()
    }

    private static let darkTrack = color(0x403838, 0.25)
    private static let lightTrack = color(0xd8dee4, 0.25)
    private static let darkThumb = (idle: color(0xf9cc6c, 0.35), hover: color(0xfcdea0, 0.55), active: color(0xf9cc6c, 0.75))
    private static let lightThumb = (idle: color(0x0969da, 0.82), hover: color(0x0550ae, 0.70), active: color(0x0969da, 0.58))

    private static func color(_ value: UInt32, _ opacity: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: opacity)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
            owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { trackHover(event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { trackHover(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) {
        hoverLocation = nil
        if hoveringThumb { hoveringThumb = false; needsDisplay = true }
    }

    private func trackHover(_ location: NSPoint) {
        hoverLocation = bounds.contains(convert(location, from: nil)) ? location : nil
        updateHover(location)
    }

    private func updateHover(_ location: NSPoint) {
        let hover = testPart(location) == .knob
        if hoveringThumb != hover { hoveringThumb = hover; needsDisplay = true }
    }

    var idlePointer: AIReadingPointer { isAnswerMarking?() == true ? .pen : .arrow }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled, !isHidden { addCursorRect(bounds, cursor: idlePointer.cursor) }
    }

    func refreshPointer() {
        window?.invalidateCursorRects(for: self)
        guard NSApp.isActive, let window, window.isKeyWindow,
              visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        idlePointer.cursor.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window, let owner else { return }
        let part = testPart(event.locationInWindow)
        guard part != .noPart else { return }
        capturedPart = part
        needsDisplay = true
        let notifications = NotificationCenter.default
        notifications.post(name: NSScrollView.willStartLiveScrollNotification, object: owner)
        defer {
            capturedPart = .noPart
            drawingPointer = idlePointer
            drawingPointer.cursor.set()
            scheduleIdle()
            trackHover(window.mouseLocationOutsideOfEventStream)
            needsDisplay = true
            notifications.post(name: NSScrollView.didEndLiveScrollNotification, object: owner)
        }
        if part == .knob { dragThumb(event, in: window, owner: owner) }
        else { page(part, from: event.locationInWindow, in: window, owner: owner) }
    }

    private func dragThumb(_ event: NSEvent, in window: NSWindow, owner: NSScrollView) {
        let rail = rect(for: .knobSlot), knob = rect(for: .knob)
        let travel = axis == .horizontal ? rail.width - knob.width : rail.height - knob.height
        guard travel > 0, let document = owner.documentView else { return }
        let clip = owner.contentView
        let extent = axis == .horizontal ? document.frame.width - clip.bounds.width : document.frame.height - owner.contentSize.height
        guard extent > 0 else { return }
        let start = event.locationInWindow
        let pointInRail = convert(start, from: nil)
        let origin = clip.bounds.origin
        var gesture = AIReadingThumbPointer(origin: start)
        drawingPointer = gesture.pointer(marking: isAnswerMarking?() == true)
        drawingPointer.cursor.set()
        while window.isVisible && isEnabled {
            let wake = gesture.phase == .arrow && isAnswerMarking?() != true ? gesture.holdDeadline : .distantFuture
            let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                        until: wake, inMode: .eventTracking, dequeue: true)
            if next?.type == .leftMouseUp || next == nil && wake == .distantFuture { break }
            let point = next?.locationInWindow ?? start
            gesture.update(position: point)
            let pointer = gesture.pointer(marking: isAnswerMarking?() == true)
            if pointer != drawingPointer { drawingPointer = pointer; pointer.cursor.set() }
            if next != nil {
                let local = convert(point, from: nil)
                var target = origin
                if axis == .horizontal { target.x += (local.x - pointInRail.x) * extent / travel }
                else { target.y += (local.y - pointInRail.y) * (isFlipped == clip.isFlipped ? 1 : -1) * extent / travel }
                scroll(owner, to: target)
                noteMovement()
            }
        }
    }

    private func page(_ part: Part, from press: NSPoint, in window: NSWindow, owner: NSScrollView) {
        let direction: CGFloat = part == .decrementPage ? -1 : 1
        func move() {
            let clip = owner.contentView
            var target = clip.bounds.origin
            if axis == .horizontal { target.x += direction * clip.bounds.width }
            else { target.y += direction * owner.contentSize.height * (clip.isFlipped ? 1 : -1) }
            scroll(owner, to: target)
            noteMovement()
        }
        move()
        var location = press
        var repeatAt = Date(timeIntervalSinceNow: Self.pageRepeatDelay)
        while window.isVisible && isEnabled {
            if let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                           until: repeatAt, inMode: .eventTracking, dequeue: true) {
                if next.type == .leftMouseUp { break }
                location = next.locationInWindow
            } else {
                if testPart(location) == part { move() }
                repeatAt = Date(timeIntervalSinceNow: Self.pageRepeatInterval)
            }
        }
    }

    private func scroll(_ owner: NSScrollView, to point: NSPoint) {
        let clip = owner.contentView
        let target = clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin
        guard target != clip.bounds.origin else { return }
        clip.scroll(to: target)
        owner.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: owner)
    }
}

@MainActor final class AIReadingDocumentScrollView: NSScrollView {
    private lazy var xRail = AIReadingScrollbar(axis: .horizontal, owner: self)
    private lazy var yRail = AIReadingScrollbar(axis: .vertical, owner: self)
    private var dark = true

    func applyTheme(dark: Bool) {
        self.dark = dark
        (horizontalScroller as? AIReadingScrollbar)?.applyTheme(dark: dark)
        (verticalScroller as? AIReadingScrollbar)?.applyTheme(dark: dark)
    }

    func adjustRails(to document: NSSize, preserveOverflow: Bool = false) {
        // At manual zoom both rails may still be needed in the reduced viewport.
        // Fit starts with the unobstructed viewport so both can disappear together.
        var horizontal = document.width > bounds.width - (preserveOverflow && hasVerticalScroller ? AIReadingScrollbar.verticalWidth : 0)
        var vertical = document.height > bounds.height - (preserveOverflow && hasHorizontalScroller ? AIReadingScrollbar.horizontalHeight : 0)
        horizontal = horizontal || vertical && document.width > bounds.width - AIReadingScrollbar.verticalWidth
        vertical = vertical || horizontal && document.height > bounds.height - AIReadingScrollbar.horizontalHeight
        if horizontal, horizontalScroller !== xRail { horizontalScroller = xRail; xRail.applyTheme(dark: dark) }
        if vertical, verticalScroller !== yRail { verticalScroller = yRail; yRail.applyTheme(dark: dark) }
        if hasHorizontalScroller != horizontal { hasHorizontalScroller = horizontal }
        if hasVerticalScroller != vertical { hasVerticalScroller = vertical }
        tile()
    }

    override func tile() {
        let horizontal = hasHorizontalScroller ? AIReadingScrollbar.horizontalHeight : 0
        let vertical = hasVerticalScroller ? AIReadingScrollbar.verticalWidth : 0
        let width = max(0, bounds.width - vertical), height = max(0, bounds.height - horizontal)
        let y = isFlipped ? 0 : horizontal
        let clip = NSRect(x: 0, y: y, width: width, height: height)
        if contentView.frame != clip { contentView.frame = clip }
        if hasHorizontalScroller {
            horizontalScroller?.frame = NSRect(x: 0, y: isFlipped ? height : 0, width: width, height: horizontal)
        }
        if hasVerticalScroller {
            verticalScroller?.frame = NSRect(x: width, y: y, width: vertical, height: height)
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard clipView === contentView else { return }
        (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
        (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
    }
}
