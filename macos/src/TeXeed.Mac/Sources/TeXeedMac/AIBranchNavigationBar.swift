import AppKit
import CoreText

@MainActor enum AIBranchNavigationTypography {
    private static let localDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("TeXeed/Fonts/WindowsUI", isDirectory: true)

    private static func descriptors(_ file: URL?) -> [NSFontDescriptor] {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return [] }
        return CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [NSFontDescriptor] ?? []
    }

    private static let segoe: NSFontDescriptor? = {
        if let transferred = descriptors(localDirectory?.appendingPathComponent("segoeui.ttf")).first { return transferred }
        if let installed = NSFont(name: "SegoeUI", size: 13) { return installed.fontDescriptor }
        // Read the installed Windows App's UI face directly, without registering or redistributing it.
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.rdc.macos")
        return descriptors(app.flatMap(Bundle.init(url:))?.url(forResource: "segoeui", withExtension: "ttf")).first
    }()
    private static let yaHeiFaces = descriptors(localDirectory?.appendingPathComponent("msyh.ttc"))
    private static let yaHei = yaHeiFaces.first { descriptor in
        (descriptor.object(forKey: .family) as? String) == "Microsoft YaHei UI" ||
        (descriptor.object(forKey: .name) as? String) == "MicrosoftYaHeiUI"
    }

    private static let yaHeiLight = descriptors(localDirectory?.appendingPathComponent("msyhl.ttc")).first {
        ($0.object(forKey: .name) as? String) == "MicrosoftYaHeiUILight"
    }
    private static let uiSymbol = descriptors(localDirectory?.appendingPathComponent("seguisym.ttf")).first

    static func microsoftYaHei(size: CGFloat, ui: Bool) -> NSFont {
        let name = ui ? "MicrosoftYaHeiUI" : "MicrosoftYaHei"
        let face = yaHeiFaces.first { ($0.object(forKey: .name) as? String) == name }
        return face.map { CTFontCreateWithFontDescriptor($0 as CTFontDescriptor, size, nil) as NSFont }
            ?? NSFont(name: name, size: size) ?? withChineseFallback(.systemFont(ofSize: size))
    }

    static func symbolFont(size: CGFloat) -> NSFont? {
        uiSymbol.map { CTFontCreateWithFontDescriptor($0 as CTFontDescriptor, size, nil) as NSFont }
            ?? NSFont(name: "SegoeUISymbol", size: size)
    }

    static func withChineseFallback(_ font: NSFont, light: Bool = false) -> NSFont {
        guard let descriptor = light ? yaHeiLight ?? yaHei : yaHei else { return font }
        return NSFont(descriptor: font.fontDescriptor.addingAttributes([.cascadeList: [descriptor]]), size: font.pointSize) ?? font
    }

    static func label(_ text: String, size: CGFloat, ink: NSColor, emojiRole: AIReadingEmoji.Role? = nil) -> NSAttributedString {
        let latin = segoe.flatMap { NSFont(descriptor: $0, size: size) } ?? .systemFont(ofSize: size)
        let attributes: [NSAttributedString.Key: Any] = [.font: latin, .foregroundColor: ink]
        let label: NSMutableAttributedString
        if let emojiRole {
            label = NSMutableAttributedString(attributedString: AIReadingEmoji.style(text, attributes: attributes, role: emojiRole))
        } else {
            label = NSMutableAttributedString(string: text, attributes: attributes)
        }
        if let han = yaHei.flatMap({ NSFont(descriptor: $0, size: size) }) {
            var offset = 0
            for character in text {
                let length = String(character).utf16.count
                if let code = character.unicodeScalars.first?.value,
                   (0x3400...0x9FFF).contains(code) ||
                   (emojiRole == .itemLabel && ((0x3000...0x303F).contains(code) || (0xFF01...0xFF60).contains(code))) {
                    label.addAttribute(.font, value: han, range: NSRange(location: offset, length: length))
                }
                offset += length
            }
        }
        return label
    }

    static func advance(_ title: String, size: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(label(title, size: size, ink: .black)), nil, nil, nil))
    }

    static func imagePreviewLabel(_ text: String, ink: NSColor) -> NSAttributedString {
        guard let face = yaHei.flatMap({ NSFont(descriptor: $0, size: 12) }) else { return label(text, size: 12, ink: ink) }
        return NSAttributedString(string: text, attributes: [.font: face, .foregroundColor: ink])
    }
}

@MainActor class AIBranchNavigationButton: ActionButton {
    private var tracking: NSTrackingArea?
    private var hovering = false
    private(set) var palette = Palette(dark: true)
    func titleColor(_ palette: Palette) -> NSColor { drawsBorder ? palette.ink : palette.chatInk }
    var drawsBorder = true
    var textLeadingInset: CGFloat?
    var horizontalInkOffset: CGFloat = 0.333
    var attributedLabel: ((NSColor) -> NSAttributedString)?
    var textBaselineFromTop: CGFloat?

