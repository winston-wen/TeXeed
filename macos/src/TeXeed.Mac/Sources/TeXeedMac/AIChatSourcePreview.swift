import AppKit
import CoreText

struct AIChatSourceReference {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^([\w./\\ -]+\.(?:tex|md))(?::(\d+)(?:[–—-]\d+)?)?$"#
    )

    let label: String
    let relativePath: String
    let line: Int?

    init?(_ label: String) {
        let text = label as NSString
        guard let match = Self.pattern.firstMatch(in: label, options: [.anchored],
                                                range: NSRange(location: 0, length: text.length)),
              match.range.length == text.length else { return nil }
        self.label = label
        relativePath = text.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\", with: "/")
        let lineRange = match.range(at: 2)
        line = lineRange.location == NSNotFound ? nil : Int32(text.substring(with: lineRange)).map(Int.init)
    }

    func matches(_ file: ProjectFile) -> Bool {
        guard file.isEditable else { return false }
        let path = file.relativePath.replacingOccurrences(of: "\\", with: "/")
        return path == relativePath || String(path.split(separator: "/").last ?? "") == relativePath
    }
}

@MainActor
final class AIChatSourcePreview: TeXeedWindow {
    private let source: AIChatSourceSurface
    private let sourceLine: Int?

    init(reference: AIChatSourceReference, file: ProjectFile, text: String, dark: Bool) {
        let palette = Palette(dark: dark)
        source = AIChatSourceSurface(text: text, palette: palette)
        sourceLine = reference.line
        super.init(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "当前项目源码 · " + reference.label
        setAccessibilityIdentifier("TeXeed.AI.ChatSource.Window")
        isReleasedWhenClosed = false
        minSize = NSSize(width: 131, height: 76)
        collectionBehavior.insert(.fullScreenAuxiliary)
        collectionBehavior.insert(.fullScreenNone)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        let frame = AIToolWindowFrame(client: source, title: title, fractionalClientHeight: true)
        contentView = frame
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        backgroundColor = palette.editor
        enableCaptionMenu(maximized: false, captionHeight: AIToolWindowFrame.captionHeight,
                          maximizedFrame: { screen in screen.visibleFrame.insetBy(dx: -AIToolWindowFrame.rim, dy: 0) }) {
            [weak frame] maximized in frame?.setMaximized(maximized)
        }
        onKeyDown = { [weak self] event in
            guard let self, event.keyCode == 48,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
            source.focusText()
            return true
        }
    }

    func revealSource() {
        contentView?.layoutSubtreeIfNeeded()
        source.select(sourceLine)
        _ = makeFirstResponder(self)
    }

    /// WPF's manual startup lets the system place and stagger these modeless windows.
    func open(over owner: NSWindow, cascadeTopLeft: NSPoint?) -> NSPoint {
        let work = owner.screen?.visibleFrame
        if let point = cascadeTopLeft, let work, point.x >= work.minX, point.x + frame.width <= work.maxX,
           point.y <= work.maxY, point.y - frame.height >= work.minY {
            setFrameTopLeftPoint(point)
        } else {
            if let work { setFrameTopLeftPoint(NSPoint(x: work.minX, y: work.maxY)) }
            _ = self.cascadeTopLeft(from: .zero)
        }
        owner.addChildWindow(self, ordered: .above)
        _ = makeFirstResponder(self)
        makeKeyAndOrderFront(nil)
        revealSource()
        return NSPoint(x: frame.minX + 24.5, y: frame.maxY - 24.5)
    }

    override func close() {
        let owner = parent
        let restoresKey = isKeyWindow && NSApp.isActive
        let previousPreview = NSApp.orderedWindows.first {
            $0 !== self && $0 is AIChatSourcePreview && $0.parent === owner && $0.isVisible && !$0.isMiniaturized
        }
        if restoresKey, let owner, owner.isVisible { (previousPreview ?? owner).makeKey() }
        owner?.removeChildWindow(self)
        super.close()
    }
}

/// A read-only editor preview: source and line numbers share one scrolling canvas.
@MainActor
private final class AIChatSourceSurface: NSView {
    private let scroll = NSScrollView()
    private let canvas = Canvas()
    private let rail = AIStableScrollRail()
    private let source: NSString
    private let starts: [Int]
    private let text: NSTextView
    private let margin = Canvas()
    private let numbers: LineNumbers
    private let divider = GutterDivider()
    private let gutter: CGFloat
    private let paper: NSColor
    private var geometry: NSSize = .zero
    private var scrollY: CGFloat = 0
    private var estimatedRows: [Int] = []
    private var refiningExtent = false

