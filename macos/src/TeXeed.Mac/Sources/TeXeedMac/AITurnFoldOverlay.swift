import AppKit

@MainActor final class AITurnFoldOverlay: NSView {
    var drawRules: ((NSRect) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        drawRules?(dirtyRect)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !subviews.isEmpty, let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }
}
