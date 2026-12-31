import AppKit

@MainActor final class AIBookmarkShelf: NSView {
    private let button = AIBookmarkButton(frame: .zero)
    private var panel: AIBookmarkPanel?
    private var monitor: Any?
    private var conversation: AIConversation?
    private var liveTurn: String?
    private var sort = "document"
    private var palette = Palette(dark: true)
    weak var workspace: AIWorkspaceView?
    var onOpen: ((AIBookmark) -> Void)?
    var onEdit: ((AIBookmarkAction) -> Void)?
    var keyboardButton: NSButton { button }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        isHidden = true
        button.cancel = { [weak self] in self?.dismiss() }
        button.target = self
        button.action = #selector(toggle)
        button.fire = { [weak self] in self?.toggle() }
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
        button.isHidden = isHidden
        if previous?.id != value?.id {
            dismiss()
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
        button.applyTheme(palette)
        panel?.applyTheme(palette)
    }

    func open(focus: Bool) {
        guard !isHidden else { return }
        let panel = panel ?? makePanel()
        panel.closeOrder()
        panel.clearSearch()
        refresh()
        if panel.isHidden {
            panel.isHidden = false
            position()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                if isHiddenOrHasHiddenAncestor { dismiss(); return event }
                if event.type == .keyDown {
                    if event.keyCode == 53, AIWorkspaceView.focused(in: window) === workspace {
                        dismiss(focusBall: true)
                        return nil
                    }
                } else {
                    let point = convert(event.locationInWindow, from: nil)
                    // The shelf starts below the navigation bar. Observe its whole pane
                    // before forwarding the original press to the newly targeted control.
                    if let workspace, workspace.bounds.contains(workspace.convert(event.locationInWindow, from: nil)),
                       !button.bounds.contains(button.convert(point, from: self)), !panel.frame.contains(point) {
                        if panel.containsFocus(window.firstResponder) { window.makeFirstResponder(nil) }
                        dismiss()
                    }
                }
                return event
            }
        }
        if focus { panel.focusSearch() }
    }

    func dismiss(focusBall: Bool = false) {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        panel?.closeOrder()
        panel?.isHidden = true
        if focusBall { window?.makeFirstResponder(button) }
    }

    func moveFocusInPanel(reverse: Bool, reader: NSView) -> Bool {
        guard let panel, !panel.isHidden else { return false }
        if !reverse {
            if window?.firstResponder === button { return panel.enterSearch() }
            if panel.canLeaveOrder { return window?.makeFirstResponder(reader) == true }
        }
        return panel.moveFocusFromOrder(reverse:reverse) || panel.traverseList(reverse:reverse, reader:reader)
    }

    @objc private func toggle() {
        if panel?.isHidden == false { dismiss() }
        else { open(focus: false) }
    }

    private func makePanel() -> AIBookmarkPanel {
        let view = AIBookmarkPanel(frame: .zero)
        view.isHidden = true
        view.applyTheme(palette)
        view.onOpen = { [weak self] bookmark in
            guard let self else { return }
            dismiss()
            let owner = window
            let responder = owner?.firstResponder
            onOpen?(bookmark)
            Task { @MainActor [weak self, weak owner] in
                guard let self, let owner, self.window === owner, let panel, panel.isHidden,
                      owner.firstResponder === responder || panel.containsFocus(owner.firstResponder) else { return }
                owner.makeFirstResponder(nil)
            }
        }
        view.onEscape = { [weak self] in self?.dismiss(focusBall: true) }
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

    private func position() {
        guard let panel, !panel.isHidden else { return }
        let width = max(0, min(360, bounds.width - 8))
        let height = max(0, min(panel.contentHeight, bounds.height - 8))
        let trailing = convert(button.bounds, from: button).maxX
        panel.frame = NSRect(x: max(4, min(bounds.width - 4, trailing) - width),
                             y: 4, width: width, height: height)
    }
}

@MainActor private final class AIBookmarkButton: ActionButton, AIItemsFocusable {
    var cancel: (() -> Void)?
    var keyboardFocus = false { didSet { needsDisplay = true } }
    private var focusInk = NSColor.labelColor
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        keyboardFocus = false
        return true
    }
    override var handlesKeyboardActivation: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        bezelStyle = .inline
        toolTip = "书签与跳转 · ⌘G"
        setAccessibilityLabel("书签与跳转")
        setAccessibilityIdentifier("TeXeed.AIBookmarkBall")
        wantsLayer = true
        focusRingType = .none
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { isEnabled }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func applyTheme(_ palette: Palette) {
        focusInk = palette.chatInk
        contentTintColor = palette.chatMuted
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let stroke: CGFloat = 1.4
        let scale = (16 - stroke) / 13
        let vertical = isFlipped ? scale : -scale
        let top = bounds.midY - 6.5 * vertical
        let bottom = bounds.midY + 6.5 * vertical
        let left = bounds.midX - 5 * scale
        let right = bounds.midX + 5 * scale
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: left, y: top))
        mark.line(to: NSPoint(x: right, y: top))
        mark.line(to: NSPoint(x: right, y: bottom))
        mark.line(to: NSPoint(x: bounds.midX, y: bottom - 3 * vertical))
        mark.line(to: NSPoint(x: left, y: bottom))
        mark.close()
        mark.lineWidth = stroke
        mark.lineJoinStyle = .round
        (contentTintColor ?? NSColor.labelColor).setStroke()
        mark.stroke()
        if keyboardFocus, let context = NSGraphicsContext.current?.cgContext {
            drawKeyboardFocus(in:context, color:focusInk)
        }
    }

    override func mouseDown(with event: NSEvent) {
        keyboardFocus = false
        guard let window, isEnabled else { return }
        // Keep the composer as first responder when toggled with a pointer.
        window.trackEvents(matching: [.leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { event, stop in
            stop.pointee = true
            if let event, bounds.contains(convert(event.locationInWindow, from: nil)) { fire?() }
            else { cancel?() }
        }
    }
}
