import AppKit

// Ordinary splits divide only the tab area. Outer PDF docks wrap this entire view.
@MainActor final class DockWorkspace: NSView {
    var sidebarWidth: CGFloat = 0 { didSet { if sidebarWidth != oldValue { arrange() } } }
    weak var content: NSView?
    var tabArea: CGRect { bounds.divided(atDistance: min(bounds.width, sidebarWidth), from: .minXEdge).remainder }

    func mount(_ view: NSView) {
        content = view
        addSubview(view, positioned: .below, relativeTo: nil)
        arrange()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { arrange() }

    private func arrange() {
        if let content, content.frame != tabArea { content.frame = tabArea }
    }
}

@MainActor
final class AdditionalPDFDocks: NSView {
    enum Axis: String, Codable { case columns, rows }
    enum Edge: Equatable { case left, right, top, bottom }

    enum Destination: Equatable {
        case edge(Edge)
        case corner(WorkspaceTabGroup, top: Bool)
        case local(WorkspaceTabLocation, Edge)
        case base(group: WorkspaceTabGroup, index: Int?, split: Bool)
        case dock(id: String, index: Int?)
    }

    struct Group: Codable, Equatable {
        let id: String
        var tabs: [String]
        var active: String
        // Only the original right column may stay vacant opposite a corner preview.
        var reservesCornerCell: Bool?
        var outerDock: Bool?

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

        var outerChild: Bool? {
            guard case let .split(_, _, first, second) = self else { return nil }
            if case let .group(node) = first, node.outerDock == true { return false }
            if case let .group(node) = second, node.outerDock == true { return true }
            return nil
        }

        var insideEdges: Layout {
            guard let last = outerChild, case let .split(_, _, first, second) = self else { return self }
            return (last ? first : second).insideEdges
        }

        func replacingInsideEdges(with inner: Layout) -> Layout {
            guard let last = outerChild, case let .split(axis, ratio, first, second) = self else { return inner }
            return .split(axis: axis, ratio: ratio,
                          first: last ? first.replacingInsideEdges(with: inner) : first,
                          second: last ? second : second.replacingInsideEdges(with: inner))
        }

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
            case let (.group(a), .group(b)): return a.id == b.id && a.outerDock == b.outerDock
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
                return group.tabs.isEmpty && group.reservesCornerCell != true ? nil : .group(group)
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

        // Free-form splits no longer have a shared pair of grid rows.
        func withoutCornerReservation() -> Layout? {
            switch self {
            case var .group(group):
                group.reservesCornerCell = nil
                group.outerDock = nil
                return group.tabs.isEmpty ? nil : .group(group)
            case let .split(axis, ratio, first, second):
                return Self.join(axis, ratio, first.withoutCornerReservation(), second.withoutCornerReservation())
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
                guard let first = group.tabs.first else {
                    guard group.reservesCornerCell == true, groups.insert(group.id).inserted else { return nil }
                    group.active = ""
                    return .group(group)
                }
                if !group.tabs.contains(group.active) { group.active = first }
                if !groups.insert(group.id).inserted {
                    group = Group(id: UUID().uuidString, tabs: group.tabs, active: group.active)
                    groups.insert(group.id)
                }
                return .group(group)
            case let .split(axis, ratio, first, second):
                let checkedFirst = first.validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
                let checkedSecond = second.validated(seen: &seen, hasWorkspace: &hasWorkspace, groups: &groups)
                return Self.join(axis, ratio > 0 && ratio < 1 ? ratio : 0.5, checkedFirst, checkedSecond)
            }
        }

        private static func join(_ axis: Axis, _ ratio: Double, _ first: Layout?, _ second: Layout?) -> Layout? {
            guard let first, let second else { return first ?? second }
            return .split(axis: axis, ratio: ratio, first: first, second: second)
        }
    }

    static let dragType = NSPasteboard.PasteboardType("TeXeed.Desktop.workspace-tab")

    var onSelect: ((String) -> Void)?
    var configureTabExport: ((NSMenu, String) -> Void)?
    var onClose: (([String]) -> Void)?
    var onInverse: ((String, Int, Double, Double) -> Void)?
    var onUserScroll: ((String) -> Void)?
    var onLayoutChange: (() -> Void)?
    var onRemovedGroups: ((Set<String>) -> Void)?
    var onShowSourcePreview: ((String) -> Void)?
    var onRenameConversation: ((String) -> Void)?
    var onDrop: ((String, Destination) -> Bool)?
    var onBaseReorder: ((String, WorkspaceTabGroup, Int) -> Bool)?
    var onBaseReorderFinished: ((WorkspaceTabGroup) -> Void)?
    var dragModifiers: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    var canDrag: ((String) -> Bool)?
    var baseTarget: ((CGPoint) -> (group: WorkspaceTabGroup, index: Int?, frame: CGRect)?)?
    var baseOwner: ((String) -> WorkspaceTabGroup?)?
    var baseCount: ((WorkspaceTabGroup) -> Int)?
    var canSplitBase: (() -> Bool)?

    private(set) var layoutState: Layout?
    private(set) var selectedPath: String?
    var paths: [String] { layoutState?.paths ?? [] }
    var pdfPaths: [String] { paths.filter(Self.isPDFKey) }