    private var laysOutEntireSource: Bool { source.length < 32_000 && starts.count < 450 }

    init(text string: String, palette: Palette) {
        source = string as NSString
        starts = EditorLineIndex.starts(in: source)
        let font = AIComposerTypography.sarasaFont(dark: false, pointSize: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        paper = palette.editor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.ink]
        let digits = max(2, String(starts.count).count)
        let cell = ("0" as NSString).size(withAttributes: attributes).width
        gutter = 5 + cell * CGFloat(digits)
        let storage = NSTextStorage()
        let manager = LineLayout()
        let container = NSTextContainer(containerSize: NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        text = NSTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 1), textContainer: container)
        numbers = LineNumbers(font: font)
        super.init(frame: .zero)
        canvas.storage = storage
        setAccessibilityIdentifier("TeXeed.AI.ChatSource.Client")
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.tabStops = []
        paragraph.defaultTabInterval = cell * 4
        paragraph.minimumLineHeight = LineLayout.lineHeight
        paragraph.maximumLineHeight = LineLayout.lineHeight
        storage.setAttributedString(NSAttributedString(string: string, attributes: attributes.merging([
            .paragraphStyle: paragraph
        ]) { _, new in new }))
        text.setAccessibilityIdentifier("TeXeed.AI.ChatSource.Text")
        text.setAccessibilityLabel("只读项目源码")
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = false
        text.textContainerInset = .zero
        text.typingAttributes = attributes
        text.selectedTextAttributes = [.backgroundColor: LineLayout.selectionPaper, .foregroundColor: palette.practiceSelectionInk]
        margin.setAccessibilityIdentifier("TeXeed.AI.ChatSource.Margin")
        numbers.setAccessibilityIdentifier("TeXeed.AI.ChatSource.LineNumbers")
        divider.setAccessibilityIdentifier("TeXeed.AI.ChatSource.GutterDivider")
        numbers.editor = text
        numbers.starts = starts
        scroll.setAccessibilityIdentifier("TeXeed.AI.ChatSource.Scroll")
        scroll.scrollerStyle = .legacy
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalLineScroll = LineLayout.lineHeight * 3
        rail.applyTheme(dark: palette.dark)
        rail.setAccessibilityIdentifier("TeXeed.AI.ChatSource.VerticalRail")
        rail.onDragTo = { [weak self] fraction in
            guard let self else { return }
            scroll(to: fraction * max(0, canvas.bounds.height - scroll.contentView.bounds.height))
        }
        rail.onPage = { [weak self] direction in
            guard let self else { return }
            scroll(to: scroll.contentView.bounds.minY + CGFloat(direction) * scroll.contentView.bounds.height)
        }
        canvas.setAccessibilityIdentifier("TeXeed.AI.ChatSource.Canvas")
        margin.addSubview(numbers)
        margin.addSubview(divider)
        canvas.addSubview(margin)
        canvas.addSubview(text)
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)
        addSubview(rail)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        paper.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    override func layout() {
        super.layout()
        guard bounds.size != geometry else { return }
        geometry = bounds.size
        let width = max(1, bounds.width - AIStableScrollRail.width)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        rail.frame = NSRect(x: width, y: 0, width: AIStableScrollRail.width, height: bounds.height)
        fit()
        syncRail()
    }

