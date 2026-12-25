import AppKit

/// The text engine still owns hit testing and draws the link / status. One
/// responder represents the focused span, regardless of the document length.
@MainActor final class AIReadingInlineFocus: NSView {
    var invoke: (() -> Bool)?
    var move: ((Bool) -> Bool)?
    var openMenu: (() -> Bool)?
    var dismiss: (() -> Bool)?
    var markKeyboardFocus: ((Bool) -> Void)?
    var spaceActivates = false
    var spacePress: ((Bool) -> Void)?
    var dottedOutline: NSColor? { didSet { needsDisplay = true } }
    private var spaceDown = false

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let dottedOutline, bounds.width > 1, bounds.height > 1 else { return }
        let outline = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        outline.setLineDash([1, 1], count: 2, phase: 0)
        outline.lineWidth = 1
        dottedOutline.setStroke()
        outline.stroke()
    }

    override func becomeFirstResponder() -> Bool {
        setAccessibilityElement(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        cancelSpacePress()
        dottedOutline = nil
        markKeyboardFocus?(false)
        setAccessibilityElement(false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if event.keyCode == 48, (modifiers.isEmpty || modifiers == .shift),
           move?(modifiers == .shift) == true { return }
        if event.keyCode == 53, modifiers.isEmpty, dismiss?() == true { return }
        if TeXeedTextContextMenu.matchesKeyboardShortcut(event), openMenu?() == true { return }
        if modifiers.isEmpty, [36, 49, 76].contains(event.keyCode) {
            if event.keyCode == 49, let spacePress {
                if !event.isARepeat && !spaceDown {
                    spaceDown = true
                    spacePress(true)
                }
                return
            }
            if !event.isARepeat, event.keyCode != 49 || spaceActivates { _ = invoke?() }
            return
        }
        if let nextResponder { nextResponder.keyDown(with: event) }
        else { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        guard spaceDown, event.keyCode == 49 else { super.keyUp(with: event); return }
        cancelSpacePress()
        _ = invoke?()
    }

    func cancelSpacePress() {
        guard spaceDown else { return }
        spaceDown = false
        spacePress?(false)
    }

    override func accessibilityPerformPress() -> Bool { invoke?() == true }

    override func setAccessibilityFocused(_ focused: Bool) {
        guard spacePress != nil else { super.setAccessibilityFocused(focused); return }
        if focused, window?.makeFirstResponder(self) != true { return }
        markKeyboardFocus?(focused)
    }
}
