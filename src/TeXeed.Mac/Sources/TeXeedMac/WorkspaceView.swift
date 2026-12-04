import AppKit
import WebKit

struct Palette {
    let dark: Bool

    var sidebar: NSColor { color(0x211c1c, 0xf6f8fa) }
    var panel: NSColor { color(0x403838, 0xeaeef2) }
    var editor: NSColor { color(0x2c2525, 0xffffff) }
    var preview: NSColor { color(0x191515, 0xeaeef2) }
    var ink: NSColor { color(0xfff1f3, 0x24292f) }
    var muted: NSColor { color(0xc3b7b8, 0x57606a) }
    var accent: NSColor { color(0xf9cc6c, 0x0969da) }
    var line: NSColor { color(0x403838, 0xd0d7de) }

    private func color(_ darkValue: UInt32, _ lightValue: UInt32) -> NSColor {
        let value = dark ? darkValue : lightValue
        return NSColor(
            srgbRed: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255,
            alpha: 1
        )
    }
}

@MainActor final class ActionButton: NSButton {
    var fire: (() -> Void)?

    convenience init(_ title: String, symbol: String? = nil, fire: @escaping () -> Void) {
        self.init(frame: .zero)
        if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image = icon
            imagePosition = .imageOnly
            setAccessibilityLabel(title)
        } else {
            self.title = title
        }
        toolTip = title
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        target = self
        action = #selector(invoke)
        self.fire = fire
    }

    @objc private func invoke() { fire?() }
}

private final class ChromeSplitView: NSSplitView {
    var line = NSColor.separatorColor
    override var dividerThickness: CGFloat { 2 }
    override var dividerColor: NSColor { line }
}

struct SidebarRow: Equatable {
    let title: String
    var subtitle: String? = nil
    var path: String? = nil
    var line: Int? = nil
    var indent: Int = 0
    var group: String? = nil
    var expanded = true
    var symbol: String? = nil
}

enum SidebarMode: Int, CaseIterable {
    case outline, files, search, bookmarks, labels, todos

    var title: String {
        switch self {
        case .outline: return "文档大纲"
        case .files: return "项目文件"
        case .search: return "全文搜索"
        case .bookmarks: return "书签"
        case .labels: return "标签与引用"
        case .todos: return "待办"
        }
    }

    var glyph: String {
        switch self {
        case .outline: return "list.bullet.indent"
        case .files: return "folder"
        case .search: return "magnifyingglass"
        case .bookmarks: return "bookmark"
        case .labels: return "tag"
        case .todos: return "checklist"
        }
    }

    var key: String {
        switch self {
        case .outline: return "outline"
        case .files: return "files"
        case .search: return "search"
        case .bookmarks: return "bookmarks"
        case .labels: return "labels"
        case .todos: return "todos"
        }
    }

    var filterable: Bool { self == .files || self == .search || self == .bookmarks || self == .labels }
}

