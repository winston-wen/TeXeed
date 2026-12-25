import AppKit
import CoreText

/// A cross-conversation title wraps inside one inline control. TextKit can move it
/// to the next line as a unit without putting the trailing paragraph inside it.
final class AIReadingBranchLabel: NSTextAttachmentCell {
    struct Layout {
        let lines: [CTLine]
        let size: NSSize
    }

    private let styledLabel: NSAttributedString
    private let typesetter: CTTypesetter
    private var measuredWidth: CGFloat = -1
    private(set) var layout: Layout
    static let lineHeight: CGFloat = 23.4
    static let baseline: CGFloat = 18.45
    static let sideMargin: CGFloat = 3

    init(_ title: NSAttributedString) {
        styledLabel = title
        typesetter = CTTypesetterCreateWithAttributedString(title)
        layout = Layout(lines: [], size: .zero)
        super.init()
    }

    required init(coder: NSCoder) { fatalError("UI-only inline label") }

    @discardableResult
    func measure(available: CGFloat) -> Layout {
        let width = max(1, available)
        guard abs(measuredWidth - width) > 0.005 else { return layout }
        measuredWidth = width
        let chars = styledLabel.string as NSString
        var offset = 0
        var longest: CGFloat = 0
        var lines: [CTLine] = []
        while offset < styledLabel.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
            if count <= 0 { count = chars.rangeOfComposedCharacterSequence(at: offset).length }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
            offset += count
            let bounds = CTLineGetTypographicBounds(line, nil, nil, nil)
            let withoutTrailingSpace = bounds - CTLineGetTrailingWhitespaceWidth(line)
            // The title's final space belongs to the button. A space at a soft wrap does not.
            let advance = offset == styledLabel.length
                ? max(withoutTrailingSpace, min(width, bounds)) : withoutTrailingSpace
            longest = max(longest, advance)
            lines.append(line)
        }
        layout = Layout(lines: lines, size: NSSize(width: ceil(longest * 1000) / 1000,
                                                 height: max(1, CGFloat(lines.count)) * Self.lineHeight))
        return layout
    }

    override func cellSize() -> NSSize { NSSize(width: layout.size.width + 2 * Self.sideMargin, height: layout.size.height) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: Self.baseline - layout.size.height) }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment line: NSRect,
                            glyphPosition position: NSPoint, characterIndex index: Int) -> NSRect {
        let storage = textContainer.layoutManager?.textStorage
        let style = storage.flatMap { index < $0.length ?
            $0.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle : nil }
        let width: CGFloat
        if let block = style?.textBlocks.last {
            width = block.value(for: .width)
        } else {
            let inner = textContainer.containerSize.width - 2 * textContainer.lineFragmentPadding
            let left = max(style?.headIndent ?? 0, style?.firstLineHeadIndent ?? 0)
            let tail = style?.tailIndent ?? 0
            width = (tail > 0 ? min(tail, inner) : inner + tail) - left
        }
        measure(available: max(1, width - 2 * Self.sideMargin))
        return NSRect(origin: cellBaselineOffset(), size: cellSize())
    }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let flipped = controlView?.isFlipped ?? true
        context.translateBy(x: frame.minX + Self.sideMargin, y: flipped ? frame.minY : frame.maxY)
        if flipped { context.scaleBy(x: 1, y: -1) }
        context.textMatrix = .identity
        for (row, line) in layout.lines.enumerated() {
            context.textPosition = CGPoint(x: 0, y: -Self.baseline - CGFloat(row) * Self.lineHeight)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}
