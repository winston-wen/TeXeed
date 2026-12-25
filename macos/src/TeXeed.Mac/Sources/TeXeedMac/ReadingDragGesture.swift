import AppKit

@MainActor protocol ReadingDragSurface: AnyObject {
    func dragScrollTarget(at point: NSPoint, hit: NSView) -> ReadingDragGesture.Target?
    func readingDragDidStart()
    func readingDragDidMove(finished: Bool)
}

extension ReadingDragSurface {
    func readingDragDidStart() {}
}

/// A left/right chord keeps the scroll destinations from its second press.
/// The first release stops motion. The trailing release is still claimed.
@MainActor final class ReadingDragGesture {
    @MainActor struct Target {
        let surface: any ReadingDragSurface
        let vertical: NSScrollView
        let horizontal: NSScrollView?
        let text: AIReadingTextView?

        // TextKit code and formula fragments have independent horizontal origins.
        var moveFragment: ((CGFloat) -> Void)? = nil
        var restorePress: (() -> Void)? = nil

        var canScroll: Bool { moveFragment != nil || horizontal != nil || Self.overflows(.vertical, in: vertical) }

        enum Axis { case horizontal, vertical }

        static func overflows(_ axis: Axis, in scroll: NSScrollView) -> Bool {
            let clip = scroll.contentView
            switch axis {
            case .horizontal:
                return scroll.hasHorizontalScroller && clip.documentRect.width > clip.bounds.width
            case .vertical:
                return clip.documentRect.height > clip.bounds.height
            }
        }
    }

    private enum Phase { case pressed, dragging, draining, ended }

    private weak var surface: (any ReadingDragSurface)?
    private weak var vertical: NSScrollView?
    private weak var horizontal: NSScrollView?
    private weak var sourceText: AIReadingTextView?
    private let originalSelection: [NSValue]?
    private let originalAffinity: NSSelectionAffinity
    private var phase = Phase.pressed
    private var buttons: Int
    private var pointer: NSPoint
    private var previousCursor: NSCursor?
    private var interruptedNativeLeftPress = false
    private let restorePress: (() -> Void)?
    private var moveFragment: ((CGFloat) -> Void)?

    var ended: Bool { phase == .ended }
    var tracksNativeLeftPress: Bool { phase == .pressed && buttons == 1 }
    var ownsRelease: Bool { phase == .dragging || phase == .draining }

    func belongs(to target: any ReadingDragSurface) -> Bool { surface === target }

    init?(press: NSEvent, window: NSWindow, only surface: (any ReadingDragSurface)? = nil) {
        guard let button = Self.buttonDown(press), let target = Self.target(at: press.locationInWindow, in: window),
              target.canScroll, surface == nil || target.surface === surface else { return nil }
        buttons = button
        pointer = press.locationInWindow
        self.surface = target.surface
        vertical = target.vertical
        sourceText = target.text
        restorePress = target.restorePress
        originalSelection = target.text?.selectedRanges
        originalAffinity = target.text?.selectionAffinity ?? .downstream
    }

    private static func buttonDown(_ event: NSEvent) -> Int? {
        switch event.type {
        case .leftMouseDown: 1
        case .rightMouseDown: 2
        default: nil
        }
    }

    private static func target(at point: NSPoint, in window: NSWindow) -> Target? {
        guard let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor {
            if let surface = view as? any ReadingDragSurface { return surface.dragScrollTarget(at: point, hit: hit) }
            ancestor = view.superview
        }
        return nil
    }

