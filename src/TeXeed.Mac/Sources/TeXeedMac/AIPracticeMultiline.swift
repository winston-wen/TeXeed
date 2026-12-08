import AppKit
import CoreText

@MainActor final class AIPracticeMultiline: NSView, @preconcurrency NSLayoutManagerDelegate {
    static let lineHeight: CGFloat = 25
    static let minimumHeight: CGFloat = 83
    private static let maximumRows = 8
    private static let horizontalInset: CGFloat = 4
    private static let fragmentInset: CGFloat = 2
    private static let sarasaBaseline: CGFloat = 19.3
    private static let sarasaEmptyBaseline: CGFloat = 18.62
    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        return style
    }()
    private static var baselines: [String: CGFloat] = [:]

    let editor = AIPracticeReadOnlyTextView(frame: .zero)
    var onResize: ((CGFloat) -> Void)?
    var unlockAnchorBounds: NSRect { scroll.convert(scroll.bounds, to: self) }

    private let scroll = AIPracticeFieldScrollView(horizontalInset: horizontalInset, verticalInset: 1)
    private let ruler = AIPracticeMultilineRuler(frame: .zero)
    private var gutter: NSLayoutConstraint!
    private var font: NSFont?
    private var theme: Bool?
    private var baseline: CGFloat = 0
    private var usesSarasa = false
    private var starts = [0]
    private var measuredWidth: CGFloat?
    private var measuredRows = 1
    private var areaHeight = minimumHeight
    private var measuring = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("TeXeed.AIPracticeMultiline")
        wantsLayer = true
        layer?.borderWidth = 1
        clipsToBounds = true
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.verticalScrollElasticity = .none
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainerInset = .zero
        editor.defaultParagraphStyle = Self.paragraph
        editor.layoutManager?.usesFontLeading = false
        editor.layoutManager?.delegate = self
        editor.textContainer?.lineFragmentPadding = Self.fragmentInset
        editor.textContainer?.widthTracksTextView = false
        scroll.documentView = editor
        ruler.setAccessibilityIdentifier("TeXeed.AIPracticeMultilineRuler")
        ruler.paintNumbers = { [weak self] in self?.visibleNumbers() ?? [] }
        for view in [ruler, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        gutter = ruler.widthAnchor.constraint(equalToConstant: 17)
        NSLayoutConstraint.activate([
            gutter,
            ruler.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.leadingAnchor.constraint(equalTo: ruler.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            ruler.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            ruler.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: ruler.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: ruler.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        applyTheme(Palette(dark: true))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if bounds.width > 0 { _ = height(forWidth: bounds.width) }
    }

    func applyTheme(_ palette: Palette) {
        guard theme != palette.dark else { return }
        theme = palette.dark
        appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        let selected = AIComposerTypography.sarasaFont(dark: palette.dark, pointSize: 18)
            ?? NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)
        font = selected
        usesSarasa = selected.fontName.hasPrefix("Sarasa-Mono-SC-")
        baseline = usesSarasa ? Self.sarasaEmptyBaseline : Self.baseline(for: selected)
        editor.font = selected
        editor.textColor = palette.practiceInk
        editor.insertionPointColor = palette.practiceInk
        editor.drawsBackground = false
        editor.typingAttributes = [.font: selected, .foregroundColor: palette.practiceInk, .paragraphStyle: Self.paragraph]
        ruler.font = selected
        ruler.ink = palette.practiceMuted
        ruler.guide = palette.practiceGuide
        scroll.applyTheme(dark: palette.dark)
        layer?.backgroundColor = palette.panel.cgColor
        layer?.borderColor = ruler.guide.cgColor
        textChanged()
    }

    func textChanged() {
        starts = EditorLineIndex.starts(in: editor.string as NSString)
        if let font {
            let label = String(starts.count) as NSString
            gutter.constant = ceil(label.size(withAttributes: [.font: font]).width) + 8
        }
        measuredWidth = nil
        if bounds.width > 0 { _ = height(forWidth: bounds.width) }
        ruler.needsDisplay = true
    }

    @discardableResult func height(forWidth outerWidth: CGFloat) -> CGFloat {
        guard !measuring, outerWidth > 0, measuredWidth != outerWidth,
              let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage else { return areaHeight }
        measuring = true
        defer { measuring = false }
        measuredWidth = outerWidth

        // Test the full text aperture first. Once nine rows are needed, reserving
        // scrollbar space cannot make the field fit into eight again.
        let width = max(Self.fragmentInset * 2 + 1, outerWidth - 2 - gutter.constant - Self.horizontalInset * 2)
        let prefix = NSRect(x: 0, y: 0, width: width, height: CGFloat(Self.maximumRows) * Self.lineHeight - 0.5)
        var rowCount = starts.count
        var overflow = rowCount > Self.maximumRows
        if !overflow && storage.length > 0 {
            if container.containerSize.width != width { container.containerSize.width = width }
            let found = layout.glyphRange(forBoundingRect: prefix, in: container)
            rowCount = 0
            var consumed = 0
            layout.enumerateLineFragments(forGlyphRange: found) { fragment, _, _, glyphs, _ in
                guard fragment.minY < prefix.maxY else { return }
                rowCount += 1
                consumed = NSMaxRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            }
            if starts.last == storage.length { rowCount += 1 }
            overflow = consumed < storage.length || rowCount > Self.maximumRows
        }
        measuredRows = overflow ? Self.maximumRows : max(1, rowCount)
        let wrapWidth = overflow ? max(Self.fragmentInset * 2 + 1, width - AIPracticeFieldScrollView.scrollerWidth) : width
        if container.containerSize.width != wrapWidth { container.containerSize.width = wrapWidth }
        scroll.setOverflow(overflow)
        let height = max(Self.minimumHeight, CGFloat(measuredRows) * Self.lineHeight + 4)
        if areaHeight != height {
            areaHeight = height
            onResize?(height)
        }
        ruler.needsDisplay = true
        return height
    }

    @objc private func viewportChanged() { ruler.needsDisplay = true }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard usesSarasa else { return false }
        // TextKit gives this 25-point Sarasa line a 21-point baseline.
        // Match the Windows practice field's inset for the same font and line height.
        offset.pointee = Self.sarasaBaseline
        return true
    }

    private func visibleNumbers() -> [(Int, CGFloat)] {
        guard let layout = editor.layoutManager, let storage = editor.textStorage, let container = editor.textContainer else { return [] }
        let origin = editor.textContainerOrigin
        let viewport = scroll.contentView.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        guard !viewport.isEmpty else { return [] }
        let lineStarts = starts
        var labels: [(Int, CGFloat)] = []
        func append(_ index: Int, y: CGFloat, offset: CGFloat) {
            guard y < viewport.maxY, y + Self.lineHeight > viewport.minY else { return }
            let point = ruler.convert(NSPoint(x: 0, y: origin.y + y + offset), from: editor)
            labels.append((index + 1, point.y))
        }
        let found = layout.glyphRange(forBoundingRect: viewport, in: container)
        layout.enumerateLineFragments(forGlyphRange: found) { fragment, _, _, glyphs, _ in
            let character = layout.characterIndexForGlyph(at: glyphs.location)
            let index = EditorLineIndex.line(at: character, starts: lineStarts)
            if lineStarts[index] == character {
                append(index, y: fragment.minY, offset: layout.location(forGlyphAt: glyphs.location).y)
            }
        }
        if starts.last == storage.length {
            let tail = storage.length == 0 ? 0 : layout.extraLineFragmentRect.minY
            if storage.length == 0 || layout.extraLineFragmentTextContainer === container {
                append(starts.count - 1, y: tail, offset: baseline)
            }
        }
        if measuredRows < 3 {
            for slot in measuredRows..<3 {
                append(starts.count + slot - measuredRows, y: CGFloat(slot) * Self.lineHeight, offset: baseline)
            }
        }
        return labels
    }

    private static func baseline(for font: NSFont) -> CGFloat {
        if let known = baselines[font.fontName] { return known }
        let storage = NSTextStorage(string: "1", attributes: [.font: font, .paragraphStyle: paragraph])
        let layout = NSLayoutManager()
        layout.usesFontLeading = false
        let container = NSTextContainer(containerSize: NSSize(width: 64, height: 25))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let offset = layout.location(forGlyphAt: 0).y
        baselines[font.fontName] = offset
        return offset
    }
}

