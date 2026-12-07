import AppKit

/// The tab host owns one status row below the PDF scroll viewport.
@MainActor final class PDFPreviewStatusBar: NSView {
    static let rowHeight: CGFloat = 28
    private let label: NSTextField
    private let rule = NSView()
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private var labelCenter: NSLayoutConstraint!
    private let pdfTrailingInset: CGFloat

    var text: String {
        get { label.stringValue }
        set { if label.stringValue != newValue { label.stringValue = newValue } }
    }

    init(label caption: NSTextField? = nil, trailingInset: CGFloat = 12) {
        label = caption ?? NSTextField(labelWithString: "等待首次编译")
        pdfTrailingInset = trailingInset
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.PDF.StatusBar")
        label.setAccessibilityIdentifier("TeXeed.PDF.Status")
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.toolTip = "右键菜单或 ⌘+左键返回源码；预览设置在排版菜单中"
        for view in [rule, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        trailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset)
        labelCenter = label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.topAnchor.constraint(equalTo: topAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            leading,
            trailing,
            labelCenter
        ])
    }

    required init?(coder: NSCoder) { nil }

    func applyPalette(_ palette: Palette) {
        paint(self, palette.sidebar)
        paint(rule, palette.line)
        label.textColor = palette.muted
    }

    func setPDFChrome(_ pdf: Bool) {
        // The right base group can also host the existing Markdown preview.
        rule.isHidden = !pdf
        leading.constant = pdf ? 12 : 10
        trailing.constant = pdf ? -pdfTrailingInset : -9
        labelCenter.constant = pdf ? -0.5 : 0
    }
}
