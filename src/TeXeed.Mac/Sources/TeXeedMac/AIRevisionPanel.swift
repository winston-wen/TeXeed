import AppKit

@MainActor final class AIRevisionPanel: NSView, NSTextViewDelegate, TeXeedPointerContextMenu {
    // TurnRevisionEditor gives each row a 3-point margin and a 1-point content inset at both ends.
    static let paragraphGap: CGFloat = (3 + 1) * 2
    var onDraft: ((AIRevisionChange) -> Void)?
    var onChangeStructure: (([AIRevisionChange], String?) -> Void)?
    var onCommit: (() -> Void)?
    var onMerge: ((String, String, Bool) -> Void)?
    var onUndoStructure: ((String) -> Void)?
    var onDeleteRows: (([String], AIRevisionChange?) -> Void)?
    var onCancel: (() -> Void)?
    var onReadingChange: (((id: String, top: CGFloat)?) -> Void)?
    var onHeightChange: (() -> Void)?
    var onDismissSource: ((String?) -> Void)?
    var onPrepareSourceFocus: ((_ reveal: Bool) -> Void)?
    var onFocusLocked: ((String, Bool) -> Void)?
    var onFlushDraft: (() -> Void)?
    var onNotice: ((String) -> Void)?
    var onContextMenu: ((NSMenu, NSPoint, NSView) -> Bool)?
    var readingTop: ((AIRevisionRow) -> CGFloat?)?
    private(set) var revision: AIRevision
    private var active: String?
    private var edits: [String: AIRevisionParagraph] = [:]
    private let editor = AIRevisionTextView()
    private let editing = NSScrollView()
    private var loading = false
    private var folded = false
    private var lockedFocus: String?
    private(set) var busy = false
    private var splitAfter: (id: String, additionalRows: Int)?
    private var seam: Int?
    private var preservingAtoms = false
    private var selectedRows: Set<String>?
    private var deletionFocus: String?
    private var caretBeforeEdit: NSRange?
    private var structureCursor: Cursor?
    private var clearedRowUndo: UndoStep?
    private var history: [UndoStep] = []
    private var pointerMenu = RevisionPointerMenu()

    private struct Cursor {
        let row: String
        let selection: NSRange
    }

    private enum UndoStep {
        case text(Cursor, AIRevisionParagraph)
        case structure(Cursor, String)
    }

    private var pendingAnchor: (id: String, top: CGFloat)?
    private(set) var notice = ""

    init(_ revision: AIRevision, location: AIRevisionLocation?) {
        self.revision = revision
        let rows = revision.userDraft?.rows ?? revision.rows
        if let location, let target = revision.rows.first(where: {
            $0.segmentId == location.segmentID && $0.sourceRange.map { NSLocationInRange(location.sourceOffset, $0) } == true
        }) {
            if !target.locked {
                active = rows.first(where: { $0.id == target.id && !$0.locked })?.id
                    ?? rows.first(where: { $0.segmentId == target.segmentId && !$0.locked })?.id
            }
        } else if location == nil {
            active = rows.first { !$0.locked }?.id
        }
        if let active, let top = location?.windowTop { pendingAnchor = (active, top) }
        super.init(frame: .zero)
        build()
        rebuild(focus: false)
    }

    required init?(coder: NSCoder) { nil }

    var rows: [AIRevisionRow] { revision.userDraft?.rows ?? revision.rows }

