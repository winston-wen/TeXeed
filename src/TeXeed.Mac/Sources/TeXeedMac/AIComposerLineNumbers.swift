import AppKit

@MainActor final class AIComposerLineNumbers: NSRulerView {
    static let lineHeight: CGFloat = 20
    static let defaultEditorHeight: CGFloat = lineHeight * 3 + 12 + 9
    static let minimumEditorHeight: CGFloat = lineHeight + 12 + 9
    var ink = NSColor.secondaryLabelColor
    var paper = NSColor.textBackgroundColor
    var minimumLineNumbers = 3
    private var starts = [0]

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

    func visibleLabels() -> [(number: Int, frame: NSRect)] {
        guard let editor = clientView as? NSTextView, let storage = editor.textStorage,
              let scrollView, let layout = editor.layoutManager, let container = editor.textContainer else { return [] }
        let origin = editor.textContainerOrigin
        let viewport = scrollView.contentView.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let font = editor.font ?? .monospacedSystemFont(ofSize: 15, weight: .regular)
        let lineStarts = starts
        let minimumLineNumbers = self.minimumLineNumbers
        var labels: [(number: Int, frame: NSRect)] = []

        func append(_ index: Int, at fragment: NSRect) {
            guard fragment.minY < viewport.maxY, fragment.maxY > viewport.minY else { return }
            let label = "\(index + 1)" as NSString
            let size = label.size(withAttributes: [.font: font])
            let center = convert(NSPoint(x: 0, y: origin.y + fragment.midY), from: editor)
            labels.append((index + 1, NSRect(x: ruleThickness - 6 - size.width, y: center.y - size.height / 2,
                                             width: size.width, height: size.height)))
        }

        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        var finalVisibleFragment: NSRect?
        layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, lineGlyphs, _ in
            let character = layout.characterIndexForGlyph(at: lineGlyphs.location)
            let index = EditorLineIndex.line(at: character, starts: lineStarts)
            if lineStarts[index] == character { append(index, at: fragment) }
            if lineStarts.count < minimumLineNumbers && NSMaxRange(layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)) == storage.length {
                finalVisibleFragment = fragment
            }
        }

        let last = lineStarts.count - 1
        var tail = layout.extraLineFragmentRect
        if storage.length == 0 && tail.height <= 0 { tail = NSRect(x: 0, y: 0, width: 1, height: Self.lineHeight) }
        let trailingLogicalLine = lineStarts[last] == storage.length
        if trailingLogicalLine && tail.height > 0 { append(last, at: tail) }
        if lineStarts.count < minimumLineNumbers {
            if !trailingLogicalLine { tail = finalVisibleFragment ?? .zero }
            if tail.height > 0 {
                for index in lineStarts.count..<minimumLineNumbers {
                    append(index, at: tail.offsetBy(dx: 0, dy: CGFloat(index - last) * Self.lineHeight))
                }
            }
        }
        return labels
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        paper.setFill()
        rect.intersection(bounds).fill()
        let font = (clientView as? NSTextView)?.font ?? .monospacedSystemFont(ofSize: 15, weight: .regular)
        for label in visibleLabels() {
            ("\(label.number)" as NSString).draw(at: label.frame.origin, withAttributes: [.font: font, .foregroundColor: ink])
        }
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
