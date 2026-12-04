import AppKit

@MainActor final class SettingsPanel: NSObject {
    struct Choice {
        let settings: BridgeSettings
        let follow: Int
        let live: Bool
        let invert: Bool
        let crop: Bool
        let debounce: Int
    }

    private static let engines = [
        ("自动", "auto"), ("Latexmk", "latexmk"), ("XeLaTeX", "xeLaTeX"),
        ("pdfLaTeX", "pdfLaTeX"), ("LuaLaTeX", "luaLaTeX"), ("Tectonic", "tectonic")
    ]
    private let alert = NSAlert()
    private let engine = NSPopUpButton()
    private let enginePath = NSTextField()
    private let synctexPath = NSTextField()
    private let follow = NSPopUpButton()
    private let live = NSButton(checkboxWithTitle: "修改后自动保存并编译", target: nil, action: nil)
    private let invert = NSButton(checkboxWithTitle: "深色主题转换 PDF 配色", target: nil, action: nil)
    private let crop = NSButton(checkboxWithTitle: "裁去 PDF 空白边缘", target: nil, action: nil)
    private let debounce = NSTextField()
    private let detected = NSTextField(wrappingLabelWithString: "")
    private var settings: BridgeSettings

    init(settings: BridgeSettings, follow: Int, live: Bool, invert: Bool, crop: Bool, debounce: Int) {
        self.settings = settings
        super.init()
        engine.addItems(withTitles: Self.engines.map(\.0))
        engine.selectItem(at: Self.engines.firstIndex(where: { $0.1 == settings.engine }) ?? 0)
        enginePath.stringValue = settings.enginePath
        enginePath.placeholderString = "自动检测或填入可执行文件的绝对路径"
        synctexPath.stringValue = settings.synctexPath
        synctexPath.placeholderString = "自动检测或填入可执行文件的绝对路径"
        self.follow.addItems(withTitles: ["不跟随", "跟随光标", "跟随视图"])
        self.follow.selectItem(at: min(max(follow, 0), 2))
        self.live.state = live ? .on : .off
        self.invert.state = invert ? .on : .off
        self.crop.state = crop ? .on : .off
        self.debounce.integerValue = debounce
        alert.messageText = "排版设置"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.accessoryView = form()
    }

    func begin(for window: NSWindow, complete: @escaping (Choice) -> Void) {
        alert.beginSheetModal(for: window) { [self] result in
            guard result == .alertFirstButtonReturn else { return }
            settings.engine = Self.engines[max(0, engine.indexOfSelectedItem)].1
            settings.enginePath = enginePath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.synctexPath = synctexPath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            complete(.init(
                settings: settings, follow: follow.indexOfSelectedItem, live: live.state == .on,
                invert: invert.state == .on, crop: crop.state == .on, debounce: min(15000, max(250, debounce.integerValue))
            ))
        }
    }

    private func form() -> NSView {
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 490, height: 296))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let detect = NSButton(title: "检测引擎", target: self, action: #selector(detectTools))
        let engineRow = NSStackView(views: [engine, detect])
        engineRow.spacing = 8
        let grid = NSGridView(views: [
            [label("编译引擎"), engineRow],
            [label("引擎路径"), enginePath],
            [label("SyncTeX 路径"), synctexPath],
            [label("预览跟随"), follow],
            [label("实时预览延迟（毫秒）"), debounce],
            [NSGridCell.emptyContentView, live],
            [NSGridCell.emptyContentView, invert],
            [NSGridCell.emptyContentView, crop]
        ])
        grid.columnSpacing = 10
        grid.rowSpacing = 6
        grid.column(at: 1).xPlacement = .fill
        enginePath.widthAnchor.constraint(greaterThanOrEqualToConstant: 270).isActive = true
        detected.font = .systemFont(ofSize: 11)
        detected.textColor = .secondaryLabelColor
        detected.maximumNumberOfLines = 3
        stack.addArrangedSubview(grid)
        stack.addArrangedSubview(detected)
        detected.widthAnchor.constraint(equalTo: accessory.widthAnchor).isActive = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(stack)
        NSLayoutConstraint.activate([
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
