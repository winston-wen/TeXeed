import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let evidence = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--before")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let path = try require(ProcessInfo.processInfo.environment["TEXEED_OUTLINE_PROJECT"], "No project fixture")
        let root = URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent()
        let main = root.appendingPathComponent("main.tex").path
        let method = root.appendingPathComponent("sections/method.tex").path
        UserDefaults.standard.set(false, forKey: "live")
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 1260, height: 767),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [URL(fileURLWithPath: main)])
        let workspace: WorkspaceView = try await until("the original workspace") {
            guard window.representedURL?.path == main else { return nil }
            return views(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }
        let panel = try require(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Outline panel missing")
        let table = try require(views(panel).compactMap { $0 as? NSTableView }.first, "Native outline table missing")
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func methodRow() throws -> Int {
            try require(rows().firstIndex { $0.title == "Method" && $0.group != nil }, "Method branch missing")
        }
        func editor() -> NSTextView? {
            views(workspace.editor).compactMap { $0 as? NSTextView }.first { !$0.isHiddenOrHasHiddenAncestor && $0.isEditable }
        }
        func expanded() throws -> Bool {
            let row = try methodRow()
            let subheadings = rows().map(\.title)
            let child1 = subheadings.contains("A simple calculation")
            let child2 = subheadings.contains("Writing workflow")
            try check(child1 == child2 && child1 == rows()[row].expanded, "The branch row and its children disagree")
            return child1
        }
        var eventNumber = 10
        func click(_ title: String, count: Int = 1) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let row = try require(rows().firstIndex { $0.title == title }, "Missing outline row " + title)
            let cell = try require(table.view(atColumn: 0, row: row, makeIfNecessary: true), "Missing row cell")
            let field = try require(views(cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == title }, "Missing heading label")
            let point = field.convert(NSPoint(x: min(field.bounds.width / 2, 46), y: field.bounds.midY), to: nil)
            try check(table.row(at: table.convert(point, from: nil)) == row, "Pointer misses the intended title")
            let tick = ProcessInfo.processInfo.systemUptime
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                eventNumber += 1
                return try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: tick, windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber,
                    clickCount: count, pressure: type == .leftMouseUp ? 0 : 1), "Could not form an outline mouse event")
            }
            _ = window.makeFirstResponder(table)
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            table.mouseDown(with: try event(.leftMouseDown))
        }
        func key(_ code: UInt16, character: String) throws {
            let responder = try require(window.firstResponder, "No focus for local key event")
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "Missing key event")
            responder.keyDown(with: event)
        }
        func openMainSource() throws {
            let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                $0.tabKey == WorkspaceView.sourceTabKey(main) && !$0.isHiddenOrHasHiddenAncestor
            }, "No main source tab")
            let action = try require(tab.action, "Main source tab has no action")
            try check(NSApp.sendAction(action, to: tab.target, from: tab), "Main source tab did not dispatch")
            try check(workspace.editor.documentPath == main, "Main source tab did not activate")
            workspace.editor.go(toLine: 10, column: 1)
        }
        func source() -> [String: Any] {
            let caret = workspace.editor.location
            return ["file": workspace.editor.documentPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "",
                    "caret": [caret.line, caret.column], "editorFocus": window.firstResponder === editor()]
        }
        func measure(_ action: () throws -> Void) async throws -> [String: Any] {
            let original = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            window.contentView?.layoutSubtreeIfNeeded()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            try await Task.sleep(for: .milliseconds(70))
            window.contentView?.layoutSubtreeIfNeeded()
            let delta = heap() - original
            let controls = views(panel).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            return ["milliseconds": elapsed, "netLiveHeap": delta, "controls": controls]
        }

        _ = try await until("a ready source editor and full ResearchNote outline") { () -> Bool? in
            window.contentView?.layoutSubtreeIfNeeded()
            return editor() != nil && (try? methodRow()) != nil ? true : nil
        }
        let initiallyExpanded = try expanded()
        try check(initiallyExpanded, "The original Method branch did not start expanded")
        try openMainSource()
        let single = try await measure { try click("Method") }
        try check(try !expanded() && workspace.editor.documentPath == main, "Single click did not only collapse the branch")
        let singleState = source()
        let collapsedDouble = try await measure {
            try click("Method"); try click("Method", count: 2)
        }
        try check(workspace.editor.documentPath == method && workspace.editor.location.line == 1, "Double click did not navigate to Method")
        let collapsedDoubleState = try expanded()
        let doubleSource = source()
        if !before { try check(!collapsedDoubleState, "Collapsed branch was changed by double click") }
        try openMainSource()
        if try !expanded() { try click("Method") }
        let openBeforeDouble = try expanded()
        let expandedDouble = try await measure {
            try click("Method"); try click("Method", count: 2)
        }
        let expandedDoubleState = try expanded()
        try check(openBeforeDouble && workspace.editor.documentPath == method && workspace.editor.location.line == 1,
                  "Expanded branch double click did not navigate to Method")
        if !before { try check(expandedDoubleState, "Expanded branch was changed by double click") }
        try openMainSource()
        if try !expanded() { try click("Method") }
        let row = try methodRow()
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try check(window.makeFirstResponder(table), "Outline did not take keyboard focus")
        try key(123, character: "\u{F702}")
        let leftExpanded = try expanded()
        let activeAfterLeft = source()
        try key(124, character: "\u{F703}")
        let rightExpanded = try expanded()
        let activeAfterRight = source()
        let keyboardNavigation = try await measure { try key(36, character: "\r") }
        let keyboardExpanded = try expanded()
        let keyboardSource = source()
        if !before {
            try check(!leftExpanded && rightExpanded && keyboardExpanded && workspace.editor.documentPath == method
                        && workspace.editor.location.line == 1 && window.firstResponder === editor(),
                      "Outline arrow keys or Return did not preserve their distinct actions and focus")
        }

        try openMainSource()
        let text = try require(editor(), "No source editor for focus isolation")
        try check(window.makeFirstResponder(text), "Source editor did not take keyboard focus")
        let textBefore = text.string
        let outlineBeforeReturn = try expanded()
        try key(36, character: "\r")
        try check(text.string.count == textBefore.count + 1 && (try expanded()) == outlineBeforeReturn
                    && workspace.editor.documentPath == main, "Return escaped the source editor")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !window.isVisible &&
                  app.activationPolicy() == .prohibited, "The probe changed the foreground or made its window visible")
        return ["single": single, "singleSource": singleState,
                "collapsedDouble": collapsedDouble, "collapsedDoubleExpanded": collapsedDoubleState, "doubleSource": doubleSource,
                "expandedDouble": expandedDouble, "expandedDoubleExpanded": expandedDoubleState,
                "leftExpanded": leftExpanded, "rightExpanded": rightExpanded,
                "afterLeft": activeAfterLeft, "afterRight": activeAfterRight,
                "keyboardNavigation": keyboardNavigation, "keyboardExpanded": keyboardExpanded, "keyboardSource": keyboardSource,
                "textReturnStayedLocal": true]
    }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    private static func until<T>(_ target: String, _ read: () -> T?) async throws -> T {
        for _ in 0..<250 {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "Timed out waiting for " + target)
    }

    private static func require<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(errorDescription: error) }
        return value
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ error: String) throws {
        guard try condition() else { throw Failure(errorDescription: error) }
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
