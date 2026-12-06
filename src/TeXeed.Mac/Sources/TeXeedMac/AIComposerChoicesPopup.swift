import AppKit

/// AI popups share the owned window and row pool, but not focus or layout policy.
@MainActor final class AIComposerChoicesPopup {
    struct ReadingLayout {
        let width: CGFloat
        let captionHeight: CGFloat
        let centered: Bool
    }
    static let rowHeight: CGFloat = 27.29
    private static let maxHeight: CGFloat = 320
    private let font = NSFont.systemFont(ofSize: 13)
    private let list = ChoiceList()
    private let scroll = NSScrollView()
    private let surface = NSView()
    private let rail = AIStableScrollRail()
    private var panel: ChoicesPanel?
    private weak var anchor: NSView?
    private weak var readingReturnFocus: NSResponder?
    private weak var workspace: AIWorkspaceView?
    private var entries: [AIComposerChoice] = []
    private var rows: [Int: ChoiceRow] = [:]
    private var recycled: [ChoiceRow] = []
    private var visibleRows: Range<Int> = 0..<0
    private var selected: Int?
    private var highlighted: Int?
    private var focused: Int?
    private var pressed: Int?
    private var commit: ((String) -> Void)?
    private var eventMonitor: Any?
    private var notifications: [NSObjectProtocol] = []
    private var swallowsRelease: NSEvent.EventType?
    private var layoutPending = false
    private var generation = UUID()
    private var palette = Palette(dark: true)
    private var idealWidth: CGFloat = 0
    private var lastScroll: CGFloat?
    private var openedFromMouse = false
    private var isCommandMenu = false
    private var readingLayout: ReadingLayout?
    private var isReadingMenu: Bool { readingLayout != nil }
    private var menuPoint: NSPoint?
    private var rowOffsets: [CGFloat] = []
    private var documentHeight: CGFloat = 0
    private var rowHeight: CGFloat { readingLayout.map { $0.captionHeight + 10 } ?? (isCommandMenu ? 25.24 : Self.rowHeight) }
    private var margin: CGFloat { isCommandMenu ? 4 : 0 }

    var isOpen: Bool { panel?.parent != nil }
    var isShowingOptions: Bool { isOpen && isCommandMenu && !isReadingMenu }
    func anchors(to view: NSView) -> Bool { isOpen && anchor === view }

