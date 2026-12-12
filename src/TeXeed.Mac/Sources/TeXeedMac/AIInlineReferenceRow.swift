import AppKit

/// One reference owns its editor, selection and disclosure for the lifetime of the list.
@MainActor final class AIInlineReferenceRow: NSView, NSTextViewDelegate {
    struct Model {
        let reference: AIReference
        let number: Int
        let text: String
        let toggle: ((Bool) -> Void)?
        let remove: (() -> Void)?
        let change: (String, AIPastedQuoteImage?, Bool) -> Void
        let openSource: () -> Void
        let loadDetail: () async throws -> AIAnnotationDetail
        let formula: ((@escaping (NSImage) -> Void) -> Void)?
    }

    private let check = AICheckBox(label: "", selected: false, changed: nil)
    private let name = NSTextField(labelWithString: "")
    private let remove = ActionButton("×", fire: {})
    private let detailsButton = AIItemsDisclosure("查看上下文")
    private let context = NSStackView()
    private let editor = AICommentTextView()
    private let textScroll = NSScrollView()
    private let rule = NSView()
    private let images = NSStackView()
    private var textHeight: NSLayoutConstraint!
    private var model: Model?
    private var contextLoaded = false
    private var showing = false
    private var presentationGeneration = UUID()
    private var formulaLoading = false
    private var formulaVisible = false
    private var detailLoad: Task<Void, Never>?
    private var detailGeneration = UUID()
    private var appearanceDark: Bool?
    private var contextPreviews: [NSTextField] = []
    private weak var originFormulaFallback: NSTextField?
    private weak var originState: NSTextField?
    private var thumbnails = [NSImageView]()
    var onGeometryChange: (() -> Void)?

