import AppKit
import Darwin

@MainActor private final class FixtureWindow: TeXeedWindow {
    var fixtureKey = true
    override var isKeyWindow: Bool { fixtureKey }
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
#if SETTINGS
        app.setActivationPolicy(.prohibited)
#else
        let environment = ProcessInfo.processInfo.environment
        let isolated = environment["TEXEED_FULLSCREEN_ARROWS"] != nil || environment["TEXEED_FULLSCREEN_ENDS"] != nil
        app.setActivationPolicy(isolated ? .prohibited : .accessory)
#endif
        Task {
            do {
#if SETTINGS
                try await runSettings()
#else
                try await run()
#endif
                exit(0)
            }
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
        content.additionalSafeAreaInsets = NSEdgeInsets(top: 32, left: 18, bottom: 0, right: 0)
        let source = FixtureSource(frame: NSRect(origin: .zero, size: size))
        source.string = "待保存的稿件"
        let selection = NSRange(location: 2, length: 3)
        source.setSelectedRange(selection)
        source.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(source)
        NSLayoutConstraint.activate([
            source.topAnchor.constraint(equalTo: content.topAnchor),
            source.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            source.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            source.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        window.contentView = content
        content.layoutSubtreeIfNeeded()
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
        let typesetting = menu("排版", "b")
        _ = menu("帮助", "h")
        let ai = menu("AI", "a")
        let original = NSMenuItem(title: "保存稿件", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "s")
        original.representedObject = "original command object"
        files.addItem(original)
        typesetting.addItem(NSMenuItem(title: "设置…", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: ""))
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
        func edgeView() -> NSView? {
            content.subviews.first { view in
                view.trackingAreas.contains { $0.owner as? NSView === view && $0.options.contains(.activeInKeyWindow) }
            }
        }
        weak var trackingOwner: NSView?
        func hover(at position: NSPoint) {
            let point = content.convert(position, to: nil)
            let event = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              trackingNumber: 0, userData: nil)!
            trackingOwner?.mouseEntered(with: event)
            pointer(.mouseMoved, at: point)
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

#if HAS_MENU
        var controller: FullscreenMenu?
        try await record("fullscreen_install") {
            controller = FullscreenMenu(window: window, mainMenu: main)
            content.layoutSubtreeIfNeeded()
            trackingOwner = edgeView()
        }
        defer { controller?.stop() }
        if let mode = ProcessInfo.processInfo.environment["TEXEED_FULLSCREEN_ENDS"] {
            let first = "其他视图选项"
            let last = "视图命令 24"
            for number in 1...24 {
                view.addItem(withTitle: "视图命令 \(number)", action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "")
            }
            let lastDisabled = NSMenuItem(title: "最后停用项", action: #selector(FixtureCommand.disabled), keyEquivalent: "")
            lastDisabled.target = disabled
            view.addItem(lastDisabled)
            func navigationKey(_ code: UInt16, _ character: Int) {
                keyboard(.keyDown, code, String(UnicodeScalar(character)!))
            }
            func home() { navigationKey(115, NSHomeFunctionKey) }
            func end() { navigationKey(119, NSEndFunctionKey) }
            func escape() { keyboard(.keyDown, 53, "\u{1b}") }
            let supported = mode == "candidate"
            option()
            end()
            try require(window.firstResponder === button(supported ? "AI" : "文件"), "End did not reach the last heading")
            if !supported { navigationKey(124, NSRightArrowFunctionKey) }
            home()
            try require(window.firstResponder === button(supported ? "TeXeed" : "编辑"), "Home did not reach the first heading")
            escape()
            keyboard(.flagsChanged, 58, "", .option)
            keyboard(.keyDown, 9, "v", .option)
            keyboard(.flagsChanged, 58)
            try require(window.firstResponder === button(first), "View did not focus the first enabled command")
            try await record("end_from_first") { end() }
            try require(window.firstResponder === button(supported ? last : first), "End did not select the last enabled command")
            if supported { home() }
            try await record("equivalent_last") { if supported { end() } else { navigationKey(126, NSUpArrowFunctionKey) } }
            try require(window.firstResponder === button(last) && (button(last)?.visibleRect.height ?? 0) > 0,
                        "The last enabled command is not focused and visible")
            try await record("home_from_last") { home() }
            try require(window.firstResponder === button(supported ? first : last), "Home did not select the first enabled command")
            if supported { end() }
            try await record("equivalent_first") { if supported { home() } else { navigationKey(125, NSDownArrowFunctionKey) } }
            try require(window.firstResponder === button(first) && (button(first)?.visibleRect.height ?? 0) > 0,
                        "The first enabled command is not focused and visible")
            escape()
            escape()
            try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection && source.received == nil,
                        "Menu navigation changed the source focus, selection or command state")
            print("PASS \(mode): Home and End for headings and a scrollable command group")
            withExtendedLifetime(disabled) {}
            return
        }
        if let mode = ProcessInfo.processInfo.environment["TEXEED_FULLSCREEN_ARROWS"] {
            func addGroup(to menu: NSMenu, title: String, first: String? = nil) {
                let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let list = NSMenu(title: title)
                if let first {
                    list.addItem(withTitle: first, action: #selector(FixtureSource.useOriginalItem(_:)), keyEquivalent: "")
                }
                parent.submenu = list
                menu.addItem(parent)
            }
            choices.insertItem(withTitle: "One Dark Pro Ristretto", action: #selector(FixtureSource.useOriginalItem(_:)),
                               keyEquivalent: "", at: 0)
            addGroup(to: view, title: "空子菜单")
            addGroup(to: view, title: "仅停用子菜单")
            let disabledLabels = ["第一个停用子项", "第二个停用子项"]
            for label in disabledLabels {
                let item = NSMenuItem(title: label, action: #selector(FixtureCommand.disabled), keyEquivalent: "")
                item.target = disabled
                view.items.last?.submenu?.addItem(item)
            }
            addGroup(to: files, title: "最近打开", first: "main.tex — ResearchNote")
            addGroup(to: ai, title: "AI 历史", first: "管理 AI 会话历史")
            func arrow(_ code: UInt16, _ character: Int) {
                keyboard(.keyDown, code, String(UnicodeScalar(character)!))
            }
            func right() { arrow(124, NSRightArrowFunctionKey) }
            func left() { arrow(123, NSLeftArrowFunctionKey) }
            func down() { arrow(125, NSDownArrowFunctionKey) }
            func escape() { keyboard(.keyDown, 53, "\u{1b}") }
            func openGroup(_ key: UInt16, _ letter: String) {
                keyboard(.flagsChanged, 58, "", .option)
                keyboard(.keyDown, key, letter, .option, unmodified: letter)
                keyboard(.flagsChanged, 58)
            }
            let supported = mode != "baseline"
            option()
            try require(window.firstResponder === button("文件"), "Option did not focus the File heading")
            right()
            try require(window.firstResponder === button("编辑"), "Right did not move between headings")
            left()
            try require(window.firstResponder === button("文件"), "Left did not move between headings")
            escape()

            openGroup(9, "v")
            try require(window.firstResponder === button("其他视图选项"), "View did not focus the first enabled command")
            right()
            try require(source.received == nil && window.firstResponder === button("其他视图选项"), "Right activated a leaf command")
            down()
            try require(window.firstResponder === button("主题"), "Down did not reach the Theme group")
            try await record("right_theme") { right() }
            try require(supported ? window.firstResponder === button("One Dark Pro Ristretto")
                                  : window.firstResponder === button("主题") && button("One Dark Pro Ristretto") == nil,
                        "Unexpected Right behavior in Theme")
            // Both inputs start on the same nested row for the parent-navigation measurement.
            if !supported { keyboard(.keyDown, 36, "\r") }
            try require(window.firstResponder === button("One Dark Pro Ristretto"), "Theme did not enter via its existing Return gesture")
            try await record("left_theme") { left() }
            try require(supported ? window.firstResponder === button("主题")
                                  : window.firstResponder === button("One Dark Pro Ristretto"),
                        "Unexpected Left behavior in Theme")
            if !supported { escape() }
            down()
            try require(window.firstResponder === button("空子菜单"), "Down did not focus the empty group")
            right()
            try require(window.firstResponder === button("空子菜单") && source.received == nil,
                        "Right entered an empty group or ran a command")
            down()
            let disabledGroup = "仅停用子菜单"
            try require(window.firstResponder === button(disabledGroup), "Down did not reach the disabled command group")
            try await record("right_disabled") { right() }
            func checkDisabledRows() throws {
                content.layoutSubtreeIfNeeded()
                try require(disabledLabels.allSatisfy { button($0)?.isEnabled == false && (button($0)?.bounds.height ?? 0) > 0 },
                            "The disabled group did not show both unavailable items")
            }
            if mode == "candidate" {
                try checkDisabledRows()
                try require(window.firstResponder is NSStackView,
                            "The disabled list did not keep keyboard focus: \(String(describing: window.firstResponder))")
            } else {
                try require(window.firstResponder === button(disabledGroup) && disabledLabels.allSatisfy { button($0) == nil },
                            "The baseline unexpectedly expanded the disabled group")
                let parent = button(disabledGroup)
                parent?.sendAction(parent?.action, to: parent?.target)
                content.layoutSubtreeIfNeeded()
                try checkDisabledRows()
            }
            try await record("left_disabled") { left() }
            if mode == "candidate" {
                try require(window.firstResponder === button(disabledGroup) && disabledLabels.allSatisfy { button($0) == nil },
                            "Left did not return from the disabled list to its exact parent")
                right()
                try checkDisabledRows()
            } else {
                try checkDisabledRows()
            }
            escape()
            try require(window.firstResponder === button(disabledGroup) && source.received == nil,
                        "Escape did not return to the disabled list's parent")
            escape()
            try require(window.firstResponder === button("视图"), "Escape did not return to the View heading")
            escape()

            for (heading, code, key, group, first) in [
                ("文件", UInt16(3), "f", "最近打开", "main.tex — ResearchNote"),
                ("AI", UInt16(0), "a", "AI 历史", "管理 AI 会话历史")
            ] {
                openGroup(code, key)
                if heading == "文件" { down() }
                try require(window.firstResponder === button(group), "Could not focus \(group)")
                try await record("right_\(key)") { right() }
                try require(supported ? window.firstResponder === button(first) : window.firstResponder === button(group) && button(first) == nil,
                            "Unexpected Right behavior in \(group)")
                if !supported { keyboard(.keyDown, 36, "\r") }
                escape()
                try require(window.firstResponder === button(group), "Nested Escape lost the \(group) focus")
                escape()
                try require(window.firstResponder === button(heading), "Second Escape did not return to \(heading)")
                escape()
                try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                            "Dismissing \(heading) lost the source focus or selection")
            }
            openGroup(9, "v")
            down()
            let themeButton = button("主题")
            try await record("equivalent_open_theme") {
                if supported { right() } else { themeButton?.sendAction(themeButton?.action, to: themeButton?.target) }
            }
            try require(window.firstResponder === button("One Dark Pro Ristretto"), "Matched open did not focus the first theme")
            try await record("equivalent_return_theme") { if supported { left() } else { escape() } }
            try require(window.firstResponder === button("主题"), "Matched return did not focus the parent Theme item")
            try require(source.received == nil, "An arrow converted navigation into an action")
            print("PASS \(mode): native Left/Right on Theme, recent documents and AI history, plus empty and leaf controls")
            withExtendedLifetime(disabled) {}
            return
        }
#else
        try await record("fullscreen_install") {}
#endif
        let safeArea = content.safeAreaRect
        try require(safeArea.maxY == size.height - 32, "The simulated physical top inset is missing")
        func edgePoint(_ distance: CGFloat) -> NSPoint { NSPoint(x: safeArea.midX, y: safeArea.maxY - distance) }
        let edge = trackingOwner
#if CANDIDATE
        try require(edge?.frame == NSRect(x: safeArea.minX, y: safeArea.maxY - 3, width: safeArea.width, height: 3),
                    "Tracking band \(String(describing: edge?.frame)) did not match the safe area \(safeArea)")
        try require(edge?.hitTest(edgePoint(1)) == nil, "Tracking view intercepted pointer hits")
        window.fixtureKey = false
        hover(at: edgePoint(1))
        window.fixtureKey = true
        try require(surfaceCount() == 0, "A non-key window revealed the menu")
#else
        try require(edge == nil, "The baseline unexpectedly had top-edge tracking")
#endif
        let outside = NSPoint(x: safeArea.midX, y: size.height - 1)
        try await record("hover_outside_safe_area") { hover(at: outside) }
        try require(surfaceCount() == 0, "The system-owned top inset revealed the application menu")
        try await record("hover_y8") { hover(at: edgePoint(8)) }
        try require(surfaceCount() == 0 && window.hoverCount >= 2, "Hover 8 points below the safe top was not routed to the document")
        let dragStart = content.convert(edgePoint(8), to: nil)
        let dragEnd = content.convert(edgePoint(1), to: nil)
        pointer(.leftMouseDown, at: dragStart)
        pointer(.leftMouseDragged, at: dragEnd)
        pointer(.leftMouseUp, at: dragEnd)
        try require(surfaceCount() == 0, "Dragging into the top edge revealed the menu")
        try await record("hover_y1") { hover(at: edgePoint(1)) }
#if CANDIDATE
        try require(surfaceCount() == 1 && window.firstResponder === source && source.selectedRange() == selection,
                    "Hover did not reveal the menu or disturbed the source responder and selection")
        try require(button("排版") != nil, "Pointer reveal did not use the shared typesetting menu")
#else
        try require(surfaceCount() == 0, "The baseline unexpectedly opened its menu on hover")
#endif
        let menuCount = surfaceCount()
        try await record("hover_move_away") { hover(at: edgePoint(155)) }
        try require(surfaceCount() == menuCount && window.firstResponder === source, "Leaving the edge changed focus or menu visibility")
        try await record("hover_escape") { keyboard(.keyDown, 53, "\u{1b}") }
        try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                    "Dismissing hover with Escape changed the source")
        try await record("hover_outside_click") {
            hover(at: edgePoint(1))
            pointer(.leftMouseDown, at: NSPoint(x: 790, y: 5))
            pointer(.leftMouseUp, at: NSPoint(x: 790, y: 5))
        }
        try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                    "An outside click did not dismiss the hover menu cleanly")
        try await record("ordinary_option_chord") {
            keyboard(.flagsChanged, 58, "", .option)
            keyboard(.keyDown, 6, "Ω", .option, unmodified: "z")
            keyboard(.flagsChanged, 58)
        }
        try require(window.chordCount == 1 && surfaceCount() == 0, "An existing Option chord was intercepted")
        try await record("option_release_opens") { option() }
#if HAS_MENU
        try require(surfaceCount() == 1 && window.firstResponder === button("文件") &&
                    button("文件")?.toolTip == "文件 · ⌥F", "Option release did not focus File with the shared mnemonic")
#else
        try require(surfaceCount() == 0 && window.firstResponder === source, "Baseline unexpectedly had a local menu")
#endif
        try await record("escape_restores") { keyboard(.keyDown, 53, "\u{1b}") }
        try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                    "Dismissal lost the source selection or responder")
#if HAS_MENU
        hover(at: edgePoint(1))
        keyboard(.flagsChanged, 58, "", .option)
        keyboard(.keyDown, 11, "∫", .option, unmodified: "b")
        keyboard(.flagsChanged, 58)
        try require(surfaceCount() == 1 && window.firstResponder === button("设置…"),
                    "Option+B did not open the typesetting submenu")
        keyboard(.keyDown, 53, "\u{1b}")
        keyboard(.keyDown, 53, "\u{1b}")
        try require(surfaceCount() == 0 && window.firstResponder === source && source.selectedRange() == selection,
                    "Option+B Escape did not recover the original source")
#endif

        try await record("option_view_opens") {
            keyboard(.flagsChanged, 58, "", .option)
            keyboard(.keyDown, 9, "√", .option, unmodified: "v")
            keyboard(.flagsChanged, 58)
        }
#if HAS_MENU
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
        hover(at: edgePoint(1))
        try require(surfaceCount() == 0 && edgeView() == nil, "Exiting fullscreen left an active menu monitor or tracking band")
        print("PASS scoped native keyboard, validated commands, nested Escape, responder, pointer, and teardown")
#endif
        withExtendedLifetime(disabled) {}
    }

#if SETTINGS
    static func runSettings() async throws {
        let window = FixtureWindow(contentRect: NSRect(x: -4000, y: 30, width: 800, height: 580),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        content.additionalSafeAreaInsets = NSEdgeInsets(top: 32, left: 18, bottom: 0, right: 0)
        let source = FixtureSource(frame: content.bounds)
        source.string = "待保存的稿件"
        let selection = NSRange(location: 2, length: 3)
        source.setSelectedRange(selection)
        content.addSubview(source)
        window.contentView = content
        window.orderBack(nil)
        try require(window.makeFirstResponder(source), "Could not focus source in the settings fixture")
        let delegate = AppDelegate(window: window)
        delegate.installFullscreenFixtureMenu()
        func event(_ name: Notification.Name) -> Notification { Notification(name: name, object: window) }
        delegate.windowWillEnterFullScreen(event(NSWindow.willEnterFullScreenNotification))
        delegate.windowDidEnterFullScreen(event(NSWindow.didEnterFullScreenNotification))
        content.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func click(_ name: String, in container: NSView) throws {
            guard let button = descendants(container).compactMap({ $0 as? NSButton })
                .first(where: { $0.title == name }), let parent = button.superview else {
                throw Failure("Missing actual button \(name)")
            }
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: parent)
            try require(button.isEnabled && button.hitTest(center) === button, "Actual button \(name) was not hittable")
            button.performClick(nil)
        }
        func waitForSheet(open: Bool) async throws {
            for _ in 0..<100 {
                if (window.attachedSheet != nil) == open { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw Failure("Actual typesetting sheet did not \(open ? "open" : "close")")
        }
        guard let edge = content.subviews.first(where: { !$0.trackingAreas.isEmpty }) else {
            throw Failure("Production full-screen lifecycle did not create a tracking area")
        }
        let hover = edge.convert(NSPoint(x: edge.bounds.midX, y: edge.bounds.maxY - 1), to: nil)
        let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: hover, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            trackingNumber: 0, userData: nil)!
        edge.mouseEntered(with: entered)
        content.layoutSubtreeIfNeeded()
        try require(window.firstResponder === source && source.selectedRange() == selection,
                    "Production hover changed the source")
        try click("排版", in: content)
        content.layoutSubtreeIfNeeded()
        try click("设置…", in: content)
        try await waitForSheet(open: true)
        guard let settings = window.attachedSheet?.contentView else { throw Failure("No actual settings view") }
        let controls = descendants(settings)
        try require(controls.compactMap({ $0 as? NSButton }).contains { $0.title == "PDF 自动裁边" } &&
                    controls.contains { $0.accessibilityLabel() == "自动宽度上限（厘米）" },
                    "The real typesetting settings controls were absent")
        try click("取消", in: settings)
        try await waitForSheet(open: false)
        try require(window.projectWindowPlacement.fullscreen && window.firstResponder === source && source.selectedRange() == selection,
                    "Cancel changed full-screen placement or the original source selection")
        if let recent = ProcessInfo.processInfo.environment["TEXEED_FULLSCREEN_PRODUCTION_RECENT"] {
            func key(_ type: NSEvent.EventType, _ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) {
                let input = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: text,
                                             charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
                NSApp.sendEvent(input)
            }
            func arrow(_ code: UInt16, _ character: Int) { key(.keyDown, code, String(UnicodeScalar(character)!)) }
            func focusedName() -> String? { (window.firstResponder as? NSButton)?.accessibilityLabel() }
            func selectGroup(_ code: UInt16, _ letter: String, _ group: String) throws {
                key(.flagsChanged, 58, "", flags: .option)
                key(.keyDown, code, letter, flags: .option)
                key(.flagsChanged, 58, "")
                for _ in 0..<12 where focusedName() != group { arrow(125, NSDownArrowFunctionKey) }
                try require(focusedName() == group, "Could not focus production \(group)")
            }
            try selectGroup(0, "a", "AI 历史")
            arrow(124, NSRightArrowFunctionKey)
            content.layoutSubtreeIfNeeded()
            let disabledRows = descendants(content).compactMap { $0 as? NSButton }.filter { !$0.isEnabled && $0.bounds.height > 0 }
            try require(window.firstResponder is NSStackView &&
                        ["暂无发送记录", "管理 AI 会话历史"].allSatisfy { name in disabledRows.contains { $0.title == name } },
                        "The welcome AI history focus or disabled rows changed: \(String(describing: window.firstResponder)), \(disabledRows.map(\.title))")
            arrow(123, NSLeftArrowFunctionKey)
            try require(focusedName() == "AI 历史", "Left did not exit disabled production AI history")
            arrow(124, NSRightArrowFunctionKey)
            key(.keyDown, 53, "\u{1b}")
            try require(focusedName() == "AI 历史", "Escape did not exit disabled production AI history")
            key(.keyDown, 53, "\u{1b}")
            key(.keyDown, 53, "\u{1b}")
            try require(window.firstResponder === source && source.selectedRange() == selection,
                        "The welcome AI history changed the source control")

            delegate.openFullscreenTestProject(recent)
            for _ in 0..<150 {
                if delegate.fullscreenTestProjectReady { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(delegate.fullscreenTestProjectReady, "Could not open the isolated project through the bridge")
            for (code, letter, group, first) in [
                (UInt16(9), "v", "主题", "One Dark Pro Ristretto"),
                (UInt16(3), "f", "最近打开", "main.tex — ResearchNote"),
                (UInt16(0), "a", "AI 历史", "管理 AI 会话历史")
            ] {
                try selectGroup(code, letter, group)
                arrow(124, NSRightArrowFunctionKey)
                try require(focusedName() == first, "Right did not enter production \(group)")
                arrow(123, NSLeftArrowFunctionKey)
                try require(focusedName() == group, "Left did not return to production \(group)")
                key(.keyDown, 53, "\u{1b}")
                key(.keyDown, 53, "\u{1b}")
                try require(window.firstResponder === source && source.selectedRange() == selection,
                            "Production \(group) navigation changed the source")
            }
            print("PASS production disabled welcome group and enabled Theme, recent projects and AI history navigation")
        }
        delegate.windowWillExitFullScreen(event(NSWindow.willExitFullScreenNotification))
        delegate.windowDidExitFullScreen(event(NSWindow.didExitFullScreenNotification))
        edge.mouseEntered(with: entered)
        try require(!window.projectWindowPlacement.fullscreen && edge.superview == nil &&
                    !descendants(content).contains { $0.accessibilityLabel() == "全屏菜单" },
                    "Exiting full-screen left the tracking view or menu")
        window.orderOut(nil)
        print("PASS isolated production menu → settings → Cancel, source selection and full-screen callback lifecycle")
    }
#endif

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
