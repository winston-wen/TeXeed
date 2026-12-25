import AppKit
import CoreText

@MainActor final class AIPracticeFileButton: NSButton, TeXeedPointerContextMenu {
    enum Selection: String, CaseIterable {
        case upload, file, directory

        var caption: String {
            switch self {
            case .upload: return "上传文件"
            case .file: return "引用文件"
            case .directory: return "引用文件夹"
            }
        }

        var help: String {
            switch self {
            case .upload: return "保存所选文件的内容快照。"
            case .file: return "引用文件路径，按需读取当前内容。"
            case .directory: return "引用文件夹路径，按需读取当前内容。"
            }
        }

        @MainActor func makePanel(projectRoot: String) -> NSOpenPanel {
            let panel = NSOpenPanel()
            switch self {
            case .upload: panel.title = "选择要上传的文件"
            case .file: panel.title = "选择要引用的文件"
            case .directory: panel.title = "选择要引用的文件夹"
            }
            panel.message = panel.title
            panel.allowsMultipleSelection = self != .directory
            panel.canChooseFiles = self != .directory
            panel.canChooseDirectories = self == .directory
            panel.directoryURL = URL(fileURLWithPath: projectRoot, isDirectory: true)
            return panel
        }
    }

    static let margin: CGFloat = 3
    static let height: CGFloat = 29.4
    static let readingBaselineFromTop: CGFloat = height / 2 + 6.75
    private var palette = Palette(dark: true)
    private var caption: CTLine?
    private var captionWidth: CGFloat = 0
    private var tracking: NSTrackingArea?
    private var hover = false
    private var popup: AIPracticeFileMenu?
    var onChoose: ((Selection) -> Void)?
    var onMeasureChanged: (() -> Void)?
    var isPickerMenuOpen: Bool { popup?.isOpen == true }
    var ownsPointerContextMenu: Bool { isEnabled }

    static func presentPicker(_ panel: NSOpenPanel, on window: NSWindow, stillCurrent: @escaping () -> Bool,
                              completion: @escaping (NSApplication.ModalResponse) -> Void) {
        let source = window.firstResponder as? AIPracticeFileButton
        panel.beginSheetModal(for: window) { [weak source, weak window] answer in
            if stillCurrent(), let source, let window, source.window === window, source.isEnabled {
                _ = window.makeFirstResponder(source)
            }
            completion(answer)
        }
    }