    func handle(_ event: NSEvent, in window: NSWindow, cancelContext: () -> Void) -> Bool {
        guard !ended else { return false }
        guard let vertical, vertical.window === window, !vertical.isHiddenOrHasHiddenAncestor else {
            cancel(in: window)
            return false
        }
        if let down = Self.buttonDown(event) {
            guard buttons & down == 0 else { return phase != .pressed }
            guard let target = Self.target(at: event.locationInWindow, in: window),
                  target.vertical === vertical, target.canScroll else { return phase != .pressed }
            buttons |= down
            horizontal = target.horizontal
            moveFragment = target.moveFragment
            pointer = event.locationInWindow
            phase = .dragging
            cancelContext()
            surface?.readingDragDidStart()
            sourceText?.interruptReadingPointerGesture()
            target.text?.interruptReadingPointerGesture()
            // The right press has already selected any hit formula or picture.
            // Only the synthetic end of a native left press needs rollback.
            if down == 2 || restorePress != nil { restoreSelection() }
            if previousCursor == nil {
                previousCursor = NSCursor.current
                window.disableCursorRects()
            }
            AIReadingPointer.grabbing.cursor.set()
            return true
        }
        switch event.type {
        case .leftMouseUp, .rightMouseUp:
            let claimed = phase != .pressed
            buttons &= ~(event.type == .leftMouseUp ? 1 : 2)
            stopCursor(in: window)
            phase = buttons == 0 ? .ended : .draining
            return claimed
        case .leftMouseDragged, .rightMouseDragged, .mouseMoved:
            if phase == .dragging {
                move(to: event.locationInWindow, vertical: vertical)
                return true
            }
            return phase == .draining
        case .cursorUpdate:
            return phase == .dragging
        default: return false
        }
    }

    func interruptNativeLeftPress(with event: NSEvent) -> NSEvent? {
        interruptedNativeLeftPress = true
        // Finish AppKit's native tracking outside the hit target. Its release
        // must not look like a click on the button or image that started it.
        return NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -1, y: -1),
                                  modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                  windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                  clickCount: 1, pressure: 0)
    }

    func nativeLeftPressFinished() {
        guard interruptedNativeLeftPress else { return }
        interruptedNativeLeftPress = false
        restoreSelection()
        if phase == .dragging { AIReadingPointer.grabbing.cursor.set() }
    }

    func cancel(in window: NSWindow) {
        stopCursor(in: window)
        phase = .ended
    }

    private func restoreSelection() {
        restorePress?()
        guard let sourceText, let originalSelection, sourceText.selectedRanges != originalSelection,
              let length = sourceText.textStorage?.length,
              originalSelection.allSatisfy({ NSMaxRange($0.rangeValue) <= length }) else { return }
        sourceText.setSelectedRanges(originalSelection, affinity: originalAffinity, stillSelecting: false)
    }

    private func stopCursor(in window: NSWindow) {
        guard let previousCursor else { return }
        self.previousCursor = nil
        window.enableCursorRects()
        previousCursor.set()
    }

    private func move(to point: NSPoint, vertical: NSScrollView) {
        let delta = NSPoint(x: pointer.x - point.x, y: point.y - pointer.y)
        pointer = point
        let outerClip = vertical.contentView
        let outerOrigin = outerClip.bounds.origin
        var nextOuter = outerClip.bounds
        let vDistance = abs(outerClip.convert(NSSize(width: 1, height: 1), from: nil).height) * delta.y
        nextOuter.origin.y += outerClip.isFlipped ? vDistance : -vDistance
        let nested = horizontal.flatMap { $0 === vertical || $0.isDescendant(of: vertical) ? $0 : nil }
        var nextHorizontal: NSPoint?
        if let nested {
            let clip = nested.contentView
            var proposed = clip.bounds
            proposed.origin.x += abs(clip.convert(NSSize(width: 1, height: 1), from: nil).width) * delta.x
            let x = clip.constrainBoundsRect(proposed).minX
            if nested === vertical { nextOuter.origin.x = x }
            else if x != clip.bounds.minX { nextHorizontal = NSPoint(x: x, y: clip.bounds.minY) }
        }
        if delta.x != 0 { moveFragment?(delta.x) }
        let outer = outerClip.constrainBoundsRect(nextOuter).origin
        guard outer != outerOrigin || nextHorizontal != nil else { return }
        surface?.readingDragDidMove(finished: false)
        if outer != outerOrigin {
            outerClip.scroll(to: outer)
            vertical.reflectScrolledClipView(outerClip)
        }
        if let nested, let nextHorizontal, nested.isDescendant(of: vertical) {
            nested.contentView.scroll(to: nextHorizontal)
            nested.reflectScrolledClipView(nested.contentView)
        }
        surface?.readingDragDidMove(finished: true)
        AIReadingPointer.grabbing.cursor.set()
    }
}
