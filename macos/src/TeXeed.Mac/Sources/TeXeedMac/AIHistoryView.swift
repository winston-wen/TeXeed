import AppKit
import CoreText

@MainActor
final class AIHistoryView: NSView, NSTextFieldDelegate {
    var openConversationIDs: (() -> Set<String>)?
    var onOpenConversation: ((String) -> Void)?
    var beforeMutation: (() async throws -> Void)?
    var onMutation: ((AIHistoryMutation) -> Void)?

    var onFocusAfterPaging: (() -> Bool)?
    private let rowHeight: CGFloat = 36
    private let search = AIHistoryField(.search)
    private let selectedCount = AIHistoryLabel(labelWithString: "")
    private let pageNumber = AIHistoryField(.page)
    private let pageStatus = AIHistoryLabel(labelWithString: "")
    private let pagePrefix = AIHistoryLabel(labelWithString: "第")
    private let hint = AIHistoryLabel(wrappingLabelWithString: "单击标题打开，双击标题改名；已打开的会话须先关闭窗口才能删除")
    private let emptyState = AIHistoryLayer()
    private let empty = AIHistoryLabel(labelWithString: "没有匹配的对话")
    private let body = AIHistoryLayer()
    private let searchRow = AIHistoryLayer()
    private let toolbar = AIHistoryLayer()
    private let viewport = AIHistoryViewport()
    private let rows = AIHistoryList()
    private let pagination = AIHistoryLayer()
    private lazy var searchButton = button("搜索历史对话", #selector(submitSearch), kind: .search)
    private lazy var refreshButton = button("刷新", #selector(refreshClicked))
    private lazy var deleteButton = button("删除所选", #selector(deleteSelected))
    private lazy var selectButton = button("全选", #selector(selectMatches))
    private lazy var clearButton = button("取消选择", #selector(clearSelection))
    private lazy var goButton = button("➜", #selector(goToPage))
    private lazy var previous = button("←", #selector(previousPage))
    private lazy var next = button("→", #selector(nextPage))
    private var rowViews: [String: AIHistoryRow] = [:]
    private var visibleRows: [AIHistoryRow] = []
    private var root: String?
    private var directoryIdentity: String?
    private var matches: [AIHistoryEntry] = []
    private var activeID: String?
    private var selected: Set<String> = []
    private var first = 0
    private var capacity = 1
    private var busy = false
    private var loading = false
    private var error: String?
    private var palette: Palette?
    private var queryTask: Task<Void, Never>?
    private var pendingQuery: (root: String, query: String, reset: Bool)?
    private var openTask: Task<Void, Never>?
    private var pendingClickMonitor: Any?
    private var rootChange: Task<Void, Never>?
    private var edit: TitleEdit?
    private var editMonitor: Any?
    var hasTitleEdit: Bool { edit != nil }

    private struct TitleEdit {
        let id: String
        let input: NSTextField
        let accept: NSButton
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        queryTask?.cancel()
        openTask?.cancel()
        rootChange?.cancel()
        if let editMonitor { NSEvent.removeMonitor(editMonitor) }
        if let pendingClickMonitor { NSEvent.removeMonitor(pendingClickMonitor) }
    }

    func show(root requestedRoot: String, identity: String? = nil) {
        let expected = identity ?? ProjectDirectoryView.identity(requestedRoot)
        rootChange?.cancel()
        if root == requestedRoot, directoryIdentity == expected { refresh(); return }
        cancelPendingClick()
        if edit != nil {
            rootChange = Task { [weak self] in
                guard let self else { return }
                do {
                    try await finishEditing()
                    if !Task.isCancelled { reset(to: requestedRoot, identity: expected) }
                } catch { report("改名未完成", error) }
            }
        } else {
            reset(to: requestedRoot, identity: expected)
        }
    }

    func refresh() { fetch(reset: false) }

    func applyAppearance(_ palette: Palette) {
        self.palette = palette
        appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        layer?.backgroundColor = palette.editor.cgColor
        for label in [selectedCount, pageStatus, empty, hint] { label.textColor = palette.chatMuted }
        pagePrefix.textColor = palette.chatInk
        for field in [search, pageNumber] + (edit.map { [$0.input] } ?? []) {
            (field as? AIHistoryField)?.apply(palette)
        }
        for button in buttons + (edit.map { [$0.accept] } ?? []) {
            (button as? AIHistoryButton)?.palette = palette
        }
        if edit == nil { render() }
    }

    /// Use before switching projects or removing the history tab.
    func finishEditing() async throws {
        guard let edit else { return }
        if edit.input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cancelRename()
        } else {
            try await commitRename()
        }
    }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { focusSearch() }
        else { saveWhenHidden() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        focusSearch()
    }

    override func viewDidHide() {
        super.viewDidHide()
        saveWhenHidden()
    }

    var activatingHeader = false

    func focusSearch() {
        guard !activatingHeader, !isHiddenOrHasHiddenAncestor, edit == nil else { return }
        _ = window?.makeFirstResponder(search)
    }

    private var buttons: [AIHistoryButton] { [searchButton, refreshButton, selectButton, clearButton, deleteButton, next, previous, goButton] }

    private func configure() {
        wantsLayer = true
        setAccessibilityIdentifier("TeXeed.AI.History")
        addSubview(body)
        for item in [searchRow, toolbar, hint, viewport, pagination] { body.addSubview(item) }
        body.setAccessibilityIdentifier("TeXeed.AI.HistoryBody")
        searchRow.setAccessibilityIdentifier("TeXeed.AI.HistorySearchRow")
        toolbar.setAccessibilityIdentifier("TeXeed.AI.HistoryToolbar")
        pagination.setAccessibilityIdentifier("TeXeed.AI.HistoryPagination")
        search.delegate = self
        search.toolTip = "搜索标题、问题或回答"
        search.setAccessibilityLabel("搜索 AI 历史对话")
        search.target = self
        search.action = #selector(submitSearch)
        searchButton.toolTip = search.toolTip
        searchRow.addSubview(search)
        searchRow.addSubview(searchButton)
        refreshButton.toolTip = "刷新历史"
        refreshButton.setAccessibilityLabel("刷新历史")
        for item in [refreshButton, selectButton, clearButton, deleteButton, selectedCount] { toolbar.addSubview(item) }
        hint.font = .systemFont(ofSize: 11)
        for label in [pagePrefix, pageStatus, selectedCount, empty] { label.font = .systemFont(ofSize: 13) }
        pageNumber.stringValue = "1"
        pageNumber.delegate = self
        pageNumber.target = self
        pageNumber.action = #selector(goToPage)
        pageNumber.setAccessibilityLabel("历史页码")
        for (control, label) in [(goButton, "跳转页码"), (previous, "上一页"), (next, "下一页")] {
            control.setAccessibilityLabel(label)
            control.toolTip = control === goButton ? "跳转到输入的页码" : label
        }
        for item in [next, previous, goButton, pagePrefix, pageNumber, pageStatus] { pagination.addSubview(item) }
        viewport.onPage = { [weak self] delta in
            guard let self else { return }
            // A wheel event leaves the original title click pending until the double-click interval expires.
            go(to: page + delta, cancelOpen: false)
        }
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        viewport.setAccessibilityIdentifier("TeXeed.AI.HistoryViewport")
        rows.setAccessibilityIdentifier("TeXeed.AI.HistoryList")
        rows.setAccessibilityLabel("会话列表")
        rows.setAccessibilityRole(.list)
        viewport.addSubview(rows)
        viewport.addSubview(emptyState)
        emptyState.setAccessibilityIdentifier("TeXeed.AI.HistoryEmpty")
        emptyState.addSubview(empty)
        render()
    }

    override func layout() {
        super.layout()
        let w = max(0, bounds.width - 36), h = max(0, bounds.height - 36)
        body.frame = NSRect(x: 18, y: 18, width: w, height: h)
        searchRow.frame = NSRect(x: 0, y: 0, width: w, height: 30.25)
        search.frame = NSRect(x: 0, y: 0, width: max(0, w-38), height: 30.25)
        searchButton.frame = NSRect(x: w-30, y: 0, width: 30, height: 30.25)
        toolbar.frame = NSRect(x: 0, y: 40.25, width: w, height: 33.29)
        var x: CGFloat = 3
        for (button, width) in [(refreshButton, 54.0), (selectButton, 54.0), (clearButton, 80.0), (deleteButton, 80.0)] {
            button.frame = NSRect(x: x, y: 0, width: width, height: 33.29)
            x += width+6
        }
        placeStatus()
        let hintY: CGFloat = 81.54
        let hintHeight = hint.wrappedHeight(width: w)
        hint.frame = NSRect(x: 0, y: hintY, width: w, height: hintHeight)
        let top = hintY+hintHeight+6
        let listHeight = max(0, h-top-43.29)
        viewport.frame = NSRect(x: 0, y: top, width: w, height: listHeight)
        rows.frame = viewport.bounds
        emptyState.frame = NSRect(x: 12, y: 12, width: max(0, w-12), height: max(0, listHeight-12))
        empty.frame = NSRect(x: 0, y: 0, width: emptyState.bounds.width, height: 17.29)
        pagination.frame = NSRect(x: 0, y: h-33.29, width: w, height: 33.29)
        pagePrefix.frame = NSRect(x: 0, y: 8, width: 13, height: 17.29)
        pageNumber.frame = NSRect(x: 19, y: 0, width: 46, height: 33.29)
        pageStatus.frame = NSRect(x: 71, y: 8, width: min(max(0, w-204), countCaptionWidth), height: 17.29)
        var trailing = w-3
        for button in [next, previous, goButton] {
            let width: CGFloat = button === goButton ? 41 : 39.217
            button.frame = NSRect(x: trailing-width, y: 0, width: width, height: 33.29)
            trailing -= width+6
        }
        let visible = max(1, Int(listHeight / rowHeight))
        if visible != capacity {
            capacity = visible
            cancelPendingClick()
            if edit == nil { render() }
        }
        layoutRows()
    }

    private var countCaptionWidth: CGFloat {
        guard error == nil, !loading else { return pageStatus.intrinsicContentSize.width }
        let digits = String(pages).count + String(matches.count).count
        return 109.7 + CGFloat(digits-3)*7.1
    }

    private func placeStatus() {
        let digits = String(selected.count).count
        let width = min(toolbar.bounds.width, 66.127 + CGFloat(max(0, digits-1))*7.1)
        selectedCount.frame = NSRect(x: toolbar.bounds.width-width, y: 8, width: width, height: 17.29)
    }

    private func layoutRows() {
        for (index, row) in visibleRows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index)*rowHeight, width: rows.bounds.width, height: rowHeight)
            row.layoutSubtreeIfNeeded()
        }
    }

    func handleNavigation(_ event: NSEvent) -> Bool {
        guard event.keyCode == 48, !busy, !isHiddenOrHasHiddenAncestor, let window else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.subtracting(.shift).isEmpty else { return false }
        var target = window.firstResponder as? NSView
        if let editor = target as? NSTextView, editor.isFieldEditor { target = editor.delegate as? NSView }
        let step = flags.contains(.shift) ? -1 : 1
        if let edit {
            if target === edit.input && step > 0 { return window.makeFirstResponder(edit.accept) }
            if target === edit.accept && step < 0 { return window.makeFirstResponder(edit.input) }
            return false
        }
        let chain: [NSView] = [searchButton, search, refreshButton, selectButton, clearButton, deleteButton, rows]
            + visibleRows.flatMap { [$0.check, $0.title] }
            + [next, previous, goButton, pageNumber]
        let enabled = chain.filter { !($0 is NSControl) || ($0 as? NSControl)?.isEnabled == true }
        guard let index = enabled.firstIndex(where: { $0 === target }) else { return false }
        if target === pageNumber && step > 0 && onFocusAfterPaging?() == true { return true }
        let destination = enabled[(index + step + enabled.count) % enabled.count]
        guard window.makeFirstResponder(destination) else { return false }
        if destination === pageNumber {
            (pageNumber.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: 0))
        }
        return true
    }

    private func reset(to newRoot: String, identity: String?) {
        queryTask?.cancel()
        queryTask = nil
        pendingQuery = nil
        stopWatchingRename()
        edit = nil
        root = newRoot
        directoryIdentity = identity
        matches = []
        activeID = nil
        selected = []
        first = 0
        search.clearSearchQuery()
        loading = true
        render()
        fetch(reset: true)
    }

    private func fetch(reset: Bool) {
        guard let root else { return }
        cancelPendingClick()
        pendingQuery = (root, search.stringValue, reset)
        error = nil
        guard queryTask == nil else { return }
        queryTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { queryTask = nil } }
            while let request = pendingQuery, !Task.isCancelled {
                pendingQuery = nil
                do {
                    let catalog = try await AIHistoryService.catalog(root: request.root, identity: directoryIdentity, query: request.query)
                    guard !Task.isCancelled, root == request.root else { return }
                    guard pendingQuery == nil else { continue }
                    let anchor = !request.reset && matches.indices.contains(first) ? matches[first].id : nil
                    matches = catalog.matches
                    activeID = catalog.activeConversationId
                    selected.formIntersection(catalog.allIds)
                    first = request.reset ? 0 : min(anchor.flatMap { id in self.matches.firstIndex { $0.id == id } } ?? first,
                                                    max(0, matches.count - 1))
                    loading = false
                    if edit == nil { render() } else { updateStatus() }
                } catch {
                    guard !Task.isCancelled, root == request.root else { return }
                    if pendingQuery == nil {
                        loading = false
                        report("刷新未完成", error)
                    }
                }
            }
        }
    }

    private func render() {
        let open = openConversationIDs?() ?? []
        selected.subtract(open)
        let entries = Array(matches.dropFirst(first).prefix(capacity))
        let visible = Set(entries.map(\.id))
        // Rebind only rows leaving this viewport. Rows that stay visible keep their focus and identity.
        var available: [AIHistoryRow] = []
        for id in rowViews.keys.filter({ !visible.contains($0) }) {
            guard let row = rowViews.removeValue(forKey: id) else { continue }
            let focused = (window?.firstResponder as? NSView)?.isDescendant(of: row) == true
            row.removeFromSuperview()
            if !focused && !row.check.isHighlighted { available.append(row) }
        }
        let palette = palette ?? Palette(dark: false)
        visibleRows = entries.map { entry in
            let row = rowViews[entry.id] ?? makeRow(entry, reusing: available.popLast())
            row.update(entry: entry, isOpen: open.contains(entry.id), isSelected: selected.contains(entry.id),
                       active: entry.id == activeID, busy: busy, palette: palette)
            return row
        }
        // Adjacent pages can share mounted rows after a resize. Keep the actual
        // subview and accessibility order equal to the updated page order.
        if rows.subviews.count != visibleRows.count || zip(rows.subviews, visibleRows).contains(where: { $0.0 !== $0.1 }) {
            rows.subviews = visibleRows
        }
        layoutRows()
        emptyState.isHidden = !matches.isEmpty || loading
        pageNumber.stringValue = String(page)
        updateStatus()
    }

    private func makeRow(_ entry: AIHistoryEntry, reusing previous: AIHistoryRow?) -> AIHistoryRow {
        let row = previous ?? AIHistoryRow()
        row.bind(entry.id)
        let id = entry.id
        row.check.target = self
        row.check.action = #selector(checkClicked(_:))
        row.title.onClick = { [weak self] count in self?.chooseTitle(id, clicks: count) }
        row.title.onRename = { [weak self] in self?.beginRename(id) }
        row.title.onOpen = { [weak self] in self?.open(id) }
        rows.addSubview(row)
        rowViews[entry.id] = row
        return row
    }

    private var page: Int { first / capacity + 1 }
    private var pages: Int { max(1, (matches.count + capacity - 1) / capacity) }

    private func updateStatus() {
        let previousCaption = pageStatus.stringValue
        selectedCount.stringValue = "已选中 \(selected.count) 条"
        pageStatus.stringValue = error ?? (loading ? "正在读取历史…" : "页，共 \(pages) 页、\(matches.count) 条")
        deleteButton.isEnabled = !busy && !selected.isEmpty
        for button in [searchButton, refreshButton, selectButton, clearButton, next, previous, goButton] {
            button.isEnabled = !busy
        }
        for field in [search, pageNumber] { field.isEnabled = !busy }
        for row in visibleRows {
            row.check.isEnabled = !busy && !row.isOpen
            row.title.isEnabled = !busy
        }
        placeStatus()
        if pageStatus.stringValue != previousCaption { needsLayout = true }
    }

    private func report(_ message: String, _ failure: Error) {
        error = message + "：" + failure.localizedDescription
        updateStatus()
    }

    @objc private func submitSearch() { fetch(reset: true) }
    @objc private func refreshClicked() { refresh() }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === search { fetch(reset: true) }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        (notification.object as? AIHistoryField)?.refreshFieldBorder()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        (notification.object as? AIHistoryField)?.refreshFieldBorder()
    }


