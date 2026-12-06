import AppKit

@MainActor final class AIComposerViewport: NSScrollView {
    private static let fragmentInset: CGFloat = 2
    private static let rightInset: CGFloat = 12
    private let rail = AIStableScrollRail()
    private var lastScrollY: CGFloat = 0
    private static let contextualCharacters: CharacterSet = {
        var plain = CharacterSet(charactersIn: "\t\r\n")
        plain.insert(charactersIn: Unicode.Scalar(0x20)! ... Unicode.Scalar(0x7E)!)
        plain.insert(charactersIn: Unicode.Scalar(0x3000)! ... Unicode.Scalar(0x303F)!)
        plain.insert(charactersIn: Unicode.Scalar(0x3400)! ... Unicode.Scalar(0x9FFF)!)
        plain.insert(charactersIn: Unicode.Scalar(0xFF01)! ... Unicode.Scalar(0xFF60)!)
        return plain.inverted
    }()

    private let fitStorage = NSTextStorage()
    private let fitLayout = NSLayoutManager()
    private let fitContainer = NSTextContainer()
    private var lastFitSize: CGSize?
    private var overflowPrefixEnd: Int?
    private var updatingWidth = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollerStyle = .legacy
        verticalScroller = rail
        hasVerticalScroller = true
        autohidesScrollers = true
        rail.onDragTo = { [weak self] fraction in
            guard let self else { return }
            let clip = contentView
            let extent = max(0, clip.documentRect.height - clip.bounds.height)
            moveRail(to: clip.documentRect.minY + extent * fraction)
        }
        rail.onPage = { [weak self] direction in
            guard let self else { return }
            let bounds = contentView.bounds
            moveRail(to: bounds.minY + CGFloat(direction) * bounds.height)
        }
        drawsBackground = false
        fitLayout.usesFontLeading = false
        fitContainer.lineFragmentPadding = Self.fragmentInset
        fitLayout.addTextContainer(fitContainer)
        fitStorage.addLayoutManager(fitLayout)
    }

    required init?(coder: NSCoder) { nil }

    func attach(_ editor: NSTextView) {
        guard let container = editor.textContainer else { return }
        let layout = AIComposerLayoutManager()
        layout.usesFontLeading = false
        layout.delegate = layout
        container.replaceLayoutManager(layout)
        container.lineFragmentPadding = Self.fragmentInset
        container.widthTracksTextView = false
        layout.onEdit = { [weak self] firstChanged in self?.draftChanged(at: firstChanged) }
        documentView = editor
    }

    func applyFontMetrics(_ font: NSFont) {
        guard let editor = documentView as? NSTextView,
              let layout = editor.layoutManager as? AIComposerLayoutManager else { return }
        layout.matchedBaseline = AIComposerTypography.baseline(for: font)
    }

    func applyRailTheme(dark: Bool) { rail.applyTheme(dark: dark) }

    override func tile() {
        super.tile()
        // The editor reserves an actual 14-point column, independent of the
        // system overlay preference and the window's resize-indicator insets.
        let frame = NSRect(x: bounds.maxX - AIStableScrollRail.width, y: bounds.minY,
                           width: AIStableScrollRail.width, height: bounds.height)
        if !rail.isHidden, rail.frame != frame { rail.frame = frame }
        updateTextWidth()
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard clip === contentView else { return }
        let y = clip.bounds.minY
        if lastScrollY != y { lastScrollY = y; rail.noteMovement() }
    }

    private func moveRail(to y: CGFloat) {
        let clip = contentView
        var target = clip.bounds
        target.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        reflectScrolledClipView(clip)
    }

    private func draftChanged(at firstChanged: Int) {
        if let overflowPrefixEnd, firstChanged >= overflowPrefixEnd { return }
        overflowPrefixEnd = nil
        lastFitSize = nil
        updateTextWidth()
    }

    private func updateTextWidth() {
        guard !updatingWidth, let ruler = verticalRulerView,
              let editor = documentView as? NSTextView, let storage = editor.textStorage,
              let container = editor.textContainer else { return }
        let width = bounds.width - ruler.ruleThickness - Self.rightInset + Self.fragmentInset
        let visibleHeight = contentView.bounds.height
        guard width > Self.fragmentInset * 2, visibleHeight > 0 else { return }
        let fitSize = CGSize(width: width, height: visibleHeight)
        guard lastFitSize != fitSize else { return }
        updatingWidth = true
        defer { updatingWidth = false }
        lastFitSize = fitSize

        // Measure against the full width before reserving a gutter, even when the editor already overflows.
        let reserve = overflows(storage, fitting: fitSize) ? AIStableScrollRail.width : 0
        let target = max(Self.fragmentInset * 2 + 1, width - reserve)
        let current = container.containerSize
        if current.width != target { container.containerSize = CGSize(width: target, height: current.height) }
    }

    private func overflows(_ storage: NSTextStorage, fitting size: CGSize) -> Bool {
        overflowPrefixEnd = nil
        guard storage.length > 0 else {
            if fitStorage.length > 0 { fitStorage.setAttributedString(NSAttributedString()) }
            return false
        }
        if fitContainer.containerSize != size { fitContainer.containerSize = size }

        let text = storage.string as NSString
        let rows = Int(ceil(size.height / AIComposerLineNumbers.lineHeight))
        let sampleLength = max(768, Int(size.width / 6) * rows * 2)
        if text.length > sampleLength {
            // An ordinary left-to-right prefix that fills well over the viewport proves overflow by itself.
            let end = NSMaxRange(text.rangeOfComposedCharacterSequence(at: sampleLength - 1))
            let prefix = NSRange(location: 0, length: end)
            if text.rangeOfCharacter(from: Self.contextualCharacters, options: [], range: prefix).location == NSNotFound {
                fitStorage.setAttributedString(storage.attributedSubstring(from: prefix))
                if fittedEnd() < end / 2 {
                    overflowPrefixEnd = end
                    return true
                }
            }
        }
        // Use the entire draft when contextual shaping or an uncertain boundary can affect the result.
        fitStorage.setAttributedString(storage)
        defer { if storage.length > sampleLength { fitStorage.setAttributedString(NSAttributedString()) } }
        if fittedEnd() < storage.length { return true }
        var lastContentEnd = text.length
        text.getLineStart(nil, end: nil, contentsEnd: &lastContentEnd, for: NSRange(location: text.length - 1, length: 0))
        if lastContentEnd < text.length {
            // A trailing newline also needs space for the insertion row.
            return fitLayout.extraLineFragmentTextContainer !== fitContainer ||
                fitLayout.extraLineFragmentRect.maxY > size.height
        }
        return false
    }

    private func fittedEnd() -> Int {
        let glyphs = fitLayout.glyphRange(for: fitContainer)
        return NSMaxRange(fitLayout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }
}

@MainActor private final class AIComposerLayoutManager: NSLayoutManager, @preconcurrency NSLayoutManagerDelegate {
    var onEdit: ((Int) -> Void)?
    var matchedBaseline: CGFloat?

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard let matchedBaseline, abs(fragment.pointee.height - AIComposerLineNumbers.lineHeight) < 0.01 else { return false }
        offset.pointee = matchedBaseline
        return true
    }

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange,
                             changeInLength: delta, invalidatedRange: invalidatedCharRange)
        // Recompute the width with the edited glyph ranges invalidated and before the next display.
        onEdit?(invalidatedCharRange.location)
    }
}
