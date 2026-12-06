import AppKit

@MainActor final class AIMessageSearchBar: NSStackView, NSTextFieldDelegate {
    var onQuery: ((String) -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?

    private let query = NSTextField()
    private let matches = NSTextField(labelWithString: "0")
    private let previous = ActionButton("↑") {}
    private let next = ActionButton("↓") {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 8, right: 14)
        query.placeholderString = "查找问题和回答"
        query.setAccessibilityLabel("查找当前 AI 对话")
        query.delegate = self
        matches.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        matches.alignment = .right
        matches.setAccessibilityLabel("查找结果")
        previous.toolTip = "上一个匹配"
        next.toolTip = "下一个匹配"
        previous.setAccessibilityLabel("上一个匹配")
        next.setAccessibilityLabel("下一个匹配")
        previous.fire = { [weak self] in self?.onStep?(-1) }
        next.fire = { [weak self] in self?.onStep?(1) }
        for item in [query, matches, previous, next] { addArrangedSubview(item) }
        query.setContentHuggingPriority(.defaultLow, for: .horizontal)
        matches.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        for control in [query, previous, next] { control.heightAnchor.constraint(equalToConstant: 30.25).isActive = true }
        heightAnchor.constraint(equalToConstant: 38.25).isActive = true
        update(position: 0, count: 0)
    }

    required init?(coder: NSCoder) { nil }

    func focus() {
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    func clear() { query.stringValue = "" }

    func update(position: Int, count: Int) {
        matches.stringValue = count == 0 ? "0" : "\(position + 1)/\(count)"
        previous.isEnabled = count > 0
        next.isEnabled = count > 0
    }

    func controlTextDidChange(_ notification: Notification) { onQuery?(query.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        onClose?()
        return true
    }
}
