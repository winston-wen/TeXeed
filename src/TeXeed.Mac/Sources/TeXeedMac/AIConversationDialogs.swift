import AppKit

@MainActor final class AIEntriesController: NSViewController {
    private let list = NSStackView()
    private let scroll = NSScrollView()

    override func loadView() {
        let base = NSView(frame: NSRect(x: 0, y: 0, width: 410, height: 285))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        addPinned(scroll, to: base)
        let document = NSView()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 9
        list.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        addPinned(list, to: document)
        view = base
    }

    func display(title: String, entries: [Entry], empty: String) {
        _ = self.view
        for child in list.arrangedSubviews {
            list.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        list.addArrangedSubview(heading)
        if entries.isEmpty {
            let help = NSTextField(wrappingLabelWithString: empty)
            help.textColor = .secondaryLabelColor
            list.addArrangedSubview(help)
            return
        }
        for entry in entries {
            let check = AICheckBox(label: entry.name, selected: entry.selected, changed: entry.toggle)
            check.isEnabled = entry.toggle != nil
            check.lineBreakMode = .byTruncatingMiddle
            check.toolTip = entry.name
            let text = NSTextField(wrappingLabelWithString: entry.detail)
            text.textColor = .secondaryLabelColor
            text.maximumNumberOfLines = 2
            text.lineBreakMode = .byTruncatingMiddle
            text.toolTip = entry.detail
            let buttons = NSStackView()
            buttons.orientation = .horizontal
            buttons.alignment = .centerY
            buttons.spacing = 12
            for action in entry.actions {
                buttons.addArrangedSubview(ActionButton(action.name, fire: action.run))
            }
            let row = NSStackView()
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 3
            row.addArrangedSubview(check)
            check.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
            if !entry.detail.isEmpty {
                row.addArrangedSubview(text)
                text.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
            }
            if !entry.actions.isEmpty { row.addArrangedSubview(buttons) }
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -20).isActive = true
        }
    }

    struct Entry {
        let name: String
        let detail: String
        let selected: Bool
        let toggle: ((Bool) -> Void)?
        var actions: [Action] = []
    }

    struct Action {
        let name: String
        let run: () -> Void
    }
}

@MainActor private final class AICheckBox: NSButton {
    private let changed: ((Bool) -> Void)?

    init(label: String, selected: Bool, changed: ((Bool) -> Void)?) {
        self.changed = changed
        super.init(frame: .zero)
        title = label
        setButtonType(.switch)
        state = selected ? .on : .off
        target = self
        action = #selector(update)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func update() { changed?(state == .on) }
}

@MainActor final class AIAnnotationEditor: NSViewController, NSTextViewDelegate {
    private let reference: AIReference
    private var images: [AIPastedQuoteImage]
    private let editor = AICommentTextView()
    private let pictures = NSStackView()
    private let deletionStatus = NSTextField(labelWithString: "")
    private var deleteArmedAt: Date?
    private var deleteHint: Task<Void, Never>?
    private let quoteImage: NSImage?
    private let formulaPreview = NSImageView()
    private var formulaSummary: NSTextField?
    private let canDelete: Bool
    var onDone: ((String, [AIPastedQuoteImage]) -> Void)?
    var onDraft: ((String, [AIPastedQuoteImage]) -> Void)?
    var onRemove: (() -> Void)?

