import AppKit
import CoreText

struct AIConversationRelation: Decodable, Equatable {
    let id: String
    let title: String
    let parentConversationId: String?

    init(_ conversation: AIConversation) {
        id = conversation.id
        title = conversation.title
        parentConversationId = conversation.parentConversationId
    }

    static func read(root: String, identity: String? = nil) async throws -> [Self] {
        var request = BridgeRequest("aiRelations")
        request.root = root
        request.directoryIdentity = identity
        return try await Bridge.required(request)
    }
}

struct AIConversationGraphLayout {
    struct Node: Equatable { let id: String; let title: String; let rect: CGRect }
    struct Edge: Equatable { let source: String; let target: String }
    struct Route { let edge: Edge; let lane: Int }

    let nodes: [Node]
    let routes: [Route]
    struct Segment {
        let from: CGPoint
        let to: CGPoint
        let x: CGFloat
    }
    struct Vertical {
        let x: CGFloat
        let top: CGFloat
        var bottom: CGFloat
    }
    let segments: [Segment]
    let verticals: [Vertical]
    let size: CGSize

    private static let firstRowY: CGFloat = 24
    private static let rowStride: CGFloat = 78
    private static let nodeHeight: CGFloat = 54

    // Include the outside half of the selected node's two-point stroke.
    func rowsForDrawing(in dirty: CGRect) -> Range<Int> {
        let expanded = dirty.insetBy(dx: -1, dy: -1)
        let first = max(0, min(CGFloat(nodes.count), floor((expanded.minY - Self.firstRowY - Self.nodeHeight) / Self.rowStride) + 1))
        let end = min(CGFloat(nodes.count), max(first, ceil((expanded.maxY - Self.firstRowY) / Self.rowStride)))
        return Int(first)..<Int(end)
    }

    func nodeIndex(at point: CGPoint) -> Int? {
        guard point.y >= Self.firstRowY, point.y < size.height else { return nil }
        let index = Int((point.y - Self.firstRowY) / Self.rowStride)
        return nodes.indices.contains(index) && nodes[index].rect.contains(point) ? index : nil
    }

    init(conversations: [AIConversationRelation], focus: String) {
        let names = Dictionary(conversations.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let edges = conversations.compactMap { conversation -> Edge? in
            guard let parent = conversation.parentConversationId, names[parent] != nil else { return nil }
            return Edge(source: parent, target: conversation.id)
        }
        var neighbors = [String: [String]]()
        for edge in edges {
            neighbors[edge.source, default: []].append(edge.target)
            neighbors[edge.target, default: []].append(edge.source)
        }
        func distances(from root: String) -> [String: Int] {
            var visited = [root: 0]
            var queue = [root]
            var index = 0
            while index < queue.count {
                let id = queue[index]
                index += 1
                for child in neighbors[id, default: []] where visited[child] == nil {
                    visited[child] = visited[id, default: 0] + 1
                    queue.append(child)
                }
            }
            return visited
        }

        guard names[focus] != nil else {
            nodes = []; routes = []; segments = []; verticals = []; size = CGSize(width: 360, height: 100)
            return
        }
        let component = distances(from: focus)
        let relevant = edges.filter { component[$0.source] != nil && component[$0.target] != nil }
        let inbound = Set(relevant.map(\.target))
        let root = conversations.first { component[$0.id] != nil && !inbound.contains($0.id) }?.id ?? focus
        let depth = distances(from: root)
        var visited = Set<String>()
        var next = [root]
        var order: [String] = []
        while let id = next.popLast() {
            guard visited.insert(id).inserted else { continue }
            order.append(id)
            next.append(contentsOf: neighbors[id, default: []].reversed().filter { !visited.contains($0) })
        }
        var lanes: [[String]: Int] = [:]
        routes = relevant.map { edge in
            let endpoints = [edge.source, edge.target].sorted()
            let lane = lanes[endpoints, default: 0]
            lanes[endpoints] = lane + 1
            return Route(edge: edge, lane: lane)
        }
        let left = 92 + max(0, (routes.map(\.lane).max() ?? 0) * 8 - 60)
        nodes = order.enumerated().map { index, id in
            Node(id: id, title: names[id, default: ""], rect: CGRect(
                x: CGFloat(left + min(depth[id, default: 0], 6) * 42), y: Self.firstRowY + CGFloat(index) * Self.rowStride,
                width: 260, height: Self.nodeHeight))
        }
        let boxes = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.rect) })
        segments = routes.compactMap { route in
            guard let source = boxes[route.edge.source], let target = boxes[route.edge.target] else { return nil }
            let lane = CGFloat(route.lane)
            let offset = min(19, ceil(lane / 2) * 7) * (route.lane % 2 == 0 ? -1 : 1)
            let same = route.edge.source == route.edge.target
            let from = CGPoint(x: source.minX, y: same ? source.minY + source.height / 4 : source.midY + offset)
            let to = CGPoint(x: target.minX, y: same ? target.maxY - target.height / 4 : target.midY + offset)
            return Segment(from: from, to: to, x: min(from.x, to.x) - 18 - lane * 8)
        }
        // Merge overlapping verticals on the same lane. Keep every directed arrow.
        let spans = segments.map { Vertical(x: $0.x, top: min($0.from.y, $0.to.y), bottom: max($0.from.y, $0.to.y)) }
        var merged: [Vertical] = []
        for span in spans.sorted(by: { $0.x == $1.x ? $0.top < $1.top : $0.x < $1.x }) {
            if let last = merged.last, last.x == span.x, last.bottom >= span.top {
                merged[merged.count - 1].bottom = max(last.bottom, span.bottom)
            } else { merged.append(span) }
        }
        verticals = merged
        size = CGSize(width: (nodes.map { $0.rect.maxX }.max() ?? 328) + 32,
                      height: (nodes.last?.rect.maxY ?? 76) + 24)
    }
}

