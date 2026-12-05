import AppKit

@MainActor private final class RenameProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum RenameProbe {
    struct Failure: LocalizedError { var errorDescription: String? }
    static var capturedFileMenu: NSMenu?

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                let result = try await run(app)
                try expect(!app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                           "The hidden probe observed a foreground change")
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let sample = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        let baseline = CommandLine.arguments.contains("--baseline")
        let main = project.appendingPathComponent("main.tex")
        let note = project.appendingPathComponent("side.md")
        let target = project.appendingPathComponent("moved.md")
        let occupied = project.appendingPathComponent("occupied.md")
        let fileManager = FileManager.default
        let before = try [main, note, occupied].map { try Data(contentsOf: $0) }

        UserDefaults.standard.set(false, forKey: "live")
        let window = RenameProbeWindow(contentRect: NSRect(x: -4000, y: 70, width: 950, height: 690),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [main])
        let (state, workspace) = delegate.renameProbeWorkspace()
        try await wait("project ready") { state.projectPath == main.path && !state.opening }
        let editor = workspace.editor
        let source = try need(views(editor).compactMap { $0 as? NSTextView }.first { $0.string.contains("documentclass") },
                              "Missing native source editor")
        let sourceDraft = "% retained source draft\n"
        source.insertText(sourceDraft, replacementRange: NSRange(location: 0, length: 0))
        try expect(state.activeText.hasPrefix(sourceDraft), "The TeX draft did not enter workspace state")
        let files = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" } as? NSButton,
                             "Missing native Files button")
        files.performClick(nil)
        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing project files")
        let table = try need(views(sidebar).compactMap { $0 as? NSTableView }.first, "Missing native file table")
        let status = try need(Mirror(reflecting: workspace).children.first { $0.label == "status" }?.value as? NSTextField,
                              "Missing native status field")
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        try await wait("project file row") { rows().contains { $0.path == note.path } }
        func renameMenuItem() throws -> (NSMenu, NSMenuItem) {
            let row = try need(rows().firstIndex { $0.path == note.path }, "Markdown file row unavailable")
            table.scrollRowToVisible(row)
            workspace.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: min(70, rect.midX), y: rect.midY), to: nil)
            func pointer(_ kind: NSEvent.EventType) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "No native secondary mouse event")
            }
            capturedFileMenu = nil
            try expect(workspace.renameProbeFilePointer(pointer(.rightMouseDown)), "Native project tree did not accept the secondary press")
            try expect(workspace.renameProbeFilePointer(pointer(.rightMouseUp)), "Native project tree did not accept the secondary release")
            let menu = try need(capturedFileMenu, "The native file row returned no menu")
            workspace.menuNeedsUpdate(menu)
            let item = try need(menu.item(withTitle: "重命名"), "The file menu has no rename action")
            return (menu, item)
        }
        func openRename() async throws -> NSWindow {
            let (menu, item) = try renameMenuItem()
            try expect(item.isEnabled, "The file rename entry is unexpectedly disabled")
            menu.performActionForItem(at: menu.index(of: item))
            let sheet = try await found("rename sheet") { window.attachedSheet }
            sheet.alphaValue = 0
            return sheet
        }
        func sheetContent(_ sheet: NSWindow) throws -> NSView {
            try need(sheet.contentView, "Missing rename sheet content")
        }
        func confirm(_ name: String, sheet: NSWindow) throws {
            let content = try sheetContent(sheet)
            let input = try need(views(content).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "文件名"
            }, "Missing native filename field")
            input.stringValue = name
            if let editor = input.currentEditor() as? NSTextView { editor.string = name }
            try need(button("确定", in: content), "Missing native confirm command").performClick(nil)
        }
        let idleBefore = heap()
        let idleStart = DispatchTime.now().uptimeNanoseconds
        let idleSheet = try await openRename()
        let idleOpened = elapsed(idleStart)
        let idleContent = try sheetContent(idleSheet)
        let sheetControls = views(idleContent).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        try need(button("取消", in: idleContent), "Missing idle Cancel action").performClick(nil)
        try await wait("idle cancel closed the sheet") { window.attachedSheet == nil }
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        workspace.layoutSubtreeIfNeeded()
        var result: [String: Any] = ["idleOpenMilliseconds": idleOpened,
                                     "idleCancelSettledMilliseconds": elapsed(idleStart),
                                     "idleNativeNetHeapBytes": heap() - idleBefore, "idleSheetControls": sheetControls]

        delegate.renameProbeOpenAI()
        let composer = try await found("AI composer") {
            views(workspace).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "AI 对话输入" && !$0.isHiddenOrHasHiddenAncestor && $0.isEditable
            }
        }
        window.makeFirstResponder(composer)
        composer.insertText("请等待重命名对照。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try need(button("发送", in: workspace), "Missing native Send button").performClick(nil)
        try await wait("loopback Responses request accepted") {
            fileManager.fileExists(atPath: sample.appendingPathComponent("request.json").path) && composer.string.isEmpty
        }
        let aiDraft = "仍未发送的独立草稿。"
        composer.insertText(aiDraft, replacementRange: NSRange(location: 0, length: 0))
        let notebookDirectory = sample.appendingPathComponent("home/ai/projects", isDirectory: true)
        let notebook = try need(fileManager.contentsOfDirectory(at: notebookDirectory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "json" }, "Missing fixture notebook")
        try await wait("independent draft durably recorded in both builds") {
            guard let data = try? Data(contentsOf: notebook),
                  let book = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let conversations = book["Conversations"] as? [[String: Any]] else { return false }
            return conversations.first(where: { $0["Id"] as? String == "fixture" })?["Draft"] as? String == aiDraft
        }

        func unchanged() throws {
            let after = try [main, note, occupied].map { try Data(contentsOf: $0) }
            try expect(after == before && !fileManager.fileExists(atPath: target.path) &&
                       state.text(for: main.path).hasPrefix(sourceDraft) && composer.string == aiDraft,
                       "Rejection touched source bytes, changed a path, or lost either draft")
        }
        let busyMenuBefore = heap()
        let busyMenuStart = DispatchTime.now().uptimeNanoseconds
        let (busyMenu, originalAction) = try renameMenuItem()
        result["busyMenuMilliseconds"] = elapsed(busyMenuStart)
        result["busyMenuNativeNetHeapBytes"] = heap() - busyMenuBefore
        result["busyMenuEnabled"] = originalAction.isEnabled
        result["busyMenuItems"] = busyMenu.items.count
        if baseline {
            try expect(!originalAction.isEnabled && window.attachedSheet == nil, "Did not reproduce the historical gate")
        } else {
            let sheet = try await openRename()
            let invalidStart = DispatchTime.now().uptimeNanoseconds
            try confirm("occupied.md", sheet: sheet)
            let field = try need(views(try sheetContent(sheet)).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityIdentifier() == "TeXeed.RenameError"
            }, "Missing inline filename error")
            try await wait("same-name collision stays inline") { field.stringValue == "同名文件或文件夹已存在。" }
            try expect(window.attachedSheet === sheet, "Invalid input closed the sheet")
            try unchanged()
            result["invalidName"] = field.stringValue
            result["invalidMilliseconds"] = elapsed(invalidStart)
            let statusBeforeCancel = status.stringValue
            try need(button("取消", in: sheetContent(sheet)), "Missing native cancel command").performClick(nil)
            try await wait("cancel closed the sheet") { window.attachedSheet == nil }
            try unchanged()
            try expect(status.stringValue == statusBeforeCancel, "Cancel reported a rename attempt")
            result["cancelled"] = true

            let busySheet = try await openRename()
            let busyConfirmStart = DispatchTime.now().uptimeNanoseconds
            try confirm("moved.md", sheet: busySheet)
            let message = "AI 正在工作，请完成或停止后再重命名文件。"
            try await wait("valid AI-busy confirmation sets the matching status") { status.stringValue == message }
            result["busyConfirmFeedbackMilliseconds"] = elapsed(busyConfirmStart)
            try await wait("valid AI-busy confirmation closes the sheet") { window.attachedSheet == nil }
            try unchanged()
            result["afterConfirmStatus"] = status.stringValue
            result["busyConfirmMilliseconds"] = elapsed(busyConfirmStart)
            result["currentSourceAndAIDrafts"] = [state.text(for: main.path), composer.string]
        }
        try unchanged()
        try Data().write(to: sample.appendingPathComponent("release"))
        try await wait("model request finished after release") {
            views(workspace).compactMap { $0 as? AIReadingTextView }.contains { $0.string.contains("回环答复完成。") }
        }
        try await wait("idle rename available") { (try? renameMenuItem().1.isEnabled) == true }
        try unchanged()
        result["modelResponseCompleted"] = true
        result["sourceBytesUnchanged"] = true
        return result
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private static func heap() -> Int {
        var data = malloc_statistics_t()
        malloc_zone_statistics(nil, &data)
        return Int(data.size_in_use)
    }

    private static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.title == title || $0.accessibilityLabel() == title)
        }
    }

    private static func expect(_ matches: Bool, _ problem: String) throws {
        if !matches { throw Failure(errorDescription: problem) }
    }

    private static func need<T>(_ value: T?, _ problem: String) throws -> T {
        guard let value else { throw Failure(errorDescription: problem) }
        return value
    }

    private static func wait(_ problem: String, _ until: () -> Bool) async throws {
        _ = try await found(problem) { until() ? true : nil }
    }

    private static func found<T>(_ problem: String, _ until: () -> T?) async throws -> T {
        for _ in 0..<600 {
            if let result = until() { return result }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(errorDescription: "Timed out waiting for \(problem)")
    }
}
