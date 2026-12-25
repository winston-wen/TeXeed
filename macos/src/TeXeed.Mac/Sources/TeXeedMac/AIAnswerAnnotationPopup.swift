import AppKit

/// Answers stay within the project window. Source and PDF annotations follow
/// the selected region and may extend outside the project window.
@MainActor final class AIAnswerAnnotationPopup {
    private var panel: Panel?
    private var hint: Panel?
    private var editor: AIAnnotationEditor?
    private var anchor: (() -> NSRect?)?
    private weak var answerHost: AIWorkspaceView?
    private weak var documentHost: NSView?
    private var manualTopLeft: NSPoint?
    private weak var hintControl: NSView?
    private var observers: [NSObjectProtocol] = []
    private var monitor: Any?
    private var layoutPending = false
    private var session = UUID()
    var onDocumentContextChange: (() -> Void)?
    var onOutsidePress: ((NSEvent) -> Void)?

    var isOpen: Bool { panel?.parent != nil }

    func show(_ editor: AIAnnotationEditor, in owner: NSWindow, answerHost: AIWorkspaceView? = nil,
              documentHost: NSView? = nil, anchor: @escaping () -> NSRect?) {
        close()
        let panel = panel ?? Panel()
        self.panel = panel
        self.editor = editor
        self.anchor = anchor
        self.answerHost = answerHost
        self.documentHost = documentHost
        session = UUID()
        panel.setAccessibilityIdentifier(documentHost == nil ? "TeXeed.AI.AnswerAnnotationPopup" : "TeXeed.AI.DocumentAnnotationPopup")
        _ = editor.view
        panel.contentViewController = editor
        editor.onAnswerSize = { [weak self] in self?.scheduleLayout() }
        editor.onAnswerDrag = { [weak self] delta in self?.drag(by: delta) }
        editor.onAnswerDeleteHint = { [weak self] text, control in self?.showHint(text, beside: control) }
        owner.addChildWindow(panel, ordered: .above)
        layout()
        // Returning to the project window must not resume typing in its previous composer.
        if answerHost != nil { _ = owner.makeFirstResponder(owner) }
        panel.orderFront(nil)
        if owner.isKeyWindow && NSApp.isActive { panel.makeKey() }
        editor.focusAnnotationText()
        observe(owner)
    }

    func applyTheme(_ theme: Palette) { editor?.applyAnswerTheme(theme) }

    func close() {
        closeHint()
        layoutPending = false
        session = UUID()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll(keepingCapacity: true)
        if let panel, let owner = panel.parent {
            let returnKey = panel.isKeyWindow && NSApp.isActive
            owner.removeChildWindow(panel)
            panel.orderOut(nil)
            if returnKey {
                owner.makeKey()
                _ = owner.makeFirstResponder(owner)
            }
        }
        panel?.contentViewController = nil
        editor?.onAnswerSize = nil
        editor?.onAnswerDrag = nil
        editor?.onAnswerDeleteHint = nil
        editor = nil
        anchor = nil
        answerHost = nil
        documentHost = nil
        manualTopLeft = nil
    }

