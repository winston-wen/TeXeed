import AppKit

@MainActor final class AITurnFoldOverlay: NSView {
    var drawRules: ((NSRect) -> Void)?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        drawRules?(dirtyRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
