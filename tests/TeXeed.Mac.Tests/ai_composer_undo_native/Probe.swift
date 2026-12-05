import AppKit
import Darwin

@MainActor private final class ProbeApplication: NSApplication {
    weak var testingKeyWindow: NSWindow?
    override var keyWindow: NSWindow? { testingKeyWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { testingKeyWindow ?? super.mainWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = ProbeApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let index = URL(fileURLWithPath: CommandLine.arguments[2])
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 24, width: 1120, height: 760),
            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        (app as? ProbeApplication)?.testingKeyWindow = window
        try check(app.keyWindow === window, "Hidden key window missing")
        let delegate = AppDelegate(window: window)
        delegate.configureAIComposerProbeMenu()
        let host = try require(window.contentView, "Missing AppKit content view")
        let leftPane = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 620, height: 760))
        let rightPane = AIWorkspaceView(frame: NSRect(x: 620, y: 0, width: 500, height: 760))
        host.addSubview(leftPane)
        host.addSubview(rightPane)
        window.orderBack(nil)
        window.setContentSize(NSSize(width: 1120, height: 760))
        host.layoutSubtreeIfNeeded()
        let first = AIWorkspaceController(view: leftPane, window: window)
        let second = AIWorkspaceController(view: rightPane, window: window)
        first.onOpenConversation = { _, _, _, _ in }
        second.onOpenConversation = { _, _, _, _ in }
        first.show(root: root, selecting: "conversation-a")
        second.show(root: root, selecting: "conversation-b")
        defer { first.close(); second.close(); window.close() }
        let left = try require(views(leftPane).compactMap { $0 as? AIComposer }.first, "Left native AI composer missing")
        let right = try require(views(rightPane).compactMap { $0 as? AIComposer }.first, "Right native AI composer missing")
        let contexts = [left, right]
        let edit = try require(app.mainMenu?.item(withTitle: "编辑")?.submenu, "Missing product Edit menu")
        let undo = try require(edit.item(withTitle: "撤销"), "Missing product Undo item")
        let redo = try require(edit.item(withTitle: "重做"), "Missing product Redo item")
        let undoKey = try key(6, .maskCommand)
        let redoKey = try key(6, [.maskCommand, .maskShift])
        try await until("loaded both drafts") { left.string == "左栏原稿" && right.string == "右栏原稿" }

        func disk() throws -> [String: String] {
            let json = try require(try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any], "Missing notebook")
            let entries = try require(json["Conversations"] as? [[String: Any]], "Missing conversations")
            return Dictionary(uniqueKeysWithValues: try entries.map { entry in
                (try require(entry["Id"] as? String, "Missing id"), try require(entry["Draft"] as? String, "Missing draft"))
            })
        }
        func target(_ item: NSMenuItem) -> String {
            guard let action = item.action else { return "none" }
            let responder = app.target(forAction: action, to: item.target, from: item) as AnyObject?
            if responder === left { return "left" }
            if responder === right { return "right" }
            if responder === window { return "window" }
            return responder.map { String(describing: type(of: $0)) } ?? "none"
        }
        func snapshot(_ phase: String) throws -> [String: Any] {
            edit.update()
            return ["phase": phase, "left": left.string, "right": right.string, "disk": try disk(),
                    "leftCaret": left.selectedRange().location, "rightCaret": right.selectedRange().location,
                    "focus": window.firstResponder === left ? "left" : window.firstResponder === right ? "right" : "other",
                    "leftCanUndo": left.undoManager?.canUndo ?? false, "rightCanUndo": right.undoManager?.canUndo ?? false,
                    "leftCanRedo": left.undoManager?.canRedo ?? false, "rightCanRedo": right.undoManager?.canRedo ?? false,
                    "undoEnabled": undo.isEnabled, "redoEnabled": redo.isEnabled,
                    "undoTarget": target(undo), "redoTarget": target(redo)]
        }
        func write(letters: String, to editor: AIComposer, expecting text: String) async throws {
            try check(window.makeFirstResponder(editor), "Could not focus the real composer")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            for letter in letters {
                editor.insertText(String(letter), replacementRange: editor.selectedRange())
                await Task.yield()
            }
            try check(editor.string == text, "AppKit composer did not accept native text insertion: \(editor.string)")
        }
        func dispatch(_ event: NSEvent) -> Bool {
            let handled = app.mainMenu?.performKeyEquivalent(with: event) == true
            if !handled { window.sendEvent(event) }
            return handled
        }
        let baseline = CommandLine.arguments.contains("--baseline")
        let formal = CommandLine.arguments.contains("--formal")
        let attribution = CommandLine.arguments.contains("--attribution")
        func measure(_ event: NSEvent, resultingDraft: String, conversation: String) async throws -> [String: Any] {
            let heapBefore = heapBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            let handled = dispatch(event)
            let dispatched = DispatchTime.now().uptimeNanoseconds
            let dispatchHeap = heapBytes()
            try await until("persisted draft " + resultingDraft) { (try? disk()[conversation]) == resultingDraft }
            let settled = DispatchTime.now().uptimeNanoseconds
            try check(handled, "Edit menu did not consume the Quartz shortcut")
            return ["dispatchMilliseconds": Double(dispatched - start) / 1e6, "settledMilliseconds": Double(settled - start) / 1e6,
                    "netLiveMallocBytes": heapBytes() - heapBefore, "netLiveMallocBytesAtDispatch": dispatchHeap - heapBefore,
                    "visibleControls": views(host).filter {
                        ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }.count]
        }

        try check(window.makeFirstResponder(left), "Could not focus initial left")
        var snapshots = [try snapshot("loaded")]
        try await write(letters: "ab", to: left, expecting: "左栏原稿ab")
        try await until("left saved") { (try? disk()["conversation-a"]) == "左栏原稿ab" }
        snapshots.append(try snapshot("left-typed"))
        try await write(letters: "xy", to: right, expecting: "右栏原稿xy")
        try await until("right saved") { (try? disk()["conversation-b"]) == "右栏原稿xy" }
        let undoEditor = attribution ? right : left
        try check(window.makeFirstResponder(undoEditor), "Could not focus the target for Undo")
        snapshots.append(try snapshot("both-typed"))
        let changesRight = baseline || attribution
        let changedID = changesRight ? "conversation-b" : "conversation-a"
        let beforeUndo = changesRight ? "右栏原稿" : "左栏原稿"
        let beforeRedo = changesRight ? "右栏原稿xy" : "左栏原稿ab"
        let undoMetrics = try await measure(undoKey, resultingDraft: beforeUndo, conversation: changedID)
        snapshots.append(try snapshot("quartz-command-z"))
        try check(window.firstResponder === undoEditor && left.string == (changesRight ? "左栏原稿ab" : beforeUndo) &&
                  right.string == (changesRight ? beforeUndo : "右栏原稿xy"),
                  "Undo changed the wrong draft or stole focus")
        let redoMetrics = try await measure(redoKey, resultingDraft: beforeRedo, conversation: changedID)
        snapshots.append(try snapshot("quartz-shift-command-z"))
        try check(window.firstResponder === undoEditor && left.string == "左栏原稿ab" && right.string == "右栏原稿xy",
                  "Redo did not restore both drafts or stole focus")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        if formal { return ["undo": undoMetrics, "redo": redoMetrics] }

        // Query the real composer right-click menu locally; avoid tracking a popup or touching the clipboard.
        var contextResults: [[String: Any]] = []
        for (name, editor) in zip(["left", "right"], contexts) {
            let other = editor === left ? right : left
            try check(window.makeFirstResponder(other), "Could not focus other pane for context target check")
            editor.setSelectedRange(NSRange(location: 0, length: 2))
            let rect = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
            let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            let rightClick = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing context event")
            let menu = try require(editor.menu(for: rightClick), "Missing composer-specific context menu")
            try check(menu.items.map(\.title) == ["剪切", "复制", "粘贴"] &&
                      menu.items.allSatisfy { $0.target === editor } &&
                      menu.items.prefix(2).allSatisfy(\.isEnabled), "Composer context menu changed")
            contextResults.append(["pane": name, "hitComposer": hit === editor, "selectionLength": editor.selectedRange().length,
                                   "focusOther": window.firstResponder === other,
                                   "items": menu.items.map { ["title": $0.title, "enabled": $0.isEnabled,
                                                               "targetsClickedEditor": $0.target === editor] }])
        }

        let leftManager = try require(left.undoManager, "Missing left text view undo manager")
        let rightManager = try require(right.undoManager, "Missing right text view undo manager")
        let windowManager = try require(window.undoManager, "Missing window undo manager")
        try check((leftManager === rightManager) == baseline && (windowManager === leftManager) == baseline,
                  "The two composers' undo managers are unexpectedly scoped")
        if !baseline {
            try check(window.makeFirstResponder(right), "Could not focus right for its undo")
            edit.update()
            try check(undo.isEnabled && target(undo) == "right", "Native Edit menu did not target the right draft")
            _ = try await measure(undoKey, resultingDraft: "右栏原稿", conversation: "conversation-b")
            snapshots.append(try snapshot("quartz-right-undo"))
            try check(window.firstResponder === right && left.string == "左栏原稿ab" && right.string == "右栏原稿",
                      "Right undo modified the left draft or stole focus")
            _ = try await measure(redoKey, resultingDraft: "右栏原稿xy", conversation: "conversation-b")
            snapshots.append(try snapshot("quartz-right-redo"))
            try check(window.firstResponder === right && left.string == "左栏原稿ab" && right.string == "右栏原稿xy",
                      "Right redo modified the left draft or stole focus")

            let send = try require(views(leftPane).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "发送" },
                                   "Missing native Send control")
            try check(window.makeFirstResponder(left) && send.isEnabled && leftManager.canUndo, "Nothing ready for a real send")
            send.performClick(nil)
            let sendReceipt = index.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("loopback-received")
            try await until("accepted turn cleared only the sent draft") {
                left.string.isEmpty && (try? disk()["conversation-a"]) == "" &&
                FileManager.default.fileExists(atPath: sendReceipt.path)
            }
            try check(window.makeFirstResponder(left), "Could not focus the cleared left draft")
            edit.update()
            try check(!undo.isEnabled && !redo.isEnabled && !leftManager.canUndo && !leftManager.canRedo,
                      "The durable send left old unsent text in undo")
            _ = dispatch(undoKey)
            try check(left.string.isEmpty && right.string == "右栏原稿xy" && rightManager.canUndo,
                      "Undo after Send revived the sent draft or changed the other pane")
            snapshots.append(try snapshot("accepted-send-kept-other-history"))

            try await write(letters: "ab", to: left, expecting: "ab")
            try await until("next independent draft saved") { (try? disk()["conversation-a"]) == "ab" }
            try check(leftManager.canUndo, "A new draft did not get an undo step")
            first.show(root: root, selecting: "conversation-c")
            try await until("same-text conversation loaded") {
                first.currentConversationID == "conversation-c" && left.isEditable && left.string == "ab"
            }
            try check(window.makeFirstResponder(left), "Could not focus the newly loaded conversation")
            edit.update()
            try check(!undo.isEnabled && !redo.isEnabled && rightManager.canUndo,
                      "Switching the left conversation carried another draft's history")
            _ = dispatch(undoKey)
            let persisted = try disk()
            try check(left.string == "ab" && persisted["conversation-c"] == "ab",
                      "Undo after changing conversation modified its loaded draft")
            snapshots.append(try snapshot("same-text-conversation-switch"))

            second.close()
            second.show(root: root, selecting: "conversation-b")
            try await until("right persisted draft reopened") {
                right.isEditable && right.string == "右栏原稿xy"
            }
            snapshots.append(try snapshot("right-reopened"))
        }

        try check(contextResults.allSatisfy { $0["hitComposer"] as? Bool == true &&
                  $0["focusOther"] as? Bool == true && $0["selectionLength"] as? Int == 2 },
                  "The right-click menu no longer targets the clicked input")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        return ["frontmostAppUnchanged": true, "sharedTextManagers": leftManager === rightManager,
                "leftUsesWindowManager": leftManager === windowManager, "rightUsesWindowManager": rightManager === windowManager,
                "undoEvent": [undoKey.characters ?? "", undoKey.charactersIgnoringModifiers ?? ""],
                "redoEvent": [redoKey.characters ?? "", redoKey.charactersIgnoringModifiers ?? ""],
                "snapshots": snapshots, "contextMenus": contextResults]
    }

    private static func heapBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func key(_ code: CGKeyCode, _ modifiers: CGEventFlags = []) throws -> NSEvent {
        let physical = try require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true), "Missing Quartz key")
        physical.flags = modifiers
        return try require(NSEvent(cgEvent: physical), "Could not convert Quartz key to AppKit")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Failure(errorDescription: reason) }
    }

    private static func require<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func until(_ reason: String, _ condition: () -> Bool) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure(errorDescription: "Timed out: \(reason)")
    }
}
