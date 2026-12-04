import AppKit

@MainActor
final class AdditionalPDFDocks: NSView {
    enum Axis: String, Codable { case columns, rows }
    enum Edge { case left, right, top, bottom }

    indirect enum Layout: Codable, Equatable {
        case pane(path: String)
        case split(axis: Axis, ratio: Double, first: Layout, second: Layout)

        var paths: [String] {
            switch self {
            case let .pane(path): return [path]
            case let .split(_, _, first, second): return first.paths + second.paths
            }
        }

        func removing(_ target: String) -> Layout? {
            switch self {
            case let .pane(path): return path == target ? nil : self
            case let .split(axis, ratio, first, second):
                return Self.join(axis, ratio, first.removing(target), second.removing(target))
            }
        }

        func replacing(_ target: String, with replacement: Layout) -> Layout {
            switch self {
            case let .pane(path): return path == target ? replacement : self
            case let .split(axis, ratio, first, second):
                return .split(axis: axis, ratio: ratio,
                              first: first.replacing(target, with: replacement),
                              second: second.replacing(target, with: replacement))
            }
        }

        func settingRatio(_ newRatio: Double, at route: ArraySlice<Bool>) -> Layout {
            guard case let .split(axis, ratio, first, second) = self else { return self }
            guard let secondBranch = route.first else {
                return .split(axis: axis, ratio: newRatio, first: first, second: second)
            }
            return .split(axis: axis, ratio: ratio,
                          first: secondBranch ? first : first.settingRatio(newRatio, at: route.dropFirst()),
                          second: secondBranch ? second.settingRatio(newRatio, at: route.dropFirst()) : second)
        }

        func validated(seen: inout Set<String>) -> Layout? {
            switch self {
            case let .pane(path): return !path.isEmpty && seen.insert(path).inserted ? self : nil
            case let .split(axis, ratio, first, second):
                let checkedFirst = first.validated(seen: &seen)
                let checkedSecond = second.validated(seen: &seen)
                return Self.join(axis, ratio.isFinite ? min(max(ratio, 0.05), 0.95) : 0.5, checkedFirst, checkedSecond)
            }
        }

        private static func join(_ axis: Axis, _ ratio: Double, _ first: Layout?, _ second: Layout?) -> Layout? {
            guard let first, let second else { return first ?? second }
            return .split(axis: axis, ratio: ratio, first: first, second: second)
        }
    }

    static let dragType = NSPasteboard.PasteboardType("TeXeed.Desktop.pdf-tab")

    var onSelect: ((String) -> Void)?
    var onClose: ((String) -> Void)?
    var onDock: ((String) -> Void)?
    var onInverse: ((String, Int, Double, Double) -> Void)?
    var onUserScroll: ((String) -> Void)?
    var onLayoutChange: (() -> Void)?

    private(set) var layoutState: Layout?
    private(set) var selectedPath: String?
    var paths: [String] { layoutState?.paths ?? [] }

