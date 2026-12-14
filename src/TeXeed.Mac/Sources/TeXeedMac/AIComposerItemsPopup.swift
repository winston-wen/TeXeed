import AppKit

/// Pointer and accessibility activation must be able to leave focus on the anchor.
@MainActor class AIComposerItemButton: ActionButton {
    override var acceptsFirstResponder: Bool { isEnabled }
    override var handlesKeyboardActivation: Bool { true }
}

/// The composer and reply footer share focus, pointer and keyboard behavior.
@MainActor class AIChatActionButton: AIComposerItemButton {
    private(set) var hover = false
    private var tracking: NSTrackingArea?
    var available: Bool { isEnabled }
    var hoverActivation: NSTrackingArea.Options { .activeInKeyWindow }

    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { availabilityChanged() } }
    }

    func availabilityChanged() {
        if !available { cancelSpacePress() }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [hoverActivation, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty {
            guard available, !isHiddenOrHasHiddenAncestor else { return }
            if event.keyCode != 49 { fire?(); return }
        }
        // Space activates on release and is cancelled when focus moves away.
        super.keyDown(with: event)
    }
}

@MainActor class AIChatTextButton: AIChatActionButton {
    var showsHover: Bool { hover }

    func drawButton(_ context: CGContext, palette: Palette, content: () -> Void) {
        context.saveGState()
        let opacity: CGFloat = !available ? 0.4 : isHighlighted ? 0.7 : 1
        if opacity < 1 {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if available && showsHover {
            palette.composerChoiceHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        content()
        if opacity < 1 { context.endTransparencyLayer() }
        context.restoreGState()
    }
}

@MainActor final class AIComposerOptionsButton: AIComposerIconButton {
    var openContext: ((NSEvent?) -> Void)?

    override func rightMouseDown(with event: NSEvent) { if isEnabled { openContext?(event) } }

    override func keyDown(with event: NSEvent) {
        if !openFromKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self && openFromKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func openFromKey(_ event: NSEvent) -> Bool {
        guard isEnabled else { return false }
        if TeXeedTextContextMenu.matchesKeyboardShortcut(event) {
            if !event.isARepeat { openContext?(nil) }
            return true
        }
        return false
    }
}

@MainActor final class AIComposerKeyboardButton: ActionButton {
    private let caption = Caption(labelWithString: "")
    private var hovered = false
    private var hoverArea: NSTrackingArea?
    var hoverColor: NSColor = Palette(dark: true).composerChoiceHover { didSet { if hovered { needsDisplay = true } } }
    private(set) var openedFromMouse = false
    var moveChoice: ((Int) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        caption.font = .systemFont(ofSize: 13)
        caption.maximumNumberOfLines = 1
        caption.lineBreakMode = .byTruncatingTail
        caption.setAccessibilityElement(false)
        caption.translatesAutoresizingMaskIntoConstraints = false
        addSubview(caption)
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            caption.centerYAnchor.constraint(equalTo: centerYAnchor),
            caption.heightAnchor.constraint(equalToConstant: 17.29)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var title: String { didSet { caption.stringValue = title } }
    override var contentTintColor: NSColor? {
        didSet { caption.textColor = contentTintColor ?? .labelColor }
    }
    override var isEnabled: Bool {
        didSet { caption.alphaValue = isEnabled ? 1 : 0.45; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered && isEnabled else { return }
        hoverColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isEnabled }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        openedFromMouse = true
        defer { openedFromMouse = false }
        fire?()
    }

    override func keyDown(with event: NSEvent) {
        if !openFromKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self && openFromKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func openFromKey(_ event: NSEvent) -> Bool {
        guard isEnabled else { return false }
        let flags = event.modifierFlags.intersection([.shift, .control, .command, .option])
        if (flags.isEmpty || flags == .control), let moveChoice, [125, 126].contains(event.keyCode) {
            moveChoice(event.keyCode == 125 ? 1 : -1)
            return true
        }
        if flags.isEmpty && [36, 76, 49].contains(event.keyCode) { return true }
        guard flags.isEmpty && event.keyCode == 118 ||
              flags == .option && [125, 126].contains(event.keyCode) else { return false }
        if !event.isARepeat { fire?() }
        return true
    }

    private final class Caption: AIComposerFooterLabel {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The item list is an owned, nonactivating window, not a modal dialog.
@MainActor final class AIComposerItemsPopup {
    let content: AIEntriesController
    private var panel: ItemPanel?
    private weak var anchor: NSView?
    private weak var workspace: AIWorkspaceView?
    private var monitors: [NSObjectProtocol] = []
    private var mouseMonitor: Any?
    private var showingGeneration = UUID()
    private weak var pressedButton: NSButton? {
        didSet {
            (oldValue as? AIItemsButton)?.pointerCaptured = false
            (pressedButton as? AIItemsButton)?.pointerCaptured = true
        }
    }
    private weak var pressedSnapshot: AIInlineReferenceRow.PDFSnapshot?
    private var previewing = false
    private var holdsOpeningCapture = false
    private var suppressFocusOnlyRelease = false
    private var geometryPending = false

    var isShown: Bool { panel?.parent != nil }
    var contentSize: NSSize { panel?.frame.size ?? .zero }
    var surfaceWindow: NSWindow? { panel }

    init(content: AIEntriesController) {
        self.content = content
        content.onSnapshot = { [weak self] snapshot in self?.openSnapshot(snapshot) }
        content.onDone = { [weak self] in self?.close(clearFocus: true) }
        content.onLayoutChange = { [weak self] in self?.scheduleLayout() }
    }

    func toggleClosed(at candidate: NSView) -> Bool {
        guard isShown, anchor === candidate else { return false }
        close()
        return true
    }

    func show(anchor: NSView, workspace: AIWorkspaceView) {
        guard let owner = anchor.window, owner.isVisible, !anchor.isHiddenOrHasHiddenAncestor else { return }
        close()
        self.anchor = anchor
        self.workspace = workspace
        showingGeneration = UUID()
        let panel = panel ?? ItemPanel()
        self.panel = panel
        panel.alphaValue = owner.alphaValue
        if panel.contentViewController !== content { panel.contentViewController = content }
        owner.contentView?.layoutSubtreeIfNeeded()
        layout(panel, owner: owner, anchor: anchor, workspace: workspace)
        owner.makeFirstResponder(anchor)
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        panel.makeFirstResponder(nil)
        owner.makeFirstResponder(anchor)
        holdsOpeningCapture = true
        content.open()
        monitor(owner: owner, anchor: anchor, workspace: workspace)
    }

    func close(clearFocus: Bool = false) {
        guard let panel, let owner = panel.parent else { return }
        let returnKey = panel.isKeyWindow && NSApp.isActive
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        for monitor in monitors { NotificationCenter.default.removeObserver(monitor) }
        monitors.removeAll(keepingCapacity: true)
        pressedSnapshot = nil
        pressedButton?.highlight(false)
        pressedButton = nil
        holdsOpeningCapture = false
        suppressFocusOnlyRelease = false
        content.close()
        owner.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.makeFirstResponder(nil)
        if returnKey { owner.makeKey() }
        anchor = nil
        workspace = nil
        if clearFocus { owner.makeFirstResponder(nil) }
    }

    private func monitor(owner: NSWindow, anchor: NSView, workspace: AIWorkspaceView) {
        let center = NotificationCenter.default
        monitors.append(center.addObserver(forName: NSWindow.willCloseNotification, object: owner, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        monitors.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.previewing == false { self?.close() } }
        })
        for observed in [owner, panel].compactMap({ $0 }) {
            monitors.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: observed, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkKeyTransfer() }
            })
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
            monitors.append(center.addObserver(forName: name, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleLayout() }
            })
        }
        var view: NSView? = anchor
        // The anchor's local frame can stay the same when its enclosing row moves.
        while let current = view {
            current.postsFrameChangedNotifications = true
            monitors.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: current, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleLayout() }
            })
            if current === workspace { break }
            view = current.superview
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp
        ]) { [weak self] event in
            guard let self, !previewing else { return event }
            let consumed = (event.type == .keyDown || event.type == .keyUp) ? routeKey(event) : routePointer(event)
            return consumed ? nil : event
        }
    }

    private func openSnapshot(_ source: AIInlineReferenceRow.PDFSnapshot) {
        guard !previewing, let panel, panel.parent != nil, source.window === panel, let workspace,
              let image = NSImage(data: source.original) else { return }
        previewing = true
        // Ignore deferred key changes from the modal handoff, including callbacks already queued.
        showingGeneration = UUID()
        defer { previewing = false }
        AIImagePreview.present(image: image, alternative: source.title, from: source, dark: workspace.darkReadingTheme)
    }

    private func checkKeyTransfer() {
        guard !previewing else { return }
        let generation = showingGeneration
        Task { @MainActor [weak self] in
            guard let self, generation == showingGeneration, let panel, let owner = panel.parent else { return }
            // Key may be moving from the owning window into a clicked item, or back.
            guard NSApp.keyWindow !== owner, NSApp.keyWindow !== panel else { return }
            if let active = NSApp.keyWindow, active.parent === owner,
               active.accessibilityIdentifier() == "TeXeed.AI.OptionsPopup" { return }
            close()
        }
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        guard let panel, let owner = panel.parent else { return false }
        if event.window === panel, event.type == .keyDown,
           let source = panel.firstResponder as? AIInlineReferenceRow.SourceText {
            let modifiers = event.modifierFlags.intersection([.control,.command,.option,.shift])
            if modifiers == .control || modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": source.selectAll(nil); return true
                case "c": source.copySelection(to: .general); return true
                case "x", "v": return true
                default: break
                }
            }
            // WPF keeps the read-only caret fixed. Only Ctrl+Page moves the inner viewport.
            if modifiers.isEmpty || modifiers == .control {
                switch event.keyCode {
                case 116, 121:
                    if modifiers == .control, let box = source.enclosingScrollView as? AIReferenceScroll {
                        box.turnPage(event.keyCode == 121 ? 1 : -1)
                    }
                    return true
                case 36, 76, 115, 119: return true
                default: break
                }
            }
        }
        if event.window === panel, let snapshot = panel.firstResponder as? AIInlineReferenceRow.PDFSnapshot,
           [36, 49, 76].contains(event.keyCode) {
            if event.type == .keyDown && !event.isARepeat { openSnapshot(snapshot) }
            return true
        }
        if event.window === panel, let check = panel.firstResponder as? AICheckBox,
           event.keyCode == 49, event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            check.handleSpace(event)
            return true
        }
        if event.window === panel, let button = panel.firstResponder as? ActionButton,
           button is AIItemsDisclosure || button is AIItemsButton,
           [36, 49, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty {
            // The owner can otherwise consume Return as its default action.
            if event.type == .keyDown {
                if button.isEnabled && !event.isARepeat { button.keyDown(with: event) }
            } else if event.keyCode == 49 {
                button.keyUp(with: event)
            }
            return true
        }
        guard event.type == .keyDown else { return false }
        if event.window === panel, let editor = panel.firstResponder as? AICommentTextView,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           event.modifierFlags.intersection([.command, .control, .shift, .option]) == .control,
           editor.isEditable, !editor.hasMarkedText() {
            editor.paste(nil)
            return true
        }
        // A nonactivating panel can have the editor responder while the owner still handles key equivalents.
        if event.window === panel, let editor = panel.firstResponder as? AICommentTextView,
           event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.command, .control, .shift, .option]) == .control ||
           event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command {
            return editor.performKeyEquivalent(with: event)
        }
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if event.window === panel { return true }
            if event.window === owner, let responder = owner.firstResponder as? NSView,
               responder is AIComposerItemButton || responder is AIComposerKeyboardButton { return true }
        }
        if event.keyCode == 48, event.window === panel,
           event.modifierFlags.intersection([.command, .option, .function]).isEmpty,
           !event.modifierFlags.contains(.control) || panel.firstResponder is AICommentTextView {
            let moved = content.moveDisclosureFocus(in: panel, reverse: event.modifierFlags.contains(.shift),
                                                    control: event.modifierFlags.contains(.control))
            if moved {
                (panel.firstResponder as? AIItemsFocusable)?.keyboardFocus = true
            }
            return moved
        }
        if event.keyCode == 48, event.window === owner, let workspace,
           event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty {
            return workspace.moveConversationFocus(reverse: event.modifierFlags.contains(.shift))
        }
        return false
    }

    private func focusInPanel(_ target: NSView, panel: NSPanel) {
        guard target.acceptsFirstResponder else { return }
        // Only a click in a row gives the child key focus. It is never the main window.
        if NSApp.isActive && !panel.isKeyWindow { panel.makeKey() }
        panel.makeFirstResponder(target)
    }

    private func routePointer(_ event: NSEvent) -> Bool {
        guard let panel, let owner = panel.parent else { return false }
        if suppressFocusOnlyRelease {
            if event.type == .leftMouseUp {
                suppressFocusOnlyRelease = false
                return true
            }
            if event.type == .leftMouseDragged { return true }
        }
        if let snapshot = pressedSnapshot, event.type == .leftMouseDragged || event.type == .leftMouseUp {
            if event.type == .leftMouseUp {
                pressedSnapshot = nil
                if event.window === panel, snapshot.visibleRect.contains(snapshot.convert(event.locationInWindow, from: nil)) {
                    openSnapshot(snapshot)
                }
            }
            return true
        }
        if let pressed = pressedButton, event.type == .leftMouseDragged || event.type == .leftMouseUp {
            let inside = event.window === panel && pressed.bounds.contains(pressed.convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp {
                pressedButton = nil
                pressed.highlight(false)
                if inside, pressed.isEnabled {
                    // The mouse sequence already drew the press. Do not replay a synthetic click.
                    if let action = pressed as? ActionButton { action.sendAction(action.action, to: action.target) }
                    else { pressed.performClick(nil) }
                }
            } else {
                pressed.highlight(inside)
            }
            return true
        }
        if event.window === panel {
            guard event.type == .leftMouseDown, let view = panel.contentView else { return false }
            var hit = view.hitTest(view.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
            while let target = hit {
                if let button = target as? NSButton, button.isEnabled {
                    holdsOpeningCapture = false
                    (button as? AIItemsFocusable)?.keyboardFocus = false
                    focusInPanel(button, panel: panel)
                    pressedButton = button
                    button.highlight(true)
                    return true
                }
                if (target as? AIItemsLabel)?.isReferenceTitle == true ||
                    target is AIInlineReferenceRow.ContextLabel || target is AIInlineReferenceRow.FormulaPreview ||
                    target is AIInlineReferenceRow.PictureView || target is AIInlineReferenceRow.PDFSnapshot || content.isAttachmentContent(target) && (target is NSImageView || target is AIAttachmentPathLabel) {
                    pressedSnapshot = target as? AIInlineReferenceRow.PDFSnapshot
                    holdsOpeningCapture = false
                    focusInPanel(content.listFocusTarget, panel: panel)
                    return true
                }
                if let editor = target as? NSTextView, editor.isSelectable {
                    holdsOpeningCapture = false
                    focusInPanel(editor, panel: panel)
                    // The nonactivating panel may consume the first press for focus.
                    // Give the original press and its drag sequence to the text system once.
                    editor.mouseDown(with: event)
                    return true
                }
                if target === view { break }
                hit = target.superview
            }
            return false
        }
        if event.type == .leftMouseUp || event.type == .leftMouseDragged { return false }
        if event.type == .leftMouseDown, event.window === owner, let anchor,
           anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return false }
        if holdsOpeningCapture, event.type == .leftMouseDown, event.window === owner, let content = owner.contentView {
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            var hit = content.hitTest(point)
            while let target = hit {
                if let button = target as? AIComposerItemButton, button.isEnabled, let workspace, button.isDescendant(of: workspace) {
                    // WPF's initial popup capture gives the other anchor focus on this click,
                    // but only the next click opens its list.
                    holdsOpeningCapture = false
                    suppressFocusOnlyRelease = true
                    owner.makeFirstResponder(button)
                    return true
                }
                hit = target.superview
            }
        }
        if event.window === owner, let workspace, workspace.composerOptionsAnchor(at: event.locationInWindow) {
            return false
        }
        close()
        if event.type == .leftMouseDown, event.window === owner, let content = owner.contentView {
            // Dismissal must not absorb the click that put the caret back in the editor.
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            var hit = content.hitTest(point)
            while let target = hit {
                if let editor = target as? NSTextView, editor.isSelectable {
                    owner.makeFirstResponder(editor)
                    break
                }
                if target is NSControl { break } // Keep native control/field-editor dispatch.
                hit = target.superview
            }
        }
        return false
    }

    func scheduleLayout() {
        guard isShown, !geometryPending else { return }
        geometryPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            geometryPending = false
            guard let panel, let owner = panel.parent, let anchor, let workspace else { return }
            guard anchor.window === owner, !anchor.isHiddenOrHasHiddenAncestor else { close(); return }
            layout(panel, owner: owner, anchor: anchor, workspace: workspace)
        }
    }

    private func layout(_ panel: NSWindow, owner: NSWindow, anchor: NSView, workspace: AIWorkspaceView) {
        content.applyTheme(dark: workspace.darkReadingTheme)
        let size = content.fit(to: workspace.bounds.size)
        let button = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        var frame = NSRect(x: button.minX, y: button.maxY, width: size.width, height: size.height)
        if let available = owner.screen?.visibleFrame, available.intersects(button) {
            frame.origin.x = max(available.minX, min(frame.minX, available.maxX - frame.width))
            if frame.maxY > available.maxY, button.minY - frame.height >= available.minY {
                frame.origin.y = button.minY - frame.height
            } else {
                frame.origin.y = max(available.minY, min(frame.minY, available.maxY - frame.height))
            }
        }
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    private final class ItemPanel: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isReleasedWhenClosed = false
            isMovable = false
            becomesKeyOnlyIfNeeded = true
            animationBehavior = .none
            setAccessibilityIdentifier("TeXeed.AI.ItemsPopup")
        }

        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

    }
}
