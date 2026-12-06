import AppKit

@MainActor final class FullscreenMenu {
    private weak var window: NSWindow?
    private let mainMenu: NSMenu
    private var eventMonitor: Any?
    private weak var openMenu: NSMenu?

    init(window: NSWindow, mainMenu: NSMenu) {
        self.window = window
        self.mainMenu = mainMenu
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func close() { openMenu?.cancelTracking() }

    func stop() {
        close()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.option, .shift, .control, .command])
        guard modifiers == .option, let window, window.isKeyWindow, window.attachedSheet == nil,
              event.window == nil || event.window === window, let content = window.contentView,
              let key = event.charactersIgnoringModifiers?.lowercased(),
              let menu = mainMenu.items.first(where: { !$0.isHidden && $0.identifier?.rawValue == key })?.submenu
        else { return event }

        if !event.isARepeat, openMenu == nil {
            // Use the menu-bar submenu with AppKit's own validation, tracking and responder routing.
            let safe = content.safeAreaRect
            let top = content.isFlipped ? safe.minY + 4 : safe.maxY - 4
            openMenu = menu
            defer { openMenu = nil }
            menu.popUp(positioning: nil, at: NSPoint(x: safe.minX + 8, y: top), in: content)
        }
        return nil
    }
}
