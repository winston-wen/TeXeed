import AppKit

@MainActor final class AIRevisionPanel: NSView, NSTextViewDelegate {
    var onDraft: ((AIRevisionChange) -> Void)?
    var onChangeStructure: (([AIRevisionChange], String?) -> Void)?
    var onCommit: (() -> Void)?
    var onReturn: (() -> Void)?
    var onHistory: (() -> Void)?
    var onMerge: ((String) -> Void)?
    var onDeleteRows: (([String]) -> Void)?
    var onCancel: (() -> Void)?
    private(set) var revision: AIRevision
    private var active: String?
    private var edits: [String: AIRevisionParagraph] = [:]
    private let paragraphs = NSStackView()
    private let scroller = NSScrollView()
    private let editor = AIRevisionTextView()
    private let editing = NSScrollView()
    private let info = NSTextField(labelWithString: "")
    private var loading = false
    private var folded = false
    private var busy = false
    private var splitAfter: String?
    private var seam: Int?
    private var preservingAtoms = false
    private var selectedRows: Set<String>?

    init(_ revision: AIRevision, paragraph: String?) {
        self.revision = revision
        let rows = revision.userDraft?.rows ?? revision.rows
        let hint = paragraph?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        active = rows.first { !$0.locked && !hint.isEmpty && ($0.text.contains(hint) || hint.contains($0.text)) }?.id
            ?? rows.first { !$0.locked }?.id
        super.init(frame: NSRect(x: 0, y: 0, width: 455, height: 520))
        build()
        rebuild(focus: true)
    }

    required init?(coder: NSCoder) { nil }

    private var rows: [AIRevisionRow] { revision.userDraft?.rows ?? revision.rows }

    var activeChange: AIRevisionChange? {
        guard let id = active, rows.contains(where: { $0.id == id && !$0.locked }) else { return nil }
        if !folded { cache() }
        guard let value = edits[id] else { return nil }
        return .init(row: id, position: "replace", paragraphs: [value])
    }

    func display(_ revision: AIRevision, selecting id: String? = nil, focus: Bool = false, keepEditing: Bool = false) {
        let wasEditing = self.revision.version == revision.version
        self.revision = revision
        if let id { active = id }
        if !keepEditing, let splitAfter, let index = rows.firstIndex(where: { $0.id == splitAfter }),
           rows.indices.contains(index + 1) {
            active = rows[index + 1].id
        }
        if let active, !rows.contains(where: { $0.id == active }) {
            self.active = rows.first { !$0.locked }?.id
        }
        if !keepEditing {
            edits.removeAll(keepingCapacity: true)
            rebuild(focus: focus || !wasEditing)
            if let seam { editor.setSelectedRange(NSRange(location: min(seam, (editor.string as NSString).length), length: 0)) }
            splitAfter = nil
            seam = nil
        }
    }

    func setBusy(_ enabled: Bool, note: String = "") {
        busy = enabled
        editor.isEditable = !enabled
        info.stringValue = note
        if !enabled, !note.isEmpty { splitAfter = nil; seam = nil }
    }

    func focusEditor() {
        if !folded { window?.makeFirstResponder(editor) }
    }