@MainActor final class WorkspaceView: NSView, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSSplitViewDelegate, WKNavigationDelegate {
    let editor = SourceEditor(frame: .zero)
    let preview = PDFPreview(frame: .zero)
    let aiPane = AIWorkspaceView(frame: .zero)
    let additionalDocks = AdditionalPDFDocks(frame: NSRect(x: 0, y: 0, width: 380, height: 570))
    private let previewSplit = ChromeSplitView(frame: NSRect(x: 0, y: 0, width: 477, height: 767))
    private let primaryPreviewPane = PreviewDropView(frame: NSRect(x: 0, y: 0, width: 477, height: 767))
    private(set) var previewDockEdge: AdditionalPDFDocks.Edge = .right
    let search = NSSearchField()
    private(set) var mode = SidebarMode.outline
    private var palette = Palette(dark: true)
    private var rows: [SidebarRow] = []
    private var localFilter: [SidebarMode: String] = [:]
    private let split = ChromeSplitView(frame: NSRect(x: 0, y: 0, width: 1260, height: 767))
    private let rail = NSStackView()
    private let sidebar = NSView()
    private let sidebarPane = NSView(frame: NSRect(x: 0, y: 0, width: 294, height: 767))
    private let sidebarTitle = NSTextField(labelWithString: "文档大纲")
    private let priorityZone = PriorityDropZone(frame: NSRect(x: 0, y: 0, width: 245, height: 55))
    private let priorityList = NSStackView()
    private let priorityHeading = NSTextField(labelWithString: "优先显示")
    private let priorityHint = NSTextField(wrappingLabelWithString: "将文件拖到这里，或右键设为优先显示")
    private let priorityScroll = NSScrollView()
    private var priorityHeight: NSLayoutConstraint?
    private var favorites: [String] = []
    private var fileHeading = "项目文件"
    private var sidebarOrder = SidebarMode.allCases
    private var railStartingOrder: [SidebarMode]?
    private var railPanSuppressClicks = false
    private let table = NSTableView()
    private let emptyRows = NSTextField(wrappingLabelWithString: "")
    private let leftTabs = NSStackView()
    private let rightTabs = NSStackView()
    private let leftTabsScroll = NSScrollView()
    private let rightTabsScroll = NSScrollView()
    private let editorPane = NSView(frame: NSRect(x: 296, y: 0, width: 485, height: 767))
    private let previewPane = NSView(frame: NSRect(x: 783, y: 0, width: 477, height: 767))
    private let editorBody = NSView()
    private let previewBody = NSView()
    private let noTab = NSTextField(labelWithString: "从左侧选择文件继续编辑")
    private let status = NSTextField(labelWithString: "就绪")
    private let cursor = NSTextField(labelWithString: "")
    private let outputButton = ActionButton("展开输出", fire: {})
    private let markdownButton = ActionButton("查看排版", fire: {})
    private let stopButton = ActionButton("停止编译", symbol: "stop.fill", fire: {})
    private let compileButton = ActionButton("编译文档", symbol: "play.fill", fire: {})
    private let previewStatus = NSTextField(labelWithString: "等待首次编译")
    private let logs = NSTabView()
    private let logText = NSTextView()
    private let diagnosticStack = NSStackView(frame: NSRect(x: 0, y: 0, width: 390, height: 150))
    private let markdown: WKWebView = {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: config)
    }()
    private lazy var markdownTable = MarkdownTableEditor(web: markdown, overlay: previewBody, source: editor)
    private var markdownLoad: WKNavigation?
    private var bars: [NSView] = []
    private var railButtons: [ActionButton] = []
    private var tabDefinitions: [TabDefinition] = []
    private var previewDefinitions: [TabDefinition] = []
    private var didSizeSplit = false
    private var editorPath: String?
    private var editorContent: String?
    private var showingMarkdown = false
    private var showsPreview = true
    private var isShowingAI = false
    private var showsSidebar = true

    var onMode: ((SidebarMode) -> Void)?
    var onRow: ((SidebarRow) -> Void)?
    var onOpenAsEntry: ((String) -> Void)?
    var onOpenIndependent: ((String) -> Void)?
    var onSearch: ((String) -> Void)?
    var onShowMarkdown: (() -> Void)?
    var onMarkdownTableRefresh: (() -> Void)?
    var onMarkdownTableError: ((String) -> Void)?
    var onBuild: (() -> Void)?
    var onStop: (() -> Void)?
    var onDiagnostic: ((Diagnostic) -> Void)?
    var onExpandGroups: ((Bool) -> Void)?
    var onPriority: ((String, Bool) -> Void)?
    var onSidebarOrder: (([SidebarMode]) -> Void)?
    var onPreviewDock: ((String, AdditionalPDFDocks.Edge?) -> Bool)?
    var filterText: String { search.stringValue }

    struct TabDefinition: Equatable {
        let path: String
        let title: String
        var selected = false
        var changed = false
        var tooltip: String? = nil
        var showsPreview: Bool? = nil
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        addPinned(split, to: self)
        split.addArrangedSubview(sidebarPane)
        split.addArrangedSubview(editorPane)
        split.addArrangedSubview(previewPane)
        sidebarPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 175).priorityActivate(.defaultHigh)
        editorPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 250).priorityActivate(.defaultHigh)
        previewPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).priorityActivate(.defaultHigh)
        buildSidebar()
        buildEditor()
        buildPreview()
        applyTheme(dark: true)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if let column = table.tableColumns.first, table.enclosingScrollView?.contentSize.width ?? 0 > 24 {
            column.width = table.enclosingScrollView?.contentSize.width ?? column.width
        }
        guard !didSizeSplit, split.bounds.width > 650 else { return }
        didSizeSplit = true
        let sash = min(294, split.bounds.width * 0.24)
        split.setPosition(sash, ofDividerAt: 0)
        split.setPosition(sash + (split.bounds.width - sash) * 0.51, ofDividerAt: 1)
    }

    func applyTheme(dark: Bool) {
        palette = Palette(dark: dark)
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        split.line = palette.line
        previewSplit.line = palette.line
        previewSplit.needsDisplay = true
        primaryPreviewPane.accent = palette.accent
        split.needsDisplay = true
        for view in [sidebarPane, sidebar] + bars { paint(view, palette.sidebar) }
        paint(editorPane, palette.editor)
        paint(previewBody, palette.preview)
        for label in [status, cursor, noTab, previewStatus, emptyRows, sidebarTitle, priorityHeading, priorityHint] { label.textColor = palette.muted }
        for button in [outputButton, markdownButton, stopButton, compileButton] { button.contentTintColor = palette.muted }
        table.backgroundColor = palette.sidebar
        logText.backgroundColor = palette.editor
        logText.textColor = palette.muted
        editor.darkTheme = dark
        aiPane.applyTheme(dark: dark)
        tabDefinitions = []
        previewDefinitions = []
        refreshRail()
        table.reloadData()
        rebuildPriority()
    }

    func setRows(_ newRows: [SidebarRow], empty: String) {
        if rows != newRows {
            rows = newRows
            table.reloadData()
        }
        emptyRows.stringValue = rows.isEmpty ? empty : ""
        emptyRows.isHidden = !rows.isEmpty
    }

    func setFileHeading(_ name: String) {
        fileHeading = name
        if mode == .files { sidebarTitle.stringValue = name }
    }

    func setPriority(_ paths: [String]) {
        guard favorites != paths else { return }
        favorites = paths
        rebuildPriority()
    }

    func setSidebarOrder(_ order: [SidebarMode]) {
        var seen: Set<SidebarMode> = []
        let next = (order + SidebarMode.allCases).filter { seen.insert($0).inserted }
        guard next != sidebarOrder else { return }
        sidebarOrder = next
        for button in railButtons {
            rail.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        for mode in sidebarOrder { rail.addArrangedSubview(railButtons[mode.rawValue]) }
    }

    func showEditor(path: String?, text: String, language: String, wrap: Bool, editable: Bool = true) {
        editor.wordWrap = wrap
        editor.isEditable = path != nil && editable
        editor.isHidden = path == nil
        noTab.isHidden = path != nil
        let isMarkdown = language == "Markdown"
        markdownButton.isHidden = !isMarkdown
        if !isMarkdown {
            showingMarkdown = false
            markdown.isHidden = true
            preview.isHidden = isShowingAI
        }
        if let path, editorPath != path || editorContent != text {
            editor.openDocument(path: path, text: text)
        }
        if path == nil {
            if editorPath != nil { editor.clearDocument() }
            editorPath = nil
        }
        else { editorPath = path }
        editorContent = text
        updateCursor(language: language)
    }

    func updateCursor(language: String) {
        let location = editor.location
        cursor.stringValue = editorPath == nil ? "" : "行 \(location.line)，列 \(location.column)  ·  \(language)"
    }

    var isEditingMarkdownTable: Bool { markdownTable.isEditing }
    var hasPendingMarkdownEdit: Bool { markdownTable.hasPendingEdit }
    func flushMarkdownTable() async { await markdownTable.flush() }

    func displayMarkdown(html: String?, formulas: [MarkdownFormula] = [], tables: [MarkdownTable] = [], source: URL) {
        showingMarkdown = html != nil
        markdown.isHidden = html == nil || isShowingAI
        markdownButton.title = showingMarkdown ? "返回 PDF" : "查看排版"
        preview.isHidden = showingMarkdown || isShowingAI
        markdownTable.onRefresh = { [weak self] in self?.onMarkdownTableRefresh?() }
        markdownTable.onError = { [weak self] in self?.onMarkdownTableError?($0) }
        markdownTable.load(tables)
        guard let html else { return }
        let css = palette.dark ? "color:#fff1f3;background:#2c2525" : "color:#24292f;background:#fff"
        let mathStyle = formulas.isEmpty ? "" : MathRenderer.css
        let body = MathRenderer.render(html, formulas: formulas)
        // Markdown files are user content. Local assets can be shown without allowing network loads.
        markdownLoad = markdown.loadHTMLString("""
        <html lang="zh"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src file: data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <style>
        body{\(css);font:16px/1.7 -apple-system,sans-serif;margin:32px;overflow-wrap:anywhere}
        pre{overflow:auto;padding:12px}code,pre{background:rgba(128,128,128,.16);font-family:ui-monospace,monospace}
        table{border-collapse:collapse;display:block;overflow:auto}th,td{border:1px solid #8886;padding:4px 9px}
        [data-texeed-table]{cursor:text}
        .texeed-edit-display{display:block}
        th[data-texeed-table]>p,td[data-texeed-table]>p{margin:0}
        img{max-width:100%}a{color:#489be5}
        \(mathStyle)
        </style></head><body>\(body)</body></html>
        """, baseURL: source.deletingLastPathComponent())
    }

    func setTabs(_ tabs: [TabDefinition], selection: @escaping (String) -> Void, close: @escaping (String) -> Void, show: @escaping (String) -> Void) {
        guard tabDefinitions != tabs else { return }
        tabDefinitions = tabs
        renderTabs(tabs, in: leftTabs, selection: selection, close: close, show: show)
    }

    func setPreviewTabs(_ tabs: [TabDefinition], selection: @escaping (String) -> Void, close: @escaping (String) -> Void) {
        guard previewDefinitions != tabs else { return }
        previewDefinitions = tabs
        renderTabs(tabs, in: rightTabs, selection: selection, close: close, show: nil)
    }

    func showAI(_ showing: Bool) {
        isShowingAI = showing
        if showing { markdownTable.dismiss() }
        aiPane.isHidden = !showing
        preview.isHidden = showing || showingMarkdown
        markdown.isHidden = showing || !showingMarkdown
        previewStatus.isHidden = showing
    }

    func setPreviewStatus(_ text: String) { previewStatus.stringValue = text }

    func setDockGroup(placement: AdditionalPDFDocks.Edge, show: Bool) {
        let layoutChanged = previewSplit.arrangedSubviews.count < 2 || placement != previewDockEdge
        if layoutChanged {
            previewDockEdge = placement
            for child in previewSplit.arrangedSubviews {
                previewSplit.removeArrangedSubview(child)
                child.removeFromSuperview()
            }
            let columns = placement == .left || placement == .right
            previewSplit.isVertical = columns
            let ordered = placement == .left || placement == .top
                ? [additionalDocks as NSView, primaryPreviewPane]
                : [primaryPreviewPane as NSView, additionalDocks]
            for child in ordered { previewSplit.addArrangedSubview(child) }
        }
        let changed = additionalDocks.isHidden == show
        additionalDocks.isHidden = !show
        if layoutChanged || changed {
            previewSplit.adjustSubviews()
        }
    }

    func setPrimaryPreviewVisible(_ visible: Bool) {
        guard primaryPreviewPane.isHidden == visible else { return }
        primaryPreviewPane.isHidden = !visible
        previewSplit.adjustSubviews()
    }

    func dockFraction() -> Double? {
        guard !additionalDocks.isHidden, let first = previewSplit.arrangedSubviews.first else { return nil }
        let extent = previewSplit.isVertical ? previewSplit.bounds.width : previewSplit.bounds.height
        let firstExtent = previewSplit.isVertical ? first.frame.width : first.frame.height
        return extent > 0 ? Double(firstExtent / extent) : nil
    }

    func restoreDockFraction(_ ratio: Double) {
        guard ratio.isFinite, !additionalDocks.isHidden, previewSplit.arrangedSubviews.count == 2 else { return }
        let extent = previewSplit.isVertical ? previewSplit.bounds.width : previewSplit.bounds.height
        previewSplit.setPosition(extent * min(0.82, max(0.18, ratio)), ofDividerAt: 0)
    }

    func sidebarWidth() -> Double? { sidebarPane.isHidden ? nil : Double(sidebarPane.frame.width) }

    func restoreSidebar(visible: Bool, width: Double?) {
        if showsSidebar != visible { toggleSidebar() }
        if visible, let width, width.isFinite { split.setPosition(min(400, max(175, width)), ofDividerAt: 0) }
    }

    var sidebarVisible: Bool { showsSidebar }

    func setStatus(_ text: String, building: Bool, available: Bool) {
        status.stringValue = text
        stopButton.isHidden = !building
        compileButton.isHidden = !available || building
    }

    func setLogs(_ compilation: Compilation?) {
        let newLog = compilation?.log ?? ""
        if logText.string != newLog {
            logText.string = newLog
            for view in diagnosticStack.arrangedSubviews { diagnosticStack.removeArrangedSubview(view); view.removeFromSuperview() }
            for diagnostic in compilation?.diagnostics ?? [] {
                let button = ActionButton(diagnostic.message) { [weak self] in self?.onDiagnostic?(diagnostic) }
                button.alignment = .left
                button.toolTip = "\(diagnostic.path):\(diagnostic.line)"
                diagnosticStack.addArrangedSubview(button)
            }
        }
    }

    func toggleSidebar() {
        showsSidebar.toggle()
        sidebarPane.isHidden = !showsSidebar
        split.adjustSubviews()
    }

    func setPreviewVisible(_ show: Bool) {
        guard showsPreview != show else { return }
        showsPreview = show
        previewPane.isHidden = !show
        split.adjustSubviews()
    }

    func toggleOutput() {
        logs.isHidden.toggle()
        outputButton.title = logs.isHidden ? "展开输出" : "收起输出"
    }

    func changeMode(_ next: SidebarMode, notify: Bool = true) {
        localFilter[mode] = search.stringValue
        mode = next
        sidebarTitle.stringValue = next == .files ? fileHeading : next.title
        priorityZone.isHidden = next != .files
        search.isHidden = !next.filterable
        search.stringValue = localFilter[next] ?? ""
        search.placeholderString = next == .files ? "搜索文件名…" : next == .bookmarks ? "搜索书签…" : "搜索…"
        refreshRail()
        if notify {
            onMode?(next)
            if next == .search { window?.makeFirstResponder(search) }
        }
    }

    private func buildSidebar() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .top
        addPinned(stack, to: sidebarPane)
        rail.orientation = .vertical
        rail.alignment = .centerX
        rail.edgeInsets = NSEdgeInsets(top: 7, left: 3, bottom: 0, right: 3)
        rail.spacing = 4
        rail.widthAnchor.constraint(equalToConstant: 42).isActive = true
        for item in SidebarMode.allCases {
            let button = ActionButton(item.title, symbol: item.glyph) { [weak self] in
                guard let self, !railPanSuppressClicks else { return }
                changeMode(item)
            }
            button.tag = item.rawValue
            let move = NSPanGestureRecognizer(target: self, action: #selector(moveRailButton(_:)))
            button.addGestureRecognizer(move)
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
            railButtons.append(button)
            rail.addArrangedSubview(button)
        }
        stack.addArrangedSubview(rail)
        stack.addArrangedSubview(sidebar)
        sidebar.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.edgeInsets = NSEdgeInsets(top: 9, left: 9, bottom: 6, right: 8)
        addPinned(list, to: sidebar)
        let heading = NSStackView()
        heading.orientation = .horizontal
        sidebarTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.addArrangedSubview(sidebarTitle)
        heading.addArrangedSubview(NSView())
        let expand = ActionButton("全部展开", symbol: "chevron.down.2") { [weak self] in self?.onExpandGroups?(true) }
        let collapse = ActionButton("全部收起", symbol: "chevron.up.2") { [weak self] in self?.onExpandGroups?(false) }
        heading.addArrangedSubview(expand)
        heading.addArrangedSubview(collapse)
        list.addArrangedSubview(heading)
        heading.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -17).isActive = true
        search.delegate = self
        search.isHidden = true
        list.addArrangedSubview(search)
        search.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        configurePriority(in: list, widthOf: heading)
        let listBody = NSView()
        list.addArrangedSubview(listBody)
        listBody.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        listBody.setContentHuggingPriority(.defaultLow, for: .vertical)

        let scroll = NSScrollView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
        column.minWidth = 20
        column.width = 230
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.selectionHighlightStyle = .regular
        table.style = .plain
        table.rowHeight = 27
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chooseRow)
        table.doubleAction = #selector(openRow)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        table.setDraggingSourceOperationMask(.link, forLocal: true)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        addPinned(scroll, to: listBody)
        emptyRows.font = .systemFont(ofSize: 12)
        emptyRows.translatesAutoresizingMaskIntoConstraints = false
        listBody.addSubview(emptyRows)
        NSLayoutConstraint.activate([
            emptyRows.leadingAnchor.constraint(equalTo: listBody.leadingAnchor, constant: 6),
            emptyRows.trailingAnchor.constraint(equalTo: listBody.trailingAnchor, constant: -6),
            emptyRows.topAnchor.constraint(equalTo: listBody.topAnchor, constant: 9)
        ])
    }

    private func configurePriority(in list: NSStackView, widthOf heading: NSView) {
        list.addArrangedSubview(priorityZone)
        priorityZone.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        let size = priorityZone.heightAnchor.constraint(equalToConstant: 55)
        size.priorityActivate(.defaultHigh)
        priorityHeight = size
        priorityZone.isHidden = true
        priorityZone.acceptPath = { [weak self] path in self?.onPriority?(path, true) }
        let contents = NSStackView()
        contents.orientation = .vertical
        contents.alignment = .leading
        contents.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 6, right: 4)
        contents.spacing = 5
        addPinned(contents, to: priorityZone)
        priorityHeading.font = .systemFont(ofSize: 12, weight: .semibold)
        priorityHint.font = .systemFont(ofSize: 11)
        priorityHint.maximumNumberOfLines = 2
        contents.addArrangedSubview(priorityHeading)
        contents.addArrangedSubview(priorityHint)
        priorityHint.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
        priorityList.orientation = .vertical
        priorityList.alignment = .leading
        priorityList.spacing = 3
        priorityScroll.drawsBackground = false
        priorityScroll.hasVerticalScroller = true
        priorityScroll.documentView = priorityList
        priorityScroll.isHidden = true
        contents.addArrangedSubview(priorityScroll)
        priorityScroll.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
        let border = NSBox()
        border.boxType = .separator
        contents.addArrangedSubview(border)
        border.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
    }

    private func rebuildPriority() {
        for item in priorityList.arrangedSubviews { priorityList.removeArrangedSubview(item); item.removeFromSuperview() }
        priorityHint.isHidden = !favorites.isEmpty
        priorityScroll.isHidden = favorites.isEmpty
        priorityHeight?.constant = favorites.isEmpty ? 55 : CGFloat(min(5, favorites.count) * 23 + 34)
        priorityList.setFrameSize(NSSize(width: max(180, priorityZone.bounds.width - 12), height: CGFloat(favorites.count * 23)))
        for path in favorites {
            let title = URL(fileURLWithPath: path).lastPathComponent
            let button = ActionButton(title) { [weak self] in self?.onRow?(.init(title: title, path: path)) }
            button.contentTintColor = palette.muted
            button.toolTip = path
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let menu = NSMenu()
            let action = NSMenuItem(title: "取消优先显示", action: #selector(changePriority(_:)), keyEquivalent: "")
            action.target = self
            action.representedObject = path
            menu.addItem(action)
            button.menu = menu
            priorityList.addArrangedSubview(button)
        }
    }

    @objc private func moveRailButton(_ gesture: NSPanGestureRecognizer) {
        guard let button = gesture.view as? NSButton, let mode = SidebarMode(rawValue: button.tag) else { return }
        switch gesture.state {
        case .began:
            railStartingOrder = sidebarOrder
            railPanSuppressClicks = true
        case .changed:
            let y = gesture.location(in: rail).y
            let previousTop = rail.arrangedSubviews.first.map { rail.isFlipped ? $0.frame.minY : $0.frame.maxY } ?? 0
            let delta = rail.isFlipped ? y - previousTop : previousTop - y
            let index = min(sidebarOrder.count - 1, max(0, Int(delta / 34)))
            guard let from = sidebarOrder.firstIndex(of: mode), from != index else { return }
            var next = sidebarOrder
            next.remove(at: from)
            next.insert(mode, at: index)
            setSidebarOrder(next)
        case .ended:
            let point = gesture.location(in: rail)
            if rail.bounds.contains(point), sidebarOrder != railStartingOrder {
                onSidebarOrder?(sidebarOrder)
            } else if let saved = railStartingOrder { setSidebarOrder(saved) }
            railStartingOrder = nil
            DispatchQueue.main.async { [weak self] in self?.railPanSuppressClicks = false }
        case .cancelled, .failed:
            if let saved = railStartingOrder { setSidebarOrder(saved) }
            railStartingOrder = nil
            railPanSuppressClicks = false
        default: break
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard mode == .files, rows.indices.contains(row), let path = rows[row].path else { return nil }
        let item = NSPasteboardItem()
        item.setString(path, forType: PriorityDropZone.internalType)
        return item
    }

    private func buildEditor() {
        let stack = paneStack(in: editorPane)
        appendTabBar(leftTabsScroll, tabs: leftTabs, to: stack)
        append(editorBody, to: stack)
        editorBody.setContentHuggingPriority(.defaultLow, for: .vertical)
        addPinned(editor, to: editorBody)
        noTab.translatesAutoresizingMaskIntoConstraints = false
        editorBody.addSubview(noTab)
        NSLayoutConstraint.activate([noTab.centerXAnchor.constraint(equalTo: editorBody.centerXAnchor), noTab.centerYAnchor.constraint(equalTo: editorBody.centerYAnchor)])
        append(logs, to: stack, height: 185)
        configureLogs()
        logs.isHidden = true

        let footer = bar(in: stack, height: 29)
        footer.addArrangedSubview(status)
        footer.addArrangedSubview(outputButton)
        footer.addArrangedSubview(compileButton)
        footer.addArrangedSubview(stopButton)
        footer.addArrangedSubview(NSView())
        footer.addArrangedSubview(markdownButton)
        footer.addArrangedSubview(cursor)
        status.font = .systemFont(ofSize: 11)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cursor.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        outputButton.fire = { [weak self] in self?.toggleOutput() }
        markdownButton.fire = { [weak self] in self?.onShowMarkdown?() }
        stopButton.fire = { [weak self] in self?.onStop?() }
        compileButton.fire = { [weak self] in self?.onBuild?() }
        compileButton.widthAnchor.constraint(equalToConstant: 23).isActive = true
        stopButton.widthAnchor.constraint(equalToConstant: 23).isActive = true
    }

    private func buildPreview() {
        addPinned(previewSplit, to: previewPane)
        setDockGroup(placement: .right, show: false)
        primaryPreviewPane.onDrop = { [weak self] path, edge in self?.onPreviewDock?(path, edge) ?? false }
        let stack = paneStack(in: primaryPreviewPane)
        appendTabBar(rightTabsScroll, tabs: rightTabs, to: stack)
        append(previewBody, to: stack)
        previewBody.setContentHuggingPriority(.defaultLow, for: .vertical)
        addPinned(preview, to: previewBody)
        addPinned(markdown, to: previewBody)
        addPinned(aiPane, to: previewBody)
        aiPane.isHidden = true
        markdown.isHidden = true
        markdown.navigationDelegate = self
        let footer = bar(in: stack, height: 29)
        footer.addArrangedSubview(previewStatus)
        footer.addArrangedSubview(NSView())
        previewStatus.font = .systemFont(ofSize: 11)
    }

    private func configureLogs() {
        logs.tabViewType = .topTabsBezelBorder
        let issues = NSTabViewItem(identifier: "issues")
        issues.label = "问题"
        let issuesScroll = NSScrollView()
        issuesScroll.hasVerticalScroller = true
        issuesScroll.drawsBackground = false
        diagnosticStack.orientation = .vertical
        diagnosticStack.alignment = .leading
        diagnosticStack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        issuesScroll.documentView = diagnosticStack
        issues.view = issuesScroll
        let all = NSTabViewItem(identifier: "log")
        all.label = "完整日志"
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        logText.isEditable = false
        logText.isRichText = false
        logText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logText.autoresizingMask = [.width]
        logText.isVerticallyResizable = true
        logText.textContainer?.widthTracksTextView = true
        scroll.documentView = logText
        all.view = scroll
        logs.addTabViewItem(issues)
        logs.addTabViewItem(all)
    }

    private func paneStack(in view: NSView) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        addPinned(stack, to: view)
        return stack
    }

    private func append(_ view: NSView, to stack: NSStackView, height: CGFloat? = nil) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let height { view.heightAnchor.constraint(equalToConstant: height).priorityActivate(.defaultHigh) }
    }

    private func bar(in stack: NSStackView, height: CGFloat) -> NSStackView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 7
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 9)
        bars.append(bar)
        append(bar, to: stack, height: height)
        return bar
    }

    private func appendTabBar(_ scroll: NSScrollView, tabs: NSStackView, to stack: NSStackView) {
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        let document = NSView()
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        tabs.orientation = .horizontal
        tabs.alignment = .centerY
        tabs.spacing = 3
        tabs.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 6)
        addPinned(tabs, to: document)
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])
        bars.append(scroll)
        append(scroll, to: stack, height: 40)
    }

    private func renderTabs(_ tabs: [TabDefinition], in stack: NSStackView, selection: @escaping (String) -> Void, close: @escaping (String) -> Void, show: ((String) -> Void)?) {
        for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
        for item in tabs {
            let chip = NSStackView()
            chip.orientation = .horizontal
            chip.alignment = .centerY
            chip.spacing = 1
            chip.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 5)
            chip.heightAnchor.constraint(equalToConstant: 31).isActive = true
            paint(chip, item.selected ? palette.panel : palette.sidebar)
            chip.layer?.cornerRadius = 4
            if show == nil && item.path.hasPrefix("/") {
                let tab = PDFDockTab(path: item.path)
                tab.setTitleColor(item.selected ? palette.accent : palette.muted)
                tab.activate = { selection(item.path) }
                tab.toolTip = item.tooltip ?? item.path
                tab.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                let layout = NSMenu()
                for (name, edge) in [("拆分到左侧", AdditionalPDFDocks.Edge.left), ("拆分到右侧", .right),
                                     ("拆分到上方", .top), ("拆分到下方", .bottom)] {
                    let menuItem = NSMenuItem(title: name, action: #selector(dockPreview(_:)), keyEquivalent: "")
                    menuItem.target = self
                    menuItem.representedObject = DockAction(path: item.path, edge: edge)
                    layout.addItem(menuItem)
                }
                tab.menu = layout
                chip.addArrangedSubview(tab)
            } else {
                let select = ActionButton(item.changed ? "●  " + item.title : item.title) { selection(item.path) }
                select.contentTintColor = item.selected ? palette.accent : palette.muted
                select.toolTip = item.tooltip ?? item.path
                chip.addArrangedSubview(select)
            }
            if let show, let open = item.showsPreview {
                let showButton = ActionButton("显示对应预览", symbol: open ? "eye" : "eye.slash") { show(item.path) }
                showButton.contentTintColor = palette.muted
                showButton.widthAnchor.constraint(equalToConstant: 21).isActive = true
                chip.addArrangedSubview(showButton)
            }
            let closeButton = ActionButton("关闭 \(item.title)", symbol: "xmark") { close(item.path) }
            closeButton.imageScaling = .scaleProportionallyDown
            closeButton.contentTintColor = palette.muted
            closeButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
            chip.addArrangedSubview(closeButton)
            stack.addArrangedSubview(chip)
        }
    }

    private struct DockAction {
        let path: String
        let edge: AdditionalPDFDocks.Edge
    }

    @objc private func dockPreview(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? DockAction { _ = onPreviewDock?(action.path, action.edge) }
    }

    private func refreshRail() {
        for (item, button) in zip(SidebarMode.allCases, railButtons) {
            button.contentTintColor = item == mode ? palette.accent : palette.muted
            paint(button, item == mode ? palette.panel : palette.sidebar)
            button.layer?.cornerRadius = 4
        }
    }

    @objc private func chooseRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        let row = rows[table.clickedRow]
        if row.group != nil || mode == .files { onRow?(row) }
    }

    @objc private func openRow() {
        guard rows.indices.contains(table.clickedRow) else { return }
        let row = rows[table.clickedRow]
        if mode != .files, row.path != nil {
            var target = row
            target.group = nil
            onRow?(target)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, rows.indices.contains(table.selectedRow) {
            onRow?(rows[table.selectedRow])
        } else {
            super.keyDown(with: event)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        onSearch?(search.stringValue)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].subtitle == nil ? 27 : 39
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let model = rows[row]
        let label = NSTextField(labelWithString: model.title)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = model.title
        label.textColor = palette.muted
        label.font = .systemFont(ofSize: 13, weight: model.group == nil ? .regular : .semibold)
        let line = NSStackView()
        line.orientation = .horizontal
        line.spacing = 5
        line.alignment = .centerY
        line.edgeInsets = NSEdgeInsets(top: 2, left: CGFloat(model.indent * 11 + 4), bottom: 2, right: 3)
        let symbol = model.group == nil ? model.symbol : (model.expanded ? "chevron.down" : "chevron.right")
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let imageView = NSImageView(image: image)
            imageView.contentTintColor = palette.muted
            imageView.widthAnchor.constraint(equalToConstant: 13).isActive = true
            line.addArrangedSubview(imageView)
        }
        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        labels.addArrangedSubview(label)
        if let subtitle = model.subtitle {
            let note = NSTextField(labelWithString: subtitle)
            note.textColor = palette.muted.withAlphaComponent(0.80)
            note.font = .systemFont(ofSize: 10)
            note.lineBreakMode = .byTruncatingTail
            labels.addArrangedSubview(note)
        }
        line.addArrangedSubview(labels)
        return line
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate value: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        index == 0 ? 170 : value + 205
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate value: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        index == 0 ? min(value, 400) : value - 205
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .other,
           navigationAction.request.url?.isFileURL == true || navigationAction.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
    }
}

