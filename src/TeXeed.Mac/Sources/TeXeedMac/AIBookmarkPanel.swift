import AppKit

@MainActor final class AIBookmarkPanel: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let inset: CGFloat = 13
    private static let headingHeight: CGFloat = 19.95
    private static let searchHeight: CGFloat = 30.25
    private static let orderHeight: CGFloat = 21.96
    private static let listMaxHeight: CGFloat = 118
    override var isFlipped: Bool { true }
    private let heading = AIHistoryLabel(labelWithString: "书签")
    private let queryRow = NSView()
    private let search = AIHistoryField(.bookmark)
    private let hint = AIHistoryLabel(labelWithString: "跳转到书签 · ⌘G")
    private let sortRow = NSView()
    private let list = NSView()
    private let order = AIChoicePicker(frame: .zero, pullsDown: false)
    private var orderPopup: AIComposerChoicesPopup?
    private static let orders = [
        AIComposerChoice(id: "document", label: "按行文顺序"),
        AIComposerChoice(id: "alphabetical", label: "按字典序")
    ]
    private let empty = AIHistoryLabel(labelWithString: "没有匹配的书签")
    private let table = AIBookmarkTable()
    private let scroll = NSScrollView()
    private let document = BookmarkListDocument()
    private let rail = AIStableScrollRail()
    private var lastListOffset: CGFloat = 0
    private var listHeight: CGFloat = 21.96
    private var bookmarks: [AIBookmark] = []
    private var matches: [AIBookmark] = []
    private var palette = Palette(dark: true)
    var onOpen: ((AIBookmark) -> Void)?
    var onRemove: ((String) -> Void)?
    var onSort: ((String) -> Void)?
    var onLayoutChange: (() -> Void)?
    var onEscape: (() -> Void)?

    var contentHeight: CGFloat {
        2 * Self.inset + 8 + 16 + 4 + Self.headingHeight + Self.searchHeight + Self.orderHeight + listHeight
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityIdentifier("TeXeed.AIBookmarkPanel")
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        heading.setAccessibilityIdentifier("TeXeed.AIBookmarkHeading")
        heading.font = .systemFont(ofSize: 15)
        hint.font = .systemFont(ofSize: 12)
        hint.ignoresMouse = true
        hint.setAccessibilityElement(false)
        queryRow.addSubview(search)
        queryRow.addSubview(hint)
        search.setAccessibilityLabel("跳转到书签")
        search.setAccessibilityIdentifier("TeXeed.AIBookmarkSearch")
        search.toolTip = "输入书签名称；↑↓ 选择，Tab 补全，Enter 跳转"
        search.delegate = self

        order.addItems(withTitles: Self.orders.map(\.label))
        order.setAccessibilityLabel("书签排序")
        order.setAccessibilityIdentifier("TeXeed.AIBookmarkOrder")
        order.labelSize = 12
        order.focusRingType = .none
        order.target = self
        order.action = #selector(chooseOrder)
        order.onOpen = { [weak self] mouse in self?.openOrder(mouse: mouse) }
        order.onStep = { [weak self] step in
            guard let self else { return }
            selectOrder(at: order.indexOfSelectedItem + step)
        }
        sortRow.addSubview(order)

        table.addTableColumn(NSTableColumn(identifier: .init("bookmark")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = AIBookmarkTable.logicalRowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clickRow)
        table.openSelectedRow = { [weak self] row in self?.openRow(row) }
        table.onBacktab = { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(order)
        }
        table.setAccessibilityLabel("用户标签")
        table.setAccessibilityIdentifier("TeXeed.AIBookmarkList")
        document.addSubview(table)
        scroll.documentView = document
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.verticalScroller = rail
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.autohidesScrollers = false
        scroll.verticalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listBoundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        rail.onDragTo = { [weak table] fraction in
            guard let table else { return }
            table.showPage(start: Int((fraction * CGFloat(table.lastPageStart)).rounded()))
        }
        rail.onPage = { [weak table] step in
            guard let table else { return }
            table.showPage(start: table.pageStart + step * table.rowsPerPage)
        }
        empty.font = .systemFont(ofSize: 12)
        list.addSubview(scroll)
        list.addSubview(empty)
        for row in [heading, queryRow, sortRow, list] { addSubview(row) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // Carry fractional row edges through the whole stack, including the 16 DIP gap below search.
        let width = max(0, bounds.width - 2 * Self.inset)
        heading.frame = NSRect(x: Self.inset, y: Self.inset, width: width, height: Self.headingHeight)
        queryRow.frame = NSRect(x: Self.inset, y: heading.frame.maxY + 8, width: width, height: Self.searchHeight)
        search.frame = queryRow.bounds
        hint.frame = NSRect(x: 9, y: (Self.searchHeight - 15.96) / 2, width: max(0, width - 13), height: 15.96)
        sortRow.frame = NSRect(x: Self.inset, y: queryRow.frame.maxY + 16, width: width, height: Self.orderHeight)
        order.frame = NSRect(x: max(0, width - 120), y: 0, width: min(width, 120), height: Self.orderHeight)
        list.frame = NSRect(x: Self.inset, y: sortRow.frame.maxY + 4, width: width, height: listHeight)
        scroll.frame = NSRect(x: 1, y: 1, width: max(0, width - 2), height: listHeight - 2)
        empty.frame = NSRect(x: 0, y: 0, width: width, height: 15.96)
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView.bounds.size
        let height = table.rowTop(matches.count)
        let remainder = clip.height - table.rowTop(table.rowsPerPage)
        let documentSize = NSSize(width: clip.width, height: max(clip.height, height + max(0, remainder)))
        let tableSize = NSSize(width: clip.width, height: height)
        if document.frame.size != documentSize { document.setFrameSize(documentSize) }
        if table.frame.size != tableSize { table.setFrameSize(tableSize) }
    }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        layer?.backgroundColor = palette.panel.cgColor
        layer?.borderColor = palette.guide.cgColor
        heading.textColor = palette.chatInk
        hint.textColor = palette.chatMuted
        search.apply(palette)
        empty.textColor = palette.chatMuted
        order.palette = palette
        orderPopup?.updateTheme(dark: palette.dark)
        rail.applyTheme(dark: palette.dark)
        table.reloadData()
    }

    @objc private func listBoundsChanged() {
        let offset = scroll.contentView.bounds.minY
        if offset != lastListOffset {
            lastListOffset = offset
            rail.noteMovement()
        }
    }

    func clearSearch() {
        search.clearSearchQuery()
        hint.isHidden = false
        search.currentEditor()?.string = ""
    }

    func closeOrder() { orderPopup?.close(restoreAnchor: false) }

    func containsFocus(_ responder: NSResponder?) -> Bool {
        if let editor = search.currentEditor(), responder === editor { return true }
        guard let view = responder as? NSView else { return false }
        return view === self || view.isDescendant(of: self)
    }

    func focusSearch() {
        window?.makeFirstResponder(search)
        search.currentEditor()?.selectAll(nil)
    }

    func update(_ bookmarks: [AIBookmark], sort: String) {
        self.bookmarks = bookmarks
        order.selectItem(at: sort == "alphabetical" ? 1 : 0)
        filter()
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let command = NSStringFromSelector(selector)
        switch command {
        case "scrollToBeginningOfDocument:", "pageUp:", "scrollPageUp:":
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            return true
        case "scrollToEndOfDocument:", "pageDown:", "scrollPageDown:":
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            return true
        case "insertTab:" where matches.isEmpty:
            return window?.makeFirstResponder(order) == true
        default:
            break
        }
        guard !matches.isEmpty else { return false }
        switch command {
        case "moveDown:", "moveUp:":
            let down = selector == #selector(NSResponder.moveDown(_:))
            let selected = table.selectedRow
            let row = selected < 0 ? (down ? 0 : matches.count - 1) : min(matches.count - 1, max(0, selected + (down ? 1 : -1)))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.reveal(row)
        case "insertTab:", "insertBacktab:":
            let label = matches[max(0, table.selectedRow)].label
            search.stringValue = label
            textView.string = label
            textView.setSelectedRange(NSRange(location: label.utf16.count, length: 0))
            filter()
        case "insertNewline:":
            onOpen?(matches[max(0, table.selectedRow)])
        default: return false
        }
        return true
    }

    private func filter() {
        let selected = matches.indices.contains(table.selectedRow) ? matches[table.selectedRow].id : nil
        hint.isHidden = !search.stringValue.isEmpty
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let bracketed = query.hasPrefix("[") && query.dropFirst().first?.isNumber == true
        let number = bracketed ? String(query.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "]")) : query
        matches = query.isEmpty ? bookmarks : bookmarks.filter { bookmark in
            if bookmark.anchor?.quote.localizedCaseInsensitiveContains(query) == true { return true }
            let label = bookmark.label
            if number.first?.isNumber == true {
                return label.range(of: number, options: [.caseInsensitive, .anchored], locale: .current) != nil ||
                    bracketed && label.localizedCaseInsensitiveContains(query)
            }
            return label.localizedCaseInsensitiveContains(query)
        }
        table.deselectAll(nil)
        table.reloadData()
        empty.isHidden = !matches.isEmpty
        scroll.isHidden = matches.isEmpty
        let height = CGFloat(matches.count) * AIBookmarkTable.logicalRowHeight + 2
        listHeight = matches.isEmpty ? 21.96 : min(Self.listMaxHeight, height)
        scroll.hasVerticalScroller = height > Self.listMaxHeight
        needsLayout = true
        onLayoutChange?()
        layoutSubtreeIfNeeded()
        table.showPage(start: 0)
        if let selected, let index = matches.firstIndex(where: { $0.id == selected }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.reveal(index)
        }
    }

    func moveFocusFromOrder(reverse: Bool) -> Bool {
        guard window?.firstResponder === order, orderPopup?.isOpen != true else { return false }
        if reverse {
            return window?.makeFirstResponder(search) == true
        }
        if !matches.isEmpty, window?.makeFirstResponder(table) == true {
            if table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            return true
        }
        return false
    }

    private func openOrder(mouse: Bool) {
        guard let workspace = AIWorkspaceView.focused(in: window) else { return }
        let popup = orderPopup ?? AIComposerChoicesPopup()
        orderPopup = popup
        let selection = max(0, order.indexOfSelectedItem)
        popup.show(Self.orders, selectedID: Self.orders[selection].id, anchor: order, workspace: workspace,
                   openedFromMouse: mouse, pickerStyle: .bookmarkOrder, onCancel: { [weak self] in self?.onEscape?() }) { [weak self] id in
            if let index = Self.orders.firstIndex(where: { $0.id == id }) { self?.selectOrder(at: index) }
        }
    }

    private func selectOrder(at index: Int) {
        guard Self.orders.indices.contains(index), order.indexOfSelectedItem != index else { return }
        order.selectItem(at: index)
        order.needsDisplay = true
        chooseOrder()
    }

    @objc private func chooseOrder() {
        if Self.orders.indices.contains(order.indexOfSelectedItem) { onSort?(Self.orders[order.indexOfSelectedItem].id) }
    }

    @objc private func clickRow() { openRow(table.clickedRow) }

    private func openRow(_ row: Int) {
        if matches.indices.contains(row) { onOpen?(matches[row]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        table.rowTop(row + 1) - table.rowTop(row)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("bookmarkRow")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? AIBookmarkCell ?? AIBookmarkCell(frame: .zero)
        cell.identifier = id
        cell.update(matches[row], palette: palette, onRemove: onRemove)
        return cell
    }
}

@MainActor private final class BookmarkListDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class AIBookmarkTable: NSTableView {
    static let logicalRowHeight: CGFloat = 39.29
    var openSelectedRow: ((Int) -> Void)?
    var onBacktab: (() -> Void)?

    var rowsPerPage: Int { max(1, Int((enclosingScrollView?.contentSize.height ?? 0) / Self.logicalRowHeight)) }
    var lastPageStart: Int { max(0, numberOfRows - rowsPerPage) }
    var pageStart: Int {
        let top = enclosingScrollView?.contentView.bounds.minY ?? 0
        return min(lastPageStart, max(0, Int(((top + 0.51) / Self.logicalRowHeight).rounded(.down))))
    }

    // Snap row boundaries to keep accumulated offsets stable at any backing scale.
    func rowTop(_ row: Int) -> CGFloat {
        let scale = window?.backingScaleFactor ?? 1
        return (CGFloat(row) * Self.logicalRowHeight * scale).rounded() / scale
    }

    func showPage(start: Int) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let y = rowTop(min(lastPageStart, max(0, start)))
        if abs(clip.bounds.minY - y) > 0.01 {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
        }
    }

    func reveal(_ row: Int) {
        let start = pageStart
        if row < start { showPage(start: row) }
        else if row >= start + rowsPerPage { showPage(start: row - rowsPerPage + 1) }
    }

    override func keyDown(with event: NSEvent) {
        guard numberOfRows > 0 else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 36, 76:
            if selectedRow >= 0 { openSelectedRow?(selectedRow) }
        case 48 where event.modifierFlags.contains(.shift): onBacktab?()
        case 115, 119: choose(event.keyCode == 115 ? 0 : numberOfRows - 1)
        case 125, 126:
            choose(selectedRow < 0 ? 0 : selectedRow + (event.keyCode == 125 ? 1 : -1))
        case 116, 121:
            let bottom = min(numberOfRows - 1, pageStart + rowsPerPage - 1)
            if event.keyCode == 121 {
                if selectedRow < bottom { choose(bottom) }
                else {
                    showPage(start: pageStart + rowsPerPage)
                    choose(pageStart + rowsPerPage - 1)
                }
            } else if selectedRow > pageStart { choose(pageStart) }
            else {
                showPage(start: pageStart - rowsPerPage)
                choose(pageStart)
            }
        default: super.keyDown(with: event)
        }
    }

    private func choose(_ row: Int) {
        let index = min(numberOfRows - 1, max(0, row))
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        reveal(index)
    }
}

@MainActor private final class AIBookmarkCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let remove = ActionButton("×", fire: {})

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remove.setContentHuggingPriority(.required, for: .horizontal)
        remove.toolTip = "删除标签"
        for view in [label, remove] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -2),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            remove.centerYAnchor.constraint(equalTo: centerYAnchor),
            remove.widthAnchor.constraint(greaterThanOrEqualToConstant: 17)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(_ bookmark: AIBookmark, palette: Palette, onRemove: ((String) -> Void)?) {
        let quote = bookmark.anchor?.quote ?? ""
        label.stringValue = quote.isEmpty ? bookmark.label : bookmark.label + "  " + quote
        label.toolTip = quote.isEmpty ? nil : quote
        label.textColor = palette.ink
        remove.contentTintColor = palette.muted
        remove.setAccessibilityLabel("删除标签 " + bookmark.label)
        remove.fire = { onRemove?(bookmark.id) }
    }
}
