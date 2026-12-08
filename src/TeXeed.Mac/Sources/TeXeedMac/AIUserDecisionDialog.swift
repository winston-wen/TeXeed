import AppKit
import CoreText

/// An owned, modeless decision window. No action is selected on the user's behalf.
@MainActor final class AIUserDecisionDialog: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private let window: ApprovalWindow
    private let scroll: SurfaceScroll
    private let frameView: AIToolWindowFrame
    private let document = FlippedPane()
    private let stack = FlippedPane()
    private let question: NSTextField
    private let details = FlippedPane()
    private let choices = FlippedPane()
    private let disclosure: ApprovalButton?
    private let decisionButtons: [ApprovalButton]
    private let other: ApprovalButton
    private let preview: String?
    private let previewLines: Int
    private let expandedPreviewHeight: CGFloat
    private let palette: Palette
    private let accessibilityRoot: String
    private var previewPane: NSView?
    private var previewScroll: NSScrollView?
    private var feedback: (pane: FlippedPane, scroll: NSScrollView, text: FeedbackText, submit: ApprovalButton)?
    private weak var owner: NSWindow?
    private var waiter: CheckedContinuation<AIUserDecision, Never>?
    private var decision: AIUserDecision = .deny
    private var applyingLayout = false
    private var detailsOpen = false
    private var feedbackHeight: CGFloat = 80
    private var feedbackWidth: CGFloat = 0
    private var manualSize = false
    private var sizeWasManualBeforeMaximizing = false
    // The reference's 700-DIP outer width leaves a 687-DIP client viewport.
    private let clientWidth: CGFloat = 687

    convenience init(question: String, preview: String, dark: Bool) {
        self.init(title: "允许修改会话正文？", question: question, preview: preview,
                  actions: [("拒绝", .deny), ("同意修改", .approve)], dark: dark, identifier: "TeXeed.AI.RevisionApproval")
    }

    convenience init(request: AIProjectDecisionRequest, dark: Bool) {
        let question = request.question + "\n\n" + request.options.map { "\($0.label)：\($0.description)" }.joined(separator: "\n\n")
        self.init(title: "需要你的决定", question: question, preview: nil,
                  actions: request.options.enumerated().map { ($0.element.label, .option($0.offset)) },
                  dark: dark, identifier: "TeXeed.AI.ProjectDecision")
    }

    convenience init(shell: AIProjectShellRequest, dark: Bool) {
        let question = "命令意图：\(shell.intent)\n\n影响范围：\(shell.impact)\n\n工作目录：\(shell.workingDirectory)" +
            "\n\n所需权限：当前 macOS 用户的文件、程序与网络访问权限，不会自动提升为管理员。" +
            "\n允许类似：本次会话内，相同目录的简单 Git 只读查询按同类查询记住；其他脚本仅记住完全相同的命令。"
        self.init(title: "允许执行此命令？", question: question, preview: shell.command,
                  actions: [("拒绝", .deny), ("允许一次", .option(0)), ("允许类似", .option(1))], dark: dark,
                  identifier: "TeXeed.AI.ShellApproval", detailLabel: "查看命令全文", referenceQuestionLines: true)
    }

    private init(title: String, question text: String, preview: String?, actions: [(String, AIUserDecision)],
                 dark: Bool, identifier: String, detailLabel: String = "查看拟保存的正文",
                 referenceQuestionLines: Bool = false) {
        let palette = Palette(dark: dark)
        self.palette = palette
        accessibilityRoot = identifier
        scroll = SurfaceScroll(dark: dark)
        frameView = AIToolWindowFrame(client: scroll, title: title)
        self.preview = preview
        question = preview == nil || referenceQuestionLines ? AIModelDecisionQuestion(frame: .zero) : NSTextField(frame: .zero)
        let lines = preview?.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) } ?? 0
        previewLines = lines
        expandedPreviewHeight = CGFloat(min(230, max(90, (lines + 1) * 20)))
        window = ApprovalWindow(contentRect: NSRect(x: 0, y: 0, width: clientWidth + AIToolWindowFrame.horizontalInset,
                                                 height: 148 + AIToolWindowFrame.verticalInset),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        disclosure = preview == nil ? nil : ApprovalButton(detailLabel, palette: palette, disclosure: true)
        decisionButtons = actions.map { ApprovalButton($0.0, palette: palette) }
        other = ApprovalButton("其他意见", palette: palette)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.collectionBehavior.insert(.fullScreenNone)
        window.enableCaptionMenu(maximized: false, captionHeight: AIToolWindowFrame.captionHeight, maximizedFrame: { [weak window] screen in
            let work = screen.visibleFrame
            let maxHeight = window?.contentMaxSize.height ?? work.height
            let height = min(work.height, maxHeight)
            return NSRect(x: work.minX - AIToolWindowFrame.rim, y: work.maxY - height,
                          width: work.width + AIToolWindowFrame.horizontalInset, height: height)
        }) { [weak self] maximized in
            guard let self else { return }
            if maximized {
                sizeWasManualBeforeMaximizing = manualSize
                manualSize = true
            } else {
                manualSize = sizeWasManualBeforeMaximizing
            }
            frameView.setMaximized(maximized)
        }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = palette.editor
        window.setAccessibilityIdentifier(identifier)
        window.delegate = self
        window.defaultButtonCell = nil
        question.cell = LabelCell(textCell: "")
        question.isEditable = false
        question.isSelectable = false
        question.isBordered = false
        question.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        // The frame supplies the measured caption inset; do not add the system
        // title-bar height a second time inside our own viewport.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.setAccessibilityIdentifier(identifier + ".Scroll")
        stack.setAccessibilityIdentifier(identifier + ".Stack")
        choices.setAccessibilityIdentifier(identifier + ".Choices")
        document.wantsLayer = true
        document.layer?.backgroundColor = palette.editor.cgColor
        scroll.documentView = document
        document.addSubview(stack)
        window.contentView = frameView
        question.attributedStringValue = AIBranchNavigationTypography.label(text, size: 13, ink: palette.chatInk)
        question.setAccessibilityIdentifier(identifier + ".Question")
        question.lineBreakMode = .byWordWrapping
        question.maximumNumberOfLines = 0
        stack.addSubview(question)
        if let disclosure {
            details.setAccessibilityIdentifier(identifier + ".Detail")
            stack.addSubview(details)
            details.addSubview(disclosure)
            disclosure.fire = { [weak self] in self?.toggleDetails() }
        }
        stack.addSubview(choices)
        for (button, (_, result)) in zip(decisionButtons, actions) {
            choices.addSubview(button)
            button.fire = { [weak self] in self?.finish(result) }
        }
        choices.addSubview(other)
        other.fire = { [weak self] in self?.openOrSubmitFeedback() }
    }

    func request(over owner: NSWindow) async -> AIUserDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: .deny); return }
                waiter = continuation
                self.owner = owner
                let work = owner.screen?.visibleFrame ?? owner.frame
                let width = min(clientWidth + AIToolWindowFrame.horizontalInset, work.width)
                window.contentMinSize = NSSize(width: min(122 + AIToolWindowFrame.horizontalInset, width),
                                               height: 90 + AIToolWindowFrame.verticalInset)
                window.contentMaxSize = NSSize(width: max(width, work.width), height: max(400, work.height - 80))
                window.setContentSize(NSSize(width: width, height: 148 + AIToolWindowFrame.verticalInset))
                arrange(fitWindow: true)
                var frame = window.frame
                frame.origin = NSPoint(x: min(max(owner.frame.midX - frame.width / 2, work.minX), work.maxX - frame.width),
                                       y: min(max(owner.frame.midY - frame.height / 2, work.minY), work.maxY - frame.height))
                window.setFrame(frame, display: false)
                wireKeyViews()
                owner.addChildWindow(window, ordered: .above)
                window.makeKeyAndOrderFront(nil)
                _ = window.makeFirstResponder(window)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(.deny) }
        }
    }

    func windowDidResize(_ notification: Notification) {
        if !applyingLayout { arrange(fitWindow: false) }
    }

    func windowWillStartLiveResize(_ notification: Notification) { manualSize = true }

    func windowWillClose(_ notification: Notification) {
        let returnToOwner = NSApp.isActive && window.isKeyWindow
        let owner = owner
        owner?.removeChildWindow(window)
        if returnToOwner, let owner {
            _ = owner.makeFirstResponder(owner)
            owner.makeKey()
        }
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: decision)
    }

    private func finish(_ answer: AIUserDecision) {
        guard waiter != nil else { return }
        decision = answer
        window.close()
    }

    private func toggleDetails() {
        guard let disclosure, let preview else { return }
        detailsOpen.toggle()
        disclosure.expanded = detailsOpen
        if detailsOpen, previewScroll == nil {
            let surface = makeEditor(editable: false)
            guard let text = surface.documentView as? NSTextView else { return }
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = 15.1067
            style.maximumLineHeight = style.minimumLineHeight
            text.textStorage?.setAttributedString(NSAttributedString(string: preview, attributes: [
                .font: AIReadingTypography.approvalCode, .foregroundColor: text.textColor ?? palette.chatInk,
                .paragraphStyle: style
            ]))
            let ruler = AIComposerLineNumbers(scrollView: surface, orientation: .verticalRuler)
            ruler.minimumLineNumbers = 0
            ruler.ink = .gray
            ruler.paper = palette.editor
            ruler.labelFont = text.font
            ruler.attach(to: text, in: surface)
            let widest = String(repeating: "0", count: String(previewLines).count) as NSString
            ruler.ruleThickness = 12 + ceil(widest.size(withAttributes: [.font: AIReadingTypography.approvalCode]).width)
            ruler.labelEndInset = 5
            ruler.trailingRule = .gray
            ruler.textChanged()
            let pane = FlippedPane()
            pane.setAccessibilityIdentifier(accessibilityRoot + ".PreviewPane")
            pane.addSubview(surface)
            details.addSubview(pane)
            previewPane = pane
            previewScroll = surface
        }
        previewPane?.isHidden = !detailsOpen
        wireKeyViews()
        arrange(fitWindow: true)
    }

    private func openOrSubmitFeedback() {
        if feedback != nil { submitFeedback(); return }
        let pane = FlippedPane()
        pane.setAccessibilityIdentifier(accessibilityRoot + ".Opinion")
        let box = FeedbackScroll(palette: palette)
        configureEditor(box, editable: true)
        box.setAccessibilityIdentifier(accessibilityRoot + ".OpinionScroll")
        guard let text = box.documentView as? FeedbackText else { return }
        text.submit = { [weak self] in self?.submitFeedback() }
        text.delegate = self
        text.toolTip = "Enter 换行；Ctrl+Enter 提交"
        let submit = ApprovalButton("提交", palette: palette, sidePadding: 16)
        submit.fire = { [weak self] in self?.submitFeedback() }
        pane.addSubview(box)
        pane.addSubview(box.outline)
        pane.addSubview(submit)
        stack.addSubview(pane)
        feedback = (pane, box, text, submit)
        wireKeyViews()
        arrange(fitWindow: true)
        _ = window.makeFirstResponder(text)
    }

    func textDidChange(_ notification: Notification) {
        measureOpinion()
    }

    private func measureOpinion() {
        guard let text = feedback?.text, let layout = text.layoutManager, let container = text.textContainer else { return }
        let inset = text.textContainerInset.height
        let lastVisible = layout.glyphRange(forBoundingRect: NSRect(x: 0, y: 0,
            width: container.containerSize.width, height: 160 - 2 * inset), in: container)
        let measured: CGFloat
        if lastVisible.upperBound < layout.numberOfGlyphs {
            measured = 160
        } else {
            measured = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY) + 2 * inset
        }
        text.usedHeight = measured
        let height = min(160, max(80, ceil(measured) + 2))
        guard feedbackHeight != height else { return }
        feedbackHeight = height
        arrange(fitWindow: true)
    }

    private func submitFeedback() {
        guard let text = feedback?.text else { return }
        let note = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.isEmpty { _ = window.makeFirstResponder(text); return }
        finish(.feedback(note))
    }

    private func makeEditor(editable: Bool) -> NSScrollView {
        let box = SurfaceScroll(dark: palette.dark)
        configureEditor(box, editable: editable)
        return box
    }

    private func configureEditor(_ box: NSScrollView, editable: Bool) {
        box.borderType = .noBorder
        box.drawsBackground = true
        box.backgroundColor = editable ? palette.sidebar : palette.editor
        let text: NSTextView = editable ? FeedbackText(frame: .zero) : NSTextView(frame: .zero)
        text.autoresizingMask = [.width]
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = editable ? NSSize(width: 10, height: 6) : .zero
        text.drawsBackground = false
        text.isRichText = false
        text.isEditable = editable
        text.isSelectable = true
        text.allowsUndo = editable
        text.font = editable ? AIComposerTypography.sarasaFont(dark: palette.dark, pointSize: 13) ??
            .monospacedSystemFont(ofSize: 13, weight: .regular) : AIReadingTypography.approvalCode
        text.textColor = editable ? palette.chatInk : palette.dark
            ? NSColor(srgbRed: 216 / 255, green: 204 / 255, blue: 200 / 255, alpha: 1) : palette.chatInk
        text.insertionPointColor = palette.chatInk
        text.selectedTextAttributes = [.backgroundColor: palette.practiceSelection, .foregroundColor: palette.practiceSelectionInk]
        text.setAccessibilityIdentifier(accessibilityRoot + (editable ? ".Feedback" : ".Preview"))
        box.documentView = text
    }

    private func wireKeyViews() {
        var order: [NSView] = []
        if let disclosure { order.append(disclosure) }
        if detailsOpen, let editor = previewScroll?.documentView { order.append(editor) }
        order.append(contentsOf: decisionButtons)
        order.append(other)
        if let feedback { order.append(contentsOf: [feedback.text, feedback.submit]) }
        window.tabStops = order
    }

    private func arrange(fitWindow: Bool) {
        guard !applyingLayout else { return }
        applyingLayout = true
        defer { applyingLayout = false }
        let margin: CGFloat = 20
        let viewport = scroll.contentSize.width
        let width = max(1, viewport - 2 * margin)
        let bounds = NSSize(width: width, height: .greatestFiniteMagnitude)
        let textHeight = (question as? AIModelDecisionQuestion)?.fit(width: width) ??
            max(17.5, ceil(question.attributedStringValue.boundingRect(
                with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading]).height * 2) / 2)
        question.frame = NSRect(x: 0, y: 0, width: width, height: textHeight)
        var y = question.frame.maxY + 14
        if let disclosure {
            let showHeight: CGFloat = 25
            let expanderInset: CGFloat = 1
            let previewHeight = detailsOpen ? expandedPreviewHeight : 0
            details.frame = NSRect(x: 0, y: y, width: width, height: 2 * expanderInset + showHeight + previewHeight)
            disclosure.frame = NSRect(x: expanderInset, y: expanderInset, width: max(1, width - 2 * expanderInset), height: showHeight)
            previewPane?.frame = NSRect(x: expanderInset, y: expanderInset + showHeight, width: disclosure.frame.width, height: previewHeight)
            previewScroll?.frame = NSRect(x: 8, y: 8, width: max(1, disclosure.frame.width - 16), height: max(0, previewHeight - 16))
            y = details.frame.maxY + 12
        }
        let top: CGFloat = 4
        let rowHeight: CGFloat = 33.5
        let buttons = decisionButtons + [other]
        var x: CGFloat = 0, rowY: CGFloat = 0, widest: CGFloat = 0
        for button in buttons {
            let trailing: CGFloat = button === other ? 0 : 8
            let buttonWidth = min(width, button.preferredWidth, button === other ? width : 620)
            if x > 0, x + buttonWidth + trailing > width {
                rowY += top + rowHeight
                x = 0
            }
            button.frame = NSRect(x: x, y: rowY + top, width: buttonWidth, height: rowHeight)
            x += buttonWidth + trailing
            widest = max(widest, x)
        }
        choices.frame = NSRect(x: max(0, width - widest), y: y, width: min(width, widest), height: rowY + top + rowHeight)
        y = choices.frame.maxY
        if let feedback {
            let height = feedbackHeight
            y += 12
            feedback.pane.frame = NSRect(x: 0, y: y, width: width, height: height + 8 + 33)
            feedback.scroll.frame = NSRect(x: 1, y: 1, width: max(1, width - 2), height: height - 2)
            (feedback.scroll as? FeedbackScroll)?.outline.frame = NSRect(x: 0, y: 0, width: width, height: height)
            feedback.submit.frame = NSRect(x: width - feedback.submit.preferredWidth, y: height + 8,
                                          width: feedback.submit.preferredWidth, height: 33)
            feedback.text.minSize.height = feedback.scroll.contentSize.height
            feedback.text.invalidateTextContainerOrigin()
            y = feedback.pane.frame.maxY
            if feedbackWidth != width {
                feedbackWidth = width
                DispatchQueue.main.async { [weak self] in self?.measureOpinion() }
            }
        }
        stack.frame = NSRect(x: margin, y: margin, width: width, height: y)
        let documentHeight = y + 2 * margin
        document.setFrameSize(NSSize(width: viewport, height: documentHeight))
        if fitWindow, !manualSize {
            let old = window.frame
            let frameHeight = min(window.contentMaxSize.height, documentHeight + AIToolWindowFrame.verticalInset)
            let minY = window.screen?.visibleFrame.minY ?? (owner?.screen?.visibleFrame.minY ?? -.greatestFiniteMagnitude)
            window.setFrame(NSRect(x: old.minX, y: max(minY, old.maxY - frameHeight), width: old.width, height: frameHeight), display: true)
        }
    }

    private final class FlippedPane: NSView { override var isFlipped: Bool { true } }

    private final class LabelCell: NSTextFieldCell {
        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            super.drawingRect(forBounds: rect).insetBy(dx: -2, dy: 0)
        }
    }

    private final class ApprovalWindow: TeXeedWindow {
        var tabStops: [NSView] = []
        private weak var spaceButton: ApprovalButton?

        override func resignKey() {
            cancelSpacePress()
            super.resignKey()
        }

        private func cancelSpacePress() {
            spaceButton?.highlight(false)
            spaceButton = nil
        }

        override func sendEvent(_ event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.control, .command, .option])
            if event.type == .keyUp, event.keyCode == 49, let pressed = spaceButton {
                let activate = pressed === firstResponder && pressed.isHighlighted && pressed.isEnabled
                cancelSpacePress()
                if activate { pressed.performClick(nil) }
                return
            }
            if event.type == .keyDown, event.keyCode != 49 { cancelSpacePress() }
            if event.type == .keyDown, modifiers.isEmpty {
                if event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true { return }
                if let button = firstResponder as? ApprovalButton, button.isEnabled {
                    switch event.keyCode {
                    case 36, 76:
                        if !event.isARepeat { button.performClick(nil) }
                        return
                    case 49:
                        if !event.isARepeat {
                            spaceButton = button
                            button.highlight(true)
                        }
                        return
                    default: break
                    }
                }
            }
            if event.type == .keyDown, event.keyCode == 48, modifiers.isEmpty, !tabStops.isEmpty {
                if let text = firstResponder as? NSTextView, !text.isEditable { return }
                let direction = event.modifierFlags.contains(.shift) ? -1 : 1
                let index = tabStops.firstIndex { $0 === firstResponder } ?? (direction == 1 ? -1 : 0)
                let next = tabStops[(index + direction + tabStops.count) % tabStops.count]
                if makeFirstResponder(next) { return }
            }
            super.sendEvent(event)
        }
    }

    private final class FeedbackText: NSTextView {
        var submit: (() -> Void)?
        var usedHeight: CGFloat = 0 {
            didSet { if oldValue != usedHeight { invalidateTextContainerOrigin(); needsDisplay = true } }
        }
        override var textContainerOrigin: NSPoint {
            var origin = super.textContainerOrigin
            if usedHeight > 0 { origin.y += max(0, (minSize.height - usedHeight) / 2) }
            return origin
        }
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            (enclosingScrollView as? FeedbackScroll)?.focused = accepted
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { (enclosingScrollView as? FeedbackScroll)?.focused = false }
            return accepted
        }
        override func keyDown(with event: NSEvent) {
            if (event.keyCode == 36 || event.keyCode == 76), event.modifierFlags.contains(.control) {
                submit?(); return
            }
            super.keyDown(with: event)
        }
    }

    private class SurfaceScroll: NSScrollView {
        private let rail = AIStableScrollRail()
        private var previousY: CGFloat?

        init(dark: Bool) {
            super.init(frame: .zero)
            scrollerStyle = .legacy
            hasVerticalScroller = true
            autohidesScrollers = true
            verticalScroller = rail
            rail.applyTheme(dark: dark)
            rail.target = self
            rail.action = #selector(railChanged)
            rail.onDragTo = { [weak self] value in self?.moveToFraction(value) }
            rail.onPage = { [weak self] direction in
                guard let self else { return }
                move(to: contentView.bounds.minY + CGFloat(direction) * contentView.bounds.height)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func reflectScrolledClipView(_ clip: NSClipView) {
            super.reflectScrolledClipView(clip)
            guard clip === contentView else { return }
            let y = clip.bounds.minY
            if let previousY, abs(previousY - y) > 0.01 { rail.noteMovement() }
            previousY = y
        }

        @objc private func railChanged(_ sender: NSScroller) { moveToFraction(sender.doubleValue) }

        private func moveToFraction(_ value: Double) {
            let content = contentView.documentRect
            let range = max(0, content.height - contentView.bounds.height)
            move(to: content.minY + range * max(0, min(1, value)))
        }

        private func move(to y: CGFloat) {
            let proposed = NSRect(x: contentView.bounds.minX, y: y, width: contentView.bounds.width, height: contentView.bounds.height)
            contentView.scroll(to: contentView.constrainBoundsRect(proposed).origin)
            reflectScrolledClipView(contentView)
        }
    }

    private final class FeedbackScroll: SurfaceScroll {
        final class Outline: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
        let outline = Outline()
        private let palette: Palette
        var focused = false { didSet { if oldValue != focused { updateBorder() } } }

        init(palette: Palette) {
            self.palette = palette
            super.init(dark: palette.dark)
            outline.wantsLayer = true
            outline.layer?.borderWidth = 1
            updateBorder()
        }

        required init?(coder: NSCoder) { nil }

        private func updateBorder() { outline.layer?.borderColor = (focused ? palette.practiceFieldFocus : palette.line).cgColor }
    }
}

/// WPF's TextBlock gives regular lines and empty paragraph separators the same inherited
/// 13-DIP line box. Use the matching baselines even when a fallback changes glyph metrics.
@MainActor final class AIModelDecisionQuestion: NSTextField {
    private static let line = CGFloat(17.29)
    private static let baseline = CGFloat(14.026666666666667)
    private var fittedWidth: CGFloat?
    private var lines: [CTLine?] = []

    var baselines: [CGFloat] {
        lines.indices.compactMap { lines[$0] == nil ? nil : Self.baseline + CGFloat($0) * Self.line }
    }

    func fit(width: CGFloat) -> CGFloat {
        if fittedWidth != width {
            fittedWidth = width
            let attributed = attributedStringValue
            let source = attributed.string as NSString
            let setter = CTTypesetterCreateWithAttributedString(attributed as CFAttributedString)
            lines.removeAll(keepingCapacity: true)
            var paragraphStart = 0
            while paragraphStart <= source.length {
                let tail = NSRange(location: paragraphStart, length: source.length - paragraphStart)
                let newline = source.rangeOfCharacter(from: .newlines, range: tail)
                let end = newline.location == NSNotFound ? source.length : newline.location
                if paragraphStart == end { lines.append(nil) }
                var i = paragraphStart
                while i < end {
                    let count = min(end - i, max(1, CTTypesetterSuggestLineBreak(setter, i, Double(width))))
                    lines.append(CTTypesetterCreateLine(setter, CFRange(location: i, length: count)))
                    i += count
                }
                if newline.location == NSNotFound { break }
                paragraphStart = newline.location + newline.length
                if source.character(at: newline.location) == 13, paragraphStart < source.length,
                   source.character(at: paragraphStart) == 10 { paragraphStart += 1 }
            }
            needsDisplay = true
        }
        return (CGFloat(lines.count) * Self.line * 2).rounded() / 2
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        for (i, line) in lines.enumerated() {
            guard let line else { continue }
            let baseline = Self.baseline + CGFloat(i) * Self.line
            context.textPosition = CGPoint(x: 0, y: bounds.height - baseline)
            CTLineDraw(line, context)
        }
    }
}

@MainActor final class ApprovalButton: ActionButton {
    private let palette: Palette
    private let disclosure: Bool
    private let sidePadding: CGFloat
    private let label: NSAttributedString
    private var tracking: NSTrackingArea?
    private var hovering = false
    var expanded = false { didSet { needsDisplay = true } }
    var preferredWidth: CGFloat { ceil(label.size().width) + 2 * sidePadding + 2 }

    init(_ caption: String, palette: Palette, disclosure: Bool = false, sidePadding: CGFloat = 14) {
        self.palette = palette
        self.disclosure = disclosure
        self.sidePadding = sidePadding
        label = AIBranchNavigationTypography.label(caption, size: 13, ink: palette.chatInk)
        super.init(frame: .zero)
        title = caption
        setAccessibilityLabel(caption)
        setButtonType(.momentaryPushIn)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(activate)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func activate() { fire?() }
    override var acceptsFirstResponder: Bool { true }
    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { highlight(false); return true }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        _ = window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: disclosure ? .arrow : .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.setAlpha(!isEnabled ? 0.4 : isHighlighted ? 0.7 : 1)
        if disclosure {
            let mark = NSBezierPath()
            if expanded {
                let direction: CGFloat = isFlipped ? 1 : -1
                mark.move(to: NSPoint(x: 7, y: bounds.midY - direction * 2))
                mark.line(to: NSPoint(x: 11, y: bounds.midY + direction * 2))
                mark.line(to: NSPoint(x: 15, y: bounds.midY - direction * 2))
            } else {
                mark.move(to: NSPoint(x: 8, y: bounds.midY + 4))
                mark.line(to: NSPoint(x: 12, y: bounds.midY))
                mark.line(to: NSPoint(x: 8, y: bounds.midY - 4))
            }
            palette.muted.setStroke()
            mark.lineWidth = 1.5
            mark.stroke()
        } else {
            let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            if isEnabled && hovering { palette.composerChoiceHover.setFill(); box.fill() }
            palette.line.setStroke()
            box.lineWidth = 1
            box.stroke()
        }
        let size = label.size()
        label.draw(at: NSPoint(x: disclosure ? 21 : (bounds.width - size.width) / 2,
                               y: (bounds.height - size.height) / 2))
        if window?.firstResponder === self {
            let focus = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            focus.setLineDash([1, 1], count: 2, phase: 0)
            palette.muted.setStroke()
            focus.lineWidth = 1
            focus.stroke()
        }
    }
}
