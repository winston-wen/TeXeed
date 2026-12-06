import AppKit

@MainActor
final class AdditionalPDFDocks: NSView {
    enum Axis: String, Codable { case columns, rows }
    enum Edge: Equatable { case left, right, top, bottom }

    enum Destination: Equatable {
        case edge(Edge)
        case base(group: WorkspaceTabGroup, index: Int?, split: Bool)
        case dock(id: String, index: Int?)
    }

    struct Group: Codable, Equatable {
        let id: String
        var tabs: [String]
        var active: String

        mutating func close(_ paths: Set<String>) {
            let position = tabs.firstIndex(of: active) ?? 0
            tabs.removeAll { paths.contains($0) }
            if paths.contains(active) { active = tabs.isEmpty ? "" : tabs[min(position, tabs.count - 1)] }
        }

        mutating func insert(_ path: String, at position: Int?) {
            let previous = tabs.firstIndex(of: path)
            if let previous { tabs.remove(at: previous) }
            let proposed = position ?? tabs.count
            let insertion = previous.map { $0 < proposed && position != nil ? proposed - 1 : proposed } ?? proposed
            tabs.insert(path, at: min(max(insertion, 0), tabs.count))
            active = path
        }
    }

    indirect enum Layout: Codable, Equatable {
        case workspace
        case pane(path: String)
        case group(Group)
        case split(axis: Axis, ratio: Double, first: Layout, second: Layout)

        var paths: [String] {
            switch self {
            case .workspace: return []
            case let .pane(path): return [path]
            case let .group(group): return group.tabs
            case let .split(_, _, first, second): return first.paths + second.paths
            }
        }

        var hasWorkspace: Bool {
            switch self {
            case .workspace: return true
            case let .split(_, _, first, second): return first.hasWorkspace || second.hasWorkspace
            default: return false
            }
        }

        var outerRatio: Double? {
            guard case let .split(_, ratio, _, _) = self else { return nil }
            return ratio
        }

        var groups: [Group] {
            switch self {
            case let .group(group): return [group]
            case let .split(_, _, first, second): return first.groups + second.groups
            default: return []
            }
        }

        func sharesGeometry(with other: Layout) -> Bool {
            switch (self, other) {
            case (.workspace, .workspace): return true
            case let (.group(a), .group(b)): return a.id == b.id
            case let (.split(axis, ratio, first, second), .split(otherAxis, otherRatio, otherFirst, otherSecond)):
                return axis == otherAxis && ratio == otherRatio
                    && first.sharesGeometry(with: otherFirst) && second.sharesGeometry(with: otherSecond)
            default: return false
            }
        }

        func group(containing path: String) -> Group? {
            switch self {
            case let .group(group): return group.tabs.contains(path) ? group : nil
            case let .split(_, _, first, second): return first.group(containing: path) ?? second.group(containing: path)
            default: return nil
            }
        }

        func group(id: String) -> Group? {
            switch self {
            case let .group(group): return group.id == id ? group : nil
            case let .split(_, _, first, second): return first.group(id: id) ?? second.group(id: id)
            default: return nil
            }
        }

        func removing(_ target: String) -> Layout? {
            closing([target])
        }

        func closing(_ targets: Set<String>) -> Layout? {
            switch self {
            case .workspace: return self
            case let .pane(path): return targets.contains(path) ? nil : self
            case var .group(group):
                group.close(targets)
                return group.tabs.isEmpty ? nil : .group(group)
            case let .split(axis, ratio, first, second):
                return Self.join(axis, ratio, first.closing(targets), second.closing(targets))
            }
        }

        func renaming(_ previous: String, to next: String) -> Layout {
            switch self {
            case .workspace: return self
            case let .pane(path): return .pane(path: path == previous ? next : path)
            case var .group(group):
                if let index = group.tabs.firstIndex(of: previous) { group.tabs[index] = next }
                if group.active == previous { group.active = next }
                return .group(group)
            case let .split(axis, ratio, first, second):
                return .split(axis: axis, ratio: ratio, first: first.renaming(previous, to: next), second: second.renaming(previous, to: next))
            }
        }

        func updating(_ updated: Group) -> Layout {
            switch self {
            case let .group(current): return current.id == updated.id ? .group(updated) : self
            case let .split(axis, ratio, first, second):
                return .split(axis: axis, ratio: ratio, first: first.updating(updated), second: second.updating(updated))
            default: return self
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
            var hasWorkspace = false
            var groups = Set<String>()
            return validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
        }

        private func validated(seen: inout Set<String>, hasWorkspace: inout Bool, groups: inout Set<String>) -> Layout? {
            switch self {
            case .workspace:
                guard !hasWorkspace else { return nil }
                hasWorkspace = true
                return self
            case let .pane(path):
                let migrated = Layout.group(Group(id: path, tabs: [path], active: path))
                return migrated.validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
            case var .group(group):
                group.tabs = group.tabs.filter { !$0.isEmpty && seen.insert($0).inserted }
                guard let first = group.tabs.first else { return nil }
                if !group.tabs.contains(group.active) { group.active = first }
                if !groups.insert(group.id).inserted {
                    group = Group(id: UUID().uuidString, tabs: group.tabs, active: group.active)
                    groups.insert(group.id)
                }
                return .group(group)
            case let .split(axis, ratio, first, second):
                let checkedFirst = first.validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
                let checkedSecond = second.validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
                return Self.join(axis, ratio.isFinite ? min(max(ratio, 0.1), 0.9) : 0.5, checkedFirst, checkedSecond)
            }
        }

        private static func join(_ axis: Axis, _ ratio: Double, _ first: Layout?, _ second: Layout?) -> Layout? {
            guard let first, let second else { return first ?? second }
            return .split(axis: axis, ratio: ratio, first: first, second: second)
        }
    }

    static let dragType = NSPasteboard.PasteboardType("TeXeed.Desktop.workspace-tab")

    var onSelect: ((String) -> Void)?
    var onClose: (([String]) -> Void)?
    var onInverse: ((String, Int, Double, Double) -> Void)?
    var onUserScroll: ((String) -> Void)?
    var onLayoutChange: (() -> Void)?
    var onDrop: ((String, Destination) -> Bool)?
    var onBaseReorder: ((String, WorkspaceTabGroup, Int) -> Bool)?
    var onBaseReorderFinished: ((WorkspaceTabGroup) -> Void)?
    var canDrag: ((String) -> Bool)?
    var baseTarget: ((CGPoint) -> (group: WorkspaceTabGroup, index: Int?, frame: CGRect)?)?
    var baseOwner: ((String) -> WorkspaceTabGroup?)?
    var canSplitBase: (() -> Bool)?

    private(set) var layoutState: Layout?
    private(set) var selectedPath: String?
    var paths: [String] { layoutState?.paths ?? [] }

    private var panes: [String: AdditionalPDFPane] = [:]
    private var previews: [String: PDFPreview] = [:]
    private var base: NSView?
    private var baseHasTabs = false
    private var rootView: NSView?
    private let cue = DockDropCue()
    private enum Strip: Equatable {
        case base(WorkspaceTabGroup)
        case dock(String)
    }
    private struct EdgeDrag {
        let path: String
        let header: WorkspaceTabStrip
        let point: CGPoint
    }
    private var reorderedStrip: Strip?
    private var lastStripPoint: CGPoint?
    private var edgeDrag: EdgeDrag?
    private var edgeScrollTimer: Timer?
    private var palette = Palette(dark: true)
    private var invert = true
    private var autoCrop = true
    private var compressWhitespace = true
    private var maximumWidth = 30.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        setAccessibilityIdentifier("TeXeed.PreviewWorkspace")
        registerForDraggedTypes([Self.dragType])
        cue.isHidden = true
        addSubview(cue)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if !bounds.isEmpty { rootView?.frame = bounds }
    }