@MainActor final class AIConversationGraph: NSView {
    private let canvas: Canvas
    private let current: String
    private final class GraphScroll: AIReadingDocumentScrollView {
        override var acceptsFirstResponder: Bool { true }
        // NSScrollView normally forwards focus back to the document.
        override func becomeFirstResponder() -> Bool { true }

        override func scrollWheel(with event: NSEvent) {
            if event.hasPreciseScrollingDeltas {
                super.scrollWheel(with: event)
                return
            }
            // AppKit can report a Shift-wheel notch on the horizontal axis.
            let delta = event.deltaY != 0 ? event.deltaY : event.modifierFlags.contains(.shift) ? event.deltaX : 0
            guard delta != 0, hasVerticalScroller else { return }
            var target = contentView.bounds
            target.origin.y -= delta.rounded(.awayFromZero) * 48
            contentView.scroll(to: contentView.constrainBoundsRect(target).origin)
            reflectScrolledClipView(contentView)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { return }
            guard event.modifierFlags.intersection([.command,.control,.shift,.option]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            var target = contentView.bounds
            switch event.keyCode {
            case 123: target.origin.x -= 16
            case 124: target.origin.x += 16
            case 125: target.origin.y += 16
            case 126: target.origin.y -= 16
            default: super.keyDown(with: event); return
            }
            contentView.scroll(to: contentView.constrainBoundsRect(target).origin)
            reflectScrolledClipView(contentView)
        }
    }

    private let scroll = GraphScroll()
    private let header = NSView()
    private let title = Heading(labelWithString: "会话关系")
    private let help = Heading(labelWithString: "双击打开会话")
    private var palette = Palette(dark: true)

