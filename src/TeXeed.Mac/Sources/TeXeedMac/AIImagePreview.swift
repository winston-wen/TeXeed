import AppKit

@MainActor final class AIImagePreview: NSObject, NSWindowDelegate {
    private let window: PreviewWindow
    private let scroll = PictureScrollView()
    private let canvas = ImageCanvas()
    private let picture = NSImageView()
    private let scaleText = NSTextField(labelWithString: "")
    private let nativeSize: NSSize
    private var fitting = true
    private var scale: CGFloat = 1
    private var updatingLayout = false

    static func present(image: NSImage, alternative: String, from source: NSView, dark: Bool) {
        guard let owner = source.window, owner.attachedSheet == nil, NSApp.modalWindow == nil,
              let size = nativeSize(of: image) else { return }
        let previousFocus = owner.firstResponder
        let preview = AIImagePreview(image: image, alternative: alternative, size: size, owner: owner, dark: dark)
        let screen = owner.screen?.visibleFrame
        let frame = preview.window.frame
        var origin = NSPoint(x: owner.frame.midX - frame.width / 2, y: owner.frame.midY - frame.height / 2)
        if let screen {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - frame.width)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - frame.height)
        }
        preview.window.setFrameOrigin(origin)
        owner.addChildWindow(preview.window, ordered: .above)
        preview.window.makeKeyAndOrderFront(nil)
        preview.window.contentView?.layoutSubtreeIfNeeded()
        preview.updateLayout()
        if let close = preview.window.initialFirstResponder {
            _ = preview.window.makeFirstResponder(close)
        }
        NSApp.runModal(for: preview.window)
        owner.removeChildWindow(preview.window)
        preview.window.orderOut(nil)
        preview.picture.image = nil
        if owner.isVisible {
            owner.makeKeyAndOrderFront(nil)
            if source.window === owner, source.acceptsFirstResponder, owner.makeFirstResponder(source) { return }
            if let previousFocus { owner.makeFirstResponder(previousFocus) }
        }
    }

    private init(image: NSImage, alternative: String, size: NSSize, owner: NSWindow, dark: Bool) {
        nativeSize = size
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let available = owner.screen?.visibleFrame.size ?? NSSize(width: 1000, height: 720)
        let windowSize = NSSize(width: min(1000, available.width), height: min(720, available.height))
        let content = NSWindow.contentRect(forFrameRect: NSRect(origin: .zero, size: windowSize), styleMask: style)
        window = PreviewWindow(contentRect: content, styleMask: style, backing: .buffered, defer: false)
        super.init()

        window.isReleasedWhenClosed = false
        window.title = alternative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "图片预览" : alternative
        window.minSize = NSSize(width: 360, height: 280)
        window.appearance = owner.appearance
        window.delegate = self
        window.handleKey = { [weak self] event in self?.handleKey(event) ?? false }

        picture.image = image
        picture.imageScaling = .scaleAxesIndependently
        picture.setAccessibilityLabel(window.title)
        canvas.addSubview(picture)
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.applyTheme(dark: dark)
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)

        let palette = Palette(dark: dark)
        let minus = button("−", palette: palette) { [weak self] in self?.zoomOut() }
        let plus = button("+", palette: palette) { [weak self] in self?.zoomIn() }
        let fit = button("适应", palette: palette) { [weak self] in self?.fitImage() }
        let original = button("100%", palette: palette) { [weak self] in self?.actualSize() }
        let close = button("关闭", palette: palette) { [weak self] in self?.dismiss() }
        close.keyEquivalent = "\u{1b}"
        scaleText.alignment = .center
        scaleText.font = .systemFont(ofSize: 13)
        scaleText.textColor = palette.ink

        let toolbar = NSStackView(views: [slot(minus), scaleText, slot(plus), slot(fit), slot(original), slot(close)])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 0
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = palette.editor.cgColor
        container.addSubview(toolbar)
        container.addSubview(scroll)
        window.contentView = container
        NSLayoutConstraint.activate([
            scaleText.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            toolbar.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toolbar.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 28),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16)
        ])
        window.autorecalculatesKeyViewLoop = false
        let commands = [minus, plus, fit, original, close]
        for (index, command) in commands.enumerated() { command.nextKeyView = commands[(index + 1) % commands.count] }
        window.initialFirstResponder = close
    }

    private static func nativeSize(of image: NSImage) -> NSSize? {
        let bitmap = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .max { CGFloat($0.pixelsWide) * CGFloat($0.pixelsHigh) < CGFloat($1.pixelsWide) * CGFloat($1.pixelsHigh) }
        let size = bitmap.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        return size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : nil
    }

    private func button(_ title: String, palette: Palette, action: @escaping () -> Void) -> PreviewButton {
        let command = PreviewButton(title, fire: action)
        command.apply(palette)
        command.translatesAutoresizingMaskIntoConstraints = false
        command.widthAnchor.constraint(equalToConstant: 22 + AIBranchNavigationTypography.advance(title, size: 13)).isActive = true
        command.heightAnchor.constraint(equalToConstant: 27.29).isActive = true
        return command
    }

    private func slot(_ button: NSButton) -> NSView {
        let view = NSView()
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            button.topAnchor.constraint(equalTo: view.topAnchor),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        return view
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        switch event.charactersIgnoringModifiers {
        case "+", "=": zoomIn()
        case "-", "−": zoomOut()
        default: return false
        }
        return true
    }

    @objc private func viewportChanged(_ notification: Notification) { updateLayout() }
    @objc private func zoomIn() { setScale(scale * 1.25) }
    @objc private func zoomOut() { setScale(scale / 1.25) }
    @objc private func fitImage() {
        fitting = true
        updateLayout()
    }
    @objc private func actualSize() { setScale(1) }
    @objc private func dismiss() {
        if NSApp.modalWindow === window { NSApp.stopModal(withCode: .cancel) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }

    private func setScale(_ value: CGFloat) {
        fitting = false
        scale = min(8, max(0.05, value))
        updateLayout()
    }

    private func updateLayout() {
        let available = scroll.bounds.size
        guard !updatingLayout, available.width > 0, available.height > 0 else { return }
        updatingLayout = true
        defer { updatingLayout = false }

        if fitting {
            scale = min(1, max(1, available.width - 2) / nativeSize.width,
                        max(1, available.height - 2) / nativeSize.height)
        }
        scaleText.stringValue = Double(scale).formatted(.percent.precision(.fractionLength(0)))
        let scaled = NSSize(width: nativeSize.width * scale, height: nativeSize.height * scale)
        scroll.adjustRails(image: scaled)
        let viewport = scroll.contentView.bounds.size
        let document = NSSize(width: max(viewport.width, scaled.width), height: max(viewport.height, scaled.height))
        canvas.setFrameSize(document)
        picture.frame = NSRect(x: (document.width - scaled.width) / 2, y: (document.height - scaled.height) / 2,
                               width: scaled.width, height: scaled.height)
    }

    private final class PictureScrollView: NSScrollView {
        private lazy var xRail = AIReadingScrollbar(axis: .horizontal, owner: self)
        private lazy var yRail = AIReadingScrollbar(axis: .vertical, owner: self)
        private var dark = true

        func applyTheme(dark: Bool) { self.dark = dark }

        func adjustRails(image: NSSize) {
            var horizontal = image.width > bounds.width
            var vertical = image.height > bounds.height
            horizontal = horizontal || vertical && image.width > bounds.width - AIReadingScrollbar.verticalWidth
            vertical = vertical || horizontal && image.height > bounds.height - AIReadingScrollbar.horizontalHeight
            if horizontal, horizontalScroller !== xRail { horizontalScroller = xRail; xRail.applyTheme(dark: dark) }
            if vertical, verticalScroller !== yRail { verticalScroller = yRail; yRail.applyTheme(dark: dark) }
            if hasHorizontalScroller != horizontal { hasHorizontalScroller = horizontal }
            if hasVerticalScroller != vertical { hasVerticalScroller = vertical }
            tile()
        }

        override func tile() {
            let horizontal = hasHorizontalScroller ? AIReadingScrollbar.horizontalHeight : 0
            let vertical = hasVerticalScroller ? AIReadingScrollbar.verticalWidth : 0
            let width = max(0, bounds.width - vertical), height = max(0, bounds.height - horizontal)
            let y = isFlipped ? 0 : horizontal
            let clip = NSRect(x: 0, y: y, width: width, height: height)
            if contentView.frame != clip { contentView.frame = clip }
            if hasHorizontalScroller {
                horizontalScroller?.frame = NSRect(x: 0, y: isFlipped ? height : 0, width: width, height: horizontal)
            }
            if hasVerticalScroller {
                verticalScroller?.frame = NSRect(x: width, y: y, width: vertical, height: height)
            }
        }

        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            guard clipView === contentView else { return }
            (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
            (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
        }
    }

    private final class PreviewWindow: NSWindow {
        var handleKey: ((NSEvent) -> Bool)?

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, handleKey?(event) == true { return }
            super.sendEvent(event)
        }
    }

    private final class PreviewButton: AIBranchNavigationButton {
        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            if [36, 49, 76].contains(event.keyCode), isEnabled, !event.isARepeat { performClick(nil); return }
            super.keyDown(with: event)
        }
    }

    private final class ImageCanvas: NSView {
        override var isFlipped: Bool { true }
    }
}
