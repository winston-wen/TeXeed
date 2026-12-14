import AppKit
import CoreText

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

@MainActor final class AIPracticePanel: NSView {
    enum Action { case confirm, retry, cancel, unlock }
    var onEdit: ((AIPracticeEdit) -> Void)?
    var draftValue: ((String, AIPracticeField) -> String?)?
    var onAttachment: ((AIPracticeEdit, String) -> Void)?
    var onAction: ((Action) -> Void)?
    var onUnlock: ((@escaping (Bool) -> Void) -> Void)?
    var onUnlockPresented: (() -> Void)?
    var onTraverse: ((AIPracticeControl, [AIPracticeControl], Int, Bool) -> Bool)?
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
    private var canEditFields = true
    private var phase: String?
    private var palette = Palette(dark: true)
    private var unlockPopup: AIPracticeUnlockPopup?
    private weak var unlockAnchor: NSView?
    private var unlockAttempt: UUID?
    private var unlockSaveAttempt: UUID?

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
            guard let self, let state, !busy, state.state == .waiting, state.canConfirm else { return }
            onAction?(.confirm)
        }
        secondaryButton.fire = { [weak self] in
            guard let self, let state, !busy, state.state == .waiting else { return }
            if let window { _ = window.makeFirstResponder(window) }
            onAction?(.cancel)
        }
    }

    required init?(coder: NSCoder) { nil }

    var replacesAnswerTime: Bool { phase != nil || state?.state == .waiting }
    var isWaitingForUnlockLayout: Bool { unlockAttempt != nil }

    func fitFooter(width: CGFloat) -> CGFloat {
        footer.fit(width: width)
    }

    func setReplyProgress(_ phase: String?, palette: Palette) {
        self.phase = phase
        if self.palette.dark != palette.dark {
            for row in rows.values { row.applyTheme(palette) }
        }
        self.palette = palette
        updateFooter()
    }

    func inlineControl(segmentId: String, field: AIPracticeField, occurrence: Int, multiline: Bool) -> AIPracticeControl {
        let position = Position(segment: segmentId, token: field.token, occurrence: occurrence)
        if let row = rows[position] {
            if row.hasMultiline == multiline { return row }
            row.removeFromSuperview()
        }
        let row = makeRow(position, field, multiline: multiline)
        apply(field, to: row, at: position)
        return row
    }

    func apply(_ snapshot: AIPracticeState, busy: Bool = false, editWaitingFields: Bool = false) {
        self.state = snapshot
        self.busy = busy
        canEditFields = !busy || editWaitingFields && snapshot.state == .waiting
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
                if inline { continue }
                let row = rows[position] ?? makeRow(position, field, multiline: field.type == "textarea")
                let existing = stack.arrangedSubviews.firstIndex(of: row)
                if existing != index {
                    if existing != nil { stack.removeArrangedSubview(row) }
                    stack.insertArrangedSubview(row, at: index)
                }
            }
            order = visible
        }
        if !snapshot.canUnlock { dismissUnlock() }
        for (position, field) in entries {
            if let row = rows[position] { apply(field, to: row, at: position) }
        }
        updateFooter()
    }

    private func apply(_ field: AIPracticeField, to row: AIPracticeControl, at position: Position) {
        let pending = field.locked ? nil : draftValue?(position.segment, field)
        row.apply(field, enabled: canEditFields, draftValue: pending)
    }

    private func makeRow(_ position: Position, _ field: AIPracticeField, multiline: Bool) -> AIPracticeControl {
        let row = AIPracticeControl(field: field, multiline: multiline)
        row.applyTheme(palette)
        let edit = AIPracticeEdit(segmentId: position.segment, type: field.type, id: field.id)
        row.onChange = { [weak self] value in
            guard let self, canEditFields else { return }
            var change = edit
            change.value = value
            if field.type == "radio" {
                for item in rows.values { item.select(group: field.id, option: value) }
            }
            onEdit?(change)
        }
        row.onAttachment = { [weak self] kind in self?.onAttachment?(edit, kind) }
        row.onTraverseChoice = { [weak self] direction, sameLine in
            self?.traverseChoice(from: position, direction: direction, sameLine: sameLine) ?? false
        }
        row.onResize = { [weak self] in self?.onResize?() }
        row.onLocked = { [weak self, weak row] in
            if let row { self?.requestUnlock(from: row.unlockTarget) }
        }
        row.onFocusUnlock = { [weak self, weak row] in
            guard let row else { return false }
            return self?.requestUnlock(from: row.unlockTarget, focusCommand: true) == true
        }
        row.onDetached = { [weak self, weak row] in
            if let self, let row, let anchor = unlockAnchor, anchor === row || anchor.isDescendant(of: row) { dismissUnlock() }
        }
        rows[position] = row
        if !inline {
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.insertArrangedSubview(row, at: max(0, stack.arrangedSubviews.count - 1))
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
        }
        return row
    }

    private func traverseChoice(from position: Position, direction: Int, sameLine: Bool) -> Bool {
        guard let index = order.firstIndex(of: position), let current = rows[position], let window = current.window else { return false }
        if let onTraverse {
            let candidates = order.lazy.filter { $0.segment == position.segment }.compactMap { self.rows[$0] }
            return onTraverse(current, Array(candidates), direction, sameLine)
        }
        let origin = current.convert(current.bounds, to: nil)
        var next = index + direction
        while order.indices.contains(next) {
            defer { next += direction }
            guard let row = rows[order[next]], row.window === window, let target = row.practiceFocusTarget else { continue }
            if sameLine {
                let box = row.convert(row.bounds, to: nil)
                guard row.choiceType == current.choiceType, row.superview === current.superview,
                      abs(box.midY - origin.midY) < 1 else { return true }
            }
            if window.makeFirstResponder(target) {
                if !target.visibleRect.contains(target.bounds) { target.scrollToVisible(target.bounds) }
                return true
            }
        }
        return sameLine
    }

    private func updateFooter() {
        guard let state else { return }
        let waiting = state.state == .waiting
        let continuing = phase != nil
        footer.isHidden = !continuing && !waiting
        let stamp = phase ?? (waiting ? "等待你确认答案" : "")
        notice.display(stamp, progress: waiting || continuing, palette: palette)
        notice.isHidden = stamp.isEmpty
        if continuing, window?.firstResponder === confirmButton { footer.focusProgress() }
        let retainsFocus = busy && waiting && !continuing && window?.firstResponder === confirmButton
        confirmButton.keepsDisabledFocus = retainsFocus
        confirmButton.isHidden = continuing || !waiting
        confirmButton.isEnabled = state.canConfirm && (!busy || retainsFocus)
        confirmButton.toolTip = state.canConfirm ? "提交这道题的答案，在本轮继续" : "请先填写或选择答案"
        secondaryButton.isHidden = continuing || !waiting
        secondaryButton.isEnabled = !busy
        footer.style(palette, showsRule: replacesAnswerTime)
    }

    @discardableResult
    private func requestUnlock(from anchor: NSView, focusCommand: Bool = false) -> Bool {
        guard state?.canUnlock == true, anchor.window != nil else { return false }
        onUnlockPresented?()
        let popup: AIPracticeUnlockPopup
        if let unlockPopup {
            popup = unlockPopup
        } else {
            popup = AIPracticeUnlockPopup()
            popup.onDismiss = { [weak self] in self?.dismissUnlock() }
            popup.dispatchAction = { [weak self] in self?.beginUnlock() }
            popup.canFocusCommand = { [weak self] in self?.busy == false }
            unlockPopup = popup
        }
        unlockAnchor = anchor
        popup.isSaving = unlockSaveAttempt != nil
        popup.isBusy = busy
        popup.open(from: anchor, palette: palette, focusCommand: focusCommand)
        return true
    }

    private func beginUnlock() {
        guard !busy, unlockSaveAttempt == nil else { return }
        if unlockAttempt != nil { dismissUnlock(); return }
        guard state?.canUnlock == true, unlockAnchor?.window != nil else { dismissUnlock(); return }
        let attempt = UUID()
        unlockAttempt = attempt
        let deferred = waitForUnlockLayout? { [weak self] succeeded in
            guard let self, unlockAttempt == attempt else { return }
            if succeeded {
                finishUnlock(attempt)
            } else {
                unlockAttempt = nil
                unlockPopup?.isWaiting = false
                unlockPopup?.display("公式排版失败，题目仍锁定", action: "解锁本轮题目", palette: palette)
            }
        } ?? false
        if deferred {
            guard unlockAttempt == attempt else { return }
            unlockPopup?.isWaiting = true
            unlockPopup?.display("正在排版，稍后解锁", action: "取消", palette: palette)
        } else {
            finishUnlock(attempt)
        }
    }

    private func finishUnlock(_ attempt: UUID) {
        guard unlockAttempt == attempt, let popup = unlockPopup else { return }
        guard state?.canUnlock == true, !busy, unlockAnchor?.window != nil, let onUnlock else {
            dismissUnlock()
            return
        }
        unlockAttempt = nil
        unlockSaveAttempt = attempt
        popup.isSaving = true
        if popup.isWaiting {
            popup.isWaiting = false
            popup.display("已锁定", action: "解锁本轮题目", palette: palette)
        }
        onUnlock { [weak self] saved in
            guard let self, unlockSaveAttempt == attempt else { return }
            unlockSaveAttempt = nil
            if saved {
                let window = unlockAnchor?.window
                dismissUnlock()
                if let window { _ = window.makeFirstResponder(window) }
            } else {
                unlockPopup?.isSaving = false
            }
        }
    }

    func dismissUnlock() {
        let popup = unlockPopup
        unlockPopup = nil
        unlockAnchor = nil
        unlockAttempt = nil
        popup?.close()
        if popup != nil { onResize?() }
    }

    func holdsUnlockTarget(in view: NSView) -> Bool {
        guard unlockPopup != nil, let anchor = unlockAnchor else { return false }
        return anchor === view || anchor.isDescendant(of: view)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if unlockAnchor?.window == nil { dismissUnlock() }
    }
}