    private func build() {
        guard panel == nil else { return }
        let panel = ChoicesPanel()
        self.panel = panel
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 5
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.setAccessibilityIdentifier("TeXeed.AI.ChoicesSurface")
        panel.contentView = surface
        surface.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -1),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -1)
        ])
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.verticalScroller = rail
        scroll.autohidesScrollers = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        rail.onDragTo = { [weak self] fraction in
            guard let self else { return }
            let extent = max(0, list.frame.height - scroll.contentView.bounds.height)
            scrollTo(extent * fraction)
        }
        rail.onPage = { [weak self] direction in
            guard let self else { return }
            scrollTo(scroll.contentView.bounds.minY + CGFloat(direction) * scroll.contentView.bounds.height)
        }
        list.setAccessibilityIdentifier("TeXeed.AI.ChoicesList")
        list.setAccessibilityRole(.list)
        list.setAccessibilityElement(true)
        scroll.documentView = list
    }

    func show(_ choices: [AIComposerChoice], selectedID: String?, anchor: NSView,
              workspace: AIWorkspaceView, openedFromMouse: Bool, commandPoint: NSPoint? = nil,
              readingLayout: ReadingLayout? = nil,
              select: @escaping (String) -> Void) {
        guard !choices.isEmpty, let owner = anchor.window, owner.isVisible, !anchor.isHiddenOrHasHiddenAncestor else { return }
        if readingLayout == nil && isOpen && self.anchor === anchor { close(); return }
        close()
        build()
        guard let panel else { return }
        entries = choices
        self.anchor = anchor
        self.workspace = workspace
        self.openedFromMouse = openedFromMouse
        menuPoint = commandPoint
        isCommandMenu = commandPoint != nil
        self.readingLayout = readingLayout
        readingReturnFocus = isReadingMenu ? owner.firstResponder : nil
        panel.setAccessibilityIdentifier(isReadingMenu ? "TeXeed.AI.ReadingMenuPopup" :
            isCommandMenu ? "TeXeed.AI.OptionsPopup" : "TeXeed.AI.ChoicesPopup")
        list.setAccessibilityRole(isCommandMenu ? .menu : .list)
        var offset = margin
        rowOffsets = choices.enumerated().map { index, option in
            if isCommandMenu && index > 0 && option.startsGroup { offset += 5 }
            defer { offset += rowHeight }
            return offset
        }
        documentHeight = offset + margin
        list.separators = choices.indices.compactMap { index in
            isCommandMenu && index > 0 && choices[index].startsGroup ? rowOffsets[index] - 3 : nil
        }
        commit = select
        selected = choices.firstIndex { $0.id == selectedID }
        highlighted = isCommandMenu ? nil : selected ?? 0
        generation = UUID()
        if let readingLayout {
            idealWidth = readingLayout.width
        } else {
            idealWidth = isCommandMenu ? 154 : choices.reduce(CGFloat.zero) { widest, item in
                max(widest, (item.label as NSString).size(withAttributes: [.font: font]).width)
            } + 18
        }
        panel.alphaValue = owner.alphaValue
        updateTheme(dark: workspace.darkReadingTheme)
        position(panel: panel, owner: owner, anchor: anchor)
        scrollTo(0)
        if !isReadingMenu { owner.makeFirstResponder(anchor) }
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        if NSApp.isActive && owner.isKeyWindow { panel.makeKey() }
        if let highlighted { focusRow(highlighted, scrollIntoView: true) }
        else { panel.makeFirstResponder(list) }
        monitor(owner: owner, panel: panel)
    }

    func updateTheme(dark: Bool) {
        palette = Palette(dark: dark)
        surface.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        surface.layer?.backgroundColor = palette.editor.cgColor
        surface.layer?.borderColor = (isCommandMenu ? palette.practiceGuide : palette.line).cgColor
        rail.applyTheme(dark: dark)
        for row in rows.keys {
            updateRow(row)
        }
    }

    func close(restoreAnchor: Bool = true, swallowing: NSEvent.EventType? = nil) {
        guard let panel, let owner = panel.parent else {
            if swallowing == nil { clearMonitor() }
            return
        }
        let returnKey = panel.isKeyWindow && NSApp.isActive
        let button = anchor
        let returnFocus = readingReturnFocus
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications.removeAll(keepingCapacity: true)
        swallowsRelease = swallowing
        if swallowing == nil { clearMonitor() }
        owner.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.makeFirstResponder(nil)
        if returnKey { owner.makeKey() }
        if restoreAnchor {
            if let view = returnFocus as? NSView, view.window === owner, !view.isHiddenOrHasHiddenAncestor {
                owner.makeFirstResponder(view)
            } else if let button, button.window === owner, !button.isHiddenOrHasHiddenAncestor {
                owner.makeFirstResponder(button)
            }
        }
        anchor = nil
        readingReturnFocus = nil
        workspace = nil
        pressed = nil
        selected = nil
        highlighted = nil
        focused = nil
        for row in rows.values { recycle(row) }
        rows.removeAll(keepingCapacity: true)
        visibleRows = 0..<0
        list.setAccessibilityChildren([])
        entries.removeAll(keepingCapacity: true)
        rowOffsets.removeAll(keepingCapacity: true)
        commit = nil
        rail.isEnabled = false
        lastScroll = nil
    }

    private func position(panel: ChoicesPanel, owner: NSWindow, anchor: NSView) {
        let button = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let hostScreen = menuPoint.flatMap { pointer in NSScreen.screens.first { $0.frame.contains(pointer) } }
            ?? owner.screen ?? NSScreen.screens.first { $0.frame.intersects(button) }
        let available = hostScreen.flatMap { menuPoint != nil || $0.visibleFrame.intersects(button) ? $0.visibleFrame : nil }
        let idealHeight = min(isCommandMenu ? 570 : Self.maxHeight, 2 + documentHeight)
        let lowerEdge = menuPoint?.y ?? button.minY, upperEdge = menuPoint?.y ?? button.maxY
        let leading = menuPoint?.x ?? button.minX
        let below = available.map { max(0, lowerEdge - $0.minY) } ?? idealHeight
        let above = available.map { max(0, $0.maxY - upperEdge) } ?? idealHeight
        let opensBelow = below >= idealHeight || below >= above
        let height = isReadingMenu ? min(idealHeight, available?.height ?? idealHeight)
            : min(idealHeight, max(rowHeight + 2, opensBelow ? below : above))
        let overflows = 2 + documentHeight > height
        let desiredWidth = max(isCommandMenu ? 0 : button.width, idealWidth + (overflows ? AIStableScrollRail.width : 0))
        let width = min(desiredWidth, available?.width ?? desiredWidth)
        var x = leading
        var bottom = opensBelow ? lowerEdge - height : upperEdge
        if let readingLayout {
            if readingLayout.centered {
                x -= width / 2
                bottom = lowerEdge - height / 2
            } else {
                if let available, leading + width > available.maxX { x -= width }
                bottom = below >= height ? lowerEdge - height : upperEdge
            }
        }
        if let available {
            x = max(available.minX, min(x, available.maxX - width))
            if isReadingMenu { bottom = max(available.minY, min(bottom, available.maxY - height)) }
        }
        let frame = NSRect(x: x, y: bottom, width: width, height: height)
        scroll.hasVerticalScroller = overflows
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        surface.layoutSubtreeIfNeeded()
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentView.bounds.width, height: documentHeight)
        layoutRows()
    }

    private func schedulePosition() {
        guard isOpen, !layoutPending else { return }
        layoutPending = true
        let current = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            layoutPending = false
            guard generation == current, let panel, let owner = panel.parent,
                  let anchor, anchor.window === owner, !anchor.isHiddenOrHasHiddenAncestor else { return }
            position(panel: panel, owner: owner, anchor: anchor)
        }
    }

    private func monitor(owner: NSWindow, panel: NSWindow) {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: AnyObject, _ run: @escaping @MainActor () -> Void) {
            notifications.append(center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { run() }
            })
        }
        observe(NSApplication.didResignActiveNotification, NSApp) { [weak self] in self?.close(restoreAnchor: false) }
        observe(NSWindow.willCloseNotification, owner) { [weak self] in self?.close(restoreAnchor: false) }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
            observe(name, owner) { [weak self] in self?.schedulePosition() }
        }
        if let anchor {
            var item: NSView? = anchor
            while let view = item {
                view.postsFrameChangedNotifications = true
                observe(NSView.frameDidChangeNotification, view) { [weak self] in self?.schedulePosition() }
                if view === workspace { break }
                item = view.superview
            }
        }
        for window in [owner, panel] {
            observe(NSWindow.didResignKeyNotification, window) { [weak self] in self?.checkKey() }
        }
        observe(NSView.boundsDidChangeNotification, scroll.contentView) { [weak self] in
            guard let self, isOpen else { return }
            let offset = scroll.contentView.bounds.minY
            if let lastScroll, lastScroll != offset { rail.noteMovement() }
            lastScroll = offset
            layoutRows()
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
        ]) { [weak self] event in
            guard let self else { return event }
            return route(event) ? nil : event
        }
    }

    private func clearMonitor() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        swallowsRelease = nil
    }

    private func checkKey() {
        let current = generation
        Task { @MainActor [weak self] in
            guard let self, generation == current, let panel, let owner = panel.parent else { return }
            if NSApp.keyWindow !== panel && NSApp.keyWindow !== owner { close(restoreAnchor: false) }
        }
    }

    private func pointRow(_ event: NSEvent) -> Int? {
        let point = list.convert(event.locationInWindow, from: nil)
        guard scroll.contentView.bounds.contains(point), list.bounds.contains(point) else { return nil }
        if isCommandMenu { return entries.indices.first { rowFrame($0).contains(point) } }
        let item = Int(point.y / Self.rowHeight)
        return entries.indices.contains(item) ? item : nil
    }

    private func route(_ event: NSEvent) -> Bool {
        if let release = swallowsRelease {
            if event.type == release { clearMonitor(); return true }
            if [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(event.type) { return true }
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) { clearMonitor() }
            return false
        }
        guard let panel, let owner = panel.parent else { return false }
        if event.type == .keyDown, event.window === owner || event.window === panel { return routeKey(event) }
        if event.type == .leftMouseUp, let row = pressed {
            pressed = nil
            if event.window === panel, pointRow(event) == row { accept(row) }
            return true
        }
        if event.window !== panel {
            if isCommandMenu { return routeOutsideCommandMenu(event, owner: owner) }
            let hitsAnchor = event.window === owner && anchor.map {
                $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
            } == true
            if !openedFromMouse, !hitsAnchor, event.window === owner,
               [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                close()
                if event.type == .leftMouseDown { focusTextUnderPointer(event, owner: owner) }
                return false
            }
            switch event.type {
            case .leftMouseDown: close(swallowing: .leftMouseUp)
            case .rightMouseDown: close(swallowing: .rightMouseUp)
            case .otherMouseDown: close(swallowing: .otherMouseUp)
            default: return false
            }
            return true
        }
        switch event.type {
        case .mouseMoved, .leftMouseDragged:
            if let row = pointRow(event) {
                if isCommandMenu && !entries[row].isAvailable { return pressed != nil }
                if isCommandMenu && focused != row { focusRow(row, scrollIntoView: false) }
                else { highlight(row) }
            }
            return pressed != nil
        case .leftMouseDown:
            guard let row = pointRow(event) else { return false } // Allow the scroll rail to handle input.
            if isCommandMenu && !entries[row].isAvailable { return true }
            pressed = row
            focusRow(row, scrollIntoView: false)
            return true
        default: return false
        }
    }

    private func routeOutsideCommandMenu(_ event: NSEvent, owner: NSWindow) -> Bool {
        let released: NSEvent.EventType
        switch event.type {
        case .leftMouseDown: released = .leftMouseUp
        case .rightMouseDown: released = .rightMouseUp
        case .otherMouseDown: released = .otherMouseUp
        default: return false
        }
        guard event.window === owner else { close(restoreAnchor: false); return false }
        if !isReadingMenu, let anchor, anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
            close(swallowing: released)
            return true
        }
        if !isReadingMenu, event.type == .leftMouseDown, let button = workspace?.composerItemsAnchor(at: event.locationInWindow) {
            close(restoreAnchor: false, swallowing: released)
            owner.makeFirstResponder(button)
            return true
        }
        if isReadingMenu, event.type == .leftMouseDown, let control = controlUnderPointer(event, owner: owner) {
            close(restoreAnchor: false, swallowing: released)
            owner.makeFirstResponder(control)
            return true
        }
        close()
        if event.type == .leftMouseDown { focusTextUnderPointer(event, owner: owner) }
        return false
    }

    private func focusTextUnderPointer(_ event: NSEvent, owner: NSWindow) {
        guard let root = owner.contentView else { return }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = root.hitTest(point)
        while let node = hit {
            if let text = node as? NSTextView, text.isSelectable { owner.makeFirstResponder(text); return }
            if node is NSControl { return }
            hit = node.superview
        }
    }

    private func controlUnderPointer(_ event: NSEvent, owner: NSWindow) -> NSControl? {
        guard let root = owner.contentView else { return nil }
        let point = root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = root.hitTest(point)
        while let node = hit {
            if let control = node as? NSControl, control.isEnabled, control is NSButton || control is NSPopUpButton {
                return control
            }
            hit = node.superview
        }
        return nil
    }

    private func routeKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if isCommandMenu {
            switch event.keyCode {
            case 53: close()
            case 36, 76:
                if !event.isARepeat, let highlighted { accept(highlighted) }
            case 49, 123, 124: break
            case 48, 125, 126:
                let step = event.keyCode == 126 || event.keyCode == 48 && flags.contains(.shift) ? -1 : 1
                let current = focused ?? (step > 0 ? -1 : 0)
                for distance in 1...entries.count {
                    let index = (current + step * distance + entries.count) % entries.count
                    if entries[index].isAvailable { focusRow(index, scrollIntoView: true); break }
                }
            case 0...127 where flags == .control || flags == .command:
                let key = event.charactersIgnoringModifiers?.uppercased() ?? ""
                if let index = entries.firstIndex(where: { $0.shortcut == "Ctrl+" + key && $0.isAvailable }) {
                    accept(index)
                } else { return false }
            default: return false
            }
            return true
        }
        let item = highlighted ?? 0
        let current = focused ?? item
        switch event.keyCode {
        case 53: close()
        case 36, 76:
            if !event.isARepeat { accept(item) }
        case 49: return true
        case 48:
            let step = flags.contains(.shift) ? -1 : 1
            focusRow((current + step + entries.count) % entries.count, scrollIntoView: true, updateHighlight: false)
        case 125, 126:
            if flags == .option { accept(item) }
            else { focusRow(current + (event.keyCode == 125 ? 1 : -1), scrollIntoView: true) }
        case 115, 119: focusRow(event.keyCode == 115 ? 0 : entries.count - 1, scrollIntoView: true)
        case 116, 121:
            let page = max(1, Int(scroll.contentView.bounds.height / Self.rowHeight))
            focusRow(current + (event.keyCode == 121 ? page : -page), scrollIntoView: true)
        case 118: accept(item)
        default: return false
        }
        return true
    }

    private func scrollTo(_ y: CGFloat) {
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
        layoutRows()
    }

    private func highlight(_ index: Int) {
        if highlighted == index { return }
        let old = highlighted
        highlighted = index
        if let old { updateRow(old) }
        updateRow(index)
    }

    private func focusRow(_ index: Int, scrollIntoView: Bool, updateHighlight: Bool = true) {
        guard !entries.isEmpty else { return }
        let row = min(entries.count - 1, max(0, index))
        focused = row
        if updateHighlight { highlight(row) }
        if scrollIntoView {
            let view = scroll.contentView.bounds
            let target = rowFrame(row)
            if target.minY < view.minY { scrollTo(target.minY) }
            else if target.maxY > view.maxY { scrollTo(target.maxY - view.height) }
        }
        layoutRows()
        if let view = rows[row] { panel?.makeFirstResponder(view) }
    }

    private func accept(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        let chosen = entries[index], action = commit
        close()
        if chosen.isAvailable { action?(chosen.id) }
    }

    private func rowFrame(_ index: Int) -> NSRect {
        NSRect(x: margin, y: rowOffsets[index], width: max(0, list.bounds.width - 2 * margin), height: rowHeight)
    }

    private func layoutRows() {
        guard !entries.isEmpty else { return }
        let view = scroll.contentView.bounds
        let first = isCommandMenu ? entries.indices.first { rowFrame($0).maxY > view.minY } ?? entries.count
            : min(entries.count, max(0, Int(floor(view.minY / Self.rowHeight))))
        let end = isCommandMenu ? entries.indices.first { rowFrame($0).minY >= view.maxY } ?? entries.count
            : min(entries.count, max(first, Int(ceil(view.maxY / Self.rowHeight))))
        let range = first..<end
        // An offscreen focus row stays mounted while the pointer scrolls the list.
        for index in Array(rows.keys) where !range.contains(index) && index != focused {
            if let row = rows.removeValue(forKey: index) { recycle(row) }
        }
        for index in range {
            if rows[index] == nil {
                let row = recycled.popLast() ?? ChoiceRow()
                rows[index] = row
                let prefix = isReadingMenu ? "TeXeed.AI.ReadingCommand." :
                    isCommandMenu ? "TeXeed.AI.Option." : "TeXeed.AI.Choice."
                row.setAccessibilityIdentifier(prefix + entries[index].id)
                row.activate = { [weak self] in self?.accept(index) }
                updateRow(index)
                list.addSubview(row)
            }
            if let row = rows[index] {
                let frame = rowFrame(index)
                if row.frame != frame { row.frame = frame }
            }
        }
        if visibleRows != range {
            visibleRows = range
            list.setAccessibilityChildren(range.compactMap { rows[$0] })
        }
    }

    private func recycle(_ row: ChoiceRow) {
        row.removeFromSuperview()
        row.activate = nil
        recycled.append(row)
    }

    private func updateRow(_ row: Int) {
        guard entries.indices.contains(row), let view = rows[row] else { return }
        view.apply(entries[row], selected: selected == row, highlighted: highlighted == row, palette: palette,
                   isCommand: isCommandMenu, readingCaptionHeight: readingLayout?.captionHeight)
    }

    private final class ChoiceList: NSView {
        var separators: [CGFloat] = [] { didSet { if oldValue != separators { needsDisplay = true } } }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard !separators.isEmpty else { return }
            NSColor(srgbRed: 215 / 255, green: 215 / 255, blue: 215 / 255, alpha: 1).setFill()
            for y in separators {
                let line = NSRect(x: 34, y: y, width: max(0, bounds.width - 38), height: 1)
                if line.intersects(dirtyRect) { line.fill() }
            }
        }
    }

    private final class ChoicesPanel: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isReleasedWhenClosed = false
            isMovable = false
            becomesKeyOnlyIfNeeded = true
            acceptsMouseMovedEvents = true
            animationBehavior = .none
            setAccessibilityIdentifier("TeXeed.AI.ChoicesPopup")
        }
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private final class ChoiceRow: NSView {
        private let caption = NSTextField(labelWithString: "")
        private var leading: NSLayoutConstraint!
        private var height: NSLayoutConstraint!
        private var trailing: NSLayoutConstraint!
        private var gesture: NSTextField?
        private var gestureWidth: NSLayoutConstraint?
        private var gestureHeight: NSLayoutConstraint?
        private var command = false
        var activate: (() -> Void)?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            caption.font = .systemFont(ofSize: 13)
            caption.lineBreakMode = .byTruncatingTail
            caption.maximumNumberOfLines = 1
            caption.setAccessibilityElement(false)
            caption.translatesAutoresizingMaskIntoConstraints = false
            addSubview(caption)
            leading = caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
            height = caption.heightAnchor.constraint(equalToConstant: 17.29)
            trailing = caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
            NSLayoutConstraint.activate([
                leading, trailing,
                caption.centerYAnchor.constraint(equalTo: centerYAnchor),
                height
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.row)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }

        func apply(_ item: AIComposerChoice, selected: Bool, highlighted: Bool, palette: Palette,
                   isCommand: Bool, readingCaptionHeight: CGFloat?) {
            let label = item.label
            if caption.stringValue != label {
                caption.stringValue = label
                setAccessibilityLabel(label)
            }
            if command != isCommand {
                command = isCommand
                leading.constant = isCommand ? 28 : 8
                caption.font = .systemFont(ofSize: isCommand ? 12 : 13)
                setAccessibilityRole(isCommand ? .menuItem : .row)
            }
            height.constant = readingCaptionHeight ?? (isCommand ? 15.24 : 17.29)
            toolTip = isCommand ? item.help : label
            if isCommand {
                let key = item.shortcut ?? ""
                if !key.isEmpty {
                    let hint = gesture ?? makeGesture()
                    if hint.stringValue != key { hint.stringValue = key }
                    hint.textColor = readingCaptionHeight == nil ? palette.muted : palette.practiceMuted
                    hint.isHidden = false
                    let width: CGFloat = key == "Ctrl+A" ? 37.6167 : 37.2
                    gestureWidth?.constant = width
                    gestureHeight?.constant = readingCaptionHeight ?? 15.24
                    if trailing.constant != -32 - width { trailing.constant = -32 - width }
                } else {
                    gesture?.isHidden = true
                    if trailing.constant != -32 { trailing.constant = -32 }
                }
                setAccessibilityEnabled(item.isAvailable)
                alphaValue = item.isAvailable ? 1 : 0.4
            } else {
                gesture?.isHidden = true
                if trailing.constant != -8 { trailing.constant = -8 }
                setAccessibilityEnabled(true)
                alphaValue = 1
            }
            setAccessibilitySelected(selected)
            caption.textColor = selected ? palette.accent : readingCaptionHeight == nil ? palette.ink : palette.practiceInk
            layer?.backgroundColor = highlighted ? palette.composerChoiceHover.cgColor : NSColor.clear.cgColor
        }

        private func makeGesture() -> NSTextField {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            label.maximumNumberOfLines = 1
            label.setAccessibilityElement(false)
            label.setAccessibilityIdentifier("TeXeed.AI.MenuShortcut")
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            let width = label.widthAnchor.constraint(equalToConstant: 37.2)
            let height = label.heightAnchor.constraint(equalToConstant: 15.24)
            gestureWidth = width
            gestureHeight = height
            NSLayoutConstraint.activate([
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                width, height
            ])
            gesture = label
            return label
        }

        override func accessibilityPerformPress() -> Bool { activate?(); return true }
    }
}
