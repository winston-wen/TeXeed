import AppKit
import CoreText

@MainActor final class AIComposerLineNumbers: NSRulerView {
    static let lineHeight: CGFloat = 20
    static let topPadding: CGFloat = 12
    static let bottomPadding: CGFloat = 9
    static let defaultEditorHeight: CGFloat = lineHeight * 3 + topPadding + bottomPadding
    static let minimumEditorHeight: CGFloat = lineHeight + topPadding + bottomPadding
    var ink = NSColor.secondaryLabelColor
    var focusedPaper: NSColor?
    var paper = NSColor.textBackgroundColor
    var minimumLineNumbers = 3
    var labelFont: NSFont?
    var labelEndInset: CGFloat = 6
    var trailingRule: NSColor?
    var dottedTrailingRule = false
    private var starts = [0]

    struct Label {
        let number: Int
        let frame: NSRect
        let baseline: NSPoint
    }

    func attach(to editor: NSTextView, in scroll: NSScrollView) {
        scroll.verticalRulerView = self
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        clientView = editor
        ruleThickness = 33
        clipsToBounds = true
        setAccessibilityIdentifier("TeXeed.AIComposerLineNumbers")
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    func textChanged() {
        guard let editor = clientView as? NSTextView else { return }
        starts = EditorLineIndex.starts(in: editor.string as NSString)
        needsDisplay = true
    }

    @objc private func viewportChanged() { needsDisplay = true }

    private var font: NSFont {
        labelFont ?? (clientView as? NSTextView)?.font ?? .monospacedSystemFont(ofSize: 15, weight: .regular)
    }

    func visibleLabels() -> [Label] {
        guard let editor = clientView as? NSTextView, let storage = editor.textStorage,
              let scrollView, let layout = editor.layoutManager, let container = editor.textContainer else { return [] }
        let origin = editor.textContainerOrigin
        let viewport = scrollView.contentView.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let font = self.font
        let lineStarts = starts
        let minimumLineNumbers = self.minimumLineNumbers
        var labels: [Label] = []

        func append(_ index: Int, at fragment: NSRect, baseline: CGFloat) {
            guard fragment.minY < viewport.maxY, fragment.maxY > viewport.minY else { return }
            let label = "\(index + 1)" as NSString
            let size = label.size(withAttributes: [.font: font])
            let y = convert(NSPoint(x: 0, y: origin.y + fragment.minY + baseline), from: editor).y
            let left = ruleThickness - labelEndInset - size.width
            let top = isFlipped ? y - font.ascender : y + font.descender
            labels.append(Label(number: index + 1, frame: NSRect(x: left, y: top, width: size.width, height: size.height),
                                baseline: NSPoint(x: left, y: y)))
        }

        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        var finalVisibleLine: (fragment: NSRect, baseline: CGFloat)?
        layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, lineGlyphs, _ in
            let character = layout.characterIndexForGlyph(at: lineGlyphs.location)
            let index = EditorLineIndex.line(at: character, starts: lineStarts)
            let baseline = layout.location(forGlyphAt: lineGlyphs.location).y
            if lineStarts[index] == character { append(index, at: fragment, baseline: baseline) }
            if lineStarts.count < minimumLineNumbers && NSMaxRange(layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)) == storage.length {
                finalVisibleLine = (fragment, baseline)
            }
        }

        let last = lineStarts.count - 1
        var tail = layout.extraLineFragmentRect
        if storage.length == 0 && tail.height <= 0 { tail = NSRect(x: 0, y: 0, width: 1, height: Self.lineHeight) }
        let trailingLogicalLine = lineStarts[last] == storage.length
        if trailingLogicalLine && tail.height > 0 {
            // TextKit lays out the insertion row even when there is no glyph to supply its baseline.
            let baseline = (abs(tail.height - Self.lineHeight) < 0.01 ? AIComposerTypography.baseline(for: font) : nil)
                ?? (layout.defaultBaselineOffset(for: font) + max(0, tail.height - layout.defaultLineHeight(for: font)))
            append(last, at: tail, baseline: baseline)
            finalVisibleLine = (tail, baseline)
        }
        if lineStarts.count < minimumLineNumbers, let line = finalVisibleLine {
            for index in lineStarts.count..<minimumLineNumbers {
                let fragment = line.fragment.offsetBy(dx: 0, dy: CGFloat(index - last) * Self.lineHeight)
                append(index, at: fragment, baseline: line.baseline)
            }
        }
        return labels
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        (window?.firstResponder === clientView ? focusedPaper ?? paper : paper).setFill()
        rect.intersection(bounds).fill()
        if let trailingRule {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: ruleThickness - 2.5, y: 0))
            path.line(to: NSPoint(x: ruleThickness - 2.5, y: bounds.height))
            let pattern: [CGFloat] = dottedTrailingRule ? [0, 2] : [0.5, 1.5]
            path.setLineDash(pattern, count: pattern.count, phase: 0)
            path.lineWidth = dottedTrailingRule ? 1 : 0.5
            if dottedTrailingRule { path.lineCapStyle = .round }
            trailingRule.setStroke()
            path.stroke()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let direction: CGFloat = isFlipped ? -1 : 1
        context.saveGState()
        if let scrollView = scrollView as? AIComposerViewport {
            let clip = scrollView.contentView
            context.clip(to: convert(clip.bounds, from: clip))
        }
        context.scaleBy(x: 1, y: direction)
        context.textMatrix = .identity
        for label in visibleLabels() {
            let text = CTLineCreateWithAttributedString(NSAttributedString(string: "\(label.number)", attributes: attributes))
            context.textPosition = CGPoint(x: label.baseline.x, y: direction * label.baseline.y)
            CTLineDraw(text, context)
        }
        context.restoreGState()
    }
}

@MainActor final class AIComposerResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var lastWindowY: CGFloat?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        lastWindowY = event.locationInWindow.y
    }

    override func mouseDragged(with event: NSEvent) {
        guard let lastWindowY else { return }
        let y = event.locationInWindow.y
        self.lastWindowY = y
        onDrag?(y - lastWindowY)
    }

    override func mouseUp(with event: NSEvent) { lastWindowY = nil }
}
