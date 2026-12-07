import AppKit
import CoreText

@MainActor final class AIPracticeChoice: NSButton {
    enum Kind {
        case radio, checkbox

        var height: CGFloat { self == .radio ? 22.4 : 23.4 }
        var labelX: CGFloat { self == .radio ? 19 : 20 }
        var labelBaseline: CGFloat { self == .radio ? 17.45 : 18.45 }
    }

    static let leadingMargin: CGFloat = 3
    static let trailingMargin: CGFloat = 10
    let kind: Kind
    var onTraverse: ((_ direction: Int, _ sameLine: Bool) -> Bool)?
    private var palette = Palette(dark: true)
    private var label: CTLine?
    private var labelWidth: CGFloat = 0
    private var pointerTracking: NSTrackingArea?
    private var hovering = false
    private var pointerActivating = false
    private var keyboardFocused = false
    private var keyboardPressed = false

    init(kind: Kind, title: String) {
        self.kind = kind
        super.init(frame: .zero)
        setButtonType(kind == .radio ? .radio : .switch)
        self.title = title
        setAccessibilityLabel(title)
        setAccessibilityRole(kind == .radio ? .radioButton : .checkBox)
        isBordered = false
        focusRingType = .none
        updateLabel()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize { NSSize(width: kind.labelX + labelWidth, height: kind.height) }
    var readingBaselineFromTop: CGFloat { kind.height / 2 + 6.75 }

    func applyTheme(_ palette: Palette) {
        guard self.palette.dark != palette.dark else { return }
        self.palette = palette
        updateLabel()
    }

    private func updateLabel() {
        let formatted = AIReadingTypography.chatText(title, attributes: [.font: AIReadingTypography.body,
            .foregroundColor: palette.practiceInk])
        let line = CTLineCreateWithAttributedString(formatted)
        label = line
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if abs(width - labelWidth) >= 0.01 {
            labelWidth = width
            invalidateIntrinsicContentSize()
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if window != nil, pointerTracking == nil {
            let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                          owner: self, userInfo: nil)
            addTrackingArea(tracking)
            pointerTracking = tracking
        }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let pointerTracking { removeTrackingArea(pointerTracking); self.pointerTracking = nil }
            hovering = false
            keyboardPressed = false
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        keyboardFocused = !pointerActivating
        needsDisplay = true
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocused = false
        keyboardPressed = false
        needsDisplay = true
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pointerActivating = true
        defer { pointerActivating = false }
        _ = window?.makeFirstResponder(self)
        keyboardFocused = false
        needsDisplay = true
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.modifierFlags.intersection([.control, .option, .command]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123, 124:
            if onTraverse?(event.keyCode == 123 ? -1 : 1, true) == true { return }
        case 48:
            if onTraverse?(event.modifierFlags.contains(.shift) ? -1 : 1, false) == true { return }
        case 49:
            keyboardPressed = true
            needsDisplay = true
            return
        default: break
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, keyboardPressed {
            keyboardPressed = false
            if isEnabled && window?.firstResponder === self { performClick(nil) }
            needsDisplay = true
            return
        }
        super.keyUp(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dimmed = kind == .checkbox && !isEnabled
        if dimmed {
            context.saveGState()
            context.setAlpha(0.45)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        switch kind {
        case .radio:
            drawRadio()
        case .checkbox:
            drawCheckbox()
        }
        if let label {
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = NSPoint(x: kind.labelX, y: kind.labelBaseline)
            CTLineDraw(label, context)
            context.restoreGState()
        }
        if dimmed {
            context.endTransparencyLayer()
            context.restoreGState()
        }
        if keyboardFocused, window?.isKeyWindow == true, isEnabled {
            let inset = kind == .radio ? NSRect(x: 14, y: 0, width: bounds.width - 14, height: bounds.height)
                : bounds.insetBy(dx: 2, dy: 2)
            let focus = NSBezierPath(rect: inset.insetBy(dx: 0.5, dy: 0.5))
            focus.lineWidth = 1
            focus.setLineDash([1, 2], count: 2, phase: 0)
            palette.practiceInk.setStroke()
            focus.stroke()
        }
    }

    private func drawRadio() {
        let interactive = hovering || keyboardPressed || isHighlighted
        let stroke = !isEnabled ? rgb(0xbcbcbc) : interactive ? rgb(0x5593ff) : rgb(0x707070)
        let fill = !isEnabled ? rgb(0xe6e6e6) : interactive ? rgb(0xf3f9ff) : .white
        let ring = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 11, height: 11))
        fill.setFill()
        ring.fill()
        stroke.setStroke()
        ring.lineWidth = 1
        ring.stroke()
        if state == .on {
            (isEnabled ? rgb(0x212121) : rgb(0x707070)).setFill()
            NSBezierPath(ovalIn: NSRect(x: 4, y: 4, width: 6, height: 6)).fill()
        }
    }

    private func drawCheckbox() {
        let top: CGFloat = 4.7
        let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: top + 0.5, width: 13, height: 13), xRadius: 1.5, yRadius: 1.5)
        palette.sidebar.setFill()
        shape.fill()
        palette.practiceChoiceBorder.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        if state == .on {
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: 3, y: top + 7))
            tick.line(to: NSPoint(x: 6, y: top + 10))
            tick.line(to: NSPoint(x: 11, y: top + 3))
            palette.accent.setStroke()
            tick.lineWidth = 1.5
            tick.stroke()
        }
    }

    private func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
