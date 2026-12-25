import AppKit
import CoreText

@MainActor final class AIFollowUpQueueView: NSView {
    var onChange: ((AIFollowUpAction) -> Void)?
    private let header = AIQueueDockRow()
    private let resume = AIQueueCommand("继续排队", fire: {})
    private let rows = AIQueueDocument()
    private let scroll = AIQueueScroll()
    private var state: AIFollowUpState?
    private var delivered: Set<String> = []
    private var editors: [String: AIQueueEditor] = [:]
    private var rendered: [String: Entry] = [:]
    private var rowOrder: [NSView] = []
    private var isSaving = false
    private var keyViews: [NSView] = []
    private var canSteer = false
    private var dispatchingSteers: Set<String> = []
    private var acceptedSteers: Set<String> = []
    private var palette = Palette(dark: true)
    private var headerHeight: CGFloat = 15.96
    private var totalRowsHeight: CGFloat = 0
    private let rowGap: CGFloat = 3

    private struct Entry {
        let item: AIFollowUpItem
        let converting: Bool
        let canSteer: Bool
        let row: AIQueueDockRow
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("TeXeed.AI.FollowUps")
        header.setAccessibilityIdentifier("TeXeed.AI.Queue.Header")
        resume.setAccessibilityIdentifier("TeXeed.AI.Queue.Resume")
        resume.fire = { [weak self] in self?.onChange?(.resume) }
        scroll.setAccessibilityIdentifier("TeXeed.AI.Queue.Scroll")
        scroll.drawsBackground = false
        scroll.scrollerStyle = .legacy
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        scroll.documentView = rows
        addSubview(header)
        addSubview(scroll)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        guard self.palette.dark != palette.dark else { return }
        self.palette = palette
        header.apply(palette)
        resume.apply(palette)
        for entry in rendered.values { entry.row.apply(palette) }
        for panel in editors.values { panel.apply(palette) }
        scroll.applyTheme(palette)
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: isHidden ? 0 : 11 + headerHeight + min(150, totalRowsHeight))
    }

    override func layout() {
        super.layout()
        let height = min(150, totalRowsHeight)
        // Use the lower composer guide so fractional rows do not accumulate stack rounding.
        header.frame = NSRect(x: 0, y: bounds.height - 6 - height - headerHeight, width: bounds.width, height: headerHeight)
        let list = NSRect(x: 0, y: header.frame.maxY, width: bounds.width, height: height)
        if scroll.frame != list { scroll.frame = list }
        scroll.tile()
        rows.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: totalRowsHeight)
        var y: CGFloat = 0
        for row in rowOrder {
            y += rowGap
            let height = rowHeight(row)
            let frame = NSRect(x: 0, y: y, width: rows.frame.width, height: height)
            if row.frame != frame { row.frame = frame }
            y += height
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func draw(_ dirtyRect: NSRect) {
        palette.line.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    func display(_ next: AIFollowUpState?, reset: Bool) {
        if reset {
            delivered.removeAll()
            editors.removeAll()
        }
        guard reset || next != state else { return }
        delivered.formIntersection(next?.items.map(\.id) ?? [])
        if !editors.isEmpty {
            editors = editors.filter { id, _ in next?.items.contains { $0.id == id && $0.state == "pending" } == true }
        }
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
        header.setSaving(saving)
        for panel in editors.values { panel.setSaving(saving) }
    }

    private func render() {
        let items = state?.items.filter { item in
            !delivered.contains(item.id) && !acceptedSteers.contains(item.id)
        } ?? []
        let showResume = state?.paused == true && items.contains { $0.kind == "queue" && $0.state == "pending" }
        isHidden = items.isEmpty && state?.error == nil
        headerHeight = showResume ? 21.29 : 15.96
        let title = state?.error != nil ? "待处理消息无法读取" : state?.paused == true ? "待处理消息 · 已暂停" : "待处理消息"
        let headingButtons = showResume ? [AIQueueDockRow.Button(resume, available: true, margin: 3)] : []
        header.configure(title: title, tip: state?.error ?? state?.pauseReason, buttons: headingButtons,
                         palette: palette, header: true)
        let previousOrder = rowOrder.map(ObjectIdentifier.init)
        var next: [String: Entry] = [:]
        rowOrder = items.map { item in
            if let panel = editors[item.id] { return panel }
            let converting = item.kind == "steer" && item.state == "pending" && dispatchingSteers.contains(item.id)
            let allowsSteering = canSteer && item.kind == "queue" && item.state == "pending"
            if let retained = rendered[item.id], retained.item == item,
               retained.converting == converting, retained.canSteer == allowsSteering {
                next[item.id] = retained
                return retained.row
            }
            let row = messageRow(item, converting: converting, allowsSteering: allowsSteering)
            next[item.id] = Entry(item: item, converting: converting, canSteer: allowsSteering, row: row)
            return row
        }
        rendered = next
        let order = rowOrder.map(ObjectIdentifier.init)
        let retained = Set(order)
        if order != previousOrder, Set(previousOrder) == retained,
           let focus = window?.firstResponder as? NSView, focus.isDescendant(of: rows), let window {
            _ = window.makeFirstResponder(window)
        }
        for discarded in rows.subviews where !retained.contains(ObjectIdentifier(discarded)) {
            if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: discarded), let window {
                _ = window.makeFirstResponder(window)
            }
            discarded.removeFromSuperview()
        }
        if order != previousOrder { rows.subviews = rowOrder }
        keyViews = header.keyViews + rowOrder.flatMap { row in
            (row as? AIQueueDockRow)?.keyViews ?? (row as? AIQueueEditor)?.keyViews ?? []
        }
        for view in keyViews {
            let traversal: (Bool) -> Bool = { [weak self, weak view] backwards in
                guard let self, let view else { return false }
                return traverse(from: view, backwards: backwards)
            }
            (view as? AIQueueCommand)?.tab = traversal
            (view as? AIQueueTextArea)?.tab = traversal
        }
        recalculate()
        setSaving(isSaving)
    }

    private func traverse(from view: NSView, backwards: Bool) -> Bool {
        guard let index = keyViews.firstIndex(where: { $0 === view }), let window else { return false }
        let next = backwards ? Array(keyViews.prefix(index).reversed()) : Array(keyViews.dropFirst(index + 1))
        guard let target = next.first(where: { ($0 as? NSControl)?.isEnabled != false }) else { return false }
        let changed = window.makeFirstResponder(target)
        if changed, target.isDescendant(of: rows) { _ = rows.scrollToVisible(rows.convert(target.bounds, from: target)) }
        return changed
    }

    private func recalculate() {
        totalRowsHeight = rowOrder.reduce(0) { $0 + rowGap + rowHeight($1) }
        scroll.setOverflow(totalRowsHeight > 150, palette: palette)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    private func rowHeight(_ row: NSView) -> CGFloat {
        (row as? AIQueueEditor)?.preferredHeight ?? (row as? AIQueueDockRow)?.preferredHeight ?? 19.29
    }

    private func messageRow(_ item: AIFollowUpItem, converting: Bool, allowsSteering: Bool) -> AIQueueDockRow {
        let status = converting ? "dispatching" : item.state
        let phase = switch status {
        case "unknown": "结果未知"
        case "failed": "失败"
        case "dispatching" where item.kind == "steer": "发送中"
        default: "等待"
        }
        let kind = item.kind == "steer" ? "引导" : "排队"
        let prompt = item.prompt.isEmpty ? "引用与附件" : item.prompt
        let count = item.entryCount > 0 ? "  [引用/附件 \(item.entryCount)]" : ""
        let row = AIQueueDockRow()
        row.setAccessibilityIdentifier("TeXeed.AI.FollowUp.\(item.id)")
        var buttons: [AIQueueDockRow.Button] = []
        // A WPF DockPanel consumes the right edge in this logical order.
        func add(_ title: String, _ tip: String, available: Bool = true, allowsSpace: Bool = true, fire: @escaping () -> Void) {
            let button = AIQueueCommand(title, fire: fire)
            button.allowsSpace = allowsSpace
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
            buttons.append(.init(button, available: available && status != "dispatching", margin: 2))
        }
        add("×", "删除这条待处理消息", available: item.kind != "steer" || item.state != "pending") { [weak self] in self?.onChange?(.remove(item.id)) }
        if item.state == "unknown" || item.state == "failed" {
            add("重试", item.kind == "steer" ? "将此消息作为下一轮排队发送" : "确认后再次发送", allowsSpace: false) { [weak self] in self?.onChange?(.retry(item.id)) }
        }
        if item.kind == "queue", item.state == "pending" {
            if allowsSteering {
                add("转为引导", "将排队消息交给当前任务") { [weak self] in self?.onChange?(.convert(item.id)) }
            }
            add("↓", "下移") { [weak self] in self?.onChange?(.move(item.id, 1)) }
            add("↑", "上移") { [weak self] in self?.onChange?(.move(item.id, -1)) }
            add("编辑", "编辑消息文字") { [weak self] in self?.beginEdit(item) }
        }
        row.configure(title: "\(kind) · \(phase)  \(prompt)\(count)", tip: item.error ?? item.prompt,
                      buttons: buttons, palette: palette, header: false)
        return row
    }

    private func beginEdit(_ item: AIFollowUpItem) {
        let input = AIQueueTextArea()
        let panel = AIQueueEditor(input: input, text: item.prompt, palette: palette)
        panel.save = { [weak self, weak panel, id = item.id, hasEntries = item.entryCount > 0] in
            guard let self, let panel, editors[id] === panel else { return }
            guard hasEntries || input.string.contains(where: { !$0.isWhitespace }) else { return }
            onChange?(.edit(id, input.string))
        }
        panel.onHeightChanged = { [weak self] in self?.recalculate() }
        editors[item.id] = panel
        render()
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(input)
        input.setSelectedRange(NSRange(location: 0, length: 0))
        input.scrollRangeToVisible(input.selectedRange())
    }

    func finishEdit(_ id: String) {
        if editors.removeValue(forKey: id) != nil { render() }
    }
}

@MainActor private final class AIQueueDockRow: NSView {
    @MainActor struct Button {
        let view: AIQueueCommand
        let available: Bool
        let margin: CGFloat
        let width: CGFloat
        init(_ view: AIQueueCommand, available: Bool, margin: CGFloat) {
            self.view = view
            self.available = available
            self.margin = margin
            width = AIBranchNavigationTypography.advance(view.title, size: 13) + 12
        }
    }

    var preferredHeight: CGFloat { max(19.29, label.textHeight) }
    private let label = AIQueueLabel(labelWithString: "")
    private var buttons: [Button] = []
    private var title = ""
    private var isHeader = false
    var keyViews: [NSView] { buttons.map(\.view) }
    override var isFlipped: Bool { true }

    func configure(title: String, tip: String?, buttons: [Button], palette: Palette, header: Bool) {
        self.title = title
        self.isHeader = header
        self.buttons = buttons
        for view in subviews { view.removeFromSuperview() }
        for item in buttons { addSubview(item.view) }
        addSubview(label)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.toolTip = tip
        apply(palette)
        setSaving(false)
        needsLayout = true
    }

    func apply(_ palette: Palette) {
        label.display(title, heading: isHeader, ink: isHeader ? palette.chatMuted : palette.chatInk)
        for item in buttons { item.view.apply(palette) }
        needsLayout = true
    }

    func setSaving(_ saving: Bool) {
        for item in buttons { item.view.isEnabled = item.available && !saving }
    }

    override func layout() {
        super.layout()
        var right = bounds.maxX
        for item in buttons {
            let x = right - (isHeader ? item.margin : 0) - item.width
            item.view.textBaselineFromTop = 14.027 + (bounds.height - 17.29) / 2
            item.view.frame = NSRect(x: x, y: 0, width: item.width, height: bounds.height)
            right = x - item.margin
        }
        let height: CGFloat = isHeader ? 15.96 : label.textHeight
        label.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: max(0, right), height: height)
    }
}

