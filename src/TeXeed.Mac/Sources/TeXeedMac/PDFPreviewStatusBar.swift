import AppKit

/// Each pane binds its status row to the visible PDF, independently of the main compilation entry.
@MainActor final class PDFPreviewStatusBar: NSView, NSTextFieldDelegate {
    static let rowHeight: CGFloat = 28
    private let message: NSTextField
    private let rule = NSView()
    private let prefix = NSTextField(labelWithString: "第")
    private let total = NSTextField(labelWithString: "")
    private let page = PageField()
    private weak var preview: PDFPreview?
    private var edited = false
    private var count = 0
    override var isFlipped: Bool { true }

    var text: String {
        get { message.stringValue }
        set {
            guard message.stringValue != newValue else { return }
            message.stringValue = newValue
            needsLayout = true
        }
    }

    init(label caption: NSTextField? = nil) {
        message = caption ?? NSTextField(labelWithString: "等待首次编译")
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.PDF.StatusBar")
        message.setAccessibilityIdentifier("TeXeed.PDF.Status")
        total.setAccessibilityIdentifier("TeXeed.PDF.Total")
        page.setAccessibilityLabel("当前页码")
        page.setAccessibilityIdentifier("TeXeed.PDF.Page")
        page.toolTip = "输入页码，按 Enter 或离开输入框后跳转"
        page.cell = PageNumberCell(textCell: "")
        page.isEditable = true
        page.isBezeled = false
        page.isBordered = false
        page.focusRingType = .none
        page.alignment = .center
        page.delegate = self
        page.wantsLayer = true
        page.layer?.borderWidth = 1
        message.lineBreakMode = .byTruncatingTail
        message.toolTip = "右键菜单或 ⌘+左键返回源码；预览设置在排版菜单中"
        addSubview(rule)
        for field in [prefix, page, total, message] {
            field.font = .systemFont(ofSize: 11)
            field.usesSingleLineMode = true
            field.isHidden = field !== message
            addSubview(field)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let pdf = !rule.isHidden
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        let mid = bounds.midY + (pdf ? 0.5 : 0)
        func place(_ field: NSTextField, _ x: CGFloat, _ width: CGFloat) {
            let height = field.intrinsicContentSize.height
            field.frame = field.frame(forAlignmentRect: CGRect(x: x, y: mid - height / 2, width: max(0, width), height: height))
        }
        var x: CGFloat = pdf ? 12 : 10
        if count > 0 && pdf {
            place(prefix, x, 11)
            let width = max(27, ceil(page.intrinsicContentSize.width) + 10)
            page.frame = CGRect(x: x + 14, y: mid - 11, width: width, height: 22)
            x = page.frame.maxX + 4
            let totalWidth = ceil(total.intrinsicContentSize.width)
            place(total, x, totalWidth)
            x += totalWidth + 10
        }
        place(message, x, bounds.width - x - (pdf ? 12 : 9))
    }

    func applyPalette(_ palette: Palette) {
        paint(self, palette.sidebar)
        paint(rule, palette.line)
        for field in [prefix, total, message] { field.textColor = palette.muted }
        page.textColor = palette.ink
        page.backgroundColor = palette.sidebar
        page.layer?.borderColor = palette.line.cgColor
    }

    func bind(_ next: PDFPreview?) {
        if preview !== next {
            finishEditing()
            if preview?.navigationFooter === self { preview?.navigationFooter = nil }
            preview = next
            next?.navigationFooter = self
        }
        refreshPages()
    }

    func refreshPages() {
        let pages = preview?.pageCount ?? 0
        if pages != count {
            count = pages
            total.stringValue = "/ \(pages) 页"
            for field in [prefix, page, total] { field.isHidden = pages == 0 }
            needsLayout = true
        }
        if !edited { displayCurrent() }
    }

    private func displayCurrent() {
        let value = count > 0 ? String(preview?.visiblePageNumber ?? 1) : ""
        if page.stringValue != value {
            page.stringValue = value
            needsLayout = true
        }
    }

    func finishEditing() {
        guard page.currentEditor() != nil else { return }
        window?.makeFirstResponder(nil)
    }

    private func commit(_ value: String) {
        guard edited else { return }
        edited = false
        let digits = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let number = Int32(digits),
           number > 0, number <= count {
            preview?.jumpToPage(Int(number))
        }
        displayCurrent()
        needsLayout = true
    }

    func controlTextDidChange(_ notification: Notification) {
        edited = true
        if let editor = page.currentEditor(), editor.string.utf16.count > 10 {
            editor.string = String(editor.string.prefix(10))
        }
        needsLayout = true
    }

    func controlTextDidEndEditing(_ notification: Notification) { commit(page.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        commit(textView.string)
        textView.string = page.stringValue
        textView.selectAll(nil)
        return true
    }

    func setPDFChrome(_ pdf: Bool) {
        rule.isHidden = !pdf
        needsLayout = true
    }
}

@MainActor private final class PageField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        let beginning = currentEditor() == nil
        super.mouseDown(with: event)
        if beginning { currentEditor()?.selectAll(nil) }
    }
}

@MainActor private final class PageNumberCell: NSTextFieldCell {
    private func line(_ frame: NSRect) -> NSRect {
        let height = min(frame.height, cellSize.height)
        return NSRect(x: frame.minX + 3, y: frame.midY - height / 2, width: max(0, frame.width - 6), height: height)
    }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: line(frame), in: view)
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: line(frame), in: view, editor: editor, delegate: delegate, event: event)
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: line(frame), in: view, editor: editor, delegate: delegate, start: start, length: length)
    }
}
