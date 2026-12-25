import AppKit
import CoreText

@MainActor final class AIComposerNotice: NSView {
    static let leftInset: CGFloat = 26
    static let rightInset: CGFloat = 22
    // The shared status row uses the WPF 11 DIP system face and a 44 DIP text clip.
    private static let lineHeight: CGFloat = 14.63
    private static let firstBaseline: CGFloat = 11.85
    private static let heightLimit: CGFloat = 44
    private var width: CGFloat = 0
    private var lines: [CTLine] = []
    private var textHeight: CGFloat = 0
    private(set) var text = ""
    var ink = Palette(dark: true).chatMuted {
        didSet { if oldValue != ink { reflow() } }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: textHeight) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("TeXeed.AI.ComposerNoticeText")
    }

    required init?(coder: NSCoder) { nil }

    func display(_ message: String, panelWidth: CGFloat) {
        text = message
        setAccessibilityValue(message)
        toolTip = message.isEmpty ? nil : message
        width = Self.textWidth(panelWidth: panelWidth)
        reflow()
    }

    func resize(panelWidth: CGFloat) {
        let next = Self.textWidth(panelWidth: panelWidth)
        guard width != next else { return }
        width = next
        if !text.isEmpty { reflow() }
    }

    private static func textWidth(panelWidth: CGFloat) -> CGFloat {
        max(1, panelWidth - leftInset - rightInset)
    }

    private func reflow() {
        lines.removeAll(keepingCapacity: true)
        var height: CGFloat = 0
        if !text.isEmpty {
            let value = AIBranchNavigationTypography.label(text, size: 11, ink: ink)
            let typesetter = CTTypesetterCreateWithAttributedString(value)
            let visibleLines = Int(Self.heightLimit / Self.lineHeight)
            var start = 0
            while start < value.length && lines.count < visibleLines {
                let length = CTTypesetterSuggestLineBreak(typesetter, start, width)
                let count = length > 0 ? length : (value.string as NSString).rangeOfComposedCharacterSequence(at: start).length
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
                start += count
            }
            height = start < value.length ? Self.heightLimit : CGFloat(lines.count) * Self.lineHeight
        }
        if height != textHeight {
            textHeight = height
            invalidateIntrinsicContentSize()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 0, y: Self.firstBaseline + CGFloat(index) * Self.lineHeight)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}