    @objc private func selectMatches() {
        cancelPendingClick()
        let open = openConversationIDs?() ?? []
        selected.formUnion(matches.lazy.map(\.id).filter { !open.contains($0) })
        render()
    }

    @objc private func clearSelection() {
        cancelPendingClick()
        selected.removeAll()
        render()
    }

    @objc private func checkClicked(_ sender: NSButton) {
        cancelPendingClick()
        guard let id = sender.identifier?.rawValue else { return }
        if sender.state == .on { selected.insert(id) } else { selected.remove(id) }
        updateStatus()
    }

    @objc private func deleteSelected() {
        guard edit == nil, !busy, !loading, let root, !selected.isEmpty else { return }
        cancelPendingClick()
        let ids = selected
        busy = true
        _ = window?.makeFirstResponder(window)
        updateStatus()
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false; updateStatus() }
            do {
                try await beforeMutation?()
                let result = try await AIHistoryService.delete(root: root, identity: directoryIdentity, ids: ids, openIDs: openConversationIDs?() ?? [])
                guard self.root == root else { return }
                selected.subtract(result.deletedIds)
                onMutation?(result)
                refresh()
            } catch {
                if self.root == root { report("删除未完成", error) }
            }
        }
    }

    @objc private func previousPage() { pageBy(-1) }
    @objc private func nextPage() { pageBy(1) }
    @objc private func goToPage() {
        if let target = Int32(pageNumber.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
            go(to: Int(target))
        } else { render() }
    }
    private func pageBy(_ delta: Int) { go(to: page + delta) }
    private func go(to target: Int, cancelOpen: Bool = true) {
        guard edit == nil, !busy else { return }
        if cancelOpen { cancelPendingClick() }
        if let window, let view = window.firstResponder as? NSView, view.isDescendant(of: rows) {
            window.makeFirstResponder(window)
        }
        first = (min(max(1, target), pages) - 1) * capacity
        render()
    }

    private func cancelPendingClick() {
        openTask?.cancel()
        openTask = nil
        if let pendingClickMonitor { NSEvent.removeMonitor(pendingClickMonitor) }
        pendingClickMonitor = nil
    }

    private func chooseTitle(_ id: String, clicks: Int) {
        cancelPendingClick()
        guard !busy, edit == nil else { return }
        if clicks > 1 { beginRename(id); return }
        pendingClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) {
                cancelPendingClick()
            }
            return event
        }
        openTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) }
            catch { return }
            self?.open(id)
        }
    }

    private func open(_ id: String) {
        cancelPendingClick()
        guard edit == nil, !busy, matches.contains(where: { $0.id == id }) else { return }
        onOpenConversation?(id)
    }

    private func beginRename(_ id: String) {
        cancelPendingClick()
        guard edit == nil, !busy, let entry = matches.first(where: { $0.id == id }),
              let row = rowViews[id] else { return }
        let input = AIHistoryField(.title)
        input.maximumLength = 200
        input.stringValue = entry.title
        input.delegate = self
        input.target = self
        input.action = #selector(saveRename)
        input.setAccessibilityLabel("AI 对话标题")
        let accept = button("✓", #selector(saveRename))
        accept.setAccessibilityLabel("提交标题")
        accept.toolTip = "提交标题"
        if let palette { input.apply(palette) }
        row.startRename(field: input, accept: accept)
        edit = TitleEdit(id: id, input: input, accept: accept)
        input.selectText(nil)
        watchOutsideRename()
        updateStatus()
    }

    private func watchOutsideRename() {
        editMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let edit, let window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
            let controls: [NSControl] = [edit.input, edit.accept]
            let allowed = controls.contains { control in
                control.bounds.contains(control.convert(event.locationInWindow, from: nil))
            }
            guard !allowed else { return event }
            saveRename()
            return nil
        }
    }

    private func stopWatchingRename() {
        if let editMonitor { NSEvent.removeMonitor(editMonitor) }
        editMonitor = nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === pageNumber, selector == #selector(NSResponder.insertNewline(_:)) {
            goToPage()
            return true
        }
        guard control === edit?.input, !busy else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) { cancelRename(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { saveRename(); return true }
        return false
    }

    private func saveWhenHidden() {
        cancelPendingClick()
        guard edit != nil, !busy else { return }
        Task { [weak self] in
            guard let self else { return }
            do { try await finishEditing() }
            catch { report("改名未完成", error) }
        }
    }

    private func cancelRename() {
        stopWatchingRename()
        if let edit { rowViews[edit.id]?.endRename() }
        edit = nil
        _ = window?.makeFirstResponder(window)
        render()
    }

    @objc private func saveRename() {
        guard edit != nil, !busy else { return }
        Task { [weak self] in
            guard let self else { return }
            do { try await commitRename() }
            catch { report("改名未完成", error) }
        }
    }

    private func commitRename() async throws {
        guard let root, let edit, !busy else { return }
        let title = edit.input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { _ = window?.makeFirstResponder(edit.input); return }
        guard title.utf16.count <= 200 else { throw BridgeError(message: "会话标题须为 1 至 200 个字符。") }
        busy = true
        edit.input.isEnabled = false
        edit.accept.isEnabled = false
        updateStatus()
        defer {
            busy = false
            edit.input.isEnabled = true
            edit.accept.isEnabled = true
            updateStatus()
        }
        try await beforeMutation?()
        let result = try await AIHistoryService.rename(root: root, identity: directoryIdentity, id: edit.id, title: title)
        guard self.root == root else { return }
        stopWatchingRename()
        rowViews[edit.id]?.endRename()
        self.edit = nil
        _ = window?.makeFirstResponder(window)
        onMutation?(result)
        refresh()
    }

    private func button(_ label: String, _ action: Selector, kind: AIHistoryButton.Kind = .text) -> AIHistoryButton {
        let button = AIHistoryButton(title: label, kind: kind, target: self, action: action)
        if let palette { button.palette = palette }
        return button
    }
}

