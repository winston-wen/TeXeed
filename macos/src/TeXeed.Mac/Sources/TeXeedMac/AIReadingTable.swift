import AppKit
import CoreText

extension NSAttributedString.Key {
    static let texeedEmbeddedTable = Self("TeXeed.EmbeddedTable")
    static let texeedTableBoundary = Self("TeXeed.TableBoundary")
    static let texeedTableControlSource = Self("TeXeed.TableControlSource")
    static let texeedTableFieldFeedback = Self("TeXeed.TableFieldFeedback")
    static let texeedTableFieldNaturalWidth = Self("TeXeed.TableFieldNaturalWidth")
    static let texeedTableFieldLayoutWidth = Self("TeXeed.TableFieldLayoutWidth")
    static let texeedInlineBranchDecoration = Self("TeXeed.InlineBranchDecoration")
    static let texeedAnswerTableCell = Self("TeXeed.AnswerTableCell")
}

/// The answer reader owns the column sizes. Keep their fractional boundaries
/// when asking TextKit to lay out the contents of each cell.
private final class AIAnswerTextTable: NSTextTable {
    private let edges: [CGFloat]

    init(widths: [CGFloat]) {
        var starts: [CGFloat] = [0]
        for width in widths { starts.append(starts.last! + width) }
        edges = starts
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    private func lane(_ block: NSTextTableBlock) -> (CGFloat, CGFloat)? {
        let start = block.startingColumn, end = start + block.columnSpan
        guard start >= 0, end < edges.count else { return nil }
        return (edges[start], edges[end] - edges[start])
    }

    override func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                       textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var result = super.rect(for: block, layoutAt: startingPoint, in: rect, textContainer: textContainer,
                                characterRange: characterRange)
        if let (x, width) = lane(block) {
            let leading = block.width(for: .padding, edge: .minX)
            let trailing = block.width(for: .padding, edge: .maxX)
            result.origin.x = x + leading
            result.size.width = max(1, width - leading - trailing)
        }
        return result
    }

    override func boundsRect(for block: NSTextTableBlock, contentRect: NSRect, in rect: NSRect,
                             textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var result = super.boundsRect(for: block, contentRect: contentRect, in: rect, textContainer: textContainer,
                                      characterRange: characterRange)
        if let (x, width) = lane(block) {
            result.origin.x = x
            result.size.width = width
        }
        return result
    }
}

@MainActor final class AIReadingTable: NSScrollView, NSLayoutManagerDelegate {
    struct FieldFeedback {
        let sourceOffset: Int
        var width: CGFloat
    }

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
    var markdownMinimums: [CGFloat] {
        get { columnWidths }
        set { columnWidths = newValue }
    }
    private var columnWidths: [CGFloat] = []
    private var formCellWidths: [Int: CGFloat] = [:]
    private var initialFeedbackWidths: [Int: CGFloat] = [:]
    private(set) var ordinaryRows = false
    private var palette = Palette(dark: true)
    private var wheel = AIReadingWheelRouting()
    private var requestedHorizontalOffset: CGFloat = 0
    private var reportedViewport: NSRect = .zero
    private weak var tabRevealTarget: NSView?
    private var tabRevealLink: CADisplayLink?
    private var tabRevealFallback: Task<Void, Never>?
    private var drewTabOrigin = false
    private(set) var isFocusingPracticeTabStop = false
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
        if self.originalSource != originalSource { initialFeedbackWidths.removeAll(keepingCapacity: true) }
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

    func needsViewportUpdate(_ width: CGFloat) -> Bool { abs(width - viewportWidth) >= 0.5 }

    func resize(to width: CGFloat) {
        guard abs(width - viewportWidth) >= 0.5, let storage = textView.textStorage else { return }
        viewportWidth = width
        if max(width, columnWidths.reduce(0, +)) == documentWidth {
            updateScrollGeometry()
            return
        }
        let selection = textView.selectedRange()
        applyTable(to: formCellWidths.isEmpty ? NSMutableAttributedString(attributedString: storage) : storage)
        textView.setSelectedRange(selection)
    }

    func refreshMetrics() {
        guard let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        measureColumns(in: storage)
        applyTable(to: formCellWidths.isEmpty ? NSMutableAttributedString(attributedString: storage) : storage)
        textView.setSelectedRange(selection)
    }

