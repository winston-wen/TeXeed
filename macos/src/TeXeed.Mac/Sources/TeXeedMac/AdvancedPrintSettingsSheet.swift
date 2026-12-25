import AppKit

struct PDFPrintPageSettings {
    let dimensions: CGSize
    let margins: PDFPrintMargins?

    init(dimensions: CGSize = PDFPrintPaper.a4Dimensions, margins: PDFPrintMargins? = nil) {
        self.dimensions = CGSize(width: min(dimensions.width, dimensions.height), height: max(dimensions.width, dimensions.height))
        self.margins = margins
    }

    var paper: PDFPrintPaper {
        [PDFPrintPaper.a4, .a3, .letter].first { preset in
            guard let size = preset.presetDimensions else { return false }
            return abs(size.width - dimensions.width) < 1 && abs(size.height - dimensions.height) < 1
        } ?? .custom
    }

    mutating func useDriverPaper(_ points: CGSize) {
        guard points.width.isFinite, points.height.isFinite, points.width > 0, points.height > 0 else { return }
        self = PDFPrintPageSettings(dimensions: CGSize(width: points.width * 25.4 / 72, height: points.height * 25.4 / 72), margins: margins)
    }
}

@MainActor final class AdvancedPrintSettingsSheet: NSObject {
    private let window: TeXeedWindow
    private let form = NSStackView()
    private let issue = NSTextField(wrappingLabelWithString: "")
    private var actions: [ObjectIdentifier: () -> Void] = [:]