@MainActor
private class AIHistoryLayer: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class AIHistoryList: AIHistoryLayer {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
private final class AIHistoryViewport: AIHistoryLayer {
    var onPage: ((Int) -> Void)?
    private var paged = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase.intersection([.began, .ended, .cancelled]).isEmpty == false { paged = false }
        guard event.scrollingDeltaY != 0, event.momentumPhase.isEmpty,
              !event.phase.contains(.ended), !event.phase.contains(.cancelled),
              event.phase.isEmpty || !paged else { return }
        onPage?(event.scrollingDeltaY < 0 ? 1 : -1)
        paged = !event.phase.isEmpty
    }
}

@MainActor
final class AIHistoryLabel: NSTextField {
    var truncatesTail = false
    var ignoresMouse = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        ignoresMouse ? nil : super.hitTest(point)
    }

    private var lines: [CTLine] = []
    private var fittedWidth: CGFloat = -1
    private var leading: CGFloat { (font?.pointSize ?? 13) * 1.33 }

    override var stringValue: String {
        didSet { if stringValue != oldValue { fittedWidth = -1 } }
    }
    override var textColor: NSColor? {
        didSet { if textColor != oldValue { fittedWidth = -1 } }
    }

    func wrappedHeight(width: CGFloat) -> CGFloat {
        fit(width)
        return CGFloat(max(1, lines.count)) * leading
    }

    private func fit(_ width: CGFloat) {
        guard fittedWidth != width else { return }
        fittedWidth = width
        lines.removeAll(keepingCapacity: true)
        guard width > 0, !stringValue.isEmpty else { return }
        let text = AIBranchNavigationTypography.label(stringValue, size: font?.pointSize ?? 13,
                                                      ink: textColor ?? .labelColor, emojiRole: .itemLabel)
        let line = CTLineCreateWithAttributedString(text)
        if truncatesTail, CTLineGetTypographicBounds(line, nil, nil, nil) > width {
            let dots = AIBranchNavigationTypography.label("…", size: font?.pointSize ?? 13, ink: textColor ?? .labelColor)
            if let shortened = CTLineCreateTruncatedLine(line, width, .end, CTLineCreateWithAttributedString(dots)) {
                lines.append(shortened)
            }
            return
        }
        guard cell?.wraps == true, CTLineGetTypographicBounds(line, nil, nil, nil) > width else {
            lines.append(line)
            return
        }
        let setter = CTTypesetterCreateWithAttributedString(text)
        var start = 0
        while start < text.length {
            let length = max(1, CTTypesetterSuggestLineBreak(setter, start, width))
            lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: length)))
            start += length
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        fit(bounds.width)
        let baseline: CGFloat = (font?.pointSize ?? 13) * 1.079
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        for (row, line) in lines.enumerated() {
            let y = baseline + CGFloat(row) * leading
            ctx.textPosition = NSPoint(x: 0, y: isFlipped ? y : bounds.height - y)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }
}

