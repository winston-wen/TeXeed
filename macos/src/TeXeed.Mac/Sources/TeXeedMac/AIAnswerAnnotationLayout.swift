import AppKit

@MainActor final class AIAnswerAnnotationLayout: NSView {
    static let padding: CGFloat = 13
    static let normalWidth: CGFloat = 340
    static let minimumTextHeight: CGFloat = 72
    static let maximumTextHeight: CGFloat = 200
    static let border: CGFloat = 1.5

    private let source: Bool
    private var titleHeight: CGFloat = 17.29
    private var headerHeight: CGFloat { max(28, titleHeight) }
    private var statusHeight: CGFloat { source ? 18.75 : 17.29 }
    private var doneWidth: CGFloat { source ? 58 : 54 }
    private let container = NSScrollView()
    private let content = Flipped()
    private let header = Header()
    private let field = Flipped()
    private let scroll = NSScrollView()
    private let gutter: AIComposerLineNumbers
    private let editor: AICommentTextView
    private let title: NSTextField
    private let remove: AIAnnotationButton
    private let done: AIAnnotationButton
    private let status: NSTextField
    private let pictures: NSStackView
    private var pictureHeight: CGFloat = 0
    private var textHeight = minimumTextHeight
    private var palette: Palette
    private var tracking: NSTrackingArea?
    var onPreferredSize: (() -> Void)?
    var onMove: ((NSPoint) -> Void)? {
        didSet {
            header.onMove = onMove
            header.toolTip = onMove == nil ? nil : "按住拖动浮窗"
        }
    }
    var onPointerExit: (() -> Void)?

    var preferredSize: NSSize {
        NSSize(width: Self.normalWidth, height: 2 * Self.padding + headerHeight + 8 + editorHeight + 4 + statusHeight + pictureHeight)
    }
    private var editorHeight: CGFloat { textHeight + 2 * Self.border }
    override var isFlipped: Bool { true }