    private init(title: String, width: CGFloat) {
        window = TeXeedWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 128),
                             styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 9
        form.edgeInsets = NSEdgeInsets(top: 17, left: 20, bottom: 17, right: 20)
        form.frame.size.width = width
        window.contentView = form
        issue.textColor = .systemRed
        issue.isHidden = true
        issue.setAccessibilityLabel("打印设置错误")
    }

    static func pageSetup(on owner: NSWindow, settings: PDFPrintPageSettings, orientation: PDFPrintOrientation, image: PDFPrintArtwork?,
                          apply: @escaping (PDFPrintPageSettings, PDFPrintOrientation) -> Void) {
        let sheet = AdvancedPrintSettingsSheet(title: "页面设置", width: 460)
        if let image {
            let artwork = NSImage(size: image.size, flipped: false) { bounds in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                image.draw(in: bounds, to: context)
                return true
            }
            artwork.cacheMode = .never
            let thumbnail = NSImageView(image: artwork)
            thumbnail.imageScaling = .scaleProportionallyUpOrDown
            thumbnail.widthAnchor.constraint(equalToConstant: 100).isActive = true
            thumbnail.heightAnchor.constraint(equalToConstant: 112).isActive = true
            sheet.form.addArrangedSubview(thumbnail)
        }
        let paper = popup(["A4 · 210 × 297 mm", "A3 · 297 × 420 mm", "Letter · 215.9 × 279.4 mm", "自定义"], selected: settings.paper.rawValue)
        let width = field(settings.dimensions.width, label: "纸张宽度 mm")
        let height = field(settings.dimensions.height, label: "纸张高度 mm")
        let direction = popup(["自动", "纵向", "横向"], selected: orientation.rawValue)
        sheet.row("纸张", paper)
        sheet.row("宽度 (mm)", width)
        sheet.row("高度 (mm)", height)
        sheet.row("方向", direction)
        func enableDimensions() {
            width.isEnabled = paper.indexOfSelectedItem == PDFPrintPaper.custom.rawValue
            height.isEnabled = width.isEnabled
        }
        sheet.observe(paper) {
            let selected = PDFPrintPaper(rawValue: paper.indexOfSelectedItem) ?? .a4
            let dimensions = selected.presetDimensions ?? settings.dimensions
            width.stringValue = display(dimensions.width)
            height.stringValue = display(dimensions.height)
            enableDimensions()
        }
        enableDimensions()

        let hardware = NSButton(checkboxWithTitle: "使用打印机最小页边距", target: nil, action: nil)
        hardware.state = settings.margins == nil ? .on : .off
        sheet.form.addArrangedSubview(hardware)
        let margins = settings.margins ?? PDFPrintMargins(left: 18, top: 18, right: 18, bottom: 18)
        let labels = ["左边距", "上边距", "右边距", "下边距"]
        let inputs = zip(labels, [margins.left, margins.top, margins.right, margins.bottom]).map { label, points in
            let field = field(points * 25.4 / 72, label: label)
            sheet.row(label + " (mm)", field)
            return field
        }
        func enableMargins() {
            for input in inputs { input.isEnabled = hardware.state != .on }
        }
        sheet.observe(hardware, change: enableMargins)
        enableMargins()

        sheet.present(on: owner) {
            let size = CGSize(width: try number(width, bounds: 25...2000, label: "纸张宽度"),
                              height: try number(height, bounds: 25...2000, label: "纸张高度"))
            var margins: PDFPrintMargins?
            if hardware.state != .on {
                let values = try zip(inputs, labels).map { try number($0, bounds: 0...500, label: $1) }
                guard values[0] + values[2] < size.width, values[1] + values[3] < size.height else {
                    throw PDFPrintIssue(message: "页边距之和不能超过纸张尺寸。")
                }
                margins = .init(left: PDFPrintPlan.points(values[0]), top: PDFPrintPlan.points(values[1]),
                                right: PDFPrintPlan.points(values[2]), bottom: PDFPrintPlan.points(values[3]))
            }
            let updated = PDFPrintPageSettings(dimensions: size, margins: margins)
            apply(updated, PDFPrintOrientation(rawValue: direction.indexOfSelectedItem) ?? .automatic)
        }
    }

    static func output(on owner: NSWindow, resolution: Int, color: PDFPrintColor, apply: @escaping (Int, PDFPrintColor) -> Void) {
        let sheet = AdvancedPrintSettingsSheet(title: "高级打印设置", width: 400)
        let values = [150, 300, 600, 1200]
        let dpi = popup(values.map { "\($0) dpi" }, selected: values.firstIndex(of: resolution) ?? 1)
        let colors = popup(["彩色", "灰度", "黑白"], selected: color.rawValue)
        sheet.row("输出分辨率", dpi)
        sheet.row("颜色", colors)
        let guidance = NSTextField(wrappingLabelWithString: "分辨率取决于打印机支持的设置，不改变排版 PDF。")
        guidance.textColor = .secondaryLabelColor
        sheet.form.addArrangedSubview(guidance)
        sheet.present(on: owner) {
            apply(values[dpi.indexOfSelectedItem], PDFPrintColor(rawValue: colors.indexOfSelectedItem) ?? .color)
        }
    }

    private func present(on owner: NSWindow, apply: @escaping () throws -> Void) {
        form.addArrangedSubview(issue)
        let cancel = NSButton(title: "取消", target: nil, action: nil)
        observe(cancel) { [weak self] in
            if let window = self?.window { window.sheetParent?.endSheet(window, returnCode: .cancel) }
        }
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        let accept = NSButton(title: "确定", target: nil, action: nil)
        observe(accept) { [weak self] in
            guard let self else { return }
            do {
                try apply()
                window.sheetParent?.endSheet(window, returnCode: .OK)
            } catch {
                issue.stringValue = error.localizedDescription
                issue.isHidden = false
                sizeToFit()
            }
        }
        accept.keyEquivalent = "\r"
        accept.keyEquivalentModifierMask = []
        let buttons = NSStackView(views: [NSView(), cancel, accept])
        buttons.spacing = 8
        form.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -40).isActive = true
        sizeToFit()
        owner.beginSheet(window) { [self] _ in withExtendedLifetime(self) {} }
    }

    private func sizeToFit() {
        window.setContentSize(NSSize(width: form.frame.width, height: form.fittingSize.height))
    }

    private func row(_ title: String, _ control: NSControl) {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 112).isActive = true
        let row = NSStackView(views: [label, control])
        row.alignment = .centerY
        row.spacing = 8
        form.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -40).isActive = true
    }

    private func observe(_ control: NSControl, change: @escaping () -> Void) {
        actions[ObjectIdentifier(control)] = change
        control.target = self
        control.action = #selector(changed(_:))
    }

    @objc private func changed(_ sender: NSControl) { actions[ObjectIdentifier(sender)]?() }

    private static func popup(_ titles: [String], selected: Int) -> NSPopUpButton {
        let control = NSPopUpButton()
        control.addItems(withTitles: titles)
        control.selectItem(at: selected)
        return control
    }

    private static func field(_ value: Double, label: String) -> NSTextField {
        let control = NSTextField(string: display(value))
        control.setAccessibilityLabel(label)
        return control
    }

    private static func display(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }

    private static func number(_ field: NSTextField, bounds: ClosedRange<Double>, label: String) throws -> Double {
        let input = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), bounds.contains(value) else {
            throw PDFPrintIssue(message: "\(label)应为 \(bounds.lowerBound.formatted(.number.grouping(.never)))–\(bounds.upperBound.formatted(.number.grouping(.never))) mm。")
        }
        return value
    }
}
