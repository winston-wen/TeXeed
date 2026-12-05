import AppKit
import Darwin

@MainActor private final class FixtureWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    var chordCount = 0
    var hoverCount = 0

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.modifierFlags.contains(.option) { chordCount += 1; return }
        if event.type == .mouseMoved { hoverCount += 1; return }
        super.sendEvent(event)
    }
}

@MainActor private final class FixtureSource: NSTextView {
    var received: (String, NSRange)?
    override func mouseDown(with event: NSEvent) {}

    @objc func useOriginalItem(_ item: NSMenuItem) {
        received = (item.representedObject as? String ?? "", selectedRange())
    }
}

@MainActor private final class FixtureCommand: NSObject, NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { false }
    @objc func disabled() { fatalError("An unavailable command ran") }
}

@main @MainActor private struct FullscreenProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let app = NSApplication.shared
        let size = NSSize(width: 800, height: 580)
        let window = FixtureWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: 30), size: size),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        let source = FixtureSource(frame: NSRect(origin: .zero, size: size))
        source.string = "待保存的稿件"
        let selection = NSRange(location: 2, length: 3)
        source.setSelectedRange(selection)
        content.addSubview(source)
        window.contentView = content
        window.acceptsMouseMovedEvents = true
        window.orderBack(nil)
        try require(window.makeFirstResponder(source), "Could not focus the real source editor")

        let main = NSMenu()
        app.mainMenu = main
        func menu(_ title: String, _ mnemonic: String? = nil) -> NSMenu {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let mnemonic { entry.identifier = NSUserInterfaceItemIdentifier(mnemonic) }
            let submenu = NSMenu(title: title)
            entry.submenu = submenu
            main.addItem(entry)
            return submenu
        }
        _ = menu("TeXeed")
        let files = menu("文件", "f")
        _ = menu("编辑", "e")
        let view = menu("视图", "v")
        _ = menu("排版", "b")
        _ = menu("帮助", "h")
        _ = menu("AI", "a")
        let original = NSMenuItem(title: "保存稿件", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "s")
        original.representedObject = "original command object"
        files.addItem(original)
        let disabled = FixtureCommand()
        let unavailable = NSMenuItem(title: "不可用选项", action: #selector(FixtureCommand.disabled), keyEquivalent: "")
        unavailable.target = disabled
        view.addItem(unavailable)
        let regular = NSMenuItem(title: "其他视图选项", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "")
        view.addItem(regular)
        let theme = NSMenuItem(title: "主题", action: nil, keyEquivalent: "")
        let choices = NSMenu(title: "主题")
        let themeAction = NSMenuItem(title: "浅色主题", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "")
        themeAction.representedObject = "theme command"
        choices.addItem(themeAction)
        theme.submenu = choices
        view.addItem(theme)

        func keyboard(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String = "",
                      _ flags: NSEvent.ModifierFlags = [], unmodified: String? = nil) {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: characters,
                                        charactersIgnoringModifiers: unmodified ?? characters, isARepeat: false, keyCode: code)!
            app.sendEvent(event)
        }
        func option(_ code: UInt16 = 58) {
            keyboard(.flagsChanged, code, "", .option)
            keyboard(.flagsChanged, code)
        }
        func pointer(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 0)!
            app.sendEvent(event)
        }
        func visibleViews(_ root: NSView) -> [NSView] {
            [root] + root.subviews.filter { !$0.isHidden }.flatMap(visibleViews)
        }
        func surfaceCount() -> Int {
            visibleViews(content).filter { $0.accessibilityLabel() == "全屏菜单" }.count
        }
        func button(_ label: String) -> NSButton? {
            visibleViews(content).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
        }
        func record(_ phase: String, during operation: () -> Void) async throws {
            let before = heap()
            let started = DispatchTime.now().uptimeNanoseconds
            operation()
            content.layoutSubtreeIfNeeded()
            let immediate = DispatchTime.now().uptimeNanoseconds - started
            try await Task.sleep(for: .milliseconds(36))
            content.layoutSubtreeIfNeeded()
            let settled = DispatchTime.now().uptimeNanoseconds - started
            let bytes = heap() - before
            let row: [String: Any] = ["phase": phase, "immediateMs": Double(immediate) / 1e6,
                                      "settledMs": Double(settled) / 1e6, "heapDelta": bytes,
                                      "visibleControls": visibleViews(content).filter { $0 is NSControl }.count,
                                      "fullscreenMenus": surfaceCount()]
            print(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
        }

#if CANDIDATE
        var controller: FullscreenMenu?
        try await record("fullscreen_install") { controller = FullscreenMenu(window: window, mainMenu: main) }
        defer { controller?.stop() }
#else
        try await record("fullscreen_install") {}
#endif
        try await record("directed_edge_and_chord") {
            pointer(.mouseMoved, at: NSPoint(x: 400, y: size.height - 8))
            pointer(.mouseMoved, at: NSPoint(x: 400, y: size.height - 1))
            keyboard(.flagsChanged, 58, "", .option)
            keyboard(.keyDown, 6, "Ω", .option, unmodified: "z")
            keyboard(.flagsChanged, 58)
        }
        try require(window.hoverCount == 2 && window.chordCount == 1 && surfaceCount() == 0,
                    "Hover overlapped the system menu path, or an existing Option chord was intercepted")
        try await record("option_release_opens") { option() }
#if CANDIDATE
        try require(surfaceCount() == 1 && window.firstResponder === button("文件") &&
                    button("文件")?.toolTip == "文件 · ⌥F", "Option release did not focus File with the shared mnemonic")
#else
        try require(surfaceCount() == 0 && window.firstResponder === source, "Baseline unexpectedly had a local menu")
#endif
        try await record("escape_restores") { keyboard(.keyDown, 53, "\u{1b}") }
        try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                    "Dismissal lost the source selection or responder")
        try await record("option_view_opens") {
            keyboard(.flagsChanged, 58, "", .option)
            keyboard(.keyDown, 9, "√", .option, unmodified: "v")
            keyboard(.flagsChanged, 58)
        }