@MainActor private final class AIPracticeFieldScrollView: NSScrollView {
    static let scrollerWidth = AIReadingScrollbar.verticalWidth
    private let horizontalInset: CGFloat
    private let verticalInset: CGFloat
    private var rail: AIReadingScrollbar?
    private var dark = true

    init(horizontalInset: CGFloat, verticalInset: CGFloat) {
        self.horizontalInset = horizontalInset
        self.verticalInset = verticalInset
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(dark: Bool) {
        self.dark = dark
        rail?.applyTheme(dark: dark)
    }

    func setOverflow(_ overflow: Bool) {
        guard hasVerticalScroller != overflow else { return }
        if overflow && rail == nil {
            let track = AIReadingScrollbar(axis: .vertical, owner: self)
            track.applyTheme(dark: dark)
            verticalScroller = track
            rail = track
        }
        hasVerticalScroller = overflow
    }

    override func tile() {
        let reserved = hasVerticalScroller ? Self.scrollerWidth : 0
        let viewport = NSRect(x: horizontalInset, y: verticalInset,
                              width: max(0, bounds.width - 2 * horizontalInset - reserved),
                              height: max(0, bounds.height - 2 * verticalInset))
        if contentView.frame != viewport { contentView.frame = viewport }
        if hasVerticalScroller, let rail {
            let frame = NSRect(x: bounds.width - reserved, y: 0, width: reserved, height: bounds.height)
            if rail.frame != frame { rail.frame = frame }
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView && hasVerticalScroller { rail?.reflectOrigin(clipView.bounds.origin) }
    }

    override func scrollWheel(with event: NSEvent) {
        let amount = -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 48)
        if amount != 0 {
            if scroll(by: amount, in: self) { return }
            // A gesture at the field boundary goes to the enclosing reader.
            var ancestor = superview
            while let view = ancestor {
                if let outer = view as? NSScrollView, scroll(by: amount, in: outer) { return }
                ancestor = view.superview
            }
        }
        nextResponder?.scrollWheel(with: event)
    }

    private func scroll(by amount: CGFloat, in view: NSScrollView) -> Bool {
        let clip = view.contentView
        var step = clip.bounds
        step.origin.y += amount
        let target = clip.constrainBoundsRect(step).origin
        let movement = target.y - clip.bounds.minY
        guard movement != 0, movement.sign == amount.sign,
              abs(movement) >= min(abs(amount), 0.5) else { return false }
        if view !== self { NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: view) }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target.y))
        view.reflectScrolledClipView(clip)
        if view !== self { NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: view) }
        return true
    }
}

@MainActor private final class AIPracticeMultilineRuler: NSView {
    var font: NSFont?
    var ink = NSColor.secondaryLabelColor
    var guide = NSColor.separatorColor
    var paintNumbers: (() -> [(Int, CGFloat)])?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guide.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        guard let font, let context = NSGraphicsContext.current?.cgContext, let labels = paintNumbers?() else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        context.saveGState()
        context.clip(to: bounds.insetBy(dx: 0, dy: 1))
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        for (number, baseline) in labels {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: attributes))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: bounds.maxX - 4 - width, y: -baseline)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}
