import AppKit
import CoreText

@MainActor final class AIMessageSearchBar: NSView, NSTextFieldDelegate {
    private static let fieldHeight: CGFloat = 30.25
    private static let arrowWidth: CGFloat = 18.1367
    var onQuery: ((String) -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?

    private let query = AIHistoryField()
    private let matches = MatchCount(labelWithString: "0")
    private let previous = MatchButton("↑") {}
    private let next = MatchButton("↓") {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        query.conversationSearch = true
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
        let items: [NSControl] = [next, previous, matches, query]
        for item in items {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        // The Windows dock reserves 6 points at each side of the counter and 3 at each side of both buttons.
        let fieldInsets = query.alignmentRectInsets
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.fieldHeight + 8),
            query.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20 + fieldInsets.left),
            query.trailingAnchor.constraint(equalTo: matches.leadingAnchor, constant: -6 - fieldInsets.right),
            matches.trailingAnchor.constraint(equalTo: previous.leadingAnchor, constant: -9),
            matches.centerYAnchor.constraint(equalTo: query.centerYAnchor),
            previous.trailingAnchor.constraint(equalTo: next.leadingAnchor, constant: -6),
            next.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -17),
            previous.widthAnchor.constraint(equalToConstant: Self.arrowWidth),
            next.widthAnchor.constraint(equalToConstant: Self.arrowWidth),
        ] + items.filter { $0 !== matches }.flatMap { control in
            [control.topAnchor.constraint(equalTo: topAnchor), control.heightAnchor.constraint(equalToConstant: Self.fieldHeight)]
        })
        matches.setContentHuggingPriority(.required, for: .horizontal)
        matches.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        query.apply(palette)
        matches.display(matches.stringValue, ink: palette.ink)
        previous.apply(palette)
        next.apply(palette)
    }

    func focus() {
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    func clear() { query.stringValue = "" }

    func tabTarget(from responder: NSResponder, reverse: Bool, reader: NSView) -> NSView? {
        guard !isHidden else { return nil }
        let focused = responder === query.currentEditor() ? query : responder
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
            invalidateIntrinsicContentSize()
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

@MainActor private final class MatchButton: AIBranchNavigationButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var handlesKeyboardActivation: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }
}
