import AppKit

/// The attachment snapshot has the same title and close control as other sent
/// previews. Attachments without a quoted source have no body below the title.
@MainActor final class AISentAttachmentPreview: NSView {
    let turn: String
    private(set) var index: Int
    private let header = NSView()
    private let caption = NSTextField(labelWithString: "")
    private let close = CloseButton("×", fire: {})

    private static let top: CGFloat = 8
    private static let bottom: CGFloat = 10
    private static let headerHeight: CGFloat = 18.9
    private static let closeWidth: CGFloat = 17.8
    private static let closeMargin: CGFloat = 3
    static let rowHeight = top + headerHeight + bottom
    var closeControl: NSButton { close }
    var onCloseTraversal: ((Bool) -> Bool)? { get { close.move } set { close.move = newValue } }

    init(turn: String, index: Int, closePreview: @escaping () -> Void) {
        self.turn = turn
        self.index = index
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AI.SentAttachmentPreview")
        header.setAccessibilityIdentifier("TeXeed.AI.SentAttachmentPreview.Header")
        caption.font = .systemFont(ofSize: 12)
        caption.lineBreakMode = .byClipping
        close.fire = closePreview
        close.toolTip = "关闭原文预览"
        close.setAccessibilityLabel("关闭原文预览")
        close.setAccessibilityIdentifier("TeXeed.AI.SentAttachmentPreview.Close")
        addSubview(header)
        header.addSubview(close)
        header.addSubview(caption)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: Self.top, width: bounds.width, height: Self.headerHeight)
        let titleWidth = max(0, bounds.width - Self.closeWidth - Self.closeMargin * 2)
        close.frame = NSRect(x: titleWidth + Self.closeMargin, y: 0, width: Self.closeWidth, height: Self.headerHeight)
        caption.frame = NSRect(x: 0, y: 0, width: titleWidth, height: Self.headerHeight)
    }

    func apply(index: Int, ink: NSColor) {
        self.index = index
        let label = "原文 · \(index + 1)"
        if caption.stringValue != label { caption.stringValue = label }
        if caption.textColor != ink { caption.textColor = ink }
    }

    private final class CloseButton: ActionButton {
        var move: ((Bool) -> Bool)?
        override var handlesKeyboardActivation: Bool { true }

        override func mouseDown(with event: NSEvent) {
            _ = window?.makeFirstResponder(self)
            super.mouseDown(with: event)
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if event.keyCode == 53, modifiers.isEmpty {
                fire?()
                return
            }
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift,
               move?(modifiers == .shift) == true { return }
            super.keyDown(with: event)
        }
    }
}
