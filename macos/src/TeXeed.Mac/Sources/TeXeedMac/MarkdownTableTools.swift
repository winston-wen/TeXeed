import AppKit

/// One set of tools follows the active table without adding a line to the document.
@MainActor final class MarkdownTableTools: NSView {
    weak var owner: MarkdownNativeTable?
    private var buttons: [NSButton] = []
    private var dark: Bool?
    private var selected: Int?
    private var background = NSColor.clear
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityLabel("表格工具栏")
        let tools = [("tablecells", "调整表格大小"), ("text.alignleft", "左对齐"),
                     ("text.aligncenter", "居中对齐"), ("text.alignright", "右对齐"),
                     ("ellipsis", "更多表格操作"), ("trash", "删除表格"), ("arrow.up.and.down.and.arrow.left.and.right", "移动表格")]
        for (index, tool) in tools.enumerated() {
            let button = index == 6 ? MarkdownMoveHandle(frame: .zero) : NSButton(frame: .zero)
            button.tag = index
            button.title = ""
            button.isBordered = false
            button.refusesFirstResponder = true
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: tool.0, accessibilityDescription: tool.1)
            button.toolTip = tool.1
            button.setAccessibilityLabel(tool.1)
            button.target = self
            button.action = #selector(performTool(_:))
            buttons.append(button)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func performTool(_ sender: NSButton) {
        owner?.performTool(sender)
    }

    func display(_ table: MarkdownNativeTable, in body: NSTextView, alignment: String?, palette: Palette) {
        owner = table
        (buttons.last as? MarkdownMoveHandle)?.owner = table
        if superview !== body { body.addSubview(self, positioned: .above, relativeTo: nil) }
        let area = table.frame
        // A document can start with a table. Keep all actions reachable at the top edge.
        let above = area.minY >= 20
        let height: CGFloat = above ? min(26, area.minY) : 26
        let y = above ? area.minY - height : area.maxY
        let next = NSRect(x: area.minX, y: max(0, y), width: area.width, height: height)
        if frame != next {
            frame = next
            let width = min(28, next.width / 7)
            for (index, button) in buttons.enumerated() {
                let x = index == 6 ? 0 : index < 4 ? CGFloat(index + 1) * width : next.width - CGFloat(6 - index) * width
                button.frame = NSRect(x: x, y: 0, width: width, height: height)
            }
        }
        let column = alignment == "left" ? 1 : alignment == "center" ? 2 : alignment == "right" ? 3 : nil
        guard dark != palette.dark || selected != column else { return }
        dark = palette.dark
        selected = column
        background = palette.editor
        for button in buttons {
            let highlighted = button.tag == column
            button.contentTintColor = highlighted ? palette.accent : palette.ink
            button.setAccessibilityValue(highlighted ? 1 : 0)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        if let selected {
            let button = buttons[selected]
            button.contentTintColor?.setStroke()
            NSBezierPath(roundedRect: button.frame.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).stroke()
        }
    }
}
