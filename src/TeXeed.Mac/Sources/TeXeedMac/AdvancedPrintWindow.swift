import AppKit
import UniformTypeIdentifiers

@MainActor final class AdvancedPrintWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    static func open(source: PDFPrintSource, owner: NSWindow?) {
        guard owner?.attachedSheet == nil else { return }
        let printWindow = AdvancedPrintWindow(source: source, asSheet: owner != nil)
        guard let window = printWindow.window else { return }
        printWindow.keepAlive = printWindow
        if let owner {
            window.appearance = owner.appearance
            owner.beginSheet(window) { [weak printWindow] _ in printWindow?.close() }
        } else {
            printWindow.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
    }

    static func open(url: URL, viewport: PDFPrintViewport, owner: NSWindow?) throws {
        let source = try PDFPrintSource(data: Data(contentsOf: url), title: url.deletingPathExtension().lastPathComponent,
                                        readingPage: viewport.pageIndex, visiblePageRect: viewport.visiblePageRect, originalURL: url)
        open(source: source, owner: owner)
    }

    private let source: PDFPrintSource
    private var keepAlive: AdvancedPrintWindow?
    private var faces: [PDFPrintFace] = []
    private var options = PDFPrintOptions()
    private var pageSettings = PDFPrintPageSettings()
    private var outputResolution = 300
    private var outputColor = PDFPrintColor.color
    private var profiles: [PDFPrintDevice.Profile] = []
    private var deviceProfiles: [(String, PDFPrintPaperRequest, PDFPrintDevice.Profile)] = []
    private var deviceTemplate: NSPrintInfo?
    private var phase: Task<Void, Never>?
    private var update: Task<Void, Never>?
    private var imageUpdate: Task<Void, Never>?
    private var duplexUpdate: Task<Void, Never>?
    private var duplexChoice = PDFPrintDuplex.single
    private var pageIndex: Int
    private var busy = false
    private var printable = false
    private var zoom: CGFloat?
    private var detailPreview: AdvancedPrintDetail?

