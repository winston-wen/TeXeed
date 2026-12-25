import AppKit

@MainActor final class AIActivityDetailView: NSView, @preconcurrency NSLayoutManagerDelegate {
    private static let codePadding: CGFloat = 8
    private static let numberGap: CGFloat = 13
    private static let numberAdvance: CGFloat = 7.6166666667
    private static let lineHeight: CGFloat = 20
    private static let codeHeightLimit: CGFloat = 320
    private let stamp = NSView()
    private var time: AIConversationIntroText?
    private var timeLabel: String?
    private var stampHeight: NSLayoutConstraint!
    private let surface = NSStackView()
    private var code: AIActivityCodeScrollView?
    private var text: NSTextView?
    private var ruler: AIComposerLineNumbers?
    private var displayed: String?
    private var detailHeight: NSLayoutConstraint?
    private var longestLine: CGFloat = 0
    private var lineWidths: [CGFloat] = []
    private var contentHeight: CGFloat = 0
    private var layoutWidth: CGFloat = 0
    private var sizing = false
    private let font = AIReadingTypography.activityCode
    private var palette = Palette(dark: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        stampHeight = stamp.heightAnchor.constraint(equalToConstant: 24.9)
        surface.orientation = .vertical
        surface.alignment = .leading
        surface.spacing = 0
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 8
        surface.setAccessibilityIdentifier("TeXeed.AIActivitySurface")
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.addArrangedSubview(stamp)
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            stamp.widthAnchor.constraint(equalTo: surface.widthAnchor), stampHeight
        ])
        setAccessibilityIdentifier("TeXeed.AIActivityDetail")
    }

    required init?(coder: NSCoder) { nil }

    func focusCode() -> Bool {
        guard let text, let code, !code.isHidden, let window else { return false }
        guard window.makeFirstResponder(text) else { return false }
        code.applyLeadingInsetOnFocus()
        return true
    }

    func display(time label: String, details: String?, palette: Palette, width: CGFloat) -> CGFloat {
        self.palette = palette
        if timeLabel != label {
            timeLabel = label
            time?.removeFromSuperview()
            let labelView = AIConversationIntroText(label, size: 13)
            labelView.setAccessibilityLabel("过程记录时间")
            labelView.translatesAutoresizingMaskIntoConstraints = false
            stamp.addSubview(labelView)
            NSLayoutConstraint.activate([
                labelView.leadingAnchor.constraint(equalTo: stamp.leadingAnchor, constant: 8),
                labelView.trailingAnchor.constraint(equalTo: stamp.trailingAnchor, constant: -8),
                labelView.topAnchor.constraint(equalTo: stamp.topAnchor, constant: 4),
                labelView.bottomAnchor.constraint(equalTo: stamp.bottomAnchor, constant: -4)
            ])
            time = labelView
        }
        surface.layer?.backgroundColor = palette.panel.cgColor
        if let details {
            if code == nil { buildCode() }
            updateCode(details, palette: palette)
        }
        code?.isHidden = details == nil
        return resize(to: width)
    }

    func resize(to width: CGFloat) -> CGFloat {
        layoutWidth = width
        let stampSize = time?.configure(width: max(1, width - 16), color: palette.muted, wraps: true) ?? .zero
        stampHeight.constant = stampSize.height + 8
        let prefix = 6 + stampHeight.constant
        guard let code, !code.isHidden, let detailHeight, let text else { return prefix }
        guard !sizing else { return prefix + detailHeight.constant }
        sizing = true
        defer { sizing = false }
        let gutter = ruler?.ruleThickness ?? 0
        let paperHeight = contentHeight + 2 * Self.codePadding
        let visibleWidth = paperHeight > Self.codeHeightLimit ? widthOfVisibleLines(in: code) : longestLine
        let textWidth = visibleWidth + 3
        let required = textWidth + 2 * Self.codePadding + gutter
        let horizontal = required + (paperHeight > Self.codeHeightLimit ? AIReadingScrollbar.verticalWidth : 0) > width
        let content = paperHeight + (horizontal ? AIReadingScrollbar.horizontalHeight : 0)
        let height = min(Self.codeHeightLimit, content)
        let vertical = content > height
        code.setOverflow(horizontal: horizontal, vertical: vertical, dark: palette.dark)
        detailHeight.constant = height
        let viewport = max(1, width - 2 * Self.codePadding - gutter - (vertical ? AIReadingScrollbar.verticalWidth : 0))
        let size = NSSize(width: max(viewport, textWidth), height: contentHeight)
        if text.frame.size != size { text.setFrameSize(size) }
        return prefix + height
    }

    private func widthOfVisibleLines(in code: NSScrollView) -> CGFloat {
        let y = max(0, code.contentView.bounds.minY)
        let height = Self.codeHeightLimit - 2 * Self.codePadding
        let first = min(lineWidths.count, Int(y / Self.lineHeight))
        let last = min(lineWidths.count, Int(ceil((y + height) / Self.lineHeight)))
        return lineWidths[first..<last].max() ?? 0
    }

    private func buildCode() {
        let scroll = AIActivityCodeScrollView(padding: Self.codePadding)
        scroll.onVerticalMove = { [weak self] in
            guard let self, !sizing else { return }
            _ = resize(to: layoutWidth)
        }
        scroll.drawsBackground = false
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        let editor = AIActivityCodeTextView()
        editor.setAccessibilityLabel("过程记录详情")
        editor.font = font
        editor.isEditable = false
        editor.isSelectable = true
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = false
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.layoutManager?.usesFontLeading = false
        editor.layoutManager?.delegate = self
        scroll.documentView = editor
        let numbers = AIComposerLineNumbers(scrollView: nil, orientation: .verticalRuler)
        numbers.minimumLineNumbers = 1
        numbers.labelFont = font
        numbers.labelEndInset = Self.numberGap
        numbers.trailingRule = .gray
        numbers.dottedTrailingRule = true
        numbers.attach(to: editor, in: scroll)
        if numbers.superview == nil { scroll.addSubview(numbers) }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        surface.addArrangedSubview(scroll)
        let height = scroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalTo: surface.widthAnchor), height])
        detailHeight = height
        ruler = numbers
        text = editor
        code = scroll
    }

    private func updateCode(_ details: String, palette: Palette) {
        guard let text else { return }
        ruler?.ink = palette.muted
        ruler?.paper = palette.panel
        text.selectedTextAttributes = [.backgroundColor: palette.practiceSelection, .foregroundColor: palette.ink]
        ruler?.needsDisplay = true
        if displayed == details {
            text.textColor = palette.muted
            return
        }
        displayed = details
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = Self.lineHeight
        lines.maximumLineHeight = Self.lineHeight
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.muted, .paragraphStyle: lines]
        text.textStorage?.setAttributedString(NSAttributedString(string: details, attributes: attributes))
        if let layout = text.layoutManager, let container = text.textContainer {
            layout.ensureLayout(for: container)
            lineWidths.removeAll(keepingCapacity: true)
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, _, _ in
                self.lineWidths.append(used.width)
            }
            longestLine = lineWidths.max() ?? 0
        }
        let count = EditorLineIndex.starts(in: details as NSString).count
        ruler?.ruleThickness = CGFloat(max(2, String(count).count)) * Self.numberAdvance + Self.numberGap
        contentHeight = CGFloat(count) * Self.lineHeight
        ruler?.textChanged()
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset baseline: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard abs(fragment.pointee.height - Self.lineHeight) < 0.01 else { return false }
        baseline.pointee = 12.06
        return true
    }
}

