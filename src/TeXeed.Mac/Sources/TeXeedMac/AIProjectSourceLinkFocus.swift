import AppKit

/// Keeps the clicked file link as one keyboard/focus target without altering the
/// text selection or creating a view for every link in the conversation.
@MainActor final class AIProjectSourceLinkFocus: NSView, TeXeedFocusBoundary {
    private weak var reader: AIReadingTextView?
    private var range = NSRange()
    private var focused = false
    private var invoke: (() -> Bool)?

    init() {
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.ProjectSourceLink")
        setAccessibilityRole(.link)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func anchor(in reader: AIReadingTextView, range: NSRange, label: String, invoke: @escaping () -> Bool) {
        self.reader = reader
        self.range = range
        self.invoke = invoke
        setAccessibilityLabel(label)
        refreshPosition()
        needsDisplay = true
    }

    func refreshPosition() {
        guard let reader, let manager = reader.layoutManager, let container = reader.textContainer,
              NSMaxRange(range) <= (reader.textStorage?.length ?? 0) else { return }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = reader.textContainerOrigin
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        if box != frame { frame = box }
    }

    override func becomeFirstResponder() -> Bool {
        setAccessibilityElement(true)
        focused = true
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        setAccessibilityElement(false)
        focused = false
        needsDisplay = true
        return true
    }

    func keyboardFocusWithinChanged(_ focused: Bool) {
        self.focused = focused
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if [36, 76].contains(event.keyCode), mods.isEmpty, !event.isARepeat, invoke?() == true { return }
        if event.keyCode == 48, (mods.isEmpty || mods == .shift), reader?.tabReading?(mods == .shift) == true { return }
        nextResponder?.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool { invoke?() == true }

    override func draw(_ dirtyRect: NSRect) {
        guard focused, window?.isKeyWindow == true, let reader, let manager = reader.layoutManager,
              let container = reader.textContainer, NSMaxRange(range) <= (reader.textStorage?.length ?? 0) else { return }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = reader.textContainerOrigin
        NSColor.keyboardFocusIndicatorColor.setStroke()
        manager.enumerateEnclosingRects(forGlyphRange: glyphs,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            let outline = NSBezierPath(rect: rect.offsetBy(dx: origin.x - self.frame.minX, dy: origin.y - self.frame.minY).insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.setLineDash([1, 1], count: 2, phase: 0)
            outline.stroke()
        }
    }
}
