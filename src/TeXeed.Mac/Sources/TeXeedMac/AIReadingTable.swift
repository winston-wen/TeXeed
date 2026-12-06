import AppKit
import CoreText

extension NSAttributedString.Key {
    static let texeedEmbeddedTable = Self("TeXeed.EmbeddedTable")
    static let texeedTableBoundary = Self("TeXeed.TableBoundary")
    static let texeedTableControlSource = Self("TeXeed.TableControlSource")
}

@MainActor final class AIReadingTable: NSScrollView {
    struct Cell {
        var range: NSRange
        let alignment: String?
    }

    let textView: NSTextView
    private let equalColumns: Bool
    private let draftOrigin: Bool
    private(set) var documentWidth: CGFloat = 0
    private(set) var originalSource = ""
    private(set) var preferredHeight: CGFloat = 0
    private var viewportWidth: CGFloat = 0
    private var rows: [[Cell]] = []
    private var columnWidths: [CGFloat] = []
    private var palette = Palette(dark: true)
    private var wheel = AIReadingWheelRouting()
    private var requestedHorizontalOffset: CGFloat = 0
    private var reportedViewport: NSRect = .zero
    private lazy var readingRail: AIReadingScrollbar = {
        let scroll = AIReadingScrollbar(axis: .horizontal, owner: self)
        scroll.applyTheme(dark: palette.dark)
        scroll.isAnswerMarking = { [weak self] in (self?.textView as? AIReadingTextView)?.annotationMarking == true }
        return scroll
    }()
    var onVisibleColumnsChanged: (() -> Void)?