    init() {
        super.init(frame: .zero)
        let header = NSView()
        check.controlSize = .small
        check.translatesAutoresizingMaskIntoConstraints = false
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.translatesAutoresizingMaskIntoConstraints = false
        remove.font = .systemFont(ofSize: 13)
        remove.translatesAutoresizingMaskIntoConstraints = false
        remove.fire = { [weak self] in self?.model?.remove?() }
        for element in [check, name, remove] { header.addSubview(element) }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 19.29),
            check.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            check.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 20),
            check.heightAnchor.constraint(equalToConstant: 14),
            name.leadingAnchor.constraint(equalTo: check.trailingAnchor),
            name.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -3),
            remove.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -3),
            remove.topAnchor.constraint(equalTo: header.topAnchor),
            remove.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            remove.widthAnchor.constraint(equalToConstant: 22.89)
        ])
        let detailsHeader = detailsButton.header(bottom: 1)
        detailsButton.fire = { [weak self] in self?.toggleContext() }
        context.orientation = .vertical
        context.alignment = .leading
        context.spacing = 4
        context.isHidden = true
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.borderType = .noBorder
        textScroll.drawsBackground = false
        textScroll.wantsLayer = true
        textScroll.layer?.borderWidth = 1
        textScroll.layer?.cornerRadius = 4
        textScroll.layer?.masksToBounds = true
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 13)
        editor.textContainerInset = NSSize(width: 2, height: 5)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = self
        editor.done = { [weak self] in
            guard let self else { return }
            model?.change(editor.string, nil, true)
        }
        editor.pasteImage = { [weak self] data in
            guard let self, data.count <= 8_000_000 else { return }
            model?.change(editor.string, .init(imageBase64: data.base64EncodedString()), false)
            if let image = NSImage(data: data) { appendThumbnail(image) }
        }
        textScroll.documentView = editor
        textHeight = textScroll.heightAnchor.constraint(equalToConstant: 30.25)
        textHeight.isActive = true
        images.orientation = .horizontal
        images.alignment = .centerY
        images.spacing = 4
        images.isHidden = true
        let stack = NSStackView(views: [header, detailsHeader, context, textScroll, images])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 2, bottom: 5, right: 2)
        addPinned(stack, to: self)
        for item in stack.arrangedSubviews {
            item.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -4).isActive = true
        }
        rule.translatesAutoresizingMaskIntoConstraints = false
        rule.wantsLayer = true
        addSubview(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func display(_ value: Model, dark: Bool) {
        let ref = value.reference
        let previousImageCount = model?.reference.imageCount
        model = value
        setAccessibilityIdentifier("TeXeed.AI.ReferenceRow." + ref.id)
        check.setAccessibilityIdentifier("TeXeed.AI.ReferenceCheck." + ref.id)
        check.setAccessibilityLabel(ref.title)
        check.state = ref.selected ? .on : .off
        check.changed = value.toggle
        check.isEnabled = value.toggle != nil
        name.stringValue = "#\(value.number) · \(ref.title)"
        name.toolTip = ref.title
        remove.isEnabled = value.remove != nil
        remove.toolTip = remove.isEnabled ? "移除此引用" : "追问出处暂不可删除"
        remove.setAccessibilityLabel(remove.toolTip)
        editor.setAccessibilityIdentifier("TeXeed.AI.ReferenceComment." + ref.id)
        editor.setAccessibilityLabel("对此处的单独说明，可粘贴图片")
        if editor.string != value.text {
            let at = min(editor.selectedRange().location, (value.text as NSString).length)
            editor.string = value.text
            editor.setSelectedRange(NSRange(location: at, length: 0))
        }
        applyTheme(dark: dark)
        if showing, previousImageCount != ref.imageCount, ref.imageCount > 0 && thumbnails.count != ref.imageCount {
            requestDetails()
        }
        updateTextHeight()
    }

    func startPresenting() {
        guard !showing else { return }
        showing = true
        if model?.reference.imageCount ?? 0 > 0 { requestDetails() }
        if !context.isHidden { requestDetails(); loadFormula() }
    }

    func stopPresenting() {
        showing = false
        presentationGeneration = UUID()
        formulaLoading = false
        formulaVisible = false
        detailGeneration = UUID()
        detailLoad?.cancel()
        detailLoad = nil
        contextLoaded = false
        originFormulaFallback?.isHidden = false
        for item in context.arrangedSubviews where item is NSImageView {
            context.removeArrangedSubview(item)
            item.removeFromSuperview()
        }
        for thumb in thumbnails { images.removeArrangedSubview(thumb); thumb.removeFromSuperview() }
        thumbnails.removeAll(keepingCapacity: true)
        images.isHidden = true
    }

    func applyTheme(dark: Bool) {
        guard appearanceDark != dark else { return }
        appearanceDark = dark
        let palette = Palette(dark: dark)
        detailsButton.applyTheme(palette)
        name.textColor = palette.ink
        remove.contentTintColor = palette.muted
        editor.backgroundColor = palette.editor
        editor.textColor = palette.ink
        editor.insertionPointColor = palette.ink
        textScroll.layer?.borderColor = palette.practiceGuide.cgColor
        rule.layer?.backgroundColor = palette.line.cgColor
        for label in contextPreviews { formatContextText(label, color: palette.ink) }
        originState?.textColor = palette.muted
    }

    override func layout() {
        super.layout()
        updateTextHeight()
        for preview in contextPreviews where preview.preferredMaxLayoutWidth != context.bounds.width {
            preview.preferredMaxLayoutWidth = context.bounds.width
        }
    }

    func textDidChange(_ notification: Notification) {
        model?.change(editor.string, nil, false)
        updateTextHeight()
    }

    private func updateTextHeight() {
        guard let layout = editor.layoutManager, let container = editor.textContainer, textScroll.bounds.width > 0 else { return }
        layout.ensureLayout(for: container)
        let height = min(140, max(30.25, ceil(layout.usedRect(for: container).height + editor.textContainerInset.height * 2)))
        guard height != textHeight.constant else { return }
        textHeight.constant = height
        onGeometryChange?()
    }

    private func toggleContext() {
        context.isHidden.toggle()
        detailsButton.expanded = !context.isHidden
        if !context.isHidden, context.arrangedSubviews.isEmpty, let model {
            let ref = model.reference
            if ref.sources.isEmpty && !ref.summary.isEmpty {
                if ref.protected, let anchor = ref.answerAnchor, anchor.previewKind == "formula" {
                    let around = [anchor.previewBefore, anchor.previewAfter].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }.joined(separator: " … ")
                    let fallback = anchor.previewNumber.map { "公式 (" + $0 + ")" } ?? (around.isEmpty ? anchor.quote : around)
                    originFormulaFallback = addContextText(fallback)
                } else {
                    addContextText(ref.summary)
                }
            }
            for source in ref.sources {
                addContextText(source.file)
                addContextText(source.text)
            }
            for region in ref.pdfBlocks { addContextText("PDF 第 \(region.page) 页") }
            if ref.protected {
                let state = NSTextField(labelWithString: ref.state ?? "待提交")
                state.font = .systemFont(ofSize: 13)
                state.textColor = Palette(dark: appearanceDark ?? true).muted
                context.addArrangedSubview(state)
                originState = state
            } else {
                context.addArrangedSubview(ActionButton("回到出处", fire: model.openSource))
            }
        }
        if !context.isHidden {
            if !contextLoaded { requestDetails() }
            loadFormula()
        }
        onGeometryChange?()
    }

    private func loadFormula() {
        guard let formula = model?.formula, !formulaLoading, !formulaVisible else { return }
        let generation = presentationGeneration
        formulaLoading = true
        formula { [weak self] image in
            guard let self, showing, presentationGeneration == generation else { return }
            formulaLoading = false
            formulaVisible = true
            if model?.reference.protected == true {
                originFormulaFallback?.isHidden = true
                addContextImage(image, label: "所选公式", first: true)
            } else {
                addContextImage(image, label: "所选公式")
            }
        }
    }

    private func requestDetails() {
        guard detailLoad == nil, let model else { return }
        let generation = UUID()
        detailGeneration = generation
        detailLoad = Task { [weak self] in
            do {
                let detail = try await model.loadDetail()
                guard let self, !Task.isCancelled, detailGeneration == generation else { return }
                detailLoad = nil
                if !context.isHidden && !contextLoaded {
                    contextLoaded = true
                    if let base64 = detail.pdfPreviewImage, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                        addContextImage(image, label: "所选 PDF 区域")
                    }
                }
                if detail.images.count == self.model?.reference.imageCount && detail.images.count != thumbnails.count {
                    for thumb in thumbnails { images.removeArrangedSubview(thumb); thumb.removeFromSuperview() }
                    thumbnails.removeAll(keepingCapacity: true)
                    for source in detail.images {
                        if let data = Data(base64Encoded: source.imageBase64), let image = NSImage(data: data) { appendThumbnail(image) }
                    }
                }
                onGeometryChange?()
            } catch {
                guard let self, detailGeneration == generation else { return }
                detailLoad = nil
                if !Task.isCancelled && !context.isHidden {
                    addContextText(error.localizedDescription)
                }
            }
        }
    }

    @discardableResult
    private func addContextText(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        label.isSelectable = true
        label.maximumNumberOfLines = 8
        formatContextText(label, color: Palette(dark: appearanceDark ?? true).ink)
        contextPreviews.append(label)
        context.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: context.widthAnchor).isActive = true
        return label
    }

    private func formatContextText(_ label: NSTextField, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color]
        label.attributedStringValue = AIReadingTypography.chatText(label.stringValue, attributes: attributes, emojiRole: .preview)
    }

    private func addContextImage(_ image: NSImage, label: String, first: Bool = false) {
        let control = NSImageView(image: image)
        control.imageScaling = .scaleProportionallyDown
        control.setAccessibilityLabel(label)
        if first { context.insertArrangedSubview(control, at: 0) }
        else { context.addArrangedSubview(control) }
        control.heightAnchor.constraint(equalToConstant: min(140, max(1, image.size.height))).isActive = true
        control.widthAnchor.constraint(equalTo: context.widthAnchor).isActive = true
        onGeometryChange?()
    }

    private func appendThumbnail(_ image: NSImage) {
        let thumbnail = NSImageView(image: image)
        thumbnail.imageScaling = .scaleProportionallyDown
        thumbnail.widthAnchor.constraint(equalToConstant: 36).isActive = true
        thumbnail.heightAnchor.constraint(equalToConstant: 36).isActive = true
        thumbnails.append(thumbnail)
        images.addArrangedSubview(thumbnail)
        images.isHidden = false
        onGeometryChange?()
    }
}

