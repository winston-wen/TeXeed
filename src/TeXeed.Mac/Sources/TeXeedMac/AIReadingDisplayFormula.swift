import AppKit

final class AIReadingDisplayFormulaAttachment: NSTextAttachment {
    static let scrollBarHeight: CGFloat = 12
    static let verticalPadding: CGFloat = 6
    fileprivate let paddedImage: NSImage
    var paddedHeight: CGFloat { bounds.height + 2 * Self.verticalPadding }
    var railHeight: CGFloat { row.horizontalRailHeight ?? Self.scrollBarHeight }
    var horizontalOffset: CGFloat = 0
    var positionKey: AIFormulaGroup.DisplayRow.PositionKey? { row.positionKey }
    private let row: AIFormulaGroup.DisplayRow
    private static let blank = NSImage(size: NSSize(width: 1, height: 1))

    init(image: NSImage, bounds: NSRect, row: AIFormulaGroup.DisplayRow) {
        self.row = row
        paddedImage = image
        super.init(data: nil, ofType: nil)
        paddedImage.cacheMode = .never
        self.image = paddedImage
        self.bounds = bounds
    }

    required init?(coder: NSCoder) { nil }

    func overflows(_ width: CGFloat) -> Bool { width + 0.5 < bounds.width }

    // WPF's 13-point Times New Roman label sits in a centered 14.95-point
    // line box. TextKit otherwise aligns it to the TeX box's own baseline.
    func captionOffset(leading: CGFloat, right: CGFloat) -> CGFloat {
        let height = paddedHeight + (overflows(availableWidth(leading: leading, right: right)) ? railHeight : 0)
        let labelBaseline = (height - 14.95) / 2 + 11.86
        return Self.verticalPadding + bounds.height + bounds.minY - labelBaseline
    }

    private func availableWidth(leading: CGFloat, right: CGFloat) -> CGFloat {
        let separator = row.numberWidth.map { $0 + 12 } ?? 0
        return max(1, right - leading - separator)
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        let padded = NSRect(x: bounds.minX, y: bounds.minY - Self.verticalPadding,
                            width: bounds.width, height: paddedHeight)
        guard let storage = textContainer?.layoutManager?.textStorage, characterIndex < storage.length,
              let paragraph = storage.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle
        else { return padded }
        let inset = max(paragraph.headIndent, paragraph.firstLineHeadIndent)
        let rightTab = paragraph.tabStops.first { $0.alignment == .right }?.location
        let edge = row.numberWidth == nil ? line.maxX : min(line.maxX, rightTab ?? line.maxX)
        let width = availableWidth(leading: inset, right: edge)
        guard overflows(width) else { return padded }
        return NSRect(x: padded.minX, y: padded.minY - railHeight,
                      width: width, height: padded.height + railHeight)
    }

    override func image(forBounds imageBounds: NSRect, textContainer: NSTextContainer?, characterIndex: Int) -> NSImage? {
        // The ordinary TextKit glyph remains the selection and source while its visible ink scrolls independently.
        overflows(imageBounds.width) ? Self.blank : paddedImage
    }
}

@MainActor final class AIReadingFormulaScrollView: NSScrollView {
    let formula: AIReadingDisplayFormulaAttachment
    var characterOffset = 0
    private var wheel = AIReadingWheelRouting()
    private lazy var readingRail = AIReadingScrollbar(axis: .horizontal, owner: self)
    private let selectionSurface = SelectionSurface(frame: .zero)
    var onHorizontalPosition: ((CGFloat) -> Void)?
    var isAnswerMarking: (() -> Bool)? {
        didSet { readingRail.isAnswerMarking = isAnswerMarking }
    }