    private var panes: [String: AdditionalPDFPane] = [:]
    private var rootView: NSView?
    private var palette = Palette(dark: true)
    private var invert = true
    private var autoCrop = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if !bounds.isEmpty { rootView?.frame = bounds }
    }

    func add(_ path: String, beside anchor: String? = nil, at edge: Edge = .right) {
        guard !path.isEmpty, path != anchor else { return }
        let remaining = layoutState?.removing(path)
        var next = Layout.pane(path: path)
        if let remaining,
           let neighbor = [anchor, selectedPath, remaining.paths.last].compactMap({ $0 }).first(where: { remaining.paths.contains($0) }) {
            let placement = Self.split(.pane(path: neighbor), with: next, at: edge)
            next = remaining.replacing(neighbor, with: placement)
        }
        selectedPath = path
        replaceLayout(next, notify: true)
    }

    func remove(_ path: String) {
        guard paths.contains(path) else { return }
        replaceLayout(layoutState?.removing(path), notify: true)
    }

    func select(_ path: String) {
        guard panes[path] != nil else { return }
        selectedPath = path
        refreshSelection()
    }

    func setPDF(path: String, url: URL?) { preview(for: path)?.display(url) }
    func preview(for path: String) -> PDFPreview? { panes[path]?.preview }

    func applyAppearance(dark: Bool, invert: Bool, autoCrop: Bool) {
        palette = Palette(dark: dark)
        self.invert = invert
        self.autoCrop = autoCrop
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        paint(self, palette.preview)
        for (path, pane) in panes {
            pane.applyAppearance(palette, selected: selectedPath == path)
            pane.preview.applyAppearance(dark: dark, invert: invert, autoCrop: autoCrop)
        }
        if let rootView { updateDividers(in: rootView) }
    }

    func restoreLayout(_ layout: Layout?) {
        var seen = Set<String>()
        replaceLayout(layout?.validated(seen: &seen), notify: false)
    }

    private static func split(_ existing: Layout, with added: Layout, at edge: Edge) -> Layout {
        switch edge {
        case .left: return .split(axis: .columns, ratio: 0.5, first: added, second: existing)
        case .right: return .split(axis: .columns, ratio: 0.5, first: existing, second: added)
        case .top: return .split(axis: .rows, ratio: 0.5, first: added, second: existing)
        case .bottom: return .split(axis: .rows, ratio: 0.5, first: existing, second: added)
        }
    }

    private func replaceLayout(_ layout: Layout?, notify: Bool) {
        guard layout != layoutState else { refreshSelection(); return }
        let nextPaths = layout?.paths ?? []
        let keep = Set(nextPaths)
        rootView?.removeFromSuperview()
        rootView = nil
        for pane in panes.values { pane.removeFromSuperview() }
        panes = panes.filter { keep.contains($0.key) }
        if selectedPath.map({ keep.contains($0) }) != true { selectedPath = nextPaths.first }
        layoutState = layout
        if let layout {
            let initial = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 420, height: 420) : bounds
            let content = makeView(layout, frame: initial, route: [])
            addSubview(content)
            rootView = content
        }
        if notify { onLayoutChange?() }
    }

    private func makeView(_ layout: Layout, frame: NSRect, route: [Bool]) -> NSView {
        switch layout {
        case let .pane(path):
            let pane = panes[path] ?? createPane(path, frame: frame)
            pane.frame = frame
            pane.applyAppearance(palette, selected: path == selectedPath)
            return pane
        case let .split(axis, ratio, first, second):
            let split = PDFDockSplit(frame: frame, axis: axis, ratio: ratio, line: palette.line)
            let frames = split.paneFrames()
            split.addArrangedSubview(makeView(first, frame: frames.0, route: route + [false]))
            split.addArrangedSubview(makeView(second, frame: frames.1, route: route + [true]))
            split.reflow()
            split.onMove = { [weak self, weak split] ratio in
                guard let self, let split, split.isDescendant(of: self), let layoutState else { return }
                self.layoutState = layoutState.settingRatio(ratio, at: route[...])
                onLayoutChange?()
            }
            return split
        }
    }

    private func createPane(_ path: String, frame: NSRect) -> AdditionalPDFPane {
        let pane = AdditionalPDFPane(path: path, frame: frame)
        pane.onSelect = { [weak self] in
            self?.select(path)
            self?.onSelect?(path)
        }
        pane.onClose = { [weak self] in
            self?.onClose?(path)
            self?.remove(path)
        }
        pane.onDock = { [weak self] draggedPath, edge in
            self?.add(draggedPath, beside: path, at: edge)
            self?.onDock?(draggedPath)
        }
        pane.preview.onInverse = { [weak self] page, x, y in
            self?.select(path)
            self?.onInverse?(path, page, x, y)
        }
        pane.preview.onUserScroll = { [weak self] in self?.onUserScroll?(path) }
        pane.preview.applyAppearance(dark: palette.dark, invert: invert, autoCrop: autoCrop)
        panes[path] = pane
        return pane
    }

    private func refreshSelection() {
        for (path, pane) in panes { pane.applyAppearance(palette, selected: selectedPath == path) }
    }

    private func updateDividers(in view: NSView) {
        if let split = view as? PDFDockSplit {
            split.line = palette.line
            split.needsDisplay = true
            for child in split.arrangedSubviews { updateDividers(in: child) }
        }
    }
}