@MainActor
private final class AIHistoryTitleButton: NSButton {
    var onClick: ((Int) -> Void)?
    var onRename: (() -> Void)?
    var onOpen: (() -> Void)?
    private var shaped: CTLine?
    private var ink = NSColor.labelColor
    private var fitted: (width: CGFloat, line: CTLine)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        alignment = .left
        lineBreakMode = .byTruncatingTail
        focusRingType = .none
        target = self
        action = #selector(activate)
    }

    func update(title: String, color: NSColor) {
        self.title = title
        toolTip = title
        setAccessibilityLabel(title)
        ink = color
        shaped = nil
        fitted = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line: CTLine
        if let fitted, fitted.width == bounds.width { line = fitted.line }
        else {
            let full = shaped ?? CTLineCreateWithAttributedString(
                AIBranchNavigationTypography.label(title, size: 16, ink: ink, emojiRole: .itemLabel))
            shaped = full
            if CTLineGetTypographicBounds(full, nil, nil, nil) > bounds.width {
                let ellipsis = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label("…", size: 16, ink: ink))
                line = CTLineCreateTruncatedLine(full, Double(bounds.width), .end, ellipsis) ?? full
            } else { line = full }
            fitted = (bounds.width, line)
        }
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        ctx.textPosition = NSPoint(x: 0, y: isFlipped ? 17.264 : bounds.height - 17.264)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        if window?.firstResponder === self { AIHistoryButton.drawFocus(bounds, color: .secondaryLabelColor) }
    }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onClick?(event.clickCount)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 120 { onRename?() }
        else if event.keyCode == 36 || event.keyCode == 76 { onOpen?() }
        else { super.keyDown(with: event) }
    }

    @objc private func activate() { onOpen?() }
}


