import AppKit

@MainActor final class AIBookmarkShelf: NSView {
    private static let ballSize: CGFloat = 36
    private let ball = AIBookmarkBall(frame: .zero)
    private var panel: AIBookmarkPanel?
    private var monitor: Any?
    private var conversation: AIConversation?
    private var liveTurn: String?
    private var ballOrigin: NSPoint?
    private var sort = "document"
    private var palette = Palette(dark: true)
    var onOpen: ((AIBookmark) -> Void)?
    var onEdit: ((AIBookmarkAction) -> Void)?
    var keyboardButton: NSButton { ball }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        ball.target = self
        ball.action = #selector(toggleFromKeyboard)
        ball.onClick = { [weak self] in self?.toggle(focus: false) }
        ball.onDrag = { [weak self] delta, ended in self?.dragBall(delta, ended: ended) }
        addSubview(ball)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        position()
    }

    func update(_ value: AIConversation?, liveTurn: String?) {
        let previous = conversation
        let movedLiveTurn = self.liveTurn != liveTurn
        conversation = value
        self.liveTurn = liveTurn
        isHidden = value == nil
        if previous?.id != value?.id {
            dismiss()
            ballOrigin = nil
            needsLayout = true
        }
        if previous?.id != value?.id || previous?.bookmarkSort != value?.bookmarkSort {
            sort = value?.bookmarkSort == "alphabetical" ? "alphabetical" : "document"
        }
        if panel?.isHidden == false,
           movedLiveTurn || previous?.bookmarks != value?.bookmarks ||
           previous?.bookmarkSort != value?.bookmarkSort || previous?.turns != value?.turns {
            refresh()
        }
    }

    func applyTheme(_ palette: Palette) {
        self.palette = palette
        ball.applyTheme(palette)
        panel?.applyTheme(palette)
    }

    func open(focus: Bool) {
        guard !isHidden else { return }
        let panel = panel ?? makePanel()
        if panel.isHidden {
            panel.clearSearch()
            refresh()
            panel.isHidden = false
            position()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                if isHiddenOrHasHiddenAncestor { dismiss(); return event }
                if event.type == .keyDown {
                    if event.keyCode == 53 {
                        dismiss(focusBall: true)
                        return nil
                    }
                } else {
                    let point = convert(event.locationInWindow, from: nil)
                    if !ball.frame.contains(point), !panel.frame.contains(point) { dismiss() }
                }
                return event
            }
        }
        if focus { panel.focusSearch() }
    }

    func dismiss(focusBall: Bool = false) {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        panel?.isHidden = true
        if focusBall { window?.makeFirstResponder(ball) }
    }

    @objc private func toggleFromKeyboard() { toggle(focus: true) }

    private func toggle(focus: Bool) {
        if panel?.isHidden == false { dismiss() }
        else { open(focus: focus) }
    }

    private func makePanel() -> AIBookmarkPanel {
        let view = AIBookmarkPanel(frame: .zero)
        view.isHidden = true
        view.applyTheme(palette)
        view.onOpen = { [weak self] bookmark in
            guard let self else { return }
            dismiss()
            onOpen?(bookmark)
        }
        view.onRemove = { [weak self] id in self?.onEdit?(.remove(id)) }
        view.onSort = { [weak self] order in
            guard let self, sort != order else { return }
            sort = order
            refresh()
            onEdit?(.sort(order))
        }
        view.onLayoutChange = { [weak self] in self?.position() }
        addSubview(view)
        panel = view
        return view
    }

    private func refresh() {
        guard let panel, let conversation else { return }
        panel.update(documentBookmarks(conversation), sort: sort)
    }

    private func documentBookmarks(_ conversation: AIConversation) -> [AIBookmark] {
        var positions = [String: (turn: Int, segments: [String: Int])]()
        for (index, turn) in conversation.turns.enumerated() {
            var segments = [String: Int]()
            for (ordinal, segment) in turn.segments.enumerated() where segment.kind != "activity" {
                if segments[segment.id] == nil { segments[segment.id] = ordinal }
            }
            positions[turn.id] = (index, segments)
        }
        if let liveTurn, positions[liveTurn] == nil { positions[liveTurn] = (conversation.turns.count, [:]) }
        let ordered = (conversation.bookmarks ?? []).enumerated().compactMap { index, bookmark -> (AIBookmark, Int, Int, Int, Int)? in
            guard let anchor = bookmark.anchor, !bookmark.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let row = positions[anchor.turnId] else { return nil }
            let segment: Int
            if anchor.segmentId.hasPrefix("@question:"),
               let question = Int(anchor.segmentId.dropFirst("@question:".count)), (0...1).contains(question) {
                segment = question - 2
            } else if let value = row.segments[anchor.segmentId] { segment = value }
            else { return nil }
            let offset = anchor.textOffset.flatMap { $0 >= 0 ? $0 : nil } ?? anchor.offset
            return (bookmark, row.turn, segment, offset, index)
        }.sorted {
            ($0.1, $0.2, $0.3, $0.4) < ($1.1, $1.2, $1.3, $1.4)
        }.map { $0.0 }
        guard sort == "alphabetical" else { return ordered }
        return ordered.enumerated().sorted {
            switch $0.element.label.localizedCaseInsensitiveCompare($1.element.label) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            default: return $0.offset < $1.offset
            }
        }.map(\.element)
    }

    private var travel: NSSize {
        NSSize(width: max(0, bounds.width - Self.ballSize), height: max(0, bounds.height - Self.ballSize))
    }

    private func position() {
        guard bounds.width > 0, bounds.height > 0, let conversation else { return }
        let travel = self.travel
        let origin = ballOrigin ?? NSPoint(x: travel.width * min(1, max(0, conversation.bookmarkBallX ?? 0.98)),
                                           y: travel.height * min(1, max(0, conversation.bookmarkBallY ?? 0.45)))
        let point = NSPoint(x: min(travel.width, max(0, origin.x)), y: min(travel.height, max(0, origin.y)))
        ballOrigin = point
        ball.frame = NSRect(origin: point, size: NSSize(width: Self.ballSize, height: Self.ballSize))
        guard let panel, !panel.isHidden else { return }
        let width = max(0, min(360, bounds.width - 8))
        let height = max(0, min(panel.contentHeight, bounds.height - 8))
        let left = point.x - width - 8
        let x = left >= 4 ? left : min(ball.frame.maxX + 8, max(4, bounds.width - width - 4))
        panel.frame = NSRect(x: max(0, x), y: min(point.y, max(0, bounds.height - height)), width: width, height: height)
    }

    private var dragOrigin: NSPoint?

    private func dragBall(_ delta: NSPoint, ended: Bool) {
        let start = dragOrigin ?? ball.frame.origin
        dragOrigin = ended ? nil : start
        dismiss()
        ballOrigin = NSPoint(x: start.x + delta.x, y: start.y + delta.y)
        position()
        if ended, let ballOrigin {
            let travel = self.travel
            onEdit?(.move(.init(x: travel.width > 0 ? ballOrigin.x / travel.width : 0,
                                y: travel.height > 0 ? ballOrigin.y / travel.height : 0)))
        }
    }
}

@MainActor private final class AIBookmarkBall: NSButton {
    var onClick: (() -> Void)?
    var onDrag: ((NSPoint, Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        image = NSImage(systemSymbolName: "bookmark", accessibilityDescription: "书签与跳转")?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .inline
        toolTip = "书签与跳转 · ⌘G"
        setAccessibilityLabel("书签与跳转")
        setAccessibilityIdentifier("TeXeed.AIBookmarkBall")
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func applyTheme(_ palette: Palette) {
        layer?.backgroundColor = palette.sidebar.cgColor
        layer?.borderColor = palette.line.cgColor
        contentTintColor = palette.muted
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let start = event.locationInWindow
        var moved = false
        window.trackEvents(matching: [.leftMouseUp, .leftMouseDragged], timeout: .greatestFiniteMagnitude,
                           mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            let point = next.locationInWindow
            let delta = NSPoint(x: point.x - start.x, y: start.y - point.y)
            if next.type == .leftMouseUp {
                stop.pointee = true
                if moved { onDrag?(delta, true) }
                else if bounds.contains(convert(point, from: nil)) { onClick?() }
            } else if moved || abs(delta.x) >= 4 || abs(delta.y) >= 4 {
                moved = true
                onDrag?(delta, false)
            }
        }
    }
}