    init(editor: AICommentTextView, title: NSTextField, remove: AIAnnotationButton, done: AIAnnotationButton,
         status: NSTextField, pictures: NSStackView, theme: Palette, source: Bool) {
        self.source = source
        self.editor = editor
        self.title = title
        self.remove = remove
        self.done = done
        self.status = status
        self.pictures = pictures
        palette = theme
        gutter = AIComposerLineNumbers(scrollView: scroll, orientation: .verticalRuler)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.normalWidth, height: 158.29))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationSurface")
        container.drawsBackground = false
        container.scrollerStyle = .legacy
        container.hasVerticalScroller = true
        container.autohidesScrollers = true
        container.verticalScrollElasticity = .none
        container.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationOuterScroll")
        container.documentView = content
        addSubview(container)

        header.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationHeader")
        for view in [title, remove, done] {
            view.translatesAutoresizingMaskIntoConstraints = true
            header.addSubview(view)
        }
        content.addSubview(header)
        title.cell?.wraps = true
        title.lineBreakMode = .byCharWrapping
        title.maximumNumberOfLines = 0
        remove.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationDelete")
        done.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationDone")
        remove.isBordered = false
        done.isBordered = false

        field.wantsLayer = true
        field.layer?.borderWidth = Self.border
        field.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationField")
        scroll.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationTextScroll")
        scroll.scrollerStyle = .legacy
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.drawsBackground = false
        editor.drawsBackground = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        scroll.documentView = editor
        gutter.minimumLineNumbers = 1
        gutter.attach(to: editor, in: scroll)
        gutter.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationLineNumbers")
        field.addSubview(scroll)
        content.addSubview(field)
        content.addSubview(status)
        content.addSubview(pictures)
        status.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationImageStatus")
        editor.didChangeFocus = { [weak self] focused in self?.paintFocus(focused) }
        applyTheme(theme)
    }

    required init?(coder: NSCoder) { nil }

    func handleTab(_ event: NSEvent) -> Bool {
        guard event.keyCode == 48, let window, !editor.hasMarkedText(),
              event.modifierFlags.intersection([.command, .option]).isEmpty else { return false }
        let backwards = event.modifierFlags.contains(.shift)
        let target: NSView
        switch window.firstResponder {
        case let current where current === editor:
            // Ordinary Tab and Shift+Tab remain literal tabs in the comment.
            guard event.modifierFlags.contains(.control) else { return false }
            target = backwards || !remove.isEnabled ? done : remove
        case let current where current === remove: target = backwards ? editor : done
        case let current where current === done: target = backwards && remove.isEnabled ? remove : editor
        default: return false
        }
        return window.makeFirstResponder(target)
    }

    func applyTheme(_ theme: Palette) {
        palette = theme
        appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        layer?.backgroundColor = theme.panel.cgColor
        layer?.borderColor = (theme.dark ? Palette(dark: true).accent : Palette(dark: false).accent).cgColor
        let paper = theme.dark ? NSColor(srgbRed: 51 / 255, green: 44 / 255, blue: 44 / 255, alpha: 1)
            : NSColor(srgbRed: 240 / 255, green: 242 / 255, blue: 245 / 255, alpha: 1)
        field.layer?.backgroundColor = paper.cgColor
        editor.font = AIComposerTypography.font(dark: theme.dark)
        let caption = source ? editor.font : NSFont.systemFont(ofSize: 13)
        title.font = caption
        done.font = caption
        status.font = caption
        needsLayout = true
        editor.textColor = theme.practiceInk
        editor.insertionPointColor = theme.revisionCaret
        editor.layoutManager?.usesFontLeading = false
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.maximumLineHeight = 20
        editor.defaultParagraphStyle = paragraph
        var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph, .foregroundColor: theme.practiceInk]
        if let font = editor.font { attributes[.font] = font }
        if let storage = editor.textStorage, storage.length > 0 {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        editor.typingAttributes = attributes
        gutter.labelFont = editor.font
        gutter.paper = paper
        gutter.ink = theme.practiceMuted
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = statusHeight
        style.maximumLineHeight = statusHeight
        style.lineBreakMode = .byCharWrapping
        let label = source
            ? NSAttributedString(string: title.stringValue, attributes: [.font: AIComposerTypography.font(dark: theme.dark),
                                                                         .foregroundColor: theme.practiceInk])
            : AIBranchNavigationTypography.label(title.stringValue, size: 13, ink: theme.practiceInk)
        let heading = NSMutableAttributedString(attributedString: label)
        heading.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: heading.length))
        title.attributedStringValue = heading
        remove.apply(theme, source: source)
        done.apply(theme, source: source)
        status.textColor = theme.practiceMuted
        paintFocus(editor.window?.firstResponder === editor)
        updateEditorSize()
    }

    private func paintFocus(_ focused: Bool) {
        let focus = palette.dark ? NSColor(srgbRed: 201 / 255, green: 121 / 255, blue: 140 / 255, alpha: 1)
            : Palette(dark: false).accent
        field.layer?.borderColor = (focused ? focus : palette.practiceGuide).cgColor
    }

    func updateEditorSize() {
        let lines = EditorLineIndex.starts(in: editor.string as NSString).count
        gutter.ruleThickness = CGFloat(8 * (String(lines).count + 1))
        gutter.textChanged()
        needsLayout = true
        if bounds.width > 13 { layoutSubtreeIfNeeded() }
        guard let layout = editor.layoutManager, let text = editor.textContainer else { return }
        layout.ensureLayout(for: text)
        let used = max(layout.usedRect(for: text).maxY, layout.extraLineFragmentRect.maxY)
        let height = min(Self.maximumTextHeight, max(Self.minimumTextHeight, ceil(used) + 16))
        if height != textHeight {
            textHeight = height
            needsLayout = true
            onPreferredSize?()
        }
    }

    func setPictureRows(_ count: Int) {
        let height: CGFloat = count == 0 ? 0 : CGFloat(count * 34 + (count - 1) * 5 + 4)
        if pictureHeight != height {
            pictureHeight = height
            needsLayout = true
            onPreferredSize?()
        }
    }

    override func layout() {
        super.layout()
        container.frame = bounds.insetBy(dx: Self.padding, dy: Self.padding)
        let width = container.contentSize.width
        let titleWidth = max(1, width - doneWidth - 30 - 8)
        let label = title.attributedStringValue
        let measured = label.boundingRect(with: NSSize(width: titleWidth, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin]).height
        let next = max(1, (measured / statusHeight).rounded()) * statusHeight
        if titleHeight != next { titleHeight = next; onPreferredSize?() }
        content.frame = NSRect(x: 0, y: 0, width: width, height: preferredSize.height - 2 * Self.padding)
        header.frame = NSRect(x: 0, y: 0, width: width, height: headerHeight)
        title.frame = NSRect(x: -2, y: (headerHeight - titleHeight) / 2, width: titleWidth + 4, height: titleHeight)
        remove.frame = NSRect(x: max(0, width - doneWidth - 30), y: 0, width: 28, height: 28)
        done.frame = NSRect(x: max(0, width - doneWidth), y: 0, width: doneWidth, height: 28)
        field.frame = NSRect(x: 0, y: headerHeight + 8, width: width, height: editorHeight)
        scroll.frame = field.bounds.insetBy(dx: Self.border, dy: Self.border)
        status.frame = NSRect(x: 0, y: field.frame.maxY + 4, width: width, height: statusHeight)
        pictures.frame = NSRect(x: 0, y: status.frame.maxY, width: width, height: pictureHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseExited(with event: NSEvent) { onPointerExit?() }

    @MainActor private class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    @MainActor private final class Header: Flipped {
        var onMove: ((NSPoint) -> Void)?
        private var prior: NSPoint?
        override func resetCursorRects() {
            guard onMove != nil else { return }
            addCursorRect(NSRect(x: 0, y: 0, width: max(0, bounds.width - 84), height: bounds.height),
                          cursor: AIReadingPointer.move.cursor)
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let hit = super.hitTest(point) { return hit is NSTextField ? self : hit }
            return nil
        }
        override func mouseDown(with event: NSEvent) { prior = screenPoint(event) }
        override func mouseDragged(with event: NSEvent) {
            guard let prior else { return }
            let point = screenPoint(event)
            self.prior = point
            onMove?(NSPoint(x: point.x - prior.x, y: point.y - prior.y))
        }
        override func mouseUp(with event: NSEvent) { prior = nil }

        private func screenPoint(_ event: NSEvent) -> NSPoint {
            window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        }
    }
}
