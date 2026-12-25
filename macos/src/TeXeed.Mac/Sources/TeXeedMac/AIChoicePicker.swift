import AppKit
import CoreText

@MainActor final class AIChoicePicker: NSPopUpButton {
    var palette = Palette(dark: true) { didSet { needsDisplay = true } }
    var labelSize: CGFloat = 13
    var escapeSelectsFirst = false
    var onOpen: ((Bool) -> Void)?
    var onStep: ((Int) -> Void)?
    private var mousePress = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func accessibilityPerformPress() -> Bool { onOpen?(false); return true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        _ = window?.makeFirstResponder(self)
        mousePress = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mousePress else { return }
        mousePress = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?(true) }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
        if event.keyCode == 118 && flags.isEmpty || [125, 126].contains(event.keyCode) && flags == .option {
            if !event.isARepeat { onOpen?(false) }
            return
        }
        if event.keyCode == 125 || event.keyCode == 126, flags.isEmpty {
            onStep?(event.keyCode == 125 ? 1 : -1)
            return
        }
        if ([115, 119].contains(event.keyCode) || event.keyCode == 53 && escapeSelectsFirst), flags.isEmpty {
            let boundary = event.keyCode == 119 ? numberOfItems - 1 : 0
            if boundary != indexOfSelectedItem { onStep?(boundary - indexOfSelectedItem) }
            return
        }
        if ![36, 49, 53, 76, 116, 121].contains(event.keyCode) { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let chrome = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        palette.sidebar.setFill()
        chrome.fill()
        palette.line.setStroke()
        chrome.lineWidth = 1
        chrome.stroke()

        let arrow = NSBezierPath()
        let right = bounds.maxX - 9
        arrow.move(to: NSPoint(x: right - 8, y: bounds.midY - 2))
        arrow.line(to: NSPoint(x: right - 4, y: bounds.midY + 2))
        arrow.line(to: NSPoint(x: right, y: bounds.midY - 2))
        palette.practiceMuted.setStroke()
        arrow.lineWidth = 1.5
        arrow.stroke()

        guard let title = selectedItem?.title, let context = NSGraphicsContext.current?.cgContext else { return }
        let label = NSAttributedString(string: title, attributes: [
            .font: NSFont(name: "Segoe UI", size: labelSize) ?? NSFont.systemFont(ofSize: labelSize),
            .foregroundColor: palette.practiceInk
        ])
        context.saveGState()
        context.clip(to: NSRect(x: 6, y: 1, width: max(0, bounds.width - 31), height: bounds.height - 2))
        context.translateBy(x: 6, y: bounds.midY + labelSize * (5.381667 / 13))
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(CTLineCreateWithAttributedString(label), context)
        context.restoreGState()
    }
}
