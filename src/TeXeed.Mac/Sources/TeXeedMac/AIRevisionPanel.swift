import AppKit

@MainActor final class AIRevisionPanel: NSView, NSTextViewDelegate {
    var onDraft: ((AIRevisionChange) -> Void)?
    var onChangeStructure: (([AIRevisionChange], String?) -> Void)?
    var onCommit: (() -> Void)?
    var onMerge: ((String) -> Void)?
    var onDeleteRows: (([String]) -> Void)?
    var onCancel: (() -> Void)?
    var onReadingChange: (((id: String, top: CGFloat)?) -> Void)?
    var onHeightChange: (() -> Void)?
    var onDismissSource: ((String?) -> Void)?
    var onFlushDraft: (() -> Void)?
    var onNotice: ((String) -> Void)?
    var readingTop: ((AIRevisionRow) -> CGFloat?)?
    private(set) var revision: AIRevision
    private var active: String?
    private var edits: [String: AIRevisionParagraph] = [:]
    private let editor = AIRevisionTextView()
    private let editing = NSScrollView()
    private var loading = false
    private var folded = false
    private var busy = false
    private var splitAfter: String?
    private var seam: Int?
    private var preservingAtoms = false
    private var selectedRows: Set<String>?

    private var pendingAnchor: (id: String, top: CGFloat)?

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
        } else if folded {
            onReadingChange?(keepAnchor)
        }
    }

    func setBusy(_ enabled: Bool, note: String = "") {
        busy = enabled
        editor.isEditable = !enabled
        editor.resetCaretPhase()
        if !note.isEmpty { onNotice?(note) }
        else if !enabled { onNotice?("") }
        if !enabled, !note.isEmpty { splitAfter = nil; seam = nil }
    }

    func focusEditor() {
        guard editingRow != nil else { return }
        window?.makeFirstResponder(editor)
    }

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
        editor.allowsUndo = true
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
        editor.onSplit = { [weak self] in self?.split() }
        editor.onJoin = { [weak self] backward in self?.join(backward: backward) ?? false }
        editing.documentView = editor
    }

    private func rebuild(focus: Bool) {
        loading = true
        if let row = editingRow { loadEditor(row) }
        loading = false
        onReadingChange?(takeAnchor())
        if focus { focusEditor() }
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
        [.font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular), .foregroundColor: palette.ink]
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

    func activate(_ row: AIRevisionRow, top: CGFloat?) {
        guard !busy else { return }
        if var selected = selectedRows {
            if !selected.insert(row.id).inserted { selected.remove(row.id) }
            selectedRows = selected
            onReadingChange?(nil)
            return
        }
        guard !row.locked else { return }
        if !folded, active == row.id { focusEditor(); return }
        if let change = activeChange { onDraft?(change) }
        active = row.id
        folded = false
        if let top { pendingAnchor = (row.id, top) }
        rebuild(focus: true)
    }

    override func menu(for event: NSEvent) -> NSMenu? { paragraphMenu(active) }

    func paragraphMenu(_ id: String?) -> NSMenu? {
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
        else { active = id }
        let changed = AIRevisionParagraph(level: sender.tag, parts: edits[id]?.parts ?? row.parts)
        edits[id] = changed
        onDraft?(.init(row: id, position: "replace", paragraphs: [changed]))
        if !folded { rebuild(focus: true) }
    }

    func textDidEndEditing(_ notification: Notification) { leaveParagraph() }

    func textDidChange(_ notification: Notification) {
        guard !loading, !busy, let active, let row = rows.first(where: { $0.id == active }) else { return }
        let changed = AIRevisionParagraph(level: edits[active]?.level ?? row.level, parts: export(range: NSRange(location: 0, length: editor.textStorage?.length ?? 0)))
        edits[active] = changed
        editor.resetCaretPhase()
        updateEditingHeight()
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

    private func leaveParagraph(returnFocus: Bool = false) {
        guard !loading, !busy, !folded else { return }
        pendingAnchor = visibleAnchor()
        if let change = activeChange { onDraft?(change) }
        folded = true
        rebuild(focus: false)
        onFlushDraft?()
        if returnFocus { onDismissSource?(active) }
    }

    private func split() {
        guard !busy, let active, let row = rows.first(where: { $0.id == active && !$0.locked }),
              let storage = editor.textStorage else { return }
        let selected = editor.selectedRange()
        if selected.length > 0 {
            editor.insertText("", replacementRange: selected)
            guard editor.selectedRange().length == 0 else { return }
        }
        let position = editor.selectedRange().location
        if position < storage.length, position > 0,
           let marker = storage.attribute(.texeedRevisionPart, at: position, effectiveRange: nil) as? RevisionPartBox,
           let previous = storage.attribute(.texeedRevisionPart, at: position - 1, effectiveRange: nil) as? RevisionPartBox,
           marker === previous { return }
        let first = export(range: NSRange(location: 0, length: position))
        let second = export(range: NSRange(location: position, length: storage.length - position))
        let paragraphs = [AIRevisionParagraph(level: edits[active]?.level ?? row.level, parts: first),
                          AIRevisionParagraph(level: 0, parts: second)]
        pendingAnchor = visibleAnchor()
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
        if let top = windowTop(of: first.id) { pendingAnchor = (first.id, top) }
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

@MainActor private final class AIRevisionTextView: NSTextView {
    var context: (() -> NSMenu?)?
    var onSave: (() -> Void)?
    var onEscape: (() -> Void)?
    var onSplit: (() -> Void)?
    var onJoin: ((Bool) -> Bool)?

    private var caretStart: TimeInterval = 0
    private var caretBox = NSRect.zero
    private var visibleCaret = false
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
        if !hasMarkedText(), modifiers == .control, event.charactersIgnoringModifiers == "s" {
            onSave?()
            return
        }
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
        if [NSEvent.ModifierFlags.command, .control].contains(event.modifierFlags.intersection(.deviceIndependentFlagsMask)),
           event.charactersIgnoringModifiers == "s", window?.firstResponder === self, !hasMarkedText() {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
