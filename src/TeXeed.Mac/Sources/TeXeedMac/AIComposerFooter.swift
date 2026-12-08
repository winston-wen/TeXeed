import AppKit
import CoreText

@MainActor final class AIComposerFooter: NSView {
    private let left: NSStackView
    private let badges: NSStackView
    private let badgesViewport = NSView()
    private let right: NSStackView
    private let connection: NSTextField
    private let usage: NSTextField
    private let titleButtons: [NSButton]
    private var choiceWidths: [NSLayoutConstraint] = []
    private var countWidths: [NSLayoutConstraint] = []
    private var connectionLimit: NSLayoutConstraint!
    private var preferredConnection: NSLayoutConstraint!
    private var usageWidth: NSLayoutConstraint!
    private var footerHeight: NSLayoutConstraint!
    private var rightTop: NSLayoutConstraint!
    private var badgesTop: NSLayoutConstraint!
    private var badgesInline: NSLayoutConstraint!
    private var badgesBelow: NSLayoutConstraint!
    private var badgesUntilModels: NSLayoutConstraint!
    private var badgesUntilEdge: NSLayoutConstraint!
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
            if row !== badges { addSubview(row) }
        }
        left.setCustomSpacing(8, after: add)
        badges.spacing = 6
        badgesViewport.setAccessibilityIdentifier("TeXeed.AI.ComposerBadgesViewport")
        badgesViewport.clipsToBounds = true
        badgesViewport.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgesViewport)
        badgesViewport.addSubview(badges)
        right.edgeInsets.left = 8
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
        usageWidth = usage.widthAnchor.constraint(equalToConstant: 11)
        footerHeight = heightAnchor.constraint(equalToConstant: 39)
        rightTop = right.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        badgesTop = badgesViewport.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        badgesInline = badgesViewport.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 6)
        badgesBelow = badgesViewport.leadingAnchor.constraint(equalTo: left.leadingAnchor)
        badgesUntilModels = badgesViewport.trailingAnchor.constraint(equalTo: right.leadingAnchor)
        badgesUntilEdge = badgesViewport.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11)
        let layout: [NSLayoutConstraint] = [
            footerHeight, rightTop, badgesTop, badgesInline, badgesUntilModels, connectionLimit, preferredConnection, usageWidth,
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            left.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -11),
            left.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            left.heightAnchor.constraint(equalToConstant: 24),
            badgesViewport.heightAnchor.constraint(equalToConstant: 24),
            badges.leadingAnchor.constraint(equalTo: badgesViewport.leadingAnchor),
            badges.topAnchor.constraint(equalTo: badgesViewport.topAnchor),
            badges.heightAnchor.constraint(equalToConstant: 24),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 11),
            right.heightAnchor.constraint(equalToConstant: 24)
        ]
        NSLayoutConstraint.activate(choiceWidths + countWidths + layout)
    }

    required init?(coder: NSCoder) { nil }

    func refreshSize(panelWidth: CGFloat? = nil) {
        if let panelWidth, panelWidth > 0 { self.panelWidth = panelWidth }
        let titles = titleButtons.map(\.title) + [connection.stringValue, usage.stringValue]
        if titles != measuredText {
            measuredText = titles
            measuredWidths = titles.dropLast().map { AIBranchNavigationTypography.advance($0, size: 13) }
            usageWidth.constant = AIBranchNavigationTypography.advance(usage.stringValue, size: 11)
            for (offset, width) in countWidths.enumerated() {
                width.constant = measuredWidths[3 + offset] + 10
            }
        }
        let bodyWidth = self.panelWidth ?? bounds.width + 36
        guard bodyWidth > 36 else { return }
        let permissionWidth = min(122, max(65, ceil(measuredWidths[0]) + 16))
        let modelWidth = min(bodyWidth < 420 ? 134 : 190, max(94, ceil(measuredWidths[1]) + 16))
        let effortWidth = min(112, max(48, ceil(measuredWidths[2]) + 16))
        for (constraint, width) in zip(choiceWidths, [permissionWidth, modelWidth, effortWidth]) where constraint.constant != width {
            constraint.constant = width
        }
        let connectionMax = max(0, min(118, bodyWidth - modelWidth - effortWidth - 114))
        if connectionLimit.constant != connectionMax { connectionLimit.constant = connectionMax }
        let connectionWidth = min(connectionMax, measuredWidths[5])
        if preferredConnection.constant != connectionWidth { preferredConnection.constant = connectionWidth }
        // The right-hand model and send group determines the row break. The middle column clips its badges when space runs out.
        let leftWidth = 24 + 8 + permissionWidth + 6 + countWidths[0].constant + 6 + countWidths[1].constant
        let nextWrapsBadges = bodyWidth < leftWidth + 36 + 22
        let next = nextWrapsBadges || bodyWidth < permissionWidth + modelWidth + effortWidth + connectionWidth + 175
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
        if next != compact {
            if next {
                badgesUntilModels.isActive = false
                badgesUntilEdge.isActive = true
            } else {
                badgesUntilEdge.isActive = false
                badgesUntilModels.isActive = true
            }
            compact = next
        }
        wrapsBadges = nextWrapsBadges
        badgesTop.constant = wrapsBadges ? 30 : 4
        rightTop.constant = wrapsBadges ? 56 : compact ? 30 : 4
        footerHeight.constant = rightTop.constant + 24 + 11
    }
}

@MainActor class AIComposerFooterLabel: NSTextField {
    private var cachedLine: (text: String, size: CGFloat, ink: NSColor, line: CTLine)?

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: font?.pointSize == 11 ? 14.63 : 17.29)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let size = font?.pointSize ?? 13
        let text = stringValue
        let ink = textColor ?? .labelColor
        let line: CTLine
        if let cachedLine, cachedLine.text == text, cachedLine.size == size, cachedLine.ink == ink {
            line = cachedLine.line
        } else {
            line = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(text, size: size, ink: ink))
            cachedLine = (text, size, ink, line)
        }
        var visible = line
        if CTLineGetTypographicBounds(line, nil, nil, nil) > bounds.width + 0.25 {
            let ellipsis = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label("…", size: size, ink: ink))
            guard let clipped = CTLineCreateTruncatedLine(line, bounds.width, .end, ellipsis) else { return }
            visible = clipped
        }
        let baseline: CGFloat = size == 11 ? 11.85 : 13.52
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        context.textPosition = NSPoint(x: bounds.minX, y: isFlipped ? bounds.minY + baseline : bounds.maxY - baseline)
        CTLineDraw(visible, context)
        context.restoreGState()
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
