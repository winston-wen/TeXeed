import AppKit

@MainActor final class AIComposerFooter: NSView {
    private let left: NSStackView
    private let badges: NSStackView
    private let right: NSStackView
    private let connection: NSTextField
    private let usage: NSTextField
    private let titleButtons: [NSButton]
    private var choiceWidths: [NSLayoutConstraint] = []
    private var countWidths: [NSLayoutConstraint] = []
    private var connectionLimit: NSLayoutConstraint!
    private var preferredConnection: NSLayoutConstraint!
    private var footerHeight: NSLayoutConstraint!
    private var rightTop: NSLayoutConstraint!
    private var badgesTop: NSLayoutConstraint!
    private var badgesInline: NSLayoutConstraint!
    private var badgesBelow: NSLayoutConstraint!
    private var wideGap: NSLayoutConstraint!
    private var compact = false
    private var wrapsBadges = false
    private var measuredText: [String] = []
    private var measuredWidths: [CGFloat] = []
    private var panelWidth: CGFloat?

    init(add: NSButton, permission: NSButton, references: NSButton, attachments: NSButton,
         usage: NSTextField, connection: NSTextField, model: NSButton, effort: NSButton,
         send: NSButton, stop: NSButton) {
        left = NSStackView(views: [add, permission])
        badges = NSStackView(views: [references, attachments])
        right = NSStackView(views: [usage, connection, model, effort, stop, send])
        titleButtons = [permission, model, effort, references, attachments]
        self.connection = connection
        self.usage = usage
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.ComposerFooter")
        for row in [left, badges, right] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 7
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
        }
        left.setCustomSpacing(8, after: add)
        badges.spacing = 6
        right.setCustomSpacing(5, after: model)
        right.setCustomSpacing(8, after: effort)
        choiceWidths = zip([permission, model, effort], [65.0, 94.0, 48.0]).map { button, size in
            let width = button.widthAnchor.constraint(equalToConstant: size)
            width.priority = .init(760)
            return width
        }
        // These captions change after the pane has already been laid out. Reserve
        // their measured width rather than relying on AppKit's cached cell size.
        countWidths = [references, attachments].map { button in
            let width = button.widthAnchor.constraint(equalToConstant: 0)
            width.priority = .init(780)
            return width
        }
        usage.setContentCompressionResistancePriority(.init(755), for: .horizontal)
        connectionLimit = connection.widthAnchor.constraint(lessThanOrEqualToConstant: 118)
        preferredConnection = connection.widthAnchor.constraint(equalToConstant: 118)
        preferredConnection.priority = .init(745)
        footerHeight = heightAnchor.constraint(equalToConstant: 39)
        rightTop = right.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        badgesTop = badges.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        badgesInline = badges.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 6)
        badgesBelow = badges.leadingAnchor.constraint(equalTo: left.leadingAnchor)
        wideGap = right.leadingAnchor.constraint(greaterThanOrEqualTo: badges.trailingAnchor, constant: 8)
        wideGap.priority = .init(770)
        NSLayoutConstraint.activate(choiceWidths + countWidths + [
            footerHeight, rightTop, badgesTop, badgesInline, wideGap, connectionLimit, preferredConnection,
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            left.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -11),
            left.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            left.heightAnchor.constraint(equalToConstant: 24),
            badges.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -11),
            badges.heightAnchor.constraint(equalToConstant: 24),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 11),
            right.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func refreshSize(panelWidth: CGFloat? = nil) {
        if let panelWidth, panelWidth > 0 { self.panelWidth = panelWidth }
        let titles = titleButtons.map(\.title)
        if titles != measuredText {
            measuredText = titles
            measuredWidths = titleButtons.map { button in
                ceil((button.title as NSString).size(withAttributes: [
                    .font: button.font ?? NSFont.systemFont(ofSize: 13)
                ]).width)
            }
            for (offset, width) in countWidths.enumerated() {
                width.constant = measuredWidths[3 + offset] + 10
            }
        }
        let bodyWidth = self.panelWidth ?? bounds.width + 36
        guard bodyWidth > 36 else { return }
        let permissionWidth = min(122, max(65, measuredWidths[0] + 16))
        let modelWidth = min(bodyWidth < 420 ? 134 : 190, max(94, measuredWidths[1] + 16))
        let effortWidth = min(112, max(48, measuredWidths[2] + 16))
        for (constraint, width) in zip(choiceWidths, [permissionWidth, modelWidth, effortWidth]) where constraint.constant != width {
            constraint.constant = width
        }
        let connectionMax = max(0, min(118, bodyWidth - modelWidth - effortWidth - 114))
        if connectionLimit.constant != connectionMax { connectionLimit.constant = connectionMax }
        let connectionWidth = max(0, min(connectionMax, connection.intrinsicContentSize.width))
        // Keep the Windows compact breakpoint, but also account for the actual
        // badges and usage caption so growing text cannot consume their space.
        let leftWidth = 24 + 8 + permissionWidth + 6 + countWidths[0].constant + 6 + countWidths[1].constant
        let rightWidth = usage.intrinsicContentSize.width + 7 + 7 + modelWidth + 5 + effortWidth + 8 + 24
        let roomForConnection = bodyWidth - (leftWidth + rightWidth + 36 + 22 + 8)
        // The connection name is already a truncating label. Spend its extra
        // width before wrapping the right-hand group, not the button captions.
        let nextWrapsBadges = bodyWidth < leftWidth + 36 + 22
        let next = nextWrapsBadges || bodyWidth < permissionWidth + modelWidth + effortWidth + connectionWidth + 175 ||
            roomForConnection < min(connectionWidth, 12)
        let displayedConnection = next ? connectionWidth : min(connectionWidth, roomForConnection)
        if preferredConnection.constant != displayedConnection { preferredConnection.constant = displayedConnection }
        guard next != compact || nextWrapsBadges != wrapsBadges else { return }
        if nextWrapsBadges != wrapsBadges {
            if nextWrapsBadges {
                badgesInline.isActive = false
                badgesBelow.isActive = true
            } else {
                badgesBelow.isActive = false
                badgesInline.isActive = true
            }
        }
        compact = next
        wrapsBadges = nextWrapsBadges
        wideGap.isActive = !compact
        badgesTop.constant = wrapsBadges ? 30 : 4
        rightTop.constant = wrapsBadges ? 56 : compact ? 30 : 4
        footerHeight.constant = rightTop.constant + 24 + 11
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
