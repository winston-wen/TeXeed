import AppKit

@MainActor final class FullscreenMenu {
    private weak var window: NSWindow?
    private let mainMenu: NSMenu
    private var eventMonitor: Any?
    private var topEdge: TopEdge?
    private var optionKey: UInt16?
    private weak var returnFocus: NSResponder?
    private weak var commandResponder: NSResponder?
    private var fieldSelection: NSRange?
    private var surface: NSVisualEffectView?
    private var header: NSStackView?
    private var commandList: NSScrollView?
    private var bottom: NSLayoutConstraint?
    private var titles: [(item: NSMenuItem, button: MenuButton)] = []
    private var commands: [(item: NSMenuItem, button: MenuButton)] = []
    private var path: [NSMenuItem] = []

    init(window: NSWindow, mainMenu: NSMenu) {
        self.window = window
        self.mainMenu = mainMenu
        if let content = window.contentView {
            let edge = TopEdge()
            edge.onHover = { [weak self] in self?.reveal(focusMenu: false) }
            edge.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(edge)
            let safeArea = content.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                edge.topAnchor.constraint(equalTo: safeArea.topAnchor),
                edge.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
                edge.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
                edge.heightAnchor.constraint(equalToConstant: 3)
            ])
            // Report drag crossings while the button is held so release does not produce a deferred enter.
            edge.addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
                owner: edge, userInfo: nil))
            topEdge = edge
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func close(restoreFocus: Bool = true) {
        optionKey = nil
        guard let surface else { return }
        surface.removeFromSuperview()
        self.surface = nil
        header = nil
        commandList = nil
        bottom = nil
        titles = []
        commands = []
        path = []
        if restoreFocus, let window, let returnFocus, window.makeFirstResponder(returnFocus),
           let control = returnFocus as? NSControl, let editor = control.currentEditor() as? NSTextView,
           let fieldSelection, NSMaxRange(fieldSelection) <= editor.string.utf16.count {
            editor.setSelectedRange(fieldSelection)
        }
        returnFocus = nil
        commandResponder = nil
        fieldSelection = nil
    }

    func stop() {
        close()
        topEdge?.removeFromSuperview()
        topEdge = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    func refresh(_ menu: NSMenu) {
        guard path.last?.submenu === menu else { return }
        showCommands()
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              event.window == nil || event.window === window else { return event }
        let flags = event.modifierFlags.intersection([.option, .shift, .control, .command])
        switch event.type {
        case .flagsChanged:
            if event.keyCode == 58 || event.keyCode == 61 {
                if flags == .option {
                    optionKey = optionKey == nil ? event.keyCode : nil
                } else {
                    let toggle = flags.isEmpty && optionKey == event.keyCode
                    optionKey = nil
                    if toggle {
                        if surface == nil { reveal() } else { close() }
                        return nil
                    }
                }
            } else {
                optionKey = nil
            }
        case .keyDown:
            optionKey = nil
            if flags == .option, let key = event.charactersIgnoringModifiers?.lowercased(),
               let item = mainMenu.items.first(where: { !$0.isHidden && $0.identifier?.rawValue == key && $0.submenu != nil }) {
                reveal()
                open(item, from: [])
                return nil
            }
            if surface != nil {
                if flags.isEmpty && handleMenuKey(event.keyCode) { return nil }
                if !flags.isEmpty { close() }
            }
        default:
            optionKey = nil
            if let surface {
                if surface.bounds.contains(surface.convert(event.locationInWindow, from: nil)) {
                    rememberFocus(in: window)
                } else {
                    close()
                }
            }
        }
        return event
    }

    private func rememberFocus(in window: NSWindow) {
        guard commandResponder == nil else { return }
        returnFocus = window.firstResponder
        commandResponder = returnFocus
        if let editor = returnFocus as? NSTextView, editor.isFieldEditor,
           let control = editor.delegate as? NSControl, control.window === window {
            returnFocus = control
            fieldSelection = editor.selectedRange()
        }
    }

    private func reveal(focusMenu: Bool = true) {
        guard surface == nil, let window, let content = window.contentView else { return }
        if focusMenu { rememberFocus(in: window) }
        let surface = NSVisualEffectView()
        surface.material = .menu
        surface.blendingMode = .withinWindow
        surface.state = .active
        surface.setAccessibilityLabel("全屏菜单")
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 6
        surface.layer?.masksToBounds = true
        self.surface = surface
        content.addSubview(surface)

        let header = NSStackView()
        header.alignment = .centerY
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        header.translatesAutoresizingMaskIntoConstraints = false
        self.header = header
        surface.addSubview(header)
        titles = mainMenu.items.filter { !$0.isHidden && $0.submenu != nil }.map { item in
            let button = MenuButton(item.title) { [weak self] in self?.open(item, from: []) }
            if let mnemonic = item.identifier?.rawValue.uppercased() { button.toolTip = "\(item.title) · ⌥\(mnemonic)" }
            header.addArrangedSubview(button)
            return (item, button)
        }
        let safeArea = content.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 8),
            surface.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: 4),
            surface.trailingAnchor.constraint(lessThanOrEqualTo: safeArea.trailingAnchor, constant: -8),
            header.topAnchor.constraint(equalTo: surface.topAnchor),
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: surface.trailingAnchor)
        ])
        showCommands()
        if focusMenu, let first = titles.first(where: { $0.item.identifier?.rawValue == "f" })?.button ?? titles.first?.button {
            window.makeFirstResponder(first)
        }
    }

    private func showCommands(selecting selected: NSMenuItem? = nil) {
        guard let surface, let header else { return }
        let previous = selected ?? commands.first(where: { $0.button === window?.firstResponder })?.item
        bottom?.isActive = false
        commandList?.removeFromSuperview()
        commandList = nil
        commands = []
        guard let menu = path.last?.submenu else {
            bottom = header.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
            bottom?.isActive = true
            return
        }
        let rows = MenuCommandRows()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 5, right: 10)
        for item in menu.items where !item.isHidden && !item.isAlternate {
            if item.isSeparatorItem {
                let line = NSBox()
                line.boxType = .separator
                rows.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -20).isActive = true
                continue
            }
            let isEnabled = enabled(item)
            let button = MenuButton(item.title) { [weak self] in self?.activate(item) }
            button.alignment = .left
            let mark = item.state == .on ? "✓  " : ""
            let disclosure = item.submenu == nil ? "" : "  ›"
            button.title = mark + item.title + disclosure
            button.toolTip = item.toolTip ?? item.title
            button.isEnabled = isEnabled
            rows.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -20).isActive = true
            commands.append((item, button))
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let size = rows.fittingSize
        rows.setFrameSize(.init(width: 350, height: size.height))
        rows.autoresizingMask = [.width]
        scroll.documentView = rows
        surface.addSubview(scroll)
        commandList = scroll
        bottom = scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 350),
            scroll.heightAnchor.constraint(equalToConstant: min(size.height, 295))
        ])
        bottom?.isActive = true
        let choice = commands.first(where: { $0.item === previous && $0.button.isEnabled })?.button
            ?? commands.first(where: { $0.button.isEnabled })?.button
        if let choice {
            focusCommand(choice)
        } else if !commands.isEmpty {
            rows.keepsKeyboardFocus = true
            window?.makeFirstResponder(rows)
        }
    }

    private func focusCommand(_ button: MenuButton) {
        window?.makeFirstResponder(button)
        surface?.layoutSubtreeIfNeeded()
        if let document = commandList?.documentView {
            document.scrollToVisible(button.convert(button.bounds, to: document))
        }
    }

    private func enabled(_ item: NSMenuItem) -> Bool {
        if item.submenu != nil || item.menu?.autoenablesItems == false { return item.isEnabled }
        guard let target = target(for: item) else { return false }
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        return true
    }

    private func target(for item: NSMenuItem) -> Any? {
        guard let action = item.action else { return nil }
        if let target = item.target { return target }
        var responder = commandResponder
        while let candidate = responder, !candidate.responds(to: action) { responder = candidate.nextResponder }
        return responder ?? NSApp.target(forAction: action, to: nil, from: item)
    }

    private func open(_ item: NSMenuItem, from parent: [NSMenuItem], requiringRows: Bool = false) {
        guard let menu = item.submenu else { return }
        if let window { rememberFocus(in: window) }
        menu.delegate?.menuWillOpen?(menu)
        if requiringRows && !menu.items.contains(where: { !$0.isHidden && !$0.isAlternate && !$0.isSeparatorItem }) { return }
        path = parent + [item]
        showCommands()
    }

    private func activate(_ item: NSMenuItem) {
        if item.submenu != nil {
            open(item, from: path)
        } else if let action = item.action, enabled(item), let target = target(for: item) {
            close()
            NSApp.sendAction(action, to: target, from: item)
        }
    }

    private func handleMenuKey(_ key: UInt16) -> Bool {
        guard let window else { return false }
        let headers = titles.map(\.button)
        if key == 53 {
            if path.isEmpty { close() } else { returnToParent() }
            return true
        }
        if key == 123, let rows = commandList?.documentView as? MenuCommandRows,
           rows.keepsKeyboardFocus, window.firstResponder === rows {
            returnToParent()
            return true
        }
        let inHeader = headers.contains { $0 === window.firstResponder }
        let items = inHeader ? headers : commands.map(\.button).filter(\.isEnabled)
        guard let index = items.firstIndex(where: { $0 === window.firstResponder }) else { return false }
        switch key {
        case 36, 49, 76:
            items[index].performClick(nil)
        case 123, 124:
            if inHeader {
                let step = key == 123 ? -1 : 1
                window.makeFirstResponder(items[(index + step + items.count) % items.count])
            } else if key == 123 {
                returnToParent()
            } else if let item = commands.first(where: { $0.button === items[index] })?.item {
                open(item, from: path, requiringRows: true)
            }
        case 125, 126:
            if inHeader {
                if key == 125 { items[index].performClick(nil) }
            } else {
                let step = key == 126 ? -1 : 1
                focusCommand(items[(index + step + items.count) % items.count])
            }
        case 115, 119:
            let destination = items[key == 115 ? 0 : items.count - 1]
            if inHeader { window.makeFirstResponder(destination) }
            else { focusCommand(destination) }
        default: return false
        }
        return true
    }

    private func returnToParent() {
        guard let previous = path.popLast() else { return }
        showCommands(selecting: previous)
        if path.isEmpty, let button = titles.first(where: { $0.item === previous })?.button {
            window?.makeFirstResponder(button)
        }
    }

    @MainActor private final class MenuCommandRows: NSStackView {
        var keepsKeyboardFocus = false
        override var acceptsFirstResponder: Bool { keepsKeyboardFocus || super.acceptsFirstResponder }
    }

    @MainActor private final class TopEdge: NSView {
        var onHover: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { reveal(for: event) }
        override func mouseExited(with event: NSEvent) {}
        override func mouseMoved(with event: NSEvent) { reveal(for: event) }

        private func reveal(for event: NSEvent) {
            guard let window, window.isKeyWindow, window.attachedSheet == nil,
                  event.window === window, NSEvent.pressedMouseButtons == 0 else { return }
            let location = convert(event.locationInWindow, from: nil)
            guard location.x >= bounds.minX, location.x < bounds.maxX,
                  location.y >= bounds.minY, location.y <= bounds.maxY else { return }
            onHover?()
        }
    }

    @MainActor private final class MenuButton: NSButton {
        private var fire: (() -> Void)?

        convenience init(_ title: String, fire: @escaping () -> Void) {
            self.init(frame: .zero)
            self.title = title
            toolTip = title
            setAccessibilityLabel(title)
            isBordered = false
            bezelStyle = .inline
            focusRingType = .exterior
            lineBreakMode = .byTruncatingMiddle
            target = self
            action = #selector(trigger)
            self.fire = fire
        }

        override var acceptsFirstResponder: Bool { isEnabled }
        @objc private func trigger() { fire?() }
    }
}
