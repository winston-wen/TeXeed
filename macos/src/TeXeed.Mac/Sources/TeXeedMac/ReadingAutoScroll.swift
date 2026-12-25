import AppKit

@MainActor final class ReadingAutoScroll: NSObject {
    enum Profile { case preview, conversation, markdown }

    // Markdown fragments have a local horizontal offset inside a single text view.
    struct Horizontal {
        let destination: (CGFloat) -> CGFloat?
        let scrollTo: (CGFloat) -> Void
    }
    private let fragment: Horizontal?

    private static let deadZone: CGFloat = 12
    private static var active: ReadingAutoScroll?

    private weak var scroll: NSScrollView?
    private weak var window: NSWindow?
    private let anchor: NSPoint
    private var pointer: NSPoint
    private let profile: Profile
    private let previousCursor: NSCursor?
    private let onScrolled: (() -> Void)?
    private let onFirstMovement: (() -> Void)?
    private let indicator: AutoScrollIndicator
    private let acceptedMouseMovement: Bool
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var timer: Timer?
    private var lastTick = 0.0
    private var middleDown = true
    private var dragged = false
    private var moved = false

    static func begin(_ event: NSEvent, in scroll: NSScrollView, profile: Profile = .preview, fragment: Horizontal? = nil,
                      onScrolled: (() -> Void)? = nil, onFirstMovement: (() -> Void)? = nil) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        guard active == nil, event.type == .otherMouseDown, event.buttonNumber == 2, modifiers.isEmpty,
              let window = scroll.window, !scroll.isHiddenOrHasHiddenAncestor,
              let point = point(for: event, in: window),
              scroll.contentView.bounds.contains(scroll.contentView.convert(point, from: nil)) else { return false }
        var axes = scrollableAxes(of: scroll.contentView)
        if profile == .markdown { axes.horizontal = fragment != nil }
        guard axes.horizontal || axes.vertical else { return false }
        active = ReadingAutoScroll(scroll: scroll, window: window, anchor: point, axes: axes,
                                   profile: profile, fragment: fragment, onScrolled: onScrolled, onFirstMovement: onFirstMovement)
        return true
    }

    static func stop(in scroll: NSScrollView) {
        if active?.scroll === scroll { active?.stop() }
    }

    static func consume(_ event: NSEvent) -> Bool {
        active?.handle(event) == true
    }

    private init(scroll: NSScrollView, window: NSWindow, anchor: NSPoint, axes: (horizontal: Bool, vertical: Bool),
                 profile: Profile, fragment: Horizontal?, onScrolled: (() -> Void)?, onFirstMovement: (() -> Void)?) {
        self.scroll = scroll
        self.window = window
        self.anchor = anchor
        self.pointer = anchor
        self.profile = profile
        self.fragment = fragment
        previousCursor = profile == .conversation ? NSCursor.current : nil
        self.onScrolled = onScrolled
        self.onFirstMovement = onFirstMovement
        indicator = AutoScrollIndicator(horizontal: axes.horizontal, vertical: axes.vertical)
        acceptedMouseMovement = window.acceptsMouseMovedEvents
        super.init()
        positionIndicator(in: scroll)
        scroll.addSubview(indicator, positioned: .above, relativeTo: nil)
        window.acceptsMouseMovedEvents = true
        if previousCursor != nil {
            window.disableCursorRects()
            NSCursor.arrow.set()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowLeft), name: NSWindow.didResignKeyNotification, object: window)
        let pointerEvents: NSEvent.EventTypeMask = [.mouseMoved, .otherMouseDragged, .otherMouseUp]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerEvents.union([.leftMouseDown, .rightMouseDown,
                                                                                      .otherMouseDown, .scrollWheel, .keyDown])) { event in
            Self.consume(event) ? nil : event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerEvents) { [weak self] event in
            self?.handleOutside(event)
        }
    }

    private static func point(for event: NSEvent, in window: NSWindow) -> NSPoint? {
        if event.window === window { return event.locationInWindow }
        if event.window == nil && window.isKeyWindow { return window.convertPoint(fromScreen: event.locationInWindow) }
        return nil
    }

    private static func scrollableAxes(of clip: NSClipView) -> (horizontal: Bool, vertical: Bool) {
        let bounds = clip.bounds
        let size = clip.documentRect.size
        let insets = clip.contentInsets
        return (size.width + insets.left + insets.right > bounds.width + 0.5,
                size.height + insets.top + insets.bottom > bounds.height + 0.5)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let scroll, let window, !scroll.isHiddenOrHasHiddenAncestor, scroll.window === window else { stop(); return false }
        guard event.window == nil || event.window === window else { return false }
        switch event.type {
        case .mouseMoved, .otherMouseDragged:
            if let point = Self.point(for: event, in: window) { updatePointer(to: point) }
            if previousCursor != nil { NSCursor.arrow.set(); return true }
        case .otherMouseUp:
            return releaseIfMiddle(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            stop()
            return true
        case .scrollWheel:
            if profile != .conversation || atVerticalWheelLimit(event, in: scroll.contentView) { stop() }
        case .keyDown:
            stop()
            return event.keyCode == 53
        default:
            break
        }
        return false
    }

    private func atVerticalWheelLimit(_ event: NSEvent, in clip: NSClipView) -> Bool {
        let dy = event.scrollingDeltaY
        guard dy != 0, abs(dy) >= abs(event.scrollingDeltaX), !event.modifierFlags.contains(.shift) else { return false }
        let direction: CGFloat = (dy < 0) == clip.isFlipped ? 1 : -1
        let proposed = clip.bounds.offsetBy(dx: 0, dy: direction * max(1, clip.documentRect.height))
        return abs(clip.constrainBoundsRect(proposed).minY - clip.bounds.minY) < 0.001
    }

    private func handleOutside(_ event: NSEvent) {
        guard let window, window.isKeyWindow else { return }
        if event.type == .otherMouseUp { _ = releaseIfMiddle(event) }
        else { updatePointer(to: window.convertPoint(fromScreen: NSEvent.mouseLocation)) }
    }

    private func releaseIfMiddle(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2, middleDown else { return false }
        middleDown = false
        if dragged { stop() }
        return true
    }

    private func updatePointer(to position: NSPoint) {
        guard let scroll else { stop(); return }
        pointer = position
        if middleDown && hypot(pointer.x - anchor.x, pointer.y - anchor.y) > Self.deadZone { dragged = true }
        positionIndicator(in: scroll)
        guard movement(after: 0.016, in: scroll) != nil else { stopTimer(); return }
        if timer == nil {
            lastTick = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 0.016, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private static func speed(_ distance: CGFloat) -> CGFloat {
        guard abs(distance) > deadZone else { return 0 }
        return (distance < 0 ? -1 : 1) * min(1800, (abs(distance) - deadZone) * 4)
    }

    private func movement(after seconds: Double, in scroll: NSScrollView) -> (outer: NSPoint, localX: CGFloat?)? {
        let clip = scroll.contentView
        let bounds = clip.bounds
        let unit = clip.convert(NSSize(width: 1, height: 1), from: nil)
        let axes = Self.scrollableAxes(of: clip)
        let dx = (profile == .markdown ? fragment != nil : axes.horizontal) ? Self.speed(pointer.x - anchor.x) * seconds * abs(unit.width) : 0
        let dy = axes.vertical ? Self.speed(pointer.y - anchor.y) * seconds * abs(unit.height) * (clip.isFlipped ? -1 : 1) : 0
        guard dx != 0 || dy != 0 else { return nil }
        let localX = dx == 0 ? nil : fragment?.destination(dx)
        let outer = clip.constrainBoundsRect(bounds.offsetBy(dx: fragment == nil ? dx : 0, dy: dy)).origin
        guard localX != nil || hypot(outer.x - bounds.minX, outer.y - bounds.minY) > 0.001 else { return nil }
        return (outer, localX)
    }

    @objc private func tick(_ timer: Timer) {
        let now = ProcessInfo.processInfo.systemUptime
        advance(now - lastTick)
        lastTick = now
    }

    private func advance(_ seconds: Double) {
        guard let scroll, scroll.window === window, !scroll.isHiddenOrHasHiddenAncestor else { stop(); return }
        guard let next = movement(after: min(max(0, seconds), 0.1), in: scroll) else { stopTimer(); return }
        if !moved {
            moved = true
            onFirstMovement?()
            guard Self.active === self else { return }
        }
        if let x = next.localX { fragment?.scrollTo(x) }
        if next.outer != scroll.contentView.bounds.origin {
            scroll.contentView.scroll(to: next.outer)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        onScrolled?()
    }

    private func positionIndicator(in scroll: NSScrollView) {
        let view = scroll.contentView
        let bounds = scroll.convert(view.bounds, from: view)
        let point = scroll.convert(anchor, from: nil)
        let radius = AutoScrollIndicator.radius + 0.5
        func clamp(_ value: CGFloat, minimum: CGFloat, maximum: CGFloat) -> CGFloat {
            maximum - minimum < 2 * radius ? (minimum + maximum) / 2 : min(maximum - radius, max(minimum + radius, value))
        }
        let x = clamp(point.x, minimum: bounds.minX, maximum: bounds.maxX)
        let y = clamp(point.y, minimum: bounds.minY, maximum: bounds.maxY)
        indicator.frame = NSRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func windowLeft() { stop() }

    private func stop() {
        if Self.active === self { Self.active = nil }
        stopTimer()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
        NotificationCenter.default.removeObserver(self)
        window?.acceptsMouseMovedEvents = acceptedMouseMovement
        if let previousCursor { window?.enableCursorRects(); previousCursor.set() }
        indicator.removeFromSuperview()
    }
}

@MainActor private final class AutoScrollIndicator: NSView {
    static let radius: CGFloat = 24
    let horizontal: Bool
    let vertical: Bool

    init(horizontal: Bool, vertical: Bool) {
        self.horizontal = horizontal
        self.vertical = vertical
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        NSColor(white: 219 / 255, alpha: 235 / 255).setFill()
        ring.fill()
        NSColor(white: 60 / 255, alpha: 150 / 255).setStroke()
        ring.stroke()
        let ink = NSColor(white: 0.2, alpha: 1)
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        ink.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 2.6, y: center.y - 2.6, width: 5.2, height: 5.2)).fill()
        ink.setStroke()
        let arrow = NSBezierPath()
        arrow.lineWidth = 3
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        func chevron(dx: CGFloat, dy: CGFloat) {
            arrow.move(to: NSPoint(x: center.x + dx * 10 - dy * 4, y: center.y + dy * 10 + dx * 4))
            arrow.line(to: NSPoint(x: center.x + dx * 15, y: center.y + dy * 15))
            arrow.line(to: NSPoint(x: center.x + dx * 10 + dy * 4, y: center.y + dy * 10 - dx * 4))
        }
        if horizontal { chevron(dx: 1, dy: 0); chevron(dx: -1, dy: 0) }
        if vertical { chevron(dx: 0, dy: 1); chevron(dx: 0, dy: -1) }
        arrow.stroke()
    }
}