    init(textView: NSTextView, equalColumns: Bool = false, draftOrigin: Bool = false) {
        self.textView = textView
        self.equalColumns = equalColumns
        self.draftOrigin = draftOrigin
        super.init(frame: .zero)
        drawsBackground = false
        scrollerStyle = .legacy
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        hasVerticalScroller = false
        autohidesScrollers = true
        borderType = .noBorder
        documentView = textView
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.autoresizingMask = []
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.heightTracksTextView = false
        setAccessibilityIdentifier("TeXeed.AIReadingTable")
        NotificationCenter.default.addObserver(self, selector: #selector(recordHorizontalScroll),
                                               name: NSScrollView.didLiveScrollNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    func install(content: NSAttributedString, rows: [[Cell]], originalSource: String,
                 viewportWidth: CGFloat, palette: Palette) {
        let selection = textView.selectedRange()
        self.rows = rows
        self.originalSource = originalSource
        self.viewportWidth = viewportWidth
        self.palette = palette
        (horizontalScroller as? AIReadingScrollbar)?.applyTheme(dark: palette.dark)
        measureColumns(in: content)
        applyTable(to: NSMutableAttributedString(attributedString: content))
        if selection.location <= content.length, NSMaxRange(selection) <= content.length {
            textView.setSelectedRange(selection)
        }
    }

    func resize(to width: CGFloat) {
        guard abs(width - viewportWidth) >= 0.5, let storage = textView.textStorage else { return }
        viewportWidth = width
        if max(width, columnWidths.reduce(0, +)) == documentWidth {
            updateScrollGeometry()
            return
        }
        let selection = textView.selectedRange()
        applyTable(to: NSMutableAttributedString(attributedString: storage))
        textView.setSelectedRange(selection)
    }

    func refreshMetrics() {
        guard let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        measureColumns(in: storage)
        applyTable(to: NSMutableAttributedString(attributedString: storage))
        textView.setSelectedRange(selection)
    }

    func remapCells(using transform: (NSRange) -> NSRange) {
        for row in rows.indices {
            for column in rows[row].indices { rows[row][column].range = transform(rows[row][column].range) }
        }
    }

    private func measureColumns(in content: NSAttributedString) {
        let columns = rows.map(\.count).max() ?? 0
        if equalColumns {
            columnWidths = [CGFloat](repeating: 20, count: columns)
            return
        }
        columnWidths = [CGFloat](repeating: 80, count: columns)
        for cells in rows {
            for (column, cell) in cells.enumerated() where NSMaxRange(cell.range) <= content.length {
                // TextKit rounds cell widths down to points before laying out the text.
                let measured: CGFloat
                if draftOrigin {
                    // TextRange writes one space per embedded object. Its ink
                    // is laid out separately, but the space counts between runs.
                    let caption = (content.string as NSString).substring(with: cell.range)
                        .replacingOccurrences(of: "\u{fffc}", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let line = CTLineCreateWithAttributedString(AIConversationIntroText.label(caption, size: 18, color: .black))
                    measured = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                } else {
                    measured = ceil(naturalWidth(in: cell.range, content: content))
                }
                columnWidths[column] = max(columnWidths[column], min(360, measured + 18))
            }
        }
    }

    private func applyTable(to content: NSMutableAttributedString) {
        guard let manager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, !columnWidths.isEmpty else { return }
        let minimumWidth = columnWidths.reduce(0, +)
        documentWidth = max(viewportWidth, minimumWidth)
        let scale = documentWidth / minimumWidth
        let table = NSTextTable()
        table.numberOfColumns = columnWidths.count
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.collapsesBorders = true
        table.setValue(documentWidth, type: .absoluteValueType, for: .width)

        for (row, cells) in rows.enumerated() {
            for (column, cell) in cells.enumerated() where cell.range.length > 0 && NSMaxRange(cell.range) <= content.length {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(6, type: .absoluteValueType, for: .padding)
                block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(draftOrigin ? palette.practiceGuide : palette.line)
                block.setValue(columnWidths[column] * scale - 18, type: .absoluteValueType, for: .width)
                if row == 0 { block.backgroundColor = draftOrigin ? palette.panel : palette.sidebar }
                let inherited = content.attribute(.paragraphStyle, at: cell.range.location, effectiveRange: nil)
                let style = (inherited as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                style.textBlocks = [block]
                switch cell.alignment {
                case "center": style.alignment = .center
                case "right": style.alignment = .right
                default: style.alignment = .left
                }
                content.addAttribute(.paragraphStyle, value: style, range: cell.range)
            }
        }

        container.containerSize = NSSize(width: documentWidth, height: CGFloat.greatestFiniteMagnitude)
        storage.setAttributedString(content)
        manager.ensureLayout(for: container)
        let finalLine = manager.extraLineFragmentRect
        // The final cell terminator creates an empty caret line outside the table.
        let bottom = finalLine.isEmpty ? manager.usedRect(for: container).maxY : finalLine.minY
        let height = max(1, ceil(bottom))
        textView.setFrameSize(NSSize(width: documentWidth, height: height))
        updateScrollGeometry()
    }

    private func updateScrollGeometry() {
        hasHorizontalScroller = documentWidth - viewportWidth >= 0.5
        if hasHorizontalScroller, horizontalScroller !== readingRail { horizontalScroller = readingRail }
        preferredHeight = textView.frame.height + (hasHorizontalScroller ? AIReadingScrollbar.horizontalHeight : 0)
        tile()
        applyHorizontalOffset()
    }

    override func tile() {
        super.tile()
        guard hasHorizontalScroller, let rail = horizontalScroller else { return }
        let height = max(0, bounds.height - AIReadingScrollbar.horizontalHeight)
        contentView.frame = NSRect(x: 0, y: isFlipped ? 0 : AIReadingScrollbar.horizontalHeight, width: bounds.width, height: height)
        rail.frame = NSRect(x: 0, y: isFlipped ? height : 0, width: bounds.width, height: AIReadingScrollbar.horizontalHeight)
    }

    func refreshReadingPointer() {
        if let scroll = horizontalScroller as? AIReadingScrollbar { scroll.refreshPointer() }
    }

    private func naturalWidth(in range: NSRange, content: NSAttributedString) -> CGFloat {
        let text = content.string as NSString
        var width: CGFloat = 0
        var maximum: CGFloat = 0
        content.enumerateAttributes(in: range) { attributes, piece, _ in
            if let attachment = attributes[.attachment] as? NSTextAttachment {
                width += attachment.bounds.width
                return
            }
            let source = text.substring(with: piece)
            let styles: [NSAttributedString.Key: Any] = [.font: attributes[.font] ?? NSFont.systemFont(ofSize: 18)]
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                if index > 0 { maximum = max(maximum, width); width = 0 }
                width += (line as NSString).size(withAttributes: styles).width
            }
        }
        return max(maximum, width)
    }

    func place(in frame: NSRect) {
        guard self.frame != frame else { return }
        self.frame = frame
        applyHorizontalOffset()
    }

    func scrollHorizontally(to offset: CGFloat) {
        guard hasHorizontalScroller else { return }
        requestedHorizontalOffset = min(max(0, offset), horizontalLimit)
        applyHorizontalOffset()
    }

    private var horizontalLimit: CGFloat { max(0, documentWidth - viewportWidth) }

    @objc private func recordHorizontalScroll(_ notification: Notification) {
        if hasHorizontalScroller { requestedHorizontalOffset = contentView.bounds.minX }
    }

    private func applyHorizontalOffset() {
        let local = NSPoint(x: min(requestedHorizontalOffset, horizontalLimit), y: 0)
        if contentView.bounds.origin != local {
            contentView.scroll(to: local)
            reflectScrolledClipView(contentView)
        }
    }

    func reveal(_ range: NSRange) {
        guard hasHorizontalScroller, NSMaxRange(range) <= (textView.string as NSString).length,
              let manager = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let visible = contentView.bounds
        if box.minX < visible.minX && box.maxX <= visible.maxX { scrollHorizontally(to: box.minX - 8) }
        else if box.maxX > visible.maxX && box.minX >= visible.minX {
            scrollHorizontally(to: min(box.minX, box.maxX - visible.width + 8))
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView, reportedViewport != clipView.bounds {
            (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
            reportedViewport = clipView.bounds
            onVisibleColumnsChanged?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if let distance = wheel.horizontalDistance(for: event) {
            if distance != 0 { scrollHorizontally(to: contentView.bounds.minX - distance) }
        } else {
            superview?.enclosingScrollView?.scrollWheel(with: event)
        }
    }
}
