import AppKit

@MainActor final class AIEntriesController: NSViewController, NSPopoverDelegate {
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let attachmentHeading = NSStackView()
    private var thumbnails: [String: NSImageView] = [:]
    private var thumbnailOrder: [String] = []
    private var thumbnailScope: AIAttachmentThumbnailScope?
    private var thumbnailLoading: Task<Void, Never>?
    private var isOpen = false
    private weak var popover: NSPopover?
    private var resizeObserver: NSObjectProtocol?
    weak var attachmentAnchor: NSView?

    var popoverSize: NSSize {
        let width = attachmentAnchor.map { min(480, max(150, $0.bounds.width - 37)) } ?? 410
        return NSSize(width: width, height: 285)
    }

    deinit {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
    }

    override func loadView() {
        let base = NSView(frame: NSRect(x: 0, y: 0, width: 410, height: 285))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let title = NSTextField(labelWithString: "附件")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        attachmentHeading.orientation = .horizontal
        attachmentHeading.alignment = .centerY
        attachmentHeading.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 0, right: 10)
        attachmentHeading.addArrangedSubview(title)
        attachmentHeading.addArrangedSubview(NSView())
        attachmentHeading.addArrangedSubview(ActionButton("完成") { [weak self] in self?.popover?.close() })
        attachmentHeading.isHidden = true
        let shell = NSStackView(views: [attachmentHeading, scroll])
        shell.orientation = .vertical
        shell.alignment = .leading
        shell.spacing = 0
        addPinned(shell, to: base)
        scroll.widthAnchor.constraint(equalTo: shell.widthAnchor).isActive = true
        attachmentHeading.widthAnchor.constraint(equalTo: shell.widthAnchor).isActive = true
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

    func display(title: String, entries: [Entry], empty: String, thumbnailScope: AIAttachmentThumbnailScope? = nil) {
        _ = self.view
        let previousScope = self.thumbnailScope
        let previousOrigin = scroll.contentView.bounds.origin
        let previousOrder = thumbnailOrder
        let oldThumbnails = thumbnails
        let previous = thumbnailScope == previousScope ? oldThumbnails : [:]
        self.thumbnailScope = thumbnailScope
        thumbnails.removeAll(keepingCapacity: true)
        thumbnailOrder.removeAll(keepingCapacity: true)
        attachmentHeading.isHidden = thumbnailScope == nil
        defer {
            for (id, thumbnail) in oldThumbnails where thumbnails[id] !== thumbnail {
                thumbnail.image = nil
                thumbnail.isHidden = true
            }
            if isOpen, let thumbnailScope, thumbnailScope == previousScope, previousOrigin.y != 0 {
                view.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                let bounds = NSRect(origin: previousOrigin, size: clip.bounds.size)
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                scroll.reflectScrolledClipView(clip)
            }
            if thumbnailOrder != previousOrder || thumbnailScope != previousScope { loadThumbnails() }
        }
        for child in list.arrangedSubviews {
            list.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        if thumbnailScope == nil {
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            list.addArrangedSubview(heading)
        }
        if entries.isEmpty {
            let help = NSTextField(wrappingLabelWithString: empty)
            help.textColor = .secondaryLabelColor
            list.addArrangedSubview(help)
            return
        }
        for entry in entries {
            if !entry.attachmentRows.isEmpty {
                addAttachmentGroup(entry, previous: previous)
                continue
            }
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

    func popoverWillShow(_ notification: Notification) {
        isOpen = true
        popover = notification.object as? NSPopover
        if let attachmentAnchor {
            attachmentAnchor.postsFrameChangedNotifications = true
            resizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                                      object: attachmentAnchor, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let popover = self.popover, popover.contentSize != self.popoverSize else { return }
                    popover.contentSize = self.popoverSize
                }
            }
        }
        loadThumbnails()
    }

    func popoverWillClose(_ notification: Notification) {
        isOpen = false
        popover = nil
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        thumbnailLoading?.cancel()
        thumbnailLoading = nil
        for thumbnail in thumbnails.values {
            thumbnail.image = nil
            thumbnail.isHidden = true
        }
    }

    private func addAttachmentGroup(_ entry: Entry, previous: [String: NSImageView]) {
        let check = AICheckBox(label: "", selected: entry.selected, changed: entry.toggle)
        check.setAccessibilityLabel(entry.name)
        check.isEnabled = entry.toggle != nil
        check.setContentHuggingPriority(.required, for: .horizontal)
        check.setContentCompressionResistancePriority(.required, for: .horizontal)
        let files = NSStackView()
        files.orientation = .vertical
        files.alignment = .leading
        files.spacing = 4
        if !entry.detail.isEmpty {
            let origin = NSTextField(wrappingLabelWithString: entry.detail)
            origin.textColor = .secondaryLabelColor
            files.addArrangedSubview(origin)
            origin.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
        }
        for file in entry.attachmentRows {
            let label = AIAttachmentPathLabel(file.path, isDirectory: file.isFolder)
            let remove = ActionButton("×", fire: file.remove)
            remove.toolTip = "移除此附件"
            remove.setAccessibilityLabel("移除附件 " + file.path)
            remove.setContentHuggingPriority(.required, for: .horizontal)
            remove.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = NSStackView(views: [label, remove])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            if file.canPreview {
                row.insertArrangedSubview(thumbnail(for: file, reusing: previous[file.id]), at: 0)
            }
            files.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
        }
        let group = NSStackView(views: [check, files])
        group.orientation = .horizontal
        group.alignment = .top
        group.spacing = 8
        list.addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -20).isActive = true
    }

