import AppKit

@MainActor final class SettingsPanel: NSObject, NSTextFieldDelegate {
    struct Choice {
        let settings: BridgeSettings
        let follow: Int
        let replaceCurrencySymbols: Bool
        let live: Bool
        let invert: Bool
        let crop: Bool
        let compress: Bool
        let debounce: Int
        let sourceFont: SourceFontPreferences
    }

    struct ProjectName {
        let current: String
        let folder: String
        let documentTitle: String
        let save: (String) async throws -> Void
    }

    private struct DocumentTitle: Decodable { let documentTitle: String }

    private static let engines = [
        ("自动", "auto"), ("Latexmk", "latexmk"), ("XeLaTeX", "xeLaTeX"),
        ("pdfLaTeX", "pdfLaTeX"), ("LuaLaTeX", "luaLaTeX"), ("Tectonic", "tectonic")
    ]
    private let alert = NSAlert()
    private let engine = NSPopUpButton()
    private let enginePath = NSTextField()
    private let synctexPath = NSTextField()
    private let follow = NSPopUpButton()
    private let currency = NSButton(checkboxWithTitle: "输入时将货币符号（￥、€、£ 等）替换为 $", target: nil, action: nil)
    private let live = NSButton(checkboxWithTitle: "修改后自动保存并编译", target: nil, action: nil)
    private let invert = NSButton(checkboxWithTitle: "PDF 反色预览（导出保持原色）", target: nil, action: nil)
    private let crop = NSButton(checkboxWithTitle: "PDF 自动裁边", target: nil, action: nil)
    private let compress = NSButton(checkboxWithTitle: "压缩纵向空白", target: nil, action: nil)
    private let manualZoom = NSButton(radioButtonWithTitle: "手动倍率", target: nil, action: nil)
    private let automaticWidth = NSButton(radioButtonWithTitle: "自动宽度", target: nil, action: nil)
    private let zoom = NSTextField()
    private let maximumWidth = NSTextField()
    private let smaller = NSButton(title: "−", target: nil, action: nil)
    private let larger = NSButton(title: "+", target: nil, action: nil)
    private let debounce = NSTextField()
    private let sourceFont: SourceFontControls
    private let detected = NSTextField(wrappingLabelWithString: "")
    private let projectName: ProjectName?
    private let projectNameField: NSTextField?
    private let useTitle: NSButton?
    private var title = ""
    private var savingProjectName = false
    private let preview: PDFPreview?
    private let originalReading: PDFReadingState?
    private let originalWidth: Double
    private let originalInvert: Bool
    private let originalCrop: Bool
    private let originalCompression: Bool
    private let applyPDFSettings: (Double, Bool, Bool, Bool) -> Void
    private var previewChanged = false
    private var appliedWidth: Double
    private var settings: BridgeSettings