@MainActor private final class AIActivityCodeTextView: NSTextView {
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if (event.keyCode == 48 && (modifiers.isEmpty || modifiers == .shift)) || (event.keyCode == 53 && modifiers.isEmpty) {
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor private final class AIActivityCodeScrollView: NSScrollView {
    private let padding: CGFloat
    private var wheel = AIReadingWheelRouting()
    private var previousY: CGFloat = 0
    var onVerticalMove: (() -> Void)?
    override var isFlipped: Bool { true }

    init(padding: CGFloat) {
        self.padding = padding
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func setOverflow(horizontal: Bool, vertical: Bool, dark: Bool) {
        if horizontal, !(horizontalScroller is AIReadingScrollbar) {
            horizontalScroller = AIReadingScrollbar(axis: .horizontal, owner: self, allowsKeyboardFocus: false)
        }
        if vertical, !(verticalScroller is AIReadingScrollbar) {
            verticalScroller = AIReadingScrollbar(axis: .vertical, owner: self, allowsKeyboardFocus: false)
        }
        (horizontalScroller as? AIReadingScrollbar)?.applyTheme(dark: dark)
        (verticalScroller as? AIReadingScrollbar)?.applyTheme(dark: dark)
        if hasHorizontalScroller != horizontal { hasHorizontalScroller = horizontal }
        if hasVerticalScroller != vertical { hasVerticalScroller = vertical }
    }

    override func tile() {
        guard let ruler = verticalRulerView else {
            super.tile()
            return
        }
        let gutter = ruler.ruleThickness
        let horizontal = hasHorizontalScroller ? AIReadingScrollbar.horizontalHeight : 0
        let vertical = hasVerticalScroller ? AIReadingScrollbar.verticalWidth : 0
        let width = max(0, bounds.width - vertical)
        let height = max(0, bounds.height - horizontal)
        let textHeight = max(0, height - 2 * padding)
        place(contentView, at: NSRect(x: padding + gutter, y: padding,
                                     width: max(0, width - 2 * padding - gutter), height: textHeight))
        place(ruler, at: NSRect(x: padding, y: padding, width: gutter, height: textHeight))
        if hasHorizontalScroller { place(horizontalScroller, at: NSRect(x: 0, y: height, width: width, height: horizontal)) }
        if hasVerticalScroller { place(verticalScroller, at: NSRect(x: width, y: 0, width: vertical, height: height)) }
    }

    private func place(_ view: NSView?, at frame: NSRect) {
        if let view, view.frame != frame { view.frame = frame }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard clip === contentView else { return }
        (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clip.bounds.origin)
        (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clip.bounds.origin)
        if clip.bounds.minY != previousY {
            previousY = clip.bounds.minY
            onVerticalMove?()
        }
    }

    func applyLeadingInsetOnFocus() {
        let offset = contentView.bounds.minX
        if hasHorizontalScroller, offset < padding { _ = move(x: padding - offset, y: 0) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let horizontal = wheel.horizontalDistance(for: event) {
            if horizontal != 0 { _ = move(x: -horizontal, y: 0) }
            return
        }
        if move(x: 0, y: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 48)) { return }
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? NSScrollView {
                scroll.scrollWheel(with: event)
                return
            }
            ancestor = view.superview
        }
    }

    private func move(x: CGFloat, y: CGFloat) -> Bool {
        let clip = contentView
        let origin = clip.bounds.origin
        let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: x, dy: y)).origin
        let distance = x == 0 ? y : x
        let movement = x == 0 ? target.y - origin.y : target.x - origin.x
        guard distance != 0, movement.sign == distance.sign,
              abs(movement) >= min(abs(distance), 0.5) else { return false }
        clip.scroll(to: target)
        reflectScrolledClipView(clip)
        return true
    }
}