@MainActor
private final class AIHistoryRow: AIHistoryLayer {
    let check = AIHistoryButton(title: "", kind: .check, target: nil, action: nil)
    let title = AIHistoryTitleButton()
    private var status: AIHistoryLabel?
    private var field: AIHistoryField?
    private var accept: AIHistoryButton?
    private var color: NSColor?
    private(set) var isOpen = false

    init() {
        super.init(frame: .zero)
        addSubview(check)
        addSubview(title)
    }
    required init?(coder: NSCoder) { nil }

    func bind(_ id: String) {
        identifier = .init(id)
        check.identifier = identifier
        title.identifier = identifier
        check.resetHover()
    }

    func update(entry: AIHistoryEntry, isOpen: Bool, isSelected: Bool, active: Bool, busy: Bool, palette: Palette) {
        self.isOpen = isOpen
        check.isEnabled = !busy && !isOpen
        check.state = isSelected ? .on : .off
        check.toolTip = isOpen ? "会话窗口已打开，关闭后才能删除" : "选择此会话"
        check.setAccessibilityLabel("选择对话：" + entry.title)
        check.palette = palette
        if isOpen {
            if status == nil {
                let label = AIHistoryLabel(labelWithString: "已打开")
                label.font = .systemFont(ofSize: 11)
                label.toolTip = check.toolTip
                addSubview(label)
                status = label
            }
            status?.textColor = palette.chatMuted
        } else if let status {
            status.removeFromSuperview()
            self.status = nil
        }
        let tint = active ? palette.accent : palette.chatInk
        if title.title != entry.title || color != tint {
            title.update(title: entry.title, color: tint)
            color = tint
        }
        needsLayout = true
    }

