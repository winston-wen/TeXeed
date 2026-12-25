import AppKit
import Darwin

@MainActor private final class HiddenAIProjectWindow: TeXeedWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum AIProjectSaveMarkdownProbe {
    private enum Failure: LocalizedError {
        case assertion(String)
        var errorDescription: String? {
            if case .assertion(let message) = self { return message }
            return nil
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let gate = URL(fileURLWithPath: CommandLine.arguments[2])
        let mode = CommandLine.arguments[3]
        let originalBytes = try Data(contentsOf: fixture)
        let prefix = Data([0xef, 0xbb, 0xbf])
        let original = String(decoding: originalBytes.dropFirst(prefix.count), as: UTF8.self)
        let marker = "A11"
        let updated = marker + "-保存"
        let newest = original.replacingOccurrences(of: marker, with: updated)
        let expectedBytes = prefix + Data(newest.utf8)
        let window = HiddenAIProjectWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 1100, height: 740),
                                           styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.fixtureOpenMarkdown(fixture.path)
        let workspace = delegate.fixtureWorkspace
        let state = delegate.fixtureState
        let editor = workspace.editor
        try await until("project opened with the current Markdown source") {
            !state.opening && state.activeFile?.name == fixture.lastPathComponent && state.activeText == original
        }
        let root = try need(state.entry?.project.root, "active project root")
        let request = AIProjectToolRequest(name: .save, root: root, path: nil, relative: nil, expected: nil,
                                           offset: nil, length: nil, replacement: nil, content: nil, query: nil,
                                           depth: nil, pageOffset: nil)
        editor.layoutSubtreeIfNeeded()
        let source = try need(descendants(editor).compactMap { $0 as? NSTextView }.first, "source TextKit view")
        try check(window.makeFirstResponder(source), "could not focus the hidden editor")
        try await until("the actual inline table is visible") {
            descendants(editor).compactMap { $0 as? AIReadingTable }.contains { $0.textView.string.contains(marker) }
        }
        let table = try need(descendants(editor).compactMap { $0 as? AIReadingTable }.first { $0.textView.string.contains(marker) },
                             "inline Markdown table")
        let surface = table.textView
        let occurrence = (surface.string as NSString).range(of: marker)
        let layout = try need(surface.layoutManager, "table text layout")
        let container = try need(surface.textContainer, "table text container")
        layout.ensureLayout(forCharacterRange: occurrence)
        let glyphs = layout.glyphRange(forCharacterRange: occurrence, actualCharacterRange: nil)
        let cell = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = surface.textContainerOrigin
        let point = surface.convert(NSPoint(x: origin.x + cell.midX, y: origin.y + cell.midY), to: nil)
        surface.mouseDown(with: try need(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
            "local cell click"))
        let input = try need(window.firstResponder as? NSTextView, "active native cell")
        try check(input !== source && input.string == marker && editor.isEditingMarkdownCell, "cell did not enter editing")
        input.insertText("-保存", replacementRange: NSRange(location: input.string.utf16.count, length: 0))
        let entered = gate.appendingPathComponent("entered.json")
        try await until("real markdownTableCell command is pending") { FileManager.default.fileExists(atPath: entered.path) }
        func release() throws {
            try Data().write(to: gate.appendingPathComponent("release"), options: .atomic)
        }
        defer { try? release() }
        if mode == "settled" {
            try release()
            try await until("cell draft arrived before starting ordinary save") { state.activeText == newest && !editor.hasPendingMarkdownCell }
        } else {
            try check(state.activeText == original && editor.hasPendingMarkdownCell && input.string == updated,
                      "race fixture had already updated the source")
        }
        let before = heap()
        let clock = ContinuousClock()
        let started = clock.now
        var result: Result<AIProjectToolReply, Error>?
        let save = Task {
            do { result = .success(try await delegate.fixtureSaveTool(request)) }
            catch { result = .failure(error) }
        }
        let replyWhileHeld: Bool
        let diskWhileHeld: Data
        if mode == "settled" {
            replyWhileHeld = false
            diskWhileHeld = try Data(contentsOf: fixture)
        } else {
            try await Task.sleep(for: .milliseconds(220))
            replyWhileHeld = result != nil
            diskWhileHeld = try Data(contentsOf: fixture)
            try check(diskWhileHeld == originalBytes, "a save escaped the held cell")
            if mode == "baseline" {
                try check(replyWhileHeld, "baseline did not acknowledge early")
                let early = try need(result, "premature tool reply").get()
                try check(early.ok && early.text == "已保存项目修改。", "baseline did not report a successful save")
            } else {
                try check(!replyWhileHeld && !FileManager.default.fileExists(atPath: gate.appendingPathComponent("bridge-save").path),
                          "AI replied or submitted a file save before the cell completed")
            }
            try release()
        }
        await save.value
        let reply = try need(result, "tool save reply").get()
        let replyMilliseconds = milliseconds(started.duration(to: clock.now))
        try check(reply.ok && reply.text == "已保存项目修改。", "AI did not report the expected save result")
        try await until("completed live cell edit is visible in the document buffer") {
            state.activeText == newest && !editor.hasPendingMarkdownCell
        }
        try await Task.sleep(for: .milliseconds(65))
        let settledMilliseconds = milliseconds(started.duration(to: clock.now)) - 65
        let savedBytes = try Data(contentsOf: fixture)
        try check(savedBytes == (mode == "baseline" ? originalBytes : expectedBytes),
                  "saved bytes did not match the expected BOM/CRLF fixture")
        try check(editor.isEditingMarkdownCell && window.firstResponder === input && input.string == updated,
                  "saving moved focus or rewrote the active cell")
        let dirtyBeforeUndo = !state.dirty.isEmpty
        try check(dirtyBeforeUndo == (mode == "baseline"), "save left an unexpected dirty buffer")
        let controls = descendants(workspace).filter {
            ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
        let retained = heap() - before
        let undo = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 2,
                                            windowNumber: window.windowNumber, context: nil, characters: "z",
                                            charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6),
                            "local Undo event")
        try check(input.performKeyEquivalent(with: undo), "Cmd+Z did not reach the table's document undo")
        try await until("Undo restores the original cell in the live editor") {
            state.activeText == original && !editor.hasPendingMarkdownCell && input.string == marker
        }
        try check(try Data(contentsOf: fixture) == savedBytes, "Undo incorrectly wrote the document")
        try check(window.firstResponder === input && editor.isEditingMarkdownCell &&
                  NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive, "hidden validation moved focus or ordered a window")
        return ["mode": mode, "replyWhileHeld": replyWhileHeld, "replyText": reply.text ?? "",
                "diskUnchangedWhileHeld": diskWhileHeld == originalBytes, "diskHasTypedText": savedBytes == expectedBytes,
                "dirtyBeforeUndo": dirtyBeforeUndo, "keptActiveCell": true, "undoPreservedDisk": true,
                "baselineBOMBytes": originalBytes.prefix(3).map { Int($0) }, "replyMilliseconds": replyMilliseconds,
                "settledMilliseconds": settledMilliseconds, "heapDeltaBytes": retained, "visibleControls": controls]
    }

    private static func need<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure.assertion("Missing " + label) }
        return value
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.assertion(message) }
    }

    private static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<480 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(18))
        }
        throw Failure.assertion("Timed out: " + label)
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func heap() -> Int {
        var data = malloc_statistics_t()
        malloc_zone_statistics(nil, &data)
        return Int(data.size_in_use)
    }
}
