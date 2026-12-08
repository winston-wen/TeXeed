import AppKit
import Darwin

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let projectFile: String
        let outsideFile: String
        let directory: String
        let changedProjectText: String
        let changedOutsideText: String
        let draft: String
    }
    struct DirectoryFixture: Decodable {
        let folder: String
        let file: String
        let changedText: String
        let draft: String
    }
    struct InvalidFixture: Decodable {
        let validName: String
        let emptyName: String
        let unsupportedName: String
        let draft: String
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        if args.contains("--invalid-files") {
            let fixture = try JSONDecoder().decode(InvalidFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            return try await invalidFiles(root: root, fixture: fixture, arguments: Set(args))
        }
        if args.contains("--external-directory") {
            let fixture = try JSONDecoder().decode(DirectoryFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
            return try await externalDirectory(root: root, fixture: fixture, measuring: args.contains("--measure"))
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let own = root.appendingPathComponent(fixture.projectFile)
        let outside = root.deletingLastPathComponent().appendingPathComponent(fixture.outsideFile)
        let folder = root.appendingPathComponent(fixture.directory, isDirectory: true)
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 820, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: .zero)
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        defer { controller.close() }
        controller.show(root: root.path, selecting: "fixture")
        try await until("the preexisting composer draft") { view.draft == fixture.draft }
        let text = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" })
        let measuring = args.contains("--measure")
        text.setSelectedRange(NSRange(location: 2, length: measuring ? 2 : 4))
        let originalSelection = text.selectedRange()
        let finder = Drag(window: window, source: nil, operations: [.copy, .link])
        defer { finder.draggingPasteboard.releaseGlobally() }
        try expect(finder.draggingPasteboard.writeObjects([own as NSURL]), "Could not supply the simulated Finder file URL")

        func request(_ command: String, properties: (inout BridgeRequest) -> Void = { _ in }) async throws -> AIConversation {
            var query = BridgeRequest(command)
            query.root = root.path
            query.conversationId = "fixture"
            properties(&query)
            let book: AINotebook = try await Bridge.required(query)
            return try require(book.conversations.first { $0.id == "fixture" })
        }
        func waitAttachments(_ count: Int) async throws {
            try await until("the native attachment button updates to \(count)") {
                views(view).compactMap { $0 as? NSButton }.contains { $0.title == "附件 · \(count)" }
            }
        }
        func unchangedInput() throws {
            try expect(view.draft == fixture.draft && text.selectedRange() == originalSelection,
                       "Dropping a file replaced the draft or text selection")
        }
        try expect(text.draggingEntered(finder) == .copy, "The native destination did not accept Finder's copy operation")

        #if AI_ATTACHMENT_DROP_BASELINE
        let candidate = false
        #else
        let candidate = true
        let composer = try require(text as? AIComposer)
        try expect(composer.registeredDraggedTypes.contains(.texeedProjectFile) &&
                   composer.registeredDraggedTypes.contains(.fileURL), "The actual composer is not registered for both drag formats")
        #endif

        if measuring {
            let initialHeap = heap()
            let start = ContinuousClock.now
            #if AI_ATTACHMENT_DROP_BASELINE
            try expect(text.performDragOperation(finder), "Finder drop did not reach the older native destination")
            #else
            try expect(composer.acceptAttachmentDrop(finder.draggingPasteboard, modifiers: .shift), "Shift file drop was not handled")
            #endif
            let immediate = elapsed(start)
            try await waitAttachments(1)
            try await Task.sleep(for: .milliseconds(50))
            view.layoutSubtreeIfNeeded()
            let settled = elapsed(start)
            let bytes = heap() - initialHeap
            let controls = views(view).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
            let attached = try await request("aiNotebook").attachments
            try expect(attached.count == 1 && attached[0].rows?.first?.referencePath ==
                       (candidate ? fixture.projectFile : nil), "Wrong attachment kind in paired run")
            try unchangedInput()
            try expect(!window.isVisible && !NSApp.isActive, "The probe exposed a window")
            return ["dispatchMilliseconds": immediate, "settledMilliseconds": settled, "netLiveHeapBytes": bytes,
                    "visibleControls": controls, "referencePath": attached[0].rows?.first?.referencePath ?? ""]
        }

        #if AI_ATTACHMENT_DROP_BASELINE
        throw Failure(errorDescription: "The baseline only runs the compared Finder drop")
        #else
        let sidebar = WorkspaceView(frame: .zero)
        sidebar.changeMode(.files, notify: false)
        sidebar.setRows([.init(title: own.lastPathComponent, path: own.path)], empty: "")
        let table = try require(views(sidebar).compactMap { $0 as? NSTableView }.first)
        let writer = try require(sidebar.tableView(table, pasteboardWriterForRow: 0))
        let projectDrag = Drag(window: window, source: table, operations: .link)
        defer { projectDrag.draggingPasteboard.releaseGlobally() }
        try expect(projectDrag.draggingPasteboard.writeObjects([writer]) &&
                   projectDrag.draggingPasteboard.string(forType: .texeedProjectFile) == own.path, "The real project sidebar did not supply its file")
        try expect(composer.draggingEntered(projectDrag) == .link && composer.draggingUpdated(projectDrag) == .link,
                   "Project sidebar drag lost its native Link operation")
        try expect(composer.performDragOperation(projectDrag), "Ordinary project sidebar drop was not handled")
        try await waitAttachments(1)
        try expect(composer.acceptAttachmentDrop(projectDrag.draggingPasteboard, modifiers: .shift), "Shift project sidebar drop was not handled")
        try await waitAttachments(2)
        let sidebarEntries = try await request("aiNotebook").attachments
        try expect(sidebarEntries.map(\.kind) == ["upload", "reference"] &&
                   sidebarEntries[0].rows?.first?.referencePath == nil &&
                   sidebarEntries[1].rows?.first?.referencePath == fixture.projectFile,
                   "The two native project sidebar drops did not differentiate snapshot and reference")

        finder.draggingPasteboard.clearContents()
        try expect(finder.draggingPasteboard.writeObjects([own as NSURL, folder as NSURL, outside as NSURL]), "Mixed Finder data was not written")
        try expect(composer.acceptAttachmentDrop(finder.draggingPasteboard, modifiers: .shift), "Mixed Shift Finder drop was not handled")
        try await waitAttachments(5)
        let attached = try await request("aiNotebook")
        let mixed = try require(attached.attachments.last)
        let rows = try require(mixed.rows)
        try expect(rows.count == 3 && rows.map(\.name) == [fixture.projectFile, fixture.directory + "/", outside.lastPathComponent] &&
                   rows[0].referencePath == fixture.projectFile && rows[1].isFolder && rows[2].referencePath == nil &&
                   Set(rows.map(\.id)).count == 3, "Mixed Finder drop changed ordered paths, duplicate names, or attachment kind")

        finder.draggingPasteboard.clearContents()
        try expect(finder.draggingPasteboard.writeObjects([outside as NSURL]), "Could not build the single external Finder drop")
        try expect(composer.acceptAttachmentDrop(finder.draggingPasteboard, modifiers: .shift), "Single external Shift drop was not handled")
        try await waitAttachments(6)
        let external = try require(try await request("aiNotebook").attachments.last)
        try expect(external.kind == "upload" && external.rows?.first?.referencePath == nil,
                   "Shift promoted an external file to a path reference")

        finder.draggingPasteboard.clearContents()
        try expect(finder.draggingPasteboard.writeObjects([own as NSURL, outside as NSURL]), "Could not build the same-name Finder paste")
        try expect(composer.acceptPastedAttachments(finder.draggingPasteboard), "File paste was not handled")
        try await waitAttachments(8)
        let pasted = try require(try await request("aiNotebook").attachments.last)
        let duplicateRows = try require(pasted.rows)
        try expect(duplicateRows.count == 2 && duplicateRows.allSatisfy { $0.name == "notes.txt" && $0.referencePath == nil } &&
                   duplicateRows[0].id != duplicateRows[1].id, "Same-name snapshots did not keep separate row identity")
        let removed = try await request("aiAttachmentRemove") {
            $0.attachmentId = pasted.id
            $0.attachmentItemId = duplicateRows[1].id
        }
        let keptRows = removed.attachments.first { $0.id == pasted.id }?.rows
        try expect(keptRows?.map(\.id) == [duplicateRows[0].id], "Removing the second same-name item changed the first")
        let unselected = try await request("aiAttachmentSelect") { $0.attachmentId = pasted.id; $0.attachmentSelected = false }
        try expect(unselected.attachments.filter { $0.id != pasted.id }.allSatisfy(\.selected), "Selection was not independent")
        let withoutDuplicateReference = try await request("aiAttachmentSelect") {
            $0.attachmentId = sidebarEntries[1].id
            $0.attachmentSelected = false
        }
        try expect(withoutDuplicateReference.attachments.first { $0.id == mixed.id }?.selected == true,
                   "Deselecting the sidebar reference changed the mixed batch")

        let escaped = root.appendingPathComponent("escape/notes.txt")
        finder.draggingPasteboard.clearContents()
        try expect(finder.draggingPasteboard.writeObjects([escaped as NSURL]), "Could not build the escaping symlink drag")
        let originalHandler = composer.addAttachments
        var picked: [AIAttachmentInput] = []
        composer.addAttachments = { picked = $0 }
        _ = composer.acceptAttachmentDrop(finder.draggingPasteboard, modifiers: .shift)
        composer.addAttachments = originalHandler
        try expect(picked.count == 1 && picked[0].kind == "upload", "An escaping symlink was promoted to a live reference")
        var blocked = false
        do { _ = try await request("aiAttachmentAdd") { $0.attachments = picked } }
        catch { blocked = error.localizedDescription.contains("符号链接") }
        try expect(blocked, "The existing bridge validation did not reject the escaping symlink")

        try unchangedInput()
        let persisted = try await request("aiNotebook")
        try expect(persisted.draft == fixture.draft, "Stored draft changed before send")
        try Data(fixture.changedProjectText.utf8).write(to: own)
        try Data(fixture.changedOutsideText.utf8).write(to: outside)
        _ = try await request("aiSend") { $0.text = "对照同名上传快照和路径引用。"; $0.profileId = "drop-fixture" }
        try expect(!window.isVisible && !NSApp.isActive &&
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront, "The probe exposed a window or changed focus")
        return ["sidebarStates": sidebarEntries.map(\.kind), "shiftFinderOrderedRows": rows.map(\.name),
                "singleExternalShiftIsSnapshot": true,
                "selectedUTF16": ["offset": originalSelection.location, "length": originalSelection.length],
                "sameNamePasteRowsDistinct": true, "removedOnlySecond": true, "independentGroupSelection": true,
                "escapingSymlinkRejected": true, "inputAndSelectionPreserved": true]
        #endif
    }

    static func externalDirectory(root: URL, fixture: DirectoryFixture, measuring: Bool) async throws -> [String: Any] {
        let directory = root.deletingLastPathComponent().appendingPathComponent(fixture.folder, isDirectory: true)
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 820, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 820, height: 620))
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        defer { controller.close() }
        controller.show(root: root.path, selecting: "fixture")
        try await until("preexisting draft") { view.draft == fixture.draft }
        let text = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" })
        text.setSelectedRange(NSRange(location: 2, length: 2))
        let selection = text.selectedRange()
        let drag = Drag(window: window, source: nil, operations: .copy)
        defer { drag.draggingPasteboard.releaseGlobally() }
        try expect(drag.draggingPasteboard.writeObjects([directory as NSURL]), "Missing Finder directory URL")
        try expect(text.draggingEntered(drag) == .copy, "Native composer did not accept the Finder directory")

        func request(_ command: String, conversation: String = "fixture",
                     fill: (inout BridgeRequest) -> Void = { _ in }) async throws -> AINotebook {
            var query = BridgeRequest(command)
            query.root = root.path
            query.conversationId = conversation
            fill(&query)
            return try await Bridge.required(query)
        }
        func countIs(_ value: Int) -> Bool {
            let title = value == 0 ? "附件" : "附件 · \(value)"
            return views(view).compactMap { $0 as? NSButton }.contains { $0.title == title }
        }
        func verify(_ attached: AIAttachment) throws {
            let row = try require(attached.rows?.first)
            try expect(attached.kind == "reference" && attached.isFolder && attached.fileCount == 1 && row.isFolder &&
                       row.referencePath == directory.path + "/" && row.displayPath(in: root.path) == directory.path + "/",
                       "The selected directory did not retain its path and native folder row")
        }
        func send(_ prompt: String, conversation: String = "fixture") async throws {
            let latest = try await request("aiSend", conversation: conversation) {
                $0.text = prompt
                $0.profileId = "drop-fixture"
            }
            try expect(latest.conversations.first { $0.id == conversation }?.turns.last?.answer == "目录读取完成。", "The selected directory was not read")
        }

        if measuring {
            let composer = try require(text as? AIComposer)
            var captured: [AIAttachmentInput] = []
            composer.addAttachments = { captured = $0 }
            let beforeHeap = heap()
            let start = ContinuousClock.now
            try expect(composer.performDragOperation(drag), "Finder directory drop did not reach the native editor")
            let dispatch = elapsed(start)
            let stored: AINotebook?
            do { stored = try await request("aiAttachmentAdd") { $0.attachments = captured } }
            catch {
                guard error.localizedDescription.contains("实时引用只能访问当前项目") else { throw error }
                stored = nil
            }
            let afterBridge = elapsed(start)
            if let stored { view.show(stored, selectedID: "fixture", replaceDraft: false) }
            try await Task.sleep(for: .milliseconds(50))
            view.layoutSubtreeIfNeeded()
            let settled = elapsed(start)
            let delta = heap() - beforeHeap
            let controls = views(view).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
            try expect(captured.count == 1 && countIs(stored == nil ? 0 : 1) && view.draft == fixture.draft &&
                       text.selectedRange() == selection && !window.isVisible && !NSApp.isActive, "Paired drop changed an unrelated native state")
            return ["dispatchMilliseconds": dispatch, "bridgeMilliseconds": afterBridge, "settledMilliseconds": settled,
                    "netLiveHeapBytes": delta, "visibleControls": controls, "stored": stored != nil]
        }

        try expect(text.performDragOperation(drag), "Finder directory drop did not reach the native controller")
        try await until("native attachment count increases") { countIs(1) }
        try expect(view.draft == fixture.draft && text.selectedRange() == selection, "Dropping a directory changed the draft or selection")
        let before = try require(try await request("aiNotebook").conversations.first { $0.id == "fixture" })
        try verify(try require(before.attachments.first))
        let originalId = before.attachments.first?.id
        controller.close()
        controller.show(root: root.path, selecting: "fixture")
        try await until("reopened native attachment count") { countIs(1) && view.draft == fixture.draft }
        let reopened = try require(try await request("aiNotebook").conversations.first { $0.id == "fixture" })
        try verify(try require(reopened.attachments.first))
        try expect(reopened.attachments.first?.id == originalId && reopened.draft == fixture.draft, "Reopening altered the attachment or draft")

        let checks = [(directory.appendingPathComponent(fixture.file).path, "其他实时引用"),
                      ("../" + fixture.folder, "其他实时引用"),
                      (directory.deletingLastPathComponent().appendingPathComponent("linked-dir").path, "符号链接")]
        for (path, message) in checks {
            var rejected = false
            do { _ = try await request("aiAttachmentAdd") { $0.attachments = [.init(kind: "reference", path: path)] } }
            catch { rejected = error.localizedDescription.contains(message) }
            try expect(rejected, "The bridge did not reject an external file, relative path or followed link")
        }
        try await send(fixture.draft)
        try Data(fixture.changedText.utf8).write(to: directory.appendingPathComponent(fixture.file))
        try await send("再次读取前一轮引用的文件夹。")
        try await send("在旧会话中读取同一文件夹。", conversation: "legacy")
        try expect(!window.isVisible && !NSApp.isActive &&
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront, "The directory probe exposed a window or changed focus")
        return ["savedAndReopened": true, "draftAndSelectionPreserved": true, "relativeAndFileReferencesRejected": true,
                "linkedDirectoryRejected": true, "newAndLegacyRequestsCompleted": true]
    }

    static func invalidFiles(root: URL, fixture: InvalidFixture, arguments: Set<String>) async throws -> [String: Any] {
        let beforeFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 820, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 820, height: 620))
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        defer { controller.close() }
        controller.show(root: root.path, selecting: "fixture")
        try await until("the preexisting composer draft") { view.draft == fixture.draft }
        let composer = try require(views(view).compactMap { $0 as? AIComposer }.first)
        try expect(window.makeFirstResponder(composer), "Could not focus the native composer")
        let selection = NSRange(location: 2, length: 4)
        composer.setSelectedRange(selection)
        let allInvalid = arguments.contains("--all-invalid")
        let homogeneous = arguments.contains("--homogeneous")
        let mode = arguments.contains("--upload") ? "upload" : arguments.contains("--paste") ? "paste" : "drop"
        var names = allInvalid ? [fixture.emptyName, fixture.unsupportedName] :
            homogeneous ? [fixture.validName, "also-valid.txt"] : [fixture.validName, fixture.emptyName]
        if arguments.contains("--reverse") { names.reverse() }
        let urls = names.map { root.appendingPathComponent($0) }
        let drag = Drag(window: window, source: nil, operations: .copy)
        defer { drag.draggingPasteboard.releaseGlobally() }
        try expect(drag.draggingPasteboard.writeObjects(urls.map { $0 as NSURL }), "Could not write the fixture file list")

        #if AI_ATTACHMENT_MIXED_BATCH_BASELINE
        let failureExpected = !homogeneous
        #else
        let failureExpected = allInvalid
        #endif
        let rowNames = homogeneous ? names : [fixture.validName]
        let count = failureExpected ? 0 : rowNames.count
        let title = count == 0 ? "附件" : "附件 · \(count)"
        let emptyNotice = "已跳过空文件 " + fixture.emptyName
        func notice() -> String? {
            views(view).filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { view in
                (view as? NSTextField)?.stringValue ?? view.accessibilityValue() as? String
            }.first { $0.contains(emptyNotice) }
        }
        func countIsReady() -> Bool {
            views(view).compactMap { $0 as? NSButton }.contains { $0.title == title }
        }
        func notebook() async throws -> AIConversation {
            var request = BridgeRequest("aiNotebook")
            request.root = root.path
            request.conversationId = "fixture"
            let book: AINotebook = try await Bridge.required(request)
            return try require(book.conversations.first { $0.id == "fixture" })
        }
        if mode == "drop" {
            try expect(composer.draggingEntered(drag) == .copy && composer.draggingUpdated(drag) == .copy,
                       "The native destination did not accept Finder file URLs")
        }
        let initialHeap = heap()
        let start = ContinuousClock.now
        switch mode {
        case "upload":
            #if AI_ATTACHMENT_MIXED_BATCH_BASELINE
            controller.addAttachments(urls.map { .init(kind: "upload", path: $0.path) })
            #else
            controller.attachSelectedFiles(urls, kind: "upload")
            #endif
        case "paste":
            try expect(composer.acceptPastedAttachments(drag.draggingPasteboard), "The native composer declined a file paste")
        default:
            try expect(composer.performDragOperation(drag), "The Finder file list did not reach the native controller")
        }
        let dispatch = elapsed(start)
        if failureExpected {
            try await until("the existing attachment error action") { AttachmentAlertProbe.alert != nil }
        } else {
            try await until("the accepted file count and skipped-file notice") {
                countIsReady() && (homogeneous || notice() != nil)
            }
        }
        let update = elapsed(start)
        try await Task.sleep(for: .milliseconds(50))
        view.layoutSubtreeIfNeeded()
        let settled = elapsed(start)
        let bytes = heap() - initialHeap
        let controls = views(view).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
        let visibleNotice = notice() ?? ""
        let errorMessage = AttachmentAlertProbe.alert.map { $0.messageText + " " + $0.informativeText } ?? ""
        if failureExpected { try expect(errorMessage.contains(fixture.emptyName), "The attachment alert omitted the rejected file") }
        try expect(countIsReady() && view.draft == fixture.draft && composer.selectedRange() == selection,
                   "The file batch changed the draft, selection or native attachment count")
        if !failureExpected { try expect(window.firstResponder === composer, "The successful batch moved composer focus") }
        let saved = try await notebook()
        let rows = saved.attachments.flatMap { $0.rows ?? [] }
        try expect(saved.draft == fixture.draft && saved.attachments.count == (failureExpected ? 0 : 1) &&
                   rows.map(\.name) == (failureExpected ? [] : rowNames) && rows.allSatisfy { $0.referencePath == nil },
                   "The notebook did not save the valid upload in its original order")
        if !arguments.contains("--measure") {
            controller.close()
            controller.show(root: root.path, selecting: "fixture")
            try await until("the reopened composer draft and attachments") { view.draft == fixture.draft && countIsReady() }
            let reopened = try await notebook()
            try expect(reopened.attachments == saved.attachments && reopened.draft == saved.draft,
                       "Reopening changed the selected snapshot or draft")
        }
        try expect(!window.isVisible && !NSApp.isActive && window.attachedSheet == nil,
                   "The probe exposed or activated a window")
        return ["mode": mode, "inputOrder": names, "accepted": rows.map(\.name), "notice": visibleNotice,
                "attachmentAlert": errorMessage, "dispatchMilliseconds": dispatch, "updatedMilliseconds": update,
                "settledMilliseconds": settled, "netLiveHeapBytes": bytes, "visibleControls": controls,
                "draft": saved.draft, "selection": [selection.location, selection.length],
                "frontApplicationUnchanged": NSWorkspace.shared.frontmostApplication?.processIdentifier == beforeFront]
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func until(_ description: String, ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            try expect(ContinuousClock.now < deadline, "Missing native state: " + description)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to: .now).components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing native drag fixture data or view") }
        return value
    }
}

@MainActor enum AttachmentAlertProbe {
    static var alert: NSAlert?
}

@MainActor private final class Drag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    var draggingLocation: NSPoint { .zero }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSource: Any?
    let draggingSequenceNumber = 1
    let draggingSourceOperationMask: NSDragOperation
    nonisolated var draggedImage: NSImage? { nil }
    var draggedImageLocation: NSPoint { .zero }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(window: NSWindow, source: Any?, operations: NSDragOperation) {
        draggingDestinationWindow = window
        draggingSource = source
        draggingSourceOperationMask = operations
        super.init()
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