    func setBaseWorkspace(_ view: NSView) {
        base = view
        replaceLayout(layoutState ?? .workspace)
    }

    func setBaseHasTabs(_ hasTabs: Bool) {
        guard baseHasTabs != hasTabs else { return }
        baseHasTabs = hasTabs
        updateBaseSplit()
    }

    private func updateBaseSplit() {
        guard let base else { return }
        if let split = base.superview as? PDFDockSplit {
            split.setBaseCollapsed(base, collapsed: !baseHasTabs)
        } else {
            base.isHidden = false
        }
    }

    func add(_ path: String, at edge: Edge = .right) {
        guard !path.isEmpty else { return }
        let remaining = layoutState?.removing(path) ?? .workspace
        let added = Layout.group(Group(id: UUID().uuidString, tabs: [path], active: path))
        selectedPath = path
        replaceLayout(Self.split(remaining, with: added, at: edge))
    }

    @discardableResult
    func move(_ path: String, to groupID: String, at position: Int?) -> Bool {
        guard let current = layoutState, var target = current.group(id: groupID) else { return false }
        let sameGroup = target.tabs.contains(path)
        guard !sameGroup || position != nil else { return false }
        target.insert(path, at: position)
        guard let remaining = sameGroup ? current : current.removing(path) else { return false }
        selectedPath = path
        replaceLayout(remaining.updating(target))
        return true
    }

