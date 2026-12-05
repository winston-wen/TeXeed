import AppKit

struct AIConversationRelation: Decodable, Equatable {
    let id: String
    let title: String
    let parentConversationId: String?

    init(_ conversation: AIConversation) {
        id = conversation.id
        title = conversation.title
        parentConversationId = conversation.parentConversationId
    }

    static func read(root: String) async throws -> [Self] {
        var request = BridgeRequest("aiRelations")
        request.root = root
        return try await Bridge.required(request)
    }
}

struct AIConversationGraphLayout {
    struct Node: Equatable { let id: String; let title: String; let rect: CGRect }
    struct Edge: Equatable { let source: String; let target: String }
    struct Route { let edge: Edge; let lane: Int }

    let nodes: [Node]
    let routes: [Route]
    let size: CGSize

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
            nodes = []; routes = []; size = CGSize(width: 360, height: 100)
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
                x: CGFloat(left + min(depth[id, default: 0], 6) * 42), y: CGFloat(24 + index * 78), width: 260, height: 54))
        }
        size = CGSize(width: (nodes.map { $0.rect.maxX }.max() ?? 328) + 32,
                      height: (nodes.last?.rect.maxY ?? 76) + 24)
    }
}

@MainActor final class AIConversationGraph: NSView {
    private let canvas: Canvas
    private let current: String

    init(conversations: [AIConversationRelation], current: String, open: @escaping (String) -> Void) {
        self.current = current
        let layout = AIConversationGraphLayout(conversations: conversations, focus: current)
        canvas = Canvas(layout: layout, current: current, open: open)
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AIConversationGraph")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = canvas
        let title = NSTextField(labelWithString: "会话关系")
        title.font = .systemFont(ofSize: 17)
        let help = NSTextField(labelWithString: "双击打开会话")
        help.textColor = .secondaryLabelColor
        let header = NSStackView(views: [title, help])
        header.orientation = .vertical
        header.alignment = .leading
        header.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 0, right: 20)
        header.spacing = 4
        let stack = NSStackView(views: [header, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        addPinned(stack, to: self)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    func update(_ conversations: [AIConversationRelation]) {
        canvas.update(AIConversationGraphLayout(conversations: conversations, focus: current))
    }

    private final class Canvas: NSView {
        private var layoutData: AIConversationGraphLayout
        private var boundsByID: [String: CGRect]
        private let current: String
        private let open: (String) -> Void
        private var selected: Int

        init(layout: AIConversationGraphLayout, current: String, open: @escaping (String) -> Void) {
            layoutData = layout
            boundsByID = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0.rect) })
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

        func update(_ layout: AIConversationGraphLayout) {
            let priorSelection = layoutData.nodes.indices.contains(selected) ? layoutData.nodes[selected].id : current
            layoutData = layout
            boundsByID = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0.rect) })
            selected = layout.nodes.firstIndex { $0.id == priorSelection } ?? layout.nodes.firstIndex { $0.id == current } ?? 0
            setFrameSize(layout.size)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: CGRect) {
            let palette = Palette(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            palette.muted.setStroke()
            let lines = NSBezierPath()
            lines.lineWidth = 1.1
            for route in layoutData.routes {
                guard let source = boundsByID[route.edge.source], let target = boundsByID[route.edge.target] else { continue }
                let lane = CGFloat(route.lane)
                let offset = min(19, ceil(lane / 2) * 7) * (route.lane % 2 == 0 ? -1 : 1)
                let same = route.edge.source == route.edge.target
                let from = CGPoint(x: source.minX, y: same ? source.minY + source.height / 4 : source.midY + offset)
                let to = CGPoint(x: target.minX, y: same ? target.maxY - target.height / 4 : target.midY + offset)
                if max(from.y, to.y) < dirtyRect.minY || min(from.y, to.y) > dirtyRect.maxY { continue }
                let x = min(from.x, to.x) - 18 - lane * 8
                lines.move(to: from)
                lines.line(to: CGPoint(x: x, y: from.y))
                lines.line(to: CGPoint(x: x, y: to.y))
                lines.line(to: to)
                lines.move(to: CGPoint(x: to.x - 5, y: to.y - 3))
                lines.line(to: to)
                lines.line(to: CGPoint(x: to.x - 5, y: to.y + 3))
            }
            lines.stroke()
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let textAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: palette.ink, .paragraphStyle: style
            ]
            for (index, node) in layoutData.nodes.enumerated() where dirtyRect.intersects(node.rect) {
                let box = NSBezierPath(roundedRect: node.rect, xRadius: 5, yRadius: 5)
                palette.panel.setFill()
                box.fill()
                let focused = window?.firstResponder === self && index == selected
                (focused || node.id == current ? palette.accent : palette.line).setStroke()
                box.lineWidth = focused ? 2 : node.id == current ? 1.5 : 1
                box.stroke()
                let text = node.title + (node.id == current ? "（当前）" : "")
                (text as NSString).draw(in: node.rect.insetBy(dx: 12, dy: 18), withAttributes: textAttributes)
            }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let index = layoutData.nodes.firstIndex(where: { $0.rect.contains(point) }) else { return }
            window?.makeFirstResponder(self)
            select(index)
            if event.clickCount == 2 { open(layoutData.nodes[index].id) }
        }

        override func keyDown(with event: NSEvent) {
            guard !layoutData.nodes.isEmpty else { return }
            switch event.keyCode {
            case 36: open(layoutData.nodes[selected].id)
            case 125: select(min(selected + 1, layoutData.nodes.count - 1))
            case 126: select(max(selected - 1, 0))
            default: super.keyDown(with: event)
            }
        }

        override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
        override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

        private func select(_ next: Int) {
            setNeedsDisplay(layoutData.nodes[selected].rect.insetBy(dx: -2, dy: -2))
            selected = next
            setNeedsDisplay(layoutData.nodes[next].rect.insetBy(dx: -2, dy: -2))
            scrollToVisible(layoutData.nodes[next].rect)
        }
    }
}