    private let form = NSStackView()
    private let device = NSPopUpButton()
    private let deviceSettings = NSButton(title: "打印机属性…", target: nil, action: nil)
    private let scope: [NSButton]
    private let range = AdvancedPrintWindow.field("")
    private let parity = AdvancedPrintWindow.radioButtons(["不分奇偶", "奇数页", "偶数页"])
    private let reverse = NSButton(checkboxWithTitle: "逆序打印", target: nil, action: nil)
    private let actualPages = NSTextField(wrappingLabelWithString: "")
    private let mode = NSSegmentedControl(labels: ["单页", "每张多页", "小册子", "海报"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let scaleModes = AdvancedPrintWindow.radioButtons(["适合可打印区域", "实际大小", "仅缩小大页", "自定义倍率"])
    private let scale = PrintScaleField(frame: .zero)
    private let nUp = AdvancedPrintWindow.popup(["2 页", "4 页", "6 页", "9 页", "16 页"], selected: 1)
    private let order = AdvancedPrintWindow.popup(["先行后列", "先列后行"])
    private let border = NSButton(checkboxWithTitle: "绘制页面边框", target: nil, action: nil)
    private let binding = AdvancedPrintWindow.popup(["左侧装订", "右侧装订"])
    private let bookletSide = AdvancedPrintWindow.popup(["正反两面", "仅正面", "仅背面"])
    private let posterScale = PrintScaleField(frame: .zero)
    private let overlap = AdvancedPrintWindow.field("5")
    private let cutMarks = NSButton(checkboxWithTitle: "显示拼接辅助线", target: nil, action: nil)
    private let orientation = AdvancedPrintWindow.popup(["自动", "纵向", "横向"])
    private let sourcePaper = NSButton(checkboxWithTitle: "按 PDF 页面尺寸选择纸张", target: nil, action: nil)
    private let gray = NSButton(checkboxWithTitle: "灰度打印", target: nil, action: nil)
    private let content = AdvancedPrintWindow.popup(["文档与批注", "仅文档", "仅批注"])
    private let copies = AdvancedPrintWindow.field("1")
    private let collate = NSButton(checkboxWithTitle: "逐份打印", target: nil, action: nil)
    private let duplex = NSPopUpButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let sheetInfo = NSTextField(wrappingLabelWithString: "")
    private let faceNumber = AdvancedPrintWindow.field("1")
    private let faceCount = NSTextField(labelWithString: " / 1 面")
    private let previous = NSButton(title: "上一面", target: nil, action: nil)
    private let next = NSButton(title: "下一面", target: nil, action: nil)
    private let printButton = NSButton(title: "打印", target: nil, action: nil)
    private let exportButton = NSButton(title: "保存排版 PDF…", target: nil, action: nil)
    private let dismissButton = NSButton(title: "取消", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消当前任务", target: nil, action: nil)
    private let preview = AdvancedPrintPreview()
    private let previewScroll = PrintPreviewScrollView()
    private var singleControls: NSView?
    private var multipleControls: NSView?
    private var bookletControls: NSView?
    private var posterControls: NSView?

    init(source: PDFPrintSource, asSheet: Bool = false) {
        self.source = source
        pageIndex = source.readingPage
        scope = Self.radioButtons(["全部", "当前页 \(source.readingPage + 1)", "指定页", "当前视图区域"])
        let realWindow = AdvancedPrintNSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: realWindow)
        realWindow.title = "打印：\(source.fileName)"
        realWindow.minSize = NSSize(width: 810, height: 590)
        realWindow.isReleasedWhenClosed = false
        realWindow.delegate = self
        realWindow.refresh = { [weak self] in self?.refresh() }
        realWindow.escape = { [weak self] in self?.dismiss() }
        realWindow.submitPrint = { [weak self] in self?.printPressed() }
        realWindow.center()
        buildUI(showsSourceTitle: asSheet)
        updatePrinters()
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        if busy {
            cancelOutput()
            return false
        }
        if let owner = sender.sheetParent {
            owner.endSheet(sender, returnCode: .cancel)
            return false
        }
        return true
    }

    @objc private func dismiss() {
        guard let window, windowShouldClose(window) else { return }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        update?.cancel()
        imageUpdate?.cancel()
        detailPreview?.cancelRendering()
        duplexUpdate?.cancel()
        keepAlive = nil
    }

    func windowDidResize(_ notification: Notification) { sizePreview() }

    private func buildUI(showsSourceTitle: Bool) {
        guard let window else { return }
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        let settings = settingsPane(showsSourceTitle: showsSourceTitle)
        let paperView = previewPane()
        split.addArrangedSubview(settings)
        split.addArrangedSubview(paperView)
        settings.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        paperView.widthAnchor.constraint(greaterThanOrEqualToConstant: 390).isActive = true
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        let root = NSView()
        let footer = outputFooter()
        let border = separator()
        for view in [split, border, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.topAnchor.constraint(equalTo: root.topAnchor),
            split.bottomAnchor.constraint(equalTo: border.topAnchor),
            border.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            border.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            border.heightAnchor.constraint(equalToConstant: 1),
            border.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        split.adjustSubviews()
        split.setPosition(407, ofDividerAt: 0)
    }

    private func settingsPane(showsSourceTitle: Bool) -> NSView {
        let pane = NSScrollView()
        pane.hasVerticalScroller = true
        pane.autohidesScrollers = true
        pane.drawsBackground = false
        let container = FlippedPrintView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.edgeInsets = NSEdgeInsets(top: 15, left: 17, bottom: 16, right: 17)
        container.translatesAutoresizingMaskIntoConstraints = false
        pane.documentView = container
        pin(form, in: container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: pane.contentView.topAnchor),
            container.leadingAnchor.constraint(equalTo: pane.contentView.leadingAnchor),
            container.widthAnchor.constraint(equalTo: pane.contentView.widthAnchor)
        ])

        range.stringValue = "1-\(source.sizes.count)"
        range.placeholderString = "例如 1, 3, 5-8"
        range.setAccessibilityLabel("指定页码范围")
        range.toolTip = "例如 1, 3, 5-8；也支持 8-5 的逆向范围"
        range.widthAnchor.constraint(equalToConstant: 130).isActive = true
        scale.stringValue = "100.00"
        scale.setAccessibilityLabel("自定义打印倍率")
        scale.onFocus = { [weak self] in self?.selectCustomScale() }
        posterScale.stringValue = "180"
        border.state = .on
        cutMarks.state = .on
        collate.state = .on
        deviceSettings.target = self
        deviceSettings.action = #selector(changeDriverSettings)
        let visibleRegion = scope[PDFPrintScope.visibleRegion.rawValue]
        visibleRegion.toolTip = "只打印打开此窗口前，阅读区当前页中可见的局部。"
        visibleRegion.isEnabled = source.visibleRegion != nil
        group(showsSourceTitle ? "打印：\(source.fileName)" : "设备",
              rows: [row("打印机", device, deviceSettings)])
        actualPages.font = .systemFont(ofSize: 11)
        actualPages.textColor = .secondaryLabelColor
        group("页面", rows: [
            inlineControls([scope[PDFPrintScope.all.rawValue], scope[PDFPrintScope.currentPage.rawValue]]),
            inlineControls([scope[PDFPrintScope.range.rawValue], range, visibleRegion]),
            inlineControls(parity + [reverse]),
            actualPages
        ])

        form.addArrangedSubview(separator())
        heading("版式")
        mode.selectedSegment = PDFPrintMode.single.rawValue
        mode.segmentDistribution = .fillEqually
        mode.setAccessibilityLabel("版式")
        form.addArrangedSubview(mode)
        let scaleGrid = NSGridView(views: [[scaleModes[0], scaleModes[1]], [scaleModes[2], scaleModes[3]]])
        scaleGrid.xPlacement = .leading
        scaleGrid.columnSpacing = 14
        scaleGrid.rowSpacing = 6
        singleControls = conditional([scaleGrid, row("倍率", scale, NSTextField(labelWithString: "%"))])
        multipleControls = conditional([row("每张", nUp, order), border])
        bookletControls = conditional([row("小册子", binding, bookletSide)])
        posterControls = conditional([row("拼接倍率 %", posterScale), row("重叠边 mm", overlap), cutMarks])
        group("纸张", rows: [row("方向", orientation), sourcePaper])
        duplex.setAccessibilityLabel("双面方式")
        group("输出", rows: [row("内容", content), row("份数", copies, collate), row("颜色", gray), row("双面", duplex)])

        let buttons: [NSControl] = [device, reverse, mode, nUp, order, border, binding, bookletSide,
            cutMarks, orientation, sourcePaper, gray, content, collate, duplex] + scope + parity + scaleModes
        for button in buttons {
            button.target = self
            button.action = #selector(optionChanged(_:))
        }
        for field in [range, scale, posterScale, overlap, copies] { field.delegate = self }
        scale.onScroll = { [weak self] amount in self?.stepScale(poster: false, amount: amount) }
        posterScale.onScroll = { [weak self] amount in self?.stepScale(poster: true, amount: amount) }
        return pane
    }

    private func previewPane() -> NSView {
        let pane = NSStackView()
        pane.orientation = .vertical
        pane.alignment = .leading
        pane.spacing = 7
        pane.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        let zoomOut = NSButton(title: "缩小", target: self, action: #selector(zoomLess))
        let zoomIn = NSButton(title: "放大", target: self, action: #selector(zoomMore))
        let fit = NSButton(title: "适合窗口", target: self, action: #selector(zoomFit))
        let refreshButton = NSButton(title: "刷新", target: self, action: #selector(refreshPressed))
        previous.target = self
        previous.action = #selector(previousFace)
        next.target = self
        next.action = #selector(nextFace)
        faceNumber.target = self
        faceNumber.action = #selector(changeFace)
        faceNumber.cell?.sendsActionOnEndEditing = true
        faceNumber.setAccessibilityLabel("输出面编号")
        faceNumber.widthAnchor.constraint(equalToConstant: 45).isActive = true
        let toolbar = NSStackView(views: [previous, faceNumber, faceCount, next, NSView(), zoomOut, zoomIn, fit, refreshButton])
        toolbar.spacing = 4
        toolbar.alignment = .centerY

        previewScroll.drawsBackground = true
        previewScroll.backgroundColor = .windowBackgroundColor
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.documentView = preview
        previewScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        preview.setAccessibilityLabel("打印纸张预览")
        preview.onDoubleClick = { [weak self] in self?.showLargerPreview() }

        sheetInfo.textColor = .secondaryLabelColor
        sheetInfo.font = .systemFont(ofSize: 11)
        for view in [toolbar, previewScroll, sheetInfo] {
            pane.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: pane.widthAnchor, constant: -24).isActive = true
        }
        return pane
    }

    private func outputFooter() -> NSView {
        let setup = NSButton(title: "页面设置…", target: self, action: #selector(showPageSetup))
        let advanced = NSButton(title: "高级打印设置…", target: self, action: #selector(showAdvancedSettings))
        status.font = .systemFont(ofSize: 12)
        status.setAccessibilityLabel("打印状态")
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        printButton.target = self
        printButton.action = #selector(printPressed)
        exportButton.target = self
        exportButton.action = #selector(exportPressed)
        cancelButton.target = self
        cancelButton.action = #selector(cancelOutput)
        cancelButton.isHidden = true
        dismissButton.target = self
        dismissButton.action = #selector(dismiss)
        let footer = NSView()
        let leading = NSStackView(views: [setup, advanced])
        let trailing = NSStackView()
        trailing.setViews([cancelButton, dismissButton, exportButton, printButton], in: .trailing)
        for group in [leading, trailing] {
            group.orientation = .horizontal
            group.alignment = .centerY
            group.spacing = 8
        }
        for view in [leading, trailing, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                view.topAnchor.constraint(greaterThanOrEqualTo: footer.topAnchor, constant: 6),
                view.bottomAnchor.constraint(lessThanOrEqualTo: footer.bottomAnchor, constant: -6)
            ])
        }
        let compactHeight = footer.heightAnchor.constraint(equalTo: leading.heightAnchor, constant: 12)
        compactHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
            trailing.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            status.leadingAnchor.constraint(equalTo: leading.trailingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -12),
            compactHeight
        ])
        return footer
    }

    private func pin(_ child: NSView, in parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor), child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor), child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func heading(_ text: String) {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12, weight: .semibold)
        field.lineBreakMode = .byTruncatingMiddle
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        form.addArrangedSubview(field)
        field.widthAnchor.constraint(lessThanOrEqualTo: form.widthAnchor, constant: -34).isActive = true
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    private func group(_ title: String, rows: [NSView]) {
        if !form.arrangedSubviews.isEmpty {
            let divider = separator()
            form.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -34).isActive = true
        }
        heading(title)
        for row in rows {
            form.addArrangedSubview(row)
            row.widthAnchor.constraint(lessThanOrEqualTo: form.widthAnchor, constant: -34).isActive = true
        }
    }

