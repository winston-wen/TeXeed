import AppKit
import ImageIO
import CoreText

/// One reference owns its editor, selection and disclosure for the lifetime of the list.
@MainActor final class AIInlineReferenceRow: NSView, NSTextViewDelegate, @preconcurrency NSLayoutManagerDelegate {
    struct Model {
        let reference: AIReference
        let number: Int
        let text: String
        let toggle: ((Bool) -> Void)?
        let remove: (() -> Void)?
        var pendingImages: [AIInlineImageEdit]
        let report: (String) -> Void
        let change: (String, AIInlineImageEdit?, Bool) -> Void
        let loadDetail: () async throws -> AIAnnotationDetail
        let formula: ((@escaping (NSImage) -> Void) -> Void)?
    }

    private let check = AICheckBox(label: "", selected: false, changed: nil)
    private let name = AIItemsLabel(labelWithString: "")
    private let remove = AIItemsButton("×", fire: {})
    private let detailsButton = AIItemsDisclosure("查看上下文")
    private let context = NSStackView()
    private let editor = AICommentTextView()
    private let textScroll = FieldScroll()
    private let rule = NSView()
    // Keep empty image groups out of stack layout until a Tab actually lands on one.
    private let images = Section()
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
    private var sourceBoxes = [SourceScroll]()
    private var contextPreviews: [ContextLabel] = []
    private weak var originFormulaFallback: NSTextField?
    private weak var originState: NSTextField?
    private var thumbnails = [CommentPicture]()
    var onGeometryChange: (() -> Void)?
    var onSnapshot: ((PDFSnapshot) -> Void)?