    func startRename(field: AIHistoryField, accept: AIHistoryButton) {
        self.field = field
        self.accept = accept
        title.isHidden = true
        addSubview(field)
        addSubview(accept)
        layout()
    }

    func endRename() {
        field?.removeFromSuperview()
        accept?.removeFromSuperview()
        field = nil
        accept = nil
        title.isHidden = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let trailing = bounds.width-(accept == nil ? 0 : 30)
        let titleEnd = trailing-(isOpen ? 45 : 0)
        check.frame = NSRect(x: 0, y: 11, width: 28, height: 14)
        title.frame = NSRect(x: 28, y: 7.36, width: max(0,titleEnd-28), height: 21.28)
        status?.frame = NSRect(x: trailing-37, y: 10.685, width: 33, height: 14.63)
        field?.frame = NSRect(x: 28, y: 2, width: max(0,titleEnd-32), height: 32)
        accept?.frame = NSRect(x: trailing, y: 0, width: 30, height: 36)
    }
}

@MainActor
final class AIHistoryField: NSTextField, TeXeedFocusBoundary {
    fileprivate var palette = Palette(dark: false)
    enum Role { case prompt, search, title, page, preciseSearch }
    fileprivate let role: Role
    // Search fields can land between backing pixels on either axis.
    fileprivate var editorInsetX: CGFloat { role == .preciseSearch ? 1 : 0 }
    fileprivate var inputPointSize: CGFloat { role == .title ? 16 : 13 }
    fileprivate var baseline: CGFloat { role == .title ? 15.44 : 12.547 }
    fileprivate var lineHeight: CGFloat { inputPointSize * 1.25 }
    fileprivate var verticalInset: CGFloat { role == .page ? max(0, (bounds.height - 14 - lineHeight) / 2) : 0 }
    fileprivate func viewport(_ frame: NSRect) -> NSRect {
        // The history tab can receive focus before the first layout gives the search row a width.
        return NSRect(x: frame.minX + 9, y: frame.minY + 7,
                      width: max(1, frame.width - 18), height: max(1, frame.height - 14))
    }
    private var searchHovered = false
    private static let searchHoverInk = NSColor(srgbRed: 126/255, green: 180/255, blue: 234/255, alpha: 1)
    var fieldBorder: NSColor {
        if currentEditor() != nil { return palette.practiceFieldFocus }
        return searchHovered ? Self.searchHoverInk : palette.line
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if role == .preciseSearch { searchHovered = true; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if role == .preciseSearch { searchHovered = false; needsDisplay = true }
    }

    fileprivate var horizontalOffset: CGFloat = 0

    func clearSearchQuery() {
        stringValue = ""
        horizontalOffset = 0
    }

    func selectSearchQuery(reopening: Bool) {
        let offset = (currentEditor() as? AIHistoryEditor)?.visibleRect.minX ?? horizontalOffset
        window?.makeFirstResponder(self)
        guard let editor = currentEditor() as? AIHistoryEditor else { return }
        editor.selectAll(nil)
        editor.fit(in: self, restoring: reopening ? .greatestFiniteMagnitude : offset)
    }
    var maximumLength: Int?

    init(_ role: Role = .prompt) {
        self.role = role
        super.init(frame: .zero)
        if role == .preciseSearch {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        cell = AIHistoryFieldCell(textCell: "")
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = .monospacedSystemFont(ofSize: inputPointSize, weight: .regular)
        lineBreakMode = .byClipping
        usesSingleLineMode = true
        cell?.isScrollable = true
        isEditable = true
        isSelectable = true
    }

    required init?(coder: NSCoder) { nil }

    override func textDidChange(_ notification: Notification) {
        if let maximumLength, let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(),
           editor.string.utf16.count > maximumLength {
            var remaining = maximumLength
            let limited = editor.string.prefix { char in
                let count = char.utf16.count
                guard remaining >= count else { return false }
                remaining -= count
                return true
            }
            editor.string = String(limited)
            editor.setSelectedRange(NSRange(location: limited.utf16.count, length: 0))
        }
        super.textDidChange(notification)
        (currentEditor() as? AIHistoryEditor)?.fit(in: self)
    }

    override func layout() {
        super.layout()
        (currentEditor() as? AIHistoryEditor)?.fit(in: self)
    }

    func apply(_ palette: Palette) {
        self.palette = palette
        font = AIComposerTypography.sarasaFont(dark: palette.dark, pointSize: inputPointSize)
            ?? .monospacedSystemFont(ofSize: inputPointSize, weight: .regular)
        textColor = palette.chatInk
        needsDisplay = true
    }

    func keyboardFocusWithinChanged(_ focused: Bool) { needsDisplay = true }
    func refreshFieldBorder() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        palette.sidebar.setFill()
        bounds.fill()
        let focused = currentEditor() != nil
        fieldBorder.setStroke()
        let stroke = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        stroke.lineWidth = 1
        stroke.stroke()
        guard !focused, !stringValue.isEmpty, let font, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(AIReadingEmoji.style(stringValue,
            attributes: [.font: font, .foregroundColor: palette.chatInk]))
        let rect = viewport(bounds)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let offset = min(horizontalOffset, max(0, width + 2 * AIHistoryEditor.padding - rect.width))
        ctx.textPosition = NSPoint(x: rect.minX + AIHistoryEditor.padding - offset,
                                   y: isFlipped ? rect.minY + verticalInset + baseline : rect.maxY - verticalInset - baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

@MainActor
private final class AIHistoryEditor: NSTextView, @preconcurrency NSLayoutManagerDelegate {
    static let padding: CGFloat = 2
    var baseline: CGFloat = 12.547
    var lineHeight: CGFloat = 16.25

    // NSClipView snaps to backing pixels. Keep the prompt line inside a slightly larger
    // host and clip the text at the exact, fractional field coordinates.
    private var promptViewport: NSRect? {
        guard let field = superview?.superview as? AIHistoryField, field.role == .prompt || field.role == .preciseSearch else { return nil }
        return convert(field.viewport(field.bounds), from: field)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let promptViewport else { super.draw(dirtyRect); return }
        NSGraphicsContext.saveGraphicsState()
        promptViewport.clip()
        super.draw(dirtyRect.intersection(promptViewport))
        NSGraphicsContext.restoreGraphicsState()
    }

    // At the right edge the clip rounds the scroll offset to a backing pixel.
    // Keep the text and insertion point at the same position as the inactive field.
    override var textContainerOrigin: NSPoint {
        var origin = super.textContainerOrigin
        guard let viewport = promptViewport else { return origin }
        origin.y = viewport.minY
        if let clip = superview as? NSClipView, let field = clip.superview as? AIHistoryField,
           field.role == .preciseSearch {
            // A floating bookmark panel can also shift the host horizontally by a fraction.
            let limit = max(0, frame.width - viewport.width - 2 * field.editorInsetX)
            let atEnd = clip.bounds.minX > 0 && clip.bounds.maxX >= frame.width - 0.001
            origin.x = viewport.minX - (atEnd ? limit : clip.bounds.minX)
        }
        return origin
    }

    // AppKit resets the clip to the full field when the result count changes width.
    func fit(in field: AIHistoryField, restoring offset: CGFloat? = nil) {
        guard let clip = superview as? NSClipView, clip.superview === field else { return }
        let viewport = field.viewport(field.bounds)
        if clip.automaticallyAdjustsContentInsets { clip.automaticallyAdjustsContentInsets = false }
        if !NSEdgeInsetsEqual(clip.contentInsets, NSEdgeInsets()) { clip.contentInsets = NSEdgeInsets() }
        let host = field.role == .prompt || field.role == .preciseSearch ? viewport.insetBy(dx: -field.editorInsetX, dy: -1) : viewport
        if clip.frame != host { clip.frame = host }
        if frame.origin != .zero { setFrameOrigin(.zero) }
        var origin = clip.bounds.origin
        origin.y = 0
        let selection = selectedRange()
        if let offset {
            origin.x = max(0, min(offset, frame.width - host.width))
        } else if selection.length == 0, selection.location == string.utf16.count,
           let manager = layoutManager, let container = textContainer {
            manager.ensureLayout(for: container)
            let end = manager.usedRect(for: container).maxX + Self.padding
            origin.x = max(0, end - viewport.width)
        }
        if selection.location == 0 && selection.length == 0 { origin.x = 0 }
        if clip.bounds.origin != origin { clip.setBoundsOrigin(origin) }
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let text = board.string(forType: .string),
              let breakIndex = text.firstIndex(where: { $0.isNewline }) else {
            return super.readSelection(from: board, type: type)
        }
        let first = String(text[..<breakIndex])
        let target = selectedRange()
        insertText(first, replacementRange: target)
        setSelectedRange(NSIntersectionRange(NSRange(location: target.location, length: first.utf16.count),
                                             NSRange(location: 0, length: string.utf16.count)))
        return true
    }

    override func keyDown(with event: NSEvent) {
        let field = superview?.superview as? AIHistoryField
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if let field, field.superview is AIMessageSearchBar, !hasMarkedText(),
           modifiers == .control, event.charactersIgnoringModifiers?.lowercased() == "a" {
            field.selectSearchQuery(reopening: false)
            return
        }
        if !hasMarkedText(), event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
           event.keyCode == 115 || event.keyCode == 119 {
            let extend = event.modifierFlags.contains(.shift)
            if event.keyCode == 115 {
                if extend { moveToBeginningOfLineAndModifySelection(nil) } else { moveToBeginningOfLine(nil) }
            } else {
                if extend { moveToEndOfLineAndModifySelection(nil) } else { moveToEndOfLine(nil) }
            }
            if let field {
                // A selection has two endpoints. Reveal the one moved by the key.
                if extend, field.superview is AIMessageSearchBar {
                    fit(in: field, restoring: event.keyCode == 115 ? 0 : .greatestFiniteMagnitude)
                } else {
                    fit(in: field)
                }
            }
            return
        }
        super.keyDown(with: event)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        fragment.pointee.size.height = lineHeight
        used.pointee.size.height = lineHeight
        offset.pointee = baseline
        return true
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let caret = NSRect(x: rect.minX - 0.5, y: textContainerOrigin.y, width: 1, height: lineHeight)
        super.drawInsertionPoint(in: caret, color: color, turnedOn: flag)
    }
}

@MainActor
private final class AIHistoryFieldCell: NSTextFieldCell {
    private var historyEditor: AIHistoryEditor?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard controlView.window != nil, let field = controlView as? AIHistoryField else { return nil }
        if let historyEditor { return historyEditor }
        let editor = AIHistoryEditor(frame: .zero)
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.baseline = field.baseline
        editor.lineHeight = field.lineHeight
        editor.layoutManager?.delegate = editor
        historyEditor = editor
        return editor
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: (view as? AIHistoryField)?.viewport(frame) ?? frame, in: view, editor: editor, delegate: delegate, event: event)
        prepare(editor, in: view)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: (view as? AIHistoryField)?.viewport(frame) ?? frame, in: view, editor: editor, delegate: delegate, start: start, length: length)
        prepare(editor, in: view)
    }

    override func endEditing(_ text: NSText) {
        let field = controlView as? AIHistoryField
        if let editor = text as? AIHistoryEditor {
            field?.horizontalOffset = max(0, editor.visibleRect.minX)
        }
        super.endEditing(text)
        field?.needsDisplay = true
    }

    private func prepare(_ editor: NSText, in view: NSView) {
        guard let editor = editor as? NSTextView, let field = view as? AIHistoryField else { return }
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: field.editorInsetX, height: field.verticalInset)
        editor.textContainer?.lineFragmentPadding = AIHistoryEditor.padding
        (editor as? AIHistoryEditor)?.fit(in: field, restoring: field.horizontalOffset)
        editor.insertionPointColor = field.palette.chatInk
        editor.selectedTextAttributes = [.backgroundColor: field.palette.practiceSelection,
                                         .foregroundColor: field.palette.practiceSelectionInk]
        field.needsDisplay = true
    }
}

