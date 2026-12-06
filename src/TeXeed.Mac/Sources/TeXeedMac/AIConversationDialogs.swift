import AppKit

@MainActor final class AIEntriesController: NSViewController {
    private static let inset: CGFloat = 13
    private static let doneHeight: CGFloat = 33.29
    private static let titleHeight: CGFloat = 17.29
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let attachmentTitle = NSTextField(labelWithString: "附件")
    private let referenceHeading = AIItemsDisclosure("引用与批注", inset: 22.06)
    private let done = ActionButton("完成", fire: {})
    private var scrollHeight: NSLayoutConstraint!
    private var scrollInset: NSLayoutConstraint!
    private var scrollTrailingInset: NSLayoutConstraint!
    private var attachmentList = false
    private var referenceList = false
    private var referencesExpanded = true
    private var referenceRows: [String: AIInlineReferenceRow] = [:]
    private var attachmentGroups: [String: AttachmentGroup] = [:]
    private var listScope: AIAttachmentThumbnailScope?
    private var thumbnails: [String: NSImageView] = [:]
    private var thumbnailOrder: [String] = []
    private var thumbnailScope: AIAttachmentThumbnailScope?
    private var thumbnailLoading: Task<Void, Never>?
    private var isOpen = false
    private var currentTheme: Bool?
    var onDone: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    func isCompletionButton(_ button: NSButton) -> Bool { button === done }

