import AppKit

@MainActor final class AIActivityDetailView: NSView {
    private let time = NSTextField(labelWithString: "")
    private let surface = NSStackView()
    private var code: NSScrollView?
    private var text: NSTextView?
    private var ruler: AIComposerLineNumbers?
    private var displayed: String?
    private var detailHeight: NSLayoutConstraint?
    private var longestLine: CGFloat = 0
    private var contentHeight: CGFloat = 0
    private let font = NSFont(name: "CascadiaMono-Light", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .light)

    override init(frame: NSRect) {
        super.init(frame: frame)
        time.font = .systemFont(ofSize: 13)
        time.setAccessibilityLabel("过程记录时间")
        time.translatesAutoresizingMaskIntoConstraints = false
        let stamp = NSView()
        stamp.addSubview(time)
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: stamp.leadingAnchor, constant: 8),
            time.trailingAnchor.constraint(lessThanOrEqualTo: stamp.trailingAnchor, constant: -8),
            time.topAnchor.constraint(equalTo: stamp.topAnchor, constant: 4),
            time.bottomAnchor.constraint(equalTo: stamp.bottomAnchor, constant: -4),
            stamp.heightAnchor.constraint(equalToConstant: 24)
        ])
        surface.orientation = .vertical
        surface.alignment = .leading
        surface.spacing = 0
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 8
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.addArrangedSubview(stamp)
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            stamp.widthAnchor.constraint(equalTo: surface.widthAnchor)
        ])
        setAccessibilityIdentifier("TeXeed.AIActivityDetail")
    }

    required init?(coder: NSCoder) { nil }

    func display(time label: String, details: String?, palette: Palette, width: CGFloat) -> CGFloat {
        time.stringValue = label
        time.textColor = palette.muted
        surface.layer?.backgroundColor = palette.sidebar.cgColor
        if let details {
            if code == nil { buildCode() }
            updateCode(details, palette: palette)
        }
        code?.isHidden = details == nil
        return resize(to: width)
    }

    func resize(to width: CGFloat) -> CGFloat {
        guard let code, !code.isHidden, let detailHeight, let text else { return 30 }
        let gutter = ruler?.ruleThickness ?? 33
        let bar = code.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: code.scrollerStyle) : 0
        let required = longestLine + 16 + gutter
        let horizontal = required + (contentHeight > 320 ? bar : 0) > width
        let content = contentHeight + (horizontal ? bar : 0)
        let height = min(320, content)
        let vertical = content > height
        code.hasHorizontalScroller = horizontal
        code.hasVerticalScroller = vertical
        detailHeight.constant = height
        let viewport = max(1, width - gutter - (vertical ? bar : 0))
        text.setFrameSize(NSSize(width: max(viewport, longestLine + 16), height: contentHeight))
        return 30 + height
    }

    private func buildCode() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = true
        let editor = NSTextView()
        editor.setAccessibilityLabel("过程记录详情")
        editor.font = font
        editor.isEditable = false
        editor.isSelectable = true
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = false
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.layoutManager?.usesFontLeading = false
        scroll.documentView = editor
        let numbers = AIComposerLineNumbers(scrollView: nil, orientation: .verticalRuler)
        numbers.minimumLineNumbers = 1
        numbers.attach(to: editor, in: scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        surface.addArrangedSubview(scroll)
        let height = scroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalTo: surface.widthAnchor), height])
        detailHeight = height
        ruler = numbers
        text = editor
        code = scroll
    }

    private func updateCode(_ details: String, palette: Palette) {
        guard let text else { return }
        ruler?.ink = palette.muted
        ruler?.paper = palette.sidebar
        ruler?.needsDisplay = true
        if displayed == details {
            text.textColor = palette.muted
            return
        }
        displayed = details
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = 20
        lines.maximumLineHeight = 20
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.muted, .paragraphStyle: lines]
        text.textStorage?.setAttributedString(NSAttributedString(string: details, attributes: attributes))
        if let layout = text.layoutManager, let container = text.textContainer {
            layout.ensureLayout(for: container)
            longestLine = ceil(layout.usedRect(for: container).width)
        }
        contentHeight = CGFloat(EditorLineIndex.starts(in: details as NSString).count) * 20 + 16
        ruler?.textChanged()
    }
}
