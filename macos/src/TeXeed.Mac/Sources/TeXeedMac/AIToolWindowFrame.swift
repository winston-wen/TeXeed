import AppKit

/// Owns the caption and the deliberately inset tool client. AppKit still owns
/// window dragging, resize hit testing, keyboard activation and the system menu.
@MainActor final class AIToolWindowFrame: NSView {
    static let rim: CGFloat = 6.5
    static let captionHeight: CGFloat = 29
    static let verticalInset = captionHeight + rim
    static let horizontalInset = 2 * rim

    enum CaptionStyle { case tool, imagePreview }

    let client: NSView
    private let caption: Caption
    private let roundsClientHeight: Bool

    init(client: NSView, title: String, resizable: Bool = true, darkCaption: Bool = false,
         fractionalClientHeight: Bool = false, captionStyle: CaptionStyle = .tool) {
        self.client = client
        roundsClientHeight = resizable && !fractionalClientHeight
        caption = Caption(title: title, resizable: resizable, dark: darkCaption, style: captionStyle)
        super.init(frame: .zero)
        addSubview(client)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        caption.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.captionHeight)
        let clientHeight = bounds.height - Self.verticalInset
        client.frame = NSRect(x: Self.rim, y: Self.captionHeight, width: max(1, bounds.width - Self.horizontalInset),
                              height: max(1, roundsClientHeight ? floor(clientHeight) : clientHeight))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    func setMaximized(_ maximized: Bool) { caption.setMaximized(maximized) }

    private final class Caption: NSView {
        private let title: NSAttributedString
        private let iconView = NSImageView(frame: NSRect(x: 13, y: 6.5, width: 16, height: 16))
        private let systemMenuButton = IconButton(frame: NSRect(x: 6.5, y: 6.5, width: 17.5, height: 22))
        private let minimize = CaptionButton(.minimize)
        private let zoom = CaptionButton(.maximize)
        private let close = CaptionButton(.close)
        private let paper: NSColor
        private let resizable: Bool
        private let style: CaptionStyle

        init(title: String, resizable: Bool, dark: Bool, style: CaptionStyle) {
            self.resizable = resizable
            self.style = style
            let value: CGFloat = dark ? 32/255 : 243/255
            paper = NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
            let text: CGFloat = dark ? 207/255 : 146/255
            let ink = NSColor(srgbRed: text, green: text, blue: text, alpha: 1)
            self.title = style == .imagePreview ? AIBranchNavigationTypography.imagePreviewLabel(title, ink: ink)
                : AIBranchNavigationTypography.label(title, size: 12, ink: ink)
            super.init(frame: .zero)
            setAccessibilityIdentifier("TeXeed.AI.ToolCaption")
            iconView.image = Bundle.main.url(forResource: "TeXeed", withExtension: "ico").flatMap(NSImage.init(contentsOf:))
                ?? Bundle.main.url(forResource: "TeXeed", withExtension: "png").flatMap(NSImage.init(contentsOf:))
            iconView.imageScaling = .scaleProportionallyDown
            addSubview(iconView)
            addSubview(systemMenuButton)
            for button in resizable ? [minimize, zoom, close] : [close] {
                button.normalInk = ink
                button.centersGlyph = style == .imagePreview
                addSubview(button)
            }
            minimize.fire = { [weak self] in self?.window?.miniaturize(nil) }
            zoom.fire = { [weak self] in self?.window?.zoom(nil) }
            close.fire = { [weak self] in self?.window?.performClose(nil) }
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            // Native WPF non-client hit rectangles, trailing from GetWindowRect (including its rim).
            if style == .imagePreview {
                minimize.frame = NSRect(x: bounds.width - 146, y: 0.5, width: 47, height: 28.5)
                zoom.frame = NSRect(x: bounds.width - 99, y: 0.5, width: 46, height: 28.5)
                close.frame = NSRect(x: bounds.width - 53, y: 0.5, width: 47, height: 28.5)
            } else {
                minimize.frame = NSRect(x: bounds.width - 112, y: 6.5, width: 34.5, height: 22)
                zoom.frame = NSRect(x: bounds.width - 76.5, y: 6.5, width: 34.5, height: 22)
                close.frame = NSRect(x: bounds.width - 42, y: 6.5, width: 35.5, height: 22)
            }
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            paper.setFill()
            dirtyRect.intersection(bounds).fill()
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let available = NSRect(x: 34, y: 0, width: max(0, (resizable ? minimize : close).frame.minX - 38), height: bounds.height)
            NSBezierPath(rect: available).addClip()
            let size = title.size()
            title.draw(at: NSPoint(x: available.minX, y: (bounds.height - size.height) / 2))
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2, resizable { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }

        func setMaximized(_ maximized: Bool) { zoom.kind = maximized ? .restore : .maximize }
    }

