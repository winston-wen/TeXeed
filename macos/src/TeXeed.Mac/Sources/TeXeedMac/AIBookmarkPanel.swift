import AppKit

@MainActor final class AIBookmarkPanel: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let inset: CGFloat = 13
    private static let headingHeight: CGFloat = 19.95
    private static let searchHeight: CGFloat = 30.25
    private static let orderHeight: CGFloat = 21.96
    private static let listMaxHeight: CGFloat = 118
    override var isFlipped: Bool { true }
    private let viewport = BookmarkListDocument()
    private let body = BookmarkListDocument()
    private var outerRail: AIStableScrollRail?
    private let heading = AIHistoryLabel(labelWithString: "书签")
    private let queryRow = NSView()
    private let search = AIHistoryField(.preciseSearch)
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
    private let scroll = BookmarkListScroll()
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
        table.onReveal = { [weak self] row in
            guard let self, window?.firstResponder === table, outerRail?.isHidden == false else { return }
            let top = scroll.convert(scroll.bounds, to: body).minY + table.rowTop(row - table.pageStart)
            revealPanel(NSRect(x:0, y:top, width:0, height:AIBookmarkTable.logicalRowHeight))
        }
        table.onBacktab = { [weak self] in
            guard let self else { return }
            _ = enterOrder()
        }
        table.setAccessibilityLabel("用户标签")
        table.setAccessibilityIdentifier("TeXeed.AIBookmarkList")
        document.addSubview(table)
        scroll.contentView = BookmarkClip()
        scroll.documentView = document
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.clipsToBounds = true
        scroll.rail = rail
        scroll.table = table
        rail.setAccessibilityIdentifier("TeXeed.AIBookmarkRail")
        rail.isEnabled = true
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
        list.addSubview(rail)
        list.addSubview(empty)
        viewport.clipsToBounds = true
        viewport.addSubview(body)
        addSubview(viewport)
        for row in [heading, queryRow, sortRow, list] { body.addSubview(row) }
    }

    required init?(coder: NSCoder) { nil }

    private func scrollPanel(to y: CGFloat) {
        let limit = max(0, body.frame.height - viewport.frame.height)
        let offset = min(limit, max(0, y))
        if viewport.bounds.minY != offset {
            viewport.setBoundsOrigin(NSPoint(x:0,y:offset))
            outerRail?.noteMovement()
        }
        outerRail?.doubleValue = limit > 0 ? offset / limit : 0
    }

    override func scrollWheel(with event: NSEvent) {
        guard outerRail?.isHidden == false, event.scrollingDeltaY != 0 else {
            super.scrollWheel(with:event)
            return
        }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY > 0 ? 48.0 : -48.0)
        scrollPanel(to: viewport.bounds.minY - dy)
    }

    override func layout() {
        super.layout()
        // Carry fractional row edges through the whole stack, including the 16 DIP gap below search.
        var box = bounds.insetBy(dx:Self.inset, dy:Self.inset)
        box.size = NSSize(width:max(0,bounds.width - 2 * Self.inset),height:max(0,bounds.height - 2 * Self.inset))
        let height = contentHeight - 2 * Self.inset
        let overflow = height > box.height + 0.001
        if overflow {
            box.size.width = max(0,box.width - AIStableScrollRail.width)
            if outerRail == nil {
                let bar = AIStableScrollRail()
                bar.isEnabled = true
                bar.setAccessibilityIdentifier("TeXeed.AIBookmarkOuterRail")
                bar.applyTheme(dark:palette.dark)
                bar.onDragTo = { [weak self] fraction in
                    guard let self else { return }
                    scrollPanel(to:fraction * (body.frame.height - viewport.frame.height))
                }
                bar.onPage = { [weak self] direction in
                    guard let self else { return }
                    scrollPanel(to:viewport.bounds.minY + CGFloat(direction) * viewport.frame.height)
                }
                addSubview(bar)
                outerRail = bar
            }
            outerRail?.frame = NSRect(x:box.maxX,y:box.minY,width:AIStableScrollRail.width,height:box.height)
            outerRail?.knobProportion = box.height / height
        }
        outerRail?.isHidden = !overflow
        if viewport.frame != box { viewport.frame = box }
        let width = box.width
        let size = NSSize(width:width,height:height)
        if body.frame.size != size { body.setFrameSize(size) }
        scrollPanel(to:viewport.bounds.minY)
        heading.frame = NSRect(x: 0, y: 0, width: width, height: Self.headingHeight)
        queryRow.frame = NSRect(x: 0, y: heading.frame.maxY + 8, width: width, height: Self.searchHeight)
        search.frame = queryRow.bounds
        hint.frame = NSRect(x: 9, y: (Self.searchHeight - 15.96) / 2, width: max(0, width - 13), height: 15.96)
        sortRow.frame = NSRect(x: 0, y: queryRow.frame.maxY + 16, width: width, height: Self.orderHeight)
        order.frame = NSRect(x: max(0, width - 120), y: 0, width: min(width, 120), height: Self.orderHeight)
        list.frame = NSRect(x: 0, y: sortRow.frame.maxY + 4, width: width, height: listHeight)
        let railWidth = rail.isHidden ? 0 : AIStableScrollRail.width
        scroll.frame = NSRect(x: 1, y: 1, width: max(0, width - 2 - railWidth), height: listHeight - 2)
        rail.frame = NSRect(x: scroll.frame.maxX, y: 1, width: railWidth, height: scroll.frame.height)
        empty.frame = NSRect(x: 0, y: 0, width: width, height: 15.96)
        scroll.layoutSubtreeIfNeeded()
        scroll.tile()
        let clip = scroll.bounds.size
        let rowsHeight = table.rowTop(matches.count)
        let remainder = clip.height - table.rowTop(table.rowsPerPage)
        let documentSize = NSSize(width: clip.width + 2, height: max(clip.height, rowsHeight + max(0, remainder)) + 2)
        let tableSize = NSSize(width: clip.width, height: rowsHeight)
        if document.frame.size != documentSize { document.setFrameSize(documentSize) }
        if table.frame.size != tableSize { table.setFrameSize(tableSize) }
        scroll.reflectScrolledClipView(scroll.contentView)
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
        outerRail?.applyTheme(dark:palette.dark)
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

    private func revealPanel(_ target: NSRect) {
        if target.minY < viewport.bounds.minY { scrollPanel(to: target.minY) }
        else if target.maxY > viewport.bounds.maxY { scrollPanel(to: target.maxY - viewport.bounds.height) }
    }

    private func enterOrder() -> Bool {
        revealPanel(sortRow.frame)
        return window?.makeFirstResponder(order) == true
    }

    func enterSearch() -> Bool {
        guard let window else { return false }
        if viewport.bounds.minY > queryRow.frame.minY { scrollPanel(to:queryRow.frame.minY) }
        return window.makeFirstResponder(search)
    }

    func focusSearch() {
        _ = enterSearch()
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
            return enterOrder()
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
        rail.isHidden = height <= Self.listMaxHeight
        needsLayout = true
        onLayoutChange?()
        layoutSubtreeIfNeeded()
        table.showPage(start: 0)
        if let selected, let index = matches.firstIndex(where: { $0.id == selected }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.reveal(index)
        }
    }

    func traverseList(reverse: Bool, reader: NSView) -> Bool {
        guard let window else { return false }
        if window.firstResponder === table {
            if reverse { return enterOrder() }
            let index = table.selectedRow
            guard matches.indices.contains(index) else { return false }
            table.reveal(index)
            guard let cell = table.view(atColumn:0,row:index,makeIfNecessary:true) as? AIBookmarkCell else { return false }
            return window.makeFirstResponder(cell.remove)
        }
        if let remove = window.firstResponder as? BookmarkDeleteButton, remove.isDescendant(of:table) {
            return window.makeFirstResponder(reverse ? table : reader)
        }
        return false
    }

    var canLeaveOrder: Bool {
        window?.firstResponder === order && orderPopup?.isOpen != true && matches.isEmpty
    }

    func moveFocusFromOrder(reverse: Bool) -> Bool {
        guard window?.firstResponder === order, orderPopup?.isOpen != true else { return false }
        if reverse {
            return enterSearch()
        }
        if !matches.isEmpty, window?.makeFirstResponder(table) == true {
            if table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            table.reveal(table.selectedRow)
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

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("bookmarkBackground")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? BookmarkRow ?? BookmarkRow()
        view.identifier = id
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("bookmarkRow")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? AIBookmarkCell ?? AIBookmarkCell(frame: .zero)
        cell.identifier = id
        cell.update(matches[row], palette: palette) { [weak self] id in
            guard let self else { return }
            if matches.count > 1 { _ = window?.makeFirstResponder(table) }
            else { _ = enterSearch() }
            onRemove?(id)
        }
        cell.remove.onReturn = { [weak self] in
            guard let self, matches.indices.contains(table.selectedRow) else { return false }
            openRow(table.selectedRow)
            return true
        }
        return cell
    }
}

@MainActor private final class BookmarkClip: NSClipView {
    // A backing-pixel correction must never change the logical first item.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = proposedBounds
        let step = AIBookmarkTable.logicalRowHeight
        let last = max(0, ((documentRect.height - result.height) / step).rounded())
        result.origin = NSPoint(x: 0, y: min(last, max(0, (result.minY / step).rounded())) * step)
        return result
    }
}

