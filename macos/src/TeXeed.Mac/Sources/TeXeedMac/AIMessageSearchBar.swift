import AppKit
import CoreText

@MainActor final class AIMessageSearchBar: NSView, NSTextFieldDelegate {
    private static let fieldHeight: CGFloat = 30.25
    static let height = fieldHeight + 8
    override var isFlipped: Bool { true }
    private static let arrowWidth: CGFloat = 18.1367
    var onQuery: ((String) -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?

    private let query = AIHistoryField(.preciseSearch)
    private let matches = MatchCount(labelWithString: "0")
    private let previous = MatchButton("↑") {}
    private let next = MatchButton("↓") {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        previous.textBaselineFromTop = 20.507
        next.textBaselineFromTop = 20.507
        query.toolTip = "查找问题和回答"
        query.setAccessibilityLabel("查找当前 AI 对话")
        query.delegate = self
        matches.setAccessibilityLabel("查找结果")
        previous.setAccessibilityLabel("上一个匹配")
        next.setAccessibilityLabel("下一个匹配")
        previous.toolTip = nil
        next.toolTip = nil
        previous.fire = { [weak self] in self?.onStep?(-1) }
        next.fire = { [weak self] in self?.onStep?(1) }
        for item in [next, previous, matches, query] as [NSControl] { addSubview(item) }
    }

    override func layout() {
        super.layout()
        let h = Self.fieldHeight
        let w = Self.arrowWidth
        next.frame = NSRect(x: bounds.width - 17 - w, y: 0, width: w, height: h)
        previous.frame = next.frame.offsetBy(dx: -6 - w, dy: 0)
        let size = matches.intrinsicContentSize
        matches.frame = NSRect(x: previous.frame.minX - 9 - size.width, y: (h - size.height) / 2,
                               width: size.width, height: size.height)
        query.frame = NSRect(x: 20, y: 0, width: max(0, matches.frame.minX - 26), height: h)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        query.apply(palette)
        matches.display(matches.stringValue, ink: palette.chatInk)
        previous.apply(palette)
        next.apply(palette)
    }

    func focus(reopening: Bool) {
        query.selectSearchQuery(reopening: reopening)
    }

    func clear() { query.clearSearchQuery() }

    func tabTarget(from responder: NSResponder, reverse: Bool, reader: NSView, bookmark: NSView?) -> NSView? {
        guard !isHidden else { return nil }
        let focused = responder === query.currentEditor() ? query : responder
        if focused === next && reverse { return bookmark }
        if focused === bookmark && !reverse { return next }
        let order: [NSView] = [next, previous, query, reader]
        guard let index = order.firstIndex(where: { $0 === focused }) else { return nil }
        let destination = index + (reverse ? -1 : 1)
        return order.indices.contains(destination) ? order[destination] : nil
    }

    func update(position: Int, count: Int) {
        let value = count == 0 ? "0" : "\(position + 1)/\(count)"
        matches.display(value, ink: matches.textColor ?? .labelColor)
    }

    func controlTextDidChange(_ notification: Notification) { onQuery?(query.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        onClose?()
        return true
    }
}

@MainActor private final class MatchCount: NSTextField {
    private var line: CTLine?
    private var measuredWidth: CGFloat = 0
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize {
        NSSize(width: measuredWidth, height: 17.29)
    }

    func display(_ value: String, ink: NSColor) {
        guard line == nil || stringValue != value || textColor != ink else { return }
        stringValue = value
        textColor = ink
        let next = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(value, size: 13, ink: ink))
        line = next
        let width = CGFloat(CTLineGetTypographicBounds(next, nil, nil, nil))
        if measuredWidth != width {
            measuredWidth = width
            superview?.needsLayout = true
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        let baseline: CGFloat = 14.027
        context.textPosition = NSPoint(x: bounds.minX, y: isFlipped ? bounds.minY + baseline : bounds.maxY - baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

@MainActor private final class MatchButton: AIConversationNavigationButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func keyDown(with event: NSEvent) {
        if isEnabled, event.isARepeat, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.control, .shift, .command, .option, .function]).isEmpty {
            fire?()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }
}