    init(settings: BridgeSettings, follow: Int, live: Bool, invert: Bool, crop: Bool, compress: Bool, debounce: Int,
         sourceFont: SourceFontPreferences = .defaults,
         preview: PDFPreview?, projectName: ProjectName? = nil,
         applyPDFSettings: @escaping (Double, Bool, Bool, Bool) -> Void) {
        self.settings = settings
        self.sourceFont = SourceFontControls(preferences: sourceFont)
        self.preview = preview
        self.projectName = projectName
        projectNameField = projectName.map { NSTextField(string: $0.current) }
        useTitle = projectName.map { _ in NSButton(title: "使用 \\title", target: nil, action: nil) }
        originalReading = preview?.readingState()
        originalWidth = settings.autoWidthMaximumCm
        originalInvert = invert
        originalCrop = crop
        originalCompression = compress
        self.applyPDFSettings = applyPDFSettings
        appliedWidth = settings.autoWidthMaximumCm
        super.init()
        projectNameField?.setAccessibilityLabel("项目名称")
        useTitle?.target = self
        useTitle?.action = #selector(useDocumentTitle)
        setDocumentTitle(projectName?.documentTitle ?? "")
        engine.addItems(withTitles: Self.engines.map(\.0))
        engine.selectItem(at: Self.engines.firstIndex(where: { $0.1 == settings.engine }) ?? 0)
        enginePath.stringValue = settings.enginePath
        enginePath.placeholderString = "自动检测或填入可执行文件的绝对路径"
        synctexPath.stringValue = settings.synctexPath
        synctexPath.placeholderString = "自动检测或填入可执行文件的绝对路径"
        self.follow.addItems(withTitles: ["不跟随", "跟随源码光标", "跟随源码视区", "双向跟随"])
        self.follow.selectItem(at: min(max(follow, 0), 3))
        currency.state = CurrencyInput.enabled ? .on : .off
        currency.setAccessibilityIdentifier("TeXeed.Settings.ReplaceCurrencySymbols")
        self.live.state = live ? .on : .off
        self.invert.state = invert ? .on : .off
        self.crop.state = crop ? .on : .off
        self.crop.toolTip = "按正文版心裁去左右边距，裁去页面上下白边；导出保持完整页面。"
        self.compress.state = compress ? .on : .off
        self.compress.isEnabled = crop
        self.compress.toolTip = "进一步压缩正文内部的大段空白，保留图表内部留白。"
        self.debounce.stringValue = String(debounce)
        self.debounce.setAccessibilityLabel("编译延迟（毫秒）")
        manualZoom.state = preview?.isAutomaticWidth == false ? .on : .off
        automaticWidth.state = manualZoom.state == .on ? .off : .on
        zoom.stringValue = formatZoom(preview?.previewZoom ?? 1)
        maximumWidth.stringValue = appliedWidth.formatted(.number.precision(.fractionLength(0...2)))
        zoom.setAccessibilityLabel("PDF 缩放倍率")
        maximumWidth.setAccessibilityLabel("自动宽度上限（厘米）")
        zoom.delegate = self
        maximumWidth.delegate = self
        for button in [manualZoom, automaticWidth] {
            button.target = self
            button.action = #selector(zoomModeChanged(_:))
        }
        for button in [self.invert, self.crop, self.compress] {
            button.target = self
            button.action = #selector(changePDFAppearance(_:))
        }
        for (button, label) in [(smaller, "缩小"), (larger, "放大")] {
            button.target = self
            button.action = #selector(stepZoom(_:))
            button.setAccessibilityLabel(label)
        }
        alert.messageText = "排版设置"
        let save = alert.addButton(withTitle: "保存")
        save.target = self
        save.action = #selector(saveSettings)
        alert.addButton(withTitle: "取消")
        alert.accessoryView = form()
        updateZoomEntry()
    }

    func begin(for window: NSWindow, complete: @escaping (Choice) -> Void) {
        alert.beginTeXeedSheetModal(for: window) { [self] result in
            guard result == .alertFirstButtonReturn,
                  let fontPreferences = sourceFont.preferences, let delay = validDebounce else {
                if previewChanged {
                    applyPDFSettings(originalWidth, originalInvert, originalCrop, originalCompression)
                    if let originalReading { preview?.restoreReadingState(originalReading) }
                }
                return
            }
            updateLiveZoom()
            settings.engine = Self.engines[max(0, engine.indexOfSelectedItem)].1
            settings.enginePath = enginePath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.synctexPath = synctexPath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.autoWidthMaximumCm = validMaximumWidth ?? originalWidth
            complete(.init(
                settings: settings, follow: follow.indexOfSelectedItem,
                replaceCurrencySymbols: currency.state == .on, live: live.state == .on,
                invert: invert.state == .on, crop: crop.state == .on, compress: compress.state == .on,
                debounce: delay, sourceFont: fontPreferences
            ))
        }
    }

    func readDraftTitle(_ source: String) {
        useTitle?.isEnabled = false
        useTitle?.toolTip = "正在读取主文件标题"
        Task { [weak self] in
            var request = BridgeRequest("projectDocumentTitle")
            request.text = source
            do {
                let result: DocumentTitle = try await Bridge.required(request)
                self?.setDocumentTitle(result.documentTitle)
            } catch {
                self?.useTitle?.toolTip = "无法读取主文件标题"
            }
        }
    }

    private func setDocumentTitle(_ value: String) {
        title = value
        let available = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        useTitle?.isEnabled = available
        useTitle?.toolTip = available ? value : "主文件没有可用的 \\title"
    }

    @objc private func useDocumentTitle() {
        projectNameField?.stringValue = title
        if let editor = projectNameField?.currentEditor() as? NSTextView {
            editor.string = title
            editor.setSelectedRange(NSRange(location: title.utf16.count, length: 0))
        }
    }