    private var definitions: [String: WorkspaceView.TabDefinition] = [:]

    private var panes: [String: AdditionalPDFPane] = [:]
    private var previews: [String: PDFPreview] = [:]
    private var host: DockWorkspace?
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
    private var dragLabel: DockDropCue?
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

    func setBaseWorkspace(_ view: NSView, host: DockWorkspace) {
        self.host = host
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
        if let host, host.content === base, let split = host.superview as? PDFDockSplit {
            split.setBaseCollapsed(host, collapsed: !baseHasTabs)
            base.isHidden = false
        } else if let split = base.superview as? PDFDockSplit {
            split.setBaseCollapsed(base, collapsed: !baseHasTabs && cornerGrid == nil)
            if cornerGrid != nil { base.isHidden = !baseHasTabs }
        } else {
            base.isHidden = false
        }
    }

    func add(_ path: String, at edge: Edge = .right) {
        guard !path.isEmpty else { return }
        let layout = layoutState ?? .workspace
        let outer = layout.insideEdges == .workspace || cornerGrid != nil
        let remaining = layout.removing(path) ?? .workspace
        let added = Layout.group(Group(id: UUID().uuidString, tabs: [path], active: path, outerDock: outer ? true : nil))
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

    func focusTitle(for key: String, in id: String) {
        panes[id]?.focusTitle(for: key)
    }

    func group(containing view: NSView) -> String? {
        panes.first { view.isDescendant(of: $0.value) }?.key
    }

    static func isPDFKey(_ key: String) -> Bool { key.hasPrefix("/") }

    func setTabDefinitions(_ definitions: [String: WorkspaceView.TabDefinition]) {
        let dockDefinitions = Dictionary(uniqueKeysWithValues: paths.compactMap { key -> (String, WorkspaceView.TabDefinition)? in
            guard var item = definitions[key] else { return nil }
            item.selected = false
            return (key, item)
        })
        guard dockDefinitions != self.definitions else { return }
        self.definitions = dockDefinitions
        for group in layoutState?.groups ?? [] { updatePane(group) }
    }

    func showTab(in id: String, view: NSView?) {
        guard let key = layoutState?.group(id: id)?.active, !Self.isPDFKey(key) else { return }
        panes[id]?.mount(view)
    }

    func activeTab(atWindowPoint point: NSPoint) -> String? {
        for (id, pane) in panes where pane.containsBodyPoint(point) {
            if let key = layoutState?.group(id: id)?.active { return key }
        }
        return nil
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
        paint(cue, palette.accent)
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
        guard let path = draggedPath(sender) else { finishDrag(); return [] }
        if let source = sender.draggingSource as? PDFDockTab {
            showDraggedTitle(source.title, at: convert(location, from: nil))
            let header = source.enclosingScrollView as? WorkspaceTabStrip
            if let header, edgeDrag?.point != location, let step = header.edgeStep(at: location) {
                header.scroll(by: step)
            }
            trackEdgeScroll(path, in: header, at: location)
        }
        return showTarget(path, at: location)
    }

    private func showTarget(_ path: String, at location: CGPoint) -> NSDragOperation {
        guard let target = destination(for: path, at: location) else {
            cue.isHidden = true
            return []
        }
        let inserting: Bool
        switch target.destination {
        case .base(_, .some, false), .dock(_, .some): inserting = true
        default: inserting = false
        }
        cue.frame = inserting ? target.frame : target.frame.insetBy(dx: 3, dy: 3)
        cue.alphaValue = inserting ? 0.95 : 0.23
        cue.isHidden = false
        return .move
    }

    private func showDraggedTitle(_ title: String, at point: CGPoint) {
        let label: DockDropCue
        if let dragLabel { label = dragLabel }
        else {
            label = DockDropCue()
            let text = NSTextField(labelWithString: title)
            text.textColor = palette.ink
            text.lineBreakMode = .byTruncatingTail
            text.sizeToFit()
            text.frame = CGRect(x: 9, y: 4, width: min(220, text.frame.width), height: text.frame.height)
            label.frame.size = CGSize(width: text.frame.width + 18, height: text.frame.height + 8)
            paint(label, palette.sidebar)
            label.layer?.borderColor = palette.line.cgColor
            label.layer?.borderWidth = 1
            label.layer?.cornerRadius = 4
            label.addSubview(text)
            addSubview(label)
            dragLabel = label
        }
        label.setFrameOrigin(CGPoint(x: max(0, min(point.x + 14, bounds.width - label.frame.width)),
                                     y: max(0, min(point.y - 16 - label.frame.height, bounds.height - label.frame.height))))
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { finishDrag() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { finishDrag() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { finishDrag() }
        guard let path = draggedPath(sender), let target = destination(for: path, at: sender.draggingLocation) else { return false }
        if reorderInOriginalStrip(path, destination: target.destination) { return true }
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

    private func reorderInOriginalStrip(_ path: String, destination: Destination) -> Bool {
        guard let (strip, slot) = originalStrip(path, destination: destination) else { return false }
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
        // Scrolling changes the slot under a stationary pointer. Only release commits the move.
        _ = showTarget(drag.path, at: drag.point)
    }

    private func stopEdgeScroll() {
        edgeScrollTimer?.invalidate()
        edgeScrollTimer = nil
        edgeDrag = nil
    }

    private func finishDrag() {
        stopEdgeScroll()
        cue.isHidden = true
        dragLabel?.removeFromSuperview()
        dragLabel = nil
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
        let owner = layoutState?.group(containing: path)?.id
        let baseSource = baseOwner?(path)
        let canDock = canDrag?(path) == true
        guard owner != nil || baseSource != nil else { return nil }
        if canDock, Self.isPDFKey(path), let corner = cornerTarget(path, point: point) { return corner }
        guard bounds.contains(point) else { return nil }
        if Self.isPDFKey(path), dragModifiers().contains(.shift),
           let edge = nearestEdge(point, in: bounds, band: 0.07) {
            return (.edge(edge), half(bounds, at: edge))
        }
        if let grid = cornerGrid {
            if !baseHasTabs, let base, base.convert(base.bounds, to: self).contains(point) {
                return (.base(group: .left, index: nil, split: false), base.convert(base.bounds, to: self))
            }
            if let vacant = grid.right.groups.first(where: { $0.tabs.isEmpty }), let pane = panes[vacant.id] {
                let frame = pane.convert(pane.bounds, to: self)
                if frame.contains(point) { return (.dock(id: vacant.id, index: nil), frame) }
            }
        }
        if let base = baseTarget?(location) {
            if let slot = base.index { return (.base(group: base.group, index: slot, split: false), base.frame) }
            if canDock, let edge = nearestEdge(point, in: body(base.frame), band: 0.24) {
                if baseSource == base.group && baseCount?(base.group) == 1 { return nil }
                let cue = half(base.frame, at: edge)
                if paths.isEmpty, canSplitBase?() == true, edge == .left || edge == .right {
                    return (.base(group: edge == .left ? .left : .right, index: nil, split: true), cue)
                }
                return (.local(.base(base.group), edge), cue)
            }
            return baseSource == base.group ? nil : (.base(group: base.group, index: nil, split: false), base.frame)
        }
        guard canDock else { return nil }
        for (id, pane) in panes where !pane.isHiddenOrHasHiddenAncestor && pane.superview != nil {
            let frame = pane.convert(pane.bounds, to: self)
            guard frame.contains(point) else { continue }
            if let index = pane.header.insertionIndex(at: location) {
                return (.dock(id: id, index: index), pane.header.insertionMarker(index, in: self))
            }
            if let edge = nearestEdge(point, in: body(frame), band: 0.24) {
                if id == owner && layoutState?.group(id: id)?.tabs.count == 1 { return nil }
                return (.local(.dock(id), edge), half(frame, at: edge))
            }
            return id == owner ? nil : (.dock(id: id, index: nil), frame)
        }
        return nil
    }

    private typealias Grid = (ratio: Double, left: Layout, right: Layout)
    private var cornerGrid: Grid? {
        guard case let .split(.columns, ratio, left, right) = layoutState?.insideEdges,
              right.groups.contains(where: { $0.reservesCornerCell == true }),
              left.hasWorkspace else { return nil }
        return (ratio, left, right)
    }

    private var freeLayout: Layout {
        guard let layoutState else { return .workspace }
        return layoutState.withoutCornerReservation() ?? .workspace
    }

    private func rowRatio(_ grid: Grid?) -> Double {
        guard let grid else { return 0.5 }
        for side in [grid.left, grid.right] {
            if case let .split(.rows, ratio, _, _) = side { return ratio }
        }
        return 0.5
    }

    private func cornerArea(removing path: String) -> CGRect {
        var area = bounds
        var node = layoutState?.removing(path)
        while let last = node?.outerChild, case let .split(axis, ratio, first, second) = node {
            let columns = axis == .columns
            let size = max(0, (columns ? area.width : area.height) - 4)
            let edge: CGRectEdge = columns ? (last ? .minXEdge : .maxXEdge) : (last ? .maxYEdge : .minYEdge)
            area = area.divided(atDistance: size * (last ? ratio : 1 - ratio), from: edge).slice
            node = last ? first : second
        }
        return area.divided(atDistance: min(area.width, host?.sidebarWidth ?? 0), from: .minXEdge).remainder
    }

    private func cornerTarget(_ path: String, point: CGPoint) -> (Destination, CGRect)? {
        guard let workspace = superview as? WorkspaceView else { return nil }
        let outer = convert(workspace.bounds, from: workspace)
        guard outer.contains(point), min(point.x - outer.minX, outer.maxX - point.x) < 12,
              min(point.y - outer.minY, outer.maxY - point.y) < 12,
              bounds.width > 2, bounds.height > 4 else { return nil }
        let grid = cornerGrid
        guard layoutState?.insideEdges == .workspace || grid != nil else { return nil }
        let top = point.y > outer.midY
        if top {
            var hit = hitTest(workspace.convert(point, from: self))
            while let view = hit, view !== self {
                if let chip = view as? WorkspaceTabChip, let key = chip.workspaceTabKey,
                   key != path || workspace.tabLocation(owning: key).map({ workspace.tabs(in: $0).count > 1 }) == true { return nil }
                hit = view.superview
            }
        }
        let right = point.x > outer.midX
        let column: WorkspaceTabGroup = right ? .right : .left
        let area = cornerArea(removing: path)
        guard area.width >= 8, area.height >= 8 else { return nil }
        let width = area.width - 2, height = area.height - 4
        let minWidth = min(width / 2, 48), minHeight = min(height / 2, 52)
        let x = min(width - minWidth, max(minWidth, (width * (grid?.ratio ?? workspace.baseSplitLeftFraction)).rounded()))
        let y = min(height - minHeight, max(minHeight, (height * rowRatio(grid)).rounded()))
        let frame = CGRect(x: area.minX + (right ? x + 2 : 0), y: area.minY + (top ? height + 4 - y : 0),
                           width: right ? width - x : x, height: top ? y : height - y)
        if let grid, case let .split(.rows, _, first, second) = right ? grid.right : grid.left {
            // Moving a lone corner to the opposite end of its own column swaps
            // the two rows, preserving every tab in the original base cell.
            if case let .group(other) = top ? second : first, other.reservesCornerCell != true,
               other.tabs == [path] { return (.corner(column, top: top), frame) }
            let target = top ? first : second
            if case .workspace = target { return (.base(group: .left, index: nil, split: false), frame) }
            if case let .group(group) = target { return (.dock(id: group.id, index: nil), frame) }
            return nil
        }
        return (.corner(column, top: top), frame)
    }

    func placeCorner(_ path: String, column: WorkspaceTabGroup, top: Bool, workspace: WorkspaceView) {
        let grid = cornerGrid
        let tabs = workspace.baseTabLayout.right
        let id = UUID().uuidString
        let baseRight = Group(id: id, tabs: tabs.tabs, active: tabs.active ?? "", reservesCornerCell: true)
        let newCell = Layout.group(Group(id: UUID().uuidString, tabs: [path], active: path))
        let ratio = rowRatio(grid)
        func place(_ node: Layout, in side: WorkspaceTabGroup) -> Layout {
            if side == column, case let .split(.rows, _, first, second) = node {
                return .split(axis: .rows, ratio: ratio, first: second, second: first)
            }
            let rest = node.removing(path) ?? node
            guard side == column else { return rest }
            return .split(axis: .rows, ratio: ratio, first: top ? newCell : rest, second: top ? rest : newCell)
        }
        let next = Layout.split(axis: .columns, ratio: grid?.ratio ?? workspace.baseSplitLeftFraction,
                                first: place(grid?.left ?? .workspace, in: .left),
                                second: place(grid?.right ?? .group(baseRight), in: .right))
        if grid == nil {
            for key in tabs.tabs {
                if let source = WorkspaceView.sourcePath(forTabKey: key) {
                    workspace.sourceEditor(in: .right).moveDocument(source, to: workspace.ensureDockSourceEditor(id))
                }
            }
            workspace.forgetBaseTabs(Set(tabs.tabs))
        }
        workspace.forgetBaseTabs([path])
        selectedPath = path
        replaceLayout(layoutState?.removing(path)?.replacingInsideEdges(with: next) ?? next)
    }

    private func body(_ frame: CGRect) -> CGRect {
        frame.divided(atDistance: WorkspaceView.baseTabHeight, from: .maxYEdge).remainder
    }

    // Compare proportions within the target body. At a tie the top or bottom wins.
    private func nearestEdge(_ point: CGPoint, in box: CGRect, band: CGFloat) -> Edge? {
        guard box.contains(point), box.width > 0, box.height > 0 else { return nil }
        let x = (point.x - box.minX) / box.width, y = (point.y - box.minY) / box.height
        let dx = min(x, 1 - x), dy = min(y, 1 - y)
        guard min(dx, dy) <= band else { return nil }
        return dx < dy ? (x < 0.5 ? .left : .right) : (y < 0.5 ? .bottom : .top)
    }

    private func half(_ frame: CGRect, at edge: Edge) -> CGRect {
        switch edge {
        case .left: return frame.divided(atDistance: max(0, frame.width - 4) / 2, from: .minXEdge).slice
        case .right: return frame.divided(atDistance: max(0, frame.width - 4) / 2, from: .maxXEdge).slice
        case .top: return frame.divided(atDistance: max(0, frame.height - 4) / 2, from: .maxYEdge).slice
        case .bottom: return frame.divided(atDistance: max(0, frame.height - 4) / 2, from: .minYEdge).slice
        }
    }

    // The original two columns share a workspace leaf. Promote the right column only
    // when a local split needs to address them independently.
    func splitTab(_ path: String, beside target: WorkspaceTabLocation, edge: Edge,
                  workspace: WorkspaceView) {
        let tabs = workspace.baseTabLayout
        let promote = !tabs.left.tabs.isEmpty && !tabs.right.tabs.isEmpty
        let rightID = UUID().uuidString
        let added = Layout.group(Group(id: UUID().uuidString, tabs: [path], active: path))
        func insert(_ node: Layout, at location: WorkspaceTabLocation) -> Layout {
            location == target ? Self.split(node, with: added, at: edge) : node
        }
        func transform(_ node: Layout) -> Layout {
            switch node {
            case .workspace:
                if promote, let active = tabs.right.active {
                    let right = Group(id: rightID, tabs: tabs.right.tabs, active: active)
                    return .split(axis: .columns, ratio: workspace.baseSplitLeftFraction,
                                  first: insert(.workspace, at: .base(.left)),
                                  second: insert(.group(right), at: .base(.right)))
                }
                return insert(.workspace, at: .base(tabs.left.tabs.isEmpty ? .right : .left))
            case let .group(group): return insert(node, at: .dock(group.id))
            case let .split(axis, ratio, first, second):
                return .split(axis: axis, ratio: ratio, first: transform(first), second: transform(second))
            case .pane: return node
            }
        }
        // Remove only the old occurrence, so the new group survives even for a same-pane split.
        func prune(_ node: Layout) -> Layout? {
            switch node {
            case let .split(axis, ratio, first, second):
                let a = prune(first), b = prune(second)
                guard let a, let b else { return a ?? b }
                return .split(axis: axis, ratio: ratio, first: a, second: b)
            default: return node == added ? node : node.removing(path)
            }
        }
        guard let result = prune(transform(freeLayout)) else { return }
        if promote {
            for key in tabs.right.tabs where key != path {
                if let file = WorkspaceView.sourcePath(forTabKey: key) {
                    workspace.sourceEditor(in: .right).moveDocument(file, to: workspace.ensureDockSourceEditor(rightID))
                }
            }
            workspace.forgetBaseTabs(Set(tabs.right.tabs))
        }
        workspace.forgetBaseTabs([path])
        selectedPath = path
        replaceLayout(result)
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

    private func replaceLayout(_ requested: Layout) {
        let layout: Layout
        if case let .split(.columns, _, .workspace, .group(right)) = requested.insideEdges,
           right.reservesCornerCell == true, right.tabs.isEmpty {
            layout = requested.replacingInsideEdges(with: .workspace)
        } else {
            layout = requested
        }
        guard layout != layoutState || rootView == nil else { return }
        let keepsGeometry = rootView != nil && layoutState?.sharesGeometry(with: layout) == true
        let keep = Set(layout.paths)
        for (path, preview) in previews where !keep.contains(path) {
            preview.isHidden = true
            preview.removeFromSuperview()
        }
        previews = previews.filter { keep.contains($0.key) }
        definitions = definitions.filter { keep.contains($0.key) }
        if selectedPath.map({ keep.contains($0) }) != true { selectedPath = layout.paths.first }
        layoutState = layout
        if keepsGeometry {
            for group in layout.groups { updatePane(group) }
            return
        }
        // Detach the previous root before reusing its panes in a new split.
        rootView?.removeFromSuperview()
        host?.content?.removeFromSuperview()
        host?.content = nil
        host?.removeFromSuperview()
        host?.isHidden = false
        base?.removeFromSuperview()
        for pane in panes.values { pane.removeFromSuperview() }
        let removed = Set(panes.keys).subtracting(layout.groups.map(\.id))
        for id in removed { panes.removeValue(forKey: id) }
        let initial = bounds.isEmpty ? NSRect(x: 0, y: 0, width: 420, height: 420) : bounds
        let content = makeView(layout, frame: initial, route: [], wrap: true)
        addSubview(content, positioned: .below, relativeTo: cue)
        rootView = content
        updateBaseSplit()
        if !removed.isEmpty { onRemovedGroups?(removed) }
    }

    private func makeView(_ layout: Layout, frame: NSRect, route: [Bool], wrap: Bool = false, tabRoot: Bool = false) -> NSView {
        if wrap, layout.outerChild == nil, let host {
            host.frame = frame
            host.mount(makeView(layout, frame: host.tabArea, route: route, tabRoot: true))
            return host
        }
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
            let split = PDFDockSplit(frame: frame, axis: axis, ratio: ratio, line: palette.line,
                                     root: tabRoot, corner: !wrap && cornerGrid != nil)
            let frames = split.paneFrames()
            split.addArrangedSubview(makeView(first, frame: frames.0, route: route + [false], wrap: wrap && layout.outerChild == true))
            split.addArrangedSubview(makeView(second, frame: frames.1, route: route + [true], wrap: wrap && layout.outerChild == false))
            split.reflow()
            split.onMove = { [weak self, weak split] ratio in
                guard let self, let split, split.isDescendant(of: self), let layoutState else { return }
                self.layoutState = layoutState.settingRatio(ratio, at: route[...])
                if let last = route.last, !split.isVertical, self.cornerGrid != nil,
                   let root = self.host?.content as? PDFDockSplit, split.superview === root, root.arrangedSubviews.count == 2,
                   let peer = root.arrangedSubviews[last ? 0 : 1] as? PDFDockSplit, !peer.isVertical {
                    peer.synchronizeRow(ratio)
                    self.layoutState = self.layoutState?.settingRatio(ratio, at: (route.dropLast() + [!last])[...])
                }
                onLayoutChange?()
            }
            return split
        }
    }

    private func createPane(_ id: String, frame: NSRect) -> AdditionalPDFPane {
        let pane = AdditionalPDFPane(frame: frame)
        pane.onSelect = { [weak self] path in self?.onSelect?(path) }
        pane.configureTabExport = configureTabExport
        pane.onClose = { [weak self] keys in self?.onClose?(keys) }
        pane.onShowSourcePreview = { [weak self] path in self?.onShowSourcePreview?(path) }
        pane.onRenameConversation = { [weak self] key in self?.onRenameConversation?(key) }
        pane.applyAppearance(palette)
        panes[id] = pane
        return pane
    }

    private func updatePane(_ group: Group) {
        guard let pane = panes[group.id] else { return }
        // Promoting an existing column must not create PDFKit trees for all of its inactive tabs.
        pane.isHidden = group.tabs.isEmpty
        let path = group.active
        if Self.isPDFKey(path) && previews[path] == nil {
            let preview = PDFPreview(frame: .zero)
            wirePreview(preview, path: path)
            preview.setMaximumAutomaticWidth(maximumWidth)
            preview.applyAppearance(dark: palette.dark, invert: invert, autoCrop: autoCrop, compress: compressWhitespace)
            previews[path] = preview
        }
        pane.setTabs(group.tabs, active: group.active, definitions: definitions, preview: previews[group.active])
    }

    private func wirePreview(_ preview: PDFPreview, path: String) {
        preview.onInverse = { [weak self] page, x, y in self?.onInverse?(path, page, x, y) }
        preview.onUserScroll = { [weak self] in self?.onUserScroll?(path) }
        preview.onDocumentStatusChange = { [weak self, weak preview] in
            guard let self, let preview, let group = layoutState?.groups.first(where: { $0.active == path }) else { return }
            panes[group.id]?.updatePDFStatus(preview)
        }
    }

    private func updateDividers(in view: NSView) {
        if let host = view as? DockWorkspace, let content = host.content { updateDividers(in: content) }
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
    private let primaryColumns: Bool
    private let minimumExtent: CGFloat
    override var dividerThickness: CGFloat { primaryColumns ? 2 : 4 }
    override var dividerColor: NSColor { line }

    init(frame: NSRect, axis: AdditionalPDFDocks.Axis, ratio: Double, line: NSColor, root: Bool, corner: Bool) {
        primaryColumns = root && axis == .columns
        minimumExtent = corner ? (axis == .rows ? 52 : 48) : (primaryColumns ? 300 : 48)
        self.ratio = ratio
        self.line = line
        super.init(frame: frame)
        isVertical = axis == .columns
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    private var available: CGFloat { max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness) }
    private var minimum: CGFloat { min(available / 2, minimumExtent) }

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

    func synchronizeRow(_ value: Double) {
        ratio = value
        reflow()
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
        if arrangedSubviews.count == 1 {
            arrangedSubviews[0].frame = bounds
            return
        }
        guard arrangedSubviews.count == 2 else { return }
        let frames = paneFrames()
        resizing = true
        arrangedSubviews[0].frame = frames.0
        arrangedSubviews[1].frame = frames.1
        resizing = false
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) { reflow() }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard arrangedSubviews.count == 2, !resizing, collapsedBase == nil, available > 0, let first = arrangedSubviews.first else { return }
        let expectedFrame = paneFrames().0
        let actualExtent = isVertical ? first.frame.width : first.frame.height
        let expectedExtent = isVertical ? expectedFrame.width : expectedFrame.height
        // A temporary minimum-size clamp during window resize should not overwrite the divider preference.
        guard abs(actualExtent - expectedExtent) > 0.5 else { return }
        let actual = min(max(Double(actualExtent / available), minimum / available), 1 - minimum / available)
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
    var configureTabExport: ((NSMenu, String) -> Void)?
    var onClose: (([String]) -> Void)?

    fileprivate let header = WorkspaceTabStrip()
    private let strip = NSStackView()
    private let pdfStatus = PDFPreviewStatusBar()
    var onShowSourcePreview: ((String) -> Void)?
    var onRenameConversation: ((String) -> Void)?
    private var tabs: [String] = []
    private var tabDefinitions: [WorkspaceView.TabDefinition?] = []
    private var active: String?
    private weak var mountedContent: NSView?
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
        header.onSwitchTab = { [weak self] direction in
            guard let self,
                  let path = WorkspaceTabStrip.adjacentTab(in: tabs, active: active, direction: direction) else { return }
            onSelect?(path)
        }
        addSubview(header)
        pdfStatus.isHidden = true
        addSubview(pdfStatus)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: WorkspaceView.baseTabHeight)
        strip.frame = CGRect(x: 0, y: 0, width: max(1, strip.fittingSize.width), height: header.contentSize.height)
        let footerHeight = pdfStatus.isHidden ? 0 : PDFPreviewStatusBar.rowHeight
        if let view = mountedContent, view.superview === self {
            let size = NSSize(width: max(1, bounds.width), height: max(1, bounds.height - header.frame.height - footerHeight))
            view.frame = CGRect(origin: CGPoint(x: 0, y: header.frame.maxY), size: size)
        }
        if !pdfStatus.isHidden {
            pdfStatus.frame = NSRect(x: 0, y: bounds.maxY - footerHeight, width: bounds.width, height: footerHeight)
        }
    }

    func containsBodyPoint(_ point: NSPoint) -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        let local = convert(point, from: nil)
        return bounds.contains(local) && local.y >= header.frame.maxY
    }

    func reorderTabs(_ move: WorkspaceTabReorder) -> Bool {
        let arranged = strip.arrangedSubviews
        guard arranged.indices.contains(move.from), arranged.indices.contains(move.to) else { return false }
        let chip = arranged[move.from]
        strip.removeArrangedSubview(chip)
        strip.insertArrangedSubview(chip, at: move.to)
        move.apply(to: &tabs)
        move.apply(to: &tabDefinitions)
        strip.layoutSubtreeIfNeeded()
        return true
    }

    func mount(_ view: NSView?) {
        pdfStatus.bind(view as? PDFPreview)
        if mountedContent !== view {
            if let mountedContent, mountedContent.superview === self {
                (mountedContent as? PDFPreview)?.suspendTabReading()
                mountedContent.isHidden = true
                mountedContent.removeFromSuperview()
            }
            mountedContent = view
        }
        if let view {
            if view.superview !== self {
                view.removeFromSuperview()
                view.translatesAutoresizingMaskIntoConstraints = true
                view.autoresizingMask = []
                addSubview(view, positioned: .below, relativeTo: header)
                needsLayout = true
            }
            view.isHidden = false
        }
        let pdf = view as? PDFPreview
        let hidesPDFStatus = pdf == nil
        if pdfStatus.isHidden != hidesPDFStatus {
            pdfStatus.isHidden = hidesPDFStatus
            needsLayout = true
        }
        if let pdf {
            pdf.resumeTabReading()
            updatePDFStatus(pdf)
        }
    }

    func updatePDFStatus(_ preview: PDFPreview) {
        guard mountedContent === preview else { return }
        pdfStatus.text = preview.statusText
    }

    func focusTitle(for key: String) {
        header.focusTitle(for: key)
    }

    func setTabs(_ paths: [String], active: String, definitions: [String: WorkspaceView.TabDefinition], preview: PDFPreview?) {
        let revealActive = active != self.active
        if let preview { mount(preview) }
        else if revealActive { mount(nil) }
        let nextDefinitions = paths.map { definitions[$0] }
        guard paths != tabs || revealActive || tabDefinitions != nextDefinitions else { return }
        tabs = paths
        tabDefinitions = nextDefinitions
        self.active = active
        for view in strip.arrangedSubviews { strip.removeArrangedSubview(view); view.removeFromSuperview() }
        for (position, path) in tabs.enumerated() {
            let item = tabDefinitions[position]
            let title = item?.title ?? Self.fallbackTitle(for: path)
            let tab = PDFDockTab(path: path, title: title, tooltip: item?.tooltip ?? item?.path,
                                 changed: item?.changed == true)
            tab.bindActivity(item?.activity)
            tab.activate = { [weak self] in
                self?.onSelect?(path)
                if AdditionalPDFDocks.isPDFKey(path) { self?.focusTitle(for: path) }
            }
            if item?.isConversation == true {
                tab.onDoubleClick = { [weak self] in self?.onRenameConversation?(path) }
            }
            let closeTab: () -> Void = { [weak self] in self?.onClose?([path]) }
            let close = ActionButton(title.map { "关闭 " + $0 } ?? "关闭预览", symbol: "xmark", fire: closeTab)
            close.widthAnchor.constraint(equalToConstant: 20).isActive = true
            let chip = WorkspaceTabChip(views: [tab])
            if let item, let open = item.showsPreview {
                let eye = ActionButton("显示对应预览", symbol: open ? "eye" : "eye.slash") { [weak self] in
                    self?.onShowSourcePreview?(item.path)
                }
                eye.widthAnchor.constraint(equalToConstant: 21).isActive = true
                chip.addArrangedSubview(eye)
            }
            chip.addArrangedSubview(close)
            chip.workspaceTabKey = path
            chip.closeTab = closeTab
            chip.orientation = .horizontal
            chip.spacing = 1
            chip.alignment = .centerY
            chip.heightAnchor.constraint(equalToConstant: 31).isActive = true
            let menu = closeMenu(position: position)
            chip.menu = menu
            for view in chip.arrangedSubviews { view.menu = menu }
            strip.addArrangedSubview(chip)
            if revealActive, path == active { header.revealAfterLayout(chip) }
        }
        applyAppearance(palette)
        needsLayout = true
    }

    func applyAppearance(_ palette: Palette) {
        self.palette = palette
        header.applyPalette(palette)
        pdfStatus.applyPalette(palette)
        for (index, view) in strip.arrangedSubviews.enumerated() {
            guard let chip = view as? NSStackView, tabs.indices.contains(index),
                  let tab = chip.arrangedSubviews.first as? PDFDockTab else { continue }
            let selected = tabs[index] == active
            paint(chip, selected ? palette.panel : palette.sidebar)
            chip.layer?.cornerRadius = 4
            tab.setTitleColor(selected ? palette.accent : palette.muted, lamp: palette.thinking)
            for case let button as ActionButton in chip.arrangedSubviews { button.contentTintColor = palette.muted }
        }
    }

    private static func fallbackTitle(for key: String) -> String? {
        if let path = WorkspaceView.sourcePath(forTabKey: key) { return URL(fileURLWithPath: path).lastPathComponent }
        if AdditionalPDFDocks.isPDFKey(key) { return nil }
        return "会话"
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
        if tabs.indices.contains(position) { configureTabExport?(menu, tabs[position]) }
        return menu
    }

    @objc private func closeTabs(_ item: NSMenuItem) {
        guard let paths = item.representedObject as? [String] else { return }
        onClose?(paths)
    }
}

@MainActor
final class PDFDockTab: NSButton, NSDraggingSource {
    // Subscribe only while this chip exists. Splitting a pane recreates the
    // chip, while the presentation state stays with the conversation.
    @MainActor final class Activity: NSObject {
        fileprivate let tabs = NSHashTable<PDFDockTab>.weakObjects()
        var active = false {
            didSet {
                guard oldValue != active else { return }
                for tab in tabs.allObjects { tab.setActivity(active) }
            }
        }
    }
    private var indicator: AIPracticeLamp?
    private var lampColor = NSColor.systemGreen
    private var indicatorInset: CGFloat { indicator == nil ? 0 : 16 }

    func bindActivity(_ activity: Activity?) {
        guard let activity else { return }
        activity.tabs.add(self)
        setActivity(activity.active)
    }

    private func setActivity(_ active: Bool) {
        guard active != (indicator != nil) else { return }
        if active {
            let lamp = AIPracticeLamp(frame: .zero, identifier: "TeXeed.AI.TabActivity", diameter: 10)
            addSubview(lamp)
            indicator = lamp
            setAccessibilityValue("处理中或等待确认")
        } else {
            indicator?.removeFromSuperview()
            indicator = nil
            setAccessibilityValue(nil)
        }
        setTitleColor(contentTintColor ?? .labelColor)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        indicator?.frame = NSRect(x: Self.labelInset, y: round(bounds.midY - 5), width: 10, height: 10)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === indicator && hit != nil ? self : hit
    }

    var activate: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    let tabKey: String
    private static let maximumTitleLength = 30
    private static let labelFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let labelInset: CGFloat = 8
    private let minimumTitleWidth: CGFloat

    init(path: String, title: String? = nil, tooltip: String? = nil, changed: Bool = false) {
        let fullTitle = title ?? ("预览 · " + URL(fileURLWithPath: path).lastPathComponent)
        let displayed = Self.displayTitle(fullTitle)
        let changedIcon = changed ? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7, weight: .semibold)) : nil
        let textWidth = (displayed as NSString).size(withAttributes: [.font: Self.labelFont]).width
        // The tab strip clips its scrolling document, not the text inside an individual chip.
        minimumTitleWidth = ceil(textWidth + Self.labelInset + 12 + (changedIcon.map { $0.size.width + 5 } ?? 0))
        tabKey = path
        super.init(frame: .zero)
        self.title = displayed
        let context = tooltip ?? (title == nil ? path : nil)
        toolTip = context.flatMap { $0.isEmpty || $0 == fullTitle ? nil : fullTitle + "\n" + $0 } ?? fullTitle
        setAccessibilityLabel(fullTitle)
        isBordered = false
        alignment = .left
        cell?.lineBreakMode = .byClipping
        setContentCompressionResistancePriority(.required, for: .horizontal)
        if let changedIcon {
            image = changedIcon
            imagePosition = .imageLeading
            imageScaling = .scaleNone
        }
        target = self
        action = #selector(invoke)
    }