@MainActor private final class BookmarkListScroll: NSScrollView {
    weak var rail: AIStableScrollRail?
    weak var table: AIBookmarkTable?
    private var wheelRemainder: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        guard let table, table.lastPageStart > 0 else { return }
        let steps: Int
        if event.hasPreciseScrollingDeltas {
            if event.phase == .began { wheelRemainder = 0 }
            wheelRemainder -= event.scrollingDeltaY
            steps = Int(wheelRemainder / AIBookmarkTable.logicalRowHeight)
            wheelRemainder -= CGFloat(steps) * AIBookmarkTable.logicalRowHeight
        } else {
            steps = -3 * Int(event.deltaY.rounded(.awayFromZero))
        }
        if steps != 0 { table.showPage(start: table.pageStart + steps) }
    }

    override func tile() {
        // Let the pixel-aligned clip extend slightly beyond the exact scroll view mask.
        let host = bounds.insetBy(dx: -1, dy: -1)
        if contentView.frame.size != host.size { contentView.frame = host }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard let table else { return }
        let corner = convert(bounds.origin, to: documentView)
        let origin = NSPoint(x: corner.x, y: corner.y - table.rowTop(table.pageStart))
        if table.frame.origin != origin { table.setFrameOrigin(origin) }
        guard let rail, !rail.isHidden, table.numberOfRows > 0 else { return }
        // VirtualizingStackPanel measures the track in complete rows, including the last page.
        rail.knobProportion = min(1, CGFloat(table.rowsPerPage) / CGFloat(table.numberOfRows))
        rail.doubleValue = Double(table.pageStart) / Double(max(1, table.lastPageStart))
    }
}