    init(_ formula: AIReadingDisplayFormulaAttachment) {
        self.formula = formula
        super.init(frame: .zero)
        drawsBackground = true
        borderType = .noBorder
        scrollerStyle = .legacy
        hasHorizontalScroller = true
        horizontalScroller = readingRail
        horizontalScroller?.controlSize = .small
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        let ink = NSImageView(frame: NSRect(x: 0, y: 0, width: formula.bounds.width, height: formula.paddedHeight))
        ink.image = formula.paddedImage
        ink.imageScaling = .scaleNone
        documentView = ink
        selectionSurface.isHidden = true
        addSubview(selectionSurface, positioned: .above, relativeTo: nil)
        setAccessibilityIdentifier("TeXeed.AIReadingDisplayFormula")
    }

    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        guard let rail = horizontalScroller else { return }
        let height = formula.railHeight
        let visible = max(0, bounds.height - height)
        contentView.frame = NSRect(x: 0, y: isFlipped ? 0 : height, width: bounds.width, height: visible)
        rail.frame = NSRect(x: 0, y: isFlipped ? visible : 0, width: bounds.width, height: height)
        selectionSurface.frame = bounds
    }

    func applyTheme(_ palette: Palette) {
        backgroundColor = palette.editor
        readingRail.applyTheme(dark: palette.dark)
    }

    func showSelection(_ tint: NSColor?) {
        guard let tint else {
            selectionSurface.isHidden = true
            return
        }
        if selectionSurface.tint != tint {
            selectionSurface.tint = tint
            selectionSurface.needsDisplay = true
        }
        selectionSurface.isHidden = false
    }

    // The text view paints the rest of the row. This tint sits above the
    // projected artwork and the rail, which are AppKit child views.
    private final class SelectionSurface: NSView {
        var tint = NSColor.clear

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            tint.setFill()
            bounds.fill()
        }
    }

    func refreshReadingPointer() { readingRail.refreshPointer() }

    func place(in rect: NSRect) {
        guard frame != rect else { return }
        let offset = formula.horizontalOffset
        frame = rect
        scrollHorizontally(to: offset)
    }

    private func scrollHorizontally(to x: CGFloat) {
        let offset = min(max(0, x), max(0, formula.bounds.width - contentSize.width))
        contentView.scroll(to: NSPoint(x: offset, y: 0))
        reflectScrolledClipView(contentView)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView, frame.width > 0 {
            let origin = clipView.bounds.origin
            readingRail.reflectOrigin(origin)
            if formula.horizontalOffset != origin.x {
                formula.horizontalOffset = origin.x
                onHorizontalPosition?(origin.x)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        // The underlying text view owns drag selection, formula actions and annotation gestures.
        return view === horizontalScroller ? view : nil
    }

    func scrollFormula(with event: NSEvent) -> Bool {
        guard let distance = wheel.horizontalDistance(for: event) else { return false }
        if distance != 0 { scrollHorizontally(to: contentView.bounds.minX - distance) }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        if !scrollFormula(with: event) { superview?.enclosingScrollView?.scrollWheel(with: event) }
    }
}

struct AIReadingWheelRouting {
    private enum Axis { case horizontal, vertical }
    private var axis: Axis?

    // nil forwards the native event, including its stationary phases, to the transcript.
    mutating func horizontalDistance(for event: NSEvent) -> CGFloat? {
        let shift = event.modifierFlags.contains(.shift)
        let horizontal = shift && abs(event.scrollingDeltaX) < 0.01 ? event.scrollingDeltaY : event.scrollingDeltaX
        let vertical = shift ? 0 : event.scrollingDeltaY
        if event.phase == .began || event.phase == .mayBegin { axis = nil }
        let hasMovement = max(abs(horizontal), abs(vertical)) > 0.01
        if hasMovement { axis = abs(horizontal) >= abs(vertical) ? .horizontal : .vertical }
        defer { if event.momentumPhase == .ended { axis = nil } }
        guard axis != .vertical else { return nil }
        return hasMovement ? horizontal * (event.hasPreciseScrollingDeltas ? 1 : 48) : 0
    }
}