extension WorkspaceView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard mode == .files, rows.indices.contains(table.clickedRow), let path = rows[table.clickedRow].path else { return }
        if URL(fileURLWithPath: path).pathExtension.lowercased() == "tex" {
            let entry = NSMenuItem(title: "作为主文件打开", action: #selector(openAsEntry(_:)), keyEquivalent: "")
            let independent = NSMenuItem(title: "作为独立项目打开", action: #selector(openIndependent(_:)), keyEquivalent: "")
            for item in [entry, independent] {
                item.target = self
                item.representedObject = path
                menu.addItem(item)
            }
        }
        let item = NSMenuItem(title: favorites.contains(path) ? "取消优先显示" : "优先显示", action: #selector(changePriority(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = path
        menu.addItem(item)
    }

    @objc private func changePriority(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onPriority?(path, !favorites.contains(path)) }
    }

    @objc private func openAsEntry(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onOpenAsEntry?(path) }
    }

    @objc private func openIndependent(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onOpenIndependent?(path) }
    }
}

@MainActor private final class PreviewDropView: NSView {
    var onDrop: ((String, AdditionalPDFDocks.Edge?) -> Bool)?
    var accent = NSColor.controlAccentColor
    private let cue = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([AdditionalPDFDocks.dragType])
        cue.isHidden = true
        addSubview(cue)
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard draggedPath(sender) != nil else { return [] }
        let scope = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        let w = scope.width * 0.28
        let h = scope.height * 0.28
        switch edge(sender) {
        case .left: cue.frame = NSRect(x: 0, y: 0, width: w, height: scope.height)
        case .right: cue.frame = NSRect(x: scope.width - w, y: 0, width: w, height: scope.height)
        case .top: cue.frame = NSRect(x: 0, y: scope.height - h, width: scope.width, height: h)
        case .bottom: cue.frame = NSRect(x: 0, y: 0, width: scope.width, height: h)
        case nil: cue.frame = NSRect(x: 1, y: max(0, scope.height - 39), width: max(0, scope.width - 2), height: 37)
        }
        paint(cue, accent.withAlphaComponent(0.20))
        cue.layer?.borderColor = accent.cgColor
        cue.layer?.borderWidth = 1
        addSubview(cue, positioned: .above, relativeTo: nil)
        cue.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { cue.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cue.isHidden = true
        guard let path = draggedPath(sender) else { return false }
        return onDrop?(path, edge(sender)) == true
    }