/// Label geometry is independent of the platform button cell's padding.
@MainActor final class AIItemsDisclosure: ActionButton {
    private let label = NSTextField(labelWithString: "")
    private var arrowColor = Palette(dark: true).muted
    // WPF Theme.xaml Expander uses a stroked path with a miter join and flat ends.
    private static let arrow: NSBezierPath = {
        let path = NSBezierPath()
        path.move(to: .zero)
        path.line(to: NSPoint(x: 4, y: 4))
        path.line(to: NSPoint(x: 0, y: 8))
        path.lineWidth = 1.5
        path.lineCapStyle = .butt
        path.lineJoinStyle = .miter
        return path
    }()
    var expanded = false {
        didSet {
            guard expanded != oldValue else { return }
            updateIndicator()
        }
    }

    // The 1 DIP expander border lies outside the toggle's hit area.
    func header(bottom: CGFloat) -> NSView {
        let box = NSView()
        translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
            heightAnchor.constraint(equalToConstant: 25.29),
            bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -bottom)
        ])
        return box
    }

    init(_ text: String) {
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(toggle)
        label.font = .systemFont(ofSize: 13)
        setLabel(text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 21.06),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.heightAnchor.constraint(equalToConstant: 17.29),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
        updateIndicator()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var handlesKeyboardActivation: Bool { true }
    @objc private func toggle() { fire?() }

    func setLabel(_ text: String) {
        label.stringValue = text
        setAccessibilityLabel(text)
    }

    func applyTheme(_ palette: Palette) {
        label.textColor = palette.ink
        arrowColor = palette.muted
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        if !isFlipped {
            cg.translateBy(x: 0, y: bounds.height)
            cg.scaleBy(x: 1, y: -1)
        }
        let halfWidth = (4 + 0.75 * sqrt(2.0)) / 2
        let halfHeight = (8 + 0.75 / sqrt(2.0)) / 2
        cg.translateBy(x: 8 + halfWidth, y: bounds.midY)
        if expanded { cg.rotate(by: .pi / 2) }
        cg.translateBy(x: -halfWidth, y: -halfHeight)
        arrowColor.setStroke()
        Self.arrow.stroke()
    }

    private func updateIndicator() {
        needsDisplay = true
        setAccessibilityExpanded(expanded)
    }
}
