import AppKit
import CoreText

@MainActor final class AIImagePreview: NSObject, NSWindowDelegate {
    private let window: PreviewWindow
    private let scroll = PictureScrollView()
    private let canvas = ImageCanvas()
    private let picture = NSImageView()
    private let scaleText = PreviewScaleLabel(labelWithString: "")
    private let nativeSize: NSSize
    private let palette: Palette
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
        palette = Palette(dark: dark)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let available = owner.screen?.visibleFrame.size ?? NSSize(width: 1000, height: 720)
        let windowSize = NSSize(width: min(1000, available.width), height: min(720, available.height))
        window = PreviewWindow(contentRect: NSRect(origin: .zero, size: windowSize), styleMask: style, backing: .buffered, defer: false)
        super.init()

        window.isReleasedWhenClosed = false
        window.title = alternative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "图片预览" : alternative
        window.minSize = NSSize(width: 360, height: 280)
        window.appearance = owner.appearance
        window.collectionBehavior.formUnion([.fullScreenAuxiliary, .fullScreenNone])
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for role in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(role)?.isHidden = true
        }
        window.delegate = self
        window.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }

        picture.image = image
        picture.imageScaling = .scaleAxesIndependently
        picture.setAccessibilityLabel(window.title)
        canvas.addSubview(picture)
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.applyTheme(dark: dark)
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)

        let minus = button("−", palette: palette) { [weak self] in self?.zoomOut() }
        let plus = button("+", palette: palette) { [weak self] in self?.zoomIn() }
        let fit = button("适应", palette: palette) { [weak self] in self?.fitImage() }
        let original = button("100%", palette: palette) { [weak self] in self?.actualSize() }
        let close = button("关闭", palette: palette) { [weak self] in self?.dismiss() }
        close.keyEquivalent = "\u{1b}"
        scaleText.alignment = .center
        scaleText.font = .systemFont(ofSize: 12)
        scaleText.textColor = palette.ink

        let toolbar = PreviewToolbar([minus, scaleText, plus, fit, original, close])
        let container = PreviewClient(toolbar: toolbar, scroll: scroll)
        container.wantsLayer = true
        container.layer?.backgroundColor = palette.editor.cgColor
        let frame = AIToolWindowFrame(client: container, title: window.title, fractionalClientHeight: true,
                                     captionStyle: .imagePreview)
        window.contentView = frame
        window.enableCaptionMenu(maximized: false, captionHeight: AIToolWindowFrame.captionHeight,
                                 maximizedFrame: { $0.visibleFrame.insetBy(dx: -AIToolWindowFrame.rim, dy: -AIToolWindowFrame.rim) }) {
            [weak frame] maximized in frame?.setMaximized(maximized)
        }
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
        command.attributedLabel = { AIBranchNavigationTypography.imagePreviewLabel(title, ink: $0) }
        command.textBaselineFromTop = PreviewToolbar.buttonBaseline
        return command
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        if event.keyCode == 48, event.modifierFlags.intersection([.control, .option, .command]).isEmpty {
            let focused = window.firstResponder as? PreviewButton
            let target = event.modifierFlags.contains(.shift) ? focused?.previousKeyView : focused?.nextKeyView
            return window.makeFirstResponder(target ?? window.initialFirstResponder)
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
        let percentage = Double(scale).formatted(.percent.precision(.fractionLength(0)))
        if scaleText.stringValue != percentage {
            scaleText.attributedStringValue = AIBranchNavigationTypography.imagePreviewLabel(percentage, ink: palette.ink)
        }
        let scaled = NSSize(width: nativeSize.width * scale, height: nativeSize.height * scale)
        scroll.adjustRails(image: scaled)
        let viewport = scroll.contentView.frame.size
        let document = NSSize(width: max(viewport.width, scaled.width), height: max(viewport.height, scaled.height))
        canvas.setFrameSize(document)
        picture.frame = NSRect(x: (document.width - scaled.width) / 2, y: (document.height - scaled.height) / 2,
                               width: scaled.width, height: scaled.height)
    }

    private final class PreviewClient: NSView {
        let toolbar: PreviewToolbar
        let scroll: NSScrollView

        init(toolbar: PreviewToolbar, scroll: NSScrollView) {
            self.toolbar = toolbar
            self.scroll = scroll
            super.init(frame: .zero)
            addSubview(toolbar)
            addSubview(scroll)
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            let toolbarMargin: CGFloat = 12
            let scrollMargin: CGFloat = 16
            let toolbarSize = toolbar.frame.size
            toolbar.setFrameOrigin(NSPoint(x: (bounds.width - toolbarSize.width) / 2, y: toolbarMargin))
            let top = 2 * toolbarMargin + toolbarSize.height + scrollMargin
            scroll.frame = NSRect(x: scrollMargin, y: top, width: max(1, bounds.width - 2 * scrollMargin),
                                  height: max(1, bounds.height - top - scrollMargin))
        }
    }

    private final class PreviewToolbar: NSView {
        // The WPF text line centers in the content box. Padding and border
        // take another five points both above and below the button label.
        static let lineHeight: CGFloat = 15.24
        static let labelBaseline: CGFloat = 12.19
        static let buttonBaseline: CGFloat = 5 + labelBaseline

        init(_ items: [NSView]) {
            super.init(frame: .zero)
            setAccessibilityIdentifier("TeXeed.AI.ImagePreview.Toolbar")
            let height = Self.lineHeight + 10
            var x: CGFloat = 0
            for item in items {
                addSubview(item)
                if let button = item as? NSButton {
                    let label = AIBranchNavigationTypography.imagePreviewLabel(button.title, ink: .black)
                    let textWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(label), nil, nil, nil)
                    let width = 2 * (10 + 1) + textWidth
                    item.frame = NSRect(x: x + 3, y: 0, width: width, height: height)
                    x += width + 6
                } else {
                    item.frame = NSRect(x: x, y: 5, width: 50, height: Self.lineHeight)
                    x += 50
                }
            }
            setFrameSize(NSSize(width: x, height: height))
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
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

    private final class PreviewWindow: TeXeedWindow {
        // The custom title bar owns the visible close control.
        override func performClose(_ sender: Any?) {
            if delegate?.windowShouldClose?(self) != false { close() }
        }
    }

    private final class PreviewScaleLabel: NSTextField {
        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let line = CTLineCreateWithAttributedString(attributedStringValue)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.saveGState()
            let baseline = PreviewToolbar.labelBaseline
            context.translateBy(x: bounds.midX - width / 2, y: isFlipped ? baseline : bounds.height - baseline)
            if isFlipped { context.scaleBy(x: 1, y: -1) }
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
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
