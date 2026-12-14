import AppKit
import CoreText

/// The in-turn phase changes without replacing the answer or its scroll document.
@MainActor final class AILiveReplyStatus: NSView {
    static let lineHeight: CGFloat = 26.5
    nonisolated static let baseline: CGFloat = 20.893
    private static let lampGap: CGFloat = 7
    private static let ruleGap: CGFloat = 16

    private let lamp = AIPracticeLamp(frame: .zero, identifier: "TeXeed.AI.LiveReplyLamp")
    private var lines: [CTLine] = []
    private var knownPhases: [String: [CTLine]] = [:]
    private var lastWidth: CGFloat = 0
    private var caption = ""
    private var dark = true
    private var lineColor = NSColor.clear
    var fittedHeight: CGFloat { CGFloat(max(1, lines.count)) * Self.lineHeight + Self.ruleGap + 1 }
    override var isFlipped: Bool { true }

    // Only the last line shares its width with the inline lamp.
    static func lineLength(_ typesetter: CTTypesetter, start: Int, length: Int,
                           width: CGFloat, room: CGFloat) -> Int {
        let span = max(1, CTTypesetterSuggestLineBreak(typesetter, start, room))
        guard start + span < length, width > room else { return span }
        let full = CTTypesetterSuggestLineBreak(typesetter, start, width)
        return start + full < length ? max(span, full) : span
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("TeXeed.AI.LiveReplyStatus")
        addSubview(lamp)
    }

    required init?(coder: NSCoder) { nil }

    func fit(_ text: String, width: CGFloat, palette: Palette) -> CGFloat {
        if lastWidth == width, caption == text, dark == palette.dark, !lines.isEmpty { return fittedHeight }
        if lastWidth != width || dark != palette.dark { knownPhases.removeAll(keepingCapacity: true) }
        caption = text
        lastWidth = width
        dark = palette.dark
        lineColor = NSColor(srgbRed: dark ? 68 / 255 : 140 / 255, green: dark ? 58 / 255 : 149 / 255,
                            blue: dark ? 54 / 255 : 159 / 255, alpha: 1)
        if let known = knownPhases[text] { lines = known }
        else {
            let value = AIReadingTypography.timestampText(text, color: palette.muted)
            let room = max(1, width - AIPracticeLamp.diameter - Self.lampGap)
            let typesetter = CTTypesetterCreateWithAttributedString(value)
            lines.removeAll(keepingCapacity: true)
            var offset = 0
            while offset < value.length {
                let span = Self.lineLength(typesetter, start: offset, length: value.length, width: width, room: room)
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: span)))
                offset += span
            }
            if knownPhases.count == 8 { knownPhases.removeAll(keepingCapacity: true) }
            knownPhases[text] = lines
        }
        setAccessibilityValue(text)
        lamp.display(active: !lines.isEmpty, color: palette.thinking)
        needsLayout = true
        needsDisplay = true
        return fittedHeight
    }

    override func layout() {
        super.layout()
        guard let last = lines.last else { return }
        let ink = CTLineGetBoundsWithOptions(last, .useGlyphPathBounds)
        let advance = CGFloat(CTLineGetTypographicBounds(last, nil, nil, nil))
        let inkAxis = Self.baseline + CGFloat(lines.count - 1) * Self.lineHeight - ink.midY
        let diameter = AIPracticeLamp.diameter
        lamp.frame = NSRect(x: advance + Self.lampGap, y: inkAxis - diameter / 2, width: diameter, height: diameter)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.clip(to: bounds)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            for (index, line) in lines.enumerated() {
                context.textPosition = CGPoint(x: 0, y: Self.baseline + CGFloat(index) * Self.lineHeight)
                CTLineDraw(line, context)
            }
            context.restoreGState()
        }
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
