import AppKit

@MainActor
final class WorkspaceTabStrip: NSScrollView {
    private static let arrowWidth: CGFloat = 28
    private static let dragEdgeWidth: CGFloat = 30
    private static let dragStep: CGFloat = 24
    private var leftArrow: ActionButton?
    private var rightArrow: ActionButton?
    private var palette = Palette(dark: true)
    private weak var revealTarget: NSView?
    weak var items: NSStackView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        horizontalScrollElasticity = .none
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        updateArrows()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView { updateArrows() }
    }

    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        guard horizontalLimit > 0.5, delta != 0 else { super.scrollWheel(with: event); return }
        let distance = event.hasPreciseScrollingDeltas ? delta : delta * 120
        scroll(by: -distance)
    }

    func applyPalette(_ palette: Palette) {
        self.palette = palette
        paint(self, palette.sidebar)
        if let leftArrow { style(leftArrow) }
        if let rightArrow { style(rightArrow) }
    }

    func revealAfterLayout(_ view: NSView) {
        let queued = revealTarget != nil
        revealTarget = view
        guard !queued else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.contentView?.layoutSubtreeIfNeeded()
            guard let target = revealTarget else { return }
            revealTarget = nil
            reveal(target)
        }
    }

    func insertionIndex(at windowPoint: CGPoint) -> Int? {
        guard let items, bounds.contains(convert(windowPoint, from: nil)) else { return nil }
        let point = items.convert(windowPoint, from: nil)
        return items.arrangedSubviews.firstIndex { point.x < $0.frame.midX } ?? items.arrangedSubviews.count
    }

    func edgeStep(at windowPoint: CGPoint) -> CGFloat? {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return nil }
        let x = contentView.bounds.minX
        if point.x - bounds.minX < Self.dragEdgeWidth, x > 0.5 { return -Self.dragStep }
        if bounds.maxX - point.x < Self.dragEdgeWidth, horizontalLimit - x > 0.5 { return Self.dragStep }
        return nil
    }

    func scroll(by distance: CGFloat) {
        let old = contentView.bounds.origin
        let x = min(max(old.x + distance, 0), horizontalLimit)
        guard x != old.x else { return }
        contentView.scroll(to: CGPoint(x: x, y: old.y))
        reflectScrolledClipView(contentView)
    }

    private var horizontalLimit: CGFloat {
        max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
    }

    private func reveal(_ view: NSView) {
        guard view.isDescendant(of: contentView) else { return }
        let rect = view.convert(view.bounds, to: contentView)
        let visible = contentView.bounds
        let left = visible.minX > 0.5 ? Self.arrowWidth + 4 : 0
        let right = horizontalLimit - visible.minX > 0.5 ? Self.arrowWidth + 4 : 0
        if rect.minX < visible.minX + left {
            scroll(by: rect.minX - visible.minX - left)
        } else if rect.maxX > visible.maxX - right {
            scroll(by: min(rect.maxX - visible.maxX + right, rect.minX - visible.minX - left))
        }
    }

    private func updateArrows() {
        let x = contentView.bounds.minX
        let room = bounds.width > Self.arrowWidth * 2
        let left = room && x > 0.5
        let right = room && horizontalLimit - x > 0.5
        if left, leftArrow == nil {
            let button = makeArrow(left: true)
            leftArrow = button
            addSubview(button, positioned: .above, relativeTo: contentView)
        }
        if right, rightArrow == nil {
            let button = makeArrow(left: false)
            rightArrow = button
            addSubview(button, positioned: .above, relativeTo: contentView)
        }
        let size = NSSize(width: Self.arrowWidth, height: max(0, bounds.height - 8))
        if let leftArrow {
            leftArrow.frame = CGRect(origin: CGPoint(x: bounds.minX, y: bounds.minY + 4), size: size)
            leftArrow.isHidden = !left
        }
        if let rightArrow {
            rightArrow.frame = CGRect(origin: CGPoint(x: bounds.maxX - size.width, y: bounds.minY + 4), size: size)
            rightArrow.isHidden = !right
        }
    }

    private func makeArrow(left: Bool) -> ActionButton {
        let label = left ? "向左浏览标签" : "向右浏览标签"
        let button = ActionButton(label, symbol: left ? "chevron.left.2" : "chevron.right.2") { [weak self] in
            guard let self else { return }
            scroll(by: max(80, bounds.width * 0.65) * (left ? -1 : 1))
        }
        button.setAccessibilityIdentifier(left ? "TeXeed.TabScroll.Left" : "TeXeed.TabScroll.Right")
        button.toolTip = left ? "还有左侧标签 · 向左浏览" : "还有右侧标签 · 向右浏览"
        style(button)
        return button
    }

    private func style(_ button: ActionButton) {
        paint(button, palette.sidebar)
        button.layer?.cornerRadius = 8
        button.contentTintColor = palette.ink
    }
}

@MainActor
final class WorkspaceTabChip: NSStackView, TeXeedWorkspaceTabContext {
    var workspaceTabKey: String?
    var closeTab: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !event.modifierFlags.contains(.control), let window,
              let tab = arrangedSubviews.first as? PDFDockTab, tab.isEnabled,
              !arrangedSubviews.contains(where: { !$0.isHidden && $0.frame.contains(point) }) else {
            super.mouseDown(with: event)
            return
        }
        (window as? TeXeedWindow)?.onTabGridPress?(tab.tabKey)
        if tab.window === window { tab.trackPress(event, in: window, selectOnClick: false) }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, let window, let closeTab else {
            super.otherMouseDown(with: event)
            return
        }
        if let workspaceTabKey { (window as? TeXeedWindow)?.onTabGridPress?(workspaceTabKey) }
        window.trackEvents(matching: [.otherMouseDragged, .otherMouseUp], timeout: .greatestFiniteMagnitude,
                           mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            guard next.buttonNumber == 2 else { return }
            guard self.window === window, next.window === window, let content = window.contentView else {
                stop.pointee = true
                return
            }
            let point = content.superview?.convert(next.locationInWindow, from: nil) ?? next.locationInWindow
            let hit = content.hitTest(point)
            let inside = hit === self || hit?.isDescendant(of: self) == true
            if !inside || next.type == .otherMouseUp { stop.pointee = true }
            if inside && next.type == .otherMouseUp { closeTab() }
        }
    }
}
