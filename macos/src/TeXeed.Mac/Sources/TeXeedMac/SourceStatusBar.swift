import AppKit
import CoreText

@MainActor final class SourceStatusBar: NSView {
    private var palette = Palette(dark: true)
    override var isFlipped: Bool { true }

    func configure(status: SourceStatusLabel, output: SourceOutputButton, mode: ActionButton, cursor: SourceStatusLabel) {
        let flexible = NSView()
        let cursorMargin = NSView()
        let dock = NSStackView(views: [status, output, flexible, mode, cursorMargin, cursor])
        dock.orientation = .horizontal
        dock.alignment = .centerY
        dock.distribution = .fill
        dock.spacing = 0
        dock.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dock)
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            dock.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            dock.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        dock.setCustomSpacing(6, after: status)
        cursorMargin.widthAnchor.constraint(equalToConstant: 12).isActive = true
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cursor.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func applyPalette(_ palette: Palette) {
        self.palette = palette
        paint(self, palette.sidebar)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        palette.line.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

@MainActor final class SourceStatusLabel: NSTextField {
    private var line: CTLine?
    private var ellipsis: CTLine?
    private var naturalSize = NSSize.zero
    private var tint = Palette(dark: true).muted

    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    // AppKit snaps the two edges separately. A fractional point lost to
    // backing alignment must not turn a fully fitting language into “Markdo…”.
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(naturalSize.width), height: naturalSize.height) }

    init(_ text: String) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        usesSingleLineMode = true
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        display(text, color: tint)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ text: String, color: NSColor) {
        guard line == nil || stringValue != text || tint != color else { return }
        if stringValue != text { stringValue = text }
        if ellipsis == nil || tint != color {
            ellipsis = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label("…", size: 11, ink: color))
        }
        tint = color
        let face = AIBranchNavigationTypography.label(text, size: 11, ink: color)
        let value = CTLineCreateWithAttributedString(face)
        line = value
        var ascender: CGFloat = 0, descender: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(value, &ascender, &descender, &leading))
        updateNaturalSize(NSSize(width: width, height: max(1, ascender + descender + leading)))
    }

    func mirror(_ source: SourceStatusLabel) {
        guard stringValue != source.stringValue || tint != source.tint else { return }
        stringValue = source.stringValue
        tint = source.tint
        line = source.line
        ellipsis = source.ellipsis
        updateNaturalSize(source.naturalSize)
    }

    private func updateNaturalSize(_ size: NSSize) {
        if naturalSize != size {
            naturalSize = size
            invalidateIntrinsicContentSize()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, bounds.width > 0 else { return }
        let drawn = bounds.width < naturalSize.width ? CTLineCreateTruncatedLine(line, bounds.width, .end, ellipsis) : line
        if let drawn { drawSourceStatusText(drawn, in: self, left: 0) }
    }
}

@MainActor final class SourceOutputButton: ActionButton {
    private static let height: CGFloat = 22
    private static let padding: CGFloat = 7
    private static let badgeGap: CGFloat = 4
    private static let badgeSize: CGFloat = 12
    private static let warningGlyph: (line: CTLine, ink: CGRect) = {
        let line = CTLineCreateWithAttributedString(AIReadingEmoji.style("⚠️", attributes: [
            .font: NSFont.systemFont(ofSize: badgeSize)
        ]))
        return (line, CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
    }()
    private var palette = Palette(dark: true)
    private var label: CTLine?
    private var labelWidth: CGFloat = 54.5333333333
    private var hasCompileErrors = false
    private var tracking: NSTrackingArea?
    private var hovering = false
    private var focusedByMouse = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var intrinsicContentSize: NSSize {
        NSSize(width: labelWidth + 2 * Self.padding + Self.badgeGap + Self.badgeSize, height: Self.height)
    }

    func configure(identifier: String) {
        toolTip = nil
        focusRingType = .none
        setButtonType(.pushOnPushOff)
        setAccessibilityIdentifier(identifier)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    func display(expanded: Bool, palette: Palette) {
        let labelText = expanded ? "⌄ 收起输出" : "⌃ 展开输出"
        guard label == nil || title != labelText || self.palette.dark != palette.dark else {
            state = expanded ? .on : .off
            return
        }
        self.palette = palette
        title = labelText
        state = expanded ? .on : .off
        setAccessibilityLabel(expanded ? "收起输出" : "展开输出")
        setAccessibilityExpanded(expanded)
        let styled = NSMutableAttributedString(attributedString: AIBranchNavigationTypography.label(
            labelText, size: 11, ink: expanded ? palette.accent : palette.muted))
        if let symbol = AIBranchNavigationTypography.symbolFont(size: 11) {
            styled.addAttribute(.font, value: symbol, range: NSRange(location: 0, length: 1))
        }
        let line = CTLineCreateWithAttributedString(styled)
        label = line
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if width != labelWidth {
            labelWidth = width
            invalidateIntrinsicContentSize()
        }
        needsDisplay = true
    }

    func displayCompileErrors(_ hasErrors: Bool) {
        guard hasCompileErrors != hasErrors else { return }
        hasCompileErrors = hasErrors
        setAccessibilityHelp(hasErrors ? "编译有错误" : nil)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool {
        focusedByMouse = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled {
            focusedByMouse = true
            _ = window?.makeFirstResponder(self)
            needsDisplay = true
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || hovering {
            (isHighlighted ? palette.line : palette.composerChoiceHover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        }
        if let label { drawSourceStatusText(label, in: self, left: Self.padding) }
        if hasCompileErrors, let context = NSGraphicsContext.current?.cgContext {
            let glyph = Self.warningGlyph
            let center = bounds.minX + Self.padding + labelWidth + Self.badgeGap + Self.badgeSize / 2
            context.saveGState()
            context.translateBy(x: center - glyph.ink.midX, y: bounds.midY + glyph.ink.midY)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(glyph.line, context)
            context.restoreGState()
        }
        if !focusedByMouse, window?.isKeyWindow == true, window?.firstResponder === self {
            let outline = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            outline.setLineDash([1, 1], count: 2, phase: 0)
            outline.lineWidth = 1
            palette.ink.setStroke()
            outline.stroke()
        }
    }
}

@MainActor private func drawSourceStatusText(_ line: CTLine, in view: NSView, left: CGFloat) {
    guard let row = view.superview?.superview as? SourceStatusBar,
          let context = NSGraphicsContext.current?.cgContext else { return }
    let bounds = view.bounds
    // The WPF status label and padded ToggleButton share a text baseline.
    let baselineFromTop: CGFloat = 19.055
    let baseline = view.convert(NSPoint(x: 0, y: row.bounds.minY + baselineFromTop), from: row).y
    context.saveGState()
    context.clip(to: bounds)
    context.translateBy(x: bounds.minX + left, y: baseline)
    context.scaleBy(x: 1, y: -1)
    context.textMatrix = .identity
    context.textPosition = .zero
    CTLineDraw(line, context)
    context.restoreGState()
}
