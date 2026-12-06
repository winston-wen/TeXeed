import AppKit

/// Pointer and accessibility activation must be able to leave focus on the anchor.
@MainActor final class AIComposerItemButton: ActionButton {
    override var acceptsFirstResponder: Bool { isEnabled }
}

/// The item list is an owned, nonactivating window, not a modal dialog.
@MainActor final class AIComposerItemsPopup {
    let content: AIEntriesController
    private var panel: ItemPanel?
    private weak var anchor: NSView?
    private weak var workspace: AIWorkspaceView?
    private var monitors: [NSObjectProtocol] = []
    private var mouseMonitor: Any?
    private weak var pressedButton: NSButton?
    private var holdsOpeningCapture = false
    private var suppressFocusOnlyRelease = false
    private var geometryPending = false

    var isShown: Bool { panel?.parent != nil }
    var contentSize: NSSize { panel?.frame.size ?? .zero }
    var surfaceWindow: NSWindow? { panel }

    init(content: AIEntriesController) {
        self.content = content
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
        let panel = panel ?? ItemPanel()
        self.panel = panel
        panel.alphaValue = owner.alphaValue
        if panel.contentViewController !== content { panel.contentViewController = content }
        owner.contentView?.layoutSubtreeIfNeeded()
        layout(panel, owner: owner, anchor: anchor, workspace: workspace)
        owner.makeFirstResponder(anchor)
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        holdsOpeningCapture = true
        content.open()
        monitor(owner: owner, anchor: anchor, workspace: workspace)
    }

    func close(clearFocus: Bool = false) {
        guard let panel, let owner = panel.parent else { return }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        for monitor in monitors { NotificationCenter.default.removeObserver(monitor) }
        monitors.removeAll(keepingCapacity: true)
        pressedButton?.highlight(false)
        pressedButton = nil
        holdsOpeningCapture = false
        suppressFocusOnlyRelease = false
        content.close()
        owner.removeChildWindow(panel)
        panel.orderOut(nil)
        anchor = nil
        workspace = nil
        if clearFocus { owner.makeFirstResponder(nil) }
    }

    private func monitor(owner: NSWindow, anchor: NSView, workspace: AIWorkspaceView) {
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            monitors.append(center.addObserver(forName: name, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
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
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown
        ]) { [weak self] event in
            guard let self else { return event }
            return routePointer(event) ? nil : event
        }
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
        if let pressed = pressedButton, event.type == .leftMouseDragged || event.type == .leftMouseUp {
            let inside = event.window === panel && pressed.bounds.contains(pressed.convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp {
                pressedButton = nil
                pressed.highlight(false)
                if inside, pressed.isEnabled { pressed.performClick(nil) }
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
                    // A click inside this non-key window still raises a native button action on release.
                    holdsOpeningCapture = false
                    pressedButton = button
                    button.highlight(true)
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
            animationBehavior = .none
            setAccessibilityIdentifier("TeXeed.AI.ItemsPopup")
        }

        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

    }
}
