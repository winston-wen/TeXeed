import AppKit

@MainActor
private final class TutorialTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

@MainActor
final class WelcomeView: NSView {
    var onOpen: (() -> Void)?
    var onNew: (() -> Void)?
    var onOpenRecent: ((String) -> Void)?
    var onOpenExample: (() -> Void)?
    var onAISettings: (() -> Void)?
    var onRemoveRecents: ((Set<String>) -> Void)? {
        didSet {
            if onRemoveRecents == nil { selectedPaths.removeAll() }
            refreshRecentSelection()
            needsLayout = true
        }
    }

    private let projects = WelcomeSection()
    private let tutorial = WelcomeSection()
    private let recentsDocument = WelcomeSection()
    private let recentsScroll = NSScrollView()
    private let tutorialScroll = NSScrollView()
    private let tutorialText = TutorialTextView(frame: .zero)
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "TeXeed")
    private let recentsTitle = NSTextField(labelWithString: "最近打开")
    private let selectionSummary = NSTextField(labelWithString: "")
    private let noRecent = NSTextField(labelWithString: "还没有最近打开的项目。")
    private let pager = NSSegmentedControl(labels: ["最近打开", "LaTeX 教程"], trackingMode: .selectOne,
                                           target: nil, action: nil)

    private lazy var openButton = makeButton("打开文档", #selector(openDocument))
    private lazy var newButton = makeButton("新建文档", #selector(newDocument))
    private lazy var exampleButton = makeButton("打开示例", #selector(openExample))
    private lazy var selectAllButton = makeButton("全选", #selector(selectAllRecents))
    private lazy var cancelSelectionButton = makeButton("取消选择", #selector(cancelRecentSelection))
    private lazy var removeButton = makeButton("移除记录", #selector(removeSelectedRecents))
    private lazy var aiButton = makeButton("AI 设置", #selector(openAISettings))
    private lazy var actionButtons = [openButton, newButton, aiButton, exampleButton]
    private lazy var actionSizes = actionButtons.map(\.fittingSize)
    private lazy var selectionActions = makeStack([selectAllButton, cancelSelectionButton, removeButton])

    private struct RecentRow {
        let control: NSButton
        let checkbox: NSButton
        let divider: NSView
    }

    private var recents: [String] = []
    private var recentRows: [RecentRow] = []
    private var selectedPaths: Set<String> = []
    private var dark = true

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    func update(recents: [String], dark: Bool) {
        let colorsChanged = self.dark != dark
        self.dark = dark
        if colorsChanged { applyTheme() }
        if recents != self.recents || colorsChanged {
            self.recents = recents
            selectedPaths.formIntersection(recents)
            rebuildRecentRows()
        }
        refreshRecentSelection()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let compact = bounds.width < 1040 || bounds.height < 560
        let short = bounds.height < 420
        let side: CGFloat = short ? 12 : (compact ? 20 : 48)
        let top: CGFloat = short ? 12 : (compact ? 21 : 42)
        let bottom: CGFloat = compact ? 12 : 32
        let pagerSpace: CGFloat = compact ? 39 : 0
        let contentWidth = max(0, min(1440, bounds.width - side * 2))
        let contentHeight = max(0, bounds.height - top - bottom - pagerSpace)
        let start = (bounds.width - contentWidth) / 2
        let columnWidth = compact ? contentWidth : max(0, (contentWidth - 56) / 2)

        projects.frame = CGRect(x: start, y: top, width: columnWidth, height: contentHeight)
        tutorial.frame = CGRect(x: compact ? start : start + columnWidth + 56,
                               y: top, width: columnWidth, height: contentHeight)
        projects.isHidden = compact && pager.selectedSegment == 1
        tutorial.isHidden = compact && pager.selectedSegment != 1
        pager.isHidden = !compact
        if compact {
            let size = pager.fittingSize
            pager.frame = CGRect(x: max(0, (bounds.width - size.width) / 2),
                                 y: max(0, bounds.height - size.height - 10), width: size.width, height: size.height)
        }

        if !projects.isHidden { layoutProjects(short: short) }
        if !tutorial.isHidden { layoutTutorial(compact: compact) }
    }

    private func configure() {
        wantsLayer = true
        tutorial.wantsLayer = true
        tutorial.layer?.cornerRadius = 12

        let iconURL = Bundle.main.url(forResource: "TeXeed", withExtension: "icns")
            ?? Bundle.main.url(forResource: "TeXeed", withExtension: "png")
        icon.image = iconURL.flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "book.closed", accessibilityDescription: nil)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)

        title.font = .systemFont(ofSize: 29, weight: .semibold)
        recentsTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        selectionSummary.font = .systemFont(ofSize: 12)
        selectionSummary.alignment = .right
        noRecent.font = .systemFont(ofSize: 14)

        for scroll in [recentsScroll, tutorialScroll] {
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
        }
        recentsScroll.documentView = recentsDocument
        recentsScroll.setAccessibilityLabel("最近打开的项目")
        tutorialScroll.documentView = tutorialText
        tutorialText.isEditable = false
        tutorialText.isSelectable = true
        tutorialText.isVerticallyResizable = true
        tutorialText.isHorizontallyResizable = false
        tutorialText.drawsBackground = false
        tutorialText.textContainerInset = .zero
        tutorialText.textContainer?.widthTracksTextView = true
        tutorialText.textContainer?.lineFragmentPadding = 0
        tutorialText.setAccessibilityLabel("LaTeX 教程")

        pager.segmentStyle = .rounded
        pager.selectedSegment = 0
        pager.target = self
        pager.action = #selector(switchCompactPage)

        for child in [icon, title] + actionButtons + [recentsTitle, selectionSummary, recentsScroll, noRecent, selectionActions] {
            projects.addSubview(child)
        }
        tutorial.addSubview(tutorialScroll)
        addSubview(projects)
        addSubview(tutorial)
        addSubview(pager)
        applyTheme()
        refreshRecentSelection()
    }

    private func layoutProjects(short: Bool) {
        let size = projects.bounds.size
        let iconSize: CGFloat = short ? 34 : 46
        icon.frame = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        title.frame = CGRect(x: iconSize + 10, y: (iconSize - title.fittingSize.height) / 2,
                             width: max(0, size.width - iconSize - 10), height: title.fittingSize.height)

        let actionsY = iconSize + (short ? 8 : 13)
        let actionsBottom = layoutActions(y: actionsY, width: size.width)
        let headingY = actionsBottom + (short ? 13 : 24)
        let summaryWidth = min(size.width / 2, selectionSummary.fittingSize.width)
        recentsTitle.frame = CGRect(x: 0, y: headingY, width: max(0, size.width - summaryWidth - 5), height: 23)
        selectionSummary.frame = CGRect(x: size.width - summaryWidth, y: headingY + 3, width: summaryWidth, height: 18)

        let listY = headingY + (short ? 27 : 33)
        if !selectionActions.isHidden {
            place(selectionActions, y: max(listY, size.height - selectionActions.fittingSize.height), width: size.width)
        }
        let listBottom = selectionActions.isHidden ? size.height : selectionActions.frame.minY - 8
        recentsScroll.frame = CGRect(x: 0, y: listY, width: size.width, height: max(0, listBottom - listY))
        noRecent.frame = CGRect(x: 0, y: listY + 5, width: size.width, height: 20)
        layoutRecentRows()
    }

    private func layoutActions(y: CGFloat, width: CGFloat) -> CGFloat {
        let rowHeight = actionSizes.map(\.height).max() ?? 0
        let fullWidth = actionSizes.reduce(0) { $0 + $1.width } + 8 * CGFloat(actionButtons.count - 1)
        let wrapsExample = width < fullWidth
        let spacing: CGFloat = wrapsExample ? 4 : 8
        var x: CGFloat = 0
        var rowY = y
        for (button, size) in zip(actionButtons, actionSizes) {
            if wrapsExample, button === exampleButton {
                x = 0
                rowY += rowHeight + spacing
            }
            let frame = CGRect(x: x, y: rowY + (rowHeight - size.height) / 2, width: size.width, height: size.height)
            if button.frame != frame { button.frame = frame }
            x += size.width + spacing
        }
        return rowY + rowHeight
    }

    private func layoutRecentRows() {
        let viewport = recentsScroll.contentSize
        let rowHeight: CGFloat = 44
        recentsDocument.setFrameSize(NSSize(width: viewport.width, height: CGFloat(recentRows.count) * rowHeight))
        let canRemove = onRemoveRecents != nil
        for (index, row) in recentRows.enumerated() {
            let y = CGFloat(index) * rowHeight
            let x: CGFloat = canRemove ? 26 : 0
            row.divider.frame = CGRect(x: 0, y: y + rowHeight - 1, width: viewport.width, height: 1)
            row.checkbox.frame = CGRect(x: 2, y: y + 11, width: 21, height: 22)
            row.control.frame = CGRect(x: x, y: y + 3, width: max(0, viewport.width - x), height: rowHeight - 6)
        }
    }

    private func layoutTutorial(compact: Bool) {
        let inset: CGFloat = compact ? 18 : 26
        tutorialScroll.frame = tutorial.bounds.insetBy(dx: inset, dy: inset)
        let viewport = tutorialScroll.contentSize
        tutorialText.setFrameSize(NSSize(width: viewport.width, height: tutorialText.frame.height))
        if let manager = tutorialText.layoutManager, let container = tutorialText.textContainer {
            manager.ensureLayout(for: container)
            let height = max(viewport.height, ceil(manager.usedRect(for: container).height))
            tutorialText.setFrameSize(NSSize(width: viewport.width, height: height))
        }
    }

    private func place(_ stack: NSStackView, y: CGFloat, width: CGFloat) {
        let size = stack.fittingSize
        stack.frame = CGRect(x: 0, y: y, width: min(size.width, width), height: size.height)
    }

    private func makeButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .large
        return button
    }

    private func makeStack(_ buttons: [NSButton]) -> NSStackView {
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    private func rebuildRecentRows() {
        for view in recentsDocument.subviews { view.removeFromSuperview() }
        recentRows = recents.enumerated().map { index, path in
            let row = NSButton(title: path, target: self, action: #selector(openRecentProject(_:)))
            row.isBordered = false
            row.alignment = .left
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            row.attributedTitle = NSAttributedString(string: path, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink, .paragraphStyle: style
            ])
            row.cell?.lineBreakMode = .byTruncatingMiddle
            row.tag = index
            row.toolTip = path
            row.setAccessibilityLabel("打开项目：\(path)")

            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRecentSelection(_:)))
            checkbox.tag = index
            checkbox.setAccessibilityLabel("选择记录：\(path)")
            let divider = NSView()
            divider.wantsLayer = true
            divider.layer?.backgroundColor = line.cgColor
            for view in [divider, row, checkbox] { recentsDocument.addSubview(view) }
            return RecentRow(control: row, checkbox: checkbox, divider: divider)
        }
    }

    private func refreshRecentSelection() {
        let canRemove = onRemoveRecents != nil
        let hasRecents = !recents.isEmpty
        let count = selectedPaths.count
        noRecent.isHidden = hasRecents
        recentsScroll.isHidden = !hasRecents
        selectionSummary.isHidden = !hasRecents
        selectionSummary.stringValue = count > 0 ? "已选 \(count) 项" : "\(recents.count) 个项目"
        selectionActions.isHidden = !canRemove || !hasRecents
        selectAllButton.isEnabled = count < recents.count
        cancelSelectionButton.isEnabled = count > 0
        removeButton.isEnabled = count > 0
        for (index, row) in recentRows.enumerated() {
            row.checkbox.isHidden = !canRemove
            row.checkbox.state = selectedPaths.contains(recents[index]) ? .on : .off
        }
    }

    private func applyTheme() {
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        layer?.backgroundColor = color(dark ? 0x2C2525 : 0xFFFFFF).cgColor
        tutorial.layer?.backgroundColor = color(dark ? 0x211C1C : 0xF6F8FA).cgColor
        title.textColor = ink
        recentsTitle.textColor = ink
        selectionSummary.textColor = muted
        noRecent.textColor = muted
        openButton.bezelColor = accent
        tutorialText.textStorage?.setAttributedString(makeTutorial())
    }

    private func makeTutorial() -> NSAttributedString {
        let article = NSMutableAttributedString()
        func paragraph(_ text: String, font: NSFont, textColor: NSColor, spacing: CGFloat, fill: NSColor? = nil) {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = fill == nil ? 4 : 1
            style.paragraphSpacing = spacing
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: textColor, .paragraphStyle: style
            ]
            if let fill { attributes[.backgroundColor] = fill }
            article.append(NSAttributedString(string: text + "\n", attributes: attributes))
        }

        let heading = NSFont.systemFont(ofSize: 17, weight: .semibold)
        let body = NSFont.systemFont(ofSize: 14)
        paragraph("LaTeX 教程", font: .systemFont(ofSize: 22, weight: .semibold), textColor: ink, spacing: 18)
        paragraph("创建与排版", font: heading, textColor: accent, spacing: 7)
        paragraph("新建文档，保存为 main.tex。安装 MacTeX 或 TeX Live 后，中文文档可用 XeLaTeX 排版。按 ⌘S 保存并编译。", font: body, textColor: ink, spacing: 12)
        let source = #"""
        \documentclass{ctexart}
        \begin{document}
        \section{你好，LaTeX}
        这是我的第一份文档。
        \[ E = mc^2 \]
        \end{document}
        """#
        let code = source.split(separator: "\n")
        let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        let codeFill = color(dark ? 0x332C2C : 0xEAEFF3)
        for (index, line) in code.enumerated() {
            paragraph(String(line), font: codeFont, textColor: ink,
                      spacing: index == code.count - 1 ? 18 : 0, fill: codeFill)
        }
        paragraph("章节与公式", font: heading, textColor: accent, spacing: 7)
        paragraph(#"用 \section{标题} 创建章节，空一行开始新段落。行内公式写成 $…$，独立公式写成 \[ … \]。"#,
                  font: body, textColor: ink, spacing: 16)
        paragraph("源码与 PDF", font: heading, textColor: accent, spacing: 7)
        paragraph("按 ⌘J 从源码定位到 PDF。按住 ⌘ 并单击 PDF，跳回对应源码。", font: body, textColor: ink, spacing: 12)
        return article
    }

    private var ink: NSColor { color(dark ? 0xFFF1F3 : 0x1F2328) }
    private var muted: NSColor { color(dark ? 0xC3B7B8 : 0x656D76) }
    private var accent: NSColor { color(dark ? 0xF9CC6C : 0x0969DA) }
    private var line: NSColor { color(dark ? 0x403838 : 0xD0D7DE) }

    private func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    @objc private func openDocument() { onOpen?() }
    @objc private func newDocument() { onNew?() }
    @objc private func openExample() { onOpenExample?() }
    @objc private func openAISettings() { onAISettings?() }
    @objc private func switchCompactPage() { needsLayout = true }

    @objc private func openRecentProject(_ sender: NSButton) {
        guard recents.indices.contains(sender.tag) else { return }
        onOpenRecent?(recents[sender.tag])
    }

    @objc private func toggleRecentSelection(_ sender: NSButton) {
        guard recents.indices.contains(sender.tag) else { return }
        let path = recents[sender.tag]
        if sender.state == .on { selectedPaths.insert(path) } else { selectedPaths.remove(path) }
        refreshRecentSelection()
        needsLayout = true
    }

    @objc private func selectAllRecents() {
        selectedPaths = Set(recents)
        refreshRecentSelection()
        needsLayout = true
    }

    @objc private func cancelRecentSelection() {
        selectedPaths.removeAll()
        refreshRecentSelection()
        needsLayout = true
    }

    @objc private func removeSelectedRecents() {
        if !selectedPaths.isEmpty { onRemoveRecents?(selectedPaths) }
    }
}

private final class WelcomeSection: NSView {
    override var isFlipped: Bool { true }
}
