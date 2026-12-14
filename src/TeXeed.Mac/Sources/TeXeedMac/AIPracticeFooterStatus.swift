import AppKit
import CoreText
import QuartzCore

@MainActor final class AIPracticeFooterStatus: NSView {
    var onStampClick: ((NSEvent) -> Void)?
    private let gap: CGFloat = 7
    private var lines: [CTLine] = []
    private var inkMidY: CGFloat = 0
    private var lamp: AIPracticeLamp?
    private(set) var text = ""
    private var progress = false
    private var palette = Palette(dark: true)
    private var fitWidth: CGFloat?
    private var size = NSSize.zero

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("TeXeed.AI.PracticeReplyStamp")
    }

    required init?(coder: NSCoder) { nil }

    func display(_ text: String, progress: Bool, palette: Palette) {
        guard text != self.text || progress != self.progress || self.palette.dark != palette.dark else { return }
        self.text = text
        self.progress = progress
        self.palette = palette
        fitWidth = nil
        setAccessibilityLabel(text)
        if progress && lamp == nil {
            let indicator = AIPracticeLamp(frame: .zero)
            addSubview(indicator)
            lamp = indicator
        }
        lamp?.display(active: progress, color: palette.thinking)
        needsLayout = true
        needsDisplay = true
    }

    func measure(in width: CGFloat) -> NSSize {
        guard fitWidth != width else { return size }
        fitWidth = width
        lines.removeAll(keepingCapacity: true)
        let reserve = progress ? gap + AIPracticeLamp.diameter : 0
        let value = AIReadingTypography.timestampText(text, color: palette.muted)
        let room = max(1, width - reserve)
        if value.length == 0 {
            size = .zero
            return size
        }
        let single = CTLineCreateWithAttributedString(value)
        // WPF aligns the lamp using the entire caption, even on a short final line.
        if progress { inkMidY = CTLineGetBoundsWithOptions(single, .useGlyphPathBounds).midY }
        let singleWidth = CGFloat(CTLineGetTypographicBounds(single, nil, nil, nil))
        if singleWidth <= room {
            lines.append(single)
            size = NSSize(width: min(width, singleWidth + reserve), height: AILiveReplyStatus.lineHeight)
            needsLayout = true
            needsDisplay = true
            return size
        }
        let typesetter = CTTypesetterCreateWithAttributedString(value)
        var advance: CGFloat = 0
        var start = 0
        while start < value.length {
            let count = AILiveReplyStatus.lineLength(typesetter, start: start, length: value.length, width: width, room: room)
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            lines.append(line)
            start += count
            let extra = start == value.length ? reserve : -CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            advance = max(advance, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + extra)
        }
        size = NSSize(width: min(width, advance), height: CGFloat(lines.count) * AILiveReplyStatus.lineHeight)
        needsLayout = true
        needsDisplay = true
        return size
    }

    override func layout() {
        super.layout()
        guard let line = lines.last, let lamp, !lamp.isHidden else { return }
        let baseline = AILiveReplyStatus.baseline + CGFloat(lines.count - 1) * AILiveReplyStatus.lineHeight
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let diameter = AIPracticeLamp.diameter
        lamp.frame = NSRect(x: advance + gap, y: baseline - inkMidY - diameter / 2, width: diameter, height: diameter)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 0, y: AILiveReplyStatus.baseline + CGFloat(index) * AILiveReplyStatus.lineHeight)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) { onStampClick?(event) }
}

@MainActor final class AIPracticeDecisionBar: NSView {
    let notice = AIPracticeFooterStatus(frame: .zero)
    let confirm = AIPracticeActionButton("确认并继续", fire: {})
    let end = AIPracticeActionButton("结束本轮", fire: {})
    private let row = FlippedRow()
    private let rule = FooterRule()
    private var height: NSLayoutConstraint!
    private var showsRule = false
    private var width: CGFloat = 0
    private var previous: Geometry?
    private var movingFocusToProgress = false
    private struct Geometry: Equatable {
        let width: CGFloat
        let stamp: NSSize
        let primary: CGFloat
        let secondary: CGFloat
        let rule: Bool
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { movingFocusToProgress }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("TeXeed.AI.PracticeReplyFooter")
        row.setAccessibilityIdentifier("TeXeed.AI.PracticeReplyRow")
        rule.setAccessibilityIdentifier("TeXeed.AI.PracticeReplyRule")
        addSubview(row)
        row.addSubview(notice)
        row.addSubview(confirm)
        row.addSubview(end)
        addSubview(rule)
        height = heightAnchor.constraint(equalToConstant: 45)
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func focusProgress() {
        guard let window else { return }
        // Accept the handoff from the disappearing button without adding a Tab stop.
        movingFocusToProgress = true
        let moved = window.makeFirstResponder(self)
        movingFocusToProgress = false
        guard moved else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.firstResponder === self else { return }
            _ = window.makeFirstResponder(window)
        }
    }

    func style(_ palette: Palette, showsRule: Bool) {
        self.showsRule = showsRule
        confirm.style(palette, accent: true)
        end.style(palette, accent: false)
        rule.isHidden = !showsRule
        rule.apply(dark: palette.dark)
    }

