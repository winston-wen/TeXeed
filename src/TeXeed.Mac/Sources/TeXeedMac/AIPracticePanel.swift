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
    let attachmentDescription: String?
    let previousAttachmentCount: Int?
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

@MainActor final class AIPracticePanel: NSView, NSPopoverDelegate {
    enum Action { case confirm, retry, cancel, unlock }
    var onEdit: ((AIPracticeEdit) -> Void)?
    var onAttachment: ((AIPracticeEdit, String) -> Void)?
    var onAction: ((Action) -> Void)?
    var onUnlockPresented: (() -> Void)?
    var waitForUnlockLayout: ((@escaping (Bool) -> Void) -> Bool)?
    var onResize: (() -> Void)?
    var onStampClick: ((NSEvent) -> Void)?

    private struct Position: Hashable {
        let segment: String
        let token: String
        let occurrence: Int
    }

    private let stack = NSStackView()
    private let footer = AIPracticeDecisionBar(frame: .zero)
    private var notice: AIPracticeFooterStatus { footer.notice }
    private var confirmButton: AIPracticeActionButton { footer.confirm }
    private var secondaryButton: AIPracticeActionButton { footer.end }
    private let inline: Bool
    private var rows: [Position: AIPracticeControl] = [:]
    private var order: [Position] = []
    private var state: AIPracticeState?
    private var busy = false
    private var phase: String?
    private var palette = Palette(dark: true)
    private var unlockPopover: NSPopover?
    private weak var unlockAnchor: NSView?
    private var unlockButton: ActionButton?
    private var unlockMessage: NSTextField?
    private var unlockAttempt: UUID?

    private final class UnlockContent: NSViewController {
        var onCancel: (() -> Void)?

        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    init(inline: Bool = false) {
        self.inline = inline
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = inline ? NSEdgeInsets() : NSEdgeInsets(top: 2, left: 0, bottom: 4, right: 4)
        addPinned(stack, to: self)
        notice.onStampClick = { [weak self] in self?.onStampClick?($0) }
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: inline ? 0 : -8).isActive = true
        confirmButton.fire = { [weak self] in
            guard let self, let state, !busy else { return }
            if state.state == .retry { activateReplyAction(.retry) }
            else if state.state == .waiting && state.canConfirm { activateReplyAction(.confirm) }
        }
        secondaryButton.fire = { [weak self] in
            guard let self, let state, !busy else { return }
            if state.state == .waiting { activateReplyAction(.cancel) }
            else if state.canUnlock { requestUnlock(from: secondaryButton) }
        }
    }

    required init?(coder: NSCoder) { nil }

    var needsFooter: Bool { !footer.isHidden }
    var replacesAnswerTime: Bool { phase != nil || state?.state == .waiting }

    private func activateReplyAction(_ action: Action) {
        if let window { _ = window.makeFirstResponder(window) }
        onAction?(action)
    }

    func fitFooter(width: CGFloat) -> CGFloat {
        let extra: CGFloat = replacesAnswerTime ? 0 : 6
        if inline {
            let insets = NSEdgeInsets(top: extra / 2, left: 0, bottom: extra / 2, right: 0)
            if stack.edgeInsets.top != insets.top { stack.edgeInsets = insets }
        }
        return footer.fit(width: width) + extra
    }

    func setReplyProgress(_ phase: String?, palette: Palette) {
        self.phase = phase
        if self.palette.dark != palette.dark {
            for row in rows.values { row.applyTheme(palette) }
        }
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
        if busy || !snapshot.canUnlock { dismissUnlock() }
        for (position, field) in entries { rows[position]?.apply(field, enabled: !busy) }
        updateFooter()
    }