@MainActor
private final class PDFDockSplit: NSSplitView, NSSplitViewDelegate {
    var onMove: ((Double) -> Void)?
    var line: NSColor
    private var ratio: Double
    private var resizing = false

    override var isFlipped: Bool { true }
    override var dividerThickness: CGFloat { 2 }
    override var dividerColor: NSColor { line }

    init(frame: NSRect, axis: AdditionalPDFDocks.Axis, ratio: Double, line: NSColor) {
        self.ratio = ratio
        self.line = line
        super.init(frame: frame)
        isVertical = axis == .columns
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    private var available: CGFloat { max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness) }
    private var minimum: CGFloat { min(available / 2, isVertical ? 220 : 110) }

    func paneFrames() -> (CGRect, CGRect) {
        let first = min(available - minimum, max(minimum, (available * ratio).rounded()))
        if isVertical {
            return (CGRect(x: 0, y: 0, width: first, height: bounds.height),
                    CGRect(x: first + dividerThickness, y: 0, width: available - first, height: bounds.height))
        }
        return (CGRect(x: 0, y: 0, width: bounds.width, height: first),
                CGRect(x: 0, y: first + dividerThickness, width: bounds.width, height: available - first))
    }

    func reflow() {
        guard arrangedSubviews.count == 2 else { return }
        let frames = paneFrames()
        resizing = true
        arrangedSubviews[0].frame = frames.0
        arrangedSubviews[1].frame = frames.1
        resizing = false
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { reflow() }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !resizing, available > 0, let first = arrangedSubviews.first else { return }
        let expectedFrame = paneFrames().0
        let actualExtent = isVertical ? first.frame.width : first.frame.height
        let expectedExtent = isVertical ? expectedFrame.width : expectedFrame.height
        // A temporary minimum-size clamp during window resize should not overwrite the divider preference.
        guard abs(actualExtent - expectedExtent) > 0.5 else { return }
        let actual = min(max(Double(actualExtent / available), 0.05), 0.95)
        if abs(actual - ratio) >= 0.001 {
            ratio = actual
            onMove?(actual)
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        max(proposed, minimum)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        min(proposed, available - minimum)
    }
}

@MainActor
private final class AdditionalPDFPane: NSView {
    let preview: PDFPreview
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onDock: ((String, AdditionalPDFDocks.Edge) -> Void)?

    private let path: String
    private let header = NSView()
    private let tab: PDFDockTab
    private let dropCue = NSView()
    private lazy var close = ActionButton("关闭预览", symbol: "xmark") { [weak self] in self?.onClose?() }

    override var isFlipped: Bool { true }

    init(path: String, frame: NSRect) {
        self.path = path
        preview = PDFPreview(frame: NSRect(x: 0, y: 36, width: max(220, frame.width), height: max(30, frame.height - 36)))
        tab = PDFDockTab(path: path)
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(preview)
        addSubview(header)
        header.addSubview(tab)
        header.addSubview(close)
        dropCue.isHidden = true
        addSubview(dropCue)
        tab.activate = { [weak self] in self?.onSelect?() }
        registerForDraggedTypes([AdditionalPDFDocks.dragType])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let headerHeight: CGFloat = 36
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        tab.frame = CGRect(x: 7, y: 4, width: max(0, bounds.width - 40), height: 28)
        close.frame = CGRect(x: max(0, bounds.width - 31), y: 5, width: 26, height: 26)
        let size = NSSize(width: max(1, bounds.width), height: max(1, bounds.height - headerHeight))
        let scale = min(1, size.width / 220, size.height / 30)
        preview.frame = CGRect(origin: CGPoint(x: 0, y: headerHeight), size: size)
        // Keep the preview controls reachable in a newly split, compact pane.
        preview.bounds = CGRect(x: 0, y: 0, width: size.width / scale, height: size.height / scale)
    }