@MainActor private final class BookmarkListDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class BookmarkRow: NSTableRowView {
    private var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(where: { $0.owner === self }) {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                           owner: self, userInfo: nil))
        }
        hover = window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hover && !isSelected else { return }
        NSColor(srgbRed: 38/255, green: 160/255, blue: 218/255, alpha: 31/255).setFill()
        bounds.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let focused = window?.firstResponder === superview
        NSColor(srgbRed: focused ? 38/255 : 218/255, green: focused ? 160/255 : 218/255,
                blue: 218/255, alpha: 61/255).setFill()
        bounds.fill()
    }
}

@MainActor private final class AIBookmarkTable: NSTableView {
    static let logicalRowHeight: CGFloat = 39.29
    var openSelectedRow: ((Int) -> Void)?
    var onBacktab: (() -> Void)?

    var rowsPerPage: Int { max(1, Int((enclosingScrollView?.bounds.height ?? 0) / Self.logicalRowHeight)) }
    var lastPageStart: Int { max(0, numberOfRows - rowsPerPage) }
    var pageStart: Int {
        let top = enclosingScrollView?.contentView.bounds.minY ?? 0
        return min(lastPageStart, max(0, Int(((top + 0.51) / Self.logicalRowHeight).rounded(.down))))
    }

    func rowTop(_ row: Int) -> CGFloat { CGFloat(row) * Self.logicalRowHeight }