    init() {
        super.init(frame: .zero)
        let header = NSView()
        check.controlSize = .small
        check.translatesAutoresizingMaskIntoConstraints = false
        name.isReferenceTitle = true
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        name.translatesAutoresizingMaskIntoConstraints = false
        remove.font = .systemFont(ofSize: 13)
        remove.translatesAutoresizingMaskIntoConstraints = false
        remove.fire = { [weak self] in
            guard let self, let action = model?.remove else { return }
            remove.returnFocusBeforeRemoval()
            action()
        }
        for element in [check, name, remove] { header.addSubview(element) }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 19.29),
            check.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            check.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 20),
            check.heightAnchor.constraint(equalToConstant: 14),
            name.leadingAnchor.constraint(equalTo: check.trailingAnchor),
            name.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            name.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -3),
            remove.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -3),
            remove.topAnchor.constraint(equalTo: header.topAnchor),
            remove.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            remove.widthAnchor.constraint(equalToConstant: 22.89)
        ])
        let detailsHeader = detailsButton.header(bottom: 1)
        detailsButton.fire = { [weak self] in self?.toggleContext() }
        context.orientation = .vertical
        context.alignment = .leading
        context.spacing = 0
        context.edgeInsets = NSEdgeInsets(top: 0, left: 1, bottom: 1, right: 1)
        context.isHidden = true
        textScroll.verticalScrollElasticity = .none
        textScroll.hasVerticalScroller = false
        textScroll.autohidesScrollers = true
        textScroll.borderType = .noBorder
        textScroll.drawsBackground = false
        textScroll.wantsLayer = true
        editor.didChangeFocus = { [weak self] focused in self?.textScroll.focused = focused }
        editor.isRichText = false
        editor.allowsUndo = true
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 16.25
        style.maximumLineHeight = 16.25
        editor.layoutManager?.usesFontLeading = false
        editor.defaultParagraphStyle = style
        editor.typingAttributes[.paragraphStyle] = style
        editor.textContainerInset = NSSize(width: 9, height: 7)
        editor.textContainer?.lineFragmentPadding = 2
        editor.layoutManager?.delegate = self
        editor.toolTip = "对此处的单独说明，可粘贴图片"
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
        editor.pasteImage = { [weak self] data in self?.pastePicture(data) }
        textScroll.documentView = editor
        textHeight = textScroll.heightAnchor.constraint(equalToConstant: 30.25)
        textHeight.isActive = true
        images.orientation = .vertical
        images.alignment = .leading
        images.spacing = 0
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
        originState?.stringValue = ref.state ?? "待提交"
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
            if let storage = editor.textStorage, let style = editor.defaultParagraphStyle {
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            }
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
        else if model?.pendingImages.isEmpty == false { showPictures([]) }
        if !context.isHidden {
            if model?.reference.pdfBlocks.isEmpty == false { requestDetails() }
            loadFormula()
        }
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
        for group in context.arrangedSubviews.compactMap({ $0 as? Section }) {
            for item in group.arrangedSubviews where item is NSImageView || item is SnapshotFrame {
                group.removeArrangedSubview(item)
                item.removeFromSuperview()
            }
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
        name.textColor = palette.chatInk
        remove.applyTheme(palette)
        editor.font = AIComposerTypography.sarasaFont(dark: dark, pointSize: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.backgroundColor = palette.sidebar
        editor.textColor = palette.chatInk
        editor.insertionPointColor = palette.chatInk
        textScroll.normalBorder = palette.line.cgColor
        rule.layer?.backgroundColor = palette.line.cgColor
        for label in contextPreviews { label.setInk(palette.chatInk) }
        for box in sourceBoxes { box.theme(palette) }
        for row in thumbnails { row.theme(palette) }
        originState?.textColor = palette.chatMuted
    }

    override func layout() {
        super.layout()
        updateTextHeight()
    }

    // WPF aligns the two TextBox faces to different baselines inside the same 7-point inset.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset offset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        offset.pointee = layoutManager === editor.layoutManager ? 12.547 : 14.027
        return true
    }

    func textDidChange(_ notification: Notification) {
        model?.change(editor.string, nil, false)
        updateTextHeight()
    }

    private func updateTextHeight() {
        guard let layout = editor.layoutManager, textScroll.bounds.width > 0 else { return }
        // Count display lines including the empty line after Return, before rounding to backing pixels.
        var glyph = 0, lines = 0
        while glyph < layout.numberOfGlyphs && lines < 8 {
            var range = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            guard NSMaxRange(range) > glyph else { break }
            glyph = NSMaxRange(range)
            lines += 1
        }
        if editor.string.hasSuffix("\n") { lines += 1 }
        let height = min(140, 14 + 16.25 * CGFloat(max(1, lines)))
        guard height != textHeight.constant else { return }
        textHeight.constant = height
        onGeometryChange?()
    }

    final class Section: NSStackView {
        override var acceptsFirstResponder: Bool { true }
    }

    // WPF keeps the answer, source list and PDF list in the Tab order even when empty.
    private func section() -> Section {
        let group = Section()
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 0
        context.addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: context.widthAnchor, constant: -2).isActive = true
        return group
    }

    var focusStops: [NSView] {
        // DockPanel declares the right-docked delete button before the checkbox.
        var stops: [NSView] = [remove, check, detailsButton].filter { $0.isEnabled }
        for case let group as Section in context.arrangedSubviews where !context.isHidden {
            stops.append(group)
            for item in group.arrangedSubviews {
                if let box = item as? SourceScroll { stops.append(box.text) }
                if let frame = item as? SnapshotFrame, let snapshot = frame.subviews.first as? PDFSnapshot {
                    stops.append(snapshot)
                }
            }
        }
        if editor.isEditable { stops.append(editor) }
        // WPF includes the image list in keyboard traversal even before the first paste.
        stops.append(images)
        for picture in thumbnails where picture.remove.isEnabled { stops.append(picture.remove) }
        return stops
    }

    private func toggleContext() {
        context.isHidden.toggle()
        detailsButton.expanded = !context.isHidden
        detailsButton.bottomBorder?.constant = context.isHidden ? -1 : 0
        if !context.isHidden, context.arrangedSubviews.isEmpty, let ref = model?.reference {
            let answer = section()
            if let anchor = ref.answerAnchor {
                if anchor.previewKind == "formula" {
                    let around = [anchor.previewBefore, anchor.previewAfter].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }.joined(separator: " … ")
                    let fallback = anchor.previewNumber.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "公式 (" + $0 + ")" }
                    originFormulaFallback = addContextText(fallback ?? (around.isEmpty ? anchor.quote : around), in: answer, limited: true)
                } else {
                    addContextText(ref.summary, in: answer, limited: true)
                }
            }
            let sources = section()
            for source in ref.sources {
                addContextText(source.file, in: sources)
                let box = SourceScroll()
                box.changed = { [weak self] in self?.onGeometryChange?() }
                box.text.layoutManager?.delegate = self
                box.configure(source.text, palette: Palette(dark: appearanceDark ?? true))
                sources.addArrangedSubview(box)
                box.widthAnchor.constraint(equalTo: sources.widthAnchor).isActive = true
                sourceBoxes.append(box)
            }
            let pages = section()
            for region in ref.pdfBlocks { addContextText("PDF 第 \(region.page) 页", in: pages) }
            let state = AIItemsLabel(labelWithString: ref.state ?? "待提交")
            state.font = .systemFont(ofSize: 13)
            state.textColor = Palette(dark: appearanceDark ?? true).chatMuted
            state.heightAnchor.constraint(equalToConstant: 17.29).isActive = true
            context.addArrangedSubview(state)
            state.widthAnchor.constraint(equalTo: context.widthAnchor, constant: -2).isActive = true
            originState = state
        }
        if !context.isHidden {
            if !contextLoaded && model?.reference.pdfBlocks.isEmpty == false { requestDetails() }
            loadFormula()
        }
        onGeometryChange?()
    }

    // The editor lives in a nonactivating popup. Keyboard focus takes priority over hover.
    private class FieldScroll: AIReferenceScroll {
        private static let hoverBorder = NSColor(srgbRed: 126/255, green: 180/255, blue: 234/255, alpha: 1).cgColor
        private static let focusBorder = Palette(dark: true).practiceFieldFocus.cgColor
        var normalBorder: CGColor? { didSet { updateBorder() } }
        var focused = false { didSet { updateBorder() } }
        private var hovered = false { didSet { updateBorder() } }
        private var tracking: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { hovered = false }
            else { updateBorder() }
        }
        // NSScrollView manages the backing layer border itself. Keep a separate outline
        // above the clip so tiling the document cannot clear the active field state.
        private let outline: CALayer = {
            let border = CALayer()
            border.name = "TeXeed.AI.ReferenceCommentBorder"
            border.borderWidth = 1
            border.zPosition = 1
            border.actions = ["bounds":NSNull(), "position":NSNull(), "borderColor":NSNull()]
            return border
        }()
        override func layout() {
            super.layout()
            if outline.superlayer !== layer { layer?.addSublayer(outline) }
            if outline.frame != bounds { outline.frame = bounds }
        }
        private func updateBorder() {
            outline.borderColor = focused ? Self.focusBorder : hovered ? Self.hoverBorder : normalBorder
        }
    }

    final class SourceText: NSTextView {
        func copySelection(to board: NSPasteboard) {
            let range = selectedRange()
            guard range.length > 0 else { return }
            let value = (string as NSString).substring(with: range)
            board.clearContents()
            board.setString(value, forType: .string)
        }

        var selectionTheme = Palette(dark:true) {
            didSet { updateSelection(active: window?.firstResponder === self) }
        }

        private func updateSelection(active: Bool) {
            selectedTextAttributes = [
                .backgroundColor: active ? selectionTheme.practiceSelection : NSColor.clear,
                .foregroundColor: active ? selectionTheme.practiceSelectionInk : selectionTheme.chatInk
            ]
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            updateSelection(active:true)
            (enclosingScrollView as? FieldScroll)?.focused = true
            return true
        }
        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            updateSelection(active:false)
            (enclosingScrollView as? FieldScroll)?.focused = false
            return true
        }
    }

    private final class SourceScroll: FieldScroll {
        let text = SourceText()
        override var pageInset: CGFloat { 2 * text.textContainerInset.height }

        override func tile() {
            super.tile()
            guard let bar = verticalScroller, !bar.isHidden, bounds.height > 2 else { return }
            let frame = NSRect(x: bounds.maxX - AIStableScrollRail.width - 1, y: 1,
                               width: AIStableScrollRail.width, height: bounds.height - 2)
            if bar.frame != frame { bar.frame = frame }
        }

        private lazy var height = heightAnchor.constraint(equalToConstant: 31.29)
        func configure(_ source: String, palette: Palette) {
            borderType = .noBorder
            installRail()
            wantsLayer = true
            layer?.masksToBounds = true
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = false
            text.textContainerInset = NSSize(width: 9, height: 7)
            text.textContainer?.lineFragmentPadding = 2
            text.textContainer?.widthTracksTextView = true
            // A rounded-up NSTextView height can expose a spurious rail and steal 14 points.
            // Keep the document exactly as tall as its viewport until the 140-point cap.
            text.isVerticallyResizable = false
            text.textContainer?.heightTracksTextView = false
            text.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
            text.autoresizingMask = [.width]
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 17.29
            style.maximumLineHeight = 17.29
            let content = NSMutableAttributedString(attributedString: AIBranchNavigationTypography.label(
                source, size: 13, ink: palette.chatInk, emojiRole: .itemLabel))
            content.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: content.length))
            text.textStorage?.setAttributedString(content)
            documentView = text
            theme(palette)
            height.isActive = true
        }

        func theme(_ palette: Palette) {
            tintRail(dark: palette.dark)
            backgroundColor = palette.sidebar
            text.backgroundColor = palette.sidebar
            text.textColor = palette.chatInk
            text.selectionTheme = palette
            normalBorder = palette.line.cgColor
        }

        var changed: (() -> Void)?

        override func layout() {
            super.layout()
            if updateHeight() { changed?() }
        }

        private func updateHeight() -> Bool {
            guard bounds.width > 0, let manager = text.layoutManager, let container = text.textContainer else { return false }
            if text.frame.width != contentSize.width { text.setFrameSize(NSSize(width: contentSize.width, height: text.frame.height)) }
            manager.ensureLayout(for: container)
            let required = max(31.29, manager.usedRect(for: container).height + 14)
            let measured = min(140, required)
            let documentHeight = required > 140 ? required : contentSize.height
            if text.frame.height != documentHeight {
                let position = contentView.bounds.origin
                text.setFrameSize(NSSize(width: contentSize.width, height: documentHeight))
                if position != contentView.bounds.origin { contentView.scroll(to: position) }
            }
            guard height.constant != measured else { return false }
            height.constant = measured
            return true
        }

    }

    private func loadFormula() {
        guard let formula = model?.formula, !formulaLoading, !formulaVisible else { return }
        let generation = presentationGeneration
        formulaLoading = true
        formula { [weak self] image in
            guard let self, showing, presentationGeneration == generation else { return }
            formulaLoading = false
            formulaVisible = true
            originFormulaFallback?.isHidden = true
            if let answer = context.arrangedSubviews.first as? Section {
                addFormula(image, in: answer)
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
                    let previews = [detail.pdfPreviewImage] + (detail.additionalPdfPreviews ?? [])
                    if let pages = context.arrangedSubviews.compactMap({ $0 as? Section }).last {
                        // Insert backwards so missing snapshots never shift a later page onto the wrong caption.
                        for (index, value) in previews.enumerated().reversed() {
                            guard index < pages.arrangedSubviews.count, let blocks = self.model?.reference.pdfBlocks,
                                  blocks.indices.contains(index), let value, let data = Data(base64Encoded: value),
                                  let snapshot = PDFSnapshot(data: data, page: blocks[index].page) else { continue }
                            snapshot.open = { [weak self] view in self?.onSnapshot?(view) }
                            insertSnapshot(snapshot, in: pages, at: index + 1)
                        }
                    }
                }
                showPictures(detail.images)
                onGeometryChange?()
            } catch {
                guard let self, detailGeneration == generation else { return }
                detailLoad = nil
                if !Task.isCancelled && !context.isHidden {
                    if let answer = context.arrangedSubviews.first as? Section { addContextText(error.localizedDescription, in: answer) }
                }
            }
        }
    }

    /// WPF wraps the excerpt at the full section width, then clips at 140 DIP.
    /// Shape only the lines that intersect the clip. The original quote stays intact.
    final class ContextLabel: NSTextField {
        var limited = false
        private var typesetter: CTTypesetter?
        private var lines: [CTLine] = []
        private var measuredWidth: CGFloat = 0
        override var alignmentRectInsets: NSEdgeInsets { .init() }
        override var intrinsicContentSize: NSSize {
            let h = CGFloat(max(1,lines.count)) * 17.29
            return NSSize(width: NSView.noIntrinsicMetric, height: limited ? min(140,h) : h)
        }

        func setInk(_ color: NSColor) {
            textColor = color
            typesetter = CTTypesetterCreateWithAttributedString(AIBranchNavigationTypography.label(
                stringValue, size: 13, ink: color, emojiRole: .itemLabel))
            let width = measuredWidth
            measuredWidth = 0
            fit(width)
        }

        override func layout() {
            super.layout()
            // The outer scroll rail can reduce the column after the initial measurement.
            fit(bounds.width)
        }

        func fit(_ width: CGFloat) {
            guard width > 0, width != measuredWidth, let typesetter else { return }
            measuredWidth = width
            let oldHeight = intrinsicContentSize.height
            lines.removeAll(keepingCapacity: true)
            var start = 0
            let length = stringValue.utf16.count
            while start < length && (!limited || CGFloat(lines.count) * 17.29 < 140) {
                let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
                guard count > 0 else { break }
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
                start += count
            }
            if intrinsicContentSize.height != oldHeight { invalidateIntrinsicContentSize() }
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.clip(to: bounds)
            cg.textMatrix = CGAffineTransform(scaleX: 1, y: isFlipped ? -1 : 1)
            for (index,line) in lines.enumerated() {
                let y = 14.027 + CGFloat(index) * 17.29
                cg.textPosition = CGPoint(x: 0, y: isFlipped ? y : bounds.height-y)
                CTLineDraw(line, cg)
            }
        }
    }

    @discardableResult
    private func addContextText(_ text: String, in group: Section, limited: Bool = false) -> NSTextField {
        let label = ContextLabel(labelWithString: text)
        label.limited = limited
        label.setInk(Palette(dark: appearanceDark ?? true).chatInk)
        label.fit(context.bounds.width - 2)
        contextPreviews.append(label)
        group.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        return label
    }

    final class FormulaPreview: NSImageView {}

    private final class SnapshotFrame: NSView {}

    final class PDFSnapshot: NSImageView {
        let title: String
        let original: Data
        var open: ((PDFSnapshot) -> Void)?

        init?(data: Data, page: Int) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
            // Keep the stored region intact for 100% zoom. Only decode a reduced copy for the list.
            let longest = max(width, height)
            let edge = min(longest, max(500, Int(500.0 * Double(height) / Double(width))))
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: edge] as CFDictionary
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            original = data
            title = "PDF 第 \(page) 页圈选区域"
            super.init(frame: .zero)
            // WPF computes the other axis of its 500-pixel decode in integral pixels.
            let displaySize = width > 500 ? NSSize(width: 500, height: max(1, (500 * CGFloat(height) / CGFloat(width)).rounded(.toNearestOrEven))) : .zero
            image = NSImage(cgImage: thumbnail, size: displaySize)
            imageScaling = .scaleProportionallyUpOrDown
            setAccessibilityLabel("查看图片 · " + title)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func accessibilityPerformPress() -> Bool {
            guard let open, window != nil else { return false }
            open(self)
            return true
        }
    }

    private func addFormula(_ image: NSImage, in group: Section) {
        let control = FormulaPreview(image: image)
        control.toolTip = model?.reference.answerAnchor?.previewSource
        control.setAccessibilityLabel("所选公式")
        control.imageScaling = .scaleProportionallyUpOrDown
        group.insertArrangedSubview(control, at: 0)
        control.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        control.heightAnchor.constraint(equalToConstant: image.size.height).isActive = true
        control.imageAlignment = .alignLeft
        onGeometryChange?()
    }

    private func insertSnapshot(_ control: PDFSnapshot, in group: Section, at index: Int) {
        guard let image = control.image else { return }
        let frame = SnapshotFrame()
        group.insertArrangedSubview(frame, at: index)
        frame.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        control.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(control)
        control.centerXAnchor.constraint(equalTo: frame.centerXAnchor).isActive = true
        control.topAnchor.constraint(equalTo: frame.topAnchor).isActive = true
        control.bottomAnchor.constraint(equalTo: frame.bottomAnchor).isActive = true
        let ratio = image.size.height / max(1, image.size.width)
        control.heightAnchor.constraint(equalTo: control.widthAnchor, multiplier: ratio).isActive = true
        control.widthAnchor.constraint(lessThanOrEqualTo: group.widthAnchor).isActive = true
        let scaled = control.widthAnchor.constraint(equalTo: group.widthAnchor)
        scaled.priority = .defaultHigh
        scaled.isActive = true
        control.heightAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
    }

    final class PictureView: NSImageView {
        override func menu(for event: NSEvent) -> NSMenu? { nil }
        override var acceptsFirstResponder: Bool { false }
    }

    final class CommentPicture: NSView {
        let source: AIPastedQuoteImage
        let remove = AIItemsButton("×", fire: {})
        private let error = NSTextField(labelWithString: "图片无法显示")

        init(_ item: AIPastedQuoteImage, palette: Palette, label: String = "批注图片") {
            source = item
            super.init(frame: .zero)
            remove.toolTip = "移除此图片"
            remove.setAccessibilityLabel(remove.toolTip)
            remove.font = .systemFont(ofSize: 13)
            remove.translatesAutoresizingMaskIntoConstraints = false
            addSubview(remove)
            NSLayoutConstraint.activate([
                remove.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
                remove.widthAnchor.constraint(equalToConstant: 18.89),
                remove.heightAnchor.constraint(equalToConstant: 19.29),
                bottomAnchor.constraint(greaterThanOrEqualTo: remove.bottomAnchor)
            ])
            let content: NSView
            if let data = Data(base64Encoded: item.imageBase64), let image = NSImage(data: data),
               image.size.width > 0, image.size.height > 0 {
                let picture = PictureView(image: image)
                picture.setAccessibilityLabel(label)
                picture.imageScaling = .scaleProportionallyUpOrDown
                picture.heightAnchor.constraint(equalTo: picture.widthAnchor,
                    multiplier: image.size.height / image.size.width).isActive = true
                picture.heightAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
                content = picture
            } else {
                error.font = .systemFont(ofSize: 13)
                error.heightAnchor.constraint(equalToConstant: 17.29).isActive = true
                content = error
            }
            content.translatesAutoresizingMaskIntoConstraints = false
            addSubview(content)
            let fill = content.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -3)
            fill.priority = .init(751)
            let fit = bottomAnchor.constraint(equalTo: content.bottomAnchor)
            fit.priority = .defaultHigh
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: leadingAnchor),
                content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                content.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -3),
                bottomAnchor.constraint(greaterThanOrEqualTo: content.bottomAnchor), fill, fit
            ])
            theme(palette)
        }

        required init?(coder: NSCoder) { nil }

        func theme(_ palette: Palette) {
            remove.applyTheme(palette)
            error.textColor = palette.chatInk
        }
    }

    private func pastePicture(_ data: Data) {
        guard var value = model else { return }
        let existing = thumbnails.reduce(0) { $0 + $1.source.imageBase64.utf8.count }
        guard data.count <= 8 * 1024 * 1024, existing + data.count * 4 / 3 <= 16 * 1024 * 1024 else {
            value.report("单张图片最多 8 MB，一条批注的图片合计最多约 12 MB。")
            return
        }
        let item = AIPastedQuoteImage(imageBase64: data.base64EncodedString())
        let edit = AIInlineImageEdit.append(item)
        value.pendingImages.append(edit)
        model = value
        appendPicture(item)
        value.change(editor.string, edit, false)
        onGeometryChange?()
    }

    private func appendPicture(_ item: AIPastedQuoteImage) {
        let row = CommentPicture(item, palette: Palette(dark: appearanceDark ?? true))
        row.remove.fire = { [weak self, weak row] in
            guard let self, let row, var value = model, let index = thumbnails.firstIndex(where: { $0 === row }) else { return }
            let edit = AIInlineImageEdit.remove(row.source, at: index)
            value.pendingImages.append(edit)
            model = value
            row.remove.returnFocusBeforeRemoval()
            thumbnails.remove(at: index)
            images.removeArrangedSubview(row)
            row.removeFromSuperview()
            images.isHidden = thumbnails.isEmpty
            value.change(editor.string, edit, false)
            onGeometryChange?()
        }
        images.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: images.widthAnchor).isActive = true
        thumbnails.append(row)
        images.isHidden = false
    }

    // Reopening while a write is pending must include edits that have not reached the notebook yet.
    private func showPictures(_ stored: [AIPastedQuoteImage]) {
        guard let model, stored.count == model.reference.imageCount else { return }
        var pictures = stored
        for edit in model.pendingImages {
            if let image = edit.add { pictures.append(image) }
            if let index = edit.removeIndex, pictures.indices.contains(index) {
                guard AIInlineImageEdit.remove(pictures[index], at: index).expectedHash == edit.expectedHash else { return }
                pictures.remove(at: index)
            }
        }
        guard thumbnails.map(\.source) != pictures else { return }
        for row in thumbnails { images.removeArrangedSubview(row); row.removeFromSuperview() }
        thumbnails.removeAll(keepingCapacity: true)
        images.isHidden = true
        for source in pictures { appendPicture(source) }
    }

}

