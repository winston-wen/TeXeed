import AppKit

@MainActor final class AIComposerFooter: NSView {
    private let left: NSStackView
    private let right: NSStackView
    private let connection: NSTextField
    private let choices: [NSButton]
    private var choiceWidths: [NSLayoutConstraint] = []
    private var connectionLimit: NSLayoutConstraint!
    private var preferredConnection: NSLayoutConstraint!
    private var footerHeight: NSLayoutConstraint!
    private var rightTop: NSLayoutConstraint!
    private var wideGap: NSLayoutConstraint!
    private var compact = false
    private var measuredText: [String] = []
    private var measuredWidths: [CGFloat] = []
    private var panelWidth: CGFloat?

    init(left actions: [NSView], right preferences: [NSView], connection: NSTextField,
         permission: NSButton, model: NSButton, effort: NSButton) {
        left = NSStackView(views: actions)
        right = NSStackView(views: preferences)
        choices = [permission, model, effort]
        self.connection = connection
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.ComposerFooter")
        for row in [left, right] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 7
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
        }
        left.setCustomSpacing(8, after: actions[0])
        left.setCustomSpacing(6, after: permission)
        left.setCustomSpacing(6, after: actions[2])
        right.setCustomSpacing(5, after: model)
        right.setCustomSpacing(8, after: effort)
        choiceWidths = zip(choices, [65.0, 94.0, 48.0]).map { button, size in
            let width = button.widthAnchor.constraint(equalToConstant: size)
            width.priority = .init(760)
            return width
        }
        connectionLimit = connection.widthAnchor.constraint(lessThanOrEqualToConstant: 118)
        preferredConnection = connection.widthAnchor.constraint(equalToConstant: 118)
        preferredConnection.priority = .init(745)
        footerHeight = heightAnchor.constraint(equalToConstant: 39)
        rightTop = right.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        wideGap = right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8)
        wideGap.priority = .init(770)
        NSLayoutConstraint.activate(choiceWidths + [
            footerHeight, rightTop, wideGap, connectionLimit, preferredConnection,
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            left.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -11),
            left.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            left.heightAnchor.constraint(equalToConstant: 24),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 11),
            right.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        refreshSize()
    }

    func refreshSize(panelWidth: CGFloat? = nil) {
        if let panelWidth, panelWidth > 0 { self.panelWidth = panelWidth }
        let bodyWidth = self.panelWidth ?? bounds.width + 36
        guard bodyWidth > 36 else { return }
        let titles = choices.map(\.title)
        if titles != measuredText {
            measuredText = titles
            measuredWidths = choices.map { button in
                ceil((button.title as NSString).size(withAttributes: [
                    .font: button.font ?? NSFont.systemFont(ofSize: 13)
                ]).width) + 16
            }
        }
        let permissionWidth = min(122, max(65, measuredWidths[0]))
        let modelWidth = min(bodyWidth < 420 ? 134 : 190, max(94, measuredWidths[1]))
        let effortWidth = min(112, max(48, measuredWidths[2]))
        for (constraint, width) in zip(choiceWidths, [permissionWidth, modelWidth, effortWidth]) where constraint.constant != width {
            constraint.constant = width
        }
        let connectionMax = max(0, min(118, bodyWidth - modelWidth - effortWidth - 114))
        if connectionLimit.constant != connectionMax { connectionLimit.constant = connectionMax }
        let connectionWidth = max(0, min(connectionMax, connection.intrinsicContentSize.width))
        if preferredConnection.constant != connectionWidth { preferredConnection.constant = connectionWidth }
        let next = bodyWidth < permissionWidth + modelWidth + effortWidth + connectionWidth + 175
        guard next != compact else { return }
        compact = next
        wideGap.isActive = !compact
        rightTop.constant = compact ? 30 : 4
        footerHeight.constant = compact ? 65 : 39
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

    static let steer = template(size: 16) { context in
        context.move(to: CGPoint(x: 2, y: 13))
        context.addCurve(to: CGPoint(x: 10, y: 4), control1: CGPoint(x: 7, y: 13), control2: CGPoint(x: 10, y: 11))
        context.move(to: CGPoint(x: 6, y: 7))
        context.addLine(to: CGPoint(x: 10, y: 3))
        context.addLine(to: CGPoint(x: 14, y: 7))
        context.strokePath()
    }

    static let enqueue = template(size: 16) { context in
        for (y, right) in [(3.0, 13.0), (7.0, 13.0), (11.0, 8.0)] {
            context.move(to: CGPoint(x: 2, y: y))
            context.addLine(to: CGPoint(x: right, y: y))
        }
        context.move(to: CGPoint(x: 10, y: 10))
        context.addLine(to: CGPoint(x: 13, y: 13))
        context.addLine(to: CGPoint(x: 16, y: 10))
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
        image.cacheMode = .never
        return image
    }
}
