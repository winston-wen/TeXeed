import AppKit
import CoreText

/// Empty and pending-source controls live in the reading document, not in a floating toolbar.
@MainActor final class AIEmptyConversationPrompt: NSView {
    private final class PromptBox: NSView {
        override var isFlipped: Bool { true }
    }
    private let prompt = PromptBox()
    private let title = AIConversationIntroText("AI 对话", size: 26, emphasizedChinese: true)
    private let caption = AIConversationIntroText("从一个问题，或一处圈点开始。", size: 13)
    private let help = AIConversationIntroText(
        "在 PDF 预览中右键选择 AI 圈点，然后选择需要讨论的位置；也可在 AI 回答中右键批注所选内容。", size: 13)
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.EmptyConversation")
        prompt.setAccessibilityIdentifier("TeXeed.AI.EmptyPrompt")
        addSubview(prompt)
        for (index, label) in [title, caption, help].enumerated() {
            label.setAccessibilityIdentifier("TeXeed.AI.EmptyPrompt." + ["Title", "Caption", "Help"][index])
            prompt.addSubview(label)
        }
    }

    required init?(coder: NSCoder) { nil }

    func fit(width: CGFloat, palette: Palette) {
        let available = max(1, width - 36)
        let titleSize = title.configure(width: available, color: palette.ink, wraps: false)
        let captionSize = caption.configure(width: available, color: palette.muted, wraps: false)
        let helpSize = help.configure(width: min(360, available), color: palette.muted, wraps: true)
        let captionTop = titleSize.height + 12
        let helpTop = captionTop + captionSize.height + 12
        let promptHeight = helpTop + helpSize.height
        let group = NSRect(x: 24, y: 45, width: available, height: promptHeight)
        let full = NSRect(x: 0, y: 0, width: width, height: group.maxY + 35)
        if frame != full { frame = full }
        if prompt.frame != group { prompt.frame = group }
        title.frame = NSRect(x: (available - titleSize.width) / 2, y: 0, width: titleSize.width, height: titleSize.height)
        caption.frame = NSRect(x: (available - captionSize.width) / 2, y: captionTop, width: captionSize.width, height: captionSize.height)
        help.frame = NSRect(x: (available - helpSize.width) / 2, y: helpTop, width: helpSize.width, height: helpSize.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor final class AIConversationOriginHeader: NSView {
    static let height: CGFloat = 22.9
    static let top: CGFloat = 12
    static let contentTop = top + height + 10
    private let caption = AIConversationIntroText("追问出处", size: 13)
    private let back = AIBranchNavigationButton("返回原文", fire: {})
    override var isFlipped: Bool { true }

    init(onReturn: @escaping () -> Void) {
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.DraftOrigin.Header")
        back.setAccessibilityIdentifier("TeXeed.AI.DraftOrigin.Return")
        caption.setAccessibilityIdentifier("TeXeed.AI.DraftOrigin.Caption")
        back.fire = onReturn
        back.horizontalInkOffset = 0
        back.attributedLabel = { AIConversationIntroText.label("返回原文", size: 13, color: $0) }
        addSubview(back)
        addSubview(caption)
    }
    required init?(coder: NSCoder) { nil }

    func fit(width: CGFloat, palette: Palette) {
        let available = max(1, width - 36)
        frame = NSRect(x: 24, y: Self.top, width: available, height: Self.height)
        let captionSize = caption.configure(width: min(available, 52), color: palette.muted, wraps: false)
        let buttonWidth = min(66, max(1, available - captionSize.width - 3))
        back.frame = NSRect(x: available - buttonWidth - 3, y: 0, width: buttonWidth, height: Self.height)
        caption.frame = NSRect(x: 0, y: (Self.height - captionSize.height) / 2,
                               width: captionSize.width, height: captionSize.height)
        back.apply(palette)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        return target === back ? target : nil
    }
}

@MainActor final class AIConversationIntroText: NSView {
    private let value: String
    private let fontSize: CGFloat
    private let emphasizedChinese: Bool
    private var lines: [CTLine] = []
    private var color: NSColor?
    private var width: CGFloat?
    private var wraps = false
    private var measured = NSSize.zero
    var lineHeight: CGFloat { fontSize * 1.3 }
    override var isFlipped: Bool { true }

    init(_ value: String, size: CGFloat, emphasizedChinese: Bool = false) {
        self.value = value
        fontSize = size
        self.emphasizedChinese = emphasizedChinese
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(value)
    }

    required init?(coder: NSCoder) { nil }

    static func label(_ text: String, size: CGFloat, color: NSColor, emphasizedChinese: Bool = false) -> NSAttributedString {
        let base = NSFont(descriptor: AIReadingTypography.body.fontDescriptor, size: size) ?? .systemFont(ofSize: size)
        let han = NSFont(name: emphasizedChinese ? "HiraginoSansGB-W6" : "HiraginoSansGB-W3", size: size) ?? base
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: base, .foregroundColor: color])
        var offset = 0
        for char in text {
            let length = String(char).utf16.count
            if char.unicodeScalars.contains(where: {
                (0x2E80...0xA4CF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) ||
                    (0x20000...0x323AF).contains($0.value)
            }) {
                attributed.addAttribute(.font, value: han, range: NSRange(location: offset, length: length))
            }
            offset += length
        }
        if emphasizedChinese, text == "AI 对话" {
            // WPF BoldSimulation adds .02 em to the two Latin advances.
            attributed.addAttribute(.kern, value: size * 0.02, range: NSRange(location: 0, length: 2))
        }
        return attributed
    }

    func configure(width: CGFloat, color: NSColor, wraps: Bool) -> NSSize {
        if self.width == width && self.color == color && self.wraps == wraps { return measured }
        self.width = width
        self.color = color
        self.wraps = wraps
        let text = Self.label(value, size: fontSize, color: color, emphasizedChinese: emphasizedChinese)
        if wraps {
            let typesetter = CTTypesetterCreateWithAttributedString(text)
            lines.removeAll(keepingCapacity: true)
            var index = 0
            while index < text.length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, index, Double(width)))
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: count))
                lines.append(line)
                index += count
            }
        } else {
            lines = [CTLineCreateWithAttributedString(text)]
        }
        let advance = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
        measured = NSSize(width: wraps ? width : min(width, advance), height: lineHeight * CGFloat(lines.count))
        needsDisplay = true
        return measured
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in lines.enumerated() {
            let baseline = fontSize * 1.025 + CGFloat(index) * lineHeight
            if emphasizedChinese, value == "AI 对话", let runs = CTLineGetGlyphRuns(line) as? [CTRun] {
                for run in runs {
                    let simulated = CTRunGetStringRange(run).location < 2
                    context.saveGState()
                    context.textPosition = CGPoint(x: simulated ? fontSize * 0.01 : 0, y: baseline)
                    if simulated {
                        context.setTextDrawingMode(.fillStroke)
                        context.setLineWidth(fontSize * 0.02)
                        context.setStrokeColor((color ?? .labelColor).cgColor)
                    }
                    CTRunDraw(run, context, CFRange(location: 0, length: 0))
                    context.restoreGState()
                }
            } else {
                context.textPosition = CGPoint(x: 0, y: baseline)
                CTLineDraw(line, context)
            }
        }
        context.restoreGState()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