    func applyAppearance(_ palette: Palette, selected: Bool) {
        paint(header, palette.sidebar)
        paint(tab, selected ? palette.panel : palette.sidebar)
        tab.layer?.cornerRadius = 5
        tab.setTitleColor(selected ? palette.accent : palette.ink)
        close.contentTintColor = palette.muted
        paint(dropCue, palette.accent.withAlphaComponent(0.2))
        dropCue.layer?.borderColor = palette.accent.cgColor
        dropCue.layer?.borderWidth = 1
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard draggedPath(sender) != nil, let edge = edge(of: sender) else {
            dropCue.isHidden = true
            return []
        }
        let x = bounds.width * 0.28
        let y = bounds.height * 0.28
        switch edge {
        case .left: dropCue.frame = CGRect(x: 0, y: 0, width: x, height: bounds.height)
        case .right: dropCue.frame = CGRect(x: bounds.width - x, y: 0, width: x, height: bounds.height)
        case .top: dropCue.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y)
        case .bottom: dropCue.frame = CGRect(x: 0, y: bounds.height - y, width: bounds.width, height: y)
        }
        dropCue.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropCue.isHidden = true }

    override func draggingEnded(_ sender: any NSDraggingInfo) { dropCue.isHidden = true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropCue.isHidden = true
        guard let source = draggedPath(sender), let edge = edge(of: sender) else { return false }
        onDock?(source, edge)
        return true
    }

    private func draggedPath(_ sender: any NSDraggingInfo) -> String? {
        guard sender.draggingSource != nil, let source = sender.draggingPasteboard.string(forType: AdditionalPDFDocks.dragType),
              !source.isEmpty, source != path else { return nil }
        return source
    }

    private func edge(of sender: any NSDraggingInfo) -> AdditionalPDFDocks.Edge? {
        let point = convert(sender.draggingLocation, from: nil)
        guard bounds.contains(point), bounds.width > 0, bounds.height > 0 else { return nil }
        let x = point.x / bounds.width
        let y = point.y / bounds.height
        let distances: [(AdditionalPDFDocks.Edge, CGFloat)] = [(.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)]
        guard let edge = distances.min(by: { $0.1 < $1.1 }), edge.1 < 0.28 else { return nil }
        return edge.0
    }
}

@MainActor
final class PDFDockTab: NSButton, NSDraggingSource {
    var activate: (() -> Void)?
    private let path: String

    init(path: String) {
        self.path = path
        super.init(frame: .zero)
        title = "预览 · " + URL(fileURLWithPath: path).lastPathComponent
        toolTip = path
        setAccessibilityLabel(title)
        isBordered = false
        alignment = .left
        cell?.lineBreakMode = .byTruncatingMiddle
        target = self
        action = #selector(invoke)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func invoke() { activate?() }

    func setTitleColor(_ color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.firstLineHeadIndent = 8
        style.lineBreakMode = .byTruncatingMiddle
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: color, .font: NSFont.systemFont(ofSize: 13, weight: .medium), .paragraphStyle: style
        ])
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { super.mouseDown(with: event); return }
        let start = event.locationInWindow
        window.trackEvents(matching: [.leftMouseUp, .leftMouseDragged], timeout: .greatestFiniteMagnitude,
                           mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            if next.type == .leftMouseUp {
                stop.pointee = true
                if bounds.contains(convert(next.locationInWindow, from: nil)) { performClick(nil) }
            } else if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) >= 5 {
                stop.pointee = true
                let pasteboard = NSPasteboardItem()
                pasteboard.setString(path, forType: AdditionalPDFDocks.dragType)
                let item = NSDraggingItem(pasteboardWriter: pasteboard)
                let image = NSImage(size: bounds.size)
                if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
                    cacheDisplay(in: bounds, to: bitmap)
                    image.addRepresentation(bitmap)
                }
                item.setDraggingFrame(bounds, contents: image)
                beginDraggingSession(with: [item], event: event, source: self)
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