@MainActor private final class AIQueueLabel: NSTextField {
    private var lines: [CTLine] = []
    var textHeight: CGFloat { CGFloat(lines.count) * 17.29 }
    private var ellipsis: CTLine?
    private var baselineCorrection: CGFloat = 0
    // Same baseline for Han, Latin and symbols, independent of visible glyph bounds.
    private static let headingCenter: CGFloat = 12.948 - 15.96 / 2
    private static let messageCenter: CGFloat = 14.027 - 17.29 / 2

    func display(_ title: String, heading: Bool, ink: NSColor) {
        stringValue = title
        let size: CGFloat = heading ? 12 : 13
        func makeLine(_ text: String) -> CTLine {
            CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(text, size: size, ink: ink, emojiRole: .itemLabel))
        }
        // Only explicit breaks add rows. A CRLF is a single Swift Character.
        if !heading && title.utf8.contains(where: { $0 == 10 || $0 == 13 }) {
            lines = title.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { makeLine(String($0)) }
        } else {
            lines = [makeLine(title)]
        }
        ellipsis = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label("…", size: size, ink: ink))
        baselineCorrection = heading ? Self.headingCenter : Self.messageCenter
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.clip(to: bounds)
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        let direction: CGFloat = isFlipped ? 1 : -1
        let first = bounds.midY + direction * (baselineCorrection - CGFloat(lines.count - 1) * 17.29 / 2)
        for (index, line) in lines.enumerated() {
            let y = first + direction * CGFloat(index) * 17.29
            guard y >= dirtyRect.minY - 17.29, y <= dirtyRect.maxY + 17.29 else { continue }
            let fit = CTLineGetTypographicBounds(line, nil, nil, nil) <= bounds.width
            guard let drawn = fit ? line : CTLineCreateTruncatedLine(line, bounds.width, .end, ellipsis) else { continue }
            cg.textPosition = CGPoint(x: bounds.minX, y: y)
            CTLineDraw(drawn, cg)
        }
        cg.restoreGState()
    }
}

