import AppKit
import CoreText

/// AI popups share the owned window and row pool, but not focus or layout policy.
@MainActor final class AIComposerChoicesPopup {
    enum MenuTypography {
        case applicationMenu, textBox

        func baselineFromRowTop(captionHeight: CGFloat) -> CGFloat {
            switch self {
            case .applicationMenu: 17.1867 + (captionHeight - 15.24) / 2
            case .textBox: 16.9933
            }
        }
    }

    struct ReadingLayout {
        let width: CGFloat
        let captionHeight: CGFloat
        var centered = false
        var childAnchor: NSRect?
        var locked = false
        var standardEdit = false
        var typography: MenuTypography?
        var branchNavigation = false
        var takesFocusOnRow = false
        var hidesSourceSelection = false
        var routesKeysThroughOwnerUntilFocused = false
    }
    enum PickerStyle {
        case historyVersion, bookmarkOrder

        var fontSize: CGFloat { self == .bookmarkOrder ? 12 : 13 }
        var rowHeight: CGFloat { self == .bookmarkOrder ? 25.96 : AIComposerChoicesPopup.rowHeight }
    }
    nonisolated static let rowHeight: CGFloat = 27.29
    private static let maxHeight: CGFloat = 320
    private let font = NSFont.systemFont(ofSize: 13)
    private var measuredLabels: [String] = []
    private var measuredWidth: CGFloat = 0
    private let list = ChoiceList()
    private let scroll = ChoiceScrollView()
    private let surface = NSView()
    private var standardChrome: CALayer?
    private var standardRail: CAGradientLayer?
    private var scrollTop: NSLayoutConstraint?
    private var scrollLeading: NSLayoutConstraint?
    private var scrollBottom: NSLayoutConstraint?
    private var scrollTrailing: NSLayoutConstraint?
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
    private var cancel: (() -> Void)?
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
    private var pickerStyle: PickerStyle?
    private var composerPicker: Bool { !isCommandMenu && pickerStyle == nil && readingLayout == nil }
    private var logicalRows: Bool { composerPicker || historyVersionPicker }
    private var historyVersionPicker: Bool { pickerStyle == .historyVersion }
    private var readingLayout: ReadingLayout?
    private var isReadingMenu: Bool { readingLayout != nil }
    private var isBranchMenu: Bool { readingLayout?.branchNavigation == true }
    private var isAnnotationChild: Bool { isChildMenu && readingLayout?.typography == .applicationMenu }
    private var isChildMenu: Bool { readingLayout?.childAnchor != nil }
    private var isLockedMenu: Bool { readingLayout?.locked == true }
    private var isStandardEditMenu: Bool { readingLayout?.standardEdit == true }
    private var shadowInset: CGFloat { isStandardEditMenu ? 5 : 0 }
    private var submenu: AIComposerChoicesPopup?
    private var submenuIndex: Int?
    private var submenuRequest: Task<Void, Never>?
    private var menuPoint: NSPoint?
    private var rowOffsets: [CGFloat] = []
    private var documentHeight: CGFloat = 0
    private var rowHeight: CGFloat {
        if isStandardEditMenu { return 22 }
        return readingLayout.map { $0.captionHeight + ($0.locked ? 0 : 10) } ??
            (isCommandMenu ? 25.24 : pickerStyle?.rowHeight ?? Self.rowHeight)
    }
    private var margin: CGFloat { isBranchMenu ? 0 : isLockedMenu || isStandardEditMenu ? 2 : isChildMenu && !isAnnotationChild ? 3 : isCommandMenu ? 4 : 0 }