#if CANDIDATE
        try require(surfaceCount() == 1 && button("不可用选项")?.isEnabled == false &&
                    window.firstResponder === button("其他视图选项") && button("主题")?.frame.width ?? 0 > 80,
                    "Option+V did not reuse the validated View commands or focus the first enabled command")
        keyboard(.keyDown, 125)
        try require(window.firstResponder === button("主题"), "Down did not focus the next available command")
        keyboard(.keyDown, 36, "\r")
        try require(button("浅色主题") != nil, "Return did not open the Theme submenu")
        keyboard(.keyDown, 53, "\u{1b}")
        try require(window.firstResponder === button("主题") && button("浅色主题") == nil,
                    "Escape did not restore the originally selected parent item")
        keyboard(.keyDown, 53, "\u{1b}")
        try require(surfaceCount() == 1 && window.firstResponder === button("视图"), "Escape did not restore View group focus")
        keyboard(.keyDown, 53, "\u{1b}")
        try require(surfaceCount() == 0 && window.firstResponder === source, "Final Escape did not restore source")

        option(61)
        try require(surfaceCount() == 1, "Right Option was not recognized")
        option(61)
        try require(surfaceCount() == 0 && window.firstResponder === source, "Second Right Option did not dismiss")
        option()
        keyboard(.keyDown, 36, "\r")
        keyboard(.keyDown, 36, "\r")
        try require(source.received?.0 == "original command object" && source.received?.1 == selection,
                    "Existing menu action did not reach its original source and sender")
        try require(surfaceCount() == 0 && window.firstResponder === source, "Selecting a command left the menu open")

        option()
        pointer(.leftMouseDown, at: NSPoint(x: 790, y: 5))
        pointer(.leftMouseUp, at: NSPoint(x: 790, y: 5))
        try require(surfaceCount() == 0, "A click in the document did not dismiss the local menu")
        keyboard(.flagsChanged, 58, "", .option)
        pointer(.leftMouseDown, at: NSPoint(x: 790, y: 5), flags: .option)
        pointer(.leftMouseUp, at: NSPoint(x: 790, y: 5), flags: .option)
        keyboard(.flagsChanged, 58)
        try require(surfaceCount() == 0, "Option-click release opened the menu")

        let field = NSTextField(frame: NSRect(x: 50, y: 300, width: 200, height: 24))
        field.stringValue = "继续编辑这一项"
        content.addSubview(field)
        try require(window.makeFirstResponder(field), "Could not start the current text field editor")
        guard let fieldEditor = field.currentEditor() as? NSTextView else { throw Failure("Missing real field editor") }
        fieldEditor.setSelectedRange(selection)
        option()
        keyboard(.keyDown, 53, "\u{1b}")
        try require((field.currentEditor() as? NSTextView)?.selectedRange() == selection,
                    "Returning from the menu lost the field editor selection")

        controller?.stop()
        option()
        try require(surfaceCount() == 0, "Exiting fullscreen left an active keyboard monitor")
        print("PASS scoped native keyboard, validated commands, nested Escape, responder, pointer, and teardown")
#endif
        withExtendedLifetime(disabled) {}
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
