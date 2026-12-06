import AppKit

@MainActor private final class FixtureWindow: NSWindow {
    var fixtureKey = true
    override var isKeyWindow: Bool { fixtureKey }
}

@MainActor private final class ObservedMenu: NSMenu {
    enum Action { case cancel, activate }
    var opens: [NSPoint] = []
    var closeCalls = 0
    var action = Action.cancel
    var callback: (() -> Void)?
    var retainedOriginal: Bool { supermenu === NSApp.mainMenu }

    override func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
        precondition(item == nil && view != nil && retainedOriginal)
        opens.append(location)
        callback?()
        if action == .activate, let command = items.first, let selector = command.action {
            return NSApp.sendAction(selector, to: command.target, from: command)
        }
        return false
    }

    override func cancelTracking() { closeCalls += 1 }
}

@MainActor private final class Editor: NSTextView {
    var selectedOnDispatch: NSRange?
    @objc func runTestCommand(_ sender: NSMenuItem) { selectedOnDispatch = selectedRange() }
}

@main @MainActor struct PopupProbe {
    struct Failed: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else { exit(2) }
        Task {
            do {
                try await run()
                exit(0)
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let window = FixtureWindow(contentRect: CGRect(x: -4000, y: 20, width: 800, height: 580),
            styleMask: [.titled], backing: .buffered, defer: false)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 580))
        content.additionalSafeAreaInsets = NSEdgeInsets(top: 32, left: 18, bottom: 0, right: 0)
        let editor = Editor(frame: content.bounds)
        editor.string = "Printable TeX document"
        let selection = NSRange(location: 2, length: 3)
        editor.setSelectedRange(selection)
        content.addSubview(editor)
        window.contentView = content
        try check(window.makeFirstResponder(editor), "The fixture could not focus its source.")

        let main = NSMenu()
        NSApp.mainMenu = main
        let file = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        file.identifier = .init("f")
        file.submenu = ObservedMenu(title: "文件")
        main.addItem(file)
        let typesetting = NSMenuItem(title: "排版", action: nil, keyEquivalent: "")
        typesetting.identifier = .init("b")
        let commands = ObservedMenu(title: "排版")
        commands.addItem(withTitle: "设置…", action: #selector(Editor.runTestCommand(_:)), keyEquivalent: "")
        commands.items.first?.target = editor
        typesetting.submenu = commands
        main.addItem(typesetting)

        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        func headerCount() -> Int { views(content).filter { $0.accessibilityLabel() == "全屏菜单" }.count }
        func trackBand() -> NSView? { views(content).first { String(describing: type(of: $0)).contains("TopEdge") } }
        func record(_ phase: String, _ action: () -> Void) async throws {
            let heapBefore = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            action()
            content.layoutSubtreeIfNeeded()
            let entered = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(36))
            content.layoutSubtreeIfNeeded()
            let settled = DispatchTime.now().uptimeNanoseconds
            let bytes = heap() - heapBefore
            let output: [String: Any] = [
                "phase": phase, "synchronousMS": Double(entered - start) / 1e6,
                "settledMS": Double(settled - start) / 1e6, "netHeapBytes": bytes,
                "visibleControls": views(content).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count,
                "customMenuBars": headerCount(), "mouseTrackingBand": trackBand() != nil
            ]
            print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]), as: UTF8.self))
        }

        var controller: FullscreenMenu?
        try await record("install") { controller = FullscreenMenu(window: window, mainMenu: main) }
        defer { controller?.stop() }
        try await record("hover") {
            let safe = content.safeAreaRect
            let point = content.convert(NSPoint(x: safe.midX, y: safe.maxY - 1), to: nil)
            let event = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)!
            trackBand()?.mouseEntered(with: event)
            let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 0, pressure: 0)!
            NSApp.sendEvent(moved)
        }
        #if LEGACY
        try check(headerCount() == 1 && trackBand() != nil, "The reference hover did not reveal the old bar.")
        #else
        try check(headerCount() == 0 && trackBand() == nil, "A duplicated bar remains on hover.")
        #endif
        try check(window.firstResponder === editor && editor.selectedRange() == selection, "Hover changed the source focus.")

        #if !LEGACY
        @discardableResult func key(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = .option,
                 repeated: Bool = false, type: NSEvent.EventType = .keyDown) -> NSEvent? {
            let input = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code)!
            if type != .keyDown {
                NSApp.sendEvent(input)
                return input
            }
            return controller?.probeHandle(input)
        }
        key(58, "", type: .flagsChanged)
        key(58, "", flags: [], type: .flagsChanged)
        try check(headerCount() == 0 && commands.opens.isEmpty, "Option alone created a menu.")
        window.fixtureKey = false
        try check(key(11, "b")?.keyCode == 11, "An unfocused window intercepted its menu shortcut.")
        window.fixtureKey = true
        try check(key(6, "z")?.keyCode == 6, "The AppKit menu consumed the existing Option+Z command.")
        try check(key(11, "b", repeated: true) == nil && commands.opens.isEmpty, "An autorepeat opened the menu or typed into the window.")
        let handled = key(11, "b") == nil
        try check(handled && commands.opens.count == 1 && commands.retainedOriginal && headerCount() == 0, "Option+B did not present the original AppKit submenu.")
        try check(editor.selectedRange() == selection && window.firstResponder === editor, "Cancelling the native path changed the editor.")
        let safe = content.safeAreaRect
        try check(commands.opens.first.map { safe.contains($0) } == true, "The popup anchor is outside the usable content.")
        commands.action = .activate
        key(11, "b")
        try check(editor.selectedOnDispatch == selection && window.firstResponder === editor, "The original action missed the focused editor.")
        commands.callback = { controller?.close() }
        key(11, "b")
        try check(commands.closeCalls == 1, "Native cancellation did not reach the owned menu.")
        controller?.stop()
        try check(commands.opens.count == 3 && controller?.probeInstalled == false, "Exiting fullscreen left a keyboard monitor.")
        #endif
        try check(!NSApp.isActive && !window.isVisible, "An isolated fixture became visible.")
    }

    static func check(_ value: @autoclosure () -> Bool, _ note: String) throws {
        if !value() { throw Failed(errorDescription: note) }
    }

    static func heap() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return Int(info.size_in_use)
    }
}