    required init?(coder: NSCoder) { nil }

    static func displayTitle(_ name: String) -> String {
        guard name.count > maximumTitleLength else { return name }
        return String(name.prefix(maximumTitleLength - 1)) + "…"
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width = max(size.width, minimumTitleWidth + indicatorInset)
        return size
    }

    @objc private func invoke() { activate?() }

    func setTitleColor(_ color: NSColor, lamp: NSColor? = nil) {
        if let lamp { lampColor = lamp }
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.firstLineHeadIndent = Self.labelInset + indicatorInset
        indicator?.display(active: true, color: lampColor)
        style.lineBreakMode = .byClipping
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: color, .font: Self.labelFont, .paragraphStyle: style
        ])
        contentTintColor = color
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { super.mouseDown(with: event); return }
        trackPress(event, in: window, selectOnClick: true)
    }

    func trackPress(_ event: NSEvent, in window: NSWindow, selectOnClick: Bool) {
        if event.clickCount == 2, !event.modifierFlags.contains(.control), let onDoubleClick {
            _ = window.makeFirstResponder(self)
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
                // The destination cue shows the drop area; the dragged tab has no image.
                item.draggingFrame = bounds
                item.imageComponentsProvider = nil
                beginDraggingSession(with: [item], event: next, source: self)
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
