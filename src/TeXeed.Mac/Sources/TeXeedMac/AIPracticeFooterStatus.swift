import AppKit
import CoreText
import QuartzCore

@MainActor final class AIPracticeFooterStatus: NSView {
    var onStampClick: ((NSEvent) -> Void)?
    private let notice = NSTextField(labelWithString: "")
    private var lamp: AIPracticeLamp?
    private let gap: CGFloat = 7

    override init(frame: NSRect) {
        super.init(frame: frame)
        notice.font = .systemFont(ofSize: AIPracticeLamp.diameter)
        addSubview(notice)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ text: String, progress: Bool, palette: Palette) {
        let changed = text != notice.stringValue || progress != (lamp?.isHidden == false)
        notice.stringValue = text
        notice.textColor = palette.muted
        if progress && lamp == nil {
            let view = AIPracticeLamp(frame: .zero)
            addSubview(view)
            lamp = view
        }
        lamp?.display(active: progress, color: palette.thinking)
        if changed {
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    override var intrinsicContentSize: NSSize {
        let label = notice.intrinsicContentSize
        return NSSize(width: label.width + (lamp?.isHidden == false ? gap + AIPracticeLamp.diameter : 0),
                      height: max(label.height, AIPracticeLamp.diameter))
    }

    override func layout() {
        super.layout()
        let size = notice.intrinsicContentSize
        let reservation = lamp?.isHidden == false ? gap + AIPracticeLamp.diameter : 0
        notice.frame = NSRect(x: 0, y: bounds.midY - size.height / 2,
                              width: min(max(0, bounds.width - reservation), size.width), height: size.height)
        if let lamp, !lamp.isHidden {
            let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(notice.attributedStringValue), .useGlyphPathBounds)
            let axis = notice.frame.minY + notice.lastBaselineOffsetFromBottom + ink.midY
            let diameter = AIPracticeLamp.diameter
            lamp.frame = NSRect(x: notice.frame.maxX + gap, y: axis - diameter / 2, width: diameter, height: diameter)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) { onStampClick?(event) }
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
