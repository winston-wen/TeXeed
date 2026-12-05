import AppKit

struct AIPracticeEdit: Encodable {
    let segmentId: String
    let type: String
    let id: String
    var value: String?
}

struct AIPracticeField: Decodable, Equatable {
    let type: String
    let id: String
    let token: String
    let label: String?
    let option: String?
    let start: Int?
    let value: String
    let locked: Bool
    let attachments: [String]
    let grade: String?
    let feedback: String?
}

struct AIPracticeState: Decodable, Equatable {
    struct Block: Decodable, Equatable {
        let segmentId: String
        let fields: [AIPracticeField]
    }
    enum State: String, Decodable {
        case practice, waiting, retry, finished
    }
    let state: State
    let canConfirm: Bool
    let canUnlock: Bool
    let canSubmit: Bool
    let blocks: [Block]
}

@MainActor final class AIPracticePanel: NSView {
    enum Action { case confirm, retry, cancel, unlock }
    var onEdit: ((AIPracticeEdit) -> Void)?
    var onAttachment: ((AIPracticeEdit, String) -> Void)?
    var onAction: ((Action) -> Void)?
    var onResize: (() -> Void)?
    var onStampClick: ((NSEvent) -> Void)?

    private struct Position: Hashable {
        let segment: String
        let token: String
        let occurrence: Int
    }

    private let stack = NSStackView()
    private let footer = NSStackView()
    private let notice = AIPracticeFooterStatus(frame: .zero)
    private let confirmButton = ActionButton("确认并继续", fire: {})
    private let secondaryButton = ActionButton("结束本轮", fire: {})
    private let inline: Bool
    private var rows: [Position: AIPracticeControl] = [:]
    private var order: [Position] = []
    private var state: AIPracticeState?
    private var busy = false
    private var phase: String?
    private var palette = Palette(dark: true)
    private var unlockPopover: NSPopover?

    init(inline: Bool = false) {
        self.inline = inline
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 4, right: 4)
        addPinned(stack, to: self)
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notice.setContentHuggingPriority(.required, for: .horizontal)
        notice.onStampClick = { [weak self] in self?.onStampClick?($0) }
        footer.addArrangedSubview(notice)
        footer.addArrangedSubview(confirmButton)
        footer.addArrangedSubview(secondaryButton)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
        confirmButton.fire = { [weak self] in
            guard let self, let state, !busy else { return }
            if state.state == .retry { onAction?(.retry) }
            else if state.state == .waiting && state.canConfirm { onAction?(.confirm) }
        }
        secondaryButton.fire = { [weak self] in
            guard let self, let state, !busy else { return }
            if state.state == .waiting { onAction?(.cancel) }
            else if state.canUnlock { requestUnlock(from: secondaryButton) }
        }
    }

    required init?(coder: NSCoder) { nil }

    var needsFooter: Bool { !footer.isHidden }
    var replacesAnswerTime: Bool { phase != nil || state?.state == .waiting }

    func setReplyProgress(_ phase: String?, palette: Palette) {
        self.phase = phase
        self.palette = palette
        updateFooter()
    }

    func inlineControl(segmentId: String, token: String, occurrence: Int) -> AIPracticeControl? {
        rows[Position(segment: segmentId, token: token, occurrence: occurrence)]
    }

    func apply(_ snapshot: AIPracticeState, busy: Bool = false) {
        let entries = snapshot.blocks.flatMap { block in
            var tokens: [String: Int] = [:]
            return block.fields.map { field in
                let count = tokens[field.token, default: 0]
                tokens[field.token] = count + 1
                return (Position(segment: block.segmentId, token: field.token, occurrence: count), field)
            }
        }
        let visible = entries.map { $0.0 }
        if visible != order {
            let keeping = Set(visible)
            for removed in order where !keeping.contains(removed) {
                rows.removeValue(forKey: removed)?.removeFromSuperview()
            }
            for (index, (position, field)) in entries.enumerated() {
                let row = rows[position] ?? makeRow(position, field)
                if inline { continue }
                let existing = stack.arrangedSubviews.firstIndex(of: row)
                if existing != index {
                    if existing != nil { stack.removeArrangedSubview(row) }
                    stack.insertArrangedSubview(row, at: index)
                }
            }
            order = visible
        }
        self.state = snapshot
        self.busy = busy
        for (position, field) in entries { rows[position]?.apply(field, enabled: !busy) }
        updateFooter()
    }

    private func makeRow(_ position: Position, _ field: AIPracticeField) -> AIPracticeControl {
        let row = AIPracticeControl(field: field)
        let edit = AIPracticeEdit(segmentId: position.segment, type: field.type, id: field.id)
        row.onChange = { [weak self] value in
            guard let self, !busy else { return }
            var change = edit
            change.value = value
            if field.type == "radio" {
                for item in rows.values { item.select(group: field.id, option: value) }
            }
            onEdit?(change)
        }
        row.onAttachment = { [weak self] kind in self?.onAttachment?(edit, kind) }
        row.onResize = { [weak self] in self?.onResize?() }
        row.onLocked = { [weak self, weak row] in
            if let row { self?.requestUnlock(from: row) }
        }
        rows[position] = row
        if !inline {
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.insertArrangedSubview(row, at: max(0, stack.arrangedSubviews.count - 1))
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
        }
        return row
    }

    private func updateFooter() {
        guard let state else { return }
        let waiting = state.state == .waiting
        let retry = state.state == .retry
        let continuing = phase != nil
        footer.isHidden = !continuing && !waiting && !retry && !state.canUnlock
        let stamp = phase ?? (waiting ? "等待你确认答案" : retry ? "本轮已中止" : "")
        notice.display(stamp, progress: continuing, palette: palette)
        notice.isHidden = stamp.isEmpty
        confirmButton.title = retry ? "重试继续" : "确认并继续"
        confirmButton.isHidden = continuing || (!waiting && !retry)
        confirmButton.isEnabled = !busy && (retry || state.canConfirm)
        confirmButton.toolTip = waiting ? (state.canConfirm ? "提交这道题的答案，在本轮继续" : "请先填写或选择答案") : "重试继续"
        secondaryButton.title = waiting ? "结束本轮" : "解锁后重新填写"
        secondaryButton.isHidden = continuing || (!waiting && !state.canUnlock)
        secondaryButton.isEnabled = !busy
    }

    private func requestUnlock(from anchor: NSView) {
        guard state?.canUnlock == true, !busy, anchor.window != nil else { return }
        unlockPopover?.performClose(nil)
        let popover = NSPopover()
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 210, height: 44))
        let button = ActionButton("解锁后重新填写") { [weak self, weak popover] in
            popover?.performClose(nil)
            self?.onAction?(.unlock)
        }
        addPinned(button, to: controller.view)
        popover.contentSize = controller.view.bounds.size
        popover.contentViewController = controller
        popover.behavior = .transient
        unlockPopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
}