    override func rect(ofRow row: Int) -> NSRect {
        NSRect(x: 0, y: rowTop(row), width: bounds.width, height: Self.logicalRowHeight)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect { rect(ofRow: row) }

    // AppKit snaps newly materialized rows to backing pixels and can extend the last
    // column to the overscan clip. Keep both the hit area and content on the logical grid.
    override func layout() {
        super.layout()
        enumerateAvailableRowViews { row, index in
            guard index >= 0, index < self.numberOfRows else { return }
            let box = self.rect(ofRow: index)
            if row.frame != box { row.frame = box }
            if let cell = row.view(atColumn: 0) as? NSView, cell.frame != row.bounds { cell.frame = row.bounds }
        }
    }

    func showPage(start: Int) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let y = rowTop(min(lastPageStart, max(0, start)))
        if abs(clip.bounds.minY - y) > 0.01 {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    var onReveal: ((Int) -> Void)?

    func reveal(_ row: Int) {
        let start = pageStart
        if row < start { showPage(start: row) }
        else if row >= start + rowsPerPage { showPage(start: row - rowsPerPage + 1) }
        onReveal?(row)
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

@MainActor private final class BookmarkDeleteButton: AIBranchNavigationButton {
    var onReturn: (() -> Bool)?
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), !event.isARepeat,
           event.modifierFlags.intersection([.control,.shift,.command,.option]).isEmpty,
           onReturn?() == true { return }
        super.keyDown(with:event)
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var handlesKeyboardActivation: Bool { true }
}

@MainActor private final class AIBookmarkCell: NSTableCellView {
    private final class Dock: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
    }
    private let dock = Dock()
    private let label = AIHistoryLabel(labelWithString: "")
    let remove = BookmarkDeleteButton("×", fire: {})
    private static let removeWidth = 10 + AIBranchNavigationTypography.advance("×", size: 13)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 13)
        label.truncatesTail = true
        label.ignoresMouse = true
        remove.toolTip = "删除标签"
        remove.drawsBorder = false
        remove.textBaselineFromTop = 17.027
        addSubview(dock)
        dock.addSubview(remove)
        dock.addSubview(label)
    }

    override func layout() {
        super.layout()
        dock.frame = bounds.insetBy(dx: 10, dy: 8)
        let x = max(0, dock.bounds.width - Self.removeWidth - 3)
        remove.frame = NSRect(x: x, y: 0, width: Self.removeWidth, height: dock.bounds.height)
        label.frame = NSRect(x: 2, y: 3, width: max(0, x - 7), height: 17.29)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ bookmark: AIBookmark, palette: Palette, onRemove: ((String) -> Void)?) {
        let quote = bookmark.anchor?.quote ?? ""
        label.stringValue = quote.isEmpty ? bookmark.label : bookmark.label + "  " + quote
        label.textColor = palette.chatInk
        remove.apply(palette)
        remove.setAccessibilityLabel("删除标签 " + bookmark.label)
        remove.fire = { onRemove?(bookmark.id) }
    }
}