    func remove(_ path: String) {
        close([path])
    }

    func close(_ paths: Set<String>) {
        guard !paths.isDisjoint(with: self.paths) else { return }
        replaceLayout(layoutState?.closing(paths) ?? .workspace)
    }

    func renamePath(_ previous: String, to next: String) {
        guard let layoutState, let group = layoutState.group(containing: previous) else { return }
        if let preview = previews.removeValue(forKey: previous) {
            wirePreview(preview, path: next)
            previews[next] = preview
        }
        if selectedPath == previous { selectedPath = next }
        let renamed = layoutState.renaming(previous, to: next)
        self.layoutState = renamed
        if let changed = renamed.group(id: group.id) { updatePane(changed) }
    }

    func select(_ path: String) {
        guard let layoutState, var group = layoutState.group(containing: path) else { return }
        selectedPath = path
        if group.active != path {
            group.active = path
            self.layoutState = layoutState.updating(group)
        }
        updatePane(group)
    }

    func setPDF(path: String, url: URL?) { preview(for: path)?.display(url) }
    func preview(for path: String) -> PDFPreview? { previews[path] }

    func activePreview(atWindowPoint point: NSPoint) -> (String, PDFPreview)? {
        for (id, pane) in panes where !pane.isHiddenOrHasHiddenAncestor && pane.bounds.contains(pane.convert(point, from: nil)) {
            if let path = layoutState?.group(id: id)?.active, let preview = previews[path],
               preview.bounds.contains(preview.convert(point, from: nil)) {
                return (path, preview)
            }
        }
        return nil
    }

    func applyAppearance(dark: Bool, invert: Bool, autoCrop: Bool, compress: Bool = true, maximumWidth: Double = 30) {
        palette = Palette(dark: dark)
        self.invert = invert
        self.autoCrop = autoCrop
        compressWhitespace = compress
        self.maximumWidth = maximumWidth
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        paint(self, palette.preview)
        paint(cue, palette.accent.withAlphaComponent(0.18))
        cue.layer?.borderColor = palette.accent.cgColor
        cue.layer?.borderWidth = 2
        cue.layer?.cornerRadius = 4
        for pane in panes.values { pane.applyAppearance(palette) }
        for preview in previews.values {
            preview.setMaximumAutomaticWidth(maximumWidth)
            preview.applyAppearance(dark: dark, invert: invert, autoCrop: autoCrop, compress: compressWhitespace)
        }
        if let rootView { updateDividers(in: rootView) }
    }