@MainActor final class AIPracticeControl: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    var onChange: ((String) -> Void)?
    var onAttachment: ((String) -> Void)?
    var onLocked: (() -> Void)?
    var onResize: (() -> Void)?

    private var field: AIPracticeField
    private var singleLine: NSTextField?
    private var multiline: NSTextView?
    private var multilineHeight: NSLayoutConstraint?
    private var lineNumbers: AIPracticeLineNumbers?
    private var toggle: NSButton?
    private var picker: NSButton?
    private var fileLabel: NSTextField?
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private var enabled = true
    private var updating = false

    init(field: AIPracticeField) {
        self.field = field
        super.init(frame: .zero)
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 3
        addPinned(content, to: self)
        let control: NSView
        switch field.type {
        case "textarea":
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .lineBorder
            let text = NSTextView(frame: .zero)
            text.isRichText = false
            text.allowsUndo = true
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.textContainerInset = NSSize(width: 4, height: 4)
            text.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            text.delegate = self
            text.setAccessibilityLabel(field.id)
            scroll.documentView = text
            let numbers = AIPracticeLineNumbers(scroll: scroll, text: text)
            scroll.verticalRulerView = numbers
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
            let height = scroll.heightAnchor.constraint(equalToConstant: 60)
            height.isActive = true
            self.multiline = text
            self.multilineHeight = height
            self.lineNumbers = numbers
            control = scroll
        case "text":
            let text = NSTextField(string: "")
            text.usesSingleLineMode = true
            text.placeholderString = "输入答案"
            text.setAccessibilityLabel(field.id)
            text.delegate = self
            singleLine = text
            control = text
        case "radio", "checkbox":
            let title = field.label ?? field.id
            let button = field.type == "radio"
                ? NSButton(radioButtonWithTitle: title, target: self, action: #selector(toggled))
                : NSButton(checkboxWithTitle: title, target: self, action: #selector(toggled))
            toggle = button
            control = button
        default:
            let button = ActionButton(field.label ?? "添加附件") { [weak self] in self?.showPicker() }
            button.menu = pickerMenu()
            let list = NSTextField(labelWithString: "")
            list.textColor = .secondaryLabelColor
            list.lineBreakMode = .byTruncatingMiddle
            list.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [button, list])
            row.orientation = .horizontal
            row.spacing = 8
            row.alignment = .centerY
            picker = button
            fileLabel = list
            control = row
        }
        content.addArrangedSubview(control)
        if toggle == nil { control.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        feedback.textColor = .secondaryLabelColor
        feedback.font = .systemFont(ofSize: 12)
        content.addArrangedSubview(feedback)
        feedback.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        apply(field, enabled: true)
    }

    required init?(coder: NSCoder) { nil }

    var preferredHeight: CGFloat { ceil(max(24, fittingSize.height)) }
    var preferredWidth: CGFloat { ceil(max(85, fittingSize.width)) }

    override func mouseDown(with event: NSEvent) {
        if field.locked { onLocked?(); return }
        super.mouseDown(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return field.locked ? self : hit
    }

    func apply(_ field: AIPracticeField, enabled: Bool) {
        self.field = field
        self.enabled = enabled
        updating = true
        defer { updating = false }
        if let singleLine, singleLine.currentEditor() == nil { singleLine.stringValue = field.value }
        if let multiline, multiline.window?.firstResponder !== multiline, multiline.string != field.value {
            multiline.string = field.value
        }
        if let toggle {
            toggle.state = (field.type == "radio" ? field.value == field.option : field.value == "true") ? .on : .off
        }
        let editable = enabled && !field.locked
        singleLine?.isEnabled = editable
        multiline?.isEditable = editable
        toggle?.isEnabled = editable
        picker?.isEnabled = editable
        let files = field.attachments.joined(separator: "、")
        fileLabel?.stringValue = files
        fileLabel?.toolTip = files
        let mark: String
        switch field.grade {
        case "correct": mark = "正确"
        case "incorrect": mark = "有误"
        case "uncertain": mark = "待核对"
        default: mark = ""
        }
        feedback.stringValue = [mark, field.feedback ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        feedback.isHidden = feedback.stringValue.isEmpty
        updateTextArea()
    }

    func select(group: String, option: String) {
        guard field.type == "radio", field.id == group, !field.locked else { return }
        toggle?.state = field.option == option ? .on : .off
    }

    private func updateTextArea() {
        guard let text = multiline, let manager = text.layoutManager, let container = text.textContainer else { return }
        manager.ensureLayout(for: container)
        let font = text.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let lineHeight = manager.defaultLineHeight(for: font)
        let height = manager.usedRect(for: container).height
        let rows = min(8, max(3, Int(ceil(height / lineHeight)) + (text.string.hasSuffix("\n") ? 1 : 0)))
        let fit = ceil(CGFloat(rows) * lineHeight) + 11
        if multilineHeight?.constant != fit {
            multilineHeight?.constant = fit
            if !updating { onResize?() }
        }
        lineNumbers?.needsDisplay = true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !updating, enabled, !field.locked, let input = notification.object as? NSTextField else { return }
        if let editor = input.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let single = input.stringValue.replacingOccurrences(of: "[\\r\\n]+", with: " ", options: .regularExpression)
        onChange?(single)
    }

    func textDidChange(_ notification: Notification) {
        guard !updating, enabled, !field.locked, let multiline, !multiline.hasMarkedText() else { return }
        updateTextArea()
        onChange?(multiline.string)
    }

    @objc private func toggled() {
        guard !updating, enabled, !field.locked, let toggle else { return }
        onChange?(field.type == "radio" ? field.option ?? "" : toggle.state == .on ? "true" : "false")
    }

    private func showPicker() {
        guard enabled, !field.locked, let picker else { return }
        pickerMenu().popUp(positioning: nil, at: .zero, in: picker)
    }

    private func pickerMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, kind) in [("上传文件", "upload"), ("引用文件", "file"), ("引用文件夹", "directory")] {
            let item = NSMenuItem(title: title, action: #selector(chooseFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseFile(_ item: NSMenuItem) {
        if enabled, !field.locked, let kind = item.representedObject as? String { onAttachment?(kind) }
    }
}

@MainActor private final class AIPracticeLineNumbers: NSRulerView {
    private weak var text: NSTextView?

    init(scroll: NSScrollView, text: NSTextView) {
        self.text = text
        super.init(scrollView: scroll, orientation: .verticalRuler)
        ruleThickness = 23
        clientView = text
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text, let manager = text.layoutManager, let container = text.textContainer else { return }
        let source = text.string as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let lineHeight = manager.defaultLineHeight(for: text.font ?? font)
        let inset = text.textContainerOrigin.y
        let offset = text.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        var index = 0
        var number = 1
        var finalY: CGFloat = inset
        while index < source.length {
            let line = source.lineRange(for: NSRange(location: index, length: 0))
            let glyphs = manager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            let origin = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            let height = manager.boundingRect(forGlyphRange: glyphs, in: container).height
            let y = inset + origin - offset
            if y > rect.maxY { return }
            if y + lineHeight >= rect.minY {
                ("\(number)" as NSString).draw(at: NSPoint(x: 4, y: y + 2), withAttributes: attributes)
            }
            finalY = inset + origin + max(height, lineHeight)
            index = NSMaxRange(line)
            number += 1
        }
        if source.length == 0 || text.string.hasSuffix("\n") {
            ("\(number)" as NSString).draw(at: NSPoint(x: 4, y: finalY - offset + 2), withAttributes: attributes)
        }
    }
}