    func apply(_ palette: Palette) {
        self.palette = palette
        needsDisplay = true
    }

    override var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        hovering = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled,
              NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).contains(convert(point, from: superview))
        else { return nil }
        return super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity: CGFloat = !isEnabled ? 0.4 : isHighlighted ? 0.7 : 1
        let inset: CGFloat = drawsBorder ? 0.5 : 0
        let box = bounds.insetBy(dx: inset, dy: inset)
        let outline = NSBezierPath(roundedRect: box, xRadius: 4 - inset, yRadius: 4 - inset)
        if hovering && isEnabled {
            palette.composerChoiceHover.withAlphaComponent(opacity).setFill()
            outline.fill()
        }
        if drawsBorder {
            palette.line.withAlphaComponent(opacity).setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
        let foreground = titleColor(palette).withAlphaComponent(opacity)
        let label = attributedLabel?(foreground) ?? AIBranchNavigationTypography.label(title, size: 13, ink: foreground)
        guard let drawing = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(label)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        drawing.saveGState()
        drawing.clip(to: bounds.insetBy(dx: 1, dy: 1))
        if let baseline = textBaselineFromTop {
            drawing.translateBy(x: textLeadingInset ?? bounds.midX, y: isFlipped ? bounds.minY + baseline : bounds.maxY - baseline)
        } else {
            drawing.translateBy(x: bounds.midX + horizontalInkOffset, y: bounds.midY + (isFlipped ? 0.88 : -0.88))
        }
        if isFlipped { drawing.scaleBy(x: 1, y: -1) }
        drawing.textMatrix = .identity
        if textBaselineFromTop != nil {
            let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
            drawing.textPosition = CGPoint(x: textLeadingInset == nil ? -advance / 2 : 0, y: 0)
        } else { drawing.textPosition = CGPoint(x: -ink.midX, y: -ink.midY) }
        CTLineDraw(line, drawing)
        drawing.restoreGState()
    }
}

@MainActor class AIConversationNavigationButton: AIBranchNavigationButton, AIItemsFocusable {
    var keyboardFocus = false { didSet { needsDisplay = true } }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocus = false
        return true
    }

    override func mouseDown(with event: NSEvent) {
        keyboardFocus = false
        super.mouseDown(with:event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if keyboardFocus, let context = NSGraphicsContext.current?.cgContext {
            drawKeyboardFocus(in:context, color:palette.chatInk)
        }
    }

    override var handlesKeyboardActivation: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var isEnabled: Bool {
        didSet { if !isEnabled { cancelSpacePress() } }
    }

    override func titleColor(_ palette: Palette) -> NSColor { palette.chatInk }
}

@MainActor final class AIBranchNavigationBar: NSView {
    static let controlHeight: CGFloat = 25.29
    static let height: CGFloat = 35.29

    private let dock = NSView()
    private let bookmarks: NSButton?
    private let map, upstream, downstream: AIBranchNavigationButton
    override var isFlipped: Bool { true }

    init(map: AIBranchNavigationButton, upstream: AIBranchNavigationButton, downstream: AIBranchNavigationButton, bookmarks: NSButton? = nil) {
        self.bookmarks = bookmarks
        self.map = map
        self.upstream = upstream
        self.downstream = downstream
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AIBranchToolbar")
        dock.setAccessibilityIdentifier("TeXeed.AI.BranchNavigationDock")
        addSubview(dock)
        if let bookmarks { dock.addSubview(bookmarks) }
        for (button, id) in [(map, "Relations"), (upstream, "Upstream"), (downstream, "Downstream")] {
            button.focusRingType = .none
            button.textLeadingInset = 9
            button.textBaselineFromTop = 18.027
            button.setAccessibilityIdentifier("TeXeed.AI.Branch" + id)
            dock.addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        dock.frame = NSRect(x: 20, y: 7, width: max(0, bounds.width - 34), height: Self.controlHeight)
        // Reserve the right command first, then fit the left commands in document order.
        func button(_ x: CGFloat, _ width: CGFloat) -> NSRect {
            NSRect(x: x, y: 0, width: max(0, width), height: Self.controlHeight)
        }
        let end = max(0, dock.bounds.width - 3)
        bookmarks?.frame = button(max(0, end - 28), min(28, end))
        let right = bookmarks.map { $0.frame.minX - 4 } ?? end
        map.frame = button(max(0, right - 70), min(70, right - 3))
        upstream.frame = button(3, min(79.6967, map.frame.minX - 12))
        let start = upstream.frame.maxX + 9
        downstream.frame = button(start, min(79.6967, map.frame.minX - 3 - start))
    }
}