    private func build() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        addPinned(stack, to: self)
        scroller.hasVerticalScroller = true
        scroller.drawsBackground = false
        paragraphs.orientation = .vertical
        paragraphs.alignment = .leading
        paragraphs.spacing = 12
        paragraphs.edgeInsets = NSEdgeInsets(top: 13, left: 15, bottom: 15, right: 15)
        let document = NSView()
        scroller.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scroller.contentView.widthAnchor).isActive = true
        addPinned(paragraphs, to: document)
        scroller.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(scroller)
        scroller.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        editing.drawsBackground = false
        editing.hasVerticalScroller = true
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.delegate = self
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 5, height: 7)
        editor.setAccessibilityLabel("正在整理的回答段落")
        editor.onSave = { [weak self] in self?.onCommit?() }
        editor.onEscape = { [weak self] in self?.leaveParagraph() }
        editor.onSplit = { [weak self] in self?.split() }
        editor.onJoin = { [weak self] backward in self?.join(backward: backward) ?? false }
        editing.documentView = editor

        let save = ActionButton("完成整理") { [weak self] in self?.onCommit?() }
        save.toolTip = "完成本轮整理 · ⌘S"
        let history = ActionButton("编辑历史") { [weak self] in self?.onHistory?() }
        let back = ActionButton("返回阅读") { [weak self] in self?.onReturn?() }
        let status = NSStackView(views: [info, NSView(), history, back, save])
        status.orientation = .horizontal
        status.alignment = .centerY
        status.spacing = 9
        status.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 5, right: 8)
        info.font = .systemFont(ofSize: 11)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func rebuild(focus: Bool) {
        let point = scroller.contentView.bounds.origin
        loading = true
        defer { loading = false }
        for child in paragraphs.arrangedSubviews { paragraphs.removeArrangedSubview(child); child.removeFromSuperview() }
        var preferred: NSView?
        for row in rows {
            if row.id == active, !row.locked, !folded, selectedRows == nil {
                loadEditor(row)
                paragraphs.addArrangedSubview(editing)
                editing.widthAnchor.constraint(equalTo: paragraphs.widthAnchor, constant: -30).isActive = true
                if editingHeight == nil {
                    editingHeight = editing.heightAnchor.constraint(equalToConstant: 75)
                    editingHeight?.priority = .defaultHigh
                }
                editingHeight?.isActive = true
                preferred = editing
                continue
            }
            let raw = edits[row.id]?.parts.map { $0.kind == "text" ? $0.value : $0.source ?? "🗨️" }.joined() ?? row.text
            let label = RevisionParagraphLabel(wrappingLabelWithString: raw.isEmpty ? " " : raw)
            label.font = .systemFont(ofSize: 18)
            label.textColor = .labelColor
            label.lineBreakMode = .byWordWrapping
            label.isSelectable = row.locked && selectedRows == nil
            let item = RevisionParagraphView()
            addPinned(label, to: item)
            item.identifier = NSUserInterfaceItemIdentifier(row.id)
            let context: () -> NSMenu? = { [weak self] in self?.paragraphMenu(row.id) }
            item.context = context
            label.context = context
            if !row.locked {
                let click = NSClickGestureRecognizer(target: self, action: #selector(selectRow(_:)))
                item.addGestureRecognizer(click)
                if selectedRows?.contains(row.id) == true { paintSelection(item, selected: true) }
            }
            paragraphs.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: paragraphs.widthAnchor, constant: -30).isActive = true
            if row.id == active { preferred = item }
        }
        layoutSubtreeIfNeeded()
        if focus, let preferred {
            preferred.scrollToVisible(preferred.bounds)
            focusEditor()
        } else {
            scroller.contentView.scroll(to: point)
            scroller.reflectScrolledClipView(scroller.contentView)
        }
    }

    private var editingHeight: NSLayoutConstraint?

    private func plainAttributes() -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular), .foregroundColor: NSColor.labelColor]
    }

    private func loadEditor(_ row: AIRevisionRow) {
        let parts = edits[row.id]?.parts ?? row.parts
        let storage = NSMutableAttributedString()
        let attributes = plainAttributes()
        for part in parts {
            if part.kind == "keep" {
                var held = attributes
                held[.texeedRevisionPart] = RevisionPartBox(part)
                held[.foregroundColor] = NSColor.secondaryLabelColor
                let token = part.source?.isEmpty == false ? part.source! : "🗨️"
                storage.append(NSAttributedString(string: token, attributes: held))
            } else {
                storage.append(NSAttributedString(string: part.value, attributes: attributes))
            }
        }
        editor.textStorage?.setAttributedString(storage)
        editor.typingAttributes = attributes
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.context = { [weak self] in self?.paragraphMenu(row.id) }
    }

    @objc private func selectRow(_ gesture: NSClickGestureRecognizer) {
        guard !busy, let view = gesture.view, let id = view.identifier?.rawValue else { return }
        if var selected = selectedRows {
            if !selected.insert(id).inserted { selected.remove(id) }
            selectedRows = selected
            paintSelection(view, selected: selected.contains(id))
            return
        }
        if !folded { cache() }
        active = id
        folded = false
        rebuild(focus: true)
    }

    private func paintSelection(_ view: NSView, selected: Bool) {
        view.wantsLayer = true
        view.layer?.backgroundColor = (selected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35) : .clear).cgColor
    }

    override func menu(for event: NSEvent) -> NSMenu? { paragraphMenu(active) }

    private func paragraphMenu(_ id: String?) -> NSMenu? {
        guard !busy else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if selectedRows == nil, let id, let row = rows.first(where: { $0.id == id && !$0.locked }) {
            let types = NSMenu()
            for level in 0...6 {
                let item = NSMenuItem(title: level == 0 ? "正文" : "\(level) 级标题", action: #selector(changeLevel(_:)), keyEquivalent: "")
                item.tag = level
                item.target = self
                item.representedObject = id
                item.state = (edits[id]?.level ?? row.level) == level ? .on : .off
                types.addItem(item)
            }
            let heading = NSMenuItem(title: "段落类型", action: nil, keyEquivalent: "")
            heading.submenu = types
            menu.addItem(heading)
        }
        func item(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        item(selectedRows == nil ? "选择段落" : "取消选择", #selector(toggleRowSelection))
        if let selectedRows {
            item("删除所选 \(selectedRows.count) 段", #selector(deleteSelectedRows), enabled: !selectedRows.isEmpty)
        }
        item("取消整理", #selector(cancelRevision))
        return menu
    }

    @objc private func toggleRowSelection() {
        if selectedRows == nil {
            if let change = activeChange { onDraft?(change) }
            selectedRows = []
            folded = true
        } else { selectedRows = nil }
        rebuild(focus: false)
    }

    @objc private func deleteSelectedRows() {
        guard let selectedRows, !selectedRows.isEmpty else { return }
        onDeleteRows?(rows.filter { selectedRows.contains($0.id) }.map(\.id))
    }

    func finishRowDeletion(_ revision: AIRevision) {
        selectedRows = nil
        display(revision, focus: false)
    }

    @objc private func cancelRevision() { onCancel?() }

    @objc private func changeLevel(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String,
              let row = rows.first(where: { $0.id == id && !$0.locked }) else { return }
        if id == active && !folded { cache() }
        let changed = AIRevisionParagraph(level: sender.tag, parts: edits[id]?.parts ?? row.parts)
        edits[id] = changed
        onDraft?(.init(row: id, position: "replace", paragraphs: [changed]))
    }

    func textDidChange(_ notification: Notification) {
        guard !loading, !busy, let active, let row = rows.first(where: { $0.id == active }) else { return }
        let changed = AIRevisionParagraph(level: edits[active]?.level ?? row.level, parts: export(range: NSRange(location: 0, length: editor.textStorage?.length ?? 0)))
        edits[active] = changed
        onDraft?(.init(row: active, position: "replace", paragraphs: [changed]))
    }

    private func cache() {
        guard !loading, let active, let row = rows.first(where: { $0.id == active && !$0.locked }) else { return }
        let parts = export(range: NSRange(location: 0, length: editor.textStorage?.length ?? 0))
        edits[active] = AIRevisionParagraph(level: edits[active]?.level ?? row.level, parts: parts)
    }

    private func export(range: NSRange) -> [AIRevisionPart] {
        guard let storage = editor.textStorage, range.length > 0 else { return [] }
        let text = storage.string as NSString
        var result: [AIRevisionPart] = []
        storage.enumerateAttribute(.texeedRevisionPart, in: range) { value, item, _ in
            if let keep = value as? RevisionPartBox { result.append(keep.part) }
            else { result.append(.init(kind: "text", value: text.substring(with: item))) }
        }
        return result
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn selected: NSRange, replacementString replacement: String?) -> Bool {
        guard !loading, !preservingAtoms, let storage = editor.textStorage else { return true }
        if selected.length == 0 {
            let index = selected.location
            guard index > 0, index < storage.length else { return true }
            let before = storage.attribute(.texeedRevisionPart, at: index - 1, effectiveRange: nil) as? RevisionPartBox
            let after = storage.attribute(.texeedRevisionPart, at: index, effectiveRange: nil) as? RevisionPartBox
            return before == nil || before !== after
        }
        var keptRanges: [NSRange] = []
        var replacements = Set<ObjectIdentifier>()
        var hasEditableText = false
        storage.enumerateAttribute(.texeedRevisionPart, in: selected) { marker, range, _ in
            guard let atom = marker as? RevisionPartBox else { hasEditableText = true; return }
            if replacements.insert(ObjectIdentifier(atom)).inserted {
                var whole = NSRange()
                _ = storage.attribute(.texeedRevisionPart, at: range.location, effectiveRange: &whole)
                keptRanges.append(whole)
            }
        }
        guard !keptRanges.isEmpty else { return true }
        guard hasEditableText else { return false }
        let span = keptRanges.reduce(selected, NSUnionRange)
        let insert = NSMutableAttributedString(string: replacement ?? "", attributes: plainAttributes())
        for range in keptRanges { insert.append(storage.attributedSubstring(from: range)) }
        preservingAtoms = true
        editor.replaceWithUndo(span, insert, caret: span.location + ((replacement ?? "") as NSString).length)
        preservingAtoms = false
        return false
    }

    private func leaveParagraph() {
        guard !folded else { return }
        if let change = activeChange { onDraft?(change) }
        folded = true
        rebuild(focus: false)
    }

    private func split() {
        guard !busy, let active, let row = rows.first(where: { $0.id == active && !$0.locked }),
              let storage = editor.textStorage else { return }
        let selected = editor.selectedRange()
        let position = selected.location
        if selected.length > 0 {
            editor.insertText("", replacementRange: selected)
            return
        }
        if position < storage.length, position > 0,
           let marker = storage.attribute(.texeedRevisionPart, at: position, effectiveRange: nil) as? RevisionPartBox,
           let previous = storage.attribute(.texeedRevisionPart, at: position - 1, effectiveRange: nil) as? RevisionPartBox,
           marker === previous { return }
        let first = export(range: NSRange(location: 0, length: position))
        let second = export(range: NSRange(location: position, length: storage.length - position))
        let paragraphs = [AIRevisionParagraph(level: edits[active]?.level ?? row.level, parts: first),
                          AIRevisionParagraph(level: 0, parts: second)]
        splitAfter = active
        onChangeStructure?([.init(row: active, position: "replace", paragraphs: paragraphs)], active)
    }

    private func join(backward: Bool) -> Bool {
        guard !busy, let active, let index = rows.firstIndex(where: { $0.id == active }), !rows[index].locked else { return false }
        let otherIndex = index + (backward ? -1 : 1)
        guard rows.indices.contains(otherIndex), !rows[otherIndex].locked else { return false }
        cache()
        let first = rows[min(index, otherIndex)]
        let second = rows[max(index, otherIndex)]
        let left = edits[first.id] ?? AIRevisionParagraph(level: first.level, parts: first.parts)
        let right = edits[second.id] ?? AIRevisionParagraph(level: second.level, parts: second.parts)
        seam = left.parts.reduce(0) { result, part in
            result + ((part.kind == "keep" ? part.source ?? "🗨️" : part.value) as NSString).length
        }
        if right.parts.contains(where: { $0.kind == "keep" }) {
            onMerge?(first.id)
            return true
        }
        onChangeStructure?([
            .init(row: first.id, position: "replace", paragraphs: [.init(level: left.level, parts: left.parts + right.parts)]),
            .init(row: second.id, position: "replace", paragraphs: [])
        ], first.id)
        return true
    }
}

private extension NSAttributedString.Key {
    static let texeedRevisionPart = Self("TeXeed.RevisionPart")
}

private final class RevisionPartBox: NSObject {
    let part: AIRevisionPart
    init(_ part: AIRevisionPart) { self.part = part }
}

@MainActor private final class RevisionParagraphView: NSView {
    var context: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { context?() }
}

@MainActor private final class RevisionParagraphLabel: NSTextField, TeXeedContextMenuProvider {
    var context: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { context?() }
}

@MainActor private final class AIRevisionTextView: NSTextView {
    var context: (() -> NSMenu?)?
    var onSave: (() -> Void)?
    var onEscape: (() -> Void)?
    var onSplit: (() -> Void)?
    var onJoin: ((Bool) -> Bool)?

    override func menu(for event: NSEvent) -> NSMenu? { context?() }

    func replaceWithUndo(_ range: NSRange, _ inserted: NSAttributedString, caret: Int, selection: NSRange? = nil) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        let original = storage.attributedSubstring(from: range)
        let previous = selectedRange()
        let after = NSRange(location: range.location, length: inserted.length)
        undoManager?.registerUndo(withTarget: self) { view in
            view.replaceWithUndo(after, original, caret: previous.location, selection: previous)
        }
        storage.replaceCharacters(in: range, with: inserted)
        setSelectedRange(selection ?? NSRange(location: caret, length: 0))
        didChangeText()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText(), modifiers.isEmpty {
            let range = selectedRange()
            let length = (string as NSString).length
            switch event.keyCode {
            case 53: onEscape?(); return
            case 36, 76: onSplit?(); return
            case 51 where range.length == 0 && range.location == 0:
                if onJoin?(true) == true { return }
            case 117 where range.length == 0 && range.location == length:
                if onJoin?(false) == true { return }
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "s", window?.firstResponder === self, !hasMarkedText() {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