@MainActor final class AIPracticeControl: NSView, NSTextFieldDelegate, NSTextViewDelegate, TeXeedFocusBoundary {
    var onChange: ((String) -> Void)?
    var onAttachment: ((String) -> Void)?
    var onTraverseChoice: ((_ direction: Int, _ sameLine: Bool) -> Bool)?
    var onLocked: (() -> Void)?
    var onFocusUnlock: (() -> Bool)?
    var onDetached: (() -> Void)?
    var onResize: (() -> Void)?

    private var field: AIPracticeField
    private let content = NSStackView()
    private var singleLine: AIPracticeReadOnlyField?
    private var multilineArea: AIPracticeMultiline?
    private var multilineHeight: NSLayoutConstraint?
    private var multiline: NSTextView? { multilineArea?.editor }
    private var toggle: AIPracticeChoice?
    private var picker: AIPracticeFileButton?
    private var gradeMark: AIPracticeGradeMark?
    private weak var gradeTarget: NSView?
    private var originalGradeHelp: String?
    private var palette = Palette(dark: true)
    private var enabled = true
    private var updating = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onDetached?() }
    }

    init(field: AIPracticeField, multiline: Bool = true) {
        self.field = field
        super.init(frame: .zero)
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 5
        let control: NSView
        let gradeTarget: NSView
        switch field.type {
        case "textarea" where multiline:
            let area = AIPracticeMultiline(frame: .zero)
            area.editor.delegate = self
            area.editor.onReadOnlyActivation = { [weak self] in self?.showReadOnlyPrompt() }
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
        case "text", "textarea":
            let text = AIPracticeReadOnlyField(frame: .zero)
            text.onReadOnlyActivation = { [weak self] in self?.showReadOnlyPrompt() }
            text.setAccessibilityLabel(field.id)
            text.delegate = self
            singleLine = text
            content.distribution = .fill
            control = text
            gradeTarget = text
        case "radio", "checkbox":
            let title = field.label ?? field.id
            let button = AIPracticeChoice(kind: field.type == "radio" ? .radio : .checkbox, title: title)
            button.target = self
            button.action = #selector(toggled)
            button.onTraverse = { [weak self] direction, sameLine in self?.onTraverseChoice?(direction, sameLine) ?? false }
            toggle = button
            control = button
            gradeTarget = button
        default:
            let button = AIPracticeFileButton()
            button.setAccessibilityLabel("添加附件：" + (field.label ?? field.id))
            button.onChoose = { [weak self] kind in
                guard let self, enabled, !self.field.locked else { return }
                onAttachment?(kind.rawValue)
            }
            button.onMeasureChanged = { [weak self] in self?.onResize?() }
            picker = button
            control = button
            gradeTarget = button
        }
        self.gradeTarget = gradeTarget
        originalGradeHelp = gradeTarget.accessibilityHelp()
        if hasFixedChrome || singleLine != nil {
            addSubview(control)
        } else {
            content.addArrangedSubview(control)
            control.setContentHuggingPriority(.defaultLow, for: .horizontal)
            addPinned(content, to: self)
        }
        apply(field, enabled: true)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let fieldFrame = focusFrame(in: bounds)
        let markX: CGFloat
        if let singleLine {
            singleLine.frame = fieldFrame
            markX = singleLine.frame.maxX + content.spacing
        } else if let button = fixedButton {
            button.frame = fieldFrame
            markX = button.frame.maxX + trailingButtonMargin + content.spacing
        } else { return }
        if let mark = gradeMark, !mark.isHidden {
            let size = mark.intrinsicContentSize
            mark.frame = NSRect(x: markX, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        }
    }

    func focusFrame(in row: NSRect) -> NSRect {
        if singleLine != nil {
            let height = AIPracticeReadOnlyField.fieldHeight
            return NSRect(x: row.minX, y: row.midY - height / 2, width: max(0, row.width - feedbackWidth), height: height)
        }
        if let button = fixedButton {
            let size = button.intrinsicContentSize
            return NSRect(x: row.minX + leadingButtonMargin, y: row.midY - size.height / 2, width: size.width, height: size.height)
        }
        return row
    }

    var preferredHeight: CGFloat {
        if let fixedButton { return fixedButton.intrinsicContentSize.height }
        return singleLine == nil ? ceil(max(24, fittingSize.height)) : AIPracticeReadOnlyField.fieldHeight
    }
    var preferredWidth: CGFloat {
        if singleLine != nil { return AIPracticeReadOnlyField.fieldWidth + feedbackWidth }
        if let fixedButton {
            return leadingButtonMargin + fixedButton.intrinsicContentSize.width + trailingButtonMargin + feedbackWidth
        }
        return ceil(max(85, fittingSize.width))
    }
    var hasSingleLine: Bool { singleLine != nil }
    var hasMultiline: Bool { multilineArea != nil }
    var hasFixedChrome: Bool { fixedButton != nil }
    private var fixedButton: NSButton? { (toggle as NSButton?) ?? picker }
    private var leadingButtonMargin: CGFloat { toggle == nil ? AIPracticeFileButton.margin : AIPracticeChoice.leadingMargin }
    private var trailingButtonMargin: CGFloat { toggle == nil ? AIPracticeFileButton.margin : AIPracticeChoice.trailingMargin }
    var choiceType: AIPracticeChoice.Kind? { toggle?.kind }
    var isPracticeButton: Bool { fixedButton?.isEnabled == true }
    var readingBaselineFromTop: CGFloat? {
        if hasSingleLine { return AIPracticeReadOnlyField.readingBaselineFromTop }
        if let toggle { return toggle.readingBaselineFromTop }
        return picker == nil ? nil : AIPracticeFileButton.readingBaselineFromTop
    }
    var practiceFocusTarget: NSView? {
        if let singleLine { return singleLine }
        if let multiline { return multiline }
        if let toggle, toggle.isEnabled { return toggle }
        if let picker, picker.isEnabled { return picker }
        return nil
    }

    var feedbackWidth: CGFloat {
        guard let mark = gradeMark, !mark.isHidden else { return 0 }
        return mark.intrinsicContentSize.width + content.spacing + 2
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        guard let multilineArea else { return preferredHeight }
        return multilineArea.height(forWidth: max(1, width - feedbackWidth))
    }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        singleLine?.applyTheme(palette)
        multilineArea?.applyTheme(palette)
        toggle?.applyTheme(palette)
        picker?.applyTheme(palette)
        gradeMark?.textColor = palette.practiceGrade
    }

    var unlockTarget: NSView {
        if let singleLine { return singleLine }
        if let multilineArea { return multilineArea }
        if let toggle { return toggle }
        if let picker { return picker }
        return self
    }
    override var acceptsFirstResponder: Bool { field.locked && singleLine == nil && multiline == nil }

    private func showReadOnlyPrompt() {
        if field.locked { onLocked?() }
    }

    func keyboardFocusWithinChanged(_ focused: Bool) {
        toggle?.needsDisplay = true
        guard focused, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        if let button = fixedButton, button.isEnabled, let table = button.enclosingScrollView as? AIReadingTable,
           !table.isFocusingPracticeTabStop,
           table.textView.convert(button.bounds, from: button).minX < table.documentVisibleRect.minX {
            table.scrollHorizontally(to: 0)
        }
        showReadOnlyPrompt()
    }

    func traverseTab(backward: Bool) -> Bool {
        if !backward, field.locked, onFocusUnlock?() == true { return true }
        return onTraverseChoice?(backward ? -1 : 1, false) == true
    }

    func traverseHorizontally(_ direction: Int) -> Bool {
        isPracticeButton && onTraverseChoice?(direction, true) == true
    }

    override func mouseDown(with event: NSEvent) {
        if field.locked, toggle != nil {
            _ = window?.makeFirstResponder(superview as? AIReadingTextView)
            return
        }
        if field.locked { showReadOnlyPrompt(); return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if field.locked, toggle != nil,
           event.modifierFlags.intersection([.control, .option, .command, .shift]).isEmpty {
            if (event.keyCode == 48 || event.keyCode == 49), onFocusUnlock?() == true { return }
            if event.keyCode == 123 || event.keyCode == 124 { return }
        }
        super.keyDown(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return field.locked && singleLine == nil && multiline == nil ? self : hit
    }

    func apply(_ field: AIPracticeField, enabled: Bool, draftValue: String? = nil) {
        self.field = field
        self.enabled = enabled
        updating = true
        defer { updating = false }
        let value = draftValue ?? field.value
        if let singleLine, singleLine.currentEditor() == nil { singleLine.stringValue = value }
        if let multiline, multiline.window?.firstResponder !== multiline, multiline.string != value {
            multiline.string = value
            multilineArea?.textChanged()
        }
        if let toggle {
            toggle.state = (field.type == "radio" ? value == field.option : value == "true") ? .on : .off
        }
        let editable = enabled && !field.locked
        singleLine?.isEnabled = true
        singleLine?.isEditable = editable
        multiline?.isEditable = editable
        toggle?.isEnabled = editable
        if let picker {
            picker.isEnabled = editable
            if !editable { picker.dismissPickerMenu(restoreFocus: false) }
            let purpose = field.label ?? field.id
            var title = purpose + " · 添加附件"
            if !field.attachments.isEmpty {
                title += " · \(field.locked ? "已提交" : "已选择") \(field.attachments.count) 项"
            }
            if !field.locked, let previous = field.previousAttachmentCount, previous > 0 {
                title += " · 上次提交 \(previous) 项"
            }
            if picker.title != title { picker.title = title; needsLayout = true }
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
                if hasFixedChrome || singleLine != nil { needsLayout = true }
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
        let laysOutDirectly = hasFixedChrome || singleLine != nil
        let mark: AIPracticeGradeMark
        if let gradeMark { mark = gradeMark }
        else {
            mark = AIPracticeGradeMark()
            mark.textColor = palette.practiceGrade
            mark.setContentHuggingPriority(.required, for: .horizontal)
            mark.setContentCompressionResistancePriority(.required, for: .horizontal)
            mark.isHidden = true
            if laysOutDirectly { addSubview(mark) }
            else { content.addArrangedSubview(mark) }
            if let input = content.arrangedSubviews.first {
                // The AppKit stack spaces alignment rectangles. Use the visible edges of the field and mark.
                let gap = content.spacing + input.alignmentRectInsets.right + mark.alignmentRectInsets.left
                content.setCustomSpacing(gap, after: input)
            }
            gradeMark = mark
        }
        mark.display(symbol)
        if mark.isHidden {
            if !laysOutDirectly {
                content.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 2 + mark.alignmentRectInsets.right)
            }
            mark.isHidden = false
        }
        if laysOutDirectly { needsLayout = true }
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

}

@MainActor private final class AIPracticeGradeMark: NSTextField {
    private static let pointSize: CGFloat = 15
    private static let baseline: CGFloat = 15.373333333333333
    private static let symbolFont: NSFont = {
        let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TeXeed/Fonts/WindowsUI/seguisym.ttf")
        let descriptor = path.flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor] }?.first
        return descriptor.map { CTFontCreateWithFontDescriptor($0, pointSize, nil) as NSFont }
            ?? NSFont(name: "SegoeUISymbol", size: pointSize)
            ?? NSFont(name: "ZapfDingbatsITC", size: pointSize) ?? .systemFont(ofSize: pointSize)
    }()
    private var outline: CGPath?
    private var advance: CGFloat = 0

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var firstBaselineOffsetFromTop: CGFloat { Self.baseline }
    override var intrinsicContentSize: NSSize { NSSize(width: advance, height: 19.5) }

    func display(_ symbol: String) {
        guard stringValue != symbol, var character = symbol.utf16.first else { return }
        stringValue = symbol
        let face = symbol == "✕" ? Self.symbolFont
            : CTFontCreateCopyWithAttributes(AIReadingTypography.body as CTFont, Self.pointSize, nil, nil) as NSFont
        font = face
        var glyph = CGGlyph()
        outline = CTFontGetGlyphsForCharacters(face as CTFont, &character, &glyph, 1)
            ? CTFontCreatePathForGlyph(face as CTFont, glyph, nil) : nil
        // WPF uses the reading face with synthetic bold, then quantizes the
        // glyph advances and text block to its text layout grid.
        advance = switch symbol {
        case "✓": 13.98
        case "✕": 12.553333333333333
        default: 7.453333333333333
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let outline, let textColor else { return }
        context.saveGState()
        context.translateBy(x: bounds.minX + 0.15, y: bounds.minY + firstBaselineOffsetFromTop - 0.15)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(textColor.cgColor)
        context.setStrokeColor(textColor.cgColor)
        context.setLineWidth(0.3)
        context.addPath(outline)
        context.drawPath(using: .fillStroke)
        context.restoreGState()
    }
}
