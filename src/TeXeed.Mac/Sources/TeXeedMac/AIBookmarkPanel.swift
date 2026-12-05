import AppKit

@MainActor final class AIBookmarkPanel: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let inset: CGFloat = 12
    private static let spacing: CGFloat = 8
    private static let headingHeight: CGFloat = 20
    private static let searchHeight: CGFloat = 32
    private static let orderHeight: CGFloat = 26
    private let search = NSTextField()
    private let order = NSPopUpButton(frame: .zero, pullsDown: false)
    private let empty = NSTextField(labelWithString: "没有匹配的书签")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var listHeight: NSLayoutConstraint?
    private var bookmarks: [AIBookmark] = []
    private var matches: [AIBookmark] = []
    private var palette = Palette(dark: true)
    var onOpen: ((AIBookmark) -> Void)?
    var onRemove: ((String) -> Void)?
    var onSort: ((String) -> Void)?
    var onLayoutChange: (() -> Void)?

    var contentHeight: CGFloat {
        2 * Self.inset + 3 * Self.spacing + Self.headingHeight + Self.searchHeight + Self.orderHeight + (listHeight?.constant ?? 24)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityIdentifier("TeXeed.AIBookmarkPanel")
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1

        let heading = NSTextField(labelWithString: "书签")
        heading.font = .systemFont(ofSize: 15)
        search.placeholderString = "跳转到书签 · ⌘G"
        search.setAccessibilityLabel("跳转到书签")
        search.setAccessibilityIdentifier("TeXeed.AIBookmarkSearch")
        search.toolTip = "输入书签名称；↑↓ 选择，Tab 补全，Enter 跳转"
        search.delegate = self

        order.addItems(withTitles: ["按行文顺序", "按字典序"])
        order.setAccessibilityLabel("书签排序")
        order.setAccessibilityIdentifier("TeXeed.AIBookmarkOrder")
        order.controlSize = .small
        order.target = self
        order.action = #selector(chooseOrder)
        let sortRow = NSStackView(views: [NSView(), order])
        sortRow.orientation = .horizontal
        sortRow.alignment = .centerY

        table.addTableColumn(NSTableColumn(identifier: .init("bookmark")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 23
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clickRow)
        table.setAccessibilityLabel("用户标签")
        table.setAccessibilityIdentifier("TeXeed.AIBookmarkList")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        empty.font = .systemFont(ofSize: 12)
        let list = NSView()
        addPinned(scroll, to: list)
        addPinned(empty, to: list)
        let content = NSStackView(views: [heading, search, sortRow, list])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Self.spacing
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let listHeight = list.heightAnchor.constraint(equalToConstant: 24)
        self.listHeight = listHeight
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            heading.heightAnchor.constraint(equalToConstant: Self.headingHeight),
            search.heightAnchor.constraint(equalToConstant: Self.searchHeight),
            sortRow.heightAnchor.constraint(equalToConstant: Self.orderHeight),
            search.widthAnchor.constraint(equalTo: content.widthAnchor),
            sortRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            list.widthAnchor.constraint(equalTo: content.widthAnchor),
            listHeight
        ])
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        layer?.backgroundColor = palette.sidebar.cgColor
        layer?.borderColor = palette.line.cgColor
        empty.textColor = palette.muted
        table.reloadData()
    }

    func clearSearch() { search.stringValue = "" }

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
        guard !matches.isEmpty else { return false }
        switch NSStringFromSelector(selector) {
        case "moveDown:", "moveUp:":
            let down = selector == #selector(NSResponder.moveDown(_:))
            let selected = table.selectedRow
            let row = selected < 0 ? (down ? 0 : matches.count - 1) : min(matches.count - 1, max(0, selected + (down ? 1 : -1)))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        case "insertTab:":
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
        listHeight?.constant = matches.isEmpty ? 19 : min(118, CGFloat(matches.count) * table.rowHeight)
        onLayoutChange?()
    }

    @objc private func chooseOrder() { onSort?(order.indexOfSelectedItem == 1 ? "alphabetical" : "document") }

    @objc private func clickRow() {
        let row = table.clickedRow
        if matches.indices.contains(row) { onOpen?(matches[row]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("bookmarkRow")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? AIBookmarkCell ?? AIBookmarkCell(frame: .zero)
        cell.identifier = id
        cell.update(matches[row], palette: palette, onRemove: onRemove)
        return cell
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
        let row = NSStackView(views: [label, remove])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        addPinned(row, to: self)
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
