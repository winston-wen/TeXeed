import AppKit
import CoreText

/// The project stays key while a click or Tab gives the command logical focus
/// in the owned notice.
@MainActor final class AIPracticeUnlockPopup {
    private let panel = Surface()
    private let canvas = Canvas()
    private let body = Body()
    private weak var anchor: NSView?
    private weak var owner: NSWindow?
    private var monitor: Any?
    private var notifications: [NSObjectProtocol] = []
    var onDismiss: (() -> Void)?
    var dispatchAction: (() -> Void)?
    var canFocusCommand: (() -> Bool)?
    var isWaiting = false
    var isSaving = false {
        didSet { body.command.isEnabled = !isSaving && !isBusy }
    }
    var isBusy = false {
        didSet {
            body.command.isEnabled = !isSaving && !isBusy
            if isBusy { setCommandFocus(false) }
        }
    }
    var contentView: NSView { body }
    var isCommandFocused: Bool { body.command.logicalFocus }
    var frame: NSRect { panel.convertToScreen(body.convert(body.bounds, to: nil)) }

    init() {
        panel.contentView = canvas
        canvas.addSubview(body)
        body.command.fire = { [weak self] in self?.dispatchAction?() }
        body.command.onPointerDown = { [weak self] in self?.setCommandFocus(true) }
    }

    func open(from target: NSView, palette: Palette, focusCommand: Bool = false) {
        guard let window = target.window else { return }
        if owner !== window {
            close()
            owner = window
        }
        if anchor !== target {
            anchor = target
            setCommandFocus(false)
            body.usesMultilineAnchor = target is AIPracticeMultiline
        }
        body.apply(palette)
        place()
        if window.isVisible && !panel.isVisible {
            panel.order(.above, relativeTo: window.windowNumber)
            observe(window)
        }
        if focusCommand && body.command.isEnabled { setCommandFocus(true) }
    }

    func display(_ text: String, action: String, palette: Palette) {
        body.display(text, action: action, palette: palette)
        place()
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        notifications.removeAll(keepingCapacity: true)
        setCommandFocus(false)
        panel.orderOut(nil)
        anchor = nil
        owner = nil
    }

    private func setCommandFocus(_ selected: Bool) {
        guard body.command.logicalFocus != selected else { return }
        body.command.logicalFocus = selected
        _ = panel.makeFirstResponder(selected ? body.command : nil)
        if selected {
            NSAccessibility.post(element: body.command, notification: .focusedUIElementChanged)
        }
    }

    private func place() {
        guard let anchor, let owner else { return }
        let bounds = (anchor as? AIPracticeMultiline)?.unlockAnchorBounds ?? anchor.bounds
        let target = owner.convertToScreen(anchor.convert(bounds, to: nil))
        let size = body.fittedSize
        var rect = NSRect(x: target.minX, y: target.minY - size.height, width: size.width, height: size.height)
        if let available = owner.screen?.visibleFrame, available.intersects(target) {
            rect.origin.x = min(max(available.minX, rect.minX), available.maxX - rect.width)
            if rect.minY < available.minY { rect.origin.y = min(available.maxY - rect.height, target.maxY) }
        }
        // WindowServer rounds an auxiliary window to whole points. Keep the
        // visible border and hit targets on the original half-point guides.
        let envelope = rect.integral
        if envelope != panel.frame { panel.setFrame(envelope, display: true) }
        body.frame = NSRect(x: rect.minX - panel.frame.minX, y: panel.frame.maxY - rect.maxY,
                            width: rect.width, height: rect.height)
        body.layoutSubtreeIfNeeded()
    }