    init() {
        super.init(frame: .zero)
        setButtonType(.momentaryPushIn)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(openFromAction)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize { NSSize(width: captionWidth + 18, height: Self.height) }
    override var title: String {
        didSet { if title != oldValue { updateCaption() } }
    }

    func applyTheme(_ value: Palette) {
        guard palette.dark != value.dark else { return }
        palette = value
        updateCaption()
        popup?.applyTheme(value)
    }

    private func updateCaption() {
        let text = AIReadingTypography.chatText(title, attributes: [.font: AIReadingTypography.body, .foregroundColor: palette.practiceInk])
        let line = CTLineCreateWithAttributedString(text)
        caption = line
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if width != captionWidth {
            captionWidth = width
            invalidateIntrinsicContentSize()
            onMeasureChanged?()
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if window != nil, tracking == nil {
            let region = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                        owner: self, userInfo: nil)
            addTrackingArea(region)
            tracking = region
        }
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            dismissPickerMenu(restoreFocus: false)
            if let tracking { removeTrackingArea(tracking); self.tracking = nil }
            hover = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        _ = window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    @objc private func openFromAction() {
        guard let window else { return }
        let event = NSApp.currentEvent
        let pointer = event.flatMap { current -> NSPoint? in
            guard current.window === window, [.leftMouseUp, .leftMouseDown].contains(current.type),
                  bounds.contains(convert(current.locationInWindow, from: nil)) else { return nil }
            return window.convertPoint(toScreen: current.locationInWindow)
        }
        openPickerMenu(at: pointer)
    }

    func presentPointerContextMenu(_ event: NSEvent) {
        guard let window else { return }
        openPickerMenu(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    func preparePointerContextMenu(_ event: NSEvent) {
        _ = window?.makeFirstResponder(self)
    }

    func openPickerMenu(at point: NSPoint? = nil) {
        guard isEnabled, let window else { return }
        if isPickerMenuOpen { dismissPickerMenu(); return }
        let menu = popup ?? AIPracticeFileMenu()
        popup = menu
        let local = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        _ = window.makeFirstResponder(self)
        menu.open(from: self, pointer: point ?? window.convertPoint(toScreen: local), palette: palette)
        needsDisplay = true
    }

    func dismissPickerMenu(restoreFocus: Bool = true) {
        popup?.close(restoreFocus: restoreFocus)
        needsDisplay = true
    }

    func performPickerSelection(_ kind: Selection) {
        guard isEnabled else { dismissPickerMenu(); return }
        dismissPickerMenu()
        onChoose?(kind)
    }

    @discardableResult
    func routePickerKey(_ event: NSEvent) -> Bool { popup?.routeKey(event) == true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let dimmed = !isEnabled || isHighlighted
        if dimmed {
            context.setAlpha(isEnabled ? 0.7 : 0.4)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
        if isEnabled, hover || isPickerMenuOpen {
            palette.composerChoiceHover.setFill()
            outline.fill()
        }
        palette.line.setStroke()
        outline.lineWidth = 1
        outline.stroke()
        if let caption {
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = NSPoint(x: 9, y: Self.readingBaselineFromTop)
            CTLineDraw(caption, context)
        }
        if dimmed { context.endTransparencyLayer() }
        context.restoreGState()
    }
}

@MainActor private final class AIPracticeFileMenu {
    typealias Selection = AIPracticeFileButton.Selection
    private static let rowSize = NSSize(width: 120, height: 25.24)
    private static let inset: CGFloat = 5
    private let panel = Surface()
    private let canvas = Flipped()
    private let body = Body()
    private var rows: [Row] = []
    private weak var anchor: AIPracticeFileButton?
    private weak var owner: NSWindow?
    private var monitor: Any?
    private var notifications: [NSObjectProtocol] = []
    private var focused: Int? { didSet { updateRowFocus() } }
    var isOpen: Bool { anchor != nil }

    init() {
        panel.contentView = canvas
        canvas.addSubview(body)
        for selection in Selection.allCases {
            let row = Row(selection: selection)
            row.fire = { [weak self] in self?.anchor?.performPickerSelection(selection) }
            body.addSubview(row)
            rows.append(row)
        }
        body.setAccessibilityRole(.menu)
        body.setAccessibilityIdentifier("TeXeed.AI.PracticeFileMenuBody")
        body.setAccessibilityElement(true)
        body.setAccessibilityChildren(rows)
    }

    func open(from anchor: AIPracticeFileButton, pointer: NSPoint, palette: Palette) {
        guard let owner = anchor.window else { return }
        self.owner = owner
        self.anchor = anchor
        focused = nil
        applyTheme(palette)
        let size = NSSize(width: Self.rowSize.width + 2 * Self.inset, height: Self.rowSize.height * CGFloat(rows.count) + 2 * Self.inset)
        var rect = NSRect(x: pointer.x, y: pointer.y - size.height, width: size.width, height: size.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            let area = screen.visibleFrame
            rect.origin.x = min(max(area.minX, rect.minX), area.maxX - size.width)
            if rect.minY < area.minY { rect.origin.y = min(area.maxY - size.height, pointer.y) }
        }
        let envelope = rect.integral
        panel.setFrame(envelope, display: false)
        body.frame = NSRect(x: rect.minX - panel.frame.minX, y: panel.frame.maxY - rect.maxY, width: size.width, height: size.height)
        for (index, row) in rows.enumerated() {
            row.resetPointer()
            row.frame = NSRect(x: Self.inset, y: Self.inset + CGFloat(index) * Self.rowSize.height,
                               width: Self.rowSize.width, height: Self.rowSize.height)
        }
        if owner.isVisible {
            owner.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
            observe(owner)
        }
    }

    func applyTheme(_ value: Palette) {
        body.palette = value
        body.needsDisplay = true
        for row in rows { row.applyTheme(value) }
    }
    func close(restoreFocus: Bool) {
        guard let owner else { return }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        notifications.removeAll(keepingCapacity: true)
        if panel.parent === owner { owner.removeChildWindow(panel) }
        panel.orderOut(nil)
        let button = anchor
        anchor = nil
        self.owner = nil
        focused = nil
        if restoreFocus, let button, button.window === owner, button.isEnabled {
            _ = owner.makeFirstResponder(button)
        }
    }

    private func updateRowFocus() {
        for (index, row) in rows.enumerated() { row.keyboardHighlight = index == focused }
    }

    func routeKey(_ event: NSEvent) -> Bool {
        guard let anchor, event.window === owner,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53:
            anchor.dismissPickerMenu()
        case 125, 126:
            let direction = event.keyCode == 125 ? 1 : -1
            let initial = direction == 1 ? -1 : 0
            focused = ((focused ?? initial) + direction + rows.count) % rows.count
            if let focused { NSAccessibility.post(element: rows[focused], notification: .focusedUIElementChanged) }
        case 36, 49, 76:
            if let focused, !event.isARepeat { anchor.performPickerSelection(rows[focused].selection) }
        default: return false
        }
        return true
    }

    private func observe(_ owner: NSWindow) {
        let center = NotificationCenter.default
        for notification in [NSWindow.willCloseNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            notifications.append(center.addObserver(forName: notification, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.anchor?.dismissPickerMenu(restoreFocus: false) }
            })
        }
        notifications.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.anchor?.dismissPickerMenu(restoreFocus: false) }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let anchor else { return event }
            if event.type == .keyDown { return routeKey(event) ? nil : event }
            if event.window === panel { return event }
            if event.window === anchor.window, anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return event }
            anchor.dismissPickerMenu(restoreFocus: false)
            return event
        }
    }

