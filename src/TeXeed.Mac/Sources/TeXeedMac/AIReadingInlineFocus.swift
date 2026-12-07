import AppKit

/// The text engine still owns hit testing and draws the link / status. One
/// responder represents the focused span, regardless of the document length.
@MainActor final class AIReadingInlineFocus: NSView {
    var invoke: (() -> Bool)?
    var move: ((Bool) -> Bool)?
    var openMenu: (() -> Bool)?
    var spaceActivates = false

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func becomeFirstResponder() -> Bool {
        setAccessibilityElement(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        setAccessibilityElement(false)
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if event.keyCode == 48, (modifiers.isEmpty || modifiers == .shift),
           move?(modifiers == .shift) == true { return }
        if event.keyCode == 109, modifiers == .shift, openMenu?() == true { return }
        if modifiers.isEmpty, [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat, event.keyCode != 49 || spaceActivates { _ = invoke?() }
            return
        }
        if let nextResponder { nextResponder.keyDown(with: event) }
        else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool { invoke?() == true }
}