    private func row(_ text: String, _ views: NSView...) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return inlineControls([label] + views)
    }

    private func inlineControls(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.spacing = 7
        row.alignment = .centerY
        row.distribution = .fill
        return row
    }

    private func conditional(_ rows: [NSView]) -> NSView {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        form.addArrangedSubview(stack)
        stack.widthAnchor.constraint(lessThanOrEqualTo: form.widthAnchor, constant: -34).isActive = true
        return stack
    }

    private static func popup(_ titles: [String], selected: Int = 0) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.addItems(withTitles: titles)
        menu.selectItem(at: selected)
        return menu
    }

    private static func radioButtons(_ titles: [String]) -> [NSButton] {
        titles.enumerated().map { index, title in
            let button = NSButton(radioButtonWithTitle: title, target: nil, action: nil)
            button.tag = index
            button.state = index == 0 ? .on : .off
            return button
        }
    }

    private func selectRadio(_ index: Int, in buttons: [NSButton]) {
        for button in buttons { button.state = button.tag == index ? .on : .off }
    }

    private static func field(_ text: String) -> NSTextField {
        let field = NSTextField(string: text)
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        return field
    }

    private func updatePrinters() {
        let selected = device.titleOfSelectedItem ?? NSPrintInfo.shared.printer.name
        let names = NSPrinter.printerNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        device.removeAllItems()
        device.addItems(withTitles: names.isEmpty ? ["未找到打印机"] : names)
        if names.contains(selected) { device.selectItem(withTitle: selected) }
        device.isEnabled = !names.isEmpty
        deviceSettings.isEnabled = !names.isEmpty
        refreshDuplexChoices()
    }

    private var printerName: String? { device.isEnabled ? device.titleOfSelectedItem : nil }

    private var selectedDuplex: PDFPrintDuplex { PDFPrintDuplex(rawValue: duplex.selectedTag()) ?? .single }
    private var resolvingSelectedDuplex: Bool { duplexChoice.isAutomatic && selectedDuplex == .single }

    private func showDuplexModes(_ automatic: [PDFPrintDuplex]) {
        let modes: [PDFPrintDuplex] = [.single, .manualLongEdge, .manualShortEdge] + automatic
        if duplex.itemArray.map(\.tag) != modes.map(\.rawValue) {
            duplex.removeAllItems()
            for mode in modes {
                let title: String
                switch mode {
                case .single: title = "单面"
                case .manualLongEdge: title = "手动 · 长边"
                case .manualShortEdge: title = "手动 · 短边"
                case .automaticLongEdge: title = "自动 · 长边"
                case .automaticShortEdge: title = "自动 · 短边"
                }
                duplex.addItem(withTitle: title)
                duplex.lastItem?.tag = mode.rawValue
            }
        }
        duplex.selectItem(withTag: modes.contains(duplexChoice) ? duplexChoice.rawValue : PDFPrintDuplex.single.rawValue)
    }

    private func refreshDuplexChoices() {
        duplexUpdate?.cancel()
        showDuplexModes([])
        guard let name = printerName, let queueID = PDFPrintDevice.queueID(for: name) else {
            duplexChoice = selectedDuplex
            return
        }
        duplexUpdate = Task { [weak self] in
            guard let modes = try? await printWorker({ PDFPrintDevice.automaticDuplexModes(queueID: queueID) }),
                  !Task.isCancelled, let self else { return }
            let previous = selectedDuplex
            showDuplexModes(modes)
            duplexChoice = selectedDuplex
            if selectedDuplex != previous { scheduleRefresh() }
            updateButtons()
        }
    }

    @objc private func optionChanged(_ sender: NSControl) {
        if let button = sender as? NSButton {
            if scope.contains(button) {
                selectRadio(button.tag, in: scope)
            } else if parity.contains(button) {
                selectRadio(button.tag, in: parity)
            } else if scaleModes.contains(button) {
                selectRadio(button.tag, in: scaleModes)
            }
        }
        if sender === mode { updateLayoutControls() }
        if sender === device {
            deviceProfiles.removeAll()
            deviceTemplate = nil
            refreshDuplexChoices()
        }
        if sender === duplex { duplexChoice = selectedDuplex }
        if sender === gray { outputColor = gray.state == .on ? .gray : .color }
        if sender === device || sender === duplex { updateButtons() }
        scheduleRefresh()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === range { selectRadio(PDFPrintScope.range.rawValue, in: scope) }
        if notification.object as? NSTextField === scale { selectCustomScale() }
        scheduleRefresh()
    }

    private func selectCustomScale() {
        let index = PDFPrintScale.custom.rawValue
        guard scaleModes[index].state != .on else { return }
        selectRadio(index, in: scaleModes)
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        update?.cancel()
        imageUpdate?.cancel()
        update = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            self?.refresh()
        }
    }

    @objc private func refreshPressed() { refresh() }

    private var selectedMode: PDFPrintMode { PDFPrintMode(rawValue: mode.selectedSegment) ?? .single }

    private func updateLayoutControls() {
        let selected = selectedMode
        singleControls?.isHidden = selected != .single
        multipleControls?.isHidden = selected != .multiple
        bookletControls?.isHidden = selected != .booklet
        posterControls?.isHidden = selected != .poster
        scale.isEnabled = !busy && selected == .single
        sourcePaper.isEnabled = selected == .single
    }

    private func refresh() {
        update?.cancel()
        update = nil
        imageUpdate?.cancel()
        updateLayoutControls()
        range.isEnabled = !busy
        do {
            let requested = try readOptions()
            let selected = try PDFPrintPlan.pages(count: source.sizes.count, readingPage: source.readingPage, options: requested)
            actualPages.stringValue = "实际页码：" + PDFPrintPlan.describe(selected, parity: requested.parity)
            actualPages.toolTip = actualPages.stringValue
            guard !selected.isEmpty else { throw PDFPrintIssue(message: "当前筛选没有可打印页面。") }
            var profileList: [PDFPrintDevice.Profile] = []
            var printerError: String?
            let planned = try PDFPrintPlan.build(sizes: source.sizes, pages: selected, options: requested, visibleRegion: source.visibleRegion) { request in
                guard let name = self.printerName else { return .fallback(request) }
                do {
                    let profile: PDFPrintDevice.Profile
                    if let cached = deviceProfiles.first(where: { $0.0 == name && $0.1 == request }) {
                        profile = cached.2
                    } else {
                        profile = try PDFPrintDevice.profile(for: request, printer: name, template: deviceTemplate)
                        if deviceProfiles.count >= 64 { deviceProfiles.removeAll() }
                        deviceProfiles.append((name, request, profile))
                    }
                    profileList.append(profile)
                    return profile.layout
                } catch {
                    printerError = "打印机不可用，使用安全边距预览。" + error.localizedDescription
                    return .fallback(request)
                }
            }
            guard !planned.isEmpty else { throw PDFPrintIssue(message: "没有可打印的输出面。") }
            let perCopy = planned.count + (requested.duplex != .single ? planned.count % 2 : 0)
            guard perCopy * requested.copies <= 100_000 else { throw PDFPrintIssue(message: "本次超过 100,000 个输出面，请分批打印。") }
            faces = planned
            profiles = profileList
            options = requested
            printable = printerName != nil && printerError == nil
            if !busy { status.stringValue = printerError ?? (printerName == nil ? "未找到打印机，仍可预览和保存 PDF。" : "") }
            pageIndex = min(pageIndex, faces.count - 1)
            showFace()
        } catch {
            faces.removeAll()
            preview.image = nil
            printable = false
            if !busy { status.stringValue = error.localizedDescription }
            faceCount.stringValue = " / 0 面"
        }
        updateButtons()
    }

    private func readOptions() throws -> PDFPrintOptions {
        func input(_ field: NSTextField) -> String {
            (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        }
        func number(_ field: NSTextField, range: ClosedRange<Double>, label: String) throws -> Double {
            let text = input(field).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            guard let value = Double(text), range.contains(value) else { throw PDFPrintIssue(message: "\(label)应在 \(range.lowerBound.formatted())–\(range.upperBound.formatted()) 内。") }
            return value
        }
        var settings = PDFPrintOptions()
        settings.mode = selectedMode
        settings.scaleMode = PDFPrintScale(rawValue: scaleModes.first(where: { $0.state == .on })?.tag ?? 0) ?? .fit
        if settings.mode == .single, settings.scaleMode == .custom { settings.scale = try number(scale, range: 1...1000, label: "打印倍率 (%)") }
        settings.orientation = PDFPrintOrientation(rawValue: orientation.indexOfSelectedItem) ?? .automatic
        let preset = pageSettings.paper
        // A near-standard size can display the preset name while retaining its accepted print geometry.
        settings.paper = preset.presetDimensions == pageSettings.dimensions ? preset : .custom
        settings.customPaper = pageSettings.dimensions
        settings.margins = pageSettings.margins
        settings.sourcePaper = settings.mode == .single && sourcePaper.state == .on
        settings.nUp = [2, 4, 6, 9, 16][max(0, nUp.indexOfSelectedItem)]
        settings.columnOrder = order.indexOfSelectedItem == 1
        settings.pageBorder = border.state == .on
        settings.rightBinding = binding.indexOfSelectedItem == 1
        settings.bookletSide = PDFPrintBookletSide(rawValue: bookletSide.indexOfSelectedItem) ?? .both
        if settings.mode == .poster {
            settings.posterScale = try number(posterScale, range: 10...1000, label: "拼接倍率 (%)")
            settings.overlapMm = try number(overlap, range: 0...30, label: "重叠边 (mm)")
        }
        settings.cutMarks = cutMarks.state == .on
        settings.scope = PDFPrintScope(rawValue: scope.first(where: { $0.state == .on })?.tag ?? 0) ?? .all
        settings.range = input(range)
        settings.parity = PDFPrintParity(rawValue: parity.first(where: { $0.state == .on })?.tag ?? 0) ?? .all
        settings.reverse = reverse.state == .on
        settings.color = outputColor
        settings.content = PDFPrintContent(rawValue: content.indexOfSelectedItem) ?? .documentAndAnnotations
        settings.dpi = outputResolution
        let count = try number(copies, range: 1...999, label: "打印份数")
        guard count.rounded() == count else { throw PDFPrintIssue(message: "打印份数必须是整数。") }
        settings.copies = Int(count)
        settings.collate = collate.state == .on
        settings.duplex = selectedDuplex
        return settings
    }

    private func showFace() {
        imageUpdate?.cancel()
        guard faces.indices.contains(pageIndex) else { return }
        let face = faces[pageIndex]
        let settings = options
        faceNumber.integerValue = pageIndex + 1
        faceCount.stringValue = " / \(faces.count) 面"
        previous.isEnabled = pageIndex > 0
        next.isEnabled = pageIndex + 1 < faces.count
        preview.layout = face.layout
        let millimeters = 25.4 / 72
        let paper = face.layout.paper
        func dimensions(_ size: CGSize) -> String {
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
            return "\(Double(size.width * millimeters).formatted(format)) × \(Double(size.height * millimeters).formatted(format)) mm"
        }
        var summary = "纸张 · " + dimensions(paper)
        if let item = face.items.first {
            summary = "PDF · " + dimensions(source.sizes[item.page]) + "    " + summary
            let value = Double(100 * item.target.width / item.source.width).formatted(.number.precision(.fractionLength(0...2)))
            summary += "  ·  当前缩放 \(value)%"
            if settings.mode != .poster, face.items.contains(where: { !$0.clip.insetBy(dx: -0.1, dy: -0.1).contains($0.target) }) {
                summary += "  ·  内容超出可打印范围，边缘将裁切"
            }
        } else { summary += "  ·  空白装订面" }
        sheetInfo.stringValue = summary
        sizePreview()
        let source = self.source
        preview.image = nil
        imageUpdate = Task { [weak self] in
            do {
                let image = try await printWorker { try PDFPrintDocument.preview(source: source, face: face, options: settings) }
                try Task.checkCancellation()
                self?.preview.image = image
            } catch is CancellationError { return }
            catch { if !Task.isCancelled { self?.status.stringValue = error.localizedDescription } }
        }
    }

    @objc private func previousFace() { if pageIndex > 0 { pageIndex -= 1; showFace() } }
    @objc private func nextFace() { if pageIndex + 1 < faces.count { pageIndex += 1; showFace() } }
    @objc private func changeFace() {
        let input = faceNumber.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(input) else { faceNumber.integerValue = pageIndex + 1; return }
        goToFace(number)
    }

    private func goToFace(_ number: Int) {
        let index = min(max(1, number), max(1, faces.count)) - 1
        guard index != pageIndex else { faceNumber.integerValue = pageIndex + 1; return }
        pageIndex = index
        showFace()
    }

    private func stepScale(poster: Bool, amount: Double) {
        let field = poster ? posterScale : scale
        let minimum = poster ? 10.0 : 1.0
        guard let editor = field.currentEditor() as? NSTextView else { return }
        let current = editor.string.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(current), value.isFinite else { return }
        let stepped = min(1000, max(minimum, value + amount))
        let formatted = String(format: "%.2f", stepped)
        editor.insertText(formatted, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        scheduleRefresh()
    }

    @objc private func zoomLess() { zoom = max(0.10, (zoom ?? preview.fitScale(in: previewScroll)) / 1.2); sizePreview() }
    @objc private func zoomMore() { zoom = min(5, (zoom ?? preview.fitScale(in: previewScroll)) * 1.2); sizePreview() }
    @objc private func zoomFit() { zoom = nil; sizePreview() }
    private func sizePreview() { preview.resize(in: previewScroll, zoom: zoom) }

    private func showLargerPreview() {
        guard let window, window.attachedSheet == nil, detailPreview == nil, !busy else { return }
        if update != nil { refresh() }
        guard faces.indices.contains(pageIndex) else { return }
        let detail = AdvancedPrintDetail(source: source, faces: faces, options: options, index: pageIndex, image: preview.image)
        detailPreview = detail
        if let detailWindow = detail.window {
            window.beginSheet(detailWindow) { [weak self, weak detail] _ in
                guard let self, let detail else { return }
                detail.cancelRendering()
                detailPreview = nil
                goToFace(detail.faceIndex + 1)
            }
            detailWindow.contentView?.layoutSubtreeIfNeeded()
            detail.resize()
        }
    }

    @objc private func showPageSetup() {
        guard let window, window.attachedSheet == nil, !busy else { return }
        let direction = PDFPrintOrientation(rawValue: orientation.indexOfSelectedItem) ?? .automatic
        AdvancedPrintSettingsSheet.pageSetup(on: window, settings: pageSettings, orientation: direction, image: preview.image) {
            [weak self] settings, direction in
            guard let self else { return }
            pageSettings = settings
            orientation.selectItem(at: direction.rawValue)
            refresh()
        }
    }

    @objc private func showAdvancedSettings() {
        guard let window, window.attachedSheet == nil, !busy else { return }
        AdvancedPrintSettingsSheet.output(on: window, resolution: outputResolution, color: outputColor) { [weak self] resolution, color in
            guard let self else { return }
            outputResolution = resolution
            outputColor = color
            gray.state = color == .color ? .off : .on
            refresh()
        }
    }

    @objc private func changeDriverSettings() {
        guard let name = printerName, let printer = NSPrinter(name: name), !busy else { return }
        let info = profiles.first?.copySettings() ?? (deviceTemplate?.copy() as? NSPrintInfo) ?? NSPrintInfo(dictionary: [:])
        info.printer = printer
        let panel = NSPrintPanel()
        panel.setDefaultButtonTitle("应用")
        guard panel.runModal(with: info) == NSApplication.ModalResponse.OK.rawValue else { return }
        deviceTemplate = info
        pageSettings.useDriverPaper(info.paperSize)
        orientation.selectItem(at: info.orientation == .landscape ? PDFPrintOrientation.landscape.rawValue : PDFPrintOrientation.portrait.rawValue)
        if let selected = device.itemTitles.first(where: { $0 == info.printer.name }) { device.selectItem(withTitle: selected) }
        deviceProfiles.removeAll()
        refreshDuplexChoices()
        refresh()
    }

    @objc private func exportPressed() {
        guard !busy, let window else { return }
        refresh()
        guard !faces.isEmpty else { return }
        let settings = options
        let source = self.source
        do {
            let output = try PDFPrintPlan.copies(of: faces, count: settings.copies, collate: settings.collate, duplex: settings.duplex != .single)
            let panel = NSSavePanel()
            panel.title = "保存排版 PDF"
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = source.title + "-打印.pdf"
            panel.beginSheetModal(for: window) { [weak self] answer in
                guard answer == .OK, let destination = panel.url else { return }
                self?.writeExport(to: destination, source: source, faces: output, settings: settings)
            }
        } catch { status.stringValue = error.localizedDescription }
    }

    private func writeExport(to destination: URL, source: PDFPrintSource, faces: [PDFPrintFace], settings: PDFPrintOptions) {
        runOutput(initial: "正在生成排版 PDF…") {
            try await printWorker { try PDFPrintDocument.write(source: source, faces: faces, options: settings, to: destination) }
            return "已保存：" + destination.lastPathComponent
        }
    }

    @objc private func printPressed() {
        guard !busy, !resolvingSelectedDuplex, let name = printerName else { return }
        refresh()
        guard printable, !faces.isEmpty else { return }
        let settings = options
        if settings.mode == .booklet {
            if settings.bookletSide == .both, settings.duplex == .single {
                status.stringValue = "打印小册子正反两面时，请选择自动或手动双面。"
                return
            }
            if settings.bookletSide != .both, settings.duplex != .single {
                status.stringValue = "仅打印小册子正面或背面时，请选择单面。"
                return
            }
        }
        let source = self.source
        let matchedProfiles = profiles
        do {
            let output = try PDFPrintPlan.copies(of: faces, count: settings.copies, collate: settings.collate, duplex: settings.duplex != .single)
            runOutput(initial: "正在准备打印任务…") { [weak self] in
                guard let self else { throw CancellationError() }
                if settings.duplex.isManual {
                    let split = PDFPrintPlan.manualFaces(output, reverseBacks: false, rotateBacks: false)
                    try await submit(source: source, faces: split.fronts, settings: settings, profiles: matchedProfiles, duplex: .single)
                    try Task.checkCancellation()
                    let confirmed = await confirmManualDuplex(pages: split.fronts.count, duplex: settings.duplex)
                    guard let confirmed else { throw CancellationError() }
                    try Task.checkCancellation()
                    let backs = PDFPrintPlan.manualFaces(output, reverseBacks: confirmed.reverse, rotateBacks: confirmed.rotate).backs
                    try await submit(source: source, faces: backs, settings: settings, profiles: matchedProfiles, duplex: .single)
                } else {
                    try await submit(source: source, faces: output, settings: settings, profiles: matchedProfiles, duplex: settings.duplex)
                }
                return "已提交到系统打印队列：" + name
            }
        } catch { status.stringValue = error.localizedDescription }
    }

    private func submit(source: PDFPrintSource, faces: [PDFPrintFace], settings: PDFPrintOptions,
                        profiles: [PDFPrintDevice.Profile], duplex: PDFPrintDuplex) async throws {
        let job = try PDFPrintDevice.job(title: source.title, profiles: profiles, faces: faces, duplex: duplex, resolution: settings.dpi)
        try await printWorker {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("texeed-spool-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let path = folder.appendingPathComponent("job.pdf")
            try PDFPrintDocument.write(source: source, faces: faces, options: settings, to: path)
            try job.submit(pdf: path)
        }
    }

    private func confirmManualDuplex(pages: Int, duplex: PDFPrintDuplex) async -> (reverse: Bool, rotate: Bool)? {
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = "请放回打印纸，准备打印背面"
        let shortEdge = duplex == .manualShortEdge
        let edge = shortEdge ? "短边" : "长边"
        alert.informativeText = "\(pages) 张纸的正面已提交。确认设备已打印正面，按进纸方式将纸放回纸盒，并按\(edge)翻转。"
        alert.addButton(withTitle: "打印背面")
        alert.addButton(withTitle: "取消背面").keyEquivalent = "\u{1b}"
        let reverse = NSButton(checkboxWithTitle: "背面逆序", target: nil, action: nil)
        let rotate = NSButton(checkboxWithTitle: "背面旋转 180°", target: nil, action: nil)
        reverse.state = .on
        rotate.state = shortEdge ? .on : .off
        let accessory = NSStackView(views: [reverse, rotate])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.frame = NSRect(x: 0, y: 0, width: 240, height: 52)
        alert.accessoryView = accessory
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn ? (reverse.state == .on, rotate.state == .on) : nil)
            }
        }
    }

    private func runOutput(initial: String, _ run: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        busy = true
        status.stringValue = initial
        updateButtons()
        phase = Task { [weak self] in
            guard let self else { return }
            defer { busy = false; phase = nil; updateButtons() }
            do { status.stringValue = try await run() }
            catch is CancellationError { status.stringValue = "已取消后续操作。已发送的页面可在系统打印队列中查看。" }
            catch { status.stringValue = "打印或导出失败：" + error.localizedDescription }
        }
    }

    @objc private func cancelOutput() { phase?.cancel() }

    private func updateButtons() {
        printButton.isEnabled = !busy && !resolvingSelectedDuplex && printable && !faces.isEmpty
        exportButton.isEnabled = !busy && !faces.isEmpty
        dismissButton.isHidden = busy
        cancelButton.isHidden = !busy
    }
}