    init(detail: AIAnnotationDetail) {
        reference = detail.reference
        images = detail.images
        quoteImage = detail.pdfPreviewImage.flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))
        canDelete = !detail.reference.protected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let hasFormula = reference.answerAnchor?.previewKind == "formula"
        let height = (reference.summary.isEmpty ? 245.0 : 295.0) + (quoteImage == nil ? 0 : 82) + (hasFormula ? 55 : 0)
        let base = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: height))
        let title = NSTextField(labelWithString: reference.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let done = ActionButton("✓ 完成") { [weak self] in self?.finish() }
        done.toolTip = "保存并关闭浮窗\n⌘↩"
        let remove = ActionButton("删除批注", symbol: "trash") { [weak self] in self?.armOrRemove() }
        remove.isHidden = !canDelete
        let header = NSStackView(views: [title, NSView(), remove, done])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        let summary = NSTextField(wrappingLabelWithString: reference.summary)
        summary.maximumNumberOfLines = 3
        summary.textColor = .secondaryLabelColor
        summary.font = .systemFont(ofSize: 13)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        editor.string = reference.text
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 6, height: 6)
        editor.done = { [weak self] in self?.finish() }
        editor.pasteImage = { [weak self] data in self?.addImage(data) }
        editor.delegate = self
        editor.setAccessibilityLabel("批注文本")
        scroll.documentView = editor
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let layout = NSStackView()
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 8
        layout.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 9, right: 12)
        addPinned(layout, to: base)
        pictures.orientation = .vertical
        pictures.alignment = .leading
        pictures.spacing = 5
        var rows: [NSView] = [header]
        if !reference.summary.isEmpty { rows.append(summary) }
        if hasFormula {
            formulaSummary = summary
            formulaPreview.imageScaling = .scaleProportionallyDown
            formulaPreview.heightAnchor.constraint(equalToConstant: 54).isActive = true
            formulaPreview.setAccessibilityLabel(reference.answerAnchor?.previewSource ?? "所选公式")
            rows.append(formulaPreview)
        }
        if let quoteImage {
            let preview = NSImageView(image: quoteImage)
            preview.imageScaling = .scaleProportionallyDown
            preview.heightAnchor.constraint(equalToConstant: 74).isActive = true
            preview.setAccessibilityLabel("所选 PDF 区域")
            rows.append(preview)
        }
        rows += [scroll, pictures, deletionStatus]
        for row in rows {
            layout.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: layout.widthAnchor, constant: -24).isActive = true
        }
        deletionStatus.font = .systemFont(ofSize: 11)
        deletionStatus.textColor = .secondaryLabelColor
        view = base
        updatePictures()
    }

    func displayFormula(_ image: NSImage) {
        formulaPreview.image = image
        formulaSummary?.isHidden = true
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        let length = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: length, length: 0))
        view.window?.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) { onDraft?(editor.string, images) }
    var value: (String, [AIPastedQuoteImage]) { (editor.string, images) }

    private func finish() {
        deleteArmedAt = nil
        deleteHint?.cancel()
        onDone?(editor.string, images)
    }

    private func armOrRemove() {
        guard canDelete else { return }
        if let previous = deleteArmedAt, Date().timeIntervalSince(previous) < 5 {
            onRemove?()
        } else {
            deleteArmedAt = Date()
            deletionStatus.stringValue = "再点一下删除"
            deleteHint?.cancel()
            deleteHint = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, deletionStatus.stringValue == "再点一下删除" else { return }
                deletionStatus.stringValue = ""
                deleteArmedAt = nil
            }
        }
    }

    private func addImage(_ data: Data) {
        let existing = images.reduce(0) { $0 + $1.imageBase64.utf8.count }
        guard data.count <= 8_000_000, images.count < 12, existing + ((data.count + 2) / 3 * 4) <= 16_000_000 else {
            deletionStatus.stringValue = "单张图片最多 8 MB，每条批注的图片合计最多 12 MB。"
            return
        }
        images.append(.init(imageBase64: data.base64EncodedString()))
        updatePictures()
        onDraft?(editor.string, images)
    }

    private func updatePictures() {
        for child in pictures.arrangedSubviews { pictures.removeArrangedSubview(child); child.removeFromSuperview() }
        guard !images.isEmpty else { pictures.isHidden = true; return }
        pictures.isHidden = false
        var row: NSStackView?
        for (index, image) in images.enumerated() {
            if index % 6 == 0 {
                let next = NSStackView()
                next.orientation = .horizontal
                next.spacing = 8
                pictures.addArrangedSubview(next)
                row = next
            }
            if let bytes = Data(base64Encoded: image.imageBase64), let bitmap = NSImage(data: bytes) {
                let button = ActionButton("移除图片 \(index + 1)") { [weak self] in
                    guard let self, self.images.indices.contains(index) else { return }
                    self.images.remove(at: index)
                    self.updatePictures()
                    self.onDraft?(self.editor.string, self.images)
                }
                button.image = bitmap
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyDown
                button.widthAnchor.constraint(equalToConstant: 42).isActive = true
                button.heightAnchor.constraint(equalToConstant: 34).isActive = true
                row?.addArrangedSubview(button)
            }
        }
    }
}