    func targetRow(at location: AIRevisionLocation?) -> AIRevisionRow? {
        guard let location else { return rows.first { !$0.locked } }
        return row(segment: location.segmentID, offset: location.sourceOffset)
    }
    var hasEditableRow: Bool { active != nil }
    var editingRow: AIRevisionRow? {
        guard !folded, selectedRows == nil else { return nil }
        return rows.first { $0.id == active && !$0.locked }
    }
    var selectingRows: Bool { selectedRows != nil }
    var selected: Set<String> { selectedRows ?? [] }
    private(set) var editorHeight = AIReadingTypography.lineHeight
    private var palette = Palette(dark: true)

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        editor.insertionPointColor = palette.revisionCaret
        editor.needsDisplay = true
    }

    func row(segment: String, offset: Int) -> AIRevisionRow? {
        rows.first { row in row.segmentId == segment && row.sourceRange.map { NSLocationInRange(offset, $0) } == true }
    }

    var activeChange: AIRevisionChange? {
        guard let id = active, rows.contains(where: { $0.id == id && !$0.locked }) else { return nil }
        if !folded { cache() }
        guard let value = edits[id] else { return nil }
        return .init(row: id, position: "replace", paragraphs: [value])
    }

    func display(_ revision: AIRevision, selecting id: String? = nil, focus: Bool = false, keepEditing: Bool = false) {
        let wasEditing = self.revision.version == revision.version
        let keepAnchor = folded ? visibleAnchor() : nil
        self.revision = revision
        if let id { active = id }
        if !keepEditing, let splitAfter, let index = rows.firstIndex(where: { $0.id == splitAfter.id }),
           rows.indices.contains(index + splitAfter.additionalRows) {
            active = rows[index + splitAfter.additionalRows].id
        }
        if let active, !rows.contains(where: { $0.id == active }) {
            self.active = rows.first { !$0.locked }?.id
        }
        if !keepEditing {
            if let cursor = structureCursor, let state = revision.undoState { history.append(.structure(cursor, state)) }
            structureCursor = nil
            clearedRowUndo = nil
            edits.removeAll(keepingCapacity: true)
            rebuild(focus: focus || !wasEditing)
            if let seam { setEditorSelection(NSRange(location: seam, length: 0)) }
            splitAfter = nil
            seam = nil
        } else if folded {
            onReadingChange?(keepAnchor)
        }
    }

    func setBusy(_ enabled: Bool, note: String = "") {
        busy = enabled
        editor.isEditable = !enabled
        editor.resetCaretPhase()
        if !enabled, !note.isEmpty {
            splitAfter = nil
            seam = nil
            deletionFocus = nil
            structureCursor = nil
            if let clearedRowUndo { history.append(clearedRowUndo) }
            clearedRowUndo = nil
        }
        let message = enabled ? "" : note
        if notice != message {
            notice = message
            onNotice?(message)
        }
    }

    func focusEditor(reveal: Bool = true) {
        guard editingRow != nil else { return }
        lockedFocus = nil
        onPrepareSourceFocus?(reveal)
        window?.makeFirstResponder(editor)
    }

    func focusRenderedParagraph() { leaveParagraph(returnFocus: true) }

    func takeAnchor() -> (id: String, top: CGFloat)? {
        defer { pendingAnchor = nil }
        return pendingAnchor
    }

    func visibleAnchor() -> (id: String, top: CGFloat)? {
        guard let active, let top = windowTop(of: active) else { return nil }
        return (active, top)
    }

    private func windowTop(of id: String) -> CGFloat? {
        if editingRow?.id == id, window != nil { return convert(bounds, to: nil).maxY }
        return rows.first { $0.id == id }.flatMap { readingTop?($0) }
    }

    private func build() {
        editing.drawsBackground = false
        editing.hasVerticalScroller = false
        editing.verticalScrollElasticity = .none
        addPinned(editing, to: self)
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = false
        editor.delegate = self
        editor.drawsBackground = false
        editor.insertionPointColor = palette.revisionCaret
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.setAccessibilityLabel("正在整理的回答段落")
        editor.onSave = { [weak self] in self?.onCommit?() }
        editor.onEscape = { [weak self] in self?.leaveParagraph(returnFocus: true) }
        editor.onSplit = { [weak self] in self?.split("\n") }
        editor.onUndo = { [weak self] in
            guard let self else { return false }
            _ = undo()
            return true
        }
        editor.onJoin = { [weak self] backward in self?.join(backward: backward) ?? false }
        editor.onNavigate = { [weak self] forward in self?.visitAdjacentParagraph(forward: forward) ?? false }
        editor.onContextMenu = { [weak self] menu, point, view in
            self?.onContextMenu?(menu, point, view) ?? false
        }
        editing.documentView = editor
    }

    private func rebuild(focus: Bool) {
        loading = true
        if let row = editingRow { loadEditor(row) }
        caretBeforeEdit = nil
        loading = false
        onReadingChange?(takeAnchor())
        if focus { focusEditor(reveal: splitAfter == nil) }
    }

    func place(in rect: NSRect) {
        if frame != rect { frame = rect }
        layoutSubtreeIfNeeded()
        updateEditingHeight()
    }

    private func updateEditingHeight() {
        guard bounds.width > 0, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        manager.ensureLayout(for: container)
        let height = max(AIReadingTypography.lineHeight, ceil(manager.usedRect(for: container).height + editor.textContainerInset.height * 2))
        if editorHeight != height {
            editorHeight = height
            onHeightChange?()
        }
    }

    private func plainAttributes() -> [NSAttributedString.Key: Any] {
        [.font: AIReadingTypography.body, .foregroundColor: palette.ink]
    }

    private func loadEditor(_ row: AIRevisionRow) {
        let parts = edits[row.id]?.parts ?? row.parts
        let storage = NSMutableAttributedString()
        let attributes = plainAttributes()
        for part in parts {
            if part.kind == "keep" {
                var held = attributes
                held[.texeedRevisionPart] = RevisionPartBox(part)
                held[.foregroundColor] = palette.muted
                let token = part.source?.isEmpty == false ? part.source! : AIReadingTypography.chatBubble
                storage.append(AIReadingTypography.chatText(token, attributes: held, emojiRole: .link))
            } else {
                storage.append(AIReadingEmoji.style(part.value, attributes: attributes))
            }
        }
        editor.textStorage?.setAttributedString(storage)
        editor.typingAttributes = attributes
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.context = { [weak self] in self?.paragraphMenu(row.id) }
    }

    func activate(_ row: AIRevisionRow, top: CGFloat?, caret: Int? = nil) {
        guard !busy else { return }
        if var selected = selectedRows {
            guard !row.locked else { return }
            if !selected.insert(row.id).inserted { selected.remove(row.id) }
            selectedRows = selected
            onReadingChange?(nil)
            return
        }
        if row.locked {
            selectLocked(row, atEnd: false)
            return
        }
        if !folded, active == row.id { focusEditor(); return }
        if let change = activeChange { onDraft?(change) }
        active = row.id
        folded = false
        if let top { pendingAnchor = (row.id, top) }
        rebuild(focus: true)
        if let caret { setEditorSelection(NSRange(location: caret, length: 0)) }
    }

    private func visitAdjacentParagraph(forward: Bool) -> Bool {
        guard !busy, let row = editingRow, let index = rows.firstIndex(where: { $0.id == row.id }),
              rows.indices.contains(index + (forward ? 1 : -1)) else { return false }
        let next = rows[index + (forward ? 1 : -1)]
        if next.locked {
            selectLocked(next, atEnd: !forward)
        } else {
            activate(next, top: windowTop(of: next.id))
            let offset = forward ? 0 : sourceLength(of: edits[next.id]?.parts ?? next.parts, skippingEndLinks: true)
            setEditorSelection(NSRange(location: offset, length: 0))
        }
        return true
    }

    private func selectLocked(_ row: AIRevisionRow, atEnd: Bool) {
        if let change = activeChange { onDraft?(change) }
        let top = windowTop(of: row.id)
        active = row.id
        lockedFocus = row.id
        folded = true
        if let top { pendingAnchor = (row.id, top) }
        rebuild(focus: false)
        onFocusLocked?(row.id, atEnd)
    }

    func insertNearLocked(row: String, before: Bool) -> Bool {
        guard !busy, selectedRows == nil, lockedFocus == row,
              rows.contains(where: { $0.id == row && $0.locked }) else { return false }
        rememberStructure()
        pendingAnchor = visibleAnchor()
        splitAfter = (row, before ? -1 : 1)
        folded = false
        onChangeStructure?([.init(row: row, position: before ? "before" : "after",
                                  paragraphs: [.init(level: 0, parts: [])])], row)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { paragraphMenu(active) }

    var ownsPointerContextMenu: Bool { onContextMenu != nil }
    func preparePointerContextMenu(_ event: NSEvent) { pointerMenu.prepare(paragraphMenu(active), at: event) }
    func presentPointerContextMenu(_ event: NSEvent) { pointerMenu.present(event, in: self, using: onContextMenu) }

    func paragraphMenu(_ id: String?) -> NSMenu? {
        guard !busy else { return nil }
        let menu = AIReadingCommandMenu(selectedRows == nil ? .revision : .revisionSelection)
        menu.autoenablesItems = false
        if selectedRows == nil, let id, let row = rows.first(where: { $0.id == id && !$0.locked }) {
            let types = NSMenu()
            types.autoenablesItems = false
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
        rememberStructure()
        onDeleteRows?(rows.filter { selectedRows.contains($0.id) }.map(\.id), nil)
    }

    func finishRowDeletion(_ revision: AIRevision, focus: Bool = true) {
        selectedRows = nil
        let target = deletionFocus
        deletionFocus = nil
        if focus, target != nil { folded = false }
        display(revision, selecting: target, focus: focus && target != nil)
    }

    @objc private func cancelRevision() { onCancel?() }

    @objc private func changeLevel(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String,
              let row = rows.first(where: { $0.id == id && !$0.locked }) else { return }
        if id == active && !folded { cache() }
        else { active = id }
        let previous = edits[id] ?? .init(level: row.level, parts: row.parts)
        guard previous.level != sender.tag else { return }
        let cursor = Cursor(row: row.id, selection: editor.selectedRange())
        let changed = AIRevisionParagraph(level: sender.tag, parts: previous.parts)
        history.append(.text(cursor, previous))
        edits[id] = changed
        onDraft?(.init(row: id, position: "replace", paragraphs: [changed]))
        if !folded {
            rebuild(focus: true)
            setEditorSelection(cursor.selection)
        }
    }

    func textDidEndEditing(_ notification: Notification) { leaveParagraph() }

    func textDidChange(_ notification: Notification) {
        guard !loading, !busy, let active, let row = rows.first(where: { $0.id == active }) else { return }
        let previous = edits[active] ?? .init(level: row.level, parts: row.parts)
        AIReadingEmoji.refreshEditor(editor)
        let changed = AIRevisionParagraph(level: previous.level, parts: export(range: NSRange(location: 0, length: editor.textStorage?.length ?? 0)))
        let oldCaret = caretBeforeEdit ?? editor.selectedRange()
        caretBeforeEdit = nil
        guard changed != previous else { return }
        history.append(.text(Cursor(row: row.id, selection: oldCaret), previous))
        edits[active] = changed
        editor.resetCaretPhase()
        updateEditingHeight()
        onDraft?(.init(row: active, position: "replace", paragraphs: [changed]))
        if !plainSource(previous.parts).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           plainSource(changed.parts).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           rows.count > 1 {
            let cursor = Cursor(row: row.id, selection: oldCaret)
            Task { [weak self] in self?.removeClearedRow(cursor, changed: changed, previous: previous) }
        }
    }

    private func removeClearedRow(_ cursor: Cursor, changed: AIRevisionParagraph, previous: AIRevisionParagraph) {
        guard !busy, editingRow?.id == cursor.row, edits[cursor.row] == changed,
              let index = rows.firstIndex(where: { $0.id == cursor.row }), rows.count > 1,
              case let .text(remembered, prior)? = history.last, remembered.row == cursor.row,
              remembered.selection == cursor.selection, prior == previous else { return }
        clearedRowUndo = history.removeLast()
        structureCursor = Cursor(row: cursor.row, selection: NSRange(location: cursor.selection.location, length: 0))
        let keepFirst = index == 0 && changed.parts.contains(where: { $0.kind == "keep" })
        let target = rows[keepFirst ? index : (index > 0 ? index - 1 : 1)]
        deletionFocus = target.id
        seam = index == 0 ? 0 : sourceLength(of: edits[target.id]?.parts ?? target.parts, skippingEndLinks: true)
        if let top = windowTop(of: target.id) { pendingAnchor = (target.id, top) }
        onDeleteRows?([cursor.row], .init(row: cursor.row, position: "replace", paragraphs: [previous]))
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
        if let replacement, replacement.utf8.contains(10) || replacement.utf8.contains(13) {
            split(replacement, selection: selected)
            return false
        }
        caretBeforeEdit = editor.selectedRange()
        editor.typingAttributes = plainAttributes()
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
        editor.replaceProtectedText(span, insert, caret: span.location + ((replacement ?? "") as NSString).length)
        preservingAtoms = false
        return false
    }

    private func leaveParagraph(returnFocus: Bool = false) {
        guard !loading, !folded else { return }
        pendingAnchor = visibleAnchor()
        if let change = activeChange, !busy { onDraft?(change) }
        folded = true
        rebuild(focus: false)
        if !busy { onFlushDraft?() }
        if returnFocus { onDismissSource?(active) }
    }

    private func rememberStructure() {
        guard let active else { return }
        structureCursor = Cursor(row: active, selection: folded ? NSRange(location: 0, length: 0) : editor.selectedRange())
    }

    func undo() -> Bool {
        guard !busy, let step = history.last else { return false }
        switch step {
        case let .text(cursor, paragraph):
            guard rows.contains(where: { $0.id == cursor.row && !$0.locked }) else { return false }
            history.removeLast()
            restore(cursor, paragraph: paragraph)
            onDraft?(.init(row: cursor.row, position: "replace", paragraphs: [paragraph]))
        case let .structure(_, state):
            onUndoStructure?(state)
        }
        return true
    }

    func finishStructuralUndo(_ revision: AIRevision, focus: Bool = true) {
        guard case let .structure(cursor, _)? = history.popLast() else { return }
        selectedRows = nil
        if focus { folded = false }
        display(revision, selecting: cursor.row, focus: focus)
        guard focus else { return }
        if let row = rows.first(where: { $0.id == cursor.row && $0.locked }) {
            selectLocked(row, atEnd: false)
        } else {
            setEditorSelection(cursor.selection)
        }
    }

    private func restore(_ cursor: Cursor, paragraph: AIRevisionParagraph) {
        if let top = windowTop(of: cursor.row) { pendingAnchor = (cursor.row, top) }
        edits[cursor.row] = paragraph
        active = cursor.row
        selectedRows = nil
        folded = false
        rebuild(focus: true)
        setEditorSelection(cursor.selection)
    }

    private func setEditorSelection(_ selection: NSRange) {
        let total = editor.string.utf16.count
        let start = min(selection.location, total)
        editor.setSelectedRange(NSRange(location: start, length: min(selection.length, total - start)))
    }

    private func remainderAfterWholeAtoms(_ range: NSRange, storage: NSTextStorage) -> NSRange {
        var kept = range
        if range.length == 0 {
            if range.location > 0, range.location < storage.length {
                var extent = NSRange()
                if storage.attribute(.texeedRevisionPart, at: range.location, effectiveRange: &extent) != nil,
                   range.location > extent.location {
                    kept.location = NSMaxRange(extent)
                }
            }
            return kept
        }
        storage.enumerateAttribute(.texeedRevisionPart, in: range) { marker, fragment, _ in
            guard marker != nil else { return }
            var extent = NSRange()
            _ = storage.attribute(.texeedRevisionPart, at: fragment.location, effectiveRange: &extent)
            kept = NSUnionRange(kept, extent)
        }
        return kept
    }

    private func split(_ input: String, selection: NSRange? = nil) {
        guard !busy, let row = editingRow, let storage = editor.textStorage else { return }
        let original = selection ?? editor.selectedRange()
        let span = remainderAfterWholeAtoms(original, storage: storage)
        let left = export(range: NSRange(location: 0, length: span.location))
        let held = export(range: span).filter { $0.kind == "keep" }
        let tail = NSMaxRange(span)
        let right = held + export(range: NSRange(location: tail, length: storage.length - tail))
        let words = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let paragraphs = words.enumerated().map { index, word in
            let inline: [AIRevisionPart] = word.isEmpty ? [] : [.init(kind: "text", value: word)]
            if index == 0 { return AIRevisionParagraph(level: edits[row.id]?.level ?? row.level, parts: left + inline) }
            return AIRevisionParagraph(level: 0, parts: index + 1 == words.count ? inline + right : inline)
        }
        rememberStructure()
        // Keep the viewport while the source row is replaced by a rendered prefix and a new editor.
        pendingAnchor = nil
        splitAfter = (row.id, paragraphs.count - 1)
        seam = words.last?.utf16.count
        onChangeStructure?([.init(row: row.id, position: "replace", paragraphs: paragraphs)], row.id)
    }

    private func join(backward: Bool) -> Bool {
        guard !busy, let row = editingRow, let index = rows.firstIndex(where: { $0.id == row.id }) else { return false }
        let nextIndex = index + (backward ? -1 : 1)
        guard rows.indices.contains(nextIndex) else { return true }
        cache()
        let here = edits[row.id]?.parts ?? row.parts
        let neighbour = rows[nextIndex]
        let first = rows[min(index, nextIndex)]
        let later = rows[max(index, nextIndex)]
        let firstParts = edits[first.id]?.parts ?? first.parts
        let raw = plainSource(here)
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, (index > 0 || here.isEmpty || neighbour.locked) {
            rememberStructure()
            deletionFocus = neighbour.id
            seam = backward ? sourceLength(of: edits[neighbour.id]?.parts ?? neighbour.parts, skippingEndLinks: true) : 0
            if let top = windowTop(of: neighbour.id) { pendingAnchor = (neighbour.id, top) }
            onDeleteRows?([row.id], nil)
            return true
        }
        guard !neighbour.locked, first.segmentId == later.segmentId else { return true }
        rememberStructure()
        let destination = backward ? first.id : later.id
        if let top = windowTop(of: first.id) { pendingAnchor = (destination, top) }
        seam = sourceLength(of: firstParts)
        onMerge?(first.id, destination, !backward)
        return true
    }

    private func plainSource(_ parts: [AIRevisionPart]) -> String {
        parts.compactMap { $0.kind == "text" ? $0.value : $0.source }.joined()
    }

    private func sourceLength(of parts: [AIRevisionPart], skippingEndLinks: Bool = false) -> Int {
        var end = parts.count
        if skippingEndLinks {
            while end > 0, parts[end - 1].kind == "keep", parts[end - 1].source?.isEmpty != false { end -= 1 }
        }
        return parts[..<end].reduce(0) { count, part in
            if part.kind == "text" { return count + part.value.utf16.count }
            return count + (part.source?.isEmpty == false ? part.source! : AIReadingTypography.chatBubble).utf16.count
        }
    }
}

private extension NSAttributedString.Key {
    static let texeedRevisionPart = Self("TeXeed.RevisionPart")
}

private final class RevisionPartBox: NSObject {
    let part: AIRevisionPart
    init(_ part: AIRevisionPart) { self.part = part }
}

@MainActor private struct RevisionPointerMenu {
    var pending: (menu: NSMenu, windowLocation: NSPoint)?

    mutating func prepare(_ menu: NSMenu?, at event: NSEvent) {
        pending = menu.map { ($0, event.locationInWindow) }
    }

    mutating func present(_ event: NSEvent, in view: NSView, using show: ((NSMenu, NSPoint, NSView) -> Bool)?) {
        let source = pending
        pending = nil
        guard let source, view.visibleRect.contains(view.convert(source.windowLocation, from: nil)) else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        guard view.visibleRect.contains(point) else { return }
        if show?(source.menu, point, view) != true { source.menu.popUp(positioning: nil, at: point, in: view) }
    }
}

@MainActor private final class AIRevisionTextView: CurrencyTextView, TeXeedPointerContextMenu {
    var context: (() -> NSMenu?)?
    var onContextMenu: ((NSMenu, NSPoint, NSView) -> Bool)?
    var onSave: (() -> Void)?
    var onEscape: (() -> Void)?
    var onSplit: (() -> Void)?
    var onUndo: (() -> Bool)?
    var onJoin: ((Bool) -> Bool)?
    var onNavigate: ((Bool) -> Bool)?

    private var caretStart: TimeInterval = 0
    private var caretBox = NSRect.zero
    private var visibleCaret = false
    private var pointerMenu = RevisionPointerMenu()
    private var caretTimer: Timer?
    private static let halfPeriod = 0.25

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let notifications = NotificationCenter.default
        notifications.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        notifications.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            notifications.addObserver(self, selector: #selector(keyStatusChanged(_:)), name: NSWindow.didBecomeKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(keyStatusChanged(_:)), name: NSWindow.didResignKeyNotification, object: window)
        }
        resetCaretPhase()
    }

    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { Task { [weak self] in self?.resetCaretPhase() } }
        return focused
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { stopCaret() }
        return resigned
    }

    @objc private func keyStatusChanged(_ notification: Notification) { resetCaretPhase() }

    func resetCaretPhase() {
        caretStart = ProcessInfo.processInfo.systemUptime
        updateCaret()
    }

    private func stopCaret() {
        caretTimer?.invalidate()
        caretTimer = nil
        setNeedsDisplay(caretBox)
        visibleCaret = false
    }

    private func updateCaret() {
        stopCaret()
        let selection = selectedRange()
        guard let window, window.isKeyWindow, window.firstResponder === self,
              isEditable, selection.length == 0, !hasMarkedText() else { return }
        let ink = firstRect(forCharacterRange: selection, actualRange: nil)
        caretBox = .zero
        if ink.height > 0 {
            let local = convert(window.convertFromScreen(ink), from: nil)
            caretBox = NSRect(x: local.minX, y: local.minY, width: 3, height: local.height)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - caretStart
        let phase = elapsed.truncatingRemainder(dividingBy: Self.halfPeriod * 2)
        visibleCaret = phase < Self.halfPeriod
        setNeedsDisplay(caretBox)
        let delay = Self.halfPeriod - phase.truncatingRemainder(dividingBy: Self.halfPeriod)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.updateCaret() }
        }
        caretTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let previous = selectedRange()
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
        if selectedRange() != previous { resetCaretPhase() }
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
        stopCaret()
    }

    override func unmarkText() {
        super.unmarkText()
        resetCaretPhase()
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if hasMarkedText() { super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if visibleCaret && dirtyRect.intersects(caretBox) {
            insertionPointColor.setFill()
            caretBox.fill()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { context?() }

    var ownsPointerContextMenu: Bool { onContextMenu != nil }
    func preparePointerContextMenu(_ event: NSEvent) { pointerMenu.prepare(context?(), at: event) }
    func presentPointerContextMenu(_ event: NSEvent) { pointerMenu.present(event, in: self, using: onContextMenu) }

    func replaceProtectedText(_ range: NSRange, _ inserted: NSAttributedString, caret: Int) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        storage.replaceCharacters(in: range, with: inserted)
        setSelectedRange(NSRange(location: caret, length: 0))
        didChangeText()
    }

    private func atVisualEdge(offset: Int, forward: Bool) -> Bool {
        guard let layoutManager, let textContainer, string.utf16.count > 0 else { return true }
        layoutManager.ensureLayout(for: textContainer)
        let glyph = layoutManager.glyphIndexForCharacter(at: min(offset, string.utf16.count - 1))
        var line = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        return forward ? NSMaxRange(line) == layoutManager.numberOfGlyphs : line.location == 0
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText(), TeXeedTextContextMenu.matchesKeyboardShortcut(event),
           let window, let menu = context?(), let onContextMenu {
            let screen = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
            let point = convert(window.convertPoint(fromScreen: NSPoint(x: screen.minX, y: screen.minY)), from: nil)
            if visibleRect.insetBy(dx: -1, dy: -1).contains(point), onContextMenu(menu, point, self) { return }
        }
        if !hasMarkedText(), modifiers == .control, event.charactersIgnoringModifiers == "z", onUndo?() == true { return }
        if !hasMarkedText(), modifiers == .control, event.charactersIgnoringModifiers == "s" {
            onSave?()
            return
        }
        if !hasMarkedText(), modifiers.isEmpty {
            let range = selectedRange()
            let length = (string as NSString).length
            if range.length > 0, [51, 117].contains(event.keyCode) {
                insertText("", replacementRange: range)
                return
            }
            if range.length == 0, [123, 124, 125, 126].contains(event.keyCode) {
                let forward = event.keyCode == 124 || event.keyCode == 125
                let vertical = event.keyCode == 125 || event.keyCode == 126
                let atEdge = vertical ? atVisualEdge(offset: range.location, forward: forward)
                    : range.location == (forward ? length : 0)
                if atEdge, onNavigate?(forward) == true { return }
            }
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
        if [NSEvent.ModifierFlags.command, .control].contains(event.modifierFlags.intersection(.deviceIndependentFlagsMask)),
           window?.firstResponder === self, !hasMarkedText() {
            if event.charactersIgnoringModifiers == "s" { onSave?(); return true }
            if event.charactersIgnoringModifiers == "z", onUndo?() == true { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