    private func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            notifications.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        for (notification, sender) in [(NSWindow.willCloseNotification, window as AnyObject),
                                       (NSApplication.didResignActiveNotification, NSApp as AnyObject)] {
            notifications.append(center.addObserver(forName: notification, object: sender, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onDismiss?() }
            })
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown || event.type == .keyUp { return routeKey(event) ? nil : event }
            if event.window === owner { setCommandFocus(false) }
            return event
        }
    }

    @discardableResult
    func routeKey(_ event: NSEvent) -> Bool {
        guard let owner, let anchor, event.window === owner || event.window === panel else { return false }
        if event.type == .keyUp {
            guard isCommandFocused, event.keyCode == 49 else { return false }
            body.command.keyUp(with: event)
            return true
        }
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty else { return false }
        let withShift = event.modifierFlags.contains(.shift)
        if event.keyCode == 53 && !withShift && isCommandFocused {
            onDismiss?()
            if anchor is AIPracticeChoice { _ = owner.makeFirstResponder(owner) }
            return true
        }
        let focusesChoiceCommand = event.keyCode == 49 && !isCommandFocused && anchor is AIPracticeChoice
        if event.keyCode == 48 || focusesChoiceCommand {
            if isCommandFocused {
                setCommandFocus(false)
                return withShift
            }
            guard !withShift, Self.containsFocus(owner.firstResponder, target: anchor) else { return false }
            if isBusy || canFocusCommand?() == false { return false }
            if isSaving { return true }
            if panel.isVisible && !isWaiting {
                panel.orderOut(nil)
                place()
                panel.order(.above, relativeTo: owner.windowNumber)
            }
            setCommandFocus(true)
            return true
        }
        if isCommandFocused, !withShift, [36, 49, 76].contains(event.keyCode) {
            if !isSaving && !event.isARepeat { body.command.keyDown(with: event) }
            return true
        }
        return false
    }

    private static func containsFocus(_ responder: NSResponder?, target: NSView) -> Bool {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field === target || field.isDescendant(of: target)
        }
        guard let view = responder as? NSView else { return false }
        return view === target || view.isDescendant(of: target) ||
            (view is AIPracticeControl && target.isDescendant(of: view))
    }

    private final class Surface: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isReleasedWhenClosed = false
            isMovable = false
            animationBehavior = .none
            setAccessibilityIdentifier("TeXeed.AI.PracticeUnlock")
        }
        override var canBecomeMain: Bool { false }
        override var canBecomeKey: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private final class Canvas: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
    }

    private final class Body: NSView {
        private let label = NSTextField(labelWithString: "")
        let command = Command("解锁本轮题目", fire: {})
        private var palette = Palette(dark: true)
        private var message = "已锁定"
        private var captionWidth: CGFloat = 54
        private var commandWidth: CGFloat = 124
        private var paintedText: String?
        private var paintedTitle: String?
        private var paintedTheme: Bool?
        var usesMultilineAnchor = false { didSet { if oldValue != usesMultilineAnchor { needsLayout = true } } }
        private var commandHeight: CGFloat { usesMultilineAnchor ? 31 : 28.5 }
        override var isFlipped: Bool { true }
        var fittedSize: NSSize {
            NSSize(width: 30 + captionWidth + commandWidth, height: 12 + commandHeight)
        }

        init() {
            super.init(frame: .zero)
            setAccessibilityIdentifier("TeXeed.AI.PracticeUnlockSurface")
            label.setAccessibilityIdentifier("TeXeed.AI.PracticeUnlockStatus")
            command.setAccessibilityIdentifier("TeXeed.AI.PracticeUnlockAction")
            command.toolTip = "保留已提交的答案，重新填写本轮题目"
            command.attributedLabel = { [weak command] color in
                AIBranchNavigationTypography.label(command?.title ?? "", size: 18, ink: color)
            }
            addSubview(label)
            addSubview(command)
            apply(palette)
        }

        required init?(coder: NSCoder) { nil }

        func display(_ message: String, action: String, palette: Palette) {
            self.message = message
            command.title = action
            command.toolTip = action == "取消" ? nil : "保留已提交的答案，重新填写本轮题目"
            apply(palette)
        }

        func apply(_ palette: Palette) {
            guard message != paintedText || command.title != paintedTitle || palette.dark != paintedTheme else { return }
            paintedText = message
            paintedTitle = command.title
            paintedTheme = palette.dark
            self.palette = palette
            label.attributedStringValue = AIBranchNavigationTypography.label(message, size: 18, ink: palette.muted)
            captionWidth = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(label.attributedStringValue), nil, nil, nil))
            commandWidth = 16 + AIBranchNavigationTypography.advance(command.title, size: 18)
            command.apply(palette)
            needsLayout = true
            needsDisplay = true
        }

        override func layout() {
            super.layout()
            label.frame = NSRect(x: 8, y: 9, width: captionWidth, height: commandHeight - 6)
            command.frame = NSRect(x: 19 + captionWidth, y: 6, width: commandWidth, height: commandHeight)
        }

        override func draw(_ dirtyRect: NSRect) {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            palette.panel.setFill()
            outline.fill()
            palette.practiceGuide.setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    private final class Command: AIBranchNavigationButton {
        var onPointerDown: (() -> Void)?
        var logicalFocus = false { didSet { if logicalFocus != oldValue { needsDisplay = true } } }
        override var acceptsFirstResponder: Bool { isEnabled }
        override var handlesKeyboardActivation: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if isEnabled { onPointerDown?() }
            super.mouseDown(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if logicalFocus {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3)
                NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.75).setStroke()
                ring.lineWidth = 1
                ring.stroke()
            }
        }
    }
}

@MainActor final class AIPracticeReadOnlyTextView: NSTextView {
    var onReadOnlyActivation: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if !isEditable { onReadOnlyActivation?() }
    }
}