    private func makeRow(_ position: Position, _ field: AIPracticeField) -> AIPracticeControl {
        let row = AIPracticeControl(field: field)
        row.applyTheme(palette)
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
        row.onDetached = { [weak self, weak row] in
            if let self, let row, unlockAnchor === row { dismissUnlock() }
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
        secondaryButton.toolTip = nil
        secondaryButton.isHidden = continuing || (!waiting && !state.canUnlock)
        secondaryButton.isEnabled = !busy
        footer.style(palette, showsRule: replacesAnswerTime)
    }

    private func requestUnlock(from anchor: NSView) {
        guard state?.canUnlock == true, !busy, anchor.window != nil else { return }
        onUnlockPresented?()
        if let popover = unlockPopover, unlockAttempt != nil {
            unlockAnchor = anchor
            if anchor.window?.isVisible == true {
                popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
            }
            return
        }
        unlockPopover?.close()
        let popover = NSPopover()
        let controller = UnlockContent()
        controller.onCancel = { [weak self] in self?.dismissUnlock() }
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 210, height: 44))
        let button = ActionButton("解锁后重新填写") { [weak self] in self?.beginUnlock() }
        addPinned(button, to: controller.view)
        popover.contentSize = controller.view.bounds.size
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        unlockPopover = popover
        unlockAnchor = anchor
        unlockButton = button
        if anchor.window?.isVisible == true {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    private func beginUnlock() {
        if unlockAttempt != nil { dismissUnlock(); return }
        guard state?.canUnlock == true, !busy, unlockAnchor?.window != nil else { dismissUnlock(); return }
        let attempt = UUID()
        unlockAttempt = attempt
        let deferred = waitForUnlockLayout? { [weak self] succeeded in
            guard let self, unlockAttempt == attempt else { return }
            if succeeded {
                finishUnlock(attempt)
            } else {
                unlockAttempt = nil
                unlockPopover?.behavior = .transient
                showUnlockMessage("公式排版失败，题目仍锁定", buttonTitle: "解锁后重新填写")
            }
        } ?? false
        if deferred {
            guard unlockAttempt == attempt else { return }
            unlockPopover?.behavior = .applicationDefined
            showUnlockMessage("正在排版，稍后解锁", buttonTitle: "取消")
        } else {
            finishUnlock(attempt)
        }
    }

    private func showUnlockMessage(_ text: String, buttonTitle: String) {
        guard let popover = unlockPopover, let content = popover.contentViewController?.view,
              let button = unlockButton else { return }
        button.title = buttonTitle
        if let unlockMessage {
            unlockMessage.stringValue = text
        } else {
            let message = NSTextField(labelWithString: text)
            message.textColor = .secondaryLabelColor
            let focused = content.window?.firstResponder === button
            button.removeFromSuperview()
            let controls = NSStackView(views: [message, button])
            controls.orientation = .horizontal
            controls.alignment = .centerY
            controls.spacing = 8
            controls.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
            addPinned(controls, to: content)
            unlockMessage = message
            popover.contentSize = NSSize(width: 290, height: 44)
            if focused { content.window?.makeFirstResponder(button) }
        }
    }

    private func finishUnlock(_ attempt: UUID) {
        guard unlockAttempt == attempt else { return }
        let available = state?.canUnlock == true && !busy && unlockAnchor?.window != nil
        dismissUnlock()
        if available { onAction?(.unlock) }
    }

    func dismissUnlock() {
        let popup = unlockPopover
        unlockPopover = nil
        unlockAnchor = nil
        unlockButton = nil
        unlockMessage = nil
        unlockAttempt = nil
        popup?.close()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === unlockPopover else { return }
        dismissUnlock()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if unlockAnchor?.window == nil { dismissUnlock() }
    }
}

@MainActor final class AIPracticeControl: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    var onChange: ((String) -> Void)?
    var onAttachment: ((String) -> Void)?
    var onLocked: (() -> Void)?
    var onDetached: (() -> Void)?
    var onResize: (() -> Void)?

