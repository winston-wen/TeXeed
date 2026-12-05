import AppKit

@MainActor private final class RenameBuildWindow: TeXeedWindow {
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
                           "The hidden build probe observed a foreground change")
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let trace = folder.appendingPathComponent("trace", isDirectory: true)
        let project = folder.appendingPathComponent("project", isDirectory: true)
        let main = project.appendingPathComponent("main.tex")
        let note = project.appendingPathComponent("side.md")
        let moved = project.appendingPathComponent("moved.md")
        let recovered = project.appendingPathComponent("recovered.md")
        let second = project.appendingPathComponent("second.tex")
        let baseline = CommandLine.arguments.contains("--baseline")
        let repeatBuild = CommandLine.arguments.contains("--explicit")
        let collision = CommandLine.arguments.contains("--failure")
        let writeFailure = CommandLine.arguments.contains("--write-failure")
        let saveCase = CommandLine.arguments.contains("--save") || repeatBuild || collision || writeFailure
        let initialTeX = try String(contentsOf: main, encoding: .utf8)
        let initialMarkdown = try String(contentsOf: note, encoding: .utf8)
        let fileManager = FileManager.default

        UserDefaults.standard.set(false, forKey: "live")
        let window = RenameBuildWindow(contentRect: NSRect(x: -4000, y: 70, width: 950, height: 690),
                                       styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [main])
        let (state, workspace) = delegate.renameProbeWorkspace()
        try await wait("project ready") { state.projectPath == main.path && !state.opening }
        let files = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" } as? NSButton,
                             "Missing native Files button")
        files.performClick(nil)
        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing project files")
        let table = try need(views(sidebar).compactMap { $0 as? NSTableView }.first, "Missing native file table")
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        try await wait("Markdown resource listed") { rows().contains { $0.path == note.path } }

        func filePoint(_ path: URL) throws -> NSPoint {
            let row = try need(rows().firstIndex { $0.path == path.path }, "Missing file row for \(path.lastPathComponent)")
            table.scrollRowToVisible(row)
            workspace.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            let rect = table.rect(ofRow: row)
            return table.convert(NSPoint(x: min(70, rect.midX), y: rect.midY), to: nil)
        }
        func fileMenu(_ path: URL) throws -> NSMenu {
            let point = try filePoint(path)
            capturedFileMenu = nil
            try expect(workspace.renameProbeFilePointer(pointer(.rightMouseDown, point, window)), "Missing secondary press")
            try expect(workspace.renameProbeFilePointer(pointer(.rightMouseUp, point, window)), "Missing secondary release")
            let popup = try need(capturedFileMenu, "The file row had no menu")
            workspace.menuNeedsUpdate(popup)
            return popup
        }
        func renameItem(_ path: URL? = nil) throws -> (NSMenu, NSMenuItem) {
            let popup = try fileMenu(path ?? note)
            let item = try need(popup.item(withTitle: "重命名"), "Missing production rename item")
            return (popup, item)
        }
        func checkBusyMenu() throws -> (NSMenuItem, [String: Any]) {
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let (menu, item) = try renameItem()
            let duration = elapsed(start)
            let delta = heap() - before
            return (item, ["menuMilliseconds": duration, "nativeNetHeapBytes": delta, "menuItems": menu.items.count,
                           "visibleSidebarControls": views(sidebar).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count])
        }

        func openRename(_ path: URL? = nil) async throws -> NSWindow {
            let (menu, item) = try renameItem(path)
            try expect(item.isEnabled, "Ordinary build disabled the project file rename")
            menu.performActionForItem(at: menu.index(of: item))
            try await wait("actual rename sheet") { window.attachedSheet != nil }
            let sheet = try need(window.attachedSheet, "Naming sheet missing")
            sheet.alphaValue = 0
            return sheet
        }
        func submitName(_ name: String, in sheet: NSWindow) throws {
            let content = try need(sheet.contentView, "Naming sheet missing content")
            let input = try need(views(content).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "文件名"
            }, "Filename field is absent")
            input.stringValue = name
            if let editor = input.currentEditor() as? NSTextView { editor.string = input.stringValue }
            try need(views(content).compactMap { $0 as? NSButton }.first { $0.title == "确定" }, "No real confirm button").performClick(nil)
        }
        func verifyCollision(_ sheet: NSWindow) async throws {
            let content = try need(sheet.contentView, "Naming sheet missing while checking the conflict")
            let error = try need(views(content).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityIdentifier() == "TeXeed.RenameError"
            }, "Naming sheet has no validation message")
            try await wait("native collision error") { error.stringValue == "同名文件或文件夹已存在。" }
            try expect(window.attachedSheet === sheet, "Collision closed the naming sheet")
        }
        func cancelRename(_ sheet: NSWindow) async throws {
            let content = try need(sheet.contentView, "Naming sheet missing before Cancel")
            try need(views(content).compactMap { $0 as? NSButton }.first { $0.title == "取消" }, "Missing Cancel button").performClick(nil)
            try await wait("rename cancelled") { window.attachedSheet == nil }
        }

        func release(_ name: String) throws { try Data().write(to: trace.appendingPathComponent(name)) }
        func recorded(_ filter: String) -> [URL] {
            ((try? fileManager.contentsOfDirectory(at: trace, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.contains(filter) && $0.pathExtension == "json" }
        }
        func receipt(_ name: String) -> [String: Any]? {
            guard let url = recorded("save-\(name)").first(where: { $0.lastPathComponent.hasSuffix("-finished.json") }),
                  let data = try? Data(contentsOf: url) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        func source() throws -> NSTextView {
            try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first { $0.string.contains("documentclass") },
                     "Main TeX source editor missing")
        }

        if saveCase {
            let first = "% 已提交的保存\n"
            let later = "% 更新的未保存草稿\n"
            let external = "% 文件由外部程序修改\n" + initialTeX
            let text = try source()
            text.insertText(first, replacementRange: NSRange(location: 0, length: 0))
            try release("hold-tex-save")
            try command("排版", "编译文档")
            try await wait("real save request held") { recorded("save-main.tex").contains { $0.lastPathComponent.hasSuffix("-started.json") } }
            try expect(state.building && receipt("main.tex") == nil && (try String(contentsOf: main, encoding: .utf8)) == initialTeX,
                       "The TeX request was not held before its disk write")
            text.insertText(later, replacementRange: NSRange(location: 0, length: 0))
            if repeatBuild { try command("排版", "编译文档") }
            let (item, measurements) = try checkBusyMenu()
            var validated: Double?
            if baseline {
                try expect(!item.isEnabled, "Build 77 did not disable rename during its save stage")
            } else {
                let invalid = try await openRename()
                try submitName("occupied.md", in: invalid)
                try await verifyCollision(invalid)
                try expect(state.building && !state.opening && receipt("main.tex") == nil, "Invalid name affected the pending save")
                try await cancelRename(invalid)
                try expect(state.building && !state.opening && receipt("main.tex") == nil, "Cancel affected the pending save")
                let confirmed = try await openRename()
                let submitAt = DispatchTime.now().uptimeNanoseconds
                try submitName(moved.lastPathComponent, in: confirmed)
                try await wait("rename entered its transition before the save is unblocked") { state.opening }
                validated = elapsed(submitAt)
                try expect(!fileManager.fileExists(atPath: moved.path), "Rename moved the file before pending save finished")
                if collision { try "competing file\n".write(to: moved, atomically: true, encoding: .utf8) }
                if writeFailure { try external.write(to: main, atomically: true, encoding: .utf8) }
            }
            let saveAt = DispatchTime.now().uptimeNanoseconds
            try release("release-tex-save")
            if writeFailure {
                try await wait("real save reported a disk conflict") { receipt("main.tex")?["ok"] as? Bool == false }
                let rawError = try need(receipt("main.tex")?["error"] as? String, "Missing save conflict text")
                try expect(rawError.contains("文件已被其他程序修改"), "The failure did not come from a real stale disk baseline")
                let alert = try await found("actual document save error sheet") {
                    guard let sheet = window.attachedSheet, let content = sheet.contentView else { return nil as NSWindow? }
                    return views(content).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(rawError) } ? sheet : nil
                }
                let oldPathWhenWarned = fileManager.fileExists(atPath: note.path)
                try expect((try String(contentsOf: main, encoding: .utf8)) == external &&
                           state.text(for: main.path) == later + first + initialTeX, "Failure discarded the TeX draft or overwrote the external edit")
                try await Task.sleep(for: .milliseconds(550))
                let oldPathBeforeAcknowledgement = fileManager.fileExists(atPath: note.path)
                let waitingForAcknowledgement = window.attachedSheet === alert && state.opening
                if !CommandLine.arguments.contains("--diagnose-warning-order") {
                    try expect(oldPathBeforeAcknowledgement && waitingForAcknowledgement && !fileManager.fileExists(atPath: moved.path),
                               "The file moved before the user acknowledged the save conflict")
                }
                let buttons = views(try need(alert.contentView, "Missing save warning content")).compactMap { $0 as? NSButton }
                try need(buttons.first { $0.keyEquivalent == "\r" || ["确定", "好", "OK"].contains($0.title) },
                         "Save conflict has no real acknowledgement button").performClick(nil)
                try await wait("the confirmed rename resumed after acknowledgement") {
                    window.attachedSheet == nil && !state.opening && !state.building && fileManager.fileExists(atPath: moved.path)
                }
                try expect(!fileManager.fileExists(atPath: note.path), "Rename duplicated the original Markdown file")

                try initialTeX.write(to: main, atomically: true, encoding: .utf8)
                try command("排版", "编译文档")
                try await wait("ordinary save/compile works after resolving the external conflict") {
                    !state.building && state.entry?.compilation?.success == true
                }
                try expect((try String(contentsOf: main, encoding: .utf8)) == later + first + initialTeX && state.dirty[main.path] == nil,
                           "The next intentional save did not write and clear the retained draft")
                let reopened = try await openRename(moved)
                try submitName(recovered.lastPathComponent, in: reopened)
                try await wait("ordinary rename works after resolving the save conflict") {
                    window.attachedSheet == nil && !state.opening && fileManager.fileExists(atPath: recovered.path)
                }
                try expect((try String(contentsOf: recovered, encoding: .utf8)) == initialMarkdown &&
                           !fileManager.fileExists(atPath: moved.path), "Recovery rename changed the document bytes")
                return ["stage": "write-failure", "oldPathWhenWarned": oldPathWhenWarned, "saveError": rawError,
                        "oldPathBeforeAcknowledgement": oldPathBeforeAcknowledgement,
                        "waitingForAcknowledgement": waitingForAcknowledgement,
                        "laterDraftRetained": true, "acceptedNextSave": true, "acceptedNextRename": true]
            }
            try await wait("the accepted TeX save acknowledged") { receipt("main.tex")?["ok"] as? Bool == true }
            let acknowledged = elapsed(saveAt)
            if collision, !baseline {
                let sheet = try need(window.attachedSheet, "Missing sheet while a competitor appeared")
                try await verifyCollision(sheet)
                try expect(fileManager.fileExists(atPath: note.path) &&
                           (try String(contentsOf: moved, encoding: .utf8)) == "competing file\n", "Failed move changed file bytes or paths")
                try await cancelRename(sheet)
            }
            try await wait("the paused build and rename settled") { !state.building && !state.opening && window.attachedSheet == nil }
            let expectedDisk = baseline && repeatBuild ? later + first + initialTeX : first + initialTeX
            try expect((try String(contentsOf: main, encoding: .utf8)) == expectedDisk &&
                       state.text(for: main.path) == later + first + initialTeX, "The committed TeX snapshot or newer draft differs")
            try expect(fileManager.fileExists(atPath: moved.path) == !baseline && fileManager.fileExists(atPath: note.path) == (baseline || collision),
                       "Final rename paths differ from the pending save and the accepted name")
            if !baseline {
                let expectedStatus = collision ? "重命名失败" : "已重命名：moved.md"
                try expect(state.entry?.compilation == nil && state.status == expectedStatus,
                           "An obsolete compilation published or replaced the rename status")
            }
            var result: [String: Any] = ["stage": collision ? "rename-failed" : repeatBuild ? "queued-explicit-build" : "save",
                "menuEnabled": item.isEnabled, "texSaved": expectedDisk, "repeatedBuildRequested": repeatBuild,
                "laterTeXDraft": state.text(for: main.path), "receipt": true, "renamed": !baseline && !collision,
                "menu": measurements, "saveAcknowledgedMilliseconds": acknowledged]
            result["confirmToPauseMilliseconds"] = validated
            return result
        }

        try command("排版", "编译文档")
        try await wait("first real TeX PDF") { !state.building && state.entry?.compilation?.success == true }
        let originalPDF = try need(state.entry?.pdfPath, "Initial PDF missing")
        let originalPDFBytes = try Data(contentsOf: URL(fileURLWithPath: originalPDF))
        let click = try filePoint(note)
        try expect(window.makeFirstResponder(table), "The project file table could not take focus")
        app.postEvent(try pointer(.leftMouseUp, click, window), atStart: true)
        table.mouseDown(with: try pointer(.leftMouseDown, click, window))
        try await wait("Markdown editor selected") { state.activePath == note.path && workspace.editor.documentPath == note.path }
        let surface = try await found("native Markdown table") {
            views(workspace.editor).compactMap { $0 as? AIReadingTable }.first?.textView
        }
        let replacement = "五 · 已请求保存"
        try release("hold-latexmk")
        try command("排版", "编译文档")
        try await wait("live TeX engine held") { fileManager.fileExists(atPath: trace.appendingPathComponent("latexmk-held.json").path) }
        try expect(state.building, "The ordinary compile finished before rename")
        let field = try activateCell("5", in: surface, window: window)
        field.insertText(replacement, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try command("文件", "保存")
        let (item, measurements) = try checkBusyMenu()
        let decisionAt: UInt64
        if baseline {
            try expect(!item.isEnabled, "Build 77 did not disable rename during actual compiling")
            decisionAt = DispatchTime.now().uptimeNanoseconds
            try release("release-latexmk")
        } else {
            let sheet = try await openRename()
            decisionAt = DispatchTime.now().uptimeNanoseconds
            try submitName(moved.lastPathComponent, in: sheet)
        }
        let newPath = baseline ? note : moved
        let expected = initialMarkdown.replacingOccurrences(of: "| sample | 5 |", with: "| sample | \(replacement) |")
        try await wait("Markdown save request acknowledged exactly once") {
            receipt(newPath.lastPathComponent)?["ok"] as? Bool == true && !state.opening && !state.building
        }
        let markdownAcknowledged = elapsed(decisionAt)
        try expect((try String(contentsOf: newPath, encoding: .utf8)) == expected && state.text(for: newPath.path) == expected,
                   "Markdown queued save did not follow the actual file path and exact table bytes")
        if !baseline {
            let held = try JSONSerialization.jsonObject(with: Data(contentsOf: trace.appendingPathComponent("latexmk-held.json"))) as? [String: Int]
            let child = try need(held?["pid"], "Actual TeX engine PID missing")
            try expect(kill(pid_t(child), 0) == -1 && errno == ESRCH, "The held TeX child survived rename")
            try expect(!fileManager.fileExists(atPath: note.path) && state.entry?.pdfPath == originalPDF &&
                       (try Data(contentsOf: URL(fileURLWithPath: originalPDF))) == originalPDFBytes, "Cancelled build changed the cached PDF or file routing")
        }
        let secondMenu = try fileMenu(second)
        let openSecond = try need(secondMenu.item(withTitle: "作为主文件打开"), "Missing second TeX entry action")
        try expect(openSecond.isEnabled, "Second TeX entry unavailable")
        secondMenu.performActionForItem(at: secondMenu.index(of: openSecond))
        try await wait("second entry is selected") { state.mainPath == second.path && !state.opening && !state.building }
        let secondBuildAt = DispatchTime.now().uptimeNanoseconds
        try command("排版", "编译文档")
        try await wait("new explicit build produces the separate entry's PDF") {
            state.entries[second.path]?.compilation?.success == true && !state.building
        }
        let secondPDF = try need(state.entries[second.path]?.pdfPath, "Separate entry did not produce a PDF")
        try expect(secondPDF != originalPDF && state.entries[main.path]?.pdfPath == originalPDF,
                   "New explicit build reused or dropped the previous entry's preview")
        return ["stage": "compile", "menuEnabled": item.isEnabled, "markdownSaved": expected,
                "target": newPath.lastPathComponent, "receipt": true, "renamed": !baseline,
                "newExplicitEntry": second.lastPathComponent, "menu": measurements,
                "markdownAcknowledgedAfterDecisionMilliseconds": markdownAcknowledged,
                "secondEntryBuildMilliseconds": elapsed(secondBuildAt)]
    }

    private static func command(_ title: String, _ action: String) throws {
        let menu = try need(NSApp.mainMenu?.item(withTitle: title)?.submenu, "Missing menu \(title)")
        menu.update()
        let item = try need(menu.item(withTitle: action), "Missing command \(action)")
        let selector = try need(item.action, "Missing selector for \(action)")
        try expect(NSApp.sendAction(selector, to: item.target, from: item), "The command did not dispatch: \(action)")
    }

    private static func activateCell(_ marker: String, in surface: NSTextView, window: NSWindow) throws -> NSTextView {
        let manager = try need(surface.layoutManager, "Missing table layout manager")
        let container = try need(surface.textContainer, "Missing table container")
        let range = (surface.string as NSString).range(of: marker)
        try expect(range.location != NSNotFound, "Cannot find the requested Markdown cell")
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = surface.textContainerOrigin
        let point = surface.convert(NSPoint(x: origin.x + box.minX + 1, y: origin.y + box.midY), to: nil)
        surface.mouseDown(with: try pointer(.leftMouseDown, point, window))
        let input = try need(window.firstResponder as? NSTextView, "No actual Markdown cell editor")
        try expect(input !== surface && input.string == marker, "Wrong Markdown cell focus")
        return input
    }

    private static func pointer(_ type: NSEvent.EventType, _ point: NSPoint, _ window: NSWindow) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                 "Native pointer event unavailable")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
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
        for _ in 0..<850 {
            if let result = until() { return result }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(errorDescription: "Timed out waiting for \(problem)")
    }
}
