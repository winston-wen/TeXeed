import AppKit

/// Counts in the picker exclude the header. The document model includes it.
@MainActor final class MarkdownTableSize: NSView, NSTextFieldDelegate {
    private let columns = NSTextField()
    private let rows = NSTextField()
    private let message = NSTextField(labelWithString: "")
    private let original: (rows: Int, columns: Int)
    private weak var accept: NSButton?
    private let grid = NSRect(x: 0, y: 32, width: 240, height: 210)
    private var hover: (rows: Int, columns: Int)?

    var size: (rows: Int, columns: Int)? {
        guard let r = Int(rows.stringValue), let c = Int(columns.stringValue),
              r > 0, c > 0, r < 10000 / c else { return nil }
        return (r + 1, c)
    }

    static func choose(in parent: NSWindow, rows: Int = 0, columns: Int = 0,
                       completion: @escaping ((rows: Int, columns: Int)?) -> Void) {
        guard parent.attachedSheet == nil else { completion(nil); return }
        let alert = NSAlert()
        alert.messageText = rows == 0 ? "插入表格" : "调整表格大小"
        alert.informativeText = "另有一行表头"
        let picker = MarkdownTableSize(rows: rows, columns: columns)
        alert.accessoryView = picker
        picker.accept = alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = picker.columns
        alert.beginTeXeedSheetModal(for: parent) { response in
            completion(response == .alertFirstButtonReturn ? picker.size : nil)
        }
        picker.columns.selectText(nil)
    }

    init(rows: Int, columns: Int) {
        original = (rows, columns)
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 282))
        func add(_ field: NSTextField, label: String, value: Int, x: CGFloat) {
            let title = NSTextField(labelWithString: label)
            title.sizeToFit()
            title.frame.origin = NSPoint(x: x, y: 256)
            addSubview(title)
            field.frame = NSRect(x: title.frame.maxX + 6, y: 253, width: 72, height: 24)
            field.stringValue = String(value)
            field.delegate = self
            field.setAccessibilityLabel(label)
            addSubview(field)
        }
        add(self.columns, label: "列", value: columns == 0 ? 3 : columns, x: 0)
        add(self.rows, label: "数据行", value: rows == 0 ? 2 : max(1, rows - 1), x: 116)
        message.frame = NSRect(x: 0, y: 3, width: 240, height: 20)
        message.textColor = .secondaryLabelColor
        addSubview(message)
        addTrackingArea(NSTrackingArea(rect: grid, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        refresh()
    }
    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    private func refresh() {
        hover = nil
        let choice = size
        accept?.isEnabled = choice != nil
        if let choice {
            message.stringValue = choice.rows < original.rows || choice.columns < original.columns
                ? "超出新范围的内容将被删除" : ""
        } else { message.stringValue = "请输入正整数，最多一万格" }
        needsDisplay = true
    }

    private func cell(_ event: NSEvent) -> (rows: Int, columns: Int)? {
        let p = convert(event.locationInWindow, from: nil)
        guard grid.contains(p) else { return nil }
        return (11 - Int((p.y - grid.minY) / 21), 1 + Int((p.x - grid.minX) / 40))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        hover = cell(event)
        if let hover {
            message.stringValue = hover.rows < original.rows || hover.columns < original.columns
                ? "超出新范围的内容将被删除" : "\(hover.columns) 列，\(hover.rows - 1) 行数据"
        }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { refresh() }
    override func mouseDown(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseUp(with event: NSEvent) {
        guard let choice = cell(event) else { return }
        rows.stringValue = String(choice.rows - 1)
        columns.stringValue = String(choice.columns)
        refresh()
        accept?.performClick(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let selection = hover ?? size
        for row in 0..<10 {
            for col in 0..<6 {
                let rect = NSRect(x: grid.minX + CGFloat(col * 40), y: grid.maxY - CGFloat((row + 1) * 21),
                                  width: 40, height: 21).insetBy(dx: 1.5, dy: 1.5)
                if let selection, row + 1 < selection.rows, col < selection.columns {
                    NSColor.controlAccentColor.withAlphaComponent(0.65).setFill()
                    rect.fill()
                }
                NSColor.separatorColor.setStroke()
                NSBezierPath(rect: rect).stroke()
            }
        }
    }
}