@MainActor private final class AICommentTextView: NSTextView {
    var done: (() -> Void)?
    var pasteImage: ((Data) -> Void)?

    override func paste(_ sender: Any?) {
        if let data = aiPNG(from: .general) { pasteImage?(data) }
        else { super.paste(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           (event.keyCode == 36 || event.keyCode == 76), window?.firstResponder === self, !hasMarkedText() {
            done?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class AIConversationGraph: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private struct Item {
        let conversation: AIConversation
        let depth: Int
    }

    private let alert = NSAlert()
    private let table = NSTableView()
    private let entries: [Item]
    private let current: String

    init(notebook: AINotebook, current: String) {
        self.current = current
        let byID = Dictionary(notebook.conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var top = current
        var climbed: Set<String> = [top]
        while let parent = byID[top]?.parentConversationId, byID[parent] != nil, climbed.insert(parent).inserted { top = parent }
        var included: Set<String> = []
        var rows: [Item] = []
        func add(_ id: String, _ depth: Int) {
            guard depth < 100, included.insert(id).inserted, let item = byID[id] else { return }
            rows.append(.init(conversation: item, depth: depth))
            for child in notebook.conversations where child.parentConversationId == id { add(child.id, depth + 1) }
        }
        add(top, 0)
        entries = rows
        super.init()
        alert.messageText = "会话关系"
        alert.addButton(withTitle: "打开会话")
        alert.addButton(withTitle: "关闭")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
        scroll.hasVerticalScroller = true
        table.headerView = nil
        table.rowHeight = 28
        table.allowsEmptySelection = false
        table.delegate = self
        table.dataSource = self
        let column = NSTableColumn(identifier: .init("conversation"))
        column.width = 425
        table.addTableColumn(column)
        table.target = self
        table.doubleAction = #selector(openSelected)
        scroll.documentView = table
        alert.accessoryView = scroll
    }

    func begin(for window: NSWindow, open: @escaping (String) -> Void) {
        if let row = entries.firstIndex(where: { $0.conversation.id == current }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertFirstButtonReturn, entries.indices.contains(table.selectedRow) {
                open(entries[table.selectedRow].conversation.id)
            }
        }
    }

    @objc private func openSelected() {
        if entries.indices.contains(table.selectedRow) { alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = entries[row]
        let prefix = item.depth == 0 ? "●  " : String(repeating: "│   ", count: min(item.depth - 1, 12)) + "└→  "
        let label = NSTextField(labelWithString: prefix + item.conversation.title)
        label.font = .systemFont(ofSize: 13, weight: item.conversation.id == current ? .semibold : .regular)
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

@MainActor final class AIRevisionHistoryDialog {
    private let alert = NSAlert()
    private let chooser = NSPopUpButton()
    private let text = NSTextView()
    private let revisions: [AIRevisionRecord]
    private var delegate: AISimpleTarget?

    init(_ revisions: [AIRevisionRecord]) {
        self.revisions = revisions
        alert.messageText = "编辑历史"
        alert.addButton(withTitle: "关闭")
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        chooser.addItems(withTitles: revisions.map { record in
            let author = record.id == "original" ? "原答" : record.author == "user" ? "用户修订" : "AI 修订"
            let local = record.at.flatMap { date.date(from: $0) }.map { $0.formatted(date: .abbreviated, time: .shortened) }
            return [author, local].compactMap { $0 }.joined(separator: " · ")
        })
        chooser.selectItem(at: max(0, revisions.count - 1))
        let target = AISimpleTarget { [weak self] in self?.update() }
        delegate = target
        chooser.target = target
        chooser.action = #selector(AISimpleTarget.invoke)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 530, height: 360))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        text.isEditable = false
        text.isRichText = false
        text.font = .systemFont(ofSize: 15)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 7, height: 7)
        scroll.documentView = text
        let stack = NSStackView(views: [chooser, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        addPinned(stack, to: box)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        alert.accessoryView = box
        update()
    }

    func begin(for window: NSWindow) {
        alert.beginSheetModal(for: window) { [self] _ in _ = delegate }
    }

    private func update() {
        let index = chooser.indexOfSelectedItem
        text.string = revisions.indices.contains(index) ? revisions[index].source ?? "" : "本轮还没有已保存的修订。"
    }
}

@MainActor private final class AISimpleTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}
