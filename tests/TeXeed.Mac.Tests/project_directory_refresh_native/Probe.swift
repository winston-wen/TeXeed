import AppKit
import Darwin

@MainActor private final class DirectoryProbeWindow: TeXeedWindow {
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func center() {}
}

@main @MainActor private enum DirectoryProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let createdFile: String
        let createdText: String
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(app), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let main = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = try JSONDecoder().decode(Fixture.self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        let watchURL = main.deletingLastPathComponent().appendingPathComponent(fixture.createdFile)
        let expectRefresh = CommandLine.arguments.contains("--expect-refresh")
        let window = DirectoryProbeWindow(contentRect: NSRect(x: -2500, y: 55, width: 1040, height: 675),
                                          styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        try await until("the actual workspace opening the project") { window.representedURL?.path == main.path }
        let workspace = try need(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing native workspace")
        let fileButton = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" } as? NSButton,
                                  "Missing project files rail button")
        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing sidebar")
        let table = try need(views(sidebar).compactMap { $0 as? NSTableView }.first, "Missing sidebar table")
        let openBefore = heap()
        let openStart = ContinuousClock.now
        fileButton.performClick(nil)
        workspace.layoutSubtreeIfNeeded()
        let openLane = milliseconds(openStart)
        try expect(workspace.mode == .files && workspace.sidebarVisible, "The native files pane is not visible")

        func titles() -> [String] {
            (0..<table.numberOfRows).compactMap { row in
                views(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                    .compactMap { ($0 as? NSTextField)?.stringValue }.first
            }
        }
        func activateFolder(_ name: String) throws {
            workspace.layoutSubtreeIfNeeded()
            let index = try need(titles().firstIndex(of: name), "Missing rendered folder: \(name)")
            let frame = table.rect(ofRow: index)
            let local = NSPoint(x: frame.midX, y: frame.midY)
            try expect(table.visibleRect.contains(local) && table.row(at: local) == index, "The folder row was not displayed")
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "Cannot form an AppKit directory Return key")
            workspace.keyDown(with: event)
            workspace.layoutSubtreeIfNeeded()
        }

        try await until("the initial project directory") { titles().contains("watched") }
        let initial = titles()
        let hiddenFile = initial.contains(".note.txt"), hiddenDirectory = initial.contains(".notes")
        func catalogueDate() -> Date? {
            guard let cache = Mirror(reflecting: delegate).children.first(where: { $0.label == "sidebarCache" })?.value,
                  let value = Mirror(reflecting: cache).children.first?.value else { return nil }
            return Mirror(reflecting: value).children.first(where: { $0.label == "date" })?.value as? Date
        }
        func catalogueDirty() -> Bool {
            Mirror(reflecting: delegate).children.first { $0.label == "sidebarCatalogDirty" }?.value as? Bool == true
        }
        if CommandLine.arguments.contains("--measure") {
            try activateFolder("watched")
            let firstLayout = milliseconds(openStart)
            let coldHeap = heap() - openBefore
            let coldControls = controls(sidebar)
            try await Task.sleep(for: .milliseconds(350))
            let addedStart = ContinuousClock.now
            let addedHeap = heap()
            try runExternal("/usr/bin/tee", [watchURL.path], input: Data(fixture.createdText.utf8))
            var appeared: Double?
            while addedStart.duration(to: .now) < .milliseconds(625) {
                if appeared == nil, titles().contains("added.txt") { appeared = milliseconds(addedStart) }
                try await Task.sleep(for: .milliseconds(10))
            }
            workspace.layoutSubtreeIfNeeded()
            let afterAdd = ["elapsedMS": milliseconds(addedStart), "liveHeapBytes": heap() - addedHeap,
                            "controls": controls(sidebar)] as [String: Any]
            try expect((appeared != nil) == expectRefresh && titles().contains("content.txt"),
                       "Measurement did not use the expected tree and auto-refresh state")
            let contentsStart = ContinuousClock.now
            let contentsHeap = heap()
            let dateBeforeContents = try need(catalogueDate(), "No directory stamp before content write")
            let contents = watchURL.deletingLastPathComponent().appendingPathComponent("content.txt")
            try runExternal("/usr/bin/tee", [contents.path], input: Data("CONTENT AFTER\n".utf8))
            try await Task.sleep(for: .milliseconds(625))
            workspace.layoutSubtreeIfNeeded()
            try expect(catalogueDate() == dateBeforeContents && !catalogueDirty(),
                       "Ordinary content modification rescanned the catalogue during measurement")
            let afterContent = ["elapsedMS": milliseconds(contentsStart), "liveHeapBytes": heap() - contentsHeap,
                                "controls": controls(sidebar)] as [String: Any]
            try expect(!window.isVisible && !app.isActive, "Performance probe exposed its window")
            return ["open": ["laneMS": openLane, "expandedMS": firstLayout, "liveHeapBytes": coldHeap, "controls": coldControls],
                    "externalCreate": afterAdd, "visibleFileAfterMS": appeared.map { $0 as Any } ?? NSNull(),
                    "contentOnly": afterContent, "contentWriteKeptCache": true, "hiddenRootRows": hiddenFile && hiddenDirectory]
        }
        if hiddenDirectory { try activateFolder(".notes") }
        let child = titles().contains("inside.txt")
        try expect([hiddenFile, hiddenDirectory, child].allSatisfy { $0 == expectRefresh },
                   "Hidden rows did not match the expected catalogue coverage: \(titles())")
        try activateFolder("watched")
        try expect(titles().contains("keep.txt") && !titles().contains("added.txt"),
                   "The watch directory did not start expanded and clean: \(titles())")
        let source = try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor },
                              "Missing source document text view")
        try expect(window.makeFirstResponder(source), "Cannot focus the hidden source editor")
        let sourceSelection = NSRange(location: 48, length: 0)
        source.setSelectedRange(sourceSelection)
        try await Task.sleep(for: .milliseconds(400))
        func observeAdded(_ present: Bool) async throws -> (Double?, [String], Double) {
            let start = ContinuousClock.now
            while start.duration(to: .now) < .milliseconds(4600) {
                let listed = titles()
                try expect(listed.contains("watched") && listed.contains("keep.txt"), "The native directory collapsed during the observation")
                if listed.contains("added.txt") == present { return (milliseconds(start), listed, milliseconds(start)) }
                try await Task.sleep(for: .milliseconds(20))
            }
            return (nil, titles(), milliseconds(start))
        }

        try runExternal("/usr/bin/tee", [watchURL.path], input: Data(fixture.createdText.utf8))
        try expect(try Data(contentsOf: watchURL) == Data(fixture.createdText.utf8), "External creation did not write the fixture")
        var other: [String: Any] = [:]
        let burstURL = watchURL.deletingLastPathComponent().appendingPathComponent("added-second.txt")
        if expectRefresh {
            try await Task.sleep(for: .milliseconds(65))
            try expect(!titles().contains("added.txt"), "The first creation refreshed separately instead of combining the burst")
            try runExternal("/usr/bin/tee", [burstURL.path], input: Data("SECOND\n".utf8))
        }
        let (add, addRows, addWait) = try await observeAdded(true)
        try expect((add != nil) == expectRefresh, "External creation did not match the expected automatic refresh")
        try expect(window.firstResponder === source && source.selectedRange() == sourceSelection,
                   "External file creation changed the source focus or insertion point")
        if expectRefresh {
            try expect(addRows.contains("added-second.txt"), "The two creations did not appear together")
            other["twoCreatedFilesAppearedTogether"] = true
        }
        try activateFolder("watched")
        try expect(!titles().contains("keep.txt"), "The positive-control collapse did not occur")
        try activateFolder("watched")
        try expect(titles().contains("keep.txt") && titles().contains("added.txt"), "The explicit expand did not show the new entry")
        if expectRefresh {
            let beforeContents = try need(catalogueDate(), "No populated directory catalogue to track")
            try runExternal("/usr/bin/tee", [watchURL.path], input: Data("CONTENTS ONLY\n".utf8))
            try await Task.sleep(for: .milliseconds(650))
            try expect(catalogueDate() == beforeContents && !catalogueDirty() && titles().contains("added.txt"),
                       "A content-only write rebuilt the project catalogue")
            other["contentWriteKeptCache"] = true
        }
        try runExternal("/bin/rm", expectRefresh ? [watchURL.path, burstURL.path] : [watchURL.path])
        try expect(!FileManager.default.fileExists(atPath: watchURL.path), "External removal did not take effect")
        let (remove, removeRows, removeWait) = try await observeAdded(false)
        try expect((remove != nil) == expectRefresh, "External removal did not match the expected automatic refresh")
        try expect(window.firstResponder === source && source.selectedRange() == sourceSelection,
                   "External file removal changed the source focus or insertion point")
        try activateFolder("watched")
        try activateFolder("watched")
        let final = titles()
        try expect(final.contains("keep.txt") && !final.contains("added.txt"), "The explicit expand did not confirm removal")
        if expectRefresh {
            let root = main.deletingLastPathComponent()
            let outside = root.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
            func createDirectory(_ path: URL) throws {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            }
            try createDirectory(outside)
            try Data("EXTERNAL\n".utf8).write(to: outside.appendingPathComponent("outside-only.txt"))
            let link = watchURL.deletingLastPathComponent().appendingPathComponent("linked", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            try await until("a directory link to appear as a row") { titles().contains("linked") }
            try activateFolder("linked")
            try expect(!titles().contains("outside-only.txt"), "The catalogue followed a linked directory")
            other["linkedDirectoryIsALeaf"] = true

            try activateFolder("watched")
            let collapsedDate = try need(catalogueDate(), "No populated catalogue after closing the watched folder")
            try expect(!titles().contains("keep.txt") && !catalogueDirty(), "The watched folder did not close before its next change")
            try runExternal("/usr/bin/tee", [watchURL.path], input: Data(fixture.createdText.utf8))
            try await until("the folded directory invalidating its catalogue") { catalogueDirty() }
            try await Task.sleep(for: .milliseconds(350))
            try expect(catalogueDate() == collapsedDate && catalogueDirty() && !titles().contains("added.txt"),
                       "A still-folded directory caused a full catalogue rebuild")
            try activateFolder("watched")
            try await until("the reopened directory displaying its new file") { titles().contains("added.txt") && !catalogueDirty() }
            other["collapsedDirectoryDeferredRefresh"] = true

            let search = try need(views(sidebar).compactMap { $0 as? NSTextField }.first {
                $0.placeholderString == "搜索文件名…"
            }, "Missing project file search")
            func filter(_ query: String) {
                search.stringValue = query
                workspace.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
                workspace.layoutSubtreeIfNeeded()
            }
            filter("deferred")
            try expect(!titles().contains("watched"), "The filter still shows the watched directory")
            let filteredDate = try need(catalogueDate(), "Missing directory catalogue under the filter")
            let filteredFile = watchURL.deletingLastPathComponent().appendingPathComponent("deferred.txt")
            try runExternal("/usr/bin/tee", [filteredFile.path], input: Data("FILTERED\n".utf8))
            try await until("the hidden directory invalidating the catalogue") { catalogueDirty() }
            try await Task.sleep(for: .milliseconds(350))
            try expect(catalogueDate() == filteredDate && !titles().contains("deferred.txt"),
                       "A directory hidden by the filter refreshed before the next query")
            filter("deferred.txt")
            try await until("the next query finding the new file") { titles().contains("deferred.txt") && !catalogueDirty() }
            filter("")
            other["filteredDirectoryDeferredRefresh"] = true

            let second = root.deletingLastPathComponent().appendingPathComponent("second-project", isDirectory: true)
            try createDirectory(second)
            let entry = second.appendingPathComponent("main.tex")
            try Data(contentsOf: main).write(to: entry)
            try Data("SECOND\n".utf8).write(to: second.appendingPathComponent("anchor.txt"))
            delegate.application(app, open: [entry])
            try await until("the second project opening") { window.representedURL?.path == entry.path }
            if workspace.mode != .files { fileButton.performClick(nil) }
            try await until("the second project's files pane") { titles().contains("anchor.txt") && catalogueDate() != nil }
            let secondDate = try need(catalogueDate(), "The second project's catalogue was empty")
            try runExternal("/bin/rm", [watchURL.path, link.path])
            try await Task.sleep(for: .milliseconds(650))
            try expect(catalogueDate() == secondDate && !titles().contains("watched"),
                       "A change from the previous project refreshed the new project")
            let newFile = second.appendingPathComponent("new-entry.txt")
            try runExternal("/usr/bin/tee", [newFile.path], input: Data("NEW\n".utf8))
            try await until("the new project responding to its own filesystem changes") { titles().contains("new-entry.txt") }
            other["oldProjectObservationCancelled"] = true
            other["newProjectObservationActive"] = true
        }
        try expect(!window.isVisible && !app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront,
                   "The catalogue probe exposed a window or changed the desktop focus")
        return ["initialRows": initial, "hiddenFile": hiddenFile, "hiddenDirectory": hiddenDirectory, "hiddenChild": child,
                "createAutomaticMS": add.map { $0 as Any } ?? NSNull(), "createObservedMS": addWait, "rowsAfterCreate": addRows,
                "removeAutomaticMS": remove.map { $0 as Any } ?? NSNull(), "removeObservedMS": removeWait, "rowsAfterRemove": removeRows,
                "rowsAfterExplicitExpand": final, "expandedDirectoryPreserved": true, "windowStayedHidden": true,
                "sourceCaretPreservedUTF16": sourceSelection.location,
                "additionalChecks": other]
    }

    static func runExternal(_ executable: String, _ arguments: [String], input: Data? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let pipe = input.map { _ in Pipe() }
        process.standardInput = pipe
        try process.run()
        if let input, let pipe {
            try pipe.fileHandleForWriting.write(contentsOf: input)
            try pipe.fileHandleForWriting.close()
        }
        process.waitUntilExit()
        try expect(process.terminationStatus == 0, "The separate filesystem process failed: \(executable)")
    }
    static func milliseconds(_ since: ContinuousClock.Instant) -> Double {
        let value = since.duration(to: .now).components
        return Double(value.seconds) * 1000 + Double(value.attoseconds) / 1e15
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func controls(_ view: NSView) -> Int {
        views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }
    static func until(_ reason: String, _ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(10)
        while !ready() {
            try expect(ContinuousClock.now < limit, "Timed out waiting for \(reason)")
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }
    static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }
    static func expect(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure(errorDescription: reason) }
    }
}
