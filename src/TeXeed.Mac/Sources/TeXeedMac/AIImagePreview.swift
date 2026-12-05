import AppKit

@MainActor final class AIImagePreview: NSObject, NSWindowDelegate {
    private let window: PreviewWindow
    private let scroll = NSScrollView()
    private let canvas = ImageCanvas()
    private let picture = NSImageView()
    private let scaleText = NSTextField(labelWithString: "")
    private let nativeSize: NSSize
    private var fitting = true
    private var scale: CGFloat = 1
    private var updatingLayout = false

    static func present(image: NSImage, alternative: String, from source: NSView) {
        guard let owner = source.window, owner.attachedSheet == nil, let size = nativeSize(of: image) else { return }
        let previousFocus = owner.firstResponder
        let preview = AIImagePreview(image: image, alternative: alternative, size: size, owner: owner)
        owner.beginSheet(preview.window) { [weak owner, weak source, weak previousFocus] _ in
            preview.window.orderOut(nil)
            preview.picture.image = nil
            guard let owner else { return }
            if let source, source.window === owner, source.acceptsFirstResponder, owner.makeFirstResponder(source) { return }
            if let previousFocus { owner.makeFirstResponder(previousFocus) }
        }
        preview.window.contentView?.layoutSubtreeIfNeeded()
        preview.updateLayout()
    }

    private init(image: NSImage, alternative: String, size: NSSize, owner: NSWindow) {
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
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)

        let minus = button("−", action: #selector(zoomOut))
        let plus = button("+", action: #selector(zoomIn))
        let fit = button("适应", action: #selector(fitImage))
        let original = button("100%", action: #selector(actualSize))
        let close = button("关闭", action: #selector(dismiss))
        close.keyEquivalent = "\u{1b}"
        scaleText.alignment = .center

        let toolbar = NSStackView(views: [minus, scaleText, plus, fit, original, close])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 4
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(toolbar)
        container.addSubview(scroll)
        window.contentView = container
        NSLayoutConstraint.activate([
            scaleText.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            toolbar.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toolbar.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16)
        ])
        window.initialFirstResponder = close
    }

    private static func nativeSize(of image: NSImage) -> NSSize? {
        let bitmap = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .max { CGFloat($0.pixelsWide) * CGFloat($0.pixelsHigh) < CGFloat($1.pixelsWide) * CGFloat($1.pixelsHigh) }
        let size = bitmap.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
        return size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : nil
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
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
        window.sheetParent?.endSheet(window, returnCode: .cancel)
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
        let viewport = scroll.contentView.bounds.size
        guard !updatingLayout, viewport.width > 0, viewport.height > 0 else { return }
        updatingLayout = true
        defer { updatingLayout = false }

        if fitting {
            scale = min(1, max(1, viewport.width - 2) / nativeSize.width,
                        max(1, viewport.height - 2) / nativeSize.height)
        }
        scaleText.stringValue = Double(scale).formatted(.percent.precision(.fractionLength(0)))
        let scaled = NSSize(width: nativeSize.width * scale, height: nativeSize.height * scale)
        let document = NSSize(width: max(viewport.width, scaled.width), height: max(viewport.height, scaled.height))
        canvas.setFrameSize(document)
        picture.frame = NSRect(x: (document.width - scaled.width) / 2, y: (document.height - scaled.height) / 2,
                               width: scaled.width, height: scaled.height)
    }

    private final class PreviewWindow: NSWindow {
        var handleKey: ((NSEvent) -> Bool)?

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, handleKey?(event) == true { return }
            super.sendEvent(event)
        }
    }

    private final class ImageCanvas: NSView {
        override var isFlipped: Bool { true }
    }
}