private func printWorker<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated, operation: work)
    return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
}

@MainActor private final class FlippedPrintView: NSView { override var isFlipped: Bool { true } }

@MainActor private final class AdvancedPrintNSWindow: TeXeedWindow {
    var refresh: (() -> Void)?
    var escape: (() -> Void)?
    var submitPrint: (() -> Void)?

    private func handlePrintShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.type == .keyDown, attachedSheet == nil,
              modifiers == .command || modifiers == .control,
              event.charactersIgnoringModifiers?.lowercased() == "p" else { return false }
        if !event.isARepeat { submitPrint?() }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handlePrintShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if handlePrintShortcut(event) { return }
        if event.type == .keyDown, attachedSheet == nil {
            if event.keyCode == 96 { refresh?(); return }
            if event.keyCode == 53 { escape?(); return }
        }
        super.sendEvent(event)
    }
}

@MainActor private final class PrintScaleField: NSTextField {
    var onFocus: (() -> Void)?
    var onScroll: ((Double) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func scrollWheel(with event: NSEvent) {
        let fine = event.modifierFlags.contains(.shift)
        // AppKit converts Shift plus a vertical wheel into horizontal scrolling.
        let delta = fine && event.scrollingDeltaY == 0 ? event.scrollingDeltaX : event.scrollingDeltaY
        guard currentEditor() != nil, delta != 0 else {
            super.scrollWheel(with: event)
            return
        }
        onScroll?((delta > 0 ? 1 : -1) * (fine ? 0.1 : 1))
    }
}

@MainActor private final class PrintPreviewScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let clip = contentView
        let shifted = event.modifierFlags.contains(.shift) && event.scrollingDeltaY == 0
        let delta = shifted ? event.scrollingDeltaX : event.scrollingDeltaY
        guard (shifted || !event.hasPreciseScrollingDeltas), delta != 0,
              clip.documentRect.height > clip.bounds.height else {
            super.scrollWheel(with: event)
            return
        }
        // The Windows standalone preview moves 48 DIP per wheel detent.
        scrollUp(delta * (event.hasPreciseScrollingDeltas ? 1 : 36))
    }

    func scrollPage(up: Bool) {
        let amount = max(0, contentView.bounds.height - verticalPageScroll)
        scrollUp(up ? amount : -amount)
    }

    private func scrollUp(_ amount: CGFloat) {
        let clip = contentView
        var proposed = clip.bounds
        proposed.origin.y += amount * (clip.isFlipped ? -1 : 1)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(clip)
    }
}

