import AppKit
import CoreText

/// The stopped reply and its retry command share a single footer. The owner
/// can retain focus when the command collapses.
@MainActor final class AIRetryReplyFooter: NSView {
    static let identifier = "TeXeed.AI.StoppedReplyFooter"
    let turn: String
    private let row = AIRetryFooterRow()
    private let stampView = AIRetryStamp()
    private let retry = AIRetryReplyButton("↻  重试", fire: {})
    private let rule = NSView()
    private var stamp = ""
    private var width: CGFloat = -1
    private var commandFrame = NSRect.zero
    private var rowHeight = AILiveReplyStatus.lineHeight
    private var palette = Palette(dark: true)
    var toggleFold: (() -> Void)?
    var traverse: ((Bool) -> Bool)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(turn: String, activate: @escaping (AIRetryReplyFooter) -> Void) {
        self.turn = turn
        super.init(frame: .zero)
        setAccessibilityIdentifier(Self.identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        row.setAccessibilityIdentifier("TeXeed.AI.StoppedReplyRow")
        retry.setAccessibilityIdentifier("TeXeed.AI.RetryTurn")
        retry.setAccessibilityLabel("重试本轮")
        retry.toolTip = nil
        retry.fire = { [weak self] in if let self { activate(self) } }
        retry.traverse = { [weak self] backward in
            guard let self else { return false }
            if backward { return window?.makeFirstResponder(self) == true }
            return traverse?(false) == true
        }
        stampView.setAccessibilityElement(true)
        stampView.setAccessibilityRole(.staticText)
        stampView.setAccessibilityIdentifier("TeXeed.AI.StoppedReplyStamp")
        rule.setAccessibilityIdentifier("TeXeed.AI.StoppedReplyRule")
        rule.wantsLayer = true
        addSubview(row)
        row.addSubview(stampView)
        row.addSubview(retry)
        addSubview(rule)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func fit(stamp: String, showRetry: Bool, width: CGFloat, palette: Palette) -> CGFloat {
        if stamp != self.stamp || self.width != width || self.palette.dark != palette.dark || showRetry == retry.isHidden {
            self.stamp = stamp
            self.width = width
            self.palette = palette
            setAccessibilityLabel(stamp)
            retry.isHidden = !showRetry
            retry.apply(palette)
            stampView.setAccessibilityValue(stamp)
            let target = AIReadingTypography.timestampText(stamp, color: palette.muted)
            let typesetter = CTTypesetterCreateWithAttributedString(target)
            var lines: [CTLine] = []
            var cursor = 0
            while cursor < target.length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, cursor, Double(max(1, width))))
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: cursor, length: count)))
                cursor += count
            }
            let stampWidth = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
            let buttonWidth = retry.commandWidth
            let gap: CGFloat = 12
            let buttonHeight: CGFloat = 16.9
            let row = AILiveReplyStatus.lineHeight
            commandFrame = lines.count <= 1 && stampWidth + gap + buttonWidth <= width
                ? NSRect(x: stampWidth + gap, y: (row - buttonHeight) / 2, width: buttonWidth, height: buttonHeight)
                : NSRect(x: gap, y: CGFloat(max(1, lines.count)) * row, width: buttonWidth, height: buttonHeight)
            let stampHeight = CGFloat(max(1, lines.count)) * row
            rowHeight = max(stampHeight, showRetry ? commandFrame.maxY : 0)
            self.row.frame = NSRect(x: 0, y: 0, width: width, height: rowHeight)
            stampView.frame = NSRect(x: 0, y: 0, width: min(width, stampWidth), height: stampHeight)
            stampView.display(lines)
            retry.frame = commandFrame
            rule.frame = NSRect(x: 0, y: rowHeight + 16, width: width, height: 1)
            rule.layer?.backgroundColor = NSColor(srgbRed: palette.dark ? 68 / 255 : 140 / 255,
                green: palette.dark ? 58 / 255 : 149 / 255, blue: palette.dark ? 54 / 255 : 159 / 255, alpha: 1).cgColor
        }
        return rowHeight + 17
    }

    func refit(width: CGFloat, palette: Palette) -> CGFloat {
        fit(stamp: stamp, showRetry: !retry.isHidden, width: width, palette: palette)
    }

    func focusRetry() -> Bool {
        !retry.isHidden && window?.makeFirstResponder(retry) == true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags
        if event.keyCode == 48, modifiers.intersection([.command, .option, .control]).isEmpty {
            let backward = modifiers.contains(.shift)
            if (!backward && focusRetry()) || traverse?(backward) == true { return }
        }
        if modifiers.intersection([.command, .option, .shift, .control]).isEmpty,
           [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { toggleFold?() }
        } else {
            super.keyDown(with: event)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return !retry.isHidden && commandFrame.contains(local) ? row.hitTest(local) : nil
    }
}

@MainActor private final class AIRetryFooterRow: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class AIRetryStamp: NSView {
    private var lines: [CTLine] = []
    override var isFlipped: Bool { true }

    func display(_ lines: [CTLine]) {
        self.lines = lines
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.clip(to: bounds)
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, line) in lines.enumerated() {
            cg.textPosition = CGPoint(x: 0, y: AILiveReplyStatus.baseline + CGFloat(index) * AILiveReplyStatus.lineHeight)
            CTLineDraw(line, cg)
        }
        cg.restoreGState()
    }
}

@MainActor private final class AIRetryReplyButton: AIComposerItemButton {
    private var palette = Palette(dark: true)
    private var hover = false
    private var line: CTLine?
    private var tracking: NSTrackingArea?
    var traverse: ((Bool) -> Bool)?
    var commandWidth: CGFloat { (line.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 41) + 8 }

    func apply(_ palette: Palette) {
        self.palette = palette
        line = CTLineCreateWithAttributedString(AIConversationIntroText.label(title, size: 13, color: palette.chatHeading))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags
        if event.keyCode == 48, modifiers.intersection([.command, .option, .control]).isEmpty,
           traverse?(modifiers.contains(.shift)) == true { return }
        // WPF activates on each Enter key-down while the retry command is still available.
        if [36, 76].contains(event.keyCode),
           modifiers.intersection([.command, .option, .control, .shift]).isEmpty {
            if isEnabled && !isHiddenOrHasHiddenAncestor { fire?() }
            return
        }
        // ActionButton releases Space on key-up and cancels it on focus loss.
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        if isHighlighted {
            cg.setAlpha(0.7)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if hover {
            palette.composerChoiceHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        cg.clip(to: bounds)
        cg.textMatrix = isFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        let rise: CGFloat = 13.326
        cg.textPosition = CGPoint(x: 4, y: isFlipped ? rise : bounds.height - rise)
        CTLineDraw(line, cg)
        if isHighlighted { cg.endTransparencyLayer() }
        cg.restoreGState()
    }
}