    func restoreLayout(_ layout: Layout?, legacyEdge: Edge = .right, legacyRatio: Double = 0.5) {
        var seen = Set<String>()
        guard let checked = layout?.validated(seen: &seen) else {
            replaceLayout(.workspace)
            return
        }
        let ratio = legacyRatio.isFinite ? min(max(legacyRatio, 0.1), 0.9) : 0.5
        let restored = checked.hasWorkspace ? checked : Self.split(.workspace, with: checked, at: legacyEdge)
            .settingRatio(ratio, at: [])
        replaceLayout(restored)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let location = sender.draggingLocation
        guard let path = draggedPath(sender), let target = destination(for: path, at: location) else {
            stopEdgeScroll()
            cue.isHidden = true
            return []
        }
        let header = (sender.draggingSource as? PDFDockTab)?.enclosingScrollView as? WorkspaceTabStrip
        var destination = target.destination
        if let header, edgeDrag?.point != location, let step = header.edgeStep(at: location),
           originalStrip(path, destination: destination) != nil {
            header.scroll(by: step)
            if let updated = self.destination(for: path, at: location) { destination = updated.destination }
        }
        trackEdgeScroll(path, in: header, at: location)
        if reorderInOriginalStrip(path, destination: destination, at: location) {
            cue.isHidden = true
            return .move
        }
        lastStripPoint = nil
        cue.frame = target.frame.insetBy(dx: 3, dy: 3)
        cue.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { finishDrag() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { finishDrag() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { finishDrag() }
        guard let path = draggedPath(sender), let target = destination(for: path, at: sender.draggingLocation) else { return false }
        if reorderInOriginalStrip(path, destination: target.destination, at: sender.draggingLocation) { return true }
        return onDrop?(path, target.destination) == true
    }

    private func originalStrip(_ path: String, destination: Destination) -> (Strip, Int)? {
        switch destination {
        case let .base(group, index?, false) where baseOwner?(path) == group:
            return (.base(group), index)
        case let .dock(id, index?) where layoutState?.group(containing: path)?.id == id:
            return (.dock(id), index)
        default:
            return nil
        }
    }

    private func reorderInOriginalStrip(_ path: String, destination: Destination, at point: CGPoint) -> Bool {
        guard let (strip, slot) = originalStrip(path, destination: destination) else { return false }
        guard point != lastStripPoint else { return true }
        lastStripPoint = point
        switch strip {
        case let .base(group):
            if onBaseReorder?(path, group, slot) == true { reorderedStrip = strip }
        case let .dock(id):
            if let layoutState, var group = layoutState.group(id: id),
               let move = WorkspaceTabReorder(key: path, before: slot, tabs: group.tabs),
               panes[id]?.reorderTabs(move) == true {
                move.apply(to: &group.tabs)
                self.layoutState = layoutState.updating(group)
                reorderedStrip = strip
            }
        }
        return true
    }

    private func trackEdgeScroll(_ path: String, in header: WorkspaceTabStrip?, at point: CGPoint) {
        guard let header, header.edgeStep(at: point) != nil else { stopEdgeScroll(); return }
        edgeDrag = EdgeDrag(path: path, header: header, point: point)
        guard edgeScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.scrollDragAtEdge()
            }
        }
        edgeScrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func scrollDragAtEdge() {
        guard let drag = edgeDrag, drag.header.window === window,
              let step = drag.header.edgeStep(at: drag.point) else { stopEdgeScroll(); return }
        drag.header.scroll(by: step)
        guard let slot = drag.header.insertionIndex(at: drag.point) else { return }
        let original: Destination
        if let group = baseOwner?(drag.path) {
            original = .base(group: group, index: slot, split: false)
        } else if let group = layoutState?.group(containing: drag.path) {
            original = .dock(id: group.id, index: slot)
        } else {
            stopEdgeScroll()
            return
        }
        // A fixed window point can cross more tab midpoints as the original strip scrolls.
        lastStripPoint = nil
        _ = reorderInOriginalStrip(drag.path, destination: original, at: drag.point)
    }

    private func stopEdgeScroll() {
        edgeScrollTimer?.invalidate()
        edgeScrollTimer = nil
        edgeDrag = nil
    }

    private func finishDrag() {
        stopEdgeScroll()
        cue.isHidden = true
        lastStripPoint = nil
        guard let strip = reorderedStrip else { return }
        reorderedStrip = nil
        switch strip {
        case let .base(group): onBaseReorderFinished?(group)
        case let .dock(id): panes[id]?.refreshTabMenus()
        }
        onLayoutChange?()
    }

    func destination(for path: String, at location: CGPoint) -> (destination: Destination, frame: CGRect)? {
        let point = convert(location, from: nil)
        guard bounds.contains(point) else { return nil }
        let owner = layoutState?.group(containing: path)?.id
        let baseSource = baseOwner?(path)
        let isPDF = canDrag?(path) == true
        guard owner != nil || baseSource != nil else { return nil }
        let distances: [(Edge, CGFloat)] = [(.left, point.x - bounds.minX), (.right, bounds.maxX - point.x),
                                            (.top, bounds.maxY - point.y), (.bottom, point.y - bounds.minY)]
        let canSplit = canSplitBase?() == true
        if let (edge, distance) = distances.min(by: { $0.1 < $1.1 }), distance < 52 {
            if isPDF && (!paths.isEmpty || !canSplit || edge == .top || edge == .bottom) {
                return (.edge(edge), cueBounds(for: edge))
            }
        }
        if canSplit {
            if point.x - bounds.minX < 52 { return (.base(group: .left, index: nil, split: true), cueBounds(for: .left)) }
            if bounds.maxX - point.x < 52 { return (.base(group: .right, index: nil, split: true), cueBounds(for: .right)) }
        }
        if isPDF {
            for (id, pane) in panes where pane.superview != nil {
                let frame = pane.convert(pane.bounds, to: self)
                guard frame.contains(point) else { continue }
                let position = pane.insertionIndex(at: location)
                if id == owner, position == nil { return nil }
                return (.dock(id: id, index: position), frame)
            }
        }
        if let base = baseTarget?(location), baseSource != base.group || base.index != nil {
            return (.base(group: base.group, index: base.index, split: false), base.frame)
        }
        return nil
    }

    private func cueBounds(for edge: Edge) -> CGRect {
        let width = bounds.width / 2
        let height = bounds.height / 2
        switch edge {
        case .left: return CGRect(x: 0, y: 0, width: width, height: bounds.height)
        case .right: return CGRect(x: width, y: 0, width: width, height: bounds.height)
        case .top: return CGRect(x: 0, y: height, width: bounds.width, height: height)
        case .bottom: return CGRect(x: 0, y: 0, width: bounds.width, height: height)
        }
    }

    private func draggedPath(_ sender: any NSDraggingInfo) -> String? {
        guard let source = sender.draggingSource as? NSView, source.window === window else { return nil }
        return sender.draggingPasteboard.string(forType: Self.dragType)
    }

    private static func split(_ existing: Layout, with added: Layout, at edge: Edge) -> Layout {
        switch edge {
        case .left: return .split(axis: .columns, ratio: 0.5, first: added, second: existing)
        case .right: return .split(axis: .columns, ratio: 0.5, first: existing, second: added)
        case .top: return .split(axis: .rows, ratio: 0.5, first: added, second: existing)
        case .bottom: return .split(axis: .rows, ratio: 0.5, first: existing, second: added)
        }
    }

    private func replaceLayout(_ layout: Layout) {
        guard layout != layoutState || rootView == nil else { return }
        let keepsGeometry = rootView != nil && layoutState?.sharesGeometry(with: layout) == true
        let keep = Set(layout.paths)
        for (path, preview) in previews where !keep.contains(path) { preview.removeFromSuperview() }
        previews = previews.filter { keep.contains($0.key) }
        if selectedPath.map({ keep.contains($0) }) != true { selectedPath = layout.paths.first }
        layoutState = layout
        if keepsGeometry {
            for group in layout.groups { updatePane(group) }
            return
        }
        rootView?.removeFromSuperview()
        base?.removeFromSuperview()
        for pane in panes.values { pane.removeFromSuperview() }
        panes = panes.filter { layout.group(id: $0.key) != nil }
        let initial = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 420, height: 420) : bounds
        let content = makeView(layout, frame: initial, route: [])
        addSubview(content, positioned: .below, relativeTo: cue)
        rootView = content
        updateBaseSplit()
    }

