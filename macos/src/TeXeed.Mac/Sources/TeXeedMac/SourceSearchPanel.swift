import AppKit

@MainActor
final class SourceSearchPanel: NSView, NSTextFieldDelegate {
    var onQueryChange: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onReplace: ((Bool) -> Void)?
    var onClose: (() -> Void)?

    private let query = NSTextField()
    private let replacement = NSTextField()
    private let queryStatus = NSTextField(wrappingLabelWithString: "")
    private let replacementStatus = NSTextField(wrappingLabelWithString: "")
    private let replaceRows = NSStackView()
    private let toggleReplace = ActionButton("显示或隐藏替换", symbol: "chevron.right") {}
    private let previous = ActionButton("上一个匹配", symbol: "chevron.up") {}
    private let next = ActionButton("下一个匹配", symbol: "chevron.down") {}
    private let close = ActionButton("关闭查找", symbol: "xmark") {}
    private let replaceCurrent = ActionButton("替换当前") {}
    private let replaceAll = ActionButton("全部替换") {}
    private let caseOption = NSButton(checkboxWithTitle: "Aa", target: nil, action: nil)
    private let wholeWordOption = NSButton(checkboxWithTitle: "全词", target: nil, action: nil)
    private let regexOption = NSButton(checkboxWithTitle: ".*", target: nil, action: nil)