    private final class Surface: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            isReleasedWhenClosed = false
            isMovable = false
            hasShadow = false
            backgroundColor = .clear
            animationBehavior = .none
            setAccessibilityIdentifier("TeXeed.AI.PracticeFileMenu")
        }
        override var canBecomeMain: Bool { false }
        override var canBecomeKey: Bool { false }
        override func constrainFrameRect(_ proposed: NSRect, to screen: NSScreen?) -> NSRect { proposed }
    }

    private class Flipped: NSView {
        override var isFlipped: Bool { true }
    }

    private final class Body: Flipped {
        var palette = Palette(dark: true)
        override func draw(_ dirtyRect: NSRect) {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
            palette.editor.setFill()
            outline.fill()
            palette.practiceGuide.setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    private final class Row: ActionButton {
        let selection: Selection
        private var palette = Palette(dark: true)
        private var label: CTLine?
        private var hovered = false
        private var pointerTracking: NSTrackingArea?
        var keyboardHighlight = false { didSet { if oldValue != keyboardHighlight { needsDisplay = true } } }
        override var isFlipped: Bool { true }

        init(selection: Selection) {
            self.selection = selection
            super.init(frame: .zero)
            title = selection.caption
            toolTip = selection.help
            isBordered = false
            setAccessibilityRole(.menuItem)
            setAccessibilityLabel(title)
            target = self
            action = #selector(activate)
        }
        required init?(coder: NSCoder) { nil }
        @objc private func activate() { fire?() }

        override func updateTrackingAreas() {
            if pointerTracking == nil {
                let region = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
                addTrackingArea(region)
                pointerTracking = region
            }
            super.updateTrackingAreas()
        }
        override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

        func applyTheme(_ value: Palette) {
            if label != nil, palette.dark == value.dark { return }
            palette = value
            label = CTLineCreateWithAttributedString(AIBranchNavigationTypography.label(title, size: 13, ink: palette.practiceInk))
            needsDisplay = true
        }
        func resetPointer() { hovered = false; needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            if hovered || keyboardHighlight || isHighlighted {
                palette.composerChoiceHover.setFill()
                bounds.fill()
            }
            guard let label, let context = NSGraphicsContext.current?.cgContext else { return }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(label, &ascent, &descent, nil)
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = NSPoint(x: 28, y: bounds.midY + (ascent - descent) / 2)
            CTLineDraw(label, context)
            context.restoreGState()
        }
    }
}
