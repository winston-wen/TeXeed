import AppKit
import CoreText

/// The popup uses a 17.29 DIP line with the baseline 14.027 DIP below its top.
@MainActor private enum ItemText {
    static func line(_ text: String, color: NSColor) -> CTLine {
        CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(
            text, size: 13, ink: color, emojiRole: .itemLabel))
    }

    static func draw(_ line: CTLine, in view: NSView, centered: Bool = false) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: view.bounds)
        let direction: CGFloat = view.isFlipped ? -1 : 1
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: direction)
        let x = centered ? view.bounds.midX - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 2 : 0
        cg.textPosition = CGPoint(x: x, y: view.bounds.midY + direction * (17.29 / 2 - 14.027))
        CTLineDraw(line, cg)
    }
}

@MainActor final class AIItemsLabel: NSTextField {
    var isReferenceTitle = false
    private(set) var visibleTitle = ""
    private var line: CTLine?
    private var width: CGFloat = -1
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 17.29) }
    override var stringValue: String {
        didSet { if oldValue != stringValue { width = -1; needsDisplay = true } }
    }
    override var textColor: NSColor? {
        didSet { if oldValue != textColor { width = -1; needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Retain the unsnapped width between the checkbox and the two delete margins.
        let available = isReferenceTitle ? (superview?.bounds.width ?? 0) - 20 - 22.89 - 6 : bounds.width
        if width != available {
            width = available
            let color = textColor ?? .labelColor
            let text = stringValue
            let full = ItemText.line(text, color: color)
            if CGFloat(CTLineGetTypographicBounds(full, nil, nil, nil)) > available {
                let limit = available - AIBranchNavigationTypography.advance("…", size: 13)
                let end = text.indices.first { index in
                    let offset = text.index(after: index).utf16Offset(in: text)
                    return CTLineGetOffsetForStringIndex(full, offset, nil) > limit
                } ?? text.endIndex
                visibleTitle = String(text[..<end]) + "…"
                line = ItemText.line(visibleTitle, color: color)
            } else {
                visibleTitle = text
                line = full
            }
        }
        if let line { ItemText.draw(line, in: self) }
    }
}

@MainActor protocol AIItemsFocusable: AnyObject {
    var keyboardFocus: Bool { get set }
}

extension AIItemsFocusable where Self: NSButton {
    func drawKeyboardFocus(in context: CGContext, color: NSColor) {
        guard keyboardFocus && window?.firstResponder === self else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [1,2])
        context.stroke(bounds.insetBy(dx: 2, dy: 2))
        context.restoreGState()
    }
}

@MainActor final class AIItemsButton: AIChatTextButton, AIItemsFocusable {
    var keyboardFocus = false { didSet { needsDisplay = true } }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocus = false
        return true
    }

    // The popup is visible while the workspace still owns keyboard focus.
    // Release the disappearing control before AppKit chooses its next key view.
    func returnFocusBeforeRemoval() {
        guard let panel = window as? NSPanel, let owner = panel.parent,
              panel.firstResponder === self else { return }
        guard panel.makeFirstResponder(nil) else { return }
        if panel.isKeyWindow && NSApp.isActive { owner.makeKey() }
        owner.makeFirstResponder(nil)
    }

    var pointerCaptured = false { didSet { needsDisplay = true } }
    override var showsHover: Bool { pointerCaptured || hover }
    override var hoverActivation: NSTrackingArea.Options { .activeInActiveApp }
    private var palette = Palette(dark: true)

    func applyTheme(_ palette: Palette) {
        focusRingType = .none
        self.palette = palette
        contentTintColor = palette.chatInk
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawButton(context, palette: palette) {
            // WPF draws a one-point border inside the button, even when it matches the panel.
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            palette.line.setStroke()
            border.lineWidth = 1
            border.stroke()
            ItemText.draw(ItemText.line(title, color: palette.chatInk), in: self, centered: true)
        }
        drawKeyboardFocus(in: context, color: palette.chatInk)
    }
}