@MainActor private final class AdvancedPrintPreview: NSView {
    override var acceptsFirstResponder: Bool { true }
    var layout: PDFPrintLayout? { didSet { needsDisplay = true } }
    var image: PDFPrintArtwork? { didSet { needsDisplay = true } }
    var scale: CGFloat = 1 { didSet { needsDisplay = true } }
    var onDoubleClick: (() -> Void)?

    func fitScale(in scroll: NSScrollView) -> CGFloat {
        guard let paper = layout?.paper else { return 1 }
        let extent = scroll.contentSize
        return max(0.05, min((extent.width - 32) / paper.width, (extent.height - 32) / paper.height))
    }

    func resize(in scroll: NSScrollView, zoom: CGFloat?) {
        guard let paper = layout?.paper else { return }
        let viewport = scroll.contentSize
        scale = zoom ?? fitScale(in: scroll)
        setFrameSize(CGSize(width: max(viewport.width, paper.width * scale + 32),
                            height: max(viewport.height, paper.height * scale + 32)))
    }

    private var paperFrame: CGRect? {
        guard let paper = layout?.paper else { return nil }
        let width = paper.width * scale
        let height = paper.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard let layout, let frame = paperFrame, let context = NSGraphicsContext.current?.cgContext else { return }
        let paper = layout.paper
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.restoreGState()
        if let image {
            image.draw(in: frame, to: context)
        }
        let guide = layout.printable
        let outline = CGRect(x: frame.minX + guide.minX * scale, y: frame.minY + (paper.height - guide.maxY) * scale,
                             width: guide.width * scale, height: guide.height * scale)
        context.saveGState()
        context.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.stroke(outline)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            guard let onDoubleClick else { return }
            let point = convert(event.locationInWindow, from: nil)
            if paperFrame?.contains(point) == true && visibleRect.contains(point) {
                onDoubleClick()
                return
            }
        }
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let scroll = enclosingScrollView as? PrintPreviewScrollView, event.keyCode == 116 || event.keyCode == 121 {
            scroll.scrollPage(up: event.keyCode == 116)
        } else { super.keyDown(with: event) }
    }
}