/// Label geometry is independent of the platform button cell's padding.
@MainActor final class AIItemsDisclosure: ActionButton, AIItemsFocusable {
    private let label = AIItemsLabel(labelWithString: "")
    private var arrowColor = Palette(dark: true).chatMuted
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
    private(set) var bottomBorder: NSLayoutConstraint?
    func header(bottom: CGFloat) -> NSView {
        let box = NSView()
        translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(self)
        let border = bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -bottom)
        bottomBorder = border
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
            heightAnchor.constraint(equalToConstant: 25.29),
            border
        ])
        return box
    }

    init(_ text: String) {
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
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

    var keyboardFocus = false { didSet { needsDisplay = true } }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocus = false
        return true
    }

    func setLabel(_ text: String) {
        label.stringValue = text
        setAccessibilityLabel(text)
    }

    func applyTheme(_ palette: Palette) {
        label.textColor = palette.chatInk
        arrowColor = palette.chatMuted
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
        drawKeyboardFocus(in: cg, color: label.textColor ?? .labelColor)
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

@MainActor class AIListScroll: NSScrollView {
    func move(to y: CGFloat) {
        let clip = contentView
        var target = clip.bounds
        target.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        reflectScrolledClipView(clip)
    }

    private var wheelDirection: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        // The outer list follows the same 48-point wheel step as its nested text boxes.
        guard let documentView, event.scrollingDeltaY != 0, !event.modifierFlags.contains(.control) else {
            super.scrollWheel(with: event)
            return
        }
        let y = contentView.bounds.minY
        let limit = max(0, documentView.bounds.height - contentView.bounds.height)
        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            wheelDirection = 0
        } else {
            // WPF applies at most one discrete step per layout cycle, even for a doubled delta.
            delta = delta > 0 ? 48 : -48
            if wheelDirection == delta { return }
            if wheelDirection == 0 {
                DispatchQueue.main.async { [weak self] in self?.wheelDirection = 0 }
            }
            wheelDirection = delta
        }
        if (delta > 0 && y <= 0) || (delta < 0 && y >= limit) {
            enclosingScrollView?.scrollWheel(with: event)
        } else {
            move(to: min(limit, max(0, y - delta)))
        }
    }
}

