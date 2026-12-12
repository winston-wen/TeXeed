import AppKit
import Darwin
import ObjectiveC

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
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
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func awaitValue<T>(_ label: String, _ value: () async throws -> T?) async throws -> T {
        for _ in 0..<200 {
            if let found = try await value() { return found }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("Timed out waiting for \(label)")
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    static func run() async throws {
        let baseline = CommandLine.arguments.contains("--baseline")
        let baselineGlyph = CommandLine.arguments.contains("--baseline-glyph")
        let testActions = CommandLine.arguments.contains("--actions")
        let numberPerformance = CommandLine.arguments.contains("--number-performance")
        let keyboardContext = CommandLine.arguments.contains("--keyboard-context")
        let menuKey = CommandLine.arguments.contains("--menu-key")
        let shiftControl = CommandLine.arguments.contains("--shift-control")
        let keyboardActions = CommandLine.arguments.contains("--keyboard-actions")
        let richTableCopy = CommandLine.arguments.contains("--rich-table-copy")
        let tableCopy = richTableCopy || CommandLine.arguments.contains("--table-copy")
        let workspace = NSWorkspace.shared
        let process = ProcessInfo.processInfo.processIdentifier
        let foregroundTable = richTableCopy && !baseline
        let previous = workspace.frontmostApplication
        defer {
            if foregroundTable, NSApp.isActive, previous?.processIdentifier != process {
                previous?.activate(from: .current, options: [])
            }
        }
        let probeStartedFrontmost = workspace.frontmostApplication?.processIdentifier == process
        var activatedProbe = false
        let activation = workspace.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                  object: nil, queue: .main) { event in
            MainActor.assumeIsolated {
                if (event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier == process {
                    activatedProbe = true
                }
            }
        }
        defer { workspace.notificationCenter.removeObserver(activation) }
        func focusObservation() -> [String: Bool] {
            ["startedFrontmost": probeStartedFrontmost, "activationObserved": activatedProbe,
             "endedFrontmost": workspace.frontmostApplication?.processIdentifier == process]
        }
        let draft = testActions ? "等待中的本地草稿" : "原会话未发送草稿"
        let waitingText = "等待答题的普通回答正文"
        let window = ProbeWindow(contentRect: NSRect(x: -2400, y: 60, width: 970, height: 900),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        let host = try require(window.contentView, "Missing content view")
        let pane = AIWorkspaceView(frame: host.bounds)
        host.addSubview(pane)
        if foregroundTable {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            _ = try await awaitValue("the table fixture is active") {
                NSApp.keyWindow === window && workspace.frontmostApplication?.processIdentifier == process ? true : nil
            }
        } else {
            window.orderBack(nil)
        }
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: CommandLine.arguments[1], selecting: "context-fixture")
        func bookmarkContents() -> NSView? {
            (window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.AddBookmark" } ?? window.attachedSheet)?.contentView
        }

        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let viewport = try require(reader.enclosingScrollView?.contentView, "Missing reader viewport")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        _ = try await awaitValue("waiting turn and saved composer draft") {
            reader.string.contains("等待答题夹具") && composer.string == draft ? true : nil
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let source = reader.string as NSString
        let tag = source.range(of: "(6)")
        let unrelated = source.range(of: "前述")
        let completed = source.range(of: waitingText)
        let waiting = source.range(of: waitingText, options: .backwards)
        try check([tag, unrelated, completed, waiting].allSatisfy { $0.location != NSNotFound } && completed != waiting,
                  "Missing exact answer fixture")
        let storage = try require(reader.textStorage, "Missing storage")
        var display = NSRange(location: NSNotFound, length: 0)
        storage.enumerateAttribute(.texeedFormulaSource, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if (value as? String)?.contains("E=mc^2") == true { display = range }
        }
        try check(display.location != NSNotFound, "Missing display equation")

        @MainActor struct Tracked {
            let menu: NSMenu
            let titles: [String]
            let enabled: [Bool]
            let start: UInt64
        }
        var tracked: [Tracked] = []
        let observed = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                let items = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }
                tracked.append(.init(menu: menu, titles: items.map(\.title), enabled: items.map(\.isEnabled),
                                     start: DispatchTime.now().uptimeNanoseconds))
                let timer = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observed) }

        func point(_ range: NSRange, in target: AIReadingTextView? = nil) -> NSPoint {
            let rect = (target ?? reader).firstRect(forCharacterRange: range, actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        }
        let bodyMenu = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落"]
        let revisionMenu = ["整理这一段", "请 AI 改这一轮", "编辑历史"]
        let optionMenu = ["上传文件", "引用文件", "引用文件夹", "添加圈点说明", "全选圈点", "清理已完成圈点", "刷新模型", "AI 设置"]
        func visibleViews() -> [NSView] {
            views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        }
        func viewKinds() -> [String: Int] {
            Dictionary(grouping: visibleViews(), by: { String(describing: type(of: $0)) }).mapValues(\.count)
        }
        var results: [String: Any] = ["initialViews": viewKinds()]
        func sendPointer(_ name: String, at location: NSPoint, secondary: Bool) throws {
            let eventTypes: [NSEvent.EventType] = secondary ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
            for kind in eventTypes {
                let event = try require(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1), "Missing \(name) pointer event")
                NSApp.sendEvent(event)
            }
        }
        func measure(_ name: String, _ location: NSPoint, secondary: Bool = true,
                     expectMenu: Bool = true) throws -> Tracked? {
            let original = tracked.count
            let y = viewport.bounds.minY
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try sendPointer(name, at: location, secondary: secondary)
            let finished = DispatchTime.now().uptimeNanoseconds
            try check(tracked.count == original + (expectMenu ? 1 : 0),
                      "Unexpected native menu tracking for \(name): \(tracked.dropFirst(original).map(\.titles))")
            let hit = expectMenu ? tracked[original] : nil
            results[name] = ["titles": hit?.titles ?? [], "enabled": hit?.enabled ?? [],
                             "location": [reader.selectedRange().location, reader.selectedRange().length],
                             "openMs": Double((hit?.start ?? finished) - start) / 1e6, "netHeapBytes": heap() - before,
                             "visibleViews": visibleViews().count, "visibleControls": visibleViews().filter { $0 is NSControl }.count,
                             "viewportY": [y, viewport.bounds.minY]]
            try check(abs(y - viewport.bounds.minY) < 0.5, "Opening \(name) moved the reading viewport")
            return hit
        }
        func click(_ name: String, _ location: NSPoint, secondary: Bool = true) throws -> Tracked {
            try require(measure(name, location, secondary: secondary), "Missing native menu for \(name)")
        }

        if tableCopy {
            let expectedSource = richTableCopy
                ? "| A | B | C | D |\n|---|---|---|---|\n| 甲 | $x+2$ | | 约 {{text:fieldCopy}}（输出） |\n| 乙 | | | {{checkbox:fieldCheck:勾选确认}} |\n| 丙 | | | |"
                : "| A | B |\n|---|---|\n| 甲 | 乙 |"
            let expectedText = richTableCopy
                ? "A\nB\nC\nD\n甲\n $x+2$ \n约 {{text:fieldCopy}}（输出）\n乙\n{{checkbox:fieldCheck:勾选确认}}\n丙\n" : "A\nB\n甲\n乙\n"
            let earlier = source.range(of: "表前句。")
            let later = source.range(of: "表后句。")
            try check(earlier.location != NSNotFound && later.location != NSNotFound, "Missing adjacent table prose")
            reader.scrollRangeToVisible(earlier)
            let table = try await awaitValue("mounted table for right click") {
                views(pane).compactMap { $0 as? AIReadingTextView }
                    .first { $0 !== reader && $0.string.contains("甲") && $0.string.contains("乙") }
            }
            let practiceField: NSTextField?
            let practiceCheckbox: NSButton?
            if richTableCopy {
                practiceField = try await awaitValue("mounted practice field") {
                    views(pane).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "fieldCopy" }
                }
                practiceCheckbox = try await awaitValue("mounted practice checkbox") {
                    views(pane).compactMap { $0 as? NSButton }.first { $0.title == "勾选确认" }
                }
                try check(practiceField?.stringValue == "留在练习里的答案" && practiceCheckbox?.state == .on,
                          "Practice drafts did not load into the text field and checkbox")
            } else {
                practiceField = nil
                practiceCheckbox = nil
            }
            let visible = table.string as NSString
            let cell = visible.range(of: "甲")
            let y = viewport.bounds.minY
            var followUp: AIAnswerSelection?
            pane.onFollowUp = { followUp = $0 }
            for (name, control) in [("rightClickTable", false), ("controlClickTable", true)] {
                table.setSelectedRange(NSRange(location: cell.location, length: 0))
                let location = point(cell, in: table)
                let menu: NSMenu
                let popup: NSWindow?
                if richTableCopy && !baseline && !control {
                    try sendPointer(name, at: location, secondary: true)
                    popup = try require(window.childWindows?.first {
                        $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" && $0.isVisible
                    }, "Missing owned table menu")
                    let rows = popup?.contentView.map(views) ?? []
                    try check(rows.contains { $0.accessibilityLabel() == "复制所选" && $0.isAccessibilityEnabled() } &&
                              rows.contains { $0.accessibilityLabel() == "复制所在段落" && $0.isAccessibilityEnabled() },
                              "The open table popup disabled a copy command")
                } else {
                    popup = nil
                }
                if control || popup != nil {
                    let event = try require(NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown,
                        location: location, modifierFlags: control ? .control : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1), "Missing table context event")
                    menu = try require(table.menu(for: event), "Missing table view menu")
                } else {
                    menu = try click(name, location).menu
                }
                let copy = try require(menu.item(withTitle: "复制所选"), "Missing whole selection copy")
                let paragraph = try require(menu.item(withTitle: "复制所在段落"), "Missing cell copy")
                let cellRange = try require((paragraph.representedObject as? NSValue)?.rangeValue, "Missing cell range")
                try check(copy.isEnabled && copy.target === table && copy.action == #selector(NSText.copy(_:)) &&
                          paragraph.isEnabled && paragraph.target === table && visible.substring(with: cellRange) == "甲",
                          "The table menu did not target actual whole-table and cell commands")
                try check(table.selectedRange() == NSRange(location: 0, length: visible.length), "Right click did not select the full table")
                // The named pasteboard exercises the copy path without replacing the user's clipboard.
                let heapBefore = heap()
                let started = DispatchTime.now().uptimeNanoseconds
                let unicode = try require(table.formattedSelectionForClipboard(), "No table clipboard text")
                let copyMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
                let copyHeapBytes = heap() - heapBefore
                try check(unicode == (baseline ? expectedSource : expectedText), "Unexpected Unicode clipboard: \(unicode.debugDescription)")
                if richTableCopy && !baseline {
                    let board = NSPasteboard.withUniqueName()
                    defer { board.releaseGlobally() }
                    try check(table.writeSelection(to: board, types: table.writablePasteboardTypes) &&
                              board.string(forType: .string) == expectedText && board.availableType(from: [.rtf, .rtfd, .html]) == nil,
                              "The native table selection did not write only the expected Unicode text")
                    results[name + "PasteboardTypes"] = board.types?.map(\.rawValue)
                }
                if let popup, let root = popup.contentView {
                    let row = try require(views(root).first { $0.accessibilityLabel() == "开辟新会话" }, "Missing popup follow-up")
                    try check(row.accessibilityPerformPress(), "Popup follow-up did not dispatch")
                } else {
                    let branch = try require(menu.item(withTitle: "开辟新会话"), "Missing full-table follow-up")
                    menu.performActionForItem(at: menu.index(of: branch))
                }
                try check(followUp?.quote == expectedSource && followUp?.turnId == "keyboard-table",
                          "The ordinary clipboard result affected the raw follow-up source")
                results[name + "Output"] = ["unicode": unicode, "utf16": Array(unicode.utf16), "copyMs": copyMs,
                                            "copyHeapBytes": copyHeapBytes, "cell": visible.substring(with: cellRange),
                                            "selected": [0, visible.length], "followUp": followUp?.quote ?? "",
                                            "delivery": control ? "view menu callback" : popup == nil ? "native menu tracking" : "owned popup"]
            }
            reader.setSelectedRange(NSUnionRange(earlier, later))
            let across = try require(reader.formattedSelectionForClipboard(), "No prose and table clipboard text")
            let expectedAcross = "表前句。\n" + (baseline ? expectedSource + "\n" : expectedText) + "表后句。"
            try check(across == expectedAcross, "Across-table copy: \(across.debugDescription)")
            try check(abs(viewport.bounds.minY - y) < 0.5 && composer.string == draft,
                      "Copy or source command changed the reading position or main draft")
            if let practiceField, let practiceCheckbox {
                try check(practiceField.stringValue == "留在练习里的答案" && !across.contains(practiceField.stringValue) &&
                          practiceCheckbox.state == .on,
                          "Copy touched the practice draft")
                results["practiceDraftPreserved"] = true
                results["checkboxDraftPreserved"] = true
            }
            results["outerCopy"] = across
            results["focus"] = focusObservation()
            if foregroundTable {
                try check(NSApp.keyWindow === window && workspace.frontmostApplication?.processIdentifier == process,
                          "Copy or follow-up changed the active table window")
            } else {
                try check(!focusObservation().values.contains(true), "The offscreen test activated")
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), as: UTF8.self))
            return
        }

        if menuKey {
            let method = try require(class_getInstanceMethod(AIReadingTextView.self, #selector(AIReadingTextView.copyContextRange(_:))),
                                     "Could not inspect the copy command")
            var copied: String?
            let capture: @convention(block) (AIReadingTextView, NSMenuItem) -> Void = { target, item in
                if let range = (item.representedObject as? NSValue)?.rangeValue {
                    copied = (target.string as NSString).substring(with: range)
                }
            }
            let replacement = imp_implementationWithBlock(capture)
            let implementation = method_setImplementation(method, replacement)
            defer { method_setImplementation(method, implementation); imp_removeBlock(replacement) }
            func ownedMenu() -> NSWindow? {
                window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" }
            }
            func press(_ code: UInt16, _ character: String, flags: NSEvent.ModifierFlags = [], on target: NSWindow) throws {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                    characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "Missing menu key event")
                NSApp.sendEvent(event)
            }
            func testMenu(_ name: String, in target: NSTextView, selection: NSRange, commands: [String], enabled: [Bool],
                          usingShift: Bool = false, expectedCopy: String? = nil) async throws {
                try check(selection.location != NSNotFound && window.makeFirstResponder(target), "Could not focus \(name)")
                target.setSelectedRange(selection)
                let y = viewport.bounds.minY
                let horizontal = target.enclosingScrollView?.contentView.bounds.minX
                let before = heap(), start = DispatchTime.now().uptimeNanoseconds
                let shift = usingShift || shiftControl
                try press(shift ? 109 : 110, shift ? "\u{F70D}" : "\u{F735}", flags: shift ? .shift : [], on: window)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                let panel = ownedMenu()
                let rows = panel?.contentView.map(views)?.filter { $0.accessibilityRole() == .menuItem }
                    .sorted { $0.frame.minY < $1.frame.minY } ?? []
                let opens = !baseline || shift
                try check(opens ? panel != nil && rows.compactMap { $0.accessibilityLabel() } == commands &&
                    Array(rows.prefix(enabled.count)).map { $0.isAccessibilityEnabled() } == enabled : panel == nil,
                          "Unexpected keyboard menu or command state for \(name): \(rows.compactMap { $0.accessibilityLabel() })")
                try check(window.firstResponder === target && target.selectedRange() == selection && abs(viewport.bounds.minY - y) < 0.5 &&
                    target.enclosingScrollView?.contentView.bounds.minX == horizontal, "The menu changed focus, selection or viewport in \(name)")
                let bytes = heap() - before
                copied = nil
                if let panel, let expectedCopy {
                    let copy = try require(rows.first { $0.accessibilityLabel() == "复制所在段落" }, "No paragraph command in \(name)")
                    try check(copy.accessibilityPerformPress() && copied == expectedCopy,
                              "The command in \(name) copied \(String(describing: copied))")
                    if ownedMenu() != nil { try press(53, "\u{1b}", on: panel) }
                } else if let panel { try press(53, "\u{1b}", on: panel) }
                try await Task.sleep(for: .milliseconds(75))
                try check(ownedMenu() == nil && window.firstResponder === target && target.selectedRange() == selection,
                          "Closing the menu changed focus or selection for \(name)")
                results[name] = ["shown": panel != nil, "dispatchMs": elapsed, "netHeapBytes": bytes,
                    "settledMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                    "settledHeapBytes": heap() - before,
                    "menuRows": rows.count, "visibleViews": visibleViews().count,
                    "copied": copied ?? "", "focusAndViewportPreserved": true]
            }
            let commands = bodyMenu + revisionMenu
            let caretCommands = [true, false, false, false, true, true, true, true]
            reader.scrollRangeToVisible(completed)
            try await testMenu("freshAnswerCaret", in: reader, selection: NSRange(location: completed.location + 2, length: 0),
                         commands: commands, enabled: caretCommands, expectedCopy: waitingText + "。")
            try sendPointer("earlier paragraph", at: point(completed), secondary: true)
            let pointer = try require(ownedMenu(), "Pointer did not open the earlier paragraph menu")
            try press(53, "\u{1b}", on: pointer)
            let alternateText = "另一个可复制的段落。"
            let alternate = source.range(of: alternateText)
            try check(alternate.location != NSNotFound, "Missing adjacent paragraph")
            reader.scrollRangeToVisible(alternate)
            let caret = NSRange(location: alternate.location + 2, length: 0)
            try await testMenu("caretAfterPointer", in: reader, selection: caret, commands: commands, enabled: caretCommands, expectedCopy: alternateText)
            try await testMenu("shiftF10AfterPointer", in: reader, selection: caret, commands: commands, enabled: caretCommands,
                         usingShift: true, expectedCopy: alternateText)
            let table = try require(views(pane).compactMap { $0 as? AIReadingTextView }
                .first { $0 !== reader && $0.string.contains("右栏词句") }, "Missing native table reader")
            let cell = (table.string as NSString).range(of: "右栏词句")
            try await testMenu("tableCaret", in: table, selection: NSRange(location: cell.location, length: 0),
                         commands: commands, enabled: caretCommands, expectedCopy: "右栏词句")
            try await testMenu("tableSelection", in: table, selection: NSRange(location: cell.location, length: 3),
                               commands: commands, enabled: Array(repeating: true, count: commands.count))
            try await testMenu("composer", in: composer, selection: NSRange(location: 0, length: 2),
                         commands: ["剪切(T)", "复制(C)", "粘贴(P)"], enabled: [true, true])
            if keyboardActions {
                let options = try require(views(pane).first { $0.accessibilityLabel() == "添加圈点与对话操作" }, "Missing composer add button")
                try check(window.makeFirstResponder(options), "Could not focus add button")
                try press(110, "\u{F735}", on: window)
                let optionsMenu = try require(window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.OptionsPopup" },
                                              "Menu key did not open the composer options")
                try press(53, "\u{1b}", on: optionsMenu)
                try check(window.firstResponder === options, "Closing options changed focus")

                reader.scrollRangeToVisible(alternate)
                try check(window.makeFirstResponder(reader), "Could not focus the paragraph for revision")
                reader.setSelectedRange(caret)
                try press(110, "\u{F735}", on: window)
                let paragraphMenu = try require(ownedMenu()?.contentView, "Missing paragraph menu")
                let edit = try require(views(paragraphMenu).first { $0.accessibilityLabel() == "整理这一段" }, "Missing revision command")
                try check(edit.accessibilityPerformPress(), "Could not invoke revision command")
                let editor = try await awaitValue("editable paragraph mounted") {
                    views(pane).compactMap { $0 as? NSTextView }.first { $0 !== composer && $0.isEditable && $0.string.contains(alternateText) }
                }
                try check(window.makeFirstResponder(editor), "Could not focus the revision editor")
                editor.setSelectedRange(NSRange(location: 1, length: 2))
                try press(110, "\u{F735}", on: window)
                let revisionMenu = try require(ownedMenu(), "Menu key did not open the revision editor commands")
                try press(53, "\u{1b}", on: revisionMenu)
                try check(window.firstResponder === editor && editor.selectedRange() == NSRange(location: 1, length: 2),
                          "Revision menu changed the editor's selection or focus")
                results["optionsAndRevisionMenu"] = true
            }
            try check(composer.string == draft, "The menu changed the composer draft")
            print(String(decoding: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), as: UTF8.self))
            return
        }

        if keyboardContext {
            let body = bodyMenu + revisionMenu
            let table = try require(views(pane).compactMap { $0 as? AIReadingTextView }
                .first { $0 !== reader && $0.string.contains("右栏词句") }, "Missing native table reader")
            func key(_ name: String, in target: AIReadingTextView, selection: NSRange,
                     menuTitle: [String], enabled: [Bool], affinity: NSSelectionAffinity? = nil) throws -> Tracked? {
                try check(selection.location != NSNotFound, "No fixture for \(name)")
                try check(window.makeFirstResponder(target), "Could not focus \(name)")
                if let affinity {
                    target.setSelectedRanges([NSValue(range: selection)], affinity: affinity, stillSelecting: false)
                } else {
                    target.setSelectedRange(selection)
                }
                let initial = tracked.count
                let y = viewport.bounds.minY
                let before = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{F70D}", charactersIgnoringModifiers: "\u{F70D}", isARepeat: false, keyCode: 109),
                    "Could not make Shift+F10")
                NSApp.sendEvent(event)
                let end = DispatchTime.now().uptimeNanoseconds
                let hits = Array(tracked.dropFirst(initial))
                try check(baseline ? hits.isEmpty : hits.count == 1 && hits[0].titles == menuTitle && hits[0].enabled == enabled,
                          "Wrong \(name) keyboard menu: \(hits.map(\.titles)), \(hits.map(\.enabled))")
                let hit = hits.first
                try check(target.selectedRange() == selection && window.firstResponder === target &&
                          abs(viewport.bounds.minY - y) < 0.5, "Keyboard menu changed focus, selection or viewport for \(name)")
                results[name] = ["titles": hit?.titles ?? [], "enabled": hit?.enabled ?? [],
                                 "targetRange": [selection.location, selection.length],
                                 "dispatchMs": Double(end - start) / 1e6,
                                 "openMs": hit.map { Double($0.start - start) / 1e6 as Any } ?? NSNull(),
                                 "netHeapBytes": heap() - before, "visibleViews": visibleViews().count]
                return hit
            }
            reader.scrollRangeToVisible(completed)
            let phrase = NSRange(location: completed.location + 3, length: 4)
            reader.setSelectedRange(phrase)
            let mouse = try click("mouseReference", point(phrase))
            try check(mouse.titles == body && mouse.enabled.allSatisfy { $0 }, "Wrong pointer reference menu")
            let selected = try key("answerSelection", in: reader, selection: phrase, menuTitle: body, enabled: mouse.enabled)
            let cursor = NSRange(location: NSMaxRange(phrase), length: 0)
            let bare = try key("answerCaret", in: reader, selection: cursor, menuTitle: body,
                               enabled: [true, false, false, false, true, true, true, true])
            if let selected, let bare {
                let ranges = [mouse, selected, bare].map { $0.menu.item(withTitle: "复制所在段落")?.representedObject as? NSValue }
                try check(ranges[0] != nil && ranges[0] == ranges[1] && ranges[1] == ranges[2] &&
                          NSIntersectionRange(ranges[0]!.rangeValue, completed) == completed,
                          "Keyboard commands did not target the pointed paragraph")
            }
            let tableSelection = (table.string as NSString).range(of: "右栏词句")
            table.enclosingScrollView?.scroll(NSPoint.zero)
            _ = try key("tableSelection", in: table, selection: tableSelection, menuTitle: body, enabled: mouse.enabled)
            _ = try key("tableCaret", in: table, selection: NSRange(location: tableSelection.location, length: 0),
                        menuTitle: body, enabled: [true, false, false, false, true, true, true, true])
            if keyboardActions {
                let tail = source.range(of: "后述")
                reader.scrollRangeToVisible(tail)
                let across = NSUnionRange(unrelated, tail)
                for (name, affinity, expected) in [("selectionForward", NSSelectionAffinity.downstream, tail),
                                                    ("selectionBackward", .upstream, unrelated)] {
                    let popup = try key(name, in: reader, selection: across, menuTitle: body,
                                        enabled: mouse.enabled, affinity: affinity)
                    let paragraph = try require(popup?.menu.item(withTitle: "复制所在段落")?.representedObject as? NSValue,
                                                "Missing active paragraph for \(name)").rangeValue
                    try check(NSIntersectionRange(paragraph, expected) == expected, "Wrong active paragraph for \(name)")
                }
                func invoke(_ title: String, on menu: Tracked?) throws {
                    let popup = try require(menu, "Missing \(title) keyboard menu").menu
                    let item = try require(popup.item(withTitle: title), "Missing \(title) command")
                    try check(item.isEnabled, "Disabled \(title) command")
                    popup.performActionForItem(at: popup.index(of: item))
                }
                reader.scrollRangeToVisible(phrase)
                if !window.isVisible { window.orderBack(nil) }
                try invoke("添加标签", on: key("bookmarkAction", in: reader, selection: phrase,
                                           menuTitle: body, enabled: mouse.enabled))
                let sheet = try await awaitValue("keyboard bookmark window") { bookmarkContents() }
                let label = try require(views(sheet).compactMap { $0 as? NSTextField }
                    .first { $0.accessibilityLabel() == "标签名称" }, "Missing bookmark label")
                if let editor = label.currentEditor() as? NSTextView {
                    editor.insertText("键盘正文标签", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                } else { label.stringValue = "键盘正文标签" }
                try require(views(sheet).compactMap { $0 as? NSButton }.first { $0.title == "添加" },
                            "Missing bookmark confirmation").performClick(nil)
                let notebook = try await awaitValue("saved keyboard bookmark") {
                    var request = BridgeRequest("aiNotebook")
                    request.root = CommandLine.arguments[1]
                    let value: AINotebook = try await Bridge.required(request)
                    let anchor = value.conversations.first(where: { $0.id == "context-fixture" })?
                        .bookmarks?.first(where: { $0.label == "键盘正文标签" })?.anchor
                    return anchor?.segmentId == "completed-plain-answer" && anchor?.quote == source.substring(with: phrase) ? value : nil
                }
                let saved = try require(notebook.conversations.first(where: { $0.id == "context-fixture" }), "Missing saved conversation")
                try check(saved.draft == draft, "Keyboard bookmark changed saved draft")

                let citation = (reader.string as NSString).range(of: "核对已发送引文")
                reader.scrollRangeToVisible(citation)
                let clipped = NSRange(location: citation.location, length: 4)
                _ = try key("sentCitation", in: reader, selection: clipped,
                            menuTitle: ["为所选内容添加标签", "复制", "全选"], enabled: [true, true, true])

                var target: AIRevisionLocation?
                let original = pane.onEditAnswer
                pane.onEditAnswer = { id, location in
                    if id == "completed-plain" { target = location }
                    original?(id, location)
                }
                reader.scrollRangeToVisible(cursor)
                try invoke("整理这一段", on: key("editAction", in: reader, selection: cursor,
                                              menuTitle: body, enabled: [true, false, false, false, true, true, true, true]))
                try check(target?.segmentID == "completed-plain-answer" && target?.sourceOffset == cursor.location - completed.location,
                          "Keyboard paragraph revision did not target the actual caret")
                _ = try await awaitValue("keyboard paragraph revision") {
                    views(pane).compactMap { $0 as? AIRevisionPanel }.first { $0.revision.turnId == "completed-plain" }
                }

                let historical = AIWorkspaceView(frame: host.bounds, historyOnly: true)
                host.addSubview(historical)
                let data = try JSONSerialization.data(withJSONObject: [
                    "turnId": "completed-plain", "segmentId": "completed-plain-answer", "offset": 0,
                    "length": 6, "quote": "历史只读文字", "revision": "history"])
                historical.displayHistoricalQuote(try JSONDecoder().decode(AIAnswerAnchor.self, from: data), excerpt: nil)
                host.layoutSubtreeIfNeeded()
                let archived = try require(views(historical).compactMap { $0 as? AIReadingTextView }.first, "Missing history reader")
                let quote = (archived.string as NSString).range(of: "历史只读")
                _ = try key("readOnlyHistory", in: archived, selection: quote,
                            menuTitle: ["剪切", "复制", "粘贴"], enabled: [false, true, false])
                results["savedBookmarkAndRevision"] = true
            }
            try check(composer.string == draft, "Keyboard menu changed the draft")
            results["appKitFocus"] = focusObservation()
            print(String(decoding: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), as: UTF8.self))
            return
        }

        reader.scrollRangeToVisible(display)
        let math = point(display)
        let number = point(tag)
        try check(number.x > math.x + 40, "Tag is not separate from the display formula: \(number), \(math)")
        if numberPerformance {
            _ = try click("firstFormula", math)
            reader.setSelectedRange(unrelated)
            _ = try measure("number", number, expectMenu: !baseline)
            try check(reader.selectedRange() == (baseline ? unrelated : display), "The measured number selected a different target")
            reader.setSelectedRange(unrelated)
            _ = try click("formula", math)
            try check(reader.selectedRange() == display, "The measured formula did not select its own source")
            results["appKitFocus"] = focusObservation()
            print(String(decoding: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), as: UTF8.self))
            return
        }
        for (name, hit, selected) in [("number", baselineGlyph ? math : number, false),
            ("gapWithUnrelatedSelection", NSPoint(x: (number.x + math.x) / 2, y: number.y), true),
            ("formula", math, false), ("numberWarm", number, true)] {
            reader.setSelectedRange(selected ? unrelated : NSRange(location: 0, length: 0))
            let menu = try click(name, hit)
            try check(menu.titles == bodyMenu + revisionMenu, "Wrong completed answer menu for \(name): \(menu.titles)")
            if name == "gapWithUnrelatedSelection" {
                try check(reader.selectedRange().length == 0 &&
                          Array(menu.enabled.prefix(5)) == [true, false, false, false, true],
                          "The whitespace before the tag claimed a formula selection")
            } else if name == "formula" || !baseline || name == "number" && baselineGlyph {
                try check(reader.selectedRange() == display && menu.enabled.allSatisfy { $0 } &&
                          reader.formattedSelectionForClipboard()?.contains("E=mc^2") == true, "Display formula was not selected for \(name)")
            }
        }
        if !baseline {
            func tagBounds() throws -> NSRect {
                let manager = try require(reader.layoutManager, "Missing formula layout manager")
                let container = try require(reader.textContainer, "Missing formula text container")
                let glyphs = manager.glyphRange(forCharacterRange: tag, actualCharacterRange: nil)
                let origin = reader.textContainerOrigin
                return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            }
            func checkRightGutter(_ name: String) throws {
                let tagLocal = try tagBounds()
                let x = max(tagLocal.maxX + 3, reader.visibleRect.maxX - 23)
                let gutter = NSPoint(x: x, y: tagLocal.midY)
                try check(gutter.x > tagLocal.maxX && reader.visibleRect.contains(gutter),
                          "No visible right gutter next to actual tag glyph bounds \(tagLocal)")
                let point = reader.convert(gutter, to: nil)
                let hostPoint = host.superview?.convert(point, from: nil) ?? point
                let hit = host.hitTest(hostPoint)
                try check(hit === reader, "Gutter at \(gutter) after \(tagLocal) hit \(String(describing: hit))")
                reader.setSelectedRange(display)
                let copy = reader.formattedSelectionForClipboard()
                let before = tracked.count
                try sendPointer(name, at: point, secondary: true)
                let matches = tracked.dropFirst(before).map(\.titles)
                let selected = reader.selectedRange()
                try check(matches.isEmpty && selected == display && copy != nil && reader.formattedSelectionForClipboard() == copy,
                          "\(name): blank point \(gutter) after \(tagLocal) tracked \(matches), selection \(selected) expected \(display)")
                results[name] = ["windowWidth": host.bounds.width, "tagMaxX": tagLocal.maxX,
                                 "pointX": gutter.x, "trackingCount": tracked.count - before]
            }

            try checkRightGutter("numberRightGutterWide")
            let normalSize = host.bounds.size
            window.setContentSize(NSSize(width: 620, height: normalSize.height))
            pane.frame = host.bounds
            host.layoutSubtreeIfNeeded()
            reader.scrollRangeToVisible(display)
            try await Task.sleep(for: .milliseconds(80))
            let narrowNumber = point(tag)
            try check(narrowNumber.x < number.x - 200, "The tag did not move when narrowing the reader")
            reader.setSelectedRange(unrelated)
            let narrow = try click("numberNarrow", narrowNumber)
            try check(narrow.titles == bodyMenu + revisionMenu && narrow.enabled.allSatisfy { $0 } &&
                      reader.selectedRange() == display &&
                      reader.formattedSelectionForClipboard()?.contains("E=mc^2") == true,
                      "The narrow tag did not select and preserve the same formula")
            let narrowBounds = try tagBounds()
            let afterTag = NSPoint(x: narrowBounds.maxX + 3, y: narrowBounds.midY)
            if afterTag.x < reader.visibleRect.maxX - 40 {
                reader.setSelectedRange(display)
                let adjacent = try click("numberAdjacentBlankNarrow", reader.convert(afterTag, to: nil))
                try check(adjacent.titles == bodyMenu + revisionMenu &&
                          Array(adjacent.enabled.prefix(5)) == [true, false, false, false, true] &&
                          reader.selectedRange().length == 0, "Blank space after the wrapped tag selected a formula")
            }
            try checkRightGutter("numberRightGutterNarrow")
            window.setContentSize(normalSize)
            pane.frame = host.bounds
            host.layoutSubtreeIfNeeded()
        }
        reader.scrollRangeToVisible(completed)
        reader.setSelectedRange(completed)
        let sameText = try click("completedPlain", point(completed))
        try check(sameText.titles == bodyMenu + revisionMenu, "Completed prose should have revision commands")
        reader.scrollRangeToVisible(waiting)
        reader.setSelectedRange(waiting)
        let exercise = try click("waiting", point(waiting))
        try check(exercise.titles == bodyMenu + (baseline ? revisionMenu : []), "Wrong waiting menu: \(exercise.titles)")
        try check(exercise.enabled.allSatisfy { $0 }, "A selected waiting-answer command was disabled")

        let plus = try require(views(pane).compactMap { $0 as? NSButton }.first { $0.menu?.items.first?.title == optionMenu[0] },
                               "Missing composer plus")
        let options = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
        let right = try click("plusSecondary", options)
        let left = try click("plusPrimary", options, secondary: false)
        try check(right.titles == optionMenu && left.titles == optionMenu &&
                  right.enabled.allSatisfy { $0 } && left.enabled.allSatisfy { $0 }, "The plus menus disagree")
        if !baseline {
            try check(right.menu === left.menu && plus.toolTip == "添加圈点与对话操作", "Incorrect composer menu ownership")
            try check(right.menu.items[0].toolTip == "保存文本、图片或 PDF 的内容快照。" &&
                      right.menu.items[1].toolTip == "引用文件路径，按需读取当前内容。" &&
                      right.menu.items[2].toolTip == "引用文件夹路径，按需查看目录和读取当前文件。", "Missing attachment tooltips")
        }
        try check(composer.string == draft, "Opening context menus changed the draft")
        results["finalViews"] = viewKinds()
        if testActions {
            let quote = "等待答题"
            func currentNotebook() async throws -> AINotebook {
                var request = BridgeRequest("aiNotebook")
                request.root = CommandLine.arguments[1]
                return try await Bridge.required(request)
            }
            func parent() async throws -> AIConversation? {
                try await currentNotebook().conversations.first { $0.id == "context-fixture" }
            }
            func invoke(_ command: String) throws {
                let range = (reader.string as NSString).range(of: quote, options: .backwards)
                try check(range.location != NSNotFound, "Missing current waiting paragraph")
                reader.scrollRangeToVisible(range)
                reader.setSelectedRange(range)
                let current = try click(command, point(range))
                let item = try require(current.menu.item(withTitle: command), "Missing \(command) action")
                try check(item.isEnabled, "\(command) disabled in waiting turn")
                current.menu.performActionForItem(at: current.menu.index(of: item))
            }
            try invoke("批注到当前会话")
            let popup = try await awaitValue("annotation editor") {
                let annotation = Mirror(reflecting: controller).descendant("annotationEditor") as? AIAnnotationEditor
                return annotation?.view.window?.isVisible == true ? annotation?.view : nil
            }
            let comment = try require(views(popup).compactMap { $0 as? NSTextView }
                .first { $0.accessibilityLabel() == "批注文本" }, "Missing annotation text")
            comment.insertText("等待时的批注", replacementRange: comment.selectedRange())
            try require(views(popup).compactMap { $0 as? NSButton }.first { $0.title == "✓ 完成" },
                        "Missing annotation confirmation").performClick(nil)
            _ = try await awaitValue("saved annotation") {
                try await parent()?.references.first { $0.text == "等待时的批注" && $0.answerAnchor?.quote == quote }
            }

            if !window.isVisible { window.orderBack(nil) }
            try invoke("添加标签")
            let sheet = try await awaitValue("bookmark window") { bookmarkContents() }
            let label = try require(views(sheet).compactMap { $0 as? NSTextField }
                .first { $0.accessibilityLabel() == "标签名称" }, "Missing bookmark text")
            if let editor = label.currentEditor() as? NSTextView {
                editor.insertText("等待时的标签", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            } else { label.stringValue = "等待时的标签" }
            try require(views(sheet).compactMap { $0 as? NSButton }.first { $0.title == "添加" },
                        "Missing bookmark confirmation").performClick(nil)
            _ = try await awaitValue("saved bookmark") {
                try await parent()?.bookmarks?.first { $0.label == "等待时的标签" && $0.anchor?.quote == quote }
            }

            try invoke("开辟新会话")
            let child = try await awaitValue("saved follow-up") {
                try await currentNotebook().conversations.first { $0.parentConversationId == "context-fixture" }
            }
            let original = try require(try await parent(), "Missing parent")
            try check(child.branchAnchor?.quote == quote && child.turns.isEmpty && original.draft == draft &&
                      original.turns.last?.endReason == "input" &&
                      original.turns.last?.form?.blocks.first { $0.segmentId == "waiting-form" }?
                        .fields.first { $0.id == "clarification" }?.value == "未确认答案",
                      "Follow-up changed the waiting parent, form draft, or source anchor")
            let returnButton = try await awaitValue("follow-up source link") {
                views(pane).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
                }
            }
            returnButton.performClick(nil)
            _ = try await awaitValue("returned to waiting text") {
                let range = reader.selectedRange()
                let content = reader.string as NSString
                return composer.string == draft && NSMaxRange(range) <= content.length &&
                    content.substring(with: range) == quote ? range : nil
            }
            results["savedActions"] = ["批注到当前会话", "添加标签", "开辟新会话", "回源"]
        }
        results["appKitFocus"] = focusObservation()
        let response = try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
        print(String(decoding: response, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