@MainActor private final class AdvancedPrintDetail: NSWindowController, NSWindowDelegate {
    let surface = AdvancedPrintPreview()
    private let scroll = PrintPreviewScrollView()
    private let number = NSTextField(string: "1")
    private let count = NSTextField(labelWithString: "")
    private let ratio = NSTextField(labelWithString: "")
    private let previous = NSButton(title: "上一面", target: nil, action: nil)
    private let next = NSButton(title: "下一面", target: nil, action: nil)
    private var zoom: CGFloat?
    private let source: PDFPrintSource
    private let faces: [PDFPrintFace]
    private let options: PDFPrintOptions
    private var imageUpdate: Task<Void, Never>?
    private(set) var faceIndex: Int

    init(source: PDFPrintSource, faces: [PDFPrintFace], options: PDFPrintOptions, index: Int, image: PDFPrintArtwork?) {
        self.source = source
        self.faces = faces
        self.options = options
        faceIndex = index
        let window = TeXeedWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 620), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "打印预览：\(source.fileName)"
        window.minSize = NSSize(width: 650, height: 450)
        window.delegate = self
        previous.target = self
        previous.action = #selector(previousFace)
        next.target = self
        next.action = #selector(nextFace)
        number.target = self
        number.action = #selector(changeFace)
        number.cell?.sendsActionOnEndEditing = true
        number.setAccessibilityLabel("指定输出面")
        number.widthAnchor.constraint(equalToConstant: 45).isActive = true
        let less = NSButton(title: "缩小", target: self, action: #selector(zoomLess))
        let more = NSButton(title: "放大", target: self, action: #selector(zoomMore))
        let fit = NSButton(title: "自动倍率", target: self, action: #selector(zoomFit))
        let close = NSButton(title: "关闭预览", target: self, action: #selector(closePreview))
        close.keyEquivalent = "\u{1B}"
        close.keyEquivalentModifierMask = []
        ratio.setAccessibilityLabel("预览倍率")
        let title = NSTextField(labelWithString: window.title)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let toolbar = NSStackView(views: [previous, number, count, next, title, less, more, fit, ratio, close])
        toolbar.spacing = 5
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.documentView = surface
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let stack = NSStackView(views: [toolbar, scroll])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        for view in [toolbar, scroll] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true }
        window.contentView = stack
        renderFace(image: image)
    }

    required init?(coder: NSCoder) { nil }

    private func renderFace(image: PDFPrintArtwork? = nil) {
        imageUpdate?.cancel()
        let face = faces[faceIndex]
        number.integerValue = faceIndex + 1
        count.stringValue = " / \(faces.count) 面"
        previous.isEnabled = faceIndex > 0
        next.isEnabled = faceIndex + 1 < faces.count
        surface.layout = face.layout
        surface.image = image
        resize()
        guard image == nil else { return }
        let source = self.source
        let options = self.options
        imageUpdate = Task { [weak self] in
            do {
                let rendered = try await printWorker { try PDFPrintDocument.preview(source: source, face: face, options: options) }
                try Task.checkCancellation()
                self?.surface.image = rendered
            } catch is CancellationError { return }
            catch { if !Task.isCancelled { self?.count.stringValue = "预览失败：" + error.localizedDescription } }
        }
    }

    func cancelRendering() { imageUpdate?.cancel() }

    func resize() {
        surface.resize(in: scroll, zoom: zoom)
        ratio.stringValue = Double(surface.scale * 100).formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    func windowDidResize(_ notification: Notification) { resize() }

    private func navigate(_ index: Int) {
        let target = min(max(index, 0), faces.count - 1)
        guard target != faceIndex else { number.integerValue = faceIndex + 1; return }
        faceIndex = target
        renderFace()
    }

    @objc private func previousFace() { navigate(faceIndex - 1) }
    @objc private func nextFace() { navigate(faceIndex + 1) }
    @objc private func changeFace() {
        let input = number.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entered = Int(input) else { number.integerValue = faceIndex + 1; return }
        navigate(max(1, entered) - 1)
    }
    @objc private func zoomLess() { zoom = max(0.10, (zoom ?? surface.fitScale(in: scroll)) / 1.2); resize() }
    @objc private func zoomMore() { zoom = min(5, (zoom ?? surface.fitScale(in: scroll)) * 1.2); resize() }
    @objc private func zoomFit() { zoom = nil; resize() }
    @objc private func closePreview() { if let window { window.sheetParent?.endSheet(window) } }
}