    private func draggedPath(_ sender: NSDraggingInfo) -> String? {
        guard sender.draggingSource != nil else { return nil }
        return sender.draggingPasteboard.string(forType: AdditionalPDFDocks.dragType)
    }

    private func edge(_ sender: NSDraggingInfo) -> AdditionalPDFDocks.Edge? {
        let point = convert(sender.draggingLocation, from: nil)
        guard bounds.contains(point), bounds.width > 0, bounds.height > 0 else { return nil }
        let x = point.x / bounds.width
        let y = point.y / bounds.height
        let distances: [(AdditionalPDFDocks.Edge, CGFloat)] = [(.left, x), (.right, 1 - x), (.top, 1 - y), (.bottom, y)]
        guard let target = distances.min(by: { $0.1 < $1.1 }), target.1 < 0.28 else { return nil }
        return target.0
    }
}

@MainActor private final class PriorityDropZone: NSView {
    static let internalType = NSPasteboard.PasteboardType("org.texeed.project-file")
    var acceptPath: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([Self.internalType, .fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggedPaths(sender).isEmpty ? [] : .link
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = draggedPaths(sender)
        for path in paths { acceptPath?(path) }
        return !paths.isEmpty
    }

    private func draggedPaths(_ sender: NSDraggingInfo) -> [String] {
        if let local = sender.draggingPasteboard.string(forType: Self.internalType) { return [local] }
        let files = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        return files?.map(\.path) ?? []
    }
}

@MainActor func paint(_ view: NSView, _ color: NSColor) {
    view.wantsLayer = true
    view.layer?.backgroundColor = color.cgColor
}

@MainActor func addPinned(_ child: NSView, to parent: NSView) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        child.topAnchor.constraint(equalTo: parent.topAnchor),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
    ])
}

extension NSLayoutConstraint {
    @MainActor func priorityActivate(_ priority: NSLayoutConstraint.Priority) {
        self.priority = priority
        isActive = true
    }
}
