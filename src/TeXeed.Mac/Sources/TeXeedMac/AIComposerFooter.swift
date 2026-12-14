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
            measuredWidths = titleButtons.map { button in
                (button as? AIComposerCountButton)?.advance ?? AIBranchNavigationTypography.advance(button.title, size: 13)
            }
            measuredWidths.append(AIBranchNavigationTypography.advance(connection.stringValue, size: 13))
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

/// Measure and paint the same shaped line, including when a count gains digits.
@MainActor final class AIComposerCountButton: AIChatTextButton {
    private var palette = Palette(dark: true)
    private var cached: (title: String, line: CTLine, width: CGFloat)?
    override var isFlipped: Bool { true }

    private var caption: (title: String, line: CTLine, width: CGFloat) {
        let text = title
        if let cached, cached.title == text { return cached }
        let line = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(text, size: 13, ink: palette.chatMuted))
        let shaped = (text, line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        cached = shaped
        return shaped
    }

    var advance: CGFloat { caption.width }

    func style(_ palette: Palette) {
        guard self.palette.dark != palette.dark else { return }
        self.palette = palette
        cached = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let text = caption
        drawButton(context, palette: palette) {
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = NSPoint(x: bounds.midX - text.width / 2, y: bounds.midY - 17.29 / 2 + 13.52)
            CTLineDraw(text.line, context)
        }
    }
}

@MainActor class AIComposerIconButton: AIChatActionButton {
    enum Icon {
        case add, steer, enqueue, send, stop

        // WPF stretches the centerline into the shape box minus one pen width.
        // The 1.6 point pen itself is never scaled.
        var path: CGPath {
            let path = CGMutablePath()
            let scale: CGFloat
            switch self {
            case .add:
                scale = 1
                path.move(to: CGPoint(x: 8, y: 1))
                path.addLine(to: CGPoint(x: 8, y: 15))
                path.move(to: CGPoint(x: 1, y: 8))
                path.addLine(to: CGPoint(x: 15, y: 8))
            case .steer:
                scale = 14.4 / 12
                path.move(to: CGPoint(x: 2, y: 13))
                path.addCurve(to: CGPoint(x: 10, y: 4), control1: CGPoint(x: 7, y: 13), control2: CGPoint(x: 10, y: 11))
                path.move(to: CGPoint(x: 6, y: 7))
                path.addLine(to: CGPoint(x: 10, y: 3))
                path.addLine(to: CGPoint(x: 14, y: 7))
            case .enqueue:
                scale = 14.4 / 14
                for (y, right) in [(3.0, 13.0), (7.0, 13.0), (11.0, 8.0)] {
                    path.move(to: CGPoint(x: 2, y: y))
                    path.addLine(to: CGPoint(x: right, y: y))
                }
                path.move(to: CGPoint(x: 10, y: 10))
                path.addLine(to: CGPoint(x: 13, y: 13))
                path.addLine(to: CGPoint(x: 16, y: 10))
            case .send:
                scale = 12.4 / 14
                path.move(to: CGPoint(x: 8, y: 15))
                path.addLine(to: CGPoint(x: 8, y: 1))
                path.move(to: CGPoint(x: 2, y: 7))
                path.addLine(to: CGPoint(x: 8, y: 1))
                path.addLine(to: CGPoint(x: 14, y: 7))
            case .stop:
                return CGPath(roundedRect: CGRect(x: 7.5, y: 7.5, width: 9, height: 9),
                              cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            }
            let box = path.boundingBoxOfPath
            var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                              tx: 12 - box.midX * scale, ty: 12 - box.midY * scale)
            return path.copy(using: &transform)!
        }
    }

    private var icon = Icon.add
    private var path: CGPath?
    private var palette = Palette(dark: true)
    override var isFlipped: Bool { true }

    func install(_ icon: Icon) {
        self.icon = icon
        path = icon.path
        setAccessibilityLabel(title)
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    func style(_ palette: Palette) {
        self.palette = palette
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let path, let context = NSGraphicsContext.current?.cgContext else { return }
        let output = icon == .send || icon == .stop
        let opacity: CGFloat = !available ? 0.4 : isHighlighted ? 0.6 : hover ? 0.8 : 1
        context.saveGState()
        context.setAlpha(opacity)
        if output {
            if opacity < 1 { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            palette.chatFocus.setFill()
            context.fillEllipse(in: bounds)
        }
        context.addPath(path)
        if icon == .stop {
            palette.editor.setFill()
            context.fillPath()
        } else {
            (output ? palette.editor : palette.chatMuted).setStroke()
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.setLineJoin(icon == .add ? .miter : .round)
            context.strokePath()
        }
        if output && opacity < 1 { context.endTransparencyLayer() }
        context.restoreGState()
    }
}