@MainActor private final class AIQueueDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class AIQueueScroll: AIListScroll {
    func setOverflow(_ value: Bool, palette: Palette) {
        if value, verticalScroller as? AIReadingScrollbar == nil {
            verticalScroller = AIReadingScrollbar(axis: .vertical, owner: self)
        }
        if hasVerticalScroller != value { hasVerticalScroller = value }
        applyTheme(palette)
    }

    func applyTheme(_ palette: Palette) { (verticalScroller as? AIReadingScrollbar)?.applyTheme(dark: palette.dark) }

    override func tile() {
        guard hasVerticalScroller, let rail = verticalScroller as? AIReadingScrollbar else { super.tile(); return }
        let width = max(0, bounds.width - AIReadingScrollbar.verticalWidth)
        let clip = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        if contentView.frame != clip { contentView.frame = clip }
        let frame = NSRect(x: width, y: 0, width: AIReadingScrollbar.verticalWidth, height: bounds.height)
        if rail.frame != frame { rail.frame = frame }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView {
            (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
        }
    }
}

@MainActor private final class AIQueueCommand: AIBranchNavigationButton {
    var allowsSpace = true
    override var handlesKeyboardActivation: Bool { true }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 && !allowsSpace { return }
        super.keyUp(with: event)
    }

    override func titleColor(_ palette: Palette) -> NSColor { palette.chatInk }
    var tab: ((Bool) -> Bool)?
    override var acceptsFirstResponder: Bool { isEnabled }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && !allowsSpace { return }
        if event.keyCode == 48, tab?(event.modifierFlags.contains(.shift)) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor private final class AIQueueTextArea: NSTextView {
    var tab: ((Bool) -> Bool)?
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        if !hasMarkedText() {
            switch (event.keyCode, flags) {
            case (0, .control): selectAll(nil); return
            case (36, .control), (76, .control), (53, []): return
            case (48, []), (48, .shift):
                if tab?(flags == .shift) == true { return }
            default: break
            }
        }
        super.keyDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        (enclosingScrollView as? AIComposerFieldScroll)?.focused = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        (enclosingScrollView as? AIComposerFieldScroll)?.focused = false
        return true
    }