    private func makeView(_ layout: Layout, frame: NSRect, route: [Bool]) -> NSView {
        switch layout {
        case .workspace:
            let view = base ?? NSView()
            view.frame = frame
            return view
        case .pane:
            return NSView(frame: frame)
        case let .group(group):
            let pane = panes[group.id] ?? createPane(group.id, frame: frame)
            pane.frame = frame
            updatePane(group)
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

    private func createPane(_ id: String, frame: NSRect) -> AdditionalPDFPane {
        let pane = AdditionalPDFPane(frame: frame)
        pane.onSelect = { [weak self] path in self?.onSelect?(path) }
        pane.onClose = { [weak self] path in self?.onClose?(path) }
        panes[id] = pane
        return pane
    }

    private func updatePane(_ group: Group) {
        guard let pane = panes[group.id] else { return }
        for path in group.tabs where previews[path] == nil {
            let preview = PDFPreview(frame: .zero)
            wirePreview(preview, path: path)
            preview.setMaximumAutomaticWidth(maximumWidth)
            preview.applyAppearance(dark: palette.dark, invert: invert, autoCrop: autoCrop, compress: compressWhitespace)
            previews[path] = preview
        }
        pane.setTabs(group.tabs, active: group.active, preview: previews[group.active])
        pane.applyAppearance(palette)
    }

    private func wirePreview(_ preview: PDFPreview, path: String) {
        preview.onInverse = { [weak self] page, x, y in self?.onInverse?(path, page, x, y) }
        preview.onUserScroll = { [weak self] in self?.onUserScroll?(path) }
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
private final class DockDropCue: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class PDFDockSplit: NSSplitView, NSSplitViewDelegate {
    var onMove: ((Double) -> Void)?
    var line: NSColor
    private var ratio: Double
    private var resizing = false
    private weak var collapsedBase: NSView?

    override var isFlipped: Bool { true }
    override var dividerThickness: CGFloat { 4 }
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
    private var minimum: CGFloat { available * 0.1 }

    func setBaseCollapsed(_ base: NSView, collapsed: Bool) {
        let next = collapsed ? base : nil
        guard collapsedBase !== next || base.isHidden != collapsed else { return }
        // Keep the preview in the same window while the neighboring base pane is empty.
        resizing = true
        collapsedBase = next
        base.isHidden = collapsed
        resizing = false
        reflow()
        needsDisplay = true
    }

    func paneFrames() -> (CGRect, CGRect) {
        if let collapsedBase {
            return arrangedSubviews.first === collapsedBase ? (.zero, bounds) : (bounds, .zero)
        }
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
        guard !resizing, collapsedBase == nil, available > 0, let first = arrangedSubviews.first else { return }
        let expectedFrame = paneFrames().0
        let actualExtent = isVertical ? first.frame.width : first.frame.height
        let expectedExtent = isVertical ? expectedFrame.width : expectedFrame.height
        // A temporary minimum-size clamp during window resize should not overwrite the divider preference.
        guard abs(actualExtent - expectedExtent) > 0.5 else { return }
        let actual = min(max(Double(actualExtent / available), 0.1), 0.9)
        if abs(actual - ratio) >= 0.001 {
            ratio = actual
            onMove?(actual)
        }
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        collapsedBase != nil
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect,
                   ofDividerAt dividerIndex: Int) -> NSRect {
        collapsedBase == nil ? proposedEffectiveRect : .zero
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
    var onSelect: ((String) -> Void)?
    var onClose: (([String]) -> Void)?

    private let header = WorkspaceTabStrip()
    private let strip = NSStackView()
    private var tabs: [String] = []
    private var active: String?
    private weak var mountedPreview: PDFPreview?
    private var palette = Palette(dark: true)

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityIdentifier("TeXeed.PreviewGroup")
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.spacing = 3
        strip.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
        header.documentView = strip
        header.items = strip
        addSubview(header)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 42)
        strip.frame = CGRect(x: 0, y: 0, width: max(1, strip.fittingSize.width), height: header.contentSize.height)
        if let preview = mountedPreview {
            let size = NSSize(width: max(1, bounds.width), height: max(1, bounds.height - header.frame.height))
            preview.frame = CGRect(origin: CGPoint(x: 0, y: header.frame.maxY), size: size)
            let scale = max(0.01, min(1, size.width / 220, size.height / 30))
            preview.bounds = CGRect(x: 0, y: 0, width: size.width / scale, height: size.height / scale)
        }
    }

    func insertionIndex(at location: CGPoint) -> Int? { header.insertionIndex(at: location) }

    func reorderTabs(_ move: WorkspaceTabReorder) -> Bool {
        let arranged = strip.arrangedSubviews
        guard arranged.indices.contains(move.from), arranged.indices.contains(move.to) else { return false }
        let chip = arranged[move.from]
        strip.removeArrangedSubview(chip)
        strip.insertArrangedSubview(chip, at: move.to)
        move.apply(to: &tabs)
        strip.layoutSubtreeIfNeeded()
        return true
    }

    func setTabs(_ paths: [String], active: String, preview: PDFPreview?) {
        if mountedPreview !== preview {
            if mountedPreview?.superview === self { mountedPreview?.removeFromSuperview() }
            if let preview {
                preview.removeFromSuperview()
                addSubview(preview, positioned: .below, relativeTo: header)
            }
            mountedPreview = preview
        }
        guard paths != tabs || active != self.active else { return }
        let revealActive = active != self.active
        tabs = paths
        self.active = active
        for view in strip.arrangedSubviews { strip.removeArrangedSubview(view); view.removeFromSuperview() }
        for (position, path) in tabs.enumerated() {
            let tab = PDFDockTab(path: path)
            tab.activate = { [weak self] in self?.onSelect?(path) }
            let closeTab: () -> Void = { [weak self] in self?.onClose?([path]) }
            let close = ActionButton("关闭预览", symbol: "xmark", fire: closeTab)
            close.widthAnchor.constraint(equalToConstant: 20).isActive = true
            let chip = WorkspaceTabChip(views: [tab, close])
            chip.workspaceTabKey = path
            chip.closeTab = closeTab
            chip.orientation = .horizontal
            chip.spacing = 1
            chip.alignment = .centerY
            chip.heightAnchor.constraint(equalToConstant: 31).isActive = true
            let menu = closeMenu(position: position)
            chip.menu = menu
            tab.menu = menu
            close.menu = menu
            strip.addArrangedSubview(chip)
            if revealActive, path == active { header.revealAfterLayout(chip) }
        }
        applyAppearance(palette)
        needsLayout = true
    }

    func applyAppearance(_ palette: Palette) {
        self.palette = palette
        header.applyPalette(palette)
        for (index, view) in strip.arrangedSubviews.enumerated() {
            guard let chip = view as? NSStackView, tabs.indices.contains(index),
                  let tab = chip.arrangedSubviews.first as? PDFDockTab else { continue }
            let selected = tabs[index] == active
            paint(chip, selected ? palette.panel : palette.sidebar)
            chip.layer?.cornerRadius = 4
            tab.setTitleColor(selected ? palette.accent : palette.muted)
            (chip.arrangedSubviews.last as? ActionButton)?.contentTintColor = palette.muted
        }
    }

    func refreshTabMenus() {
        for (position, view) in strip.arrangedSubviews.enumerated() {
            guard let chip = view as? NSStackView else { continue }
            let menu = closeMenu(position: position)
            chip.menu = menu
            for button in chip.arrangedSubviews { button.menu = menu }
        }
    }

    private func closeMenu(position: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let scopes: [(String, [String])] = [
            ("全部关闭", tabs),
            ("关闭其他标签", tabs.enumerated().compactMap { $0.offset == position ? nil : $0.element }),
            ("关闭左侧标签", Array(tabs.prefix(position))),
            ("关闭右侧标签", Array(tabs.dropFirst(position + 1))),
        ]
        for (title, paths) in scopes {
            let item = NSMenuItem(title: title, action: #selector(closeTabs(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = !paths.isEmpty
            item.representedObject = paths
            menu.addItem(item)
        }
        return menu
    }

    @objc private func closeTabs(_ item: NSMenuItem) {
        guard let paths = item.representedObject as? [String] else { return }
        onClose?(paths)
    }
}

@MainActor
final class PDFDockTab: NSButton, NSDraggingSource {
    var activate: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    let tabKey: String

    init(path: String, title: String? = nil) {
        tabKey = path
        super.init(frame: .zero)
        self.title = title ?? ("预览 · " + URL(fileURLWithPath: path).lastPathComponent)
        toolTip = path
        setAccessibilityLabel(self.title)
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
        trackPress(event, in: window, selectOnClick: true)
    }

    func trackPress(_ event: NSEvent, in window: NSWindow, selectOnClick: Bool) {
        if event.clickCount == 2, !event.modifierFlags.contains(.control), let onDoubleClick {
            onDoubleClick()
            return
        }
        let start = event.locationInWindow
        window.trackEvents(matching: [.leftMouseUp, .leftMouseDragged], timeout: .greatestFiniteMagnitude,
                           mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            if next.type == .leftMouseUp {
                stop.pointee = true
                if selectOnClick && bounds.contains(convert(next.locationInWindow, from: nil)) { performClick(nil) }
            } else if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) >= 5 {
                stop.pointee = true
                let pasteboard = NSPasteboardItem()
                pasteboard.setString(tabKey, forType: AdditionalPDFDocks.dragType)
                let item = NSDraggingItem(pasteboardWriter: pasteboard)
                let image = NSImage(size: bounds.size)
                if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
                    cacheDisplay(in: bounds, to: bitmap)
                    image.addRepresentation(bitmap)
                }
                item.setDraggingFrame(bounds, contents: image)
                beginDraggingSession(with: [item], event: next, source: self)
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
