import AppKit

@MainActor
final class AIHistoryView: NSView, NSTextFieldDelegate {
    var openConversationIDs: (() -> Set<String>)?
    var onOpenConversation: ((String) -> Void)?
    var beforeMutation: (() async throws -> Void)?
    var onMutation: ((AIHistoryMutation) -> Void)?

    private let rowHeight: CGFloat = 36
    private let search = NSTextField(string: "")
    private let selectedCount = NSTextField(labelWithString: "")
    private let pageNumber = NSTextField(string: "1")
    private let pageStatus = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "没有匹配的对话")
    private let viewport = AIHistoryViewport()
    private let rows = NSStackView()
    private lazy var deleteButton = button("删除所选", #selector(deleteSelected))
    private lazy var selectButton = button("全选", #selector(selectMatches))
    private lazy var clearButton = button("取消选择", #selector(clearSelection))
    private var root: String?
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
    private var openTask: Task<Void, Never>?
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
    }

    func show(root requestedRoot: String) {
        rootChange?.cancel()
        if root == requestedRoot { refresh(); return }
        openTask?.cancel()
        if edit != nil {
            rootChange = Task { [weak self] in
                guard let self else { return }
                do {
                    try await finishEditing()
                    if !Task.isCancelled { reset(to: requestedRoot) }
                } catch { report("改名未完成", error) }
            }
        } else {
            reset(to: requestedRoot)
        }
    }

    func refresh() { fetch(reset: false) }

    func applyAppearance(_ palette: Palette) {
        self.palette = palette
        appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        layer?.backgroundColor = palette.editor.cgColor
        for label in [selectedCount, pageStatus, empty] { label.textColor = palette.muted }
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { window?.makeFirstResponder(search) }
        else { saveWhenHidden() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        saveWhenHidden()
    }

    @objc private func viewportResized() {
        let visible = max(1, Int(viewport.bounds.height / rowHeight))
        if visible != capacity {
            capacity = visible
            if edit == nil { render() }
        }
    }

    private func configure() {
        wantsLayer = true
        let fields = NSStackView()
        fields.orientation = .vertical
        fields.distribution = .fill
        fields.alignment = .leading
        fields.spacing = 8
        fields.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fields)

        search.delegate = self
        search.placeholderString = "搜索标题、问题或回答"
        search.setAccessibilityLabel("搜索 AI 历史对话")
        search.target = self
        search.action = #selector(submitSearch)
        let searchButton = button("搜索", #selector(submitSearch))
        searchButton.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索历史对话")
        searchButton.imagePosition = .imageOnly
        searchButton.toolTip = "搜索标题、问题或回答"
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let help = NSTextField(wrappingLabelWithString: "单击标题打开，双击标题改名；已打开的会话须先关闭窗口才能删除")
        help.font = .systemFont(ofSize: 11)
        for item in [help, selectedCount, empty] { item.textColor = .secondaryLabelColor }
        let toolbar = horizontal([button("刷新", #selector(refreshClicked)), selectButton, clearButton, deleteButton,
                                  NSView(), selectedCount])
        pageNumber.alignment = .center
        pageNumber.target = self
        pageNumber.action = #selector(goToPage)
        pageNumber.setAccessibilityLabel("历史页码")
        pageNumber.widthAnchor.constraint(equalToConstant: 46).isActive = true
        let go = button("➜", #selector(goToPage))
        let previous = button("←", #selector(previousPage))
        let next = button("→", #selector(nextPage))
        for (control, label) in [(go, "跳转页码"), (previous, "上一页"), (next, "下一页")] {
            control.setAccessibilityLabel(label)
            control.toolTip = label
        }
        let pages = horizontal([NSTextField(labelWithString: "第"), pageNumber, pageStatus,
                                NSView(), go, previous, next])
        viewport.onPage = { [weak self] delta in self?.pageBy(delta) }
        viewport.wantsLayer = true
        viewport.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportResized),
                                               name: NSView.frameDidChangeNotification, object: viewport)
        viewport.layer?.masksToBounds = true
        viewport.setContentHuggingPriority(.defaultLow, for: .vertical)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        for item in [rows, empty] {
            item.translatesAutoresizingMaskIntoConstraints = false
            viewport.addSubview(item)
        }
        for item in [horizontal([search, searchButton]), toolbar, help, viewport, pages] {
            fields.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            fields.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            fields.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            fields.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            fields.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            rows.topAnchor.constraint(equalTo: viewport.topAnchor),
            rows.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: viewport.trailingAnchor),
            empty.topAnchor.constraint(equalTo: viewport.topAnchor, constant: 12),
            empty.leadingAnchor.constraint(equalTo: viewport.leadingAnchor, constant: 12),
            viewport.heightAnchor.constraint(greaterThanOrEqualToConstant: rowHeight)
        ])
        render()
    }

    private func reset(to newRoot: String) {
        queryTask?.cancel()
        stopWatchingRename()
        edit = nil
        root = newRoot
        matches = []
        activeID = nil
        selected = []
        first = 0
        search.stringValue = ""
        loading = true
        render()
        fetch(reset: true)
    }

    private func fetch(reset: Bool, delay: Bool = false) {
        guard let root else { return }
        openTask?.cancel()
        queryTask?.cancel()
        let query = search.stringValue
        loading = true
        error = nil
        updateStatus()
        queryTask = Task { [weak self] in
            do {
                if delay { try await Task.sleep(for: .milliseconds(120)) }
                let catalog = try await AIHistoryService.catalog(root: root, query: query)
                guard !Task.isCancelled, let self, self.root == root else { return }
                let anchor = !reset && matches.indices.contains(first) ? matches[first].id : nil
                matches = catalog.matches
                activeID = catalog.activeConversationId
                selected.formIntersection(catalog.allIds)
                first = reset ? 0 : min(anchor.flatMap { id in self.matches.firstIndex { $0.id == id } } ?? first,
                                        max(0, matches.count - 1))
                loading = false
                if edit == nil { render() } else { updateStatus() }
            } catch {
                guard !Task.isCancelled, let self, self.root == root else { return }
                loading = false
                report("刷新未完成", error)
            }
        }
    }

    private func render() {
        let open = openConversationIDs?() ?? []
        selected.subtract(open)
        for item in rows.arrangedSubviews {
            rows.removeArrangedSubview(item)
            item.removeFromSuperview()
        }
        for entry in matches.dropFirst(first).prefix(capacity) {
            let isOpen = open.contains(entry.id)
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(checkClicked(_:)))
            check.identifier = NSUserInterfaceItemIdentifier(entry.id)
            check.widthAnchor.constraint(equalToConstant: 20).isActive = true
            check.state = selected.contains(entry.id) ? .on : .off
            check.isEnabled = !busy && !isOpen
            check.toolTip = isOpen ? "会话窗口已打开，关闭后才能删除" : "选择此会话"
            check.setAccessibilityLabel("选择对话：" + entry.title)
            let title = AIHistoryTitleButton(entry.title,
                                            color: entry.id == activeID ? (palette?.accent ?? .controlAccentColor)
                                                : (palette?.ink ?? .labelColor))
            title.identifier = NSUserInterfaceItemIdentifier(entry.id)
            title.onClick = { [weak self] count in self?.chooseTitle(entry.id, clicks: count) }
            title.onRename = { [weak self] in self?.beginRename(entry.id) }
            title.onOpen = { [weak self] in self?.open(entry.id) }
            let status = NSTextField(labelWithString: isOpen ? "已打开" : "")
            status.font = .systemFont(ofSize: 11)
            status.textColor = .secondaryLabelColor
            let row = horizontal([check, title, status])
            row.identifier = NSUserInterfaceItemIdentifier(entry.id)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
        }
        empty.isHidden = !matches.isEmpty || loading
        pageNumber.stringValue = String(page)
        updateStatus()
    }

    private var page: Int { first / capacity + 1 }
    private var pages: Int { max(1, (matches.count + capacity - 1) / capacity) }

    private func updateStatus() {
        selectedCount.stringValue = "已选中 \(selected.count) 条"
        pageStatus.stringValue = error ?? (loading ? "正在读取历史…" : "页，共 \(pages) 页、\(matches.count) 条")
        deleteButton.isEnabled = !busy && !loading && edit == nil && !selected.isEmpty
        selectButton.isEnabled = !busy && !loading && edit == nil
        clearButton.isEnabled = !busy && edit == nil
    }

    private func report(_ message: String, _ failure: Error) {
        error = message + "：" + failure.localizedDescription
        updateStatus()
    }

    @objc private func submitSearch() { fetch(reset: true) }
    @objc private func refreshClicked() { refresh() }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === search { fetch(reset: true, delay: true) }
    }

    @objc private func selectMatches() {
        openTask?.cancel()
        let open = openConversationIDs?() ?? []
        selected.formUnion(matches.lazy.map(\.id).filter { !open.contains($0) })
        render()
    }

    @objc private func clearSelection() {
        openTask?.cancel()
        selected.removeAll()
        render()
    }

    @objc private func checkClicked(_ sender: NSButton) {
        openTask?.cancel()
        guard let id = sender.identifier?.rawValue else { return }
        if sender.state == .on { selected.insert(id) } else { selected.remove(id) }
        updateStatus()
    }

    @objc private func deleteSelected() {
        guard edit == nil, !busy, !loading, let root, !selected.isEmpty else { return }
        openTask?.cancel()
        let ids = selected
        busy = true
        updateStatus()
        Task { [weak self] in
            guard let self else { return }
            defer { busy = false; updateStatus() }
            do {
                try await beforeMutation?()
                let result = try await AIHistoryService.delete(root: root, ids: ids, openIDs: openConversationIDs?() ?? [])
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
        if let target = Int(pageNumber.stringValue) { go(to: target) }
    }
    private func pageBy(_ delta: Int) { go(to: page + delta) }
    private func go(to target: Int) {
        guard edit == nil, !busy else { return }
        openTask?.cancel()
        first = (min(max(1, target), pages) - 1) * capacity
        render()
    }

    private func chooseTitle(_ id: String, clicks: Int) {
        openTask?.cancel()
        guard !busy, edit == nil else { return }
        if clicks > 1 { beginRename(id); return }
        openTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) }
            catch { return }
            self?.open(id)
        }
    }

    private func open(_ id: String) {
        openTask?.cancel()
        guard edit == nil, !busy, matches.contains(where: { $0.id == id }) else { return }
        onOpenConversation?(id)
    }

    private func beginRename(_ id: String) {
        openTask?.cancel()
        guard edit == nil, !busy, let entry = matches.first(where: { $0.id == id }),
              let row = rows.arrangedSubviews.first(where: { $0.identifier?.rawValue == id }) as? NSStackView,
              let title = row.arrangedSubviews.first(where: { $0 is AIHistoryTitleButton }) else { return }
        let input = NSTextField(string: entry.title)
        input.font = .systemFont(ofSize: 16)
        input.delegate = self
        input.target = self
        input.action = #selector(saveRename)
        input.setAccessibilityLabel("AI 对话标题")
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let accept = button("✓", #selector(saveRename))
        accept.setAccessibilityLabel("提交标题")
        row.removeArrangedSubview(title)
        title.removeFromSuperview()
        row.insertArrangedSubview(input, at: 1)
        row.addArrangedSubview(accept)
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
        guard control === edit?.input, selector == #selector(NSResponder.cancelOperation(_:)), !busy else { return false }
        cancelRename()
        return true
    }

    private func saveWhenHidden() {
        openTask?.cancel()
        guard edit != nil, !busy else { return }
        Task { [weak self] in
            guard let self else { return }
            do { try await finishEditing() }
            catch { report("改名未完成", error) }
        }
    }

    private func cancelRename() {
        stopWatchingRename()
        edit = nil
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
        guard !title.isEmpty, title.utf16.count <= 200 else { throw BridgeError(message: "会话标题须为 1 至 200 个字符。") }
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
        let result = try await AIHistoryService.rename(root: root, id: edit.id, title: title)
        guard self.root == root else { return }
        stopWatchingRename()
        self.edit = nil
        onMutation?(result)
        refresh()
    }

    private func button(_ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: label, target: self, action: action)
        button.isBordered = false
        button.bezelStyle = .inline
        return button
    }

    private func horizontal(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        return row
    }
}

@MainActor
private final class AIHistoryViewport: NSView {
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
private final class AIHistoryTitleButton: NSButton {
    var onClick: ((Int) -> Void)?
    var onRename: (() -> Void)?
    var onOpen: (() -> Void)?

    init(_ title: String, color: NSColor) {
        super.init(frame: .zero)
        isBordered = false
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 16), .foregroundColor: color, .paragraphStyle: style
        ])
        alignment = .left
        lineBreakMode = .byTruncatingTail
        toolTip = title
        setAccessibilityLabel(title)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        target = self
        action = #selector(activate)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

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