    override func loadView() {
        let base = NSView(frame: NSRect(x: 0, y: 0, width: 430, height: 286))
        base.wantsLayer = true
        base.layer?.cornerRadius = 10
        base.layer?.borderWidth = 1
        base.layer?.masksToBounds = true
        base.setAccessibilityIdentifier("TeXeed.AI.ItemsSurface")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.setAccessibilityIdentifier("TeXeed.AI.ItemsScroll")
        attachmentTitle.font = .systemFont(ofSize: 13)
        done.font = .systemFont(ofSize: 13)
        done.fire = { [weak self] in self?.onDone?() }
        let doneRow = NSView()
        done.translatesAutoresizingMaskIntoConstraints = false
        doneRow.addSubview(done)
        NSLayoutConstraint.activate([
            doneRow.heightAnchor.constraint(equalToConstant: Self.doneHeight),
            done.trailingAnchor.constraint(equalTo: doneRow.trailingAnchor, constant: -3),
            done.topAnchor.constraint(equalTo: doneRow.topAnchor),
            done.bottomAnchor.constraint(equalTo: doneRow.bottomAnchor),
            done.widthAnchor.constraint(equalToConstant: 54)
        ])
        referenceHeading.expanded = true
        let scrollerRow = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scrollerRow.addSubview(scroll)
        scrollInset = scroll.leadingAnchor.constraint(equalTo: scrollerRow.leadingAnchor)
        scrollTrailingInset = scroll.trailingAnchor.constraint(equalTo: scrollerRow.trailingAnchor)
        NSLayoutConstraint.activate([
            scrollInset, scrollTrailingInset, scroll.topAnchor.constraint(equalTo: scrollerRow.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: scrollerRow.bottomAnchor)
        ])
        referenceHeading.fire = { [weak self] in
            guard let self else { return }
            referencesExpanded.toggle()
            scrollerRow.isHidden = !referencesExpanded
            referenceHeading.expanded = referencesExpanded
            onLayoutChange?()
        }
        let shell = NSStackView(views: [doneRow, attachmentTitle, referenceHeading, scrollerRow])
        shell.orientation = .vertical
        shell.alignment = .leading
        shell.spacing = 0
        shell.setCustomSpacing(6, after: attachmentTitle)
        shell.translatesAutoresizingMaskIntoConstraints = false
        base.addSubview(shell)
        NSLayoutConstraint.activate([
            shell.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: Self.inset),
            shell.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -Self.inset),
            shell.topAnchor.constraint(equalTo: base.topAnchor, constant: Self.inset),
            attachmentTitle.heightAnchor.constraint(equalToConstant: Self.titleHeight),
            referenceHeading.heightAnchor.constraint(equalToConstant: Self.titleHeight + 9)
        ] + [doneRow, attachmentTitle, referenceHeading, scrollerRow].map { $0.widthAnchor.constraint(equalTo: shell.widthAnchor) })
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        scrollHeight.isActive = true
        let document = NSView()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        addPinned(list, to: document)
        view = base
    }

    func applyTheme(dark: Bool) {
        guard currentTheme != dark else { return }
        currentTheme = dark
        let palette = Palette(dark: dark)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.layer?.backgroundColor = palette.panel.cgColor
        view.layer?.borderColor = palette.practiceGuide.cgColor
        attachmentTitle.textColor = palette.ink
        referenceHeading.applyTheme(palette)
        done.contentTintColor = palette.ink
        for row in referenceRows.values { row.applyTheme(dark: dark) }
        for group in attachmentGroups.values { group.rule.layer?.backgroundColor = palette.line.cgColor }
    }

    func fit(to workspace: NSSize) -> NSSize {
        let width = min(480, max(230, workspace.width - 24))
        if view.frame.width != width { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        let limit = min(260, max(40, workspace.height * 0.35))
        view.layoutSubtreeIfNeeded()
        let rows = scroll.superview?.isHidden == true ? 0 : min(limit, list.fittingSize.height)
        if scrollHeight.constant != rows { scrollHeight.constant = rows }
        let heading = attachmentList ? Self.titleHeight + 6 : referenceList ? Self.titleHeight + 9 : 0
        return NSSize(width: width, height: Self.inset * 2 + Self.doneHeight + heading + rows)
    }

    func display(scope: AIAttachmentThumbnailScope, references: [AIInlineReferenceRow.Model]? = nil, attachments: [Entry] = []) {
        _ = self.view
        if listScope != scope {
            referencesExpanded = true
            referenceHeading.expanded = true
            referenceRows.removeAll()
            attachmentGroups.removeAll()
            listScope = scope
        }
        let loadingScope = references == nil ? scope : nil
        let previousScope = self.thumbnailScope
        let previousOrigin = scroll.contentView.bounds.origin
        let previousOrder = thumbnailOrder
        let oldThumbnails = thumbnails
        let previous = loadingScope == previousScope ? oldThumbnails : [:]
        self.thumbnailScope = loadingScope
        thumbnails.removeAll(keepingCapacity: true)
        thumbnailOrder.removeAll(keepingCapacity: true)
        attachmentList = references == nil
        referenceList = references?.isEmpty == false
        attachmentTitle.isHidden = !attachmentList
        referenceHeading.isHidden = !referenceList
        referenceHeading.setLabel("引用与批注 · \(references?.count ?? 0)")
        scrollInset.constant = attachmentList ? 0 : 1
        scrollTrailingInset.constant = attachmentList ? 0 : -1
        scroll.superview?.isHidden = attachmentList ? attachments.isEmpty : !referenceList || !referencesExpanded
        defer {
            for (id, thumbnail) in oldThumbnails where thumbnails[id] !== thumbnail {
                thumbnail.image = nil
                thumbnail.isHidden = true
            }
            thumbnailLayouts = thumbnailLayouts.filter { thumbnails[$0.key] != nil }
            if isOpen, loadingScope == previousScope, previousOrigin.y != 0 {
                view.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                let bounds = NSRect(origin: previousOrigin, size: clip.bounds.size)
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                scroll.reflectScrolledClipView(clip)
            }
            if thumbnailOrder != previousOrder || loadingScope != previousScope { loadThumbnails() }
            onLayoutChange?()
        }
        let next: [NSView]
        if let references {
            attachmentGroups.removeAll()
            let retained = Set(references.map(\.reference.id))
            referenceRows = referenceRows.filter { retained.contains($0.key) }
            next = references.map { model in
                let row = referenceRows[model.reference.id] ?? AIInlineReferenceRow()
                referenceRows[model.reference.id] = row
                row.onGeometryChange = { [weak self] in self?.onLayoutChange?() }
                row.display(model, dark: currentTheme ?? true)
                if isOpen { row.startPresenting() }
                return row
            }
        } else {
            referenceRows.removeAll()
            let retained = Set(attachments.map(\.id))
            attachmentGroups = attachmentGroups.filter { retained.contains($0.key) }
            next = attachments.map { entry in
                let structure = [entry.detail] + entry.attachmentRows.map { "\($0.id):\($0.path):\($0.canPreview):\($0.isFolder)" }
                if let existing = attachmentGroups[entry.id], existing.structure == structure {
                    for (id, image) in existing.previews {
                        thumbnails[id] = image
                        thumbnailOrder.append(id)
                    }
                    existing.check.state = entry.selected ? .on : .off
                    existing.check.changed = entry.toggle
                    return existing.view
                }
                let group = attachmentGroup(entry, structure: structure, previous: previous)
                attachmentGroups[entry.id] = group
                return group.view
            }
        }
        let rowIDs = Set(next.map(ObjectIdentifier.init))
        for child in list.arrangedSubviews where !rowIDs.contains(ObjectIdentifier(child)) {
            list.removeArrangedSubview(child)
            child.removeFromSuperview()
        }
        for (index, child) in next.enumerated() {
            let current = list.arrangedSubviews
            if index < current.count && current[index] === child { continue }
            if child.superview === list { list.removeArrangedSubview(child) }
            else {
                // Drop the width constraint automatically when the row is removed.
                list.insertArrangedSubview(child, at: index)
                child.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                continue
            }
            list.insertArrangedSubview(child, at: index)
        }
    }

    func open() {
        isOpen = true
        for row in referenceRows.values { row.startPresenting() }
        loadThumbnails()
    }

    func close() {
        isOpen = false
        for row in referenceRows.values { row.stopPresenting() }
        thumbnailLoading?.cancel()
        thumbnailLoading = nil
        for (id, thumbnail) in thumbnails {
            thumbnail.image = nil
            thumbnail.isHidden = true
            if let layout = thumbnailLayouts[id] {
                layout.withImage.isActive = false
                layout.withoutImage.isActive = true
                layout.rowHeight.constant = 19.29
            }
        }
    }

    private func attachmentGroup(_ entry: Entry, structure: [String], previous: [String: NSImageView]) -> AttachmentGroup {
        let check = AICheckBox(label: "", selected: entry.selected, changed: entry.toggle)
        check.controlSize = .small
        check.setAccessibilityIdentifier("TeXeed.AI.AttachmentCheck." + entry.id)
        check.setAccessibilityLabel(entry.name)
        check.isEnabled = entry.toggle != nil
        check.widthAnchor.constraint(equalToConstant: 20).isActive = true
        check.heightAnchor.constraint(equalToConstant: 14).isActive = true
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
        var previews: [(String, NSImageView)] = []
        for file in entry.attachmentRows {
            let label = AIAttachmentPathLabel(file.path, isDirectory: file.isFolder)
            let remove = ActionButton("×", fire: file.remove)
            remove.font = .systemFont(ofSize: 13)
            remove.toolTip = "移除此附件"
            remove.setAccessibilityLabel("移除附件 " + file.path)
            let row = NSView()
            label.translatesAutoresizingMaskIntoConstraints = false
            remove.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(label)
            row.addSubview(remove)
            let rowHeight = row.heightAnchor.constraint(equalToConstant: 19.29)
            NSLayoutConstraint.activate([
                rowHeight,
                label.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                remove.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -3),
                remove.topAnchor.constraint(equalTo: row.topAnchor), remove.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                remove.widthAnchor.constraint(equalToConstant: 20.89)
            ])
            if file.canPreview {
                let (image, imageHeight) = thumbnail(for: file, reusing: previous[file.id])
                image.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(image)
                let withImage = label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8)
                let without = label.leadingAnchor.constraint(equalTo: row.leadingAnchor)
                withImage.isActive = !image.isHidden
                without.isActive = image.isHidden
                if !image.isHidden { rowHeight.constant = 36 }
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                    image.centerYAnchor.constraint(equalTo: row.centerYAnchor)
                ])
                thumbnailLayouts[file.id] = ThumbnailLayout(rowHeight: rowHeight, imageHeight: imageHeight,
                                                             withImage: withImage, withoutImage: without)
                previews.append((file.id, image))
            } else {
                label.leadingAnchor.constraint(equalTo: row.leadingAnchor).isActive = true
            }
            files.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
        }
        let group = NSView()
        for child in [check, files] {
            child.translatesAutoresizingMaskIntoConstraints = false
            group.addSubview(child)
        }
        group.setAccessibilityIdentifier("TeXeed.AI.AttachmentRow." + entry.id)
        let rule = NSView()
        rule.wantsLayer = true
        rule.layer?.backgroundColor = Palette(dark: currentTheme ?? true).line.cgColor
        rule.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(rule)
        NSLayoutConstraint.activate([
            check.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 2),
            check.topAnchor.constraint(equalTo: group.topAnchor, constant: 4),
            files.leadingAnchor.constraint(equalTo: check.trailingAnchor),
            files.trailingAnchor.constraint(equalTo: group.trailingAnchor, constant: -2),
            files.topAnchor.constraint(equalTo: check.topAnchor),
            files.bottomAnchor.constraint(equalTo: group.bottomAnchor, constant: -5),
            rule.leadingAnchor.constraint(equalTo: group.leadingAnchor), rule.trailingAnchor.constraint(equalTo: group.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: group.bottomAnchor), rule.heightAnchor.constraint(equalToConstant: 1)
        ])
        return AttachmentGroup(view: group, check: check, structure: structure, previews: previews, rule: rule)
    }

    private func thumbnail(for file: AttachmentRow, reusing existing: NSImageView?) -> (NSImageView, NSLayoutConstraint) {
        let thumbnail: NSImageView
        let height: NSLayoutConstraint
        if let existing, let previousHeight = thumbnailLayouts[file.id]?.imageHeight {
            existing.removeFromSuperview()
            thumbnail = existing
            height = previousHeight
        } else {
            thumbnail = NSImageView()
            thumbnail.imageScaling = .scaleProportionallyUpOrDown
            thumbnail.setAccessibilityLabel("图片附件：" + file.path)
            thumbnail.isHidden = true
            thumbnail.widthAnchor.constraint(equalToConstant: 36).isActive = true
            height = thumbnail.heightAnchor.constraint(equalToConstant: 36)
            height.isActive = true
        }
        thumbnails[file.id] = thumbnail
        thumbnailOrder.append(file.id)
        return (thumbnail, height)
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
                        if let layout = thumbnailLayouts[id] {
                            layout.withoutImage.isActive = false
                            layout.withImage.isActive = true
                            layout.rowHeight.constant = 36
                            layout.imageHeight.constant = min(36, max(1, 36 * CGFloat(image.height) / CGFloat(image.width)))
                        }
                    }
                    onLayoutChange?()
                } catch { return }
            }
        }
    }

    struct Entry {
        let id: String
        let name: String
        let detail: String
        let selected: Bool
        let toggle: ((Bool) -> Void)?
        var attachmentRows: [AttachmentRow] = []
    }

    struct AttachmentRow {
        let id: String
        let path: String
        let isFolder: Bool
        let canPreview: Bool
        let remove: () -> Void
    }

    private struct AttachmentGroup {
        let view: NSView
        let check: AICheckBox
        let structure: [String]
        let previews: [(String, NSImageView)]
        let rule: NSView
    }

    private struct ThumbnailLayout {
        let rowHeight: NSLayoutConstraint
        let imageHeight: NSLayoutConstraint
        let withImage: NSLayoutConstraint
        let withoutImage: NSLayoutConstraint
    }
    private var thumbnailLayouts: [String: ThumbnailLayout] = [:]
}

