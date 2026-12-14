import AppKit
import CoreText

/// AttachmentPathPanel reserves both separators before sharing space between the prefix and leaf.
@MainActor final class AIAttachmentPathLabel: NSView {
    // WPF text layout returns desired widths in 1/300 DIP units. Keep them until
    // after truncation, even when AppKit has snapped the control to a backing pixel.
    static let removeWidth: CGFloat = 6268.0 / 300
    static let removeMargin: CGFloat = 3

    private struct Part {
        let text: String
        let line: CTLine
        let width: CGFloat

        @MainActor init(_ text: String) {
            self.text = text
            // Truncated segments and the shared ellipsis must follow appearance changes without reshaping.
            let label = NSMutableAttributedString(attributedString:
                AIBranchNavigationTypography.label(text, size: 13, ink: .black, emojiRole: .itemLabel))
            let range = NSRange(location: 0, length: label.length)
            label.removeAttribute(.foregroundColor, range: range)
            label.addAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String),
                               value: true, range: range)
            line = CTLineCreateWithAttributedString(label)
            width = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) * 300) / 300
        }

        func offset(_ index: String.Index) -> CGFloat {
            CTLineGetOffsetForStringIndex(line, index.utf16Offset(in: text), nil)
        }
    }

    private static let empty = Part("")
    private static let dots = Part("…")
    private let prefix, middle, leaf, end: Part
    private var prefixLine: CTLine?
    private(set) var segmentWidths: [CGFloat] = []
    private(set) var displayedPath = ""
    let fullPath: String

    init(_ path: String, isDirectory: Bool) {
        fullPath = path
        let terminated = isDirectory && (path.hasSuffix("/") || path.hasSuffix("\\"))
        let stem = path.dropLast(terminated ? 1 : 0)
        end = terminated ? Part(String(path.suffix(1))) : Self.empty
        if let split = stem.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            prefix = Part(String(stem[..<split]))
            middle = Part(String(stem[split]))
            leaf = Part(String(stem[stem.index(after: split)...]))
        } else {
            prefix = isDirectory ? Self.empty : Part(path)
            middle = Self.empty
            leaf = isDirectory ? Part(String(stem)) : Self.empty
        }
        super.init(frame: .zero)
        toolTip = path
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(path)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: prefix.width + middle.width + leaf.width + end.width, height: 17.29)
    }

    override func layout() {
        super.layout()
        let available = superview.map { max(0, $0.bounds.width - frame.minX - Self.removeWidth - 2 * Self.removeMargin) } ?? bounds.width
        let terminal = min(available, end.width)
        let separator = min(available - terminal, middle.width)
        let space = max(0, available - terminal - separator)
        let overflow = prefix.width + leaf.width > space
        let tail = overflow ? min(leaf.width, space - min(prefix.width, 34, space)) : leaf.width
        let head = overflow ? min(prefix.width, space - tail) : prefix.width
        let widths = [head, separator, tail, terminal]
        guard widths != segmentWidths else { return }
        segmentWidths = widths
        var first = prefix.text, last = leaf.text
        prefixLine = prefix.line
        if prefix.width > head {
            let stop = prefix.text.indices.first { prefix.offset(prefix.text.index(after: $0)) + Self.dots.width > head } ?? prefix.text.endIndex
            first = head > 0 ? String(prefix.text[..<stop]) + "…" : ""
            prefixLine = Part(first).line
        }
        if leaf.width > tail + 0.1 {
            // The leaf is clipped geometrically. Include a partially visible character
            // in the diagnostic text when its centre is beyond the ellipsis.
            let start = leaf.text.indices.first {
                let centre = (leaf.offset($0) + leaf.offset(leaf.text.index(after: $0))) / 2
                return leaf.width - centre + Self.dots.width <= tail
            } ?? leaf.text.endIndex
            last = tail > 0 ? "…" + String(leaf.text[start...]) : ""
        }
        displayedPath = first + (separator > 0 ? middle.text : "") + last + (terminal > 0 ? end.text : "")
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let prefixLine else { return }
        let widths = segmentWidths
        context.saveGState()
        defer { context.restoreGState() }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        context.setFillColor(Palette(dark: dark).chatInk.cgColor)
        context.textMatrix = .identity
        let baseline = bounds.midY + 17.29 / 2 - 14.03
        func paint(_ line: CTLine, at x: CGFloat, from left: CGFloat, width: CGFloat) {
            guard width > 0 else { return }
            context.saveGState()
            context.clip(to: NSRect(x: left, y: 0, width: width, height: bounds.height))
            context.textPosition = NSPoint(x: x, y: baseline)
            CTLineDraw(line, context)
            context.restoreGState()
        }
        paint(prefixLine, at: 0, from: 0, width: widths[0])
        paint(middle.line, at: widths[0], from: widths[0], width: widths[1])
        let x = widths[0] + widths[1]
        let right = x + widths[2]
        // WPF clips the right-aligned leaf behind a separate left ellipsis.
        let mask = leaf.width > widths[2] + 0.1 ? min(Self.dots.width, widths[2]) : 0
        paint(leaf.line, at: right - leaf.width, from: x + mask, width: widths[2] - mask)
        paint(Self.dots.line, at: x, from: x, width: mask)
        paint(end.line, at: right, from: right, width: widths[3])
    }
}