    @discardableResult
    func fit(width: CGFloat) -> CGFloat {
        if isHidden { return 0 }
        self.width = width
        let stampSize = notice.measure(in: width)
        let geometry = Geometry(width: width, stamp: stampSize,
            primary: confirm.isHidden ? 0 : confirm.advance,
            secondary: end.isHidden ? 0 : end.advance, rule: showsRule)
        if geometry == previous { return height.constant }
        previous = geometry
        var left: CGFloat = 0
        var top: CGFloat = 0
        var lineHeight: CGFloat = 0
        var line: [(NSView, CGFloat, NSSize)] = []
        func flush() {
            for (view, x, size) in line {
                let frame = NSRect(x: x, y: top + (lineHeight - size.height) / 2, width: size.width, height: size.height)
                if view.frame != frame { view.frame = frame }
            }
            top += lineHeight
            left = 0
            lineHeight = 0
            line.removeAll(keepingCapacity: true)
        }
        if !notice.isHidden {
            line.append((notice, 0, stampSize))
            left = stampSize.width
            lineHeight = stampSize.height
        }
        for button in [confirm, end] where !button.isHidden {
            let size = NSSize(width: min(max(1, width - 8), button.advance), height: 28)
            if left > 0, left + 8 + size.width > width { flush() }
            line.append((button, left + 8, size))
            left += 8 + size.width
            lineHeight = max(lineHeight, size.height)
        }
        flush()
        row.frame = NSRect(x: 0, y: 0, width: width, height: top)
        rule.frame = NSRect(x: 0, y: top + 16, width: width, height: 1)
        let fitted = top + (showsRule ? 17 : 0)
        if height.constant != fitted { height.constant = fitted }
        return fitted
    }

    override func layout() {
        super.layout()
        if bounds.width != width { fit(width: bounds.width) }
    }

    private final class FlippedRow: NSView {
        override var isFlipped: Bool { true }
    }

    private final class FooterRule: NSView {
        private var dark = true
        func apply(dark: Bool) {
            if self.dark != dark { self.dark = dark; needsDisplay = true }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor(srgbRed: dark ? 68 / 255 : 140 / 255,
                    green: dark ? 58 / 255 : 149 / 255, blue: dark ? 54 / 255 : 159 / 255, alpha: 1).setFill()
            bounds.fill()
        }
    }
}

@MainActor final class AIPracticeActionButton: AIComposerItemButton {
    private var palette = Palette(dark: true)
    private var ink: CTLine?
    private var accent = false
    private var hover = false
    private var tracking: NSTrackingArea?
    private var styledTitle: String?
    // Native disabling would make AppKit drop the responder before the footer is ready.
    var keepsDisabledFocus = false { didSet { if oldValue != keepsDisabledFocus { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var isEnabled: Bool { didSet { if oldValue != isEnabled { needsDisplay = true } } }
    override func isAccessibilityEnabled() -> Bool { !keepsDisabledFocus && super.isAccessibilityEnabled() }

    var advance: CGFloat { (ink.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0) + (accent ? 20 : 18) }

    func style(_ palette: Palette, accent: Bool) {
        if styledTitle == title, self.palette.dark == palette.dark, self.accent == accent { return }
        styledTitle = title
        self.palette = palette
        self.accent = accent
        ink = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(title, size: 15,
            ink: accent ? palette.practiceGrade : palette.muted))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking != nil { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty {
            if !event.isARepeat, isEnabled { performClick(nil) }
        } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ink, let context = NSGraphicsContext.current?.cgContext else { return }
        let available = isEnabled && !keepsDisabledFocus
        let opacity: CGFloat = !available ? 0.45 : isHighlighted ? 0.72 : 1
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        if available && hover {
            palette.composerChoiceHover.setFill()
            outline.fill()
        }
        if accent {
            palette.practiceGrade.withAlphaComponent(opacity).setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
        let glyphs = CTLineGetBoundsWithOptions(ink, .useGlyphPathBounds)
        context.saveGState()
        context.clip(to: bounds.insetBy(dx: 1, dy: 1))
        context.setAlpha(opacity)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = NSPoint(x: accent ? 10 : 9, y: bounds.midY + glyphs.midY - 0.15)
        CTLineDraw(ink, context)
        context.restoreGState()
    }
}

@MainActor final class AIPracticeLamp: NSView {
    static let diameter: CGFloat = 13
    private var tint: CGColor = NSColor.clear.cgColor

    init(frame: NSRect, identifier: String = "AIPracticeContinuationIndicator") {
        super.init(frame: frame)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityElement(false)
        wantsLayer = true
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAnimation),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer { CAShapeLayer() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateAnimation() }
    override func viewDidHide() { super.viewDidHide(); updateAnimation() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateAnimation() }

    func display(active: Bool, color: NSColor) {
        let changed = isHidden == active || tint != color.cgColor
        isHidden = !active
        tint = color.cgColor
        if changed { updateAnimation() }
    }

    @objc private func updateAnimation() {
        guard let shape = layer as? CAShapeLayer else { return }
        shape.removeAllAnimations()
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let size = Self.diameter
        let inset: CGFloat = reduced ? 0.75 : 0
        shape.path = CGPath(ellipseIn: CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2), transform: nil)
        shape.fillColor = tint
        shape.strokeColor = reduced ? tint : nil
        shape.lineWidth = 1.5
        let animation: CAAnimation
        if reduced {
            let blink = CAKeyframeAnimation(keyPath: "fillColor")
            blink.values = [tint, NSColor.clear.cgColor, tint]
            blink.keyTimes = [0, 0.5, 1]
            blink.calculationMode = .discrete
            blink.duration = 1
            animation = blink
        } else {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.35
            breathe.toValue = 1
            breathe.duration = 0.8
            breathe.autoreverses = true
            animation = breathe
        }
        animation.repeatCount = .infinity
        shape.add(animation, forKey: "continuation")
    }
}
