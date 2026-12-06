import AppKit
import CoreText

/// A document-owned surface that never takes key status from the reference's window.
@MainActor final class AIEquationPreview {
    private weak var owner: NSWindow?
    private weak var reader: AIReadingTextView?
    private var panel: PreviewPanel?
    private var surface: Surface?
    private var anchorRange = NSRange()
    private var anchor = NSRect.zero
    private var monitor: Any?
    private var observedClips: [NSClipView] = []
    private(set) var link: String?
    var contentView: NSView? { surface }

    func matches(_ key: String, in reader: AIReadingTextView) -> Bool { link == key && self.reader === reader }

    func show(_ key: String, in reader: AIReadingTextView, at character: Int, maximumReadingWidth: CGFloat,
              palette: Palette, formula: NSTextAttachment?, source: String?, caption: String?) {
        guard !matches(key, in: reader), let owner = reader.window, let storage = reader.textStorage,
              storage.length > character, character >= 0 else { return }
        var range = NSRange()
        guard storage.attribute(.link, at: character, effectiveRange: &range) as? String == key else { return }
        let first = NSRange(location: range.location, length: 1)
        let anchor = reader.firstRect(forCharacterRange: first, actualRange: nil)
        guard !anchor.isEmpty else { return }
        close()
        self.owner = owner
        self.reader = reader
        self.anchorRange = first
        self.anchor = anchor
        link = key
        let content = Surface(palette: palette, graphic: formula?.image, source: source, caption: caption)
        surface = content
        guard owner.isVisible else { _ = fit(content, width: maximumReadingWidth); return }
        let panel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.alphaValue = owner.alphaValue
        panel.hasShadow = false
        panel.isOpaque = true
        panel.backgroundColor = palette.editor
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        panel.isMovable = false
        self.panel = panel
        place(maximumReadingWidth)
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(dismiss), name: name, object: owner)
        }
        var node: NSView? = reader
        while let view = node {
            if let clip = view as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                observedClips.append(clip)
                center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            }
            node = view.superview
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return filter(event)
        }
    }

    func update(_ image: NSImage?, for key: String, from reader: AIReadingTextView, maximumReadingWidth: CGFloat) {
        guard matches(key, in: reader), let image, let surface, surface.setGraphic(image) else { return }
        place(maximumReadingWidth)
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        observedClips.removeAll(keepingCapacity: true)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let panel {
            owner?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
        surface = nil
        link = nil
        owner = nil
        reader = nil
    }

    @objc private func dismiss(_ notification: Notification) { close() }

    @objc private func scrolled(_ notification: Notification) {
        guard let reader, let storage = reader.textStorage, anchorRange.location < storage.length else { close(); return }
        let next = reader.firstRect(forCharacterRange: anchorRange, actualRange: nil)
        if next.isEmpty || hypot(next.minX - anchor.minX, next.maxY - anchor.maxY) > 1 { close() }
    }

    private func filter(_ event: NSEvent) -> NSEvent? {
        if event.type == .keyDown {
            if event.window === owner, event.keyCode == 53 {
                close()
                return nil
            }
        } else if event.window !== panel {
            let sameLink = event.window === owner && reader?.equationReference(at: event.locationInWindow)?.key == link
            if !sameLink { close() }
        }
        return event
    }

    private func place(_ maximumReadingWidth: CGFloat) {
        guard let owner, let surface else { return }
        let size = fit(surface, width: maximumReadingWidth)
        guard let panel else { return }
        let anchorPoint = NSPoint(x: anchor.minX, y: anchor.midY)
        let monitor = NSScreen.screens.first { $0.frame.contains(anchorPoint) } ?? owner.screen ?? NSScreen.main
        let workArea = monitor?.frame ?? owner.frame
        let scale = owner.backingScaleFactor
        let width = (size.width * scale).rounded() / scale, height = (size.height * scale).rounded() / scale
        var y = anchor.minY - 3 - height
        if y < workArea.minY, anchor.maxY - 3 + height <= workArea.maxY { y = anchor.maxY - 3 }
        let x = min(max(anchor.minX, workArea.minX), max(workArea.minX, workArea.maxX - width))
        y = min(max(y, workArea.minY), max(workArea.minY, workArea.maxY - height))
        panel.setFrame(NSRect(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale,
                              width: width, height: height), display: true)
        surface.layoutSubtreeIfNeeded()
    }

    @discardableResult private func fit(_ surface: Surface, width: CGFloat) -> NSSize {
        guard let owner else { return .zero }
        let size = surface.fit(maxWidth: max(100, min(owner.frame.width - 16, width)),
                               maxHeight: max(80, owner.frame.height * 0.65))
        surface.setFrameSize(size)
        return size
    }

    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class FormulaImage: NSImageView {
        override var isFlipped: Bool { true }
    }

    private final class FormulaScroll: NSScrollView {
        static let horizontalRail: CGFloat = 12
        static let verticalRail: CGFloat = 14
        // The owned WPF preview takes track/thumb input, not the transcript wheel.
        override func scrollWheel(with event: NSEvent) {}
        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            guard clipView === contentView else { return }
            (horizontalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
            (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
        }
        override func tile() {
            super.tile()
            let h = hasHorizontalScroller ? Self.horizontalRail : 0
            let v = hasVerticalScroller ? Self.verticalRail : 0
            let width = max(1, bounds.width - v), height = max(1, bounds.height - h)
            contentView.frame = NSRect(x: 0, y: isFlipped ? 0 : h, width: width, height: height)
            if h > 0 { horizontalScroller?.frame = NSRect(x: 0, y: isFlipped ? height : 0, width: width, height: h) }
            if v > 0 { verticalScroller?.frame = NSRect(x: width, y: isFlipped ? 0 : h, width: v, height: height) }
        }
    }

    private final class EquationCaption: NSTextField {
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let font, let context = NSGraphicsContext.current?.cgContext else { return }
            let text = NSAttributedString(string: stringValue, attributes: [
                .font: font, .foregroundColor: textColor ?? .labelColor
            ])
            // WPF's 13-point Times New Roman line centers as a box. Its measured
            // baseline is 4.385 points below the center, regardless of formula height.
            context.saveGState()
            context.translateBy(x: 0, y: bounds.midY + 4.385)
            context.scaleBy(x: 1, y: -1)
            let line = CTLineCreateWithAttributedString(text)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: max(0, bounds.width - CTLineGetTypographicBounds(line, nil, nil, nil)), y: 0)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    private final class Surface: NSView {
        private let outline: NSColor
        private let paper: NSColor
        private let dark: Bool
        private let caption: NSTextField?
        private let missing: NSTextField?
        private let formula: NSImageView?
        private let scroll: FormulaScroll?
        override var isFlipped: Bool { true }

        init(palette: Palette, graphic: NSImage?, source: String?, caption number: String?) {
            outline = palette.practiceGuide
            paper = palette.editor
            dark = palette.dark
            if source != nil {
                let image = FormulaImage(frame: .zero)
                image.imageScaling = .scaleNone
                image.imageAlignment = .alignTopLeft
                image.image = graphic
                image.setAccessibilityLabel(source)
                let scroller = FormulaScroll(frame: .zero)
                scroller.drawsBackground = false
                scroller.borderType = .noBorder
                scroller.scrollerStyle = .legacy
                scroller.horizontalScrollElasticity = .none
                scroller.verticalScrollElasticity = .none
                scroller.documentView = image
                let title = EquationCaption(labelWithString: "(" + (number ?? "") + ")")
                title.font = AIReadingTypography.displayEquationNumber
                title.textColor = palette.practiceMuted
                title.alignment = .right
                title.setAccessibilityIdentifier("TeXeed.AIEquationPreview.Number")
                caption = title
                formula = image
                scroll = scroller
                missing = nil
            } else {
                let label = NSTextField(wrappingLabelWithString: "未找到引用的公式")
                label.font = NSFont(name: "HiraginoSansGB-W3", size: AIReadingTypography.bodySize) ?? AIReadingTypography.body
                label.textColor = palette.practiceInk
                label.lineBreakMode = .byCharWrapping
                caption = nil
                formula = nil
                scroll = nil
                missing = label
            }
            super.init(frame: .zero)
            setAccessibilityIdentifier("TeXeed.AIEquationPreview")
            if let caption, let scroll { addSubview(caption); addSubview(scroll) }
            if let missing { addSubview(missing) }
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            paper.setFill()
            NSBezierPath.fill(bounds)
            outline.setFill()
            NSBezierPath.fill(NSRect(x: 0, y: 0, width: bounds.width, height: 1))
            NSBezierPath.fill(NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
            NSBezierPath.fill(NSRect(x: 0, y: 1, width: 1, height: bounds.height - 2))
            NSBezierPath.fill(NSRect(x: bounds.width - 1, y: 1, width: 1, height: bounds.height - 2))
        }

        func setGraphic(_ image: NSImage) -> Bool {
            guard let formula, formula.image !== image else { return false }
            formula.image = image
            return true
        }

        func fit(maxWidth: CGFloat, maxHeight: CGFloat) -> NSSize {
            if let missing {
                let width = min(maxWidth - 26, 144)
                let height = 23.4 * max(1, ceil(144 / width))
                missing.frame = NSRect(x: 13, y: 9, width: width, height: height)
                return NSSize(width: width + 26, height: height + 18)
            }
            guard let formula, let scroll, let caption else { return .zero }
            let graphic = formula.image?.size ?? NSSize(width: 1, height: 1)
            let numberWidth = (caption.stringValue as NSString).size(withAttributes: [.font: AIReadingTypography.displayEquationNumber]).width
            let availableWidth = max(1, maxWidth - 26 - 12 - numberWidth)
            let availableHeight = maxHeight - 18
            var horizontal = graphic.width > availableWidth
            let vertical = graphic.height + (horizontal ? FormulaScroll.horizontalRail : 0) > availableHeight
            if vertical { horizontal = graphic.width + FormulaScroll.verticalRail > availableWidth }
            let width = min(availableWidth, graphic.width + (vertical ? FormulaScroll.verticalRail : 0))
            let height = min(availableHeight, max(caption.intrinsicContentSize.height,
                                                 graphic.height + (horizontal ? FormulaScroll.horizontalRail : 0)))
            if horizontal, scroll.horizontalScroller == nil {
                let rail = AIReadingScrollbar(axis: .horizontal, owner: scroll)
                rail.applyTheme(dark: dark)
                scroll.horizontalScroller = rail
                scroll.horizontalScroller?.controlSize = .small
            }
            if vertical, scroll.verticalScroller == nil {
                let rail = AIReadingScrollbar(axis: .vertical, owner: scroll)
                rail.applyTheme(dark: dark)
                scroll.verticalScroller = rail
                scroll.verticalScroller?.controlSize = .small
            }
            scroll.hasHorizontalScroller = horizontal
            scroll.hasVerticalScroller = vertical
            scroll.frame = NSRect(x: 13, y: 9, width: width, height: height)
            formula.frame = NSRect(origin: .zero, size: graphic)
            scroll.tile()
            caption.frame = NSRect(x: 13 + width + 12, y: 9, width: numberWidth, height: height)
            return NSSize(width: 26 + 12 + width + numberWidth, height: 18 + height)
        }
    }
}