    var isOpen: Bool { panel?.parent != nil }
    var isShowingOptions: Bool { isOpen && isCommandMenu && !isReadingMenu }
    var isShowingBranches: Bool { isOpen && isBranchMenu }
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
        let bottom = scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -1)
        let trailing = scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -1)
        scrollBottom = bottom
        scrollTrailing = trailing
        let top = scroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 1)
        let leading = scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 1)
        scrollTop = top
        scrollLeading = leading
        NSLayoutConstraint.activate([top, bottom, leading, trailing])
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.scrollerStyle = .legacy
        scroll.verticalScroller = rail
        scroll.autohidesScrollers = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.moveRows = { [weak self] count in
            guard let self else { return }
            scrollToRow(firstRow + count)
        }
        rail.onDragTo = { [weak self] fraction in
            guard let self else { return }
            let extent = max(0, list.frame.height - scroll.contentView.bounds.height)
            if composerPicker { scrollToRow(Int((extent * fraction / rowHeight).rounded())) }
            else { scrollTo(extent * fraction) }
        }
        rail.onPage = { [weak self] direction in
            guard let self else { return }
            if composerPicker { scrollToRow(firstRow + direction * rowsPerPage) }
            else { scrollTo(scroll.contentView.bounds.minY + CGFloat(direction) * scroll.contentView.bounds.height) }
        }
        list.setAccessibilityIdentifier("TeXeed.AI.ChoicesList")
        list.setAccessibilityRole(.list)
        list.setAccessibilityElement(true)
        scroll.documentView = list
    }

    func show(_ choices: [AIComposerChoice], selectedID: String?, anchor: NSView,
              workspace: AIWorkspaceView, openedFromMouse: Bool, commandPoint: NSPoint? = nil,
              readingLayout: ReadingLayout? = nil, pickerStyle: PickerStyle? = nil, onCancel: (() -> Void)? = nil,
              select: @escaping (String) -> Void) {
        guard !choices.isEmpty || anchor is AIComposerKeyboardButton, let owner = anchor.window, owner.isVisible, !anchor.isHiddenOrHasHiddenAncestor else { return }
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
        scroll.usesListWheelStep = isBranchMenu
        self.pickerStyle = pickerStyle
        // A reading menu can keep its owner key until a row takes focus.
        panel.takesKeyboardFocus = !choices.isEmpty && pickerStyle == nil && !isBranchMenu && readingLayout?.takesFocusOnRow != true
        readingReturnFocus = isReadingMenu ? owner.firstResponder : nil
        panel.setAccessibilityIdentifier(isBranchMenu ? "TeXeed.AI.BranchChildrenPopup" :
            isChildMenu ? "TeXeed.AI.ReadingSubmenuPopup" : isReadingMenu ? "TeXeed.AI.ReadingMenuPopup" :
            isCommandMenu ? "TeXeed.AI.OptionsPopup" : historyVersionPicker ? "TeXeed.AI.HistoryVersions" :
            pickerStyle == .bookmarkOrder ? "TeXeed.AI.BookmarkSortChoices" : "TeXeed.AI.ChoicesPopup")
        list.setAccessibilityRole(isCommandMenu ? .menu : .list)
        var offset = margin
        rowOffsets = choices.enumerated().map { index, option in
            if isCommandMenu && index > 0 && option.startsGroup { offset += 5 }
            defer { offset += rowHeight }
            return offset
        }
        documentHeight = offset + margin + (isLockedMenu ? 5 : 0)
        list.separators = choices.indices.compactMap { index in
            isCommandMenu && index > 0 && choices[index].startsGroup ? rowOffsets[index] - 3 : nil
        }
        commit = select
        cancel = onCancel
        selected = choices.firstIndex { $0.id == selectedID }
        highlighted = isCommandMenu || choices.isEmpty ? nil : selected ?? 0
        generation = UUID()
        if let readingLayout {
            idealWidth = readingLayout.width
        } else if composerPicker {
            if !measuredLabels.elementsEqual(choices, by: { $0 == $1.label }) {
                measuredLabels = choices.map(\.label)
                measuredWidth = measuredLabels.reduce(CGFloat.zero) { max($0, AIBranchNavigationTypography.advance($1, size: 13)) }
            }
            idealWidth = measuredWidth + 18
        } else {
            idealWidth = isCommandMenu ? 154 : choices.reduce(CGFloat.zero) { widest, item in
                max(widest, (item.label as NSString).size(withAttributes: [.font: font]).width)
            } + 18
        }
        panel.alphaValue = owner.alphaValue
        updateTheme(dark: workspace.darkReadingTheme)
        position(panel: panel, owner: owner, anchor: anchor)
        if logicalRows { scrollToRow(selected ?? 0) }
        else { scrollTo(0) }
        if !isReadingMenu { owner.makeFirstResponder(anchor) }
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        if !isChildMenu && panel.takesKeyboardFocus && NSApp.isActive && owner.isKeyWindow { panel.makeKey() }
        if let highlighted { focusRow(highlighted, scrollIntoView: true) }
        else { panel.makeFirstResponder(list) }
        if !isChildMenu { monitor(owner: owner, panel: panel) }
    }

    func updateTheme(dark: Bool) {
        palette = Palette(dark: dark)
        surface.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let systemColors = isLockedMenu || isStandardEditMenu
        let fill = systemColors ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1) : palette.editor
        let border = systemColors ? NSColor(srgbRed: 0.584, green: 0.584, blue: 0.584, alpha: 1)
            : (isCommandMenu ? palette.practiceGuide : palette.line)
        surface.layer?.cornerRadius = systemColors || pickerStyle != nil || isBranchMenu ? 0 : 5
        surface.layer?.backgroundColor = (isStandardEditMenu ? NSColor.clear : fill).cgColor
        surface.layer?.borderColor = (isStandardEditMenu ? NSColor.clear : border).cgColor
        if isStandardEditMenu {
            let chrome = standardChrome ?? CALayer()
            if standardChrome == nil {
                chrome.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(),
                                  "borderColor": NSNull(), "hidden": NSNull()]
                chrome.borderWidth = 1
                chrome.shadowOpacity = 0.22
                chrome.shadowRadius = 2
                chrome.shadowOffset = CGSize(width: 2, height: -2)
                let rail = CAGradientLayer()
                rail.actions = ["bounds": NSNull(), "position": NSNull()]
                let fill = NSColor(srgbRed: 241 / 255, green: 241 / 255, blue: 241 / 255, alpha: 1).cgColor
                let divider = NSColor(srgbRed: 226 / 255, green: 227 / 255, blue: 227 / 255, alpha: 1).cgColor
                rail.colors = [fill, fill, divider, divider, NSColor.white.cgColor, NSColor.white.cgColor]
                rail.locations = [0, 0.9375, 0.9375, 0.96875, 0.96875, 1]
                rail.startPoint = CGPoint(x: 0, y: 0.5)
                rail.endPoint = CGPoint(x: 1, y: 0.5)
                chrome.addSublayer(rail)
                standardRail = rail
                surface.layer?.insertSublayer(chrome, at: 0)
                standardChrome = chrome
            }
            chrome.backgroundColor = fill.cgColor
            chrome.borderColor = border.cgColor
        }
        standardChrome?.isHidden = !isStandardEditMenu
        rail.applyTheme(dark: dark)
        if submenu?.isOpen == true { submenu?.updateTheme(dark: dark) }
        for row in rows.keys {
            updateRow(row)
        }
    }

    func close(restoreAnchor: Bool = true, swallowing: NSEvent.EventType? = nil) {
        dismissSubmenu()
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
        if readingLayout?.hidesSourceSelection == true {
            (returnFocus as? AIReadingTextView)?.setInactiveSelectionHidden(false)
        }
        if returnKey { owner.makeKey() }
        if restoreAnchor {
            if returnFocus === owner {
                owner.makeFirstResponder(nil)
            } else if let view = returnFocus as? NSView, view.window === owner, !view.isHiddenOrHasHiddenAncestor {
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
        cancel = nil
        rail.isEnabled = false
        lastScroll = nil
    }

    private func position(panel: ChoicesPanel, owner: NSWindow, anchor: NSView) {
        let button = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let menuPoint = isBranchMenu ? nil : self.menuPoint
        let hostScreen = menuPoint.flatMap { pointer in NSScreen.screens.first { $0.frame.contains(pointer) } }
            ?? owner.screen ?? NSScreen.screens.first { $0.frame.intersects(button) }
        let available = hostScreen.flatMap { menuPoint != nil || $0.visibleFrame.intersects(button) ? $0.visibleFrame : nil }
        // The four-point branch menu padding stays outside the scrolling clip.
        let inset: CGFloat = isBranchMenu ? 5 : 1
        let fullHeight = 2 * inset + documentHeight + shadowInset
        let idealHeight = min(isCommandMenu ? 570 : Self.maxHeight, fullHeight)
        let lowerEdge = menuPoint?.y ?? button.minY, upperEdge = menuPoint?.y ?? button.maxY
        let leading = menuPoint?.x ?? button.minX
        let below = available.map { max(0, lowerEdge - $0.minY) } ?? idealHeight
        let above = available.map { max(0, $0.maxY - upperEdge) } ?? idealHeight
        let opensBelow = below >= idealHeight || below >= above
        let height = isReadingMenu ? min(idealHeight, available?.height ?? idealHeight)
            : min(idealHeight, max(rowHeight + 2, opensBelow ? below : above))
        let overflows = fullHeight > height
        let desiredWidth = max(isCommandMenu ? 0 : button.width, idealWidth + (overflows ? AIStableScrollRail.width : 0))
        let width = min(desiredWidth, available?.width ?? desiredWidth)
        var x = leading
        var bottom = opensBelow ? lowerEdge - height : upperEdge
        if let readingLayout {
            if let side = readingLayout.childAnchor {
                x = side.maxX - 1
                if let available, x + width > available.maxX { x = side.minX - width - 1 }
                bottom = side.maxY - height
                if let available, bottom < available.minY { bottom = side.minY }
            } else if readingLayout.centered {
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
        if pickerStyle == .bookmarkOrder {
            // The child window has integral screen coordinates. Anchor its upper edge
            // independently of the fractional row heights inside it.
            x = x.rounded()
            bottom = (bottom + height).rounded() - height.rounded()
        }
        let frame = NSRect(x: x, y: bottom, width: width, height: height)
        scroll.hasVerticalScroller = overflows
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        scrollTop?.constant = inset
        scrollLeading?.constant = inset
        scrollBottom?.constant = -inset - shadowInset - (isStandardEditMenu ? panel.frame.height - height : 0)
        let windowRounding = readingLayout?.typography == nil ? 0 : panel.frame.width - width
        scrollTrailing?.constant = -inset - shadowInset - windowRounding
        if isStandardEditMenu {
            let chromeHeight = max(0, height - shadowInset)
            standardChrome?.frame = NSRect(x: 0, y: panel.frame.height - chromeHeight,
                                          width: max(0, width - shadowInset), height: chromeHeight)
            standardRail?.frame = NSRect(x: 1, y: 1, width: 32, height: max(0, chromeHeight - 2))
        }
        surface.layoutSubtreeIfNeeded()
        let viewport = scroll.contentView.bounds
        scroll.logicalFraction = composerPicker && overflows ? CGFloat(rowsPerPage) / CGFloat(max(1, entries.count)) : nil
        let partialRowHeight = logicalRows && overflows ? max(0, viewport.height - CGFloat(rowsPerPage) * rowHeight) : 0
        list.frame = NSRect(x: 0, y: 0, width: viewport.width, height: documentHeight + partialRowHeight)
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
            if let index = submenuIndex, submenu?.isOpen == true { showSubmenu(index, fromKeyboard: false) }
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
        let item = Int(point.y / rowHeight)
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
        if let submenu, let child = submenu.panel, submenu.isOpen {
            let childHasKeyboard = event.window === child ||
                submenu.focused != nil && (event.window === panel || event.window === owner)
            if event.type == .keyDown, childHasKeyboard {
                if [53, 123].contains(event.keyCode) {
                    dismissSubmenu()
                    return true
                }
                return submenu.routeKey(event)
            }
            if event.window === child || event.type == .leftMouseUp && submenu.pressed != nil { return submenu.route(event) }
        }
        if event.type == .keyDown, event.window === owner || event.window === panel {
            if event.window === owner, focused == nil, readingLayout?.routesKeysThroughOwnerUntilFocused == true {
                return false
            }
            return routeKey(event)
        }
        if event.type == .leftMouseUp, let row = pressed {
            pressed = nil
            if event.window === panel, pointRow(event) == row { accept(row) }
            return true
        }
        if event.window !== panel {
            if event.type == .mouseMoved, submenu?.isOpen != true, submenuRequest != nil { dismissSubmenu() }
            if isCommandMenu { return routeOutsideCommandMenu(event, owner: owner) }
            let hitsAnchor = event.window === owner && anchor.map {
                $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
            } == true
            if pickerStyle != nil, !hitsAnchor, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                close(restoreAnchor: false)
                return false
            }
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
                if isReadingMenu, !isChildMenu { queueSubmenu(row) }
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
        if (!isReadingMenu || isShowingBranches),
           let anchor, anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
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
            // Keep Home and End inside the downstream menu without moving the reader.
            if isBranchMenu && (event.keyCode == 115 || event.keyCode == 119) { return true }
            switch event.keyCode {
            case 53:
                if !isShowingBranches || focused != nil { close() }
            case 36, 76:
                if !event.isARepeat, (!isShowingBranches || focused != nil), let highlighted { accept(highlighted) }
            case 49, 123: break
            case 124:
                if let focused { showSubmenu(focused, fromKeyboard: true) }
            case 48, 125, 126:
                let step = event.keyCode == 126 || event.keyCode == 48 && flags.contains(.shift) ? -1 : 1
                let current = focused ?? (step > 0 ? -1 : 0)
                for distance in 1...entries.count {
                    let index = (current + step * distance + entries.count) % entries.count
                    if entries[index].isAvailable {
                        if index != submenuIndex { dismissSubmenu() }
                        focusRow(index, scrollIntoView: true)
                        break
                    }
                }
            case 0...127 where flags == .control || flags == .command:
                let key = event.charactersIgnoringModifiers?.uppercased() ?? ""
                if let index = entries.firstIndex(where: { $0.shortcut == "Ctrl+" + key && $0.isAvailable }) {
                    accept(index)
                } else { return false }
            case 8 where isLockedMenu && flags.isEmpty:
                if let index = entries.firstIndex(where: { $0.shortcut == "Ctrl+C" && $0.isAvailable }) { accept(index) }
            case 0...127 where isStandardEditMenu && flags.isEmpty:
                guard let key = event.charactersIgnoringModifiers?.uppercased(),
                      let index = entries.firstIndex(where: { $0.isAvailable && $0.label.hasSuffix("(" + key + ")") })
                else { return false }
                if !event.isARepeat { accept(index) }
            default: return false
            }
            return true
        }
        // The empty model picker has only its two border lines and no row to cycle through.
        if entries.isEmpty {
            close()
            return event.keyCode != 48
        }
        let item = highlighted ?? 0
        let current = focused ?? item
        switch event.keyCode {
        case 53:
            if let cancel { cancel() }
            else { close() }
        case 36, 76:
            if !event.isARepeat { accept(item) }
        case 49: return true
        case 48:
            let step = flags.contains(.shift) ? -1 : 1
            focusRow((current + step + entries.count) % entries.count, scrollIntoView: true, updateHighlight: false)
        case 125, 126:
            if flags == .option { accept(item) }
            else {
                // A wheel can leave the focused item offscreen. Reveal it before stepping.
                if composerPicker && (current < firstRow || current >= firstRow + rowsPerPage) {
                    revealComposerRow(current)
                }
                focusRow(current + (event.keyCode == 125 ? 1 : -1), scrollIntoView: true)
            }
        case 115, 119: focusRow(event.keyCode == 115 ? 0 : entries.count - 1, scrollIntoView: true)
        case 116, 121:
            if composerPicker {
                // Page keys first reach the fully visible edge, then move by one viewport.
                let forward = event.keyCode == 121
                let edge = forward ? min(entries.count - 1, firstRow + rowsPerPage - 1) : firstRow
                focusRow(current == edge ? edge + (forward ? rowsPerPage : -rowsPerPage) : edge,
                         scrollIntoView: true)
                return true
            }
            let page = historyVersionPicker ? max(1, rowsPerPage - 1) :
                max(1, Int(scroll.contentView.bounds.height / Self.rowHeight))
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

    private var firstRow: Int { max(0, Int((scroll.contentView.bounds.minY / rowHeight).rounded())) }
    private var rowsPerPage: Int { max(1, Int(scroll.contentView.bounds.height / rowHeight)) }

    private func scrollToRow(_ row: Int) {
        let lastStart = max(0, entries.count - rowsPerPage)
        scrollTo(CGFloat(min(max(0, row), lastStart)) * rowHeight)
    }

    private func revealComposerRow(_ row: Int) {
        if row < firstRow { scrollToRow(row) }
        else if row >= firstRow + rowsPerPage { scrollToRow(row - rowsPerPage + 1) }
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
        let oldFocus = focused
        focused = row
        if updateHighlight { highlight(row) }
        if pickerStyle != nil, oldFocus != row {
            if let oldFocus { updateRow(oldFocus) }
            updateRow(row)
        }
        if scrollIntoView {
            let view = scroll.contentView.bounds
            let target = rowFrame(row)
            if composerPicker {
                revealComposerRow(row)
            } else if historyVersionPicker {
                if target.minY < view.minY - 0.01 { scrollToRow(row) }
                else if target.maxY > view.maxY + 0.01 { scrollToRow(row - rowsPerPage + 1) }
            } else if target.minY < view.minY { scrollTo(target.minY) }
            else if target.maxY > view.maxY { scrollTo(target.maxY - view.height) }
        }
        layoutRows()
        if let panel, let view = rows[row] {
            if !panel.takesKeyboardFocus, readingLayout?.routesKeysThroughOwnerUntilFocused == true {
                readingReturnFocus = panel.parent?.firstResponder
            }
            panel.makeFirstResponder(view)
            if readingLayout?.takesFocusOnRow == true, !panel.takesKeyboardFocus {
                panel.takesKeyboardFocus = true
                if readingLayout?.hidesSourceSelection == true {
                    (readingReturnFocus as? AIReadingTextView)?.setInactiveSelectionHidden(true)
                }
                if NSApp.isActive, panel.parent?.isKeyWindow == true { panel.makeKey() }
            }
        }
    }

    private func accept(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        let chosen = entries[index], action = commit
        if !chosen.subchoices.isEmpty { showSubmenu(index, fromKeyboard: true); return }
        close()
        if chosen.isAvailable { action?(chosen.id) }
    }

    private func queueSubmenu(_ index: Int) {
        if submenuIndex == index { return }
        dismissSubmenu()
        guard !entries[index].subchoices.isEmpty else { return }
        submenuIndex = index
        submenuRequest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.showSubmenu(index, fromKeyboard: false)
        }
    }

    private func showSubmenu(_ index: Int, fromKeyboard: Bool) {
        guard isOpen, entries.indices.contains(index), !entries[index].subchoices.isEmpty,
              let workspace, let panel, let anchor, let row = rows[index] else { return }
        let side = panel.convertToScreen(row.convert(row.bounds, to: nil))
        let submenu = submenu ?? AIComposerChoicesPopup()
        let prior = submenu.isOpen && submenuIndex == index ? submenu.focused : nil
        self.submenu = submenu
        submenuIndex = index
        submenuRequest?.cancel()
        submenuRequest = nil
        let origin = NSPoint(x: side.maxX, y: side.maxY)
        let annotations = entries[index].label == "批注到会话"
        let width: CGFloat = annotations
            ? entries[index].subchoices.reduce(0) { max($0, AnnotationMenuMetrics.width($1.label)) }
            : 128.59
        submenu.show(entries[index].subchoices, selectedID: nil, anchor: anchor, workspace: workspace,
                     openedFromMouse: false, commandPoint: origin,
                     readingLayout: .init(width: width, captionHeight: 15.24, childAnchor: side,
                                          typography: annotations ? .applicationMenu : nil, takesFocusOnRow: annotations)) { [weak self] id in
            guard let self else { return }
            let perform = commit
            close()
            perform?(id)
        }
        if let focus = prior ?? (fromKeyboard ? submenu.entries.firstIndex(where: \.isAvailable) : nil) {
            submenu.focusRow(focus, scrollIntoView: true)
        }
    }

    private func dismissSubmenu() {
        submenu?.close(restoreAnchor: false)
        submenuIndex = nil
        submenuRequest?.cancel()
        submenuRequest = nil
    }

    private func rowFrame(_ index: Int) -> NSRect {
        let left: CGFloat = isLockedMenu || isStandardEditMenu ? 3 : margin
        let reserved: CGFloat = isLockedMenu ? 6 : isChildMenu && !isAnnotationChild ? 14 : 0
        let right = isStandardEditMenu ? 3 : margin
        return NSRect(x: left, y: rowOffsets[index], width: max(0, list.bounds.width - left - right - reserved), height: rowHeight)
    }

    private func layoutRows() {
        guard !entries.isEmpty else { return }
        let view = scroll.contentView.bounds
        let first = isCommandMenu ? entries.indices.first { rowFrame($0).maxY > view.minY } ?? entries.count
            : min(entries.count, max(0, Int(floor((view.minY + 0.001) / rowHeight))))
        let end = isCommandMenu ? entries.indices.first { rowFrame($0).minY >= view.maxY } ?? entries.count
            : min(entries.count, max(first, Int(ceil(view.maxY / rowHeight))))
        let range = first..<end
        // An offscreen focus row stays mounted while the pointer scrolls the list.
        for index in Array(rows.keys) where !range.contains(index) && index != focused {
            if let row = rows.removeValue(forKey: index) { recycle(row) }
        }
        for index in range {
            if rows[index] == nil {
                let row = recycled.popLast() ?? ChoiceRow()
                rows[index] = row
                let prefix = isBranchMenu ? "TeXeed.AI.BranchChild." : isReadingMenu ? "TeXeed.AI.ReadingCommand." :
                    isCommandMenu ? "TeXeed.AI.Option." : pickerStyle == .bookmarkOrder ? "TeXeed.AI.BookmarkOrder." : "TeXeed.AI.Choice."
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
        row.releaseCommandCaption()
        row.activate = nil
        recycled.append(row)
    }

    private func updateRow(_ row: Int) {
        guard entries.indices.contains(row), let view = rows[row] else { return }
        view.apply(entries[row], selected: selected == row, highlighted: highlighted == row, palette: palette,
                   isCommand: isCommandMenu, readingCaptionHeight: readingLayout?.captionHeight, isLocked: isLockedMenu,
                   standardEdit: isStandardEditMenu, typography: readingLayout?.typography,
                   pickerStyle: pickerStyle, pickerFocus: pickerStyle != nil && focused == row,
                   branchNavigation: isBranchMenu)
    }

    private final class ChoiceScrollView: AIListScroll {
        var moveRows: ((Int) -> Void)?
        var logicalFraction: CGFloat?

        override func reflectScrolledClipView(_ clip: NSClipView) {
            super.reflectScrolledClipView(clip)
            if let logicalFraction { verticalScroller?.knobProportion = logicalFraction }
        }

        override func scrollWheel(with event: NSEvent) {
            guard logicalFraction != nil, !event.hasPreciseScrollingDeltas, event.deltaY != 0 else {
                super.scrollWheel(with: event)
                return
            }
            let ticks = max(1, Int(abs(event.deltaY).rounded()))
            moveRows?((event.deltaY < 0 ? 3 : -3) * ticks)
        }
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
        var takesKeyboardFocus = true
        override var canBecomeKey: Bool { takesKeyboardFocus }
        override var canBecomeMain: Bool { false }
    }

    private final class ChoiceRow: NSView {
        private let caption = MenuLabel(labelWithString: "")
        private var leading: NSLayoutConstraint!
        private var height: NSLayoutConstraint!
        private var trailing: NSLayoutConstraint!
        private var gesture: MenuLabel?
        private var gestureWidth: NSLayoutConstraint?
        private var gestureHeight: NSLayoutConstraint?
        private var gestureTrailing: NSLayoutConstraint?
        private var mark: MenuMark?
        private var command = false
        private var typography: MenuTypography?
        private var historyFocusInk: NSColor? { didSet { needsDisplay = true } }
        private var bookmarkCaption = false
        private var branchCaption: NSAttributedString? { didSet { needsDisplay = true } }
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

        // Command rows are pooled after dismissal. Keep scrolling picker rows warm.
        func releaseCommandCaption() {
            if command { caption.clearComposerCaption() }
        }

        func apply(_ item: AIComposerChoice, selected: Bool, highlighted: Bool, palette: Palette,
                   isCommand: Bool, readingCaptionHeight: CGFloat?, isLocked: Bool, standardEdit: Bool,
                   typography: MenuTypography?, pickerStyle: PickerStyle?, pickerFocus: Bool,
                   branchNavigation: Bool) {
            let label = item.label
            if caption.stringValue != label {
                caption.stringValue = label
                setAccessibilityLabel(label)
            }
            if command != isCommand || self.typography != typography || pickerStyle != nil {
                command = isCommand
                self.typography = typography
                if typography != nil { caption.font = MenuLabel.commandFont }
                else {
                    caption.font = pickerStyle.map { NSFont(name: "Segoe UI", size: $0.fontSize) ?? .systemFont(ofSize: $0.fontSize) }
                        ?? .systemFont(ofSize: isCommand ? 12 : 13)
                }
                setAccessibilityRole(isCommand ? .menuItem : .row)
            }
            let composer = !isCommand && readingCaptionHeight == nil && pickerStyle == nil
            let options = isCommand && readingCaptionHeight == nil
            let face = options ? MenuTypography.applicationMenu : typography
            let baseline = composer ? 19.02 : face?.baselineFromRowTop(captionHeight: readingCaptionHeight ?? 15.24)
            caption.menuBaselineFromRowTop = baseline
            leading.constant = isLocked || standardEdit ? 35 : isCommand ? 28 : 8
            height.constant = readingCaptionHeight ?? pickerStyle.map { $0.rowHeight - 10 } ?? (isCommand ? 15.24 : 17.29)
            toolTip = isCommand ? item.help : label
            let systemColors = isLocked || standardEdit
            if isCommand {
                let key = item.shortcut ?? ""
                if !key.isEmpty {
                    let hint = gesture ?? makeGesture()
                    if hint.stringValue != key { hint.stringValue = key }
                    let hintFont = typography == nil ? NSFont.systemFont(ofSize: 12) : MenuLabel.commandFont
                    if hint.font != hintFont { hint.font = hintFont }
                    hint.menuBaselineFromRowTop = baseline
                    if standardEdit {
                        hint.textColor = item.isAvailable
                            ? (palette.dark ? NSColor(srgbRed: 252 / 255, green: 243 / 255, blue: 244 / 255, alpha: 1) : palette.practiceMuted)
                            : NSColor(srgbRed: 152 / 255, green: 152 / 255, blue: 152 / 255, alpha: 1)
                    } else {
                        hint.textColor = isLocked ? lockedInk(item.isAvailable, palette: palette)
                            : readingCaptionHeight == nil ? palette.muted : palette.practiceMuted
                    }
                    hint.isHidden = false
                    let width: CGFloat = systemColors ? 37.29 : key == "Ctrl+A" ? 37.6167 : 37.2
                    let right: CGFloat = systemColors ? 20 : 8
                    gestureWidth?.constant = width
                    gestureHeight?.constant = readingCaptionHeight ?? 15.24
                    gestureTrailing?.constant = -right
                    if trailing.constant != -right - 24 - width { trailing.constant = -right - 24 - width }
                } else {
                    gesture?.isHidden = true
                    if trailing.constant != -32 { trailing.constant = -32 }
                }
                setAccessibilityEnabled(item.isAvailable)
                alphaValue = item.isAvailable || systemColors ? 1 : 0.4
            } else {
                gesture?.isHidden = true
                if trailing.constant != -8 { trailing.constant = -8 }
                setAccessibilityEnabled(true)
                alphaValue = 1
            }
            let arrow = !item.subchoices.isEmpty
            if arrow || item.checked || mark != nil {
                let symbol = mark ?? makeMark()
                symbol.isHidden = !arrow && !item.checked
                symbol.checked = item.checked
                symbol.arrow = arrow
                symbol.ink = palette.practiceMuted
                symbol.needsDisplay = true
            }
            setAccessibilitySelected(selected || item.checked)
            let ink = systemColors ? lockedInk(item.isAvailable, palette: palette)
                : selected ? palette.accent : palette.practiceInk
            if composer || options {
                caption.setComposerCaption(label, size: options ? 12 : 13, ink: ink)
            } else {
                caption.clearComposerCaption()
                caption.textColor = ink
            }
            bookmarkCaption = pickerStyle == .bookmarkOrder
            caption.isHidden = branchNavigation || bookmarkCaption
            if bookmarkCaption {
                branchCaption = NSAttributedString(string: label, attributes: [
                    .font: AIBranchNavigationTypography.microsoftYaHei(size: 12, ui: false),
                    .foregroundColor: selected ? palette.accent : palette.chatInk])
            } else {
                branchCaption = branchNavigation ? AIBranchNavigationTypography.label(label, size: 12, ink: palette.chatInk, emojiRole: .itemLabel) : nil
            }
            let hover = systemColors ? NSColor(srgbRed: 0.85, green: 0.92, blue: 0.98, alpha: 1) : palette.composerChoiceHover
            layer?.backgroundColor = highlighted ? hover.cgColor : NSColor.clear.cgColor
            let nextFocusInk = pickerFocus ? palette.practiceInk : nil
            if historyFocusInk != nextFocusInk { historyFocusInk = nextFocusInk }
        }

        override func draw(_ dirtyRect: NSRect) {
            if let branchCaption, let drawing = NSGraphicsContext.current?.cgContext {
                // The popup clips long titles at its viewport, preserving the original glyph run.
                let display = CTLineCreateWithAttributedString(branchCaption)
                drawing.saveGState()
                drawing.clip(to: bounds.insetBy(dx: 0.5, dy: 0.5))
                let baseline: CGFloat = bookmarkCaption ? 17.95 : 17.19
                drawing.translateBy(x: bookmarkCaption ? 8 : 28, y: isFlipped ? baseline : bounds.height - baseline)
                if isFlipped { drawing.scaleBy(x: 1, y: -1) }
                drawing.textMatrix = .identity
                drawing.textPosition = .zero
                CTLineDraw(display, drawing)
                drawing.restoreGState()
            }
            guard let ink = historyFocusInk, bounds.width > 2 else { return }
            let stroke = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            stroke.lineWidth = 1
            stroke.setLineDash([1, 1], count: 2, phase: 0)
            ink.setStroke()
            stroke.stroke()
        }

        private func lockedInk(_ enabled: Bool, palette: Palette) -> NSColor {
            enabled ? palette.practiceInk : NSColor(srgbRed: 0.439, green: 0.439, blue: 0.439, alpha: 1)
        }

        private func makeMark() -> MenuMark {
            let view = MenuMark(frame: bounds)
            view.autoresizingMask = [.width, .height]
            view.setAccessibilityElement(false)
            addSubview(view)
            mark = view
            return view
        }

        private func makeGesture() -> MenuLabel {
            let label = MenuLabel(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            label.maximumNumberOfLines = 1
            label.setAccessibilityElement(false)
            label.setAccessibilityIdentifier("TeXeed.AI.MenuShortcut")
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            let width = label.widthAnchor.constraint(equalToConstant: 37.2)
            let height = label.heightAnchor.constraint(equalToConstant: 15.24)
            let trailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
            gestureWidth = width
            gestureHeight = height
            gestureTrailing = trailing
            NSLayoutConstraint.activate([
                trailing,
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                width, height
            ])
            gesture = label
            return label
        }

        override func accessibilityPerformPress() -> Bool { activate?(); return true }
    }

    private final class MenuLabel: NSTextField {
        private var shaped: (text: String, size: CGFloat, ink: NSColor, line: CTLine)?
        override var alignmentRectInsets: NSEdgeInsets { shaped == nil ? super.alignmentRectInsets : NSEdgeInsets() }

        func setComposerCaption(_ text: String, size: CGFloat, ink: NSColor) {
            guard shaped?.text != text || shaped?.size != size || shaped?.ink != ink else { return }
            textColor = ink
            let label = AIBranchNavigationTypography.label(text, size: size, ink: ink)
            shaped = (text, size, ink, CTLineCreateWithAttributedString(label))
            needsDisplay = true
        }

        func clearComposerCaption() {
            if shaped != nil { shaped = nil; needsDisplay = true }
        }

        static let commandFont = AIBranchNavigationTypography.microsoftYaHei(size: 12, ui: true)
        var menuBaselineFromRowTop: CGFloat? {
            didSet { if oldValue != menuBaselineFromRowTop { needsDisplay = true } }
        }

        override var firstBaselineOffsetFromTop: CGFloat {
            guard let baseline = menuBaselineFromRowTop, let row = superview else { return super.firstBaselineOffsetFromTop }
            let rect = convert(bounds, to: row)
            let top = row.isFlipped ? rect.minY - row.bounds.minY : row.bounds.maxY - rect.maxY
            return baseline - top
        }

        override func draw(_ dirtyRect: NSRect) {
            guard menuBaselineFromRowTop != nil, let context = NSGraphicsContext.current?.cgContext else {
                super.draw(dirtyRect)
                return
            }
            let line = shaped?.line ?? CTLineCreateWithAttributedString(attributedStringValue)
            let left = bounds.minX + alignmentRectInsets.left
            let baseline = isFlipped ? bounds.minY + firstBaselineOffsetFromTop : bounds.maxY - firstBaselineOffsetFromTop
            context.saveGState()
            context.clip(to: bounds)
            context.translateBy(x: left, y: baseline)
            if isFlipped { context.scaleBy(x: 1, y: -1) }
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    private final class MenuMark: NSView {
        var checked = false
        var arrow = false
        var ink = NSColor.labelColor
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            ink.setStroke()
            let center = bounds.midY
            let path = NSBezierPath()
            path.lineWidth = 1.15
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            if checked {
                path.move(to: NSPoint(x: 12, y: center))
                path.line(to: NSPoint(x: 15.5, y: center - 3.5))
                path.line(to: NSPoint(x: 23, y: center + 4))
            }
            if arrow {
                let x = bounds.width - 15
                path.move(to: NSPoint(x: x, y: center + 3.25))
                path.line(to: NSPoint(x: x + 3.25, y: center))
                path.line(to: NSPoint(x: x, y: center - 3.25))
            }
            path.stroke()
        }
    }
}