@MainActor final class AICheckBox: NSButton {
    var changed: ((Bool) -> Void)?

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
    override var acceptsFirstResponder: Bool { isEnabled }
    @objc private func update() { changed?(state == .on) }
}

@MainActor final class AIAnnotationEditor: NSViewController, NSTextViewDelegate {
    private let reference: AIReference
    private var images: [AIPastedQuoteImage]
    private let editor = AICommentTextView()
    private let pictures = NSStackView()
    private let deletionStatus = NSTextField(labelWithString: "")
    private weak var deleteButton: AIAnnotationDeleteButton?
    private let quoteImage: NSImage?
    private let formulaPreview = NSImageView()
    private var formulaSummary: NSTextField?
    private let canDelete: Bool
    private let answerTheme: Palette?
    private let answerNumber: Int?
    private var answerLayout: AIAnswerAnnotationLayout?
    var onDone: ((String, [AIPastedQuoteImage]) -> Void)?
    var onDraft: ((String, [AIPastedQuoteImage]) -> Void)?
    var onRemove: (() -> Void)?
    var onAnswerSize: (() -> Void)?
    var onAnswerDrag: ((NSPoint) -> Void)?
    var onAnswerDeleteHint: ((String?, NSView) -> Void)?

    init(detail: AIAnnotationDetail, answerTheme: Palette? = nil, answerNumber: Int? = nil) {
        reference = detail.reference
        images = detail.images
        quoteImage = detail.pdfPreviewImage.flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))
        canDelete = !detail.reference.protected
        self.answerTheme = answerTheme
        self.answerNumber = answerNumber
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let hasFormula = reference.answerAnchor?.previewKind == "formula"
        let isAnswer = reference.answerAnchor != nil
        let height = (reference.summary.isEmpty ? 245.0 : 295.0) + (quoteImage == nil ? 0 : 82) + (hasFormula ? 55 : 0)
        let base = AIAnnotationSurface(frame: NSRect(x: 0, y: 0, width: 420, height: height))
        let number = answerNumber ?? reference.readingNumber
        let title = NSTextField(labelWithString: (answerTheme != nil ? number.map { "#\($0) · " } ?? "" : "") + reference.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let done = ActionButton("✓ 完成") { [weak self] in self?.finish() }
        done.toolTip = "保存并关闭浮窗\nCtrl+Enter"
        let remove = AIAnnotationDeleteButton("删除批注", symbol: "trash", fire: {})
        remove.configure(answer: isAnswer)
        remove.onDelete = { [weak self] in self?.onRemove?() }
        remove.onHint = { [weak self, weak remove] message in
            guard let self else { return }
            if let remove, let onAnswerDeleteHint { onAnswerDeleteHint(message, remove) }
            else if let message { deletionStatus.stringValue = message }
            else if deletionStatus.stringValue == AIAnnotationDeleteButton.hint { deletionStatus.stringValue = "" }
        }
        deleteButton = remove
        if isAnswer { base.onPointerExit = { [weak remove] in remove?.resetConfirmation() } }
        remove.isEnabled = canDelete
        if !canDelete {
            remove.toolTip = "追问出处暂不可删除"
            remove.setAccessibilityLabel("追问出处暂不可删除")
        }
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
        if isAnswer, let answerTheme {
            editor.keepsOpenOnEscape = true
            pictures.orientation = .vertical
            pictures.alignment = .leading
            pictures.spacing = 5
            let owned = AIAnswerAnnotationLayout(editor: editor, title: title, remove: remove, done: done,
                                                  status: deletionStatus, pictures: pictures, theme: answerTheme)
            answerLayout = owned
            owned.onPreferredSize = { [weak self] in self?.onAnswerSize?() }
            owned.onMove = { [weak self] delta in self?.onAnswerDrag?(delta) }
            owned.onPointerExit = { [weak remove] in remove?.resetConfirmation() }
            view = owned
            updatePictures()
            return
        }
        let header = NSStackView(views: [title, NSView(), remove, done])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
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
        focusAnnotationText()
    }

    var answerPreferredSize: NSSize { answerLayout?.preferredSize ?? view.frame.size }
    func measureAnswerHeight() { answerLayout?.updateEditorSize() }
    func applyAnswerTheme(_ theme: Palette) { answerLayout?.applyTheme(theme) }
    func resetAnswerDeletion() { deleteButton?.resetConfirmation() }

    func focusAnnotationText() {
        let length = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: length, length: 0))
        view.window?.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        deleteButton?.resetConfirmation()
        answerLayout?.updateEditorSize()
        onDraft?(editor.string, images)
    }
    var value: (String, [AIPastedQuoteImage]) { (editor.string, images) }

    private func finish() {
        deleteButton?.resetConfirmation()
        onDone?(editor.string, images)
    }

    private func addImage(_ data: Data) {
        deleteButton?.resetConfirmation()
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
        guard !images.isEmpty else {
            pictures.isHidden = true
            answerLayout?.setPictureRows(0)
            return
        }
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
                    self.deleteButton?.resetConfirmation()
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
        answerLayout?.setPictureRows(pictures.arrangedSubviews.count)
    }
}

