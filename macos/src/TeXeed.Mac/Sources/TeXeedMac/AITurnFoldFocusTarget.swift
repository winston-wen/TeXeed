import AppKit
import CoreText

/// A focusable hit surface for an already painted round control. Text and
/// rules stay in the reading layout; only visible hit targets are mounted.
@MainActor final class AITurnFoldFocusTarget: NSControl {
    enum Part { case row, hint, timestamp }

    let part: Part
    var actionForFold: ((_ focused: Bool) -> Void)?
    var focusScroll: (() -> Void)?
    var tabToReading: ((_ backward: Bool) -> Bool)?
    var forwardWheel: ((NSEvent) -> Void)?
    var isAvailable: (() -> Bool)?
    var turnID = ""
    private var presentedLabel: String?
    private var presentedHelp: String?
    private var pointerEnabled: Bool { isAvailable?() != false }
    private var line: CTLine?
    private var hoverLine: CTLine?
    private var hoverColor: NSColor?
    private var inkOrigin = NSPoint.zero
    private var tracking: NSTrackingArea?
    private var hovered = false

    var paintedInkOrigin: NSPoint { inkOrigin }

    init(_ part: Part) {
        self.part = part
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier(part == .row ? "TeXeed.AI.FoldedTurn" :
            part == .hint ? "TeXeed.AI.FoldGroupCommand" : "TeXeed.AI.FoldTurnTimestamp")
        focusRingType = .none
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { pointerEnabled }

    func describe(_ label: String, help: String) {
        if presentedLabel != label {
            presentedLabel = label
            setAccessibilityLabel(label)
        }
        if presentedHelp != help {
            presentedHelp = help
            setAccessibilityHelp(help)
        }
    }

    func paint(_ line: CTLine?, hoverLine: CTLine? = nil, hoverColor: NSColor? = nil, origin: NSPoint = .zero) {
        guard self.line !== line || self.hoverLine !== hoverLine || self.hoverColor != hoverColor || inkOrigin != origin else { return }
        self.line = line
        self.hoverLine = hoverLine
        self.hoverColor = hoverColor
        inkOrigin = origin
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if part == .hint, tracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    func resetHover() { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let hover = hovered && pointerEnabled
        if hover, let hoverColor {
            hoverColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        guard let glyphs = hover ? hoverLine ?? line : line, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = inkOrigin
        CTLineDraw(glyphs, context)
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        pointerEnabled ? super.hitTest(point) : nil
    }

    override func resetCursorRects() {
        if pointerEnabled, !visibleRect.isEmpty { addCursorRect(visibleRect, cursor: AIReadingPointer.link.cursor) }
    }

    override func mouseDown(with event: NSEvent) {
        guard pointerEnabled, event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 { actionForFold?(window?.firstResponder === self) }
        else if event.clickCount == 1, part != .hint { focusScroll?() }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if pointerEnabled, event.keyCode == 48,
           modifiers.isEmpty || (part == .timestamp && modifiers == .shift),
           tabToReading?(modifiers == .shift) == true { return }
        guard pointerEnabled, modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        if [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { actionForFold?(true) }
            return
        }
        super.keyDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if let forwardWheel { forwardWheel(event) }
        else { super.scrollWheel(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard pointerEnabled, let actionForFold else { return false }
        actionForFold(window?.firstResponder === self)
        return true
    }
}