/// The list and its read-only source boxes share the 14 DIP track. AppKit manages the clip.
@MainActor class AIReferenceScroll: AIListScroll {
    private let rail = AIStableScrollRail()
    var pageInset: CGFloat { 0 }
    var pageHeight: CGFloat { max(0, contentView.bounds.height - pageInset) }

    func turnPage(_ direction: Int) {
        move(to: contentView.bounds.minY + CGFloat(direction) * pageHeight)
    }

    func installRail() {
        scrollerStyle = .legacy
        rail.tracksInNonactivatingPanel = true
        verticalScroller = rail
        hasVerticalScroller = true
        autohidesScrollers = true
        rail.onDragTo = { [weak self] fraction in
            guard let self, let documentView else { return }
            move(to: fraction * max(0, documentView.bounds.height - contentView.bounds.height))
        }
        rail.onPage = { [weak self] direction in self?.turnPage(direction) }
    }

    func tintRail(dark: Bool) { rail.applyTheme(dark: dark) }

    // Resizing an excerpt changes the thumb fraction without moving the visible text.
    private var lastScrollY: CGFloat = 0
    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if pageInset > 0, let height = documentView?.bounds.height, height > clip.bounds.height {
            rail.knobProportion = pageHeight / (height - pageInset)
        }
        if clip === contentView, clip.bounds.minY != lastScrollY {
            lastScrollY = clip.bounds.minY
            rail.noteMovement()
        }
    }
}
