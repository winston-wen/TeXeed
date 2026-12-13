import AppKit
import Darwin

@MainActor final class CompactGridWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum NativeProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do { try await run(app); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func check(_ expected: Bool, _ label: String) throws {
        guard expected else { throw Failure(errorDescription: label) }
    }

    static func needed<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(errorDescription: label) }
        return value
    }

    static func until(_ label: String, _ matches: () -> Bool) async throws {
        for _ in 0..<180 {
            if matches() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: "Timeout: \(label)")
    }

    static func walk(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(walk) }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func run(_ app: NSApplication) async throws {
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let large = CommandLine.arguments.contains("--large")
        let measure = CommandLine.arguments.contains("--measure")
        let restart = CommandLine.arguments.contains("--reopen")
        let settings = "texeed://ai-settings", history = "texeed://ai-history"
        let main = project.appendingPathComponent("main.tex").path
        let child = project.appendingPathComponent("child.tex").path
        let original = try Data(contentsOf: URL(fileURLWithPath: child))
        let mainSource = WorkspaceView.sourceTabKey(main), childSource = WorkspaceView.sourceTabKey(child)
        let screens = NSScreen.screens.map(\.frame)
        let window = CompactGridWindow(contentRect: CGRect(x: -4000, y: 40, width: 1010, height: 790),
                                       styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: (screens.map(\.minX).min() ?? 0) - 4000, y: 40))
        UserDefaults.standard.set(false, forKey: "live")
        #if PREVIOUS_LAYOUT
        let delegate = AppDelegate(window: window)
        #else
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in !large })
        #endif
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [URL(fileURLWithPath: main)])
        let host = try needed(window.contentView, "Missing content view")
        let workspace = try needed(walk(host).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let docks = workspace.additionalDocks
        func send(_ name: String) throws {
            try check(app.sendAction(NSSelectorFromString(name), to: delegate, from: nil), "No app action \(name)")
        }
        func showTab(_ path: String) { docks.onSelect?(path) }
        func editableInput(in editor: SourceEditor) -> NSTextView? {
            walk(editor).compactMap { $0 as? NSTextView }.first { !$0.isHiddenOrHasHiddenAncestor && $0.isEditable }
        }
        func appendDraft(_ text: String, in editor: SourceEditor) async throws {
            try await until("native editable source input for \(String(describing: editor.documentPath))") {
                editableInput(in: editor) != nil
            }
            let input = try needed(editableInput(in: editor), "Missing native source text view")
            let range = NSRange(location: (input.string as NSString).length, length: 0)
            input.setSelectedRange(range)
            input.insertText(text, replacementRange: range)
        }
        func description(_ value: WorkspaceTabGroup?) -> String { value?.rawValue ?? "none" }

        #if !PREVIOUS_LAYOUT
        if restart {
            try await until("open restored mixed tab") {
                docks.layoutState?.group(containing: main)?.tabs.contains(childSource) == true &&
                    docks.layoutState?.group(containing: main)?.tabs.contains(history) == true
            }
            let id = try needed(docks.layoutState?.group(containing: main)?.id, "Missing restored independent grid")
            let source = workspace.sourceEditor(in: .dock(id))
            try await until("restored independent source and navigation") {
                host.layoutSubtreeIfNeeded()
                return source.documentPath == child && source.location.line == 3 && source.location.column == 1
            }
            try check(workspace.baseTabLayout.group(owning: mainSource) == .left, "Restored base source moved")
            print("PASS reopened the same mixed dock, active source and navigation state")
            return
        }
        #endif
        try await until("main and default preview catalog") {
            workspace.baseTabLayout.group(owning: mainSource) != nil && workspace.baseTabLayout.group(owning: main) != nil
        }
        try check(workspace.baseTabLayout.group(owning: mainSource) == .left, "Unexpected initial source grid")
        if !measure {
            try check(workspace.baseTabLayout.group(owning: main) == (large ? .right : .left),
                      "Preview did not use the expected initial grid")
        }
        let visible = { walk(host).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count }
        let before = heap(), time = DispatchTime.now().uptimeNanoseconds
        if CommandLine.arguments.contains("--conversation") {
            showTab(mainSource)
            try check(workspace.baseTabLayout.focused == .left, "Source not focused")
            let start = DispatchTime.now().uptimeNanoseconds
            try send("aiConversation")
            let dispatch = DispatchTime.now().uptimeNanoseconds
            func conversation() -> String? {
                workspace.activeBaseTab(in: workspace.baseTabLayout.focused).flatMap { $0.hasPrefix("texeed://ai/") ? $0 : nil }
            }
            try await until("first conversation") { conversation() != nil }
            try await Task.sleep(for: .milliseconds(380))
            workspace.layoutSubtreeIfNeeded()
            let end = DispatchTime.now().uptimeNanoseconds
            let first = try needed(conversation(), "Missing conversation")
            let owner = workspace.baseTabLayout.group(owning: first)
            if measure {
                let data: [String: Any] = ["grid": description(owner), "elapsedMs": Double(dispatch - start) / 1e6,
                    "settledMs": Double(end - start) / 1e6, "netHeapBytes": heap() - before, "controls": visible()]
                print(String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self))
                return
            }
            try check(owner == .left, "New conversation left its initiating pane")
            showTab(main)
            try send("aiConversation")
            try await until("distinct right conversation") { conversation() != nil && conversation() != first }
            let second = try needed(conversation(), "Right conversation missing")
            try check(workspace.baseTabLayout.group(owning: second) == .right, "Right pane did not receive new chat")
            showTab(mainSource)
            try send("aiConversation")
            try await until("reuse only the left blank") { conversation() == first }
            try send("openAIHistory")
            try await until("history in the initiating pane") { workspace.activeBaseTab(in: .left) == history }
            let panel = try needed(walk(host).compactMap { $0 as? AIHistoryView }.first, "Missing history")
            showTab(main)
            showTab(history)
            try check(workspace.activeBaseTab(in: .right) == main, "Right chat was not in the background")
            panel.onOpenConversation?(String(second.dropFirst("texeed://ai/".count)))
            try check(workspace.activeBaseTab(in: .left) == history && workspace.activeBaseTab(in: .right) == second &&
                      workspace.baseTabLayout.focused == .right && window.firstResponder === window,
                      "Activating a background chat moved history or stole keyboard focus")
            showTab(history)
            try check((window.firstResponder as? PDFDockTab)?.tabKey == history, "History header lost focus")
            panel.onOpenConversation?(String(first.dropFirst("texeed://ai/".count)))
            try check(conversation() == first && workspace.baseTabLayout.focused == .left, "Existing history tab moved")
            try check(workspace.onPreviewDock?(history, .edge(.bottom)) == true, "History split failed")
            let group = try needed(docks.layoutState?.group(containing: history)?.id, "Missing history dock")
            showTab(second)
            try send("closeTab")
            try await until("closed second conversation") { workspace.tabLocation(owning: second) == nil }
            try await Task.sleep(for: .milliseconds(500))
            showTab(history)
            panel.onOpenConversation?(String(second.dropFirst("texeed://ai/".count)))
            try await until("opened from detached history") { docks.layoutState?.group(id: group)?.active == second }
            print("PASS conversation creation, scoped blank reuse, existing and detached history")
            return
        }
        try send("aiSettings")
        let dispatched = DispatchTime.now().uptimeNanoseconds
        try await Task.sleep(for: .milliseconds(50))
        let settled = DispatchTime.now().uptimeNanoseconds
        let after = heap()
        let route = workspace.baseTabLayout.group(owning: settings)
        if measure {
            let data: [String: Any] = ["settingsGrid": description(route), "left": workspace.baseTabLayout.left.tabs,
                "right": workspace.baseTabLayout.right.tabs, "elapsedMs": Double(dispatched - time) / 1e6,
                "settledMs": Double(settled - time) / 1e6, "netHeapBytes": after - before, "controls": visible()]
            print(String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self))
            return
        }
        try check(route == (large ? .right : .left), "AI settings did not honor the opening rule")
        if large {
            try check(workspace.baseTabLayout.left.tabs == [mainSource] && workspace.baseTabLayout.right.tabs == [main, settings],
                      "The large display changed default tab routes")
            print("PASS large display retains source and preview grids")
            return
        }
        #if !PREVIOUS_LAYOUT
        try check(workspace.baseTabLayout.right.tabs.isEmpty, "Opening AI settings created a second base pane")
        showTab(mainSource)
        let draftEditor = workspace.sourceEditor(in: .left)
        let oldText = draftEditor.text
        try check(oldText.contains("Compact"), "No expected source loaded")
        try await appendDraft("\n% draft stays in base", in: draftEditor)
        try check(workspace.onPreviewDock?(main, .edge(.top)) == true, "Explicit split was blocked on compact display")
        let id = try needed(docks.layoutState?.group(containing: main)?.id, "Missing PDF grid from explicit split")
        try check(docks.layoutState?.group(id: id)?.active == main, "Explicit PDF grid was not selected")
        let layout = docks.layoutState
        try send("openAIHistory")
        try await until("history in currently active independent grid") { docks.layoutState?.group(id: id)?.active == history }
        try check(layout?.groups.map(\.id) == docks.layoutState?.groups.map(\.id), "Opening history created a new dock")
        try send("aiSettings")
        try check(workspace.baseTabLayout.group(owning: settings) == .left &&
                  docks.layoutState?.group(containing: settings) == nil, "Reopening settings moved its existing tab")
        showTab(main)

        workspace.changeMode(.files, notify: false)
        workspace.onRow?(.init(title: "child.tex", path: child))
        try await until("new source in independent current grid") {
            docks.layoutState?.group(id: id)?.active == childSource && workspace.editor.documentPath == child
        }
        let editor = workspace.sourceEditor(in: .dock(id))
        try check(editor === workspace.editor && editor !== draftEditor, "Wrong source editor in the dock")
        try check(workspace.baseTabLayout.group(owning: childSource) == nil, "Source duplicated into another grid")
        try await appendDraft("\n% draft stays in dock", in: editor)
        editor.go(toLine: 3, column: 1)
        let sourceChip = try needed(walk(host).compactMap { $0 as? WorkspaceTabChip }.first {
            $0.workspaceTabKey == childSource && !$0.isHiddenOrHasHiddenAncestor
        }, "Missing visible independent source tab")
        let eye = try needed(sourceChip.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "显示对应预览" },
                             "Missing show related preview button")
        eye.performClick(nil)
        try check(docks.layoutState?.group(id: id)?.active == main, "The open eye did not activate the same-grid PDF")
        docks.onClose?([main])
        try check(docks.layoutState?.group(containing: main) == nil, "The PDF tab did not close")
        showTab(childSource)
        let reopenedChip = try needed(walk(host).compactMap { $0 as? WorkspaceTabChip }.first { $0.workspaceTabKey == childSource },
                                      "Missing independent source tab after PDF close")
        try needed(reopenedChip.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "显示对应预览" },
                   "Missing reopen preview button").performClick(nil)
        try await until("closed preview opened in current grid") { docks.layoutState?.group(id: id)?.active == main }
        try send("aiConversation")
        try await until("conversation in currently active independent grid") {
            docks.layoutState?.group(id: id)?.active.hasPrefix("texeed://ai/") == true
        }
        showTab(childSource)
        try await until("restored source draft") { workspace.editor.text.contains("draft stays in dock") }
        try check(workspace.editor.location.line == 3, "Switching dock tabs moved the source caret")
        try check(try Data(contentsOf: URL(fileURLWithPath: child)) == original, "The test wrote the user's document")
        try check(!app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  "Test application went foreground")
        showTab(mainSource)
        try await until("restored base source draft") {
            workspace.editor === draftEditor && workspace.editor.documentPath == main &&
                workspace.editor.text.contains("draft stays in base")
        }
        // Keep a project snapshot without closing the window or saving either edited source.
        try send("aiSettings")
        showTab(childSource)
        try await Task.sleep(for: .milliseconds(500))
        print("PASS compact project kept original grids, explicit split, AI history, AI conversation and source draft")
        #endif
    }
}