    private final class IconButton: ActionButton {
        private var pendingMenu: Task<Void, Never>?
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isBordered = false
            title = ""
            setAccessibilityIdentifier("TeXeed.AI.ToolCaption.menu")
            setAccessibilityLabel("窗口菜单")
            target = self
            action = #selector(openMenu)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func draw(_ dirtyRect: NSRect) {}

        @objc private func openMenu() {
            guard let host = window as? TeXeedWindow, let parent = superview else { return }
            host.showCaptionMenu(at: NSPoint(x: frame.minX, y: frame.maxY), in: parent)
        }

        override func mouseDown(with event: NSEvent) {
            pendingMenu?.cancel()
            if event.clickCount == 2 {
                window?.performClose(nil)
            } else {
                // Let a second click close the tool window instead of already capturing
                // that click inside the menu opened by the first one.
                pendingMenu = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) }
                    catch { return }
                    guard let self, window?.isKeyWindow == true, window?.isVisible == true else { return }
                    pendingMenu = nil
                    openMenu()
                }
            }
        }
    }

    private final class CaptionButton: ActionButton {
        enum Kind: String { case minimize, maximize, restore, close }
        var kind: Kind { didSet { configure(); needsDisplay = true } }
        var normalInk = NSColor(srgbRed: 146/255, green: 146/255, blue: 146/255, alpha: 1)
        var centersGlyph = false
        private var hovering = false
        private var tracking: NSTrackingArea?

        init(_ kind: Kind) {
            self.kind = kind
            super.init(frame: .zero)
            isBordered = false
            focusRingType = .none
            setButtonType(.momentaryPushIn)
            target = self
            action = #selector(activateButton)
            configure()
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { false }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        @objc private func activateButton() { fire?() }

        func configure() {
            title = switch kind {
            case .minimize: "最小化"
            case .maximize: "最大化"
            case .restore: "还原"
            case .close: "关闭"
            }
            setAccessibilityIdentifier("TeXeed.AI.ToolCaption." + kind.rawValue)
            setAccessibilityLabel(title)
            toolTip = title
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
            tracking = area
            addTrackingArea(area)
        }

        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }

        override func draw(_ dirtyRect: NSRect) {
            if isHighlighted || hovering {
                (kind == .close ? NSColor(srgbRed: 196/255, green: 43/255, blue: 28/255, alpha: 1) :
                    NSColor(srgbRed: 0.87, green: 0.87, blue: 0.87, alpha: 1)).setFill()
                bounds.fill()
            }
            let ink: NSColor = hovering || isHighlighted
                ? (kind == .close ? .white : .black)
                : normalInk
            ink.setStroke()
            let center = centersGlyph ? bounds.midY : min(bounds.midY, 8)
            let x = bounds.midX - 5, y = center - 5
            let path = NSBezierPath()
            path.lineWidth = 1
            switch kind {
            case .minimize:
                path.move(to: NSPoint(x: x, y: center))
                path.line(to: NSPoint(x: x + 10, y: center))
            case .maximize:
                path.appendRect(NSRect(x: x + 0.5, y: y + 0.5, width: 9, height: 9))
            case .restore:
                path.appendRect(NSRect(x: x + 0.5, y: y + 2.5, width: 7, height: 7))
                path.move(to: NSPoint(x: x + 2.5, y: y + 2.5))
                path.line(to: NSPoint(x: x + 2.5, y: y + 0.5))
                path.line(to: NSPoint(x: x + 9.5, y: y + 0.5))
                path.line(to: NSPoint(x: x + 9.5, y: y + 7.5))
                path.line(to: NSPoint(x: x + 7.5, y: y + 7.5))
            case .close:
                path.move(to: NSPoint(x: x + 0.5, y: y + 0.5))
                path.line(to: NSPoint(x: x + 9.5, y: y + 9.5))
                path.move(to: NSPoint(x: x + 9.5, y: y + 0.5))
                path.line(to: NSPoint(x: x + 0.5, y: y + 9.5))
            }
            path.stroke()
        }
    }
}