    private func observe(_ owner: NSWindow) {
        let center = NotificationCenter.default
        let changed: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if documentHost != nil { onDocumentContextChange?() }
            else { scheduleLayout() }
        }
        if let preview = documentHost as? PDFPreview {
            observers += preview.observeAnnotationContext(changed)
        }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            observers.append(center.addObserver(forName: name, object: owner, queue: .main) { _ in
                MainActor.assumeIsolated { changed() }
            })
        }
        // A split divider can resize the Markdown host without resizing the window.
        if let host = (answerHost as NSView?) ?? documentHost {
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { _ in
                MainActor.assumeIsolated { changed() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: owner, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, event.window !== panel else { return event }
            editor?.resetAnswerDeletion()
            onOutsidePress?(event)
            return event
        }
    }

    private func scheduleLayout() {
        guard isOpen, !layoutPending else { return }
        layoutPending = true
        let token = session
        Task { @MainActor [weak self] in
            guard let self, session == token else { return }
            layoutPending = false
            layout()
        }
    }

    private func layout() {
        guard let panel, let owner = panel.parent, let content = owner.contentView, let editor else { return }
        let ownerFrame = owner.convertToScreen(content.convert(content.bounds, to: nil))
        let available = documentHost == nil ? ownerFrame.insetBy(dx: 8, dy: 8) : owner.screen?.visibleFrame ?? ownerFrame
        guard available.width > 0, available.height > 0 else { return }
        answerHost?.layoutSubtreeIfNeeded()
        let ideal = editor.answerPreferredSize
        let host = answerHost?.answerAnnotationHostWidth ?? documentHost?.bounds.width
        let hostWidth = host.map { max(220, $0 - 24) } ?? ideal.width
        let width = min(ideal.width, hostWidth, available.width), height = min(ideal.height, available.height)
        let pin = anchor?()
        let origin = manualTopLeft ?? NSPoint(x: pin?.minX ?? available.maxX, y: (pin?.minY ?? available.maxY) - 4)
        let frame = NSRect(x: max(available.minX, min(origin.x, available.maxX - width)),
                           y: max(available.minY, min(origin.y - height, available.maxY - height)),
                           width: width, height: height)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        panel.contentView?.layoutSubtreeIfNeeded()
        editor.measureAnswerHeight()
        if let hintControl { positionHint(at: hintControl) }
    }

    private func drag(by delta: NSPoint) {
        guard let panel else { return }
        manualTopLeft = NSPoint(x: panel.frame.minX + delta.x, y: panel.frame.maxY + delta.y)
        layout()
    }

    private func showHint(_ text: String?, beside control: NSView) {
        guard let text, let panel else { closeHint(); return }
        let hint = hint ?? Panel()
        self.hint = hint
        hintControl = control
        hint.ignoresMouseEvents = true
        hint.contentMinSize = NSSize(width: 86, height: 25)
        hint.contentMaxSize = hint.contentMinSize
        hint.setAccessibilityIdentifier("TeXeed.AI.AnswerAnnotationDeleteHint")
        let base: NSView
        let caption: NSTextField
        if let existing = hint.contentView, let field = existing.subviews.compactMap({ $0 as? NSTextField }).first {
            base = existing
            caption = field
        } else {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 86, height: 25))
            view.wantsLayer = true
            let field = NSTextField(labelWithString: "")
            field.font = .systemFont(ofSize: 12)
            field.alignment = .center
            field.frame = NSRect(x: 0, y: 4, width: 86, height: 17)
            field.autoresizingMask = [.width]
            view.addSubview(field)
            hint.contentView = view
            base = view
            caption = field
        }
        caption.stringValue = text
        base.appearance = panel.effectiveAppearance
        base.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        base.layer?.borderColor = NSColor.separatorColor.cgColor
        base.layer?.borderWidth = 1
        if hint.parent !== panel { panel.addChildWindow(hint, ordered: .above) }
        positionHint(at: control)
        hint.orderFront(nil)
    }

    private func positionHint(at control: NSView) {
        guard let hint, let panel, control.window === panel else { return }
        let rectangle = panel.convertToScreen(control.convert(control.bounds, to: nil))
        hint.setFrame(NSRect(x: rectangle.minX, y: rectangle.maxY, width: 86, height: 25), display: true)
    }

    private func closeHint() {
        hintControl = nil
        if let hint { hint.parent?.removeChildWindow(hint); hint.orderOut(nil) }
    }

    private final class Panel: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            hidesOnDeactivate = false
            isReleasedWhenClosed = false
            isMovable = false
            animationBehavior = .none
            becomesKeyOnlyIfNeeded = true
        }
        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, event.keyCode == 48,
               (contentView as? AIAnswerAnnotationLayout)?.handleTab(event) == true { return }
            super.sendEvent(event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.keyCode == 48, (contentView as? AIAnswerAnnotationLayout)?.handleTab(event) == true { return true }
            return super.performKeyEquivalent(with: event)
        }

        override var canBecomeKey: Bool { !ignoresMouseEvents }
        override var canBecomeMain: Bool { false }
    }
}