@MainActor private final class AIAnnotationSurface: NSView {
    var onPointerExit: (() -> Void)?
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil, onPointerExit != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseExited(with event: NSEvent) { onPointerExit?() }
}

@MainActor private final class AIAnnotationDeleteButton: ActionButton {
    static let hint = "再点一下删除"
    var onDelete: (() -> Void)?
    var onHint: ((String?) -> Void)?
    private var isAnswer = false
    private var armed = false
    private var keyActivation: TimeInterval?
    private var trackingMouse = false

    func configure(answer: Bool) {
        isAnswer = answer
        toolTip = answer ? "点击两次删除此条批注" : "双击删除此条批注"
        setAccessibilityLabel(answer ? "删除此条批注，点击或按两次回车或空格" : "删除此条批注，双击或连续按两次回车或空格")
        fire = { [weak self] in
            guard let self, isAnswer || !trackingMouse else { return }
            activate(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    func resetConfirmation() {
        keyActivation = nil
        guard armed else { return }
        armed = false
        setAccessibilityHelp(nil)
        onHint?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        keyActivation = nil
        guard isEnabled else { return }
        if !isAnswer && event.clickCount == 2 {
            onDelete?()
            return
        }
        trackingMouse = true
        defer { trackingMouse = false }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self && handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func resignFirstResponder() -> Bool {
        keyActivation = nil
        return super.resignFirstResponder()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard isEnabled, [36, 49, 76].contains(event.keyCode),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if !event.isARepeat { activate(at: event.timestamp) }
        return true
    }

    private func activate(at time: TimeInterval) {
        guard isEnabled else { return }
        if isAnswer && !armed {
            armed = true
            setAccessibilityHelp(Self.hint)
            onHint?(Self.hint)
        } else if isAnswer || keyActivation.map({ (0...NSEvent.doubleClickInterval).contains(time - $0) }) == true {
            resetConfirmation()
            onDelete?()
        } else {
            keyActivation = time
        }
    }
}

@MainActor final class AICommentTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? { TeXeedTextContextMenu.atPointer(event.locationInWindow, in: self) }
    var done: (() -> Void)?
    var pasteImage: ((Data) -> Void)?
    var didChangeFocus: ((Bool) -> Void)?
    var keepsOpenOnEscape = false

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { didChangeFocus?(true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { didChangeFocus?(false) }
        return result
    }

    override func keyDown(with event: NSEvent) {
        if keepsOpenOnEscape && event.keyCode == 53 && !hasMarkedText() { return }
        super.keyDown(with: event)
    }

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
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command || modifiers == .control,
           (event.keyCode == 36 || event.keyCode == 76), window?.firstResponder === self, !hasMarkedText() {
            if !event.isARepeat { done?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