    func remapCells(using transform: (NSRange) -> NSRange) {
        for row in rows.indices {
            for column in rows[row].indices { rows[row][column].range = transform(rows[row][column].range) }
        }
    }

    private func measureColumns(in content: NSAttributedString) {
        let columns = rows.map(\.count).max() ?? 0
        formCellWidths.removeAll(keepingCapacity: true)
        if equalColumns {
            if columnWidths.count != columns { columnWidths = [CGFloat](repeating: 20, count: columns) }
            return
        }
        var hasPracticeFields = false
        var hasOtherAttachment = false
        content.enumerateAttributes(in: NSRange(location: 0, length: content.length)) { attributes, _, _ in
            if attributes[.texeedTableControlSource] != nil { hasPracticeFields = true }
            if let attachment = attributes[.attachment] as? NSTextAttachment,
               !(attachment.attachmentCell is AIReadingBranchLabel), attributes[.texeedFormulaGroup] == nil {
                hasOtherAttachment = true
            }
        }
        ordinaryRows = !draftOrigin && !hasPracticeFields && !hasOtherAttachment
        columnWidths = [CGFloat](repeating: 80, count: columns)
        for cells in rows {
            for (column, cell) in cells.enumerated() where NSMaxRange(cell.range) <= content.length {
                // TextKit rounds cell widths down to points before laying out the text.
                let measured: CGFloat
                var widestFormula: CGFloat = 0
                if draftOrigin {
                    // TextRange writes one space per embedded object. Its ink
                    // is laid out separately, but the space counts between runs.
                    let caption = (content.string as NSString).substring(with: cell.range)
                        .replacingOccurrences(of: "\u{fffc}", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let line = CTLineCreateWithAttributedString(AIConversationIntroText.label(caption, size: 18, color: .black))
                    measured = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                } else if hasPracticeFields {
                    let metrics = formCellWidth(in: cell.range, content: content)
                    measured = metrics.initialAdvance
                    widestFormula = metrics.widestFormula
                    formCellWidths[cell.range.location] = measured
                } else {
                    let metrics = naturalWidth(in: cell.range, content: content)
                    measured = ordinaryRows ? metrics.advance : ceil(metrics.advance)
                    widestFormula = metrics.widestFormula
                }
                // Prose and breakable formulas can wrap. A single TeX box still needs its full advance.
                columnWidths[column] = max(columnWidths[column], min(360, measured + 18), widestFormula + 18)
            }
        }
    }

    private func applyTable(to content: NSMutableAttributedString) {
        guard let manager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, !columnWidths.isEmpty else { return }
        let minimumWidth = columnWidths.reduce(0, +)
        documentWidth = max(viewportWidth, minimumWidth)
        let scale = documentWidth / minimumWidth
        let ordinary = ordinaryRows
        let formTable = !formCellWidths.isEmpty
        let keepsCellGeometry = ordinary || formTable
        let widths: [CGFloat]
        if equalColumns && minimumWidth < documentWidth {
            // Reserve each wide formula first, then split the rest evenly.
            var remaining = documentWidth
            var count = columnWidths.count
            var share = remaining / CGFloat(count)
            if columnWidths.contains(where: { $0 > share }) {
                for width in columnWidths.sorted(by: >) where width > share && count > 1 {
                    remaining -= width
                    count -= 1
                    share = remaining / CGFloat(count)
                }
            }
            widths = columnWidths.map { max(share, $0) }
        } else {
            widths = columnWidths.map { $0 * scale }
        }
        // WPF rounds each column to its 1/300 DIP text layout grid before
        // positioning the cells and deciding whether their text will fit.
        let layoutWidths = formTable ? widths.map { ($0 * 300).rounded(.toNearestOrEven) / 300 } : widths
        let table = keepsCellGeometry ? AIAnswerTextTable(widths: layoutWidths) : NSTextTable()
        table.numberOfColumns = columnWidths.count
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        if keepsCellGeometry, manager.delegate == nil { manager.delegate = self }
        let updatingStorage = content === storage
        if updatingStorage { storage.beginEditing() }
        table.collapsesBorders = !keepsCellGeometry
        table.setValue(documentWidth, type: .absoluteValueType, for: .width)

        for (row, cells) in rows.enumerated() {
            for (column, cell) in cells.enumerated() where cell.range.length > 0 && NSMaxRange(cell.range) <= content.length {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(6, type: .absoluteValueType, for: .padding)
                // TextKit drops paragraphSpacing at cell boundaries. Add
                // the paragraph's bottom margin inside the cell's border.
                if keepsCellGeometry {
                    block.setWidth(6 + AIReadingTypography.paragraphGap, type: .absoluteValueType, for: .padding, edge: .maxY)
                }
                block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(draftOrigin || formTable || ordinary ? palette.practiceGuide : palette.line)
                let usableWidth = layoutWidths[column] - 18
                block.setValue(usableWidth, type: .absoluteValueType, for: .width)
                stretchField(in: cell, to: widths[column] - 18, content: content)
                if row == 0 { block.backgroundColor = draftOrigin || formTable || ordinary ? palette.panel : palette.sidebar }
                let inherited = content.attribute(.paragraphStyle, at: cell.range.location, effectiveRange: nil)
                let style = (inherited as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                style.textBlocks = [block]
                if keepsCellGeometry {
                    style.minimumLineHeight = 25
                    content.addAttribute(.texeedAnswerTableCell, value: true, range: cell.range)
                } else if (textView as? AIReadingTextView)?.hasTableBranchLinks == true {
                    content.enumerateAttribute(.attachment, in: cell.range) { value, _, stop in
                        if (value as? NSTextAttachment)?.attachmentCell is AIReadingBranchLabel {
                            // The source table's inner MarkdownView uses a 25-point line.
                            style.minimumLineHeight = 25
                            stop.pointee = true
                        }
                    }
                }
                if formTable {
                    var hasControl = false
                    content.enumerateAttribute(.texeedInlinePracticeControl, in: cell.range) { value, _, stop in
                        if value != nil { hasControl = true; stop.pointee = true }
                    }
                    if hasControl {
                        style.minimumLineHeight = 0
                        content.addAttribute(.texeedInlinePracticeParagraph, value: true, range: cell.range)
                    }
                    if let natural = formCellWidths[cell.range.location], natural <= usableWidth + 0.000_001 {
                        // An exactly fitting WPF line can lose a fraction of
                        // a point in TextKit's cell width rounding.
                        style.lineBreakMode = .byClipping
                    } else {
                        style.lineBreakMode = .byWordWrapping
                    }
                }
                if ordinary { style.alignment = .left }
                else {
                    switch cell.alignment {
                    case "center": style.alignment = .center
                    case "right": style.alignment = .right
                    default: style.alignment = .left
                    }
                }
                content.addAttribute(.paragraphStyle, value: style, range: cell.range)
            }
        }

        container.containerSize = NSSize(width: documentWidth, height: CGFloat.greatestFiniteMagnitude)
        if updatingStorage { storage.endEditing() }
        else { storage.setAttributedString(content) }
        manager.ensureLayout(for: container)
        let finalLine = manager.extraLineFragmentRect
        // The final cell terminator creates an empty caret line outside the table.
        let bottom = finalLine.isEmpty ? manager.usedRect(for: container).maxY : finalLine.minY
        let height = max(1, formTable ? bottom : ceil(bottom))
        textView.setFrameSize(NSSize(width: documentWidth, height: height))
        updateScrollGeometry()
    }

    nonisolated func layoutManager(_ layout: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                                   lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                                   in textContainer: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard glyphs.length > 0, let storage = layout.textStorage else { return false }
        let start = layout.characterIndexForGlyph(at: glyphs.location)
        guard start < storage.length, storage.attribute(.texeedAnswerTableCell, at: start, effectiveRange: nil) != nil else {
            return false
        }
        if AIReadingParagraphGaps.layoutInlineLine(layout, storage: storage, start: start, glyphs: glyphs,
                                                     fragment: fragment, used: lineFragmentUsedRect, baseline: baselineOffset) { return true }
        guard abs(fragment.pointee.height - 25) < 0.01 else { return false }
        baselineOffset.pointee = 18.45
        // A continuation containing only TeX boxes keeps the boxes' own baseline.
        // The lines at either end of the span also carry the paragraph's text metrics.
        var groupRange = NSRange()
        if storage.attribute(.texeedFormulaGroup, at: start, longestEffectiveRange: &groupRange,
                             in: NSRange(location: 0, length: storage.length)) != nil, groupRange.location < start {
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            if NSMaxRange(characters) < NSMaxRange(groupRange) {
                var ascent: CGFloat = 0
                storage.enumerateAttribute(.attachment, in: characters) { value, _, _ in
                    if let box = value as? NSTextAttachment { ascent = max(ascent, box.bounds.maxY) }
                }
                if ascent > 0 { baselineOffset.pointee = ascent }
            }
        }
        return true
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

    private func naturalWidth(in range: NSRange, content: NSAttributedString) -> (advance: CGFloat, widestFormula: CGFloat) {
        let text = content.string as NSString
        var width: CGFloat = 0
        var maximum: CGFloat = 0
        var widestFormula: CGFloat = 0
        content.enumerateAttributes(in: range) { attributes, piece, _ in
            // WPF sizes source columns before inserting any inline branch buttons.
            if attributes[.texeedInlineBranchDecoration] != nil { return }
            let styles: [NSAttributedString.Key: Any] = [.font: attributes[.font] ?? NSFont.systemFont(ofSize: 18)]
            if let formula = attributes[.texeedFormulaGroup] as? AIFormulaGroup {
                if let attachment = attributes[.attachment] as? NSTextAttachment {
                    // WPF's cell text range measures one space for each embedded formula box.
                    width += (" " as NSString).size(withAttributes: styles).width
                    if formula.isResolved {
                        width += attachment.bounds.width
                        widestFormula = max(widestFormula, attachment.bounds.width)
                    }
                }
                return
            }
            if let attachment = attributes[.attachment] as? NSTextAttachment {
                width += attributes[.texeedTableFieldNaturalWidth] as? CGFloat ?? attachment.bounds.width
                return
            }
            let source = text.substring(with: piece)
            let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() {
                if index > 0 { maximum = max(maximum, width); width = 0 }
                width += (line as NSString).size(withAttributes: styles).width
            }
        }
        return (max(maximum, width), widestFormula)
    }

    private func formCellWidth(in range: NSRange, content: NSAttributedString)
        -> (advance: CGFloat, initialAdvance: CGFloat, widestFormula: CGFloat) {
        // WPF measures the cell's text with one space per embedded field,
        // then reserves room for the fields themselves. Do not measure the
        // stretched width on later grid changes.
        let caption = NSMutableAttributedString(attributedString: content.attributedSubstring(from: range))
        var decorations: [NSRange] = []
        caption.enumerateAttribute(.texeedInlineBranchDecoration, in: NSRange(location: 0, length: caption.length)) { value, range, _ in
            if value != nil { decorations.append(range) }
        }
        for range in decorations.reversed() { caption.deleteCharacters(in: range) }
        var embeddedWidth: CGFloat = 0
        var initialWidthAdjustment: CGFloat = 0
        var widestFormula: CGFloat = 0
        var hasFormula = false
        var replacements: [(NSRange, [NSAttributedString.Key: Any]?)] = []
        caption.enumerateAttributes(in: NSRange(location: 0, length: caption.length)) { attributes, piece, _ in
            guard let attachment = attributes[.attachment] as? NSTextAttachment else {
                if attributes[.texeedFormulaGroup] != nil { replacements.append((piece, nil)) }
                return
            }
            if let formula = attributes[.texeedFormulaGroup] as? AIFormulaGroup {
                hasFormula = true
                if formula.isResolved {
                    embeddedWidth += attachment.bounds.width
                    widestFormula = max(widestFormula, attachment.bounds.width)
                }
            } else {
                embeddedWidth += attributes[.texeedTableFieldNaturalWidth] as? CGFloat ?? attachment.bounds.width
                if let feedback = attributes[.texeedTableFieldFeedback] as? FieldFeedback {
                    // WPF establishes column widths when it creates the table. Later
                    // feedback shares the cell width without changing the columns.
                    let initial = initialFeedbackWidths[feedback.sourceOffset, default: feedback.width]
                    initialFeedbackWidths[feedback.sourceOffset] = initial
                    initialWidthAdjustment += initial - feedback.width
                }
            }
            var textAttributes = attributes
            textAttributes.removeValue(forKey: .attachment)
            replacements.append((piece, textAttributes))
        }
        for (piece, attributes) in replacements.reversed() {
            if let attributes {
                caption.replaceCharacters(in: piece, with: NSAttributedString(string: " ", attributes: attributes))
            } else {
                caption.deleteCharacters(in: piece)
            }
        }
        let text = caption.string as NSString
        let first: Int
        let last: NSRange
        if hasFormula {
            first = 0
            last = text.rangeOfCharacter(from: CharacterSet(charactersIn: "\r\n\t").inverted, options: .backwards)
        } else {
            let nonspace = CharacterSet.whitespacesAndNewlines.inverted
            first = text.rangeOfCharacter(from: nonspace).location
            last = text.rangeOfCharacter(from: nonspace, options: .backwards)
        }
        guard first != NSNotFound, last.location != NSNotFound else {
            return (embeddedWidth, embeddedWidth + initialWidthAdjustment, widestFormula)
        }
        let trimmed = caption.attributedSubstring(from: NSRange(location: first, length: NSMaxRange(last) - first))
        let line = CTLineCreateWithAttributedString(trimmed)
        let advance = embeddedWidth + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return (advance, advance + initialWidthAdjustment, widestFormula)
    }

    private func stretchField(in cell: Cell, to availableWidth: CGFloat, content: NSMutableAttributedString) {
        // A cell with just one text field has no surrounding inline prose.
        // Keep its natural measurement separate from the scaled attachment;
        // otherwise the next resize would use the stretched width as a minimum.
        let index = cell.range.location
        guard content.attribute(.texeedTableFieldNaturalWidth, at: index, effectiveRange: nil) != nil,
              let previous = content.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment else { return }
        let resolved = max(90, availableWidth)
        let range = NSRange(location: index, length: 1)
        content.addAttribute(.texeedTableFieldLayoutWidth, value: resolved, range: range)
        // TextKit floors a cell's line width; use that for the reservation,
        // not for the actual field frame and its editing aperture.
        let width = floor(resolved)
        guard previous.bounds.width != width else { return }
        let replacement = NSTextAttachment()
        replacement.image = previous.image
        replacement.bounds = NSRect(x: previous.bounds.minX, y: previous.bounds.minY, width: width, height: previous.bounds.height)
        content.addAttribute(.attachment, value: replacement, range: range)
    }

    func place(in frame: NSRect) {
        guard self.frame != frame else { return }
        self.frame = frame
        applyHorizontalOffset()
    }

    func scrollHorizontally(to offset: CGFloat) {
        cancelTabReveal()
        guard hasHorizontalScroller else { return }
        requestedHorizontalOffset = min(max(0, offset), horizontalLimit)
        applyHorizontalOffset()
    }

    func focusPracticeTabStop(_ target: NSView, in window: NSWindow) -> Bool {
        isFocusingPracticeTabStop = true
        let focused = window.makeFirstResponder(target)
        isFocusingPracticeTabStop = false
        if focused { revealPracticeTabStop(target) }
        return focused
    }

    private func revealPracticeTabStop(_ target: NSView) {
        scrollHorizontally(to: 0)
        guard tabRevealOffset(for: target) > 0 else { return }
        // WPF delivers focus first, paints the left edge of the table, then
        // reveals the focused control on the next pass.
        tabRevealTarget = target
        drewTabOrigin = false
        let link = displayLink(target: self, selector: #selector(advanceTabReveal(_:)))
        tabRevealLink = link
        link.add(to: .main, forMode: .common)
        // An occluded or off-screen view does not receive a display callback.
        tabRevealFallback = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            self?.finishTabReveal()
        }
    }

    private func tabRevealOffset(for target: NSView) -> CGFloat {
        let box = textView.convert(target.bounds, from: target)
        return max(0, min(box.minX, box.maxX - contentView.bounds.width))
    }

    @objc private func advanceTabReveal(_ link: CADisplayLink) {
        guard link === tabRevealLink else { return }
        if drewTabOrigin { finishTabReveal() }
        else { drewTabOrigin = true }
    }

    private func finishTabReveal() {
        let target = tabRevealTarget
        cancelTabReveal()
        guard let target, target.isDescendant(of: textView), let window, window.isKeyWindow,
              let responder = window.firstResponder,
              responder === target || responder === (target as? NSTextField)?.currentEditor() else { return }
        scrollHorizontally(to: tabRevealOffset(for: target))
    }

    private func cancelTabReveal() {
        tabRevealLink?.invalidate()
        tabRevealLink = nil
        tabRevealFallback?.cancel()
        tabRevealFallback = nil
        tabRevealTarget = nil
    }

    func prepareRailContextMenu(_ event: NSEvent) {
        guard let reader = textView as? AIReadingTextView,
              let workspace = reader.delegate as? AIWorkspaceView else { return }
        workspace.prepareTableRailContext(in: reader, event: event)
    }

    func presentRailContextMenu(_ event: NSEvent, pressedAt: NSPoint? = nil) {
        guard let rail = horizontalScroller, let reader = textView as? AIReadingTextView,
              let workspace = reader.delegate as? AIWorkspaceView else { return }
        let point = rail.convert(event.locationInWindow, from: nil)
        let thumb = rail.rect(for: .knob)
        let extent = rail.bounds.width - thumb.width
        guard rail.visibleRect.contains(point), extent > 0 else { return }
        reader.selectWholeAnswerTable()
        let offset = contentView.bounds.minX
        let page = contentView.bounds.width
        let click = pressedAt.map { rail.convert($0, from: nil).x } ?? point.x
        let here = (click - rail.bounds.minX - thumb.width / 2) * horizontalLimit / extent
        let menu = AIReadingCommandMenu(.tableRail)
        menu.autoenablesItems = false
        func add(_ title: String, offset: CGFloat) {
            let item = NSMenuItem(title: title, action: #selector(scrollFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = offset
            menu.addItem(item)
        }
        add("滚动至此", offset: here)
        menu.addItem(.separator())
        add("左边缘", offset: 0)
        add("右边缘", offset: horizontalLimit)
        menu.addItem(.separator())
        add("向左翻页", offset: offset - page)
        add("向右翻页", offset: offset + page)
        menu.addItem(.separator())
        add("向左滚动", offset: offset - 16)
        add("向右滚动", offset: offset + 16)
        _ = workspace.showReadingMenu(menu, at: point, in: rail, defersFocus: true)
    }

    @objc private func scrollFromMenu(_ sender: NSMenuItem) {
        if let offset = sender.representedObject as? CGFloat { scrollHorizontally(to: offset) }
    }

    private var horizontalLimit: CGFloat { max(0, documentWidth - viewportWidth) }

    @objc private func recordHorizontalScroll(_ notification: Notification) {
        cancelTabReveal()
        if hasHorizontalScroller { requestedHorizontalOffset = contentView.bounds.minX }
    }

    private func applyHorizontalOffset() {
        let local = NSPoint(x: min(requestedHorizontalOffset, horizontalLimit), y: 0)
        if contentView.bounds.origin != local {
            contentView.scroll(to: local)
            reflectScrolledClipView(contentView)
        }
    }

    func reveal(_ range: NSRange, alignSource: Bool = false) {
        guard hasHorizontalScroller, NSMaxRange(range) <= (textView.string as NSString).length,
              let manager = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let visible = contentView.bounds
        if alignSource, glyphs.length > 0 {
            let fragment = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let x = textView.textContainerOrigin.x + fragment.minX + manager.location(forGlyphAt: glyphs.location).x
            // The source pointer follows the WPF document's BookmarkPoint.
            if x < visible.minX || x > visible.maxX { scrollHorizontally(to: x - 20) }
            return
        }
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        if box.minX < visible.minX && box.maxX <= visible.maxX { scrollHorizontally(to: box.minX - 8) }
        else if box.maxX > visible.maxX && box.minX >= visible.minX {
            scrollHorizontally(to: min(box.minX, box.maxX - visible.width + 8))
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView, reportedViewport != clipView.bounds {
            if clipView.bounds.minX != 0 { cancelTabReveal() }
            (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
            reportedViewport = clipView.bounds
            onVisibleColumnsChanged?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        cancelTabReveal()
        if let distance = wheel.horizontalDistance(for: event) {
            if distance != 0 { scrollHorizontally(to: contentView.bounds.minX - distance) }
        } else {
            superview?.enclosingScrollView?.scrollWheel(with: event)
        }
    }
}
