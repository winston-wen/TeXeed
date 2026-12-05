import AppKit
import Darwin

@MainActor enum ResourceSelectionTrace {
    static var launches: [String] = []
    static var errors: [String] = []
}

@MainActor private final class ResourceProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func center() {}
}

@main @MainActor private enum ResourceProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs("Resource probe: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let source = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let baseline = CommandLine.arguments.contains("--before")
        let root = source.deletingLastPathComponent()
        let originalForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ResourceProbeWindow(contentRect: NSRect(x: -2500, y: 55, width: 1260, height: 767),
                                         styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        UserDefaults.standard.set(0, forKey: "follow")
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [source])
        let state = delegate.resourceProbeState
        try await waitFor("the project finishing opening") { state.entry != nil && !state.opening }
        let workspace = try need(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let asset = root.appendingPathComponent("figure.pdf").path
        try expect(state.files[asset]?.isEditable == false, "The referenced PDF was not loaded as an asset")
        try expect(state.files[root.appendingPathComponent("loose.pdf").path] == nil, "The unreferenced PDF was loaded")
        state.followMode = 0
        state.build()
        try await waitFor("real compilation to finish") { !state.building }
        try expect(state.entry?.compilation?.success == true, "TeX compilation failed: \(state.status) \(ResourceSelectionTrace.errors)")
        let preview = workspace.preview
        try await waitFor("PDFKit showing the compiled first page") { preview.currentPageNumber == 1 }
        preview.setPreviewZoom(automatic: false, ratio: 1.25)
        try expect(abs(preview.previewZoom - 1.25) < 0.001, "The preview did not reach 125%")
        let filesControl = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" } as? NSButton,
                                    "Missing actual Files button")
        filesControl.performClick(nil)
        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing project files")
        let table = try need(views(sidebar).compactMap { $0 as? NSTableView }.first, "Missing project file table")
        let statusLabel = try need(Mirror(reflecting: workspace).children.first { $0.label == "status" }?.value as? NSTextField,
                                   "Missing source status field")
        func rows() -> [SidebarRow] {
            Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow] ?? []
        }
        func row(_ name: String) throws -> Int {
            try need(rows().firstIndex(where: { $0.path == root.appendingPathComponent(name).path }), "Missing file row \(name)")
        }
        try await waitFor("the real resource rows") { (try? row("note.txt")) != nil && (try? row("loose.pdf")) != nil }
        workspace.layoutSubtreeIfNeeded()
        table.layoutSubtreeIfNeeded()
        let editor = workspace.editor
        editor.go(toLine: 4, column: 6)
        editor.focus()
        try await Task.sleep(for: .milliseconds(150))
        let focus = window.firstResponder

        func snapshot() -> [String: Any] {
            let reading = preview.readingState()
            let textArea = views(editor).compactMap { $0 as? NSTextView }.first { $0.string == editor.text }
            let responder = window.firstResponder
            let focusTarget: String
            if responder === table { focusTarget = "project file tree" }
            else if responder === textArea { focusTarget = "source text" }
            else if let button = responder as? NSButton { focusTarget = button.title }
            else { focusTarget = responder.map { String(describing: type(of: $0)) } ?? "none" }
            return ["source": name(state.activePath), "entry": name(state.mainPath), "sourceTab": name(editor.documentPath),
                    "cursorLine": editor.location.line, "cursorColumn": editor.location.column,
                    "cursorOffset": textArea?.selectedRange().location as Any? ?? NSNull(),
                    "responder": focusTarget,
                    "retainedResponder": focus === window.firstResponder,
                    "pdfPage": reading?.page as Any? ?? NSNull(), "pdfZoom": preview.previewZoom,
                    "pdfX": reading?.x as Any? ?? NSNull(), "pdfY": reading?.y as Any? ?? NSNull(),
                    "status": statusLabel.stringValue, "tabs": state.tabs.map(name), "selectedRow": table.selectedRow,
                    "launchRequests": ResourceSelectionTrace.launches.map(name), "errorSheets": ResourceSelectionTrace.errors]
        }
        func event(_ kind: NSEvent.EventType, at index: Int) throws -> NSEvent {
            table.scrollRowToVisible(index)
            workspace.layoutSubtreeIfNeeded()
            let bounds = table.rect(ofRow: index)
            let local = NSPoint(x: min(70, bounds.midX), y: bounds.midY)
            try expect(table.visibleRect.contains(local) && table.row(at: local) == index, "The file row is clipped")
            let point = table.convert(local, to: nil)
            return try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "No mouse event")
        }
        let before = snapshot()
        let beforeReading = preview.readingState()
        var menus: [[String: Any]] = []
        var measurements: [String: [String: Any]] = [:]
        var actionToPerform: String?
        let observation = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                  object: nil, queue: nil) { notification in
            MainActor.assumeIsolated {
                guard let menu = notification.object as? NSMenu else { return }
                menus.append(["items": menu.items.map(\.title), "enabled": menu.items.map(\.isEnabled)])
                let command = actionToPerform
                let dismiss = Timer(timeInterval: 0.02, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let command, let item = menu.item(withTitle: command), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        func openMenu(_ name: String) throws {
            let index = try row(name)
            app.sendEvent(try event(.rightMouseDown, at: index))
            app.sendEvent(try event(.rightMouseUp, at: index))
        }
        try openMenu("figure.pdf")
        try openMenu("loose.pdf")
        let expectedMenu = ["重命名", "优先显示"]
        try expect(menus.count == 2 && menus.allSatisfy {
            $0["items"] as? [String] == expectedMenu && $0["enabled"] as? [Bool] == [true, true]
        }, "Unexpected PDF project menus: \(menus)")
        let afterMenus = snapshot()

        func select(_ file: String) throws {
            let index = try row(file)
            try expect(window.makeFirstResponder(table), "The hidden file tree could not take focus")
            app.postEvent(try event(.leftMouseUp, at: index), atStart: true)
            table.mouseDown(with: try event(.leftMouseDown, at: index))
        }
        func measure(_ stage: String, action: () throws -> Void, reached: () -> Bool) async throws {
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            let immediate = elapsed(start)
            try await waitFor(stage, interval: 2, reached)
            let settled = elapsed(start)
            let allocated = heap() - before
            let controls = views(sidebar).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            measurements[stage] = ["dispatchMilliseconds": immediate, "settledMilliseconds": settled,
                                   "liveHeapDelta": allocated, "visibleControls": controls]
        }

        func reachedFigure() -> Bool {
            baseline ? ResourceSelectionTrace.launches.count == 1 : state.status == "项目资源：figure.pdf"
        }
        try await measure("referenced", action: { try select("figure.pdf") }, reached: reachedFigure)
        let afterAsset = snapshot()
        if !baseline {
            try expect(statusLabel.stringValue == "项目资源：figure.pdf" && window.firstResponder === table,
                       "The referenced PDF did not visibly report its path and retain project tree focus")
        }
        try expect(preview.readingState() == beforeReading && editor.location == (4, 6), "Asset switched the source or reading position")

        func reachedLoose() -> Bool {
            baseline ? ResourceSelectionTrace.errors.count == 1 : state.status == "项目资源：loose.pdf"
        }
        try await measure("unreferenced", action: { try select("loose.pdf") }, reached: reachedLoose)
        let afterLoose = snapshot()
        if !baseline {
            try expect(statusLabel.stringValue == "项目资源：loose.pdf" && window.firstResponder === table,
                       "The unreferenced PDF did not visibly report its path and retain project tree focus")
        }
        try expect(preview.readingState() == beforeReading && editor.location == (4, 6), "Unreferenced resource switched the source or reading position")
        try expect(state.activePath == source.path && state.mainPath == source.path && state.tabs == [source.path], "A resource changed active source or added a source tab")
        if baseline {
            try expect(ResourceSelectionTrace.launches == [asset] &&
                       ResourceSelectionTrace.errors == ["不支持编辑此文件类型：loose.pdf"], "Unexpected B66 route \(afterLoose)")
        } else {
            try expect(ResourceSelectionTrace.launches.isEmpty && ResourceSelectionTrace.errors.isEmpty, "Resource opened a program or an error sheet")
        }
        actionToPerform = "优先显示"
        try openMenu("figure.pdf")
        actionToPerform = nil
        let priority = try need(views(sidebar).compactMap { $0 as? NSButton }.first {
            $0.title == "figure.pdf" && $0.toolTip == asset
        }, "Resource was not pinned through its actual menu command")
        try expect(window.makeFirstResponder(priority), "The hidden priority item could not take focus")
        try await measure("pinned", action: { priority.performClick(nil) }) {
            baseline ? ResourceSelectionTrace.launches.count == 2 : state.status == "项目资源：figure.pdf"
        }
        let afterPinActivation = snapshot()
        try expect(preview.readingState() == beforeReading && editor.location == (4, 6), "Pinned resource switched the reading position")
        if !baseline {
            try expect(ResourceSelectionTrace.launches.isEmpty && ResourceSelectionTrace.errors.isEmpty &&
                       statusLabel.stringValue == "项目资源：figure.pdf" && window.firstResponder === priority,
                       "The pinned resource did not retain the priority button focus and show the expected status")
        }
        func reachedText() -> Bool { editor.documentPath == root.appendingPathComponent("note.txt").path }
        try await measure("editable", action: { try select("note.txt") }, reached: reachedText)
        try expect(editor.text == "LOCAL-RESOURCE-AUDIT\n" && state.mainPath == source.path, "Detached text did not become an editor tab")
        if !baseline { try expect(window.firstResponder === table, "The editable file took keyboard focus from the project file row") }
        let ordinaryText = snapshot()
        var guarded: [String: Any] = [:]
        if let path = ProcessInfo.processInfo.environment["TEXEED_RESOURCE_SELECTION_GATE"] {
            let gate = URL(fileURLWithPath: path, isDirectory: true)
            func marked(_ name: String) -> Bool { FileManager.default.fileExists(atPath: gate.appendingPathComponent(name).path) }
            func arm(_ step: String) throws {
                try Data(step.utf8).write(to: gate.appendingPathComponent("armed"), options: .atomic)
                try select("loose.pdf")
            }
            func release(_ step: String) async throws {
                try Data().write(to: gate.appendingPathComponent("release-" + step))
                try await waitFor("the requested bridge reply") { marked("response-" + step) }
                try await Task.sleep(for: .milliseconds(140))
            }

            try select("invalid.txt")
            try await waitFor("the text decoding error in the status bar") {
                state.status == "无法打开项目文件：文本不是有效的 UTF-8 或带 BOM 的 Unicode：invalid.txt"
            }
            try expect(ResourceSelectionTrace.errors.isEmpty && statusLabel.stringValue == state.status &&
                       editor.documentPath?.hasSuffix("/note.txt") == true,
                       "The text read error changed the source or displayed a modal sheet")
            guarded["invalidText"] = state.status

            try arm("new-row")
            try await waitFor("the held first resource reply") { marked("started-new-row") }
            try select("figure.pdf")
            try expect(state.status == "项目资源：figure.pdf", "The cached resource was not selected immediately")
            try await release("new-row")
            try expect(state.status == "项目资源：figure.pdf", "The older resource reply overwrote the newer row")
            guarded["afterNewerRow"] = state.status

            try arm("new-project")
            try await waitFor("the held second resource reply") { marked("started-new-project") }
            let second = root.deletingLastPathComponent().appendingPathComponent("second/second.tex")
            delegate.application(app, open: [second])
            try await waitFor("the second project completely opening") { state.projectPath == second.path && !state.opening }
            let newStatus = state.status
            try await release("new-project")
            try expect(state.projectPath == second.path && state.status == newStatus, "A stale resource reply entered the new workspace")
            guarded["newProject"] = name(state.projectPath)
            guarded["newProjectStatus"] = newStatus
        }
        try expect(!window.isVisible && !app.isActive &&
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == originalForeground, "Hidden verification changed foreground")
        return ["before": before, "menus": menus, "afterMenus": afterMenus, "input": "NSTableView.mouseDown with native mouseUp",
                "referenced": afterAsset, "pinned": afterPinActivation,
                "unreferenced": afterLoose, "ordinaryText": ordinaryText, "measurements": measurements, "guarded": guarded,
                "orderedOut": true, "foregroundUnchanged": true]
    }

    static func name(_ path: String?) -> String { path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "" }
    static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func expect(_ claim: @autoclosure () -> Bool, _ message: String) throws {
        if !claim() { throw Failure(message) }
    }
    static func waitFor(_ stage: String, interval: Int = 25, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            try expect(ContinuousClock.now < deadline, "Timed out waiting for \(stage)")
            try await Task.sleep(for: .milliseconds(interval))
        }
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}