@MainActor
private final class AIHistoryButton: NSButton {
    enum Kind { case text, search, check }
    private let kind: Kind
    private var hover = false
    private var tracker: NSTrackingArea?
    var palette = Palette(dark: false) { didSet { needsDisplay = true } }

    init(title: String, kind: Kind, target: AnyObject?, action: Selector?) {
        self.kind = kind
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        setButtonType(kind == .check ? .switch : .momentaryPushIn)
        isBordered = false
        focusRingType = .none
        if !title.isEmpty { setAccessibilityLabel(title) }
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: isEnabled ? .pointingHand : .arrow) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker { removeTrackingArea(tracker) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracker = area
    }
    func resetHover() { hover = false; needsDisplay = true }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        _ = window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(!isEnabled ? 0.4 : (isHighlighted ? 0.7 : 1))
        let chrome = kind == .check ? NSRect(x: 0, y: (bounds.height-13)/2, width: 13, height: 13) : bounds
        let edge = chrome.insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = kind == .check ? 0 : 4
        let outline = NSBezierPath(roundedRect: edge, xRadius: radius, yRadius: radius)
        if isEnabled && hover { palette.composerChoiceHover.setFill(); outline.fill() }
        (kind == .check ? palette.practiceGuide : palette.line).setStroke()
        outline.lineWidth = 1
        outline.stroke()
        palette.chatInk.setStroke()
        if kind == .search {
            let center = NSPoint(x: bounds.midX-2.35, y: bounds.midY+(isFlipped ? -2.35 : 2.35))
            let glass = NSBezierPath(ovalIn: NSRect(x: center.x-5.6, y: center.y-5.6, width: 11.2, height: 11.2))
            glass.move(to: NSPoint(x: center.x+4, y: center.y+(isFlipped ? 4 : -4)))
            glass.line(to: NSPoint(x: center.x+9, y: center.y+(isFlipped ? 9 : -9)))
            glass.lineWidth = 1.2
            glass.stroke()
        } else if kind == .check {
            if state == .on {
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: 3, y: bounds.midY))
                tick.line(to: NSPoint(x: 5.5, y: bounds.midY+(isFlipped ? 2 : -2)))
                tick.line(to: NSPoint(x: 10, y: bounds.midY+(isFlipped ? -3 : 3)))
                tick.lineWidth = 1.5
                tick.stroke()
            }
        } else {
            let label: NSAttributedString
            if (title == "✓" || title == "➜"), let symbol = AIBranchNavigationTypography.symbolFont(size: 13) {
                label = NSAttributedString(string: title, attributes: [.font: symbol, .foregroundColor: palette.chatInk])
            } else {
                label = AIBranchNavigationTypography.label(title, size: 13, ink: palette.chatInk)
            }
            let line = CTLineCreateWithAttributedString(label)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if title == "✓" {
                // Ordinary 13-point horizontal button padding leaves a two-point content slot.
                ctx.clip(to: NSRect(x:14,y:0,width:max(0,bounds.width-28),height:bounds.height))
            }
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
            ctx.textPosition = NSPoint(x: bounds.midX - width / 2, y: bounds.midY + (isFlipped ? 5.382 : -5.382))
            CTLineDraw(line, ctx)
        }
        if window?.firstResponder === self { Self.drawFocus(chrome, color: palette.muted) }
    }

    static func drawFocus(_ bounds: NSRect, color: NSColor) {
        guard bounds.width > 5, bounds.height > 5 else { return }
        let rect = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        rect.setLineDash([1, 1], count: 2, phase: 0)
        color.setStroke()
        rect.lineWidth = 1
        rect.stroke()
    }
}
