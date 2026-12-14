import AppKit
import CoreText

/// Both kinds of reply end in a WPF TextBlock with an inline indicator.
/// The 7-point margin travels with the lamp when it wraps onto its own line.
@MainActor struct AIReplyCaption {
    private var lines: [CTLine] = []
    private(set) var size: NSSize = .zero
    private(set) var lampFrame: NSRect = .zero

    init() {}

    init(_ text: String, width: CGFloat, progress: Bool, palette: Palette) {
        guard !text.isEmpty else { return }
        let value = AIReadingTypography.timestampText(text, color: palette.muted)
        let full = CTLineCreateWithAttributedString(value)
        let advance = CGFloat(CTLineGetTypographicBounds(full, nil, nil, nil))
        var last = advance
        var longest: CGFloat = 0
        if advance <= width {
            lines.append(full)
        } else {
            let typesetter = CTTypesetterCreateWithAttributedString(value)
            var start = 0
            while start < value.length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, max(1, width)))
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                lines.append(line)
                start += count
                last = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                if start < value.length {
                    longest = max(longest, last - CGFloat(CTLineGetTrailingWhitespaceWidth(line)))
                }
            }
        }
        let height = AILiveReplyStatus.lineHeight
        var rows = lines.count
        longest = max(longest, last)
        if progress {
            let gap: CGFloat = 7
            let diameter = AIPracticeLamp.diameter
            if last + gap + diameter > width {
                rows += 1
                last = 0
            }
            // WPF computes the vertical axis from the complete caption.
            let ink = CTLineGetBoundsWithOptions(full, .useGlyphPathBounds)
            let baseline = AILiveReplyStatus.baseline + CGFloat(rows - 1) * height
            lampFrame = NSRect(x: last + gap, y: baseline - ink.midY - diameter / 2,
                               width: diameter, height: diameter)
            longest = max(longest, lampFrame.maxX)
        }
        size = NSSize(width: min(width, longest), height: CGFloat(rows) * height)
    }

    func draw(in bounds: NSRect) {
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
}

/// The in-turn phase changes without replacing the answer or its scroll document.
@MainActor final class AILiveReplyStatus: NSView {
    static let lineHeight: CGFloat = 26.5
    nonisolated static let baseline: CGFloat = 20.893
    private static let ruleGap: CGFloat = 16

    private let lamp = AIPracticeLamp(frame: .zero, identifier: "TeXeed.AI.LiveReplyLamp")
    private var layoutCaption = AIReplyCaption()
    private var knownPhases: [String: AIReplyCaption] = [:]
    private var lastWidth: CGFloat = 0
    private var caption = ""
    private var dark = true
    private var lineColor = NSColor.clear
    var fittedHeight: CGFloat { max(Self.lineHeight, layoutCaption.size.height) + Self.ruleGap + 1 }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("TeXeed.AI.LiveReplyStatus")
        addSubview(lamp)
    }

    required init?(coder: NSCoder) { nil }

    func fit(_ text: String, width: CGFloat, palette: Palette) -> CGFloat {
        if lastWidth == width, caption == text, dark == palette.dark, !text.isEmpty { return fittedHeight }
        if lastWidth != width || dark != palette.dark { knownPhases.removeAll(keepingCapacity: true) }
        caption = text
        lastWidth = width
        dark = palette.dark
        lineColor = NSColor(srgbRed: dark ? 68 / 255 : 140 / 255, green: dark ? 58 / 255 : 149 / 255,
                            blue: dark ? 54 / 255 : 159 / 255, alpha: 1)
        if let known = knownPhases[text] { layoutCaption = known }
        else {
            layoutCaption = AIReplyCaption(text, width: width, progress: true, palette: palette)
            if knownPhases.count == 8 { knownPhases.removeAll(keepingCapacity: true) }
            knownPhases[text] = layoutCaption
        }
        setAccessibilityValue(text)
        lamp.display(active: !text.isEmpty, color: palette.thinking)
        needsLayout = true
        needsDisplay = true
        return fittedHeight
    }

    override func layout() {
        super.layout()
        lamp.frame = layoutCaption.lampFrame
    }

    override func draw(_ dirtyRect: NSRect) {
        layoutCaption.draw(in: bounds)
        lineColor.setFill()
        NSRect(x: 0, y: fittedHeight - 1, width: bounds.width, height: 1).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor final class AILiveSentStamp: NSView {
    private var line: CTLine?
    private var text: String?
    private var dark = true
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("TeXeed.AI.LiveSentStamp")
    }

    required init?(coder: NSCoder) { nil }

    func display(_ time: String?, palette: Palette) {
        guard time != text || dark != palette.dark else { return }
        text = time
        dark = palette.dark
        line = time.map { CTLineCreateWithAttributedString(AIReadingTypography.timestampText($0, color: palette.muted)) }
        setAccessibilityElement(line != nil)
        setAccessibilityValue(time)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: 0, y: AILiveReplyStatus.baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
