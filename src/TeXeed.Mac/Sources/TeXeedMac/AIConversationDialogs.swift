import AppKit

@MainActor final class AIEntriesController: NSViewController {
    private static let inset: CGFloat = 13
    private static let doneHeight: CGFloat = 33.29
    private static let titleHeight: CGFloat = 17.29
    private final class EntriesList: NSStackView {
        override var acceptsFirstResponder: Bool { true }
    }
    private let list = EntriesList()
    var listFocusTarget: NSView { list }
    func isAttachmentContent(_ view: NSView) -> Bool {
        attachmentList && view.isDescendant(of: list)
    }
    func moveDisclosureFocus(in panel: NSPanel, reverse: Bool, control: Bool) -> Bool {
        if attachmentList {
            var stops: [NSView] = [done]
            if !attachmentGroups.isEmpty { stops.append(list) }
            for id in attachmentOrder {
                guard let group = attachmentGroups[id] else { continue }
                stops.append(group.check)
                stops.append(group.fileList)
                stops.append(contentsOf: group.fileButtons)
                if let pictures = group.pictures {
                    stops.append(pictures)
                    stops.append(contentsOf: pictures.arrangedSubviews.compactMap { ($0 as? AIInlineReferenceRow.CommentPicture)?.remove })
                }
            }
            let index = stops.firstIndex { $0 === panel.firstResponder } ?? (reverse ? 0 : -1)
            let target = stops[(index + (reverse ? -1 : 1) + stops.count) % stops.count]
            guard panel.makeFirstResponder(target) else { return false }
            if target !== list && target !== done { target.scrollToVisible(target.bounds) }
            return true
        }
        guard referenceList else { return false }
        if let editor = panel.firstResponder as? AICommentTextView {
            guard !editor.hasMarkedText() else { return false }
            if !control {
                editor.insertText("\t", replacementRange: editor.selectedRange())
                return true
            }
        }
        let current = panel.firstResponder as? NSView
        let rows = referencesExpanded ? list.arrangedSubviews : []
        let step = reverse ? -1 : 1
        func edge(_ index: Int) -> NSView {
            guard rows.indices.contains(index), let row = rows[index] as? AIInlineReferenceRow else {
                return reverse ? list : done
            }
            let stops = row.focusStops
            return (reverse ? stops.last : stops.first) ?? done
        }
        // Only the active row and its neighbour can contribute the next target.
        let target: NSView
        if current === done {
            target = reverse && referencesExpanded ? edge(rows.count - 1) : referenceHeading
        } else if current === referenceHeading {
            target = reverse || !referencesExpanded ? done : list
        } else if current === list {
            target = reverse ? referenceHeading : edge(0)
        } else if let current, let index = rows.firstIndex(where: { current.isDescendant(of: $0) }),
                  let row = rows[index] as? AIInlineReferenceRow {
            let stops = row.focusStops
            guard let position = stops.firstIndex(where: { $0 === current }) else { return false }
            let next = position + step
            target = stops.indices.contains(next) ? stops[next] : edge(index + step)
        } else {
            target = done
        }
        if target is AIInlineReferenceRow.Section && target.isHidden { target.isHidden = false }
        guard panel.makeFirstResponder(target) else { return false }
        if let field = target as? NSTextView, let box = field.enclosingScrollView {
            box.scrollToVisible(box.bounds)
        } else if target !== list && target !== done && target !== referenceHeading && !target.bounds.isEmpty {
            target.scrollToVisible(target.bounds)
        }
        return true
    }
    private final class ListDocument: NSView { override var isFlipped: Bool { true } }
    private let scroll = AIReferenceScroll()
    private let attachmentTitle = AIItemsLabel(labelWithString: "附件")
    private let referenceHeading = AIItemsDisclosure("引用与批注")
    private lazy var referenceHeader = referenceHeading.header(bottom: 0)
    private let done = AIItemsButton("完成", fire: {})
    private var surfaceWidth: NSLayoutConstraint!
    private var scrollHeight: NSLayoutConstraint!
    private var scrollInset: NSLayoutConstraint!
    private var scrollTrailingInset: NSLayoutConstraint!
    private var attachmentList = false
    private var referenceList = false
    private var referencesExpanded = true
    private var referenceRows: [String: AIInlineReferenceRow] = [:]
    private var attachmentOrder = [String]()
    private var attachmentGroups: [String: AttachmentGroup] = [:]
    // Both lists reuse a single clip view, but their coordinates belong to different documents.
    private var referenceOffset: CGFloat = 0
    private var attachmentOffset: CGFloat = 0
    private var listScope: AIAttachmentThumbnailScope?
    private var thumbnails: [String: NSImageView] = [:]
    private var thumbnailOrder: [String] = []
    private var thumbnailScope: AIAttachmentThumbnailScope?
    private var thumbnailLoading: Task<Void, Never>?
    private var isOpen = false
    private var currentTheme: Bool?
    var onSnapshot: ((AIInlineReferenceRow.PDFSnapshot) -> Void)?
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
        scroll.installRail()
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
        let shell = NSStackView(views: [doneRow, attachmentTitle, referenceHeader, scrollerRow])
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
            attachmentTitle.heightAnchor.constraint(equalToConstant: Self.titleHeight)
        ] + [doneRow, attachmentTitle, referenceHeader, scrollerRow].map { $0.widthAnchor.constraint(equalTo: shell.widthAnchor) })
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        scrollHeight.isActive = true
        let document = ListDocument()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        addPinned(list, to: document)
        // A snapshot's preferred aspect ratio must not resize its owning panel.
        surfaceWidth = base.widthAnchor.constraint(equalToConstant: base.frame.width)
        surfaceWidth.isActive = true
        view = base
    }

    func applyTheme(dark: Bool) {
        guard currentTheme != dark else { return }
        currentTheme = dark
        let palette = Palette(dark: dark)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.layer?.backgroundColor = palette.panel.cgColor
        view.layer?.borderColor = palette.practiceGuide.cgColor
        attachmentTitle.textColor = palette.chatInk
        referenceHeading.applyTheme(palette)
        scroll.tintRail(dark: dark)
        done.applyTheme(palette)
        for row in referenceRows.values { row.applyTheme(dark: dark) }
        for group in attachmentGroups.values {
            group.rule.layer?.backgroundColor = palette.line.cgColor
            group.origin?.setInk(palette.chatMuted)
            group.pastedTitle?.textColor = palette.chatInk
            for button in group.fileButtons { button.applyTheme(palette) }
            for case let picture as AIInlineReferenceRow.CommentPicture in group.pictures?.arrangedSubviews ?? [] {
                picture.theme(palette)
            }
        }
    }

    func fit(to workspace: NSSize) -> NSSize {
        let width = min(480, max(230, workspace.width - 24))
        _ = view
        if surfaceWidth.constant != width { surfaceWidth.constant = width }
        if view.frame.width != width { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        let limit = min(260, max(40, workspace.height * 0.35))
        // Aspect-constrained pictures need the available width. An unconstrained
        // fittingSize can shrink wide images to the height of their remove button.
        let hasPictures = attachmentList && attachmentGroups.values.contains { $0.pictures != nil }
        if hasPictures { scrollHeight.constant = limit }
        view.layoutSubtreeIfNeeded()
        let contentHeight = hasPictures ? list.frame.height : list.fittingSize.height
        let rows = scroll.superview?.isHidden == true ? 0 : min(limit, contentHeight)
        if scrollHeight.constant != rows { scrollHeight.constant = rows }
        let heading = attachmentList ? Self.titleHeight + 6 : referenceList ? Self.titleHeight + 10 : 0
        return NSSize(width: width, height: Self.inset * 2 + Self.doneHeight + heading + rows)
    }

    func display(scope: AIAttachmentThumbnailScope, references: [AIInlineReferenceRow.Model]? = nil, attachments: [Entry] = []) {
        _ = self.view
        if listScope != scope {
            referenceOffset = 0
            attachmentOffset = 0
            referencesExpanded = true
            referenceHeading.expanded = true
            scroll.contentView.scroll(to: .zero)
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
        attachmentOrder = attachments.map(\.id)
        attachmentList = references == nil
        referenceList = references?.isEmpty == false
        attachmentTitle.isHidden = !attachmentList
        referenceHeader.isHidden = !referenceList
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
                row.onSnapshot = onSnapshot
                row.onGeometryChange = { [weak self] in self?.onLayoutChange?() }
                row.display(model, dark: currentTheme ?? true)
                if isOpen { row.startPresenting() }
                return row
            }
        } else {
            referenceRows.removeAll()
            let retained = Set(attachmentOrder)
            attachmentGroups = attachmentGroups.filter { retained.contains($0.key) }
            next = attachments.map { entry in
                let structure = [entry.detail] + entry.pasted.map(\.id) + entry.attachmentRows.map { "\($0.id):\($0.path):\($0.canPreview):\($0.isFolder)" }
                if let existing = attachmentGroups[entry.id], existing.structure == structure {
                    for (id, image) in existing.previews {
                        thumbnails[id] = image
                        thumbnailOrder.append(id)
                    }
                    thumbnailOrder += entry.pasted.map(\.id)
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

    func resetContext() {
        listScope = nil
        referenceRows.removeAll()
    }

    func open() {
        isOpen = true
        let offset = attachmentList ? attachmentOffset : referenceOffset
        let clip = scroll.contentView
        if offset != clip.bounds.minY {
            view.layoutSubtreeIfNeeded()
            var target = clip.bounds
            target.origin.y = offset
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        for row in referenceRows.values { row.startPresenting() }
        loadThumbnails()
    }

    func close() {
        if isOpen, listScope != nil {
            if attachmentList { attachmentOffset = scroll.contentView.bounds.minY }
            else if referencesExpanded { referenceOffset = scroll.contentView.bounds.minY }
        }
        isOpen = false
        for row in referenceRows.values { row.stopPresenting() }
        thumbnailLoading?.cancel()
        thumbnailLoading = nil
        for group in attachmentGroups.values {
            guard let pictures = group.pictures else { continue }
            for row in pictures.arrangedSubviews {
                pictures.removeArrangedSubview(row)
                row.removeFromSuperview()
            }
        }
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
        let files = EntriesList()
        files.orientation = .vertical
        files.alignment = .leading
        files.spacing = 0
        var formOrigin: AIInlineReferenceRow.ContextLabel?
        if !entry.detail.isEmpty {
            let origin = AIInlineReferenceRow.ContextLabel(labelWithString: entry.detail)
            origin.setInk(Palette(dark: currentTheme ?? true).chatMuted)
            origin.fit(surfaceWidth.constant - 2 * Self.inset - 24)
            formOrigin = origin
            files.addArrangedSubview(origin)
            files.setCustomSpacing(4, after: origin)
            origin.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
        }
        let fileList: EntriesList
        if entry.pasted.isEmpty && entry.detail.isEmpty {
            fileList = files
        } else {
            fileList = EntriesList()
            fileList.orientation = .vertical
            fileList.alignment = .leading
            fileList.spacing = 0
            files.addArrangedSubview(fileList)
            fileList.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
            if entry.attachmentRows.isEmpty { fileList.heightAnchor.constraint(equalToConstant: 0).isActive = true }
        }
        var fileButtons = [AIItemsButton]()
        var previews: [(String, NSImageView)] = []
        for file in entry.attachmentRows {
            let label = AIAttachmentPathLabel(file.path, isDirectory: file.isFolder)
            let remove = AIItemsButton("×", fire: file.remove)
            remove.applyTheme(Palette(dark: currentTheme ?? true))
            remove.fire = { [weak remove] in
                remove?.window?.makeFirstResponder(nil)
                file.remove()
            }
            fileButtons.append(remove)
            remove.font = .systemFont(ofSize: 13)
            remove.toolTip = "移除此附件"
            remove.setAccessibilityLabel("移除附件 " + file.path)
            let row = NSView()
            row.toolTip = file.path
            label.translatesAutoresizingMaskIntoConstraints = false
            remove.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(label)
            row.addSubview(remove)
            let rowHeight = row.heightAnchor.constraint(equalToConstant: 19.29)
            NSLayoutConstraint.activate([
                rowHeight,
                label.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -AIAttachmentPathLabel.removeMargin),
                label.topAnchor.constraint(equalTo: row.topAnchor),
                label.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                remove.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -AIAttachmentPathLabel.removeMargin),
                remove.topAnchor.constraint(equalTo: row.topAnchor), remove.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                remove.widthAnchor.constraint(equalToConstant: AIAttachmentPathLabel.removeWidth)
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
            fileList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fileList.widthAnchor).isActive = true
        }
        var pastedTitle: AIItemsLabel?
        var pictures: EntriesList?
        if !entry.pasted.isEmpty {
            let title = AIItemsLabel(labelWithString: "粘贴的图片")
            title.textColor = Palette(dark: currentTheme ?? true).chatInk
            pastedTitle = title
            files.addArrangedSubview(title)
            title.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
            title.heightAnchor.constraint(equalToConstant: Self.titleHeight).isActive = true
            let stack = EntriesList()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 0
            files.addArrangedSubview(stack)
            stack.widthAnchor.constraint(equalTo: files.widthAnchor).isActive = true
            // Keep surviving rows mounted through a deletion, including their aspect constraints.
            if let old = attachmentGroups[entry.id], let container = old.pictures {
                let rows = Dictionary(uniqueKeysWithValues: zip(old.pasted.map(\.id), container.arrangedSubviews))
                for item in entry.pasted {
                    guard let row = rows[item.id] else { break }
                    container.removeArrangedSubview(row)
                    row.removeFromSuperview()
                    stack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
            }
            pictures = stack
            thumbnailOrder += entry.pasted.map(\.id)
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
        return AttachmentGroup(view: group, check: check, structure: structure, previews: previews, rule: rule, fileList: fileList, fileButtons: fileButtons, origin: formOrigin, pastedTitle: pastedTitle, pictures: pictures, pasted: entry.pasted)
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
        let loaded = Set(attachmentGroups.values.flatMap { group in
            group.pasted.prefix(group.pictures?.arrangedSubviews.count ?? 0).map(\.id)
        })
        let keys = thumbnailOrder.filter { thumbnails[$0]?.image == nil && !loaded.contains($0) }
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
                    guard !Task.isCancelled, let self, isOpen, thumbnailScope == scope else { return }
                    let images = await AIAttachmentThumbnailSource.decode(sources.filter { self.thumbnails[$0.id] != nil })
                    guard !Task.isCancelled, isOpen, thumbnailScope == scope else { return }
                    // Sources can arrive in a different order from the saved rows.
                    for group in attachmentGroups.values {
                        guard let stack = group.pictures else { continue }
                        for item in group.pasted.dropFirst(stack.arrangedSubviews.count) {
                            guard let source = sources.first(where: { $0.id == item.id }) else { break }
                            let row = AIInlineReferenceRow.CommentPicture(.init(imageBase64: source.base64 ?? ""),
                                palette: Palette(dark: currentTheme ?? true), label: "粘贴的图片")
                            row.remove.fire = { [weak row] in
                                row?.window?.makeFirstResponder(nil)
                                item.remove()
                            }
                            stack.addArrangedSubview(row)
                            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                        }
                    }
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
        var pasted: [PastedAttachment] = []
    }

    struct PastedAttachment {
        let id: String
        let remove: () -> Void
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
        let fileList: EntriesList
        let fileButtons: [AIItemsButton]
        let origin: AIInlineReferenceRow.ContextLabel?
        let pastedTitle: AIItemsLabel?
        let pictures: EntriesList?
        let pasted: [PastedAttachment]
    }

    private struct ThumbnailLayout {
        let rowHeight: NSLayoutConstraint
        let imageHeight: NSLayoutConstraint
        let withImage: NSLayoutConstraint
        let withoutImage: NSLayoutConstraint
    }
    private var thumbnailLayouts: [String: ThumbnailLayout] = [:]
}

@MainActor final class AICheckBox: NSButton, AIItemsFocusable {
    var changed: ((Bool) -> Void)?

    init(label: String, selected: Bool, changed: ((Bool) -> Void)?) {
        self.changed = changed
        super.init(frame: .zero)
        title = label
        setButtonType(.switch)
        focusRingType = .none
        state = selected ? .on : .off
        target = self
        action = #selector(update)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { .init() }
    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.45
            if !isEnabled { spacePressed = false; keyboardFocus = false }
        }
    }
    var keyboardFocus = false { didSet { needsDisplay = true } }
    private var spacePressed = false

    func handleSpace(_ event: NSEvent) {
        if event.type == .keyDown {
            if !event.isARepeat { spacePressed = isEnabled }
        } else if spacePressed {
            spacePressed = false
            if isEnabled { performClick(nil) }
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { spacePressed = false; keyboardFocus = false }
        return resigned
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        let palette = Palette(dark: effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua)
        cg.saveGState()
        defer { cg.restoreGState() }
        // Keep the six-point gap in the hit area and include it in the keyboard focus rectangle.
        let box = CGRect(x:0.5,y:0.5,width:13,height:13)
        cg.addPath(CGPath(roundedRect:box,cornerWidth:1.5,cornerHeight:1.5,transform:nil))
        cg.setLineWidth(1)
        cg.setFillColor(palette.sidebar.cgColor)
        cg.setStrokeColor(palette.practiceChoiceBorder.cgColor)
        cg.drawPath(using:.fillStroke)
        if state == .on {
            cg.setLineWidth(1.5)
            cg.setStrokeColor(palette.accent.cgColor)
            cg.move(to:CGPoint(x:3,y:7))
            cg.addLine(to:CGPoint(x:6,y:10))
            cg.addLine(to:CGPoint(x:11,y:3))
            cg.strokePath()
        }
        drawKeyboardFocus(in: cg, color: palette.chatInk)
    }
    @objc private func update() { changed?(state == .on) }
}

@MainActor final class AIAnnotationEditor: NSViewController, NSTextViewDelegate {
    private let reference: AIReference
    private var images: [AIPastedQuoteImage]
    private let editor = AICommentTextView()
    private let pictures = NSStackView()
    private let deletionStatus = NSTextField(labelWithString: "")
    private weak var deleteButton: AIAnnotationDeleteButton?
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
        canDelete = !detail.reference.protected
        self.answerTheme = answerTheme
        self.answerNumber = answerNumber
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let isAnswer = reference.answerAnchor != nil
        let number = answerNumber ?? reference.readingNumber
        let title = NSTextField(labelWithString: (answerTheme != nil ? number.map { "#\($0) · " } ?? "" : "") + reference.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let done = AIAnnotationButton("✓ 完成") { [weak self] in self?.finish() }
        done.toolTip = "保存并关闭浮窗\nCtrl+Enter"
        done.setAccessibilityLabel("保存并关闭浮窗")
        done.isAnswer = isAnswer
        let remove = AIAnnotationDeleteButton("删除批注", fire: {})
        remove.configure(answer: isAnswer)
        remove.onDelete = { [weak self] in self?.onRemove?() }
        remove.onHint = { [weak self, weak remove] message in
            guard let self else { return }
            if let remove, let onAnswerDeleteHint { onAnswerDeleteHint(message, remove) }
            else if let message { deletionStatus.stringValue = message }
            else if deletionStatus.stringValue == AIAnnotationDeleteButton.hint { deletionStatus.stringValue = "" }
        }
        deleteButton = remove
        remove.isEnabled = canDelete
        if !canDelete {
            remove.toolTip = "追问出处暂不可删除"
            remove.setAccessibilityLabel("追问出处暂不可删除")
        }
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
        editor.keepsOpenOnEscape = true
        pictures.orientation = .vertical
        pictures.alignment = .leading
        pictures.spacing = 5
        let owned = AIAnswerAnnotationLayout(editor: editor, title: title, remove: remove, done: done,
                                             status: deletionStatus, pictures: pictures,
                                             theme: answerTheme ?? Palette(dark: false), source: !reference.sources.isEmpty)
        answerLayout = owned
        owned.onPreferredSize = { [weak self] in self?.onAnswerSize?() }
        if isAnswer {
            owned.onMove = { [weak self] delta in self?.onAnswerDrag?(delta) }
            owned.onPointerExit = { [weak remove] in remove?.resetConfirmation() }
        }
        view = owned
        updatePictures()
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
        guard data.count <= 8 * 1024 * 1024, existing + data.count * 4 / 3 <= 16 * 1024 * 1024 else {
            deletionStatus.stringValue = "单张图片最多 8 MB，一条批注的图片合计最多约 12 MB。"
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

@MainActor class AIAnnotationButton: ActionButton {
    var isAnswer = false
    private var hoverColor = NSColor.clear
    private var hovered = false
    private var pointerArea: NSTrackingArea?
    private var caption: NSAttributedString?
    var deletes: Bool { false }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var handlesKeyboardActivation: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
    override var isFlipped: Bool { true }

    func apply(_ palette: Palette, source: Bool) {
        hoverColor = palette.composerChoiceHover
        contentTintColor = palette.ink
        if !deletes {
            caption = source
                ? NSAttributedString(string: "完成", attributes: [.font: AIComposerTypography.font(dark: palette.dark),
                                                               .foregroundColor: palette.ink])
                : AIBranchNavigationTypography.label("完成", size: 13, ink: palette.ink)
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: isAnswer ? .arrow : .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(!isEnabled ? 0.4 : cell?.isHighlighted == true ? 0.7 : 1)
        if hovered && isEnabled {
            hoverColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let icon = iconPath
        context.setStrokeColor((contentTintColor ?? NSColor.labelColor).cgColor)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setLineWidth(1.5)
        context.saveGState()
        context.translateBy(x: iconOrigin.x, y: iconOrigin.y)
        context.addPath(icon)
        context.strokePath()
        context.restoreGState()
        if let caption {
            caption.draw(at: NSPoint(x: 23, y: bounds.midY - caption.size().height / 2))
        }
    }

    var iconPath: CGPath { deletes ? Self.trash : Self.check }
    var iconOrigin: CGPoint {
        CGPoint(x: deletes ? bounds.midX - 14.1875 / 2 : 5, y: bounds.midY - (deletes ? 8 : 10.875 / 2))
    }

    // Stretch the WPF centerlines uniformly inside the stroke inset.
    private static func icon(_ parts: [[CGPoint]], scale: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: 0.75, ty: 0.75)
        for part in parts { path.addLines(between: part, transform: transform) }
        return path
    }
    private static let check = icon([[.init(x: 0, y: 5), .init(x: 4, y: 9), .init(x: 12, y: 0)]], scale: 12.5 / 12)
    private static let trash = icon([
        [.init(x: 0, y: 3), .init(x: 14, y: 3)],
        [.init(x: 4, y: 3), .init(x: 4, y: 0), .init(x: 10, y: 0), .init(x: 10, y: 3)],
        [.init(x: 2, y: 3), .init(x: 3, y: 16), .init(x: 11, y: 16), .init(x: 12, y: 3)],
        [.init(x: 5, y: 6), .init(x: 5, y: 13)], [.init(x: 9, y: 6), .init(x: 9, y: 13)]
    ], scale: 14.5 / 16)
}

@MainActor private final class AIAnnotationDeleteButton: AIAnnotationButton {
    override var deletes: Bool { true }
    static let hint = "再点一下删除"
    var onDelete: (() -> Void)?
    var onHint: ((String?) -> Void)?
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
        // Ctrl+Enter belongs to the input only while it has focus. WPF handles
        // Enter and Space on the focused trash button before the editor.
        guard isEnabled, [36, 49, 76].contains(event.keyCode),
              !event.modifierFlags.contains(.command) else { return false }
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