    init(conversations: [AIConversationRelation], current: String, open: @escaping (String) -> Void) {
        self.current = current
        let layout = AIConversationGraphLayout(conversations: conversations, focus: current)
        canvas = Canvas(layout: layout, current: current, open: open)
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AIConversationGraph")
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.documentView = canvas
        title.font = AIBranchNavigationTypography.microsoftYaHei(size: 17, ui: true)
        title.baseline = 18.343
        help.font = AIBranchNavigationTypography.microsoftYaHei(size: 12, ui: true)
        help.baseline = 12.950
        header.addSubview(title)
        header.addSubview(help)
        addSubview(header)
        addSubview(scroll)
        needsLayout = true
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    private var pendingRelations: [AIConversationRelation]?

    func update(_ conversations: [AIConversationRelation]) {
        pendingRelations = conversations
        if canvas.accessibilityValue() == nil { activateSnapshot() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        activateSnapshot()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { activateSnapshot() }
    }

    func activateSnapshot() {
        guard let pendingRelations else { return }
        self.pendingRelations = nil
        guard canvas.update(AIConversationGraphLayout(conversations: pendingRelations, focus: current)) else { return }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let top: CGFloat = 16, side: CGFloat = 20, gap: CGFloat = 4
        let titleHeight: CGFloat = 22.610, helpHeight: CGFloat = 15.960
        let headerHeight = top + titleHeight + gap + helpHeight
        let textWidth = max(0, bounds.width - 2 * side)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        title.frame = NSRect(x: side, y: gap + helpHeight, width: textWidth, height: titleHeight)
        help.frame = NSRect(x: side, y: 0, width: textWidth, height: helpHeight)
        scroll.frame = NSRect(x: 0, y: headerHeight, width: bounds.width, height: max(0, bounds.height - headerHeight))
        scroll.adjustRails(to: canvas.frame.size)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        palette = Palette(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        title.textColor = palette.chatInk
        help.textColor = palette.chatMuted
        scroll.applyTheme(dark: palette.dark)
        canvas.needsDisplay = true
        needsDisplay = true
    }

    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        palette.editor.setFill()
        dirtyRect.fill()
    }

    private static func drawLine(_ line: CTLine, at point: CGPoint, flipped: Bool) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: flipped ? -1 : 1)
        cg.textPosition = point
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    private final class Heading: NSTextField {
        var baseline: CGFloat = 0
        override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

        override func draw(_ dirtyRect: NSRect) {
            let line = CTLineCreateWithAttributedString(attributedStringValue)
            AIConversationGraph.drawLine(line, at: CGPoint(x: 0, y: isFlipped ? baseline : bounds.height - baseline),
                                         flipped: isFlipped)
        }
    }

    private final class Canvas: NSView {
        private var layoutData: AIConversationGraphLayout
        private let current: String
        private let open: (String) -> Void
        private let titleFont = AIBranchNavigationTypography.microsoftYaHei(size: 15, ui: false)
        private var selected: Int
        private var tracking: NSTrackingArea?

        init(layout: AIConversationGraphLayout, current: String, open: @escaping (String) -> Void) {
            layoutData = layout
            self.current = current
            self.open = open
            selected = layout.nodes.firstIndex { $0.id == current } ?? 0
            super.init(frame: CGRect(origin: .zero, size: layout.size))
            setAccessibilityElement(true)
            setAccessibilityIdentifier("TeXeed.AIConversationGraph.Canvas")
            setAccessibilityLabel("会话关系图。使用上下键选择，回车打开会话。")
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func accessibilityValue() -> Any? {
            layoutData.nodes.indices.contains(selected) ? layoutData.nodes[selected].title : nil
        }

        func update(_ layout: AIConversationGraphLayout) -> Bool {
            guard layout.nodes != layoutData.nodes || layout.routes.map(\.edge) != layoutData.routes.map(\.edge) else { return false }
            layoutData = layout
            selected = layout.nodes.firstIndex { $0.id == current } ?? 0
            setFrameSize(layout.size)
            toolTip = nil
            needsDisplay = true
            return true
        }

        override func draw(_ dirtyRect: CGRect) {
            let palette = Palette(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            palette.chatMuted.setStroke()
            let lines = NSBezierPath()
            lines.lineWidth = 1.1
            for line in layoutData.verticals where line.bottom + 1 >= dirtyRect.minY && line.top - 1 <= dirtyRect.maxY {
                lines.move(to: CGPoint(x: line.x, y: line.top))
                lines.line(to: CGPoint(x: line.x, y: line.bottom))
            }
            for segment in layoutData.segments {
                let from = segment.from, to = segment.to, x = segment.x
                // A partial redraw may cover just one wing of the arrowhead.
                if max(from.y, to.y + 3) + 1 < dirtyRect.minY || min(from.y, to.y - 3) - 1 > dirtyRect.maxY { continue }
                lines.move(to: from)
                lines.line(to: CGPoint(x: x, y: from.y))
                lines.move(to: CGPoint(x: x, y: to.y))
                lines.line(to: to)
                lines.move(to: to)
                lines.line(to: CGPoint(x: to.x - 5, y: to.y - 3))
                lines.move(to: to)
                lines.line(to: CGPoint(x: to.x - 5, y: to.y + 3))
            }
            lines.stroke()
            let textAttributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: palette.chatInk]
            var ellipsis: CTLine?
            let painted = dirtyRect.insetBy(dx: -1, dy: -1)
            for index in layoutData.rowsForDrawing(in: dirtyRect) {
                let node = layoutData.nodes[index]
                guard painted.intersects(node.rect) else { continue }
                let box = NSBezierPath(roundedRect: node.rect, xRadius: 5, yRadius: 5)
                palette.panel.setFill()
                box.fill()
                let focused = window?.firstResponder === self && index == selected
                (focused || node.id == current ? palette.chatFocus : palette.guide).setStroke()
                box.lineWidth = focused ? 2 : node.id == current ? 1.5 : 1
                box.stroke()
                let text = node.title + (node.id == current ? "（当前）" : "")
                let full = CTLineCreateWithAttributedString(AIReadingEmoji.style(text, attributes: textAttributes))
                let width = node.rect.width - 24
                let line: CTLine?
                if CTLineGetTypographicBounds(full, nil, nil, nil) > width {
                    if ellipsis == nil { ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: textAttributes)) }
                    line = CTLineCreateTruncatedLine(full, width, .end, ellipsis)
                } else { line = full }
                if let line {
                    AIConversationGraph.drawLine(line, at: CGPoint(x: node.rect.minX + 12, y: node.rect.minY + 32.972), flipped: true)
                }
            }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let index = layoutData.nodeIndex(at: point) else {
                window?.makeFirstResponder(enclosingScrollView)
                return
            }
            window?.makeFirstResponder(self)
            select(index)
            if event.clickCount == 2 { open(layoutData.nodes[index].id) }
        }

        override func keyDown(with event: NSEvent) {
            guard !layoutData.nodes.isEmpty else { return }
            switch event.keyCode {
            case 48:
                if event.modifierFlags.intersection([.control,.option,.command]).isEmpty {
                    var view = superview
                    while let ancestor = view {
                        if let workspace = ancestor as? WorkspaceView,
                           workspace.moveFromRelationship(self, reverse: event.modifierFlags.contains(.shift)) { return }
                        view = ancestor.superview
                    }
                }
                super.keyDown(with: event)
            case 53: return
            case 36: open(layoutData.nodes[selected].id)
            case 123, 124:
                guard let scroll = enclosingScrollView, scroll.hasHorizontalScroller,
                      event.modifierFlags.intersection([.command,.control,.shift,.option]).isEmpty else {
                    super.keyDown(with: event)
                    return
                }
                let clip = scroll.contentView
                if event.keyCode == 123 && clip.bounds.minY == 0 {
                    var view = superview
                    while let ancestor = view {
                        if let workspace = ancestor as? WorkspaceView,
                           workspace.focusDividerLeftOfGraph(self) { return }
                        view = ancestor.superview
                    }
                }
                var target = clip.bounds
                target.origin.x += event.keyCode == 124 ? 16 : -16
                let origin = clip.constrainBoundsRect(target).origin
                guard origin.x != clip.bounds.minX else { super.keyDown(with: event); return }
                clip.scroll(to: origin)
                scroll.reflectScrolledClipView(clip)
            case 125: select(min(selected + 1, layoutData.nodes.count - 1), reveal: true)
            case 126: select(max(selected - 1, 0), reveal: true)
            default: super.keyDown(with: event)
            }
        }

        override func becomeFirstResponder() -> Bool { invalidateSelection(); return super.becomeFirstResponder() }
        override func resignFirstResponder() -> Bool { invalidateSelection(); return super.resignFirstResponder() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved,
                                                            .mouseEnteredAndExited, .cursorUpdate], owner: self, userInfo: nil)
            tracking = area
            addTrackingArea(area)
        }

        override func mouseEntered(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
        override func mouseMoved(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
        override func cursorUpdate(with event: NSEvent) { updatePointer(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) {
            toolTip = nil
            if NSCursor.current === NSCursor.pointingHand { NSCursor.arrow.set() }
        }

        private func updatePointer(at windowPoint: CGPoint) {
            let point = convert(windowPoint, from: nil)
            let title = visibleRect.contains(point) ? layoutData.nodeIndex(at: point).map { layoutData.nodes[$0].title } : nil
            if toolTip != title { toolTip = title }
            let cursor = title == nil ? NSCursor.arrow : .pointingHand
            if NSCursor.current !== cursor { cursor.set() }
        }

        private func invalidateSelection() {
            if layoutData.nodes.indices.contains(selected) {
                setNeedsDisplay(layoutData.nodes[selected].rect.insetBy(dx: -2, dy: -2))
            }
        }

        private func select(_ next: Int, reveal: Bool = false) {
            if selected != next {
                invalidateSelection()
                selected = next
                invalidateSelection()
            }
            if reveal { scrollToVisible(layoutData.nodes[next].rect) }
        }
    }
}