    @objc private func saveSettings() {
        let sheet = alert.window
        guard let owner = sheet.sheetParent, sheet.attachedSheet == nil, !savingProjectName, updateZoomEntry() else { return }
        let font = sourceFont.preferences
        guard font != nil, validDebounce != nil else {
            let focus = font == nil ? sourceFont.size : debounce
            let warning = NSAlert()
            warning.alertStyle = .warning
            warning.messageText = "检查设置"
            warning.informativeText = "编译延迟须为 400–10000 毫秒，字号须为 10–30。"
            let confirm = warning.addButton(withTitle: "确定")
            warning.window.initialFirstResponder = confirm
            warning.beginSheetModal(for: sheet) { [weak sheet, weak focus] _ in
                if let focus { sheet?.makeFirstResponder(focus) }
            }
            return
        }
        guard let projectName, let projectNameField else {
            owner.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            return
        }
        let name = draft(in: projectNameField).trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != projectName.current else {
            owner.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            return
        }
        savingProjectName = true
        alert.buttons.forEach { $0.isEnabled = false }
        Task {
            defer {
                savingProjectName = false
                alert.buttons.forEach { $0.isEnabled = true }
            }
            do {
                try await projectName.save(name)
                if sheet.sheetParent === owner { owner.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
            } catch {
                guard sheet.sheetParent === owner else { return }
                let warning = NSAlert(error: error)
                warning.messageText = "无法保存项目名称"
                warning.beginSheetModal(for: sheet) { [weak parent = sheet, weak field = projectNameField] _ in
                    if let field { parent?.makeFirstResponder(field) }
                }
            }
        }
    }

    private var validDebounce: Int? {
        guard let milliseconds = Int(draft(in: debounce)), (400...10000).contains(milliseconds) else { return nil }
        return milliseconds
    }

    private var validMaximumWidth: Double? {
        numeric(maximumWidth).flatMap { (1...200).contains($0) ? $0 : nil }
    }

    private var manualZoomLimit: ClosedRange<Double> { 0.2...(crop.state == .on ? 8 : 3) }

    private func draft(in field: NSTextField) -> String {
        let source = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        return source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func numeric(_ field: NSTextField) -> Double? {
        let text = draft(in: field)
            .trimmingCharacters(in: CharacterSet(charactersIn: "%％"))
            .replacingOccurrences(of: ",", with: ".")
        guard let number = Double(text), number.isFinite else { return nil }
        return number
    }

    private func formatZoom(_ ratio: Double) -> String {
        (ratio * 100).formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    @objc private func zoomModeChanged(_ button: NSButton) {
        automaticWidth.state = button === automaticWidth ? .on : .off
        manualZoom.state = button === manualZoom ? .on : .off
        updateLiveZoom()
    }

    @objc private func stepZoom(_ button: NSButton) {
        let ratio = preview?.previewZoom ?? (numeric(zoom) ?? 100) / 100
        let step = button === larger ? 1.15 : 1 / 1.15
        let next = min(max(ratio * step, manualZoomLimit.lowerBound), manualZoomLimit.upperBound)
        zoom.stringValue = formatZoom(next)
        zoomModeChanged(manualZoom)
    }

    @objc private func changePDFAppearance(_ button: NSButton) {
        if button === crop, manualZoom.state == .on, let percent = numeric(zoom), percent / 100 > manualZoomLimit.upperBound {
            zoom.stringValue = formatZoom(manualZoomLimit.upperBound)
        }
        compress.isEnabled = crop.state == .on
        previewChanged = true
        applyPDFSettings(appliedWidth, invert.state == .on, crop.state == .on, compress.state == .on)
        updateLiveZoom()
    }

    func controlTextDidChange(_ notification: Notification) { updateLiveZoom() }

    @discardableResult
    private func updateZoomEntry() -> Bool {
        let auto = automaticWidth.state == .on
        zoom.isEnabled = !auto
        maximumWidth.isEnabled = auto
        let manual = numeric(zoom).map { manualZoomLimit.contains($0 / 100) } ?? false
        let validPDFZoom = auto ? validMaximumWidth != nil : manual
        alert.buttons.first?.isEnabled = validPDFZoom
        return validPDFZoom
    }

    private func updateLiveZoom() {
        guard updateZoomEntry() else { return }
        let auto = automaticWidth.state == .on
        if let width = validMaximumWidth, width != appliedWidth {
            previewChanged = true
            appliedWidth = width
            applyPDFSettings(width, invert.state == .on, crop.state == .on, compress.state == .on)
        }
        guard let preview, preview.pageCount > 0 else { return }
        let ratio = (numeric(zoom) ?? 100) / 100
        if auto != preview.isAutomaticWidth || (!auto && abs(preview.previewZoom - ratio) > 0.00005) {
            previewChanged = true
            preview.setPreviewZoom(automatic: auto, ratio: ratio)
        }
        if auto { zoom.stringValue = formatZoom(preview.previewZoom) }
    }

    private func form() -> NSView {
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 490, height: projectName == nil ? 438 : 490))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let detect = NSButton(title: "检测引擎", target: self, action: #selector(detectTools))
        let engineRow = NSStackView(views: [engine, detect])
        engineRow.spacing = 8
        let zoomRow = NSStackView(views: [manualZoom, smaller, zoom, larger, automaticWidth])
        zoomRow.spacing = 5
        zoom.widthAnchor.constraint(equalToConstant: 65).isActive = true
        let widthRow = NSStackView(views: [maximumWidth, NSTextField(labelWithString: "cm")])
        widthRow.spacing = 6
        maximumWidth.widthAnchor.constraint(equalToConstant: 65).isActive = true
        let compressionRow = NSStackView(views: [compress])
        compressionRow.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        let editNumbers = NSGridView(views: [
            [NSTextField(labelWithString: "编译延迟（毫秒）"), NSTextField(labelWithString: "编辑器字号")],
            [debounce, sourceFont.size]
        ])
        editNumbers.columnSpacing = 12
        for index in 0..<2 { editNumbers.column(at: index).xPlacement = .fill }
        debounce.widthAnchor.constraint(equalTo: sourceFont.size.widthAnchor).isActive = true
        var rows: [[NSView]] = [
            [label("编译引擎"), engineRow],
            [label("引擎路径"), enginePath],
            [label("SyncTeX 路径"), synctexPath],
            [label("预览跟随"), follow],
            [label("PDF 预览"), zoomRow],
            [label("自动宽度上限"), widthRow],
            [label("编辑器字体"), sourceFont.family],
            [NSGridCell.emptyContentView, editNumbers],
            [NSGridCell.emptyContentView, currency],
            [NSGridCell.emptyContentView, live],
            [NSGridCell.emptyContentView, invert],
            [NSGridCell.emptyContentView, crop],
            [NSGridCell.emptyContentView, compressionRow]
        ]
        if let projectName, let projectNameField, let useTitle {
            let nameRow = NSStackView(views: [projectNameField, useTitle])
            nameRow.spacing = 6
            projectNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 193).isActive = true
            let hint = NSTextField(labelWithString: "留空使用主文件所在目录名：\(projectName.folder)")
            hint.textColor = .secondaryLabelColor
            hint.lineBreakMode = .byTruncatingTail
            rows.insert(contentsOf: [[label("项目名称"), nameRow], [NSGridCell.emptyContentView, hint]], at: 0)
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 10
        grid.rowSpacing = 6
        grid.column(at: 1).xPlacement = .fill
        enginePath.widthAnchor.constraint(greaterThanOrEqualToConstant: 270).isActive = true
        detected.font = .systemFont(ofSize: 11)
        detected.textColor = .secondaryLabelColor
        detected.maximumNumberOfLines = 3
        stack.addArrangedSubview(grid)
        stack.addArrangedSubview(detected)
        stack.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(stack)
        NSLayoutConstraint.activate([
            detected.widthAnchor.constraint(equalTo: accessory.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
            stack.topAnchor.constraint(equalTo: accessory.topAnchor, constant: 8)
        ])
        return accessory
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        return label
    }

    @objc private func detectTools() {
        detected.stringValue = "正在检测…"
        Task {
            do {
                let tools: Toolchain = try await Bridge.required(BridgeRequest("detect"))
                let names = tools.engines.map(\.name).joined(separator: "、")
                detected.stringValue = (names.isEmpty ? "未检测到排版引擎" : "已检测到：" + names) +
                    (tools.synctexPath == nil ? "\n未检测到 SyncTeX" : "\n已检测到 SyncTeX")
            } catch { detected.stringValue = error.localizedDescription }
        }
    }
}