    var contentHeightChanged: (() -> Void)?
    override func didChangeText() { super.didChangeText(); contentHeightChanged?() }
}

@MainActor private final class AIQueueEditor: NSView {
    private let input: AIQueueTextArea
    private let scroll = AIComposerFieldScroll()
    private let commit = AIQueueCommand("保存", fire: {})
    private var fieldHeight: CGFloat = 45
    private var palette: Palette
    var preferredHeight: CGFloat { fieldHeight + 33.29 }
    var keyViews: [NSView] { [input, commit] }
    var onHeightChanged: (() -> Void)?
    var save: (() -> Void)?
    override var isFlipped: Bool { true }

    init(input: AIQueueTextArea, text: String, palette: Palette) {
        self.input = input
        self.palette = palette
        super.init(frame: .zero)
        input.isRichText = false
        input.isVerticallyResizable = true
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.lineFragmentPadding = 2
        input.textContainerInset = NSSize(width: 9, height: 7)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 16.25
        style.maximumLineHeight = 16.25
        input.defaultParagraphStyle = style
        input.autoresizingMask = [.width]
        input.font = NSFont(descriptor: AIComposerTypography.font(dark: palette.dark).fontDescriptor, size: 13)
        input.string = text
        input.textStorage?.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: input.string.utf16.count))
        input.setAccessibilityLabel("编辑排队消息")
        input.contentHeightChanged = { [weak self] in self?.measure() }
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        input.focusRingType = .none
        scroll.documentView = input
        addSubview(scroll)
        addSubview(commit)
        commit.toolTip = "保存消息文字"
        commit.setAccessibilityLabel("保存消息文字")
        commit.fire = { [weak self] in self?.save?() }
        apply(palette)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ palette: Palette) {
        self.palette = palette
        input.font = NSFont(descriptor: AIComposerTypography.font(dark: palette.dark).fontDescriptor, size: 13)
        scroll.normalBorder = palette.line.cgColor
        input.selectedTextAttributes = [
            .backgroundColor: palette.practiceSelection,
            .foregroundColor: palette.practiceSelectionInk
        ]
        input.textColor = palette.chatInk
        input.backgroundColor = palette.sidebar
        input.insertionPointColor = palette.chatInk
        commit.apply(palette)
    }

    func setSaving(_ saving: Bool) {
        commit.isEnabled = !saving
        input.isEditable = !saving
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: fieldHeight)
        commit.textBaselineFromTop = 22.027
        commit.frame = NSRect(x: max(0, bounds.width - 57), y: fieldHeight, width: 54, height: 33.29)
        measure()
    }

    private func measure() {
        guard let layout = input.layoutManager, let container = input.textContainer else { return }
        layout.ensureLayout(for: container)
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        let lines = max(1, (used / 16.25).rounded())
        let next = max(45, 14 + lines * 16.25)
        let inset = NSSize(width: 9, height: (next - lines * 16.25) / 2)
        if input.textContainerInset != inset { input.textContainerInset = inset }
        if fieldHeight != next {
            fieldHeight = next
            needsLayout = true
            onHeightChanged?()
        }
    }
}