    private func fit() {
        guard let container = text.textContainer, let layout = text.layoutManager else { return }
        let viewport = scroll.contentView.bounds
        let width = max(1, viewport.width - gutter)
        if abs(container.containerSize.width - width) > 0.001 {
            container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        if laysOutEntireSource {
            layout.ensureLayout(for: container)
            setExtent(max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY))
        } else {
            let cells = max(1, Int(width / 7))
            var rows = 0
            estimatedRows = starts.indices.map { index in
                let next = index + 1 < starts.count ? starts[index + 1] : source.length
                let length = max(0, next - starts[index] - (index + 1 < starts.count ? 1 : 0))
                rows += max(1, (length + cells - 1) / cells)
                return rows
            }
            setExtent(CGFloat(rows) * LineLayout.lineHeight)
            refineExtent(through: viewport.maxY)
        }
        let settledY = scroll.contentView.bounds.minY
        margin.frame = NSRect(x: 0, y: settledY, width: gutter, height: viewport.height)
        numbers.frame = NSRect(x: 0, y: 0, width: gutter - 5, height: viewport.height)
        divider.frame = NSRect(x: gutter - 3, y: 0, width: 1, height: viewport.height)
        numbers.sourceScrollY = settledY
        numbers.needsDisplay = true
    }

    private func setExtent(_ requested: CGFloat) {
        let viewport = scroll.contentView.bounds
        let height = max(viewport.height, requested)
        let width = max(1, viewport.width - gutter)
        let textFrame = NSRect(x: gutter, y: 0, width: width, height: height)
        if text.frame != textFrame { text.frame = textFrame }
        let extent = NSSize(width: viewport.width, height: height)
        if canvas.frame.size != extent { canvas.frame.size = extent }
    }

