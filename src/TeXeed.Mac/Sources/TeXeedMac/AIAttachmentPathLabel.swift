import AppKit

@MainActor final class AIAttachmentPathLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    let fullPath: String
    private let isDirectory: Bool
    private var measuredWidth: CGFloat?
    private lazy var naturalWidth = width(of: fullPath)

    init(_ path: String, isDirectory: Bool) {
        fullPath = path
        self.isDirectory = isDirectory
        super.init(frame: .zero)
        label.font = font
        label.stringValue = path
        label.setAccessibilityLabel(path)
        toolTip = path
        label.toolTip = path
        label.lineBreakMode = .byClipping
        addSubview(label)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    var displayedPath: String { label.stringValue }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(naturalWidth) + 4, height: label.intrinsicContentSize.height)
    }

    override func layout() {
        super.layout()
        label.frame = bounds
        let available = max(0, bounds.width - 4)
        guard available != measuredWidth else { return }
        measuredWidth = available
        label.stringValue = shortened(to: available)
    }

    private func shortened(to available: CGFloat) -> String {
        guard naturalWidth > available else { return fullPath }
        let terminal = isDirectory && (fullPath.hasSuffix("/") || fullPath.hasSuffix("\\")) ? String(fullPath.suffix(1)) : ""
        let stem = fullPath.dropLast(terminal.count)
        let ellipsis = "…"
        if available < width(of: ellipsis + terminal) { return terminal }
        if let separator = stem.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            let leaf = String(stem[separator...]) + terminal
            if width(of: ellipsis + leaf) <= available {
                return fitting(stem[..<separator], available - width(of: ellipsis + leaf), fromEnd: false) + ellipsis + leaf
            }
            let end = stem[stem.index(after: separator)...]
            return ellipsis + fitting(end, available - width(of: ellipsis + terminal), fromEnd: true) + terminal
        }
        let visible = fitting(stem, available - width(of: ellipsis + terminal), fromEnd: isDirectory)
        return isDirectory ? ellipsis + visible + terminal : visible + ellipsis
    }

    private func fitting(_ text: Substring, _ maximum: CGFloat, fromEnd: Bool) -> String {
        let characters = Array(text)
        var lower = 0, upper = characters.count
        while lower < upper {
            let count = (lower + upper + 1) / 2
            let candidate = String(fromEnd ? characters.suffix(count) : characters.prefix(count))
            if width(of: candidate) <= maximum { lower = count }
            else { upper = count - 1 }
        }
        return String(fromEnd ? characters.suffix(lower) : characters.prefix(lower))
    }

    private func width(of text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
}
