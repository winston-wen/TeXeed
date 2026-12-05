import AppKit
import Darwin

@MainActor private final class CapacityProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func center() {}
}

@main @MainActor private enum CapacityProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: encoded, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let originalForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let main = URL(fileURLWithPath: CommandLine.arguments[1])
        let complete = CommandLine.arguments.contains("--expect-complete")
        let measure = CommandLine.arguments.contains("--measure")
        let root = main.deletingLastPathComponent()
        let manifest = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        let original = try Data(contentsOf: main)
        let window = CapacityProbeWindow(contentRect: NSRect(x: -2500, y: 55, width: 1040, height: 675),
                                         styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let deadline = ContinuousClock.now + .seconds(10)
        while window.representedURL?.path != main.path {
            try expect(ContinuousClock.now < deadline, "The native project did not open")
            try await Task.sleep(for: .milliseconds(30))
        }
        let workspace = try need(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let pane = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing sidebar")
        let table = try need(views(pane).compactMap { $0 as? NSTableView }.first, "Missing project table")
        let files = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" } as? NSButton,
                             "Missing project files control")
        let coldHeap = heap()
        let coldStart = ContinuousClock.now
        files.performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let coldDispatch = elapsed(coldStart)
        func notice(_ value: String) -> Bool {
            views(pane).compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == value && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        let firstNotice = notice("正在读取目录…")
        if complete { try expect(firstNotice, "Cold catalogue did not report its in-progress state") }
        let search = try need(views(pane).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "搜索文件名…" }, "Missing filename filter")
        func filter(_ query: String) throws {
            try expect(window.makeFirstResponder(search), "Could not focus the filename filter")
            let editor = try need(search.currentEditor() as? NSTextView, "Missing AppKit field editor")
            editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            workspace.layoutSubtreeIfNeeded()
        }
        func rows() throws -> [SidebarRow] {
            let values = try need(Mirror(reflecting: workspace).children.first { $0.label == "rows" }?.value as? [SidebarRow],
                                  "Missing backing rows of the production project table")
            try expect(values.count == table.numberOfRows, "Native table row count differs from the production data source")
            return values
        }
        func liveCellLabel(at row: Int) -> [String] {
            views(table.view(atColumn: 0, row: row, makeIfNecessary: true)).compactMap { ($0 as? NSTextField)?.stringValue }
        }

        if let flag = CommandLine.arguments.firstIndex(of: "--scan-gate") {
            let path = try need(ProcessInfo.processInfo.environment["TEXEED_CAPACITY_GATE_FOLDER"], "Missing scan gate folder")
            let gate = URL(fileURLWithPath: path, isDirectory: true)
            func marked(_ name: String) -> Bool { FileManager.default.fileExists(atPath: gate.appendingPathComponent(name).path) }
            func release(_ step: Int) throws { try Data().write(to: gate.appendingPathComponent("release-\(step)"), options: .atomic) }
            func scanValue(_ name: String) -> Any? { Mirror(reflecting: delegate).children.first { $0.label == name }?.value }
            func hasSnapshot() -> Bool { scanValue("sidebarCache").map { Mirror(reflecting: $0).children.first != nil } == true }
            func revision() -> Int { scanValue("directoryRevision") as? Int ?? -1 }
            let mode = CommandLine.arguments[flag + 1]
            defer {
                try? release(1)
                try? release(2)
            }
            try await waitFor("the directory worker completing its disk walk") { marked("entered-1") }
            try expect(!hasSnapshot() && notice("正在读取目录…"), "The held scan leaked a partial snapshot")
            var result: [String: Any]
            switch mode {
            case "generation":
                try filter("capacity-0200.txt")
                try filter("capacity-2399.txt")
                let existingRevision = revision()
                let added = root.appendingPathComponent("group-23/capacity-9999.txt")
                try writeFromOtherProcess(added)
                try await waitFor("FSEvents marking a newer directory revision") { revision() > existingRevision }
                try filter("capacity-9999.txt")
                let source = try clickSource(in: workspace, window: window, app: app)
                let caret = source.selectedRange()
                try expect(notice("正在读取目录…") && !marked("entered-2"), "The active scan was duplicated or hid the load state")
                try release(1)
                try await waitFor("a second, fresh worker snapshot") { marked("entered-2") }
                try expect(!hasSnapshot() && notice("正在读取目录…"), "An outdated snapshot was published")
                try release(2)
                try await waitFor("the new membership and newest query") {
                    (try? rows().contains { $0.path == added.path }) == true
                }
                try expect(workspace.filterText == "capacity-9999.txt" && table.numberOfRows == 2 &&
                           window.firstResponder === source && source.selectedRange() == caret,
                           "Publication changed the newest query or moved the source focus")
                result = ["newRevision": true, "staleSnapshotSkipped": true, "oneWorkerAtATime": true,
                          "latestQuery": workspace.filterText, "sourceClickWhileScanning": true,
                          "sourceFocusAndCaretKept": true, "watcherAddedFile": true]
            case "switch":
                try filter("capacity-0200.txt")
                try await waitFor("the first project permitting a switch while the directory worker is held") {
                    views(workspace.editor).compactMap { $0 as? NSTextView }.contains { !$0.isFieldEditor && $0.isEditable }
                }
                let second = gate.deletingLastPathComponent().appendingPathComponent("second-project/main.tex")
                delegate.application(app, open: [second])
                try await waitFor("the new project entry") { window.representedURL?.path == second.path }
                if workspace.mode != .files { files.performClick(nil) }
                try filter("second-only")
                try await waitFor("only the new project's matching row") {
                    (try? rows().contains { $0.path == second.deletingLastPathComponent().appendingPathComponent("second-only.txt").path }) == true
                }
                try await waitFor("the previous worker acknowledging cancellation") { marked("cancelled-1") }
                try await Task.sleep(for: .milliseconds(300))
                try expect(table.numberOfRows == 1 && workspace.filterText == "second-only" && window.representedURL?.path == second.path,
                           "The previous project's scan changed the new workspace")
                result = ["oldScanCancelled": true, "newProjectQuery": workspace.filterText, "oldRowsNeverReturned": true]
            case "expansion":
                let expand = try need(views(pane).compactMap { $0 as? NSButton }.first { $0.toolTip == "全部展开" },
                                      "Missing expand-all button")
                expand.performClick(nil)
                workspace.toggleSidebar()
                try expect(!workspace.sidebarVisible, "File pane did not close while loading")
                try release(1)
                try await waitFor("a complete snapshot while the sidebar was folded") { hasSnapshot() }
                workspace.toggleSidebar()
                try await waitFor("expanded results when reopening the sidebar") { table.numberOfRows == 2425 }
                let expanded = try rows().filter { $0.group != nil && $0.expanded }.count
                try expect(expanded == 24, "The deferred expand-all request was lost after reopening")
                result = ["reopenedExpandedFolders": expanded, "reopenedRows": table.numberOfRows]
            default:
                throw Failure(errorDescription: "Unexpected gate scenario")
            }
            try expect(try Data(contentsOf: main) == original && !window.isVisible && !app.isActive &&
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == originalForeground,
                       "The gated test changed the source file or foreground")
            result["hiddenWindow"] = true
            return result
        }

        let broadStart = ContinuousClock.now
        try filter("capacity-")
        if complete { try await waitFor("all native breadth results") { table.numberOfRows == 2424 } }
        let fullRows = try rows()
        let prefix = root.path + "/"
        let visiblePaths = Set(fullRows.compactMap { item in item.path.map { String($0.dropFirst(prefix.count)) } })
        let filesOnDisk = Set(manifest)
        let omitted = filesOnDisk.subtracting(visiblePaths).sorted()
        try expect(workspace.mode == .files && workspace.filterText == "capacity-" && visiblePaths.isSubset(of: filesOnDisk),
                   "The broad filter did not use the production project data source")
        if complete {
            try expect(visiblePaths == filesOnDisk && fullRows.count == 2424, "The complete fixture did not reach the native table")
        } else {
            try expect(visiblePaths.count > 1700 && omitted.count > 500, "The fixture did not cross the current catalogue limit")
        }
        let broadDispatch = elapsed(broadStart)
        let coldReady = elapsed(coldStart)
        if measure { try await Task.sleep(for: .milliseconds(90)) }
        let readyHeap = heap() - coldHeap
        let first = try need(complete ? "group-02/capacity-0200.txt" : omitted.first, "No omitted file observed")
        let witness = URL(fileURLWithPath: first).lastPathComponent
        let control = try need(visiblePaths.sorted().first, "No present control file")
        let controlName = URL(fileURLWithPath: control).lastPathComponent
        try expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(first).path), "Omitted witness was absent from disk")

        try filter(witness)
        if complete {
            let matches = try rows()
            let index = try need(matches.firstIndex { $0.path == root.appendingPathComponent(first).path },
                                 "The native exact filter missed capacity-0200.txt")
            try expect(matches.count == 2 && liveCellLabel(at: index).contains(witness),
                       "The corrected native result did not show its filename and parent")
        } else {
            try expect(workspace.filterText == witness && (try rows()).isEmpty, "The exact out-of-capacity filename unexpectedly matched")
            try expect(notice("没有匹配的文件"), "The visible file pane did not report no matches")
        }
        let warmExactStart = ContinuousClock.now
        let warmExactHeap = heap()
        try filter(controlName)
        let controlRows = try rows()
        let controlIndex = try need(controlRows.firstIndex { $0.path == root.appendingPathComponent(control).path },
                                    "The present-file control did not return its path")
        try expect(liveCellLabel(at: controlIndex).contains(controlName), "The present control's native cell did not show its filename")
        let warmExact = elapsed(warmExactStart)
        try expect(try Data(contentsOf: main) == original && !window.isVisible && !app.isActive &&
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == originalForeground,
                   "The fixture changed or the probe exposed a window")
        var results: [String: Any] = ["filesOnDisk": manifest.count, "matchedNativeFiles": visiblePaths.count, "omittedNativeFiles": omitted.count,
                "nativeRowsForPrefix": fullRows.count, "coldSidebarDispatchMS": coldDispatch,
                "broadFilterAndReadbackMS": broadDispatch, "witnessRelativePath": first, "witnessExactQuery": witness,
                "witnessFound": complete, "firstShowsLoading": firstNotice,
                "presentRelativePath": control, "presentExactQuery": controlName,
                "presentNativeRows": controlRows.count, "sourceBytesAndForegroundPreserved": true]
        if measure {
            try await Task.sleep(for: .milliseconds(90))
            let afterExact = heap() - warmExactHeap
            let warmPrefixHeap = heap()
            let warmPrefixStart = ContinuousClock.now
            try filter("capacity-")
            let warmPrefix = elapsed(warmPrefixStart)
            try await Task.sleep(for: .milliseconds(90))
            let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            try expect(table.numberOfRows == fullRows.count, "Warm filter changed the expected fixture coverage")
            results["performance"] = ["coldSidebarDispatchMS": coldDispatch, "coldPrefixReadyMS": coldReady,
                                      "coldPrefixLiveHeapBytes": readyHeap, "warmExactMS": warmExact,
                                      "warmExactLiveHeapBytes": afterExact, "warmPrefixMS": warmPrefix,
                                      "warmPrefixLiveHeapBytes": heap() - warmPrefixHeap, "visibleControls": controls]
        }
        return results
    }
    static func waitFor(_ message: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            try expect(ContinuousClock.now < deadline, "Timed out waiting for \(message)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    static func writeFromOtherProcess(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tee")
        process.arguments = [url.path]
        process.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data("ARRIVED DURING SCAN\n".utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        try expect(process.terminationStatus == 0, "External fixture creation failed")
    }
    static func clickSource(in workspace: WorkspaceView, window: NSWindow, app: NSApplication) throws -> NSTextView {
        let source = try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor },
                              "Missing source editor")
        let manager = try need(source.layoutManager, "Missing source layout")
        let container = try need(source.textContainer, "Missing source text container")
        let marker = (source.string as NSString).range(of: "Directory capacity fixture.")
        try expect(marker.location != NSNotFound && window.makeFirstResponder(source), "Cannot focus the visible document text")
        manager.ensureLayout(forCharacterRange: marker)
        let glyphs = manager.glyphRange(forCharacterRange: marker, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = source.textContainerOrigin
        let point = source.convert(NSPoint(x: origin.x + rect.midX, y: origin.y + rect.midY), to: nil)
        for kind in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
            let event = try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                "Cannot create local source click")
            if kind == .leftMouseUp { app.postEvent(event, atStart: true) }
            else { source.mouseDown(with: event) }
        }
        try expect(NSLocationInRange(source.selectedRange().location, marker) && window.firstResponder === source,
                   "The source click did not get focus at its actual position")
        return source
    }
    static func elapsed(_ since: ContinuousClock.Instant) -> Double {
        let value = since.duration(to: .now).components
        return Double(value.seconds) * 1000 + Double(value.attoseconds) / 1e15
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(errorDescription: message) }
    }
}