    var pattern: String { query.stringValue }
    var replacementText: String { replacement.stringValue }
    var focused: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        if responder === query.currentEditor() || responder === replacement.currentEditor() { return true }
        return responder.isDescendant(of: self)
    }
    var options: SourceSearchOptions {
        SourceSearchOptions(caseSensitive: caseOption.state == .on, wholeWords: wholeWordOption.state == .on,
                            regex: regexOption.state == .on)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityIdentifier("TeXeed.SourceSearchPanel")
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 1
        setupField(query, title: "查找")
        setupField(replacement, title: "替换为")
        replacement.toolTip = "正则模式支持 $1 和 ${name}。按 Return 替换当前匹配。"
        toggleReplace.toolTip = "显示或隐藏替换（⌘⌥H）"
        previous.toolTip = "上一个匹配（⇧⌘G）"
        next.toolTip = "下一个匹配（⌘G / Return）"
        close.toolTip = "关闭查找（Esc）"
        toggleReplace.fire = { [weak self] in
            guard let self else { return }
            setReplacementVisible(replaceRows.isHidden)
        }
        previous.fire = { [weak self] in self?.onStep?(-1) }
        next.fire = { [weak self] in self?.onStep?(1) }
        close.fire = { [weak self] in self?.onClose?() }
        replaceCurrent.fire = { [weak self] in self?.onReplace?(false) }
        replaceAll.fire = { [weak self] in self?.onReplace?(true) }
        for (button, label) in [(caseOption, "区分大小写"), (wholeWordOption, "全词匹配"), (regexOption, "正则表达式")] {
            button.font = .systemFont(ofSize: 11)
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = #selector(optionChanged)
        }

        let main = NSStackView(views: [toggleReplace, query, previous, next, close])
        main.spacing = 2
        main.alignment = .centerY
        for (button, width) in [(toggleReplace, 22.0), (previous, 23), (next, 23), (close, 24)] {
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        let optionsRow = NSStackView(views: [caseOption, wholeWordOption, regexOption])
        optionsRow.spacing = 10
        optionsRow.alignment = .centerY
        optionsRow.heightAnchor.constraint(equalToConstant: 13.75).isActive = true
        for (button, width) in [(caseOption, 27.0), (wholeWordOption, 38), (regexOption, 27)] {
            button.controlSize = .small
            button.widthAnchor.constraint(equalToConstant: width).isActive = true
            button.heightAnchor.constraint(equalToConstant: 13.75).isActive = true
        }
        optionsRow.edgeInsets = NSEdgeInsets(top: 0, left: 24, bottom: 0, right: 0)
        let actions = NSStackView(views: [replaceCurrent, replaceAll])
        actions.spacing = 6
        actions.distribution = .fillEqually
        for button in [replaceCurrent, replaceAll] { button.heightAnchor.constraint(equalToConstant: 26.25).isActive = true }
        let replacementLabel = NSTextField(labelWithString: "替换为")
        replacementLabel.font = .systemFont(ofSize: 11)
        replacementLabel.heightAnchor.constraint(equalToConstant: 13.75).isActive = true
        replaceRows.orientation = .vertical
        replaceRows.alignment = .leading
        replaceRows.spacing = 5
        for item in [replacementLabel, replacement, actions, replacementStatus] {
            replaceRows.addArrangedSubview(item)
            if item !== replacementLabel { item.widthAnchor.constraint(equalTo: replaceRows.widthAnchor).isActive = true }
        }
        replaceRows.setCustomSpacing(4, after: replacementLabel)
        replaceRows.setCustomSpacing(6, after: actions)
        for status in [queryStatus, replacementStatus] {
            status.font = .systemFont(ofSize: 11)
            status.setAccessibilityLabel("搜索状态")
            status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let column = NSStackView(views: [main, optionsRow, queryStatus, replaceRows])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 5
        column.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        column.setCustomSpacing(4, after: optionsRow)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor), column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor), column.bottomAnchor.constraint(equalTo: bottomAnchor),
            main.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -12),
            queryStatus.widthAnchor.constraint(equalTo: main.widthAnchor),
            replaceRows.widthAnchor.constraint(equalTo: main.widthAnchor)
        ])
        setQueryStatus("")
        setReplacementVisible(false)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        layer?.backgroundColor = palette.editor.cgColor
        layer?.borderColor = palette.line.cgColor
        for status in [queryStatus, replacementStatus] { status.textColor = palette.muted }
        for button in [toggleReplace, previous, next, close] { button.contentTintColor = palette.ink }
    }

    func open(replacing: Bool, selectedText: String?) {
        if let selectedText {
            query.stringValue = options.regex ? Self.escapePattern(selectedText) : selectedText
        }
        setReplacementVisible(replacing)
        window?.makeFirstResponder(query)
        query.currentEditor()?.selectAll(nil)
    }

    func focusReplacement() { window?.makeFirstResponder(replacement) }

    func setQueryStatus(_ message: String) {
        queryStatus.stringValue = message
        queryStatus.isHidden = message.isEmpty
    }

    func setReplacementStatus(_ message: String) { replacementStatus.stringValue = message }

    func resetReplacementStatus() { setReplacementStatus("仅替换当前文件 · ⌘Z 撤销") }

    func setReplacementEnabled(_ enabled: Bool) {
        replaceCurrent.isEnabled = enabled
        replaceAll.isEnabled = enabled
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        resetReplacementStatus()
        if field === query { onQueryChange?() }
    }

    func handleReturn(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let responder = window?.firstResponder as? NSTextView else { return false }
        let shifted = event.modifierFlags.contains(.shift)
        if responder === query.currentEditor() {
            onStep?(shifted ? -1 : 1)
            return true
        }
        if !shifted, responder === replacement.currentEditor() {
            onReplace?(false)
            return true
        }
        return false
    }

    @objc private func optionChanged() {
        resetReplacementStatus()
        onQueryChange?()
    }

    private static func escapePattern(_ text: String) -> String {
        // Escape the same literals accepted by the bridge's .NET regex engine.
        let special = CharacterSet(charactersIn: #"\*+?|{[()^$.# "#)
        return text.unicodeScalars.map { scalar in
            switch scalar {
            case "\t": return "\\t"
            case "\r": return "\\r"
            case "\n": return "\\n"
            case "\u{000C}": return "\\f"
            default: return (special.contains(scalar) ? "\\" : "") + String(scalar)
            }
        }.joined()
    }

    private func setupField(_ field: NSTextField, title: String) {
        field.delegate = self
        field.placeholderString = title
        field.setAccessibilityLabel(title)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    private func setReplacementVisible(_ visible: Bool) {
        replaceRows.isHidden = !visible
        toggleReplace.image = NSImage(systemSymbolName: visible ? "chevron.down" : "chevron.right",
                                      accessibilityDescription: "显示或隐藏替换")
        resetReplacementStatus()
    }
}
