import AppKit

@MainActor final class AIComposerFooter: NSView {
    private let left: NSStackView
    private let right: NSStackView
    private var footerHeight: NSLayoutConstraint!
    private var rightTop: NSLayoutConstraint!
    private var statusWide: NSLayoutConstraint!
    private var statusCompact: NSLayoutConstraint!
    private var compact = false

    init(left actions: [NSView], status: NSTextField, right preferences: [NSView]) {
        left = NSStackView(views: actions)
        right = NSStackView(views: preferences)
        super.init(frame: .zero)
        for row in [left, right] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 7
        }
        for view in [left, status, right] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        footerHeight = heightAnchor.constraint(equalToConstant: 32)
        rightTop = right.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        statusWide = status.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -8)
        statusCompact = status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9)
        NSLayoutConstraint.activate([
            footerHeight, rightTop, statusWide,
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            left.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            left.heightAnchor.constraint(equalToConstant: 24),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            right.heightAnchor.constraint(equalToConstant: 24),
            status.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 8),
            status.centerYAnchor.constraint(equalTo: left.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        refreshSize()
    }

    func refreshSize() {
        guard bounds.width > 0 else { return }
        let needed = max(420, idealWidth(left) + idealWidth(right) + 61)
        let next = bounds.width < needed
        guard next != compact else { return }
        compact = next
        if compact {
            statusWide.isActive = false
            statusCompact.isActive = true
        } else {
            statusCompact.isActive = false
            statusWide.isActive = true
        }
        rightTop.constant = compact ? 31 : 4
        footerHeight.constant = compact ? 59 : 32
    }

    private func idealWidth(_ row: NSStackView) -> CGFloat {
        let visible = row.arrangedSubviews.filter { !$0.isHidden }
        return visible.reduce(CGFloat(max(0, visible.count - 1)) * row.spacing) { width, child in
            width + max(0, min(190, child.intrinsicContentSize.width))
        }
    }
}

@MainActor enum AIComposerFooterIcon {
    static let add = template(size: 16) { context in
        context.move(to: CGPoint(x: 8, y: 1))
        context.addLine(to: CGPoint(x: 8, y: 15))
        context.move(to: CGPoint(x: 1, y: 8))
        context.addLine(to: CGPoint(x: 15, y: 8))
        context.strokePath()
    }

    static let send = output { context in
        context.move(to: CGPoint(x: 12, y: 18.2))
        context.addLine(to: CGPoint(x: 12, y: 5.8))
        context.move(to: CGPoint(x: 6.7, y: 11.1))
        context.addLine(to: CGPoint(x: 12, y: 5.8))
        context.addLine(to: CGPoint(x: 17.3, y: 11.1))
        context.strokePath()
    }

    static let stop = output { context in
        context.addPath(CGPath(roundedRect: CGRect(x: 7.5, y: 7.5, width: 9, height: 9), cornerWidth: 1.5, cornerHeight: 1.5,
                               transform: nil))
        context.fillPath()
    }

    static func install(_ image: NSImage, on button: NSButton) {
        button.setAccessibilityLabel(button.title)
        button.image = image
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private static func output(_ draw: @escaping (CGContext) -> Void) -> NSImage {
        template(size: 24) { context in
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 24, height: 24))
            context.setBlendMode(.clear)
            draw(context)
            context.endTransparencyLayer()
        }
    }

    private static func template(size: CGFloat, draw: @escaping (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: CGSize(width: size, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.setFillColor(gray: 0, alpha: 1)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            draw(context)
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }
}
