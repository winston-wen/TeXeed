import AppKit

final class AIReadingDisplayFormulaAttachment: NSTextAttachment {
    static let scrollBarHeight: CGFloat = 12
    let formulaImage: NSImage
    var railHeight: CGFloat { row.horizontalRailHeight ?? Self.scrollBarHeight }
    var horizontalOffset: CGFloat = 0
    private let row: AIFormulaGroup.DisplayRow
    private static let blank = NSImage(size: NSSize(width: 1, height: 1))

    init(image: NSImage, bounds: NSRect, row: AIFormulaGroup.DisplayRow) {
        self.formulaImage = image
        self.row = row
        super.init(data: nil, ofType: nil)
        image.cacheMode = .never
        self.image = image
        self.bounds = bounds
    }

    required init?(coder: NSCoder) { nil }

    func overflows(_ width: CGFloat) -> Bool { width + 0.5 < bounds.width }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        guard let storage = textContainer?.layoutManager?.textStorage, characterIndex < storage.length,
              let paragraph = storage.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle
        else { return bounds }
        let inset = max(paragraph.headIndent, paragraph.firstLineHeadIndent)
        let rightTab = paragraph.tabStops.first { $0.alignment == .right }?.location
        let edge = row.numberWidth == nil ? line.maxX : min(line.maxX, rightTab ?? line.maxX)
        let separator = row.numberWidth.map { $0 + 12 } ?? 0
        let width = max(1, floor(edge - inset - separator - row.linkWidth))
        guard overflows(width) else { return bounds }
        return NSRect(x: bounds.minX, y: bounds.minY - railHeight,
                      width: width, height: bounds.height + railHeight)
    }

    override func image(forBounds imageBounds: NSRect, textContainer: NSTextContainer?, characterIndex: Int) -> NSImage? {
        // The ordinary TextKit glyph remains the selection and source while its visible ink scrolls independently.
        overflows(imageBounds.width) ? Self.blank : formulaImage
    }
}

@MainActor final class AIReadingFormulaScrollView: NSScrollView {
    let formula: AIReadingDisplayFormulaAttachment
    private var wheel = AIReadingWheelRouting()
    private lazy var readingRail = AIReadingScrollbar(axis: .horizontal, owner: self)
    var isAnswerMarking: (() -> Bool)? {
        didSet { readingRail.isAnswerMarking = isAnswerMarking }
    }

    init(_ formula: AIReadingDisplayFormulaAttachment) {
        self.formula = formula
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        scrollerStyle = .legacy
        hasHorizontalScroller = true
        horizontalScroller = readingRail
        horizontalScroller?.controlSize = .small
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        let ink = NSImageView(frame: NSRect(origin: .zero, size: formula.bounds.size))
        ink.image = formula.formulaImage
        ink.imageScaling = .scaleNone
        documentView = ink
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
    }

    func applyRailTheme(dark: Bool) { readingRail.applyTheme(dark: dark) }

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
            readingRail.reflectOrigin(clipView.bounds.origin)
            formula.horizontalOffset = clipView.bounds.minX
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