    private var field: AIPracticeField
    private let content = NSStackView()
    private var singleLine: NSTextField?
    private var multilineArea: AIPracticeMultiline?
    private var multilineHeight: NSLayoutConstraint?
    private var multiline: NSTextView? { multilineArea?.editor }
    private var toggle: NSButton?
    private var picker: NSButton?
    private var gradeMark: NSTextField?
    private weak var gradeTarget: NSView?
    private var originalGradeHelp: String?
    private var palette = Palette(dark: true)
    private var enabled = true
    private var updating = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onDetached?() }
    }

    init(field: AIPracticeField) {
        self.field = field
        super.init(frame: .zero)
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 5
        let control: NSView
        let gradeTarget: NSView
        switch field.type {
        case "textarea":
            let area = AIPracticeMultiline(frame: .zero)
            area.editor.delegate = self
            area.editor.setAccessibilityLabel(field.id)
            let height = area.heightAnchor.constraint(equalToConstant: AIPracticeMultiline.minimumHeight)
            height.isActive = true
            self.multilineArea = area
            self.multilineHeight = height
            area.onResize = { [weak self] height in
                guard let self else { return }
                multilineHeight?.constant = height
                if !updating { onResize?() }
            }
            control = area
            gradeTarget = area.editor
        case "text":
            let text = NSTextField(string: "")
            text.usesSingleLineMode = true
            text.placeholderString = "输入答案"
            text.setAccessibilityLabel(field.id)
            text.delegate = self
            singleLine = text
            control = text
            gradeTarget = text
        case "radio", "checkbox":
            let title = field.label ?? field.id
            let button = field.type == "radio"
                ? NSButton(radioButtonWithTitle: title, target: self, action: #selector(toggled))
                : NSButton(checkboxWithTitle: title, target: self, action: #selector(toggled))
            toggle = button
            control = button
            gradeTarget = button
        default:
            let button = ActionButton("") { [weak self] in self?.showPicker() }
            button.setAccessibilityLabel("添加附件：" + (field.label ?? field.id))
            button.menu = pickerMenu()
            picker = button
            control = button
            gradeTarget = button
        }
        self.gradeTarget = gradeTarget
        originalGradeHelp = gradeTarget.accessibilityHelp()
        content.addArrangedSubview(control)
        if toggle == nil && picker == nil {
            control.setContentHuggingPriority(.defaultLow, for: .horizontal)
            addPinned(content, to: self)
        } else {
            content.translatesAutoresizingMaskIntoConstraints = false
            addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: leadingAnchor),
                content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                content.topAnchor.constraint(equalTo: topAnchor),
                content.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
        apply(field, enabled: true)
    }

    required init?(coder: NSCoder) { nil }

    var preferredHeight: CGFloat { ceil(max(24, fittingSize.height)) }
    var preferredWidth: CGFloat { ceil(max(85, fittingSize.width)) }
    var hasMultiline: Bool { multilineArea != nil }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard let multilineArea else { return preferredHeight }
        let reserved: CGFloat
        if let mark = gradeMark, !mark.isHidden {
            reserved = mark.fittingSize.width + content.spacing + content.edgeInsets.right - mark.alignmentRectInsets.right
        } else { reserved = 0 }
        return multilineArea.height(forWidth: max(1, width - reserved))
    }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        multilineArea?.applyTheme(palette)
        gradeMark?.textColor = palette.practiceGrade
    }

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
            multilineArea?.textChanged()
        }
        if let toggle {
            toggle.state = (field.type == "radio" ? field.value == field.option : field.value == "true") ? .on : .off
        }
        let editable = enabled && !field.locked
        singleLine?.isEnabled = editable
        multiline?.isEditable = editable
        toggle?.isEnabled = editable
        if let picker {
            picker.isEnabled = editable
            let purpose = field.label ?? field.id
            var title = purpose + " · 添加附件"
            if !field.attachments.isEmpty {
                title += " · \(field.locked ? "已提交" : "已选择") \(field.attachments.count) 项"
            }
            if !field.locked, let previous = field.previousAttachmentCount, previous > 0 {
                title += " · 上次提交 \(previous) 项"
            }
            if picker.title != title { picker.title = title }
            let description = field.attachmentDescription ?? field.attachments.joined(separator: "\n")
            let help = description.isEmpty ? purpose : purpose + "\n" + description
            if picker.toolTip != help { picker.toolTip = help }
        }
        updateGrade()
    }

    private func updateGrade() {
        guard let result = field.grade else {
            if let gradeMark, !gradeMark.isHidden {
                gradeMark.isHidden = true
                gradeMark.toolTip = nil
                gradeMark.setAccessibilityLabel(nil)
                content.edgeInsets = NSEdgeInsets()
                gradeTarget?.setAccessibilityHelp(originalGradeHelp)
            }
            return
        }
        let (symbol, label): (String, String) = switch result {
        case "correct": ("✓", "正确")
        case "incorrect": ("✕", "错误")
        default: ("?", "待核实")
        }
        let comment = field.feedback ?? ""
        let detail = "AI 判定：" + label + (comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n" + comment)
        let mark: NSTextField
        if let gradeMark { mark = gradeMark }
        else {
            mark = NSTextField(labelWithString: "")
            mark.font = .systemFont(ofSize: 15, weight: .semibold)
            mark.textColor = palette.practiceGrade
            mark.setContentHuggingPriority(.required, for: .horizontal)
            mark.setContentCompressionResistancePriority(.required, for: .horizontal)
            mark.isHidden = true
            content.addArrangedSubview(mark)
            if let input = content.arrangedSubviews.first {
                // The AppKit stack spaces alignment rectangles. Use the visible edges of the field and mark.
                let gap = content.spacing + input.alignmentRectInsets.right + mark.alignmentRectInsets.left
                content.setCustomSpacing(gap, after: input)
            }
            gradeMark = mark
        }
        mark.stringValue = symbol
        if mark.isHidden {
            content.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 2 + mark.alignmentRectInsets.right)
            mark.isHidden = false
        }
        mark.toolTip = detail
        mark.setAccessibilityLabel(detail)
        let previous = originalGradeHelp ?? ""
        let help = previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? detail : previous + "\n" + detail
        gradeTarget?.setAccessibilityHelp(help)
    }

    func select(group: String, option: String) {
        guard field.type == "radio", field.id == group, !field.locked else { return }
        toggle?.state = field.option == option ? .on : .off
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !updating, enabled, !field.locked, let input = notification.object as? NSTextField else { return }
        if let editor = input.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let single = input.stringValue.replacingOccurrences(of: "[\\r\\n]+", with: " ", options: .regularExpression)
        onChange?(single)
    }

    func textDidChange(_ notification: Notification) {
        guard !updating, enabled, !field.locked, let multiline else { return }
        multilineArea?.textChanged()
        if !multiline.hasMarkedText() { onChange?(multiline.string) }
    }

    @objc private func toggled() {
        guard !updating, enabled, !field.locked, let toggle else { return }
        onChange?(field.type == "radio" ? field.option ?? "" : toggle.state == .on ? "true" : "false")
    }

    private func showPicker() {
        guard enabled, !field.locked, let picker else { return }
        picker.menu?.popUp(positioning: nil, at: .zero, in: picker)
    }

    private func pickerMenu() -> NSMenu {
        let menu = NSMenu()
        let choices = [("上传文件", "upload", "保存所选文件的内容快照。"),
                       ("引用文件", "file", "引用文件路径，按需读取当前内容。"),
                       ("引用文件夹", "directory", "引用文件夹路径，按需读取当前内容。")]
        for (title, kind, help) in choices {
            let item = NSMenuItem(title: title, action: #selector(chooseFile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind
            item.toolTip = help
            menu.addItem(item)
        }
        return menu
    }

    @objc private func chooseFile(_ item: NSMenuItem) {
        if enabled, !field.locked, let kind = item.representedObject as? String { onAttachment?(kind) }
    }
}
