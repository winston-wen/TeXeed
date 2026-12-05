import AppKit

@MainActor final class AIFollowUpQueueView: NSStackView {
    var onChange: ((AIFollowUpAction) -> Void)?
    private let heading = NSTextField(labelWithString: "待处理消息")
    private let resume = ActionButton("继续排队", fire: {})
    private let rows = AIFollowUpRows()
    private let scroll = NSScrollView()
    private var height: NSLayoutConstraint?
    private var state: AIFollowUpState?
    private var delivered: Set<String> = []
    private var editing: (id: String, input: NSTextView)?
    private var controls: [NSControl] = []
    private var isSaving = false
    private var canSteer = false
    private var dispatchingSteers: Set<String> = []
    private var acceptedSteers: Set<String> = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 9)
        setAccessibilityIdentifier("TeXeed.AI.FollowUps")
        let header = NSStackView(views: [heading, NSView(), resume])
        heading.font = .systemFont(ofSize: 12)
        heading.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingTail
        resume.fire = { [weak self] in self?.onChange?(.resume) }
        addArrangedSubview(header)
        header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10).isActive = true
        header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9).isActive = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.autoresizingMask = [.width]
        scroll.documentView = rows
        addArrangedSubview(scroll)
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10).isActive = true
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9).isActive = true
        height = scroll.heightAnchor.constraint(equalToConstant: 1)
        height?.isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let minimum = max(scroll.contentSize.width, 1)
        if abs(rows.frame.width - minimum) >= 0.5 { rows.setFrameSize(NSSize(width: minimum, height: rows.frame.height)) }
    }

    func display(_ next: AIFollowUpState?, reset: Bool) {
        if reset {
            delivered.removeAll()
            editing = nil
        }
        guard reset || next != state else { return }
        delivered.formIntersection(next?.items.map(\.id) ?? [])
        if let editing, next?.items.contains(where: { $0.id == editing.id && $0.state == "pending" }) != true { self.editing = nil }
        state = next
        render()
    }

    func accepted(_ id: String) {
        if delivered.insert(id).inserted { render() }
    }

    func setSteering(available: Bool, dispatching: Set<String>, accepted: Set<String>) {
        guard canSteer != available || dispatchingSteers != dispatching || acceptedSteers != accepted else { return }
        canSteer = available
        dispatchingSteers = dispatching
        acceptedSteers = accepted
        if state?.items.isEmpty == false { render() }
    }

    func setSaving(_ saving: Bool) {
        isSaving = saving
        for control in controls { control.isEnabled = !saving }
        resume.isEnabled = !saving
    }

    private func render() {
        let items = state?.items.filter { !delivered.contains($0.id) && !acceptedSteers.contains($0.id) } ?? []
        isHidden = items.isEmpty && state?.error == nil
        heading.stringValue = state?.error != nil ? "待处理消息无法读取" : state?.paused == true ? "待处理消息 · 已暂停" : "待处理消息"
        heading.toolTip = state?.error ?? state?.pauseReason
        resume.isHidden = state?.paused != true || !items.contains { $0.kind == "queue" && $0.state == "pending" }
        for row in rows.arrangedSubviews { rows.removeArrangedSubview(row); row.removeFromSuperview() }
        controls.removeAll(keepingCapacity: true)
        let savedY = scroll.contentView.bounds.origin.y
        for item in items {
            let row = editing?.id == item.id ? editRow(item) : messageRow(item)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        let contentHeight = max(1, rows.fittingSize.height)
        rows.setFrameSize(NSSize(width: max(scroll.contentSize.width, 1), height: contentHeight))
        height?.constant = min(150, contentHeight)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(savedY, max(0, contentHeight - 150))))
        scroll.reflectScrolledClipView(scroll.contentView)
        setSaving(isSaving)
    }

    private func messageRow(_ item: AIFollowUpItem) -> NSStackView {
        let status = item.kind == "steer" && item.state == "pending" && dispatchingSteers.contains(item.id) ? "dispatching" : item.state
        let phase = switch status {
        case "unknown": "结果未知"
        case "failed": "失败"
        case "dispatching": "发送中"
        default: "等待"
        }
        let kind = item.kind == "steer" ? "引导" : "排队"
        let prompt = item.prompt.isEmpty ? "引用与附件" : item.prompt
        let count = item.entryCount > 0 ? "  [引用/附件 \(item.entryCount)]" : ""
        let label = NSTextField(labelWithString: "\(kind) · \(phase)  \(prompt)\(count)")
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = item.error ?? item.prompt
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, NSView()])
        row.alignment = .centerY
        row.spacing = 2
        row.setAccessibilityIdentifier("TeXeed.AI.FollowUp.\(item.id)")
        if item.kind == "queue", item.state == "pending" {
            row.addArrangedSubview(action("编辑", "编辑消息文字") { [weak self] in self?.beginEdit(item) })
            row.addArrangedSubview(action("↑", "上移") { [weak self] in self?.onChange?(.move(item.id, -1)) })
            row.addArrangedSubview(action("↓", "下移") { [weak self] in self?.onChange?(.move(item.id, 1)) })
            if canSteer {
                row.addArrangedSubview(action("转为引导", "将排队消息交给当前任务") { [weak self] in self?.onChange?(.convert(item.id)) })
            }
        }
        if item.state == "unknown" || item.state == "failed" {
            let tip = item.kind == "steer" ? "将此消息作为下一轮排队发送" : "确认后再次发送"
            row.addArrangedSubview(action("重试", tip) { [weak self] in self?.onChange?(.retry(item.id)) })
        }
        if status != "dispatching", item.kind != "steer" || status != "pending" {
            row.addArrangedSubview(action("×", "删除这条待处理消息") { [weak self] in self?.onChange?(.remove(item.id)) })
        }
        return row
    }

    private func beginEdit(_ item: AIFollowUpItem) {
        let input = NSTextView()
        input.isRichText = false
        input.isVerticallyResizable = true
        input.textContainer?.widthTracksTextView = true
        input.autoresizingMask = [.width]
        input.textContainerInset = NSSize(width: 5, height: 4)
        input.string = item.prompt
        input.setAccessibilityLabel("编辑排队消息")
        editing = (item.id, input)
        render()
        window?.makeFirstResponder(input)
    }

    private func editRow(_ item: AIFollowUpItem) -> NSStackView {
        let input = NSScrollView()
        input.documentView = editing?.input
        input.hasVerticalScroller = true
        input.heightAnchor.constraint(equalToConstant: 47).isActive = true
        let cancel = action("取消", "取消消息编辑") { [weak self] in self?.editing = nil; self?.render() }
        let save = action("保存", "保存消息文字") { [weak self] in
            guard let self, let editing else { return }
            onChange?(.edit(item.id, editing.input.string))
        }
        let row = NSStackView(views: [input, cancel, save])
        row.alignment = .top
        row.spacing = 4
        return row
    }

    func finishEdit(_ id: String) {
        if editing?.id == id { editing = nil; render() }
    }

    private func action(_ title: String, _ tip: String, fire: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title, fire: fire)
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        controls.append(button)
        return button
    }
}

@MainActor private final class AIFollowUpRows: NSStackView {
    override var isFlipped: Bool { true }
}