    private func thumbnail(for file: AttachmentRow, reusing existing: NSImageView?) -> NSImageView {
        let thumbnail: NSImageView
        if let existing {
            existing.removeFromSuperview()
            thumbnail = existing
        } else {
            thumbnail = NSImageView()
            thumbnail.imageScaling = .scaleProportionallyUpOrDown
            thumbnail.setAccessibilityLabel("图片附件：" + file.path)
            thumbnail.isHidden = true
            thumbnail.widthAnchor.constraint(equalToConstant: 36).isActive = true
            thumbnail.heightAnchor.constraint(equalToConstant: 36).isActive = true
        }
        thumbnails[file.id] = thumbnail
        thumbnailOrder.append(file.id)
        return thumbnail
    }

    private func loadThumbnails() {
        thumbnailLoading?.cancel()
        thumbnailLoading = nil
        guard isOpen, let scope = thumbnailScope else { return }
        let keys = thumbnailOrder.filter { thumbnails[$0]?.image == nil }
        guard !keys.isEmpty else { return }
        thumbnailLoading = Task { [weak self] in
            for start in stride(from: 0, to: keys.count, by: 4) {
                do {
                    try Task.checkCancellation()
                    var request = BridgeRequest("aiAttachmentThumbnails")
                    request.root = scope.root
                    request.conversationId = scope.conversationId
                    request.attachmentPreviewIds = Array(keys[start..<min(start + 4, keys.count)])
                    let sources: [AIAttachmentThumbnailSource] = try await Bridge.required(request)
                    let images = await AIAttachmentThumbnailSource.decode(sources)
                    guard !Task.isCancelled, let self, isOpen, thumbnailScope == scope else { return }
                    for (id, image) in images where thumbnails[id] != nil {
                        thumbnails[id]?.image = NSImage(cgImage: image, size: .zero)
                        thumbnails[id]?.isHidden = false
                    }
                } catch { return }
            }
        }
    }

    struct Entry {
        let name: String
        let detail: String
        let selected: Bool
        let toggle: ((Bool) -> Void)?
        var actions: [Action] = []
        var attachmentRows: [AttachmentRow] = []
    }

    struct AttachmentRow {
        let id: String
        let path: String
        let isFolder: Bool
        let canPreview: Bool
        let remove: () -> Void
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
    override func menu(for event: NSEvent) -> NSMenu? { TeXeedTextContextMenu.atPointer(event.locationInWindow, in: self) }
    var done: (() -> Void)?
    var pasteImage: ((Data) -> Void)?

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable,
           NSPasteboard.general.availableType(from: [.png, .tiff]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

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
