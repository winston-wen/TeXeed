import AppKit

extension NSAttributedString.Key {
    static let texeedAnswerColumnParagraph = Self("TeXeed.AIAnswerColumnParagraph")
}

/// The WPF FlowDocument's equal-width cells form one selectable span in the reader.
final class AIReadingColumns: NSTextTable {
    // MarkdownView meets 560 DIP when the answer lane (excluding both five-point
    // document insets and the 34-point outside margin) reaches 516 points.
    static let minimumLaneWidth = CGFloat(516)
    private static let edgeGutter = CGFloat(6)
    private static let border = CGFloat(1)
    private static let padding = CGFloat(10)
    private static let tableBottomMargin = CGFloat(12)
    private static let cellInset = edgeGutter + border + padding
    private var laneWidth: CGFloat
    private var leading: CGFloat
    private let parentCell: (table: AIReadingColumns, index: Int)?

    init(columns: Int, width: CGFloat, leading: CGFloat, parentCell: (AIReadingColumns, Int)? = nil) {
        self.leading = leading
        laneWidth = width / CGFloat(columns)
        self.parentCell = parentCell
        super.init()
        numberOfColumns = columns
        layoutAlgorithm = .fixedLayoutAlgorithm
        collapsesBorders = false
        updateWidth(width)
    }

    required init?(coder: NSCoder) { nil }

    func updateWidth(_ width: CGFloat) {
        var available = width
        if let parentCell {
            leading = parentCell.table.cellLeading(parentCell.index)
            available = parentCell.table.cellWidth
        }
        laneWidth = available / CGFloat(numberOfColumns)
        setValue(available, type: .absoluteValueType, for: .width)
    }

    private func cellLeading(_ index: Int) -> CGFloat { leading + CGFloat(index) * laneWidth + Self.cellInset }
    var cellWidth: CGFloat { max(1, laneWidth - 2 * Self.cellInset) }

    func cell(_ index: Int, borderColor: NSColor) -> NSTextTableBlock {
        let block = NSTextTableBlock(table: self, startingRow: 0, rowSpan: 1, startingColumn: index, columnSpan: 1)
        block.setWidth(Self.edgeGutter, type: .absoluteValueType, for: .margin)
        block.setWidth(Self.edgeGutter + Self.tableBottomMargin, type: .absoluteValueType, for: .margin, edge: .maxY)
        block.setWidth(Self.border, type: .absoluteValueType, for: .border)
        block.setWidth(Self.padding, type: .absoluteValueType, for: .padding)
        block.setBorderColor(borderColor)
        return block
    }

    override func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                       textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var result = super.rect(for: block, layoutAt: startingPoint, in: rect,
                                textContainer: textContainer, characterRange: characterRange)
        result.origin.x = cellLeading(block.startingColumn)
        result.size.width = cellWidth
        return result
    }

    override func boundsRect(for block: NSTextTableBlock, contentRect: NSRect, in rect: NSRect,
                             textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var result = super.boundsRect(for: block, contentRect: contentRect, in: rect,
                                      textContainer: textContainer, characterRange: characterRange)
        result.origin.x = leading + CGFloat(block.startingColumn) * laneWidth
        result.size.width = laneWidth
        return result
    }
}
