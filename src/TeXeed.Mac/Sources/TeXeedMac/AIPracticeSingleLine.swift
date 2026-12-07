import AppKit
import CoreText

@MainActor final class AIPracticeReadOnlyField: NSTextField {
    static let fieldWidth: CGFloat = 120
    static let fieldHeight: CGFloat = 36.5
    static let readingBaselineFromTop: CGFloat = 25
    private static let pointSize: CGFloat = 18
    private var palette = Palette(dark: true)
    var onReadOnlyActivation: (() -> Void)?
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.fieldWidth, height: Self.fieldHeight) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AIPracticeSingleLineCell(textCell: "")
        usesSingleLineMode = true
        isBordered = false
        isBezeled = false
        isSelectable = true
        drawsBackground = false
        cell?.isScrollable = true
        lineBreakMode = .byClipping
        focusRingType = .none
        applyTheme(palette)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        font = AIComposerTypography.sarasaFont(dark: palette.dark, pointSize: Self.pointSize)
            ?? .monospacedSystemFont(ofSize: Self.pointSize, weight: .regular)
        textColor = palette.practiceInk
        if let editor = currentEditor() as? NSTextView {
            editor.font = font
            editor.textColor = textColor
            AIPracticeSingleLineCell.applyEditingColors(editor, palette: palette)
        }
        needsDisplay = true
    }

    // AppKit otherwise refuses a read-only NSTextField before creating the
    // field editor, even when the displayed contents are selectable.
    override var acceptsFirstResponder: Bool { isEnabled && (isSelectable || super.acceptsFirstResponder) }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if !isEditable { onReadOnlyActivation?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        palette.sidebar.setFill()
        bounds.fill()
        let activeEditor = currentEditor()
        let focused = activeEditor != nil && window?.isKeyWindow == true
        (focused ? palette.practiceFieldFocus : palette.line).setStroke()
        let outline = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1
        outline.stroke()
        guard activeEditor == nil, !stringValue.isEmpty,
              let font, let context = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: stringValue,
            attributes: [.font: font, .foregroundColor: palette.practiceInk]))
        let viewport = AIPracticeSingleLineCell.viewport(bounds)
        context.saveGState()
        context.clip(to: viewport)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = NSPoint(x: viewport.minX + AIPracticeSingleLineCell.textInset,
                                      y: viewport.minY + font.ascender)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

@MainActor private final class AIPracticeSingleLineCell: NSTextFieldCell {
    private static let editors = NSMapTable<NSWindow, Editor>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    static let textInset: CGFloat = 1

    static func viewport(_ rect: NSRect) -> NSRect {
        // The 1-point border surrounds 8×6 points of padding. TextKit's
        // first point of fragment padding is inside that editing viewport.
        NSRect(x: rect.minX + 9, y: rect.minY + 7, width: max(1, rect.width - 18), height: max(1, rect.height - 14))
    }

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard let window = controlView.window else { return nil }
        if let editor = Self.editors.object(forKey: window) { return editor }
        let editor = Editor()
        Self.editors.setObject(editor, forKey: window)
        return editor
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: Self.viewport(frame), in: view, editor: editor, delegate: delegate, start: start, length: length)
        prepare(editor, in: view)
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: Self.viewport(frame), in: view, editor: editor, delegate: delegate, event: event)
        prepare(editor, in: view)
    }

    private func prepare(_ editor: NSText, in view: NSView) {
        guard let editor = editor as? Editor else { return }
        editor.field = view as? AIPracticeReadOnlyField
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = Self.textInset
        Self.applyEditingColors(editor, palette: Palette(dark: view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua))
        view.needsDisplay = true
    }

    override func endEditing(_ text: NSText) {
        let field = (text as? Editor)?.field
        super.endEditing(text)
        field?.needsDisplay = true
    }

    static func applyEditingColors(_ editor: NSTextView, palette: Palette) {
        editor.insertionPointColor = palette.practiceInk
        editor.selectedTextAttributes = [.backgroundColor: palette.practiceSelection, .foregroundColor: palette.practiceSelectionInk]
    }

    private final class Editor: NSTextView, @preconcurrency NSLayoutManagerDelegate {
        private var backing: NSTextStorage?
        weak var field: AIPracticeReadOnlyField?

        override func viewWillMove(toWindow next: NSWindow?) {
            super.viewWillMove(toWindow: next)
            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                if let window { center.removeObserver(self, name: name, object: window) }
                if let next { center.addObserver(self, selector: #selector(updateFocusStroke), name: name, object: next) }
            }
        }

        @objc private func updateFocusStroke() { field?.needsDisplay = true }

        convenience init() {
            let storage = NSTextStorage()
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 100, height: 100))
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            self.init(frame: .zero, textContainer: container)
            backing = storage
            isFieldEditor = true
            isRichText = false
            layout.usesFontLeading = false
            layout.delegate = self
        }

        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
            guard let font, font.fontName.hasPrefix("Sarasa-Mono-SC-") else { return false }
            offset.pointee = font.ascender
            return true
        }
    }
}