    // TextKit lays out through the visible lines. The unvisited tail uses a
    // line-count estimate until scroll or explicit navigation measures it.
    private func refineExtent(through bottom: CGFloat) {
        guard !laysOutEntireSource, !refiningExtent, !estimatedRows.isEmpty,
              let container = text.textContainer, let layout = text.layoutManager else { return }
        refiningExtent = true
        defer { refiningExtent = false }
        layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: max(0, bottom - 6 * LineLayout.lineHeight),
            width: container.containerSize.width, height: 8 * LineLayout.lineHeight), in: container)
        let laid = layout.firstUnlaidGlyphIndex()
        guard laid > 0 else { return }
        let last = layout.lineFragmentRect(forGlyphAt: laid - 1, effectiveRange: nil, withoutAdditionalLayout: true)
        if layout.firstUnlaidCharacterIndex() >= source.length {
            setExtent(max(last.maxY, layout.extraLineFragmentRect.maxY))
            return
        }
        let lastCharacter = layout.characterIndexForGlyph(at: laid - 1)
        let line = EditorLineIndex.line(at: lastCharacter, starts: starts)
        let edge = line + 1 < starts.count ? starts[line + 1] - 1 : source.length
        let remainingCharacters = max(0, edge - lastCharacter - 1)
        let cells = max(1, Int(container.containerSize.width / 7))
        let remainderOfLine = (remainingCharacters + cells - 1) / cells
        let remainingRows = (estimatedRows.last ?? 0) - estimatedRows[line] + remainderOfLine
        setExtent(max(bottom, last.maxY + CGFloat(remainingRows) * LineLayout.lineHeight))
    }

    @objc private func scrolled(_ notice: Notification) {
        let next = scroll.contentView.bounds.minY
        guard next != scrollY else { syncRail(); return }
        scrollY = next
        refineExtent(through: scroll.contentView.bounds.maxY)
        let settled = scroll.contentView.bounds.minY
        scrollY = settled
        margin.frame.origin.y = settled
        numbers.sourceScrollY = settled
        numbers.needsDisplay = true
        syncRail()
        rail.noteMovement()
    }

    private func syncRail() {
        let height = scroll.contentView.bounds.height
        rail.isEnabled = canvas.bounds.height > height + 0.001
        rail.knobProportion = min(1, height / max(1, canvas.bounds.height))
        rail.doubleValue = max(0, min(1, scroll.contentView.bounds.minY / max(1, canvas.bounds.height - height)))
    }

    private func scroll(to y: CGFloat) {
        let clip = scroll.contentView
        let constrained = clip.constrainBoundsRect(NSRect(x: 0, y: y, width: clip.bounds.width, height: clip.bounds.height))
        clip.scroll(to: constrained.origin)
        scroll.reflectScrolledClipView(clip)
    }

    func select(_ line: Int?) {
        guard let line else {
            text.setSelectedRange(NSRange(location: 0, length: 0))
            scroll(to: 0)
            return
        }
        let index = min(max(1, line), starts.count) - 1
        let start = starts[index]
        var end = start
        if start < source.length { source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0)) }
        let range = NSRange(location: start, length: end - start)
        text.setSelectedRange(range)
        if let layout = text.layoutManager {
            // Reveal the logical line's starting fragment, not the end of a wrapped selection.
            let row: NSRect
            if start < source.length {
                layout.ensureLayout(forCharacterRange: NSRange(location: start, length: 1))
                let glyph = layout.glyphIndexForCharacter(at: start)
                row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else {
                if start > 0 { layout.ensureLayout(forCharacterRange: NSRange(location: start - 1, length: 1)) }
                row = layout.extraLineFragmentRect
            }
            refineExtent(through: row.maxY)
            let viewport = scroll.contentView.bounds
            if row.minY < viewport.minY { scroll(to: row.minY) }
            else if row.maxY > viewport.maxY { scroll(to: row.maxY - viewport.height) }
        }
    }

    func focusText() { _ = text.window?.makeFirstResponder(text) }

    @MainActor private final class LineLayout: NSLayoutManager, @preconcurrency NSLayoutManagerDelegate {
        static let lineHeight: CGFloat = 17.5
        static let baseline: CGFloat = 13.5
        static let selectionPaper = NSColor(srgbRed: 13/255, green: 95/255, blue: 162/255, alpha: 1)

        override init() {
            super.init()
            delegate = self
        }
        required init?(coder: NSCoder) { nil }

        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
            offset.pointee = Self.baseline
            fragment.pointee.size.height = Self.lineHeight
            used.pointee.size.height = Self.lineHeight
            return true
        }

        override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                              forCharacterRange range: NSRange, color: NSColor) {
            let fill = color == .unemphasizedSelectedContentBackgroundColor ? Self.selectionPaper : color
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: range, color: fill)
        }
    }

    private final class Canvas: NSView {
        // NSTextView does not retain a manually assembled text storage.
        var storage: NSTextStorage?
        override var isFlipped: Bool { true }
    }

    private final class LineNumbers: NSView {
        weak var editor: NSTextView?
        var starts: [Int] = []
        var sourceScrollY: CGFloat = 0
        let attributes: [NSAttributedString.Key: Any]

        init(font: NSFont) {
            attributes = [.font: font, .foregroundColor: NSColor(srgbRed: 128/255, green: 128/255, blue: 128/255, alpha: 1)]
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let editor, let layout = editor.layoutManager, let container = editor.textContainer,
                  let context = NSGraphicsContext.current?.cgContext, !starts.isEmpty else { return }
            let scan = NSRect(x: 0, y: dirtyRect.minY + sourceScrollY, width: editor.bounds.width, height: dirtyRect.height)
            let glyphs = layout.glyphRange(forBoundingRect: scan, in: container)
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            defer { context.restoreGState() }
            layout.enumerateLineFragments(forGlyphRange: glyphs) { [self] rect, _, _, range, _ in
                let offset = layout.characterIndexForGlyph(at: range.location)
                let index = EditorLineIndex.line(at: offset, starts: starts)
                guard starts[index] == offset else { return }
                self.drawNumber(index + 1, baseline: rect.minY + layout.location(forGlyphAt: range.location).y, in: context)
            }
            if let last = starts.last, last == (editor.string as NSString).length, layout.extraLineFragmentRect.height > 0,
               layout.extraLineFragmentRect.intersects(scan) {
                drawNumber(starts.count, baseline: layout.extraLineFragmentRect.minY + LineLayout.baseline, in: context)
            }
        }

        private func drawNumber(_ number: Int, baseline: CGFloat, in context: CGContext) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: attributes))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = NSPoint(x: bounds.maxX - width, y: baseline - sourceScrollY)
            CTLineDraw(line, context)
        }
    }

    private final class GutterDivider: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            let rule = NSBezierPath()
            rule.move(to: NSPoint(x: bounds.midX, y: 0))
            rule.line(to: NSPoint(x: bounds.midX, y: bounds.maxY))
            rule.lineWidth = 0.5
            rule.setLineDash([1, 2], count: 2, phase: 0)
            NSColor(srgbRed: 128/255, green: 128/255, blue: 128/255, alpha: 1).setStroke()
            rule.stroke()
        }
    }
}
