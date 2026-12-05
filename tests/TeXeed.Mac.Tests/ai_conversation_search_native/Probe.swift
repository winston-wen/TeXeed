import AppKit
import Darwin

@main @MainActor
private struct ConversationSearchProbe {
    struct Query: Decodable {
        let id: String
        let text: String
        let expected: [String]
        let before: [String]
    }

    struct Fixture: Decodable {
        let initialDraft: String
        let otherDraft: String
        let revisedTerm: String
        let queries: [Query]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let args = CommandLine.arguments
                let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
                let result = try await run(root: args[1], fixture: fixture, baseline: args.contains("--baseline"),
                                           formal: args.contains("--formal"))
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    private static func run(root: String, fixture: Fixture, baseline: Bool, formal: Bool) async throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: NSRect(x: -4200, y: 20, width: 1120, height: 760),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let host = try get(window.contentView, "native window content")
        let left = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 620, height: 760))
        let right = AIWorkspaceView(frame: NSRect(x: 620, y: 0, width: 500, height: 760))
        host.addSubview(left)
        host.addSubview(right)
        window.orderBack(nil)
        window.setContentSize(NSSize(width: 1120, height: 760))
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let first = AIWorkspaceController(view: left, window: window)
        let second = AIWorkspaceController(view: right, window: window)
        first.show(root: root, selecting: "conversation-a")
        second.show(root: root, selecting: "conversation-b")
        let reader = try get(views(left).compactMap { $0 as? AIReadingTextView }.first, "AI transcript")
        let composer = try get(views(left).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "original composer")
        let otherComposer = try get(views(right).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "second composer")
        try await wait("two loaded conversations") { composer.string == fixture.initialDraft && otherComposer.string == fixture.otherDraft }
        try check(reader.string.contains("撤稿旧词"), "Original transcript did not contain the saved answer")

        func search(_ pane: AIWorkspaceView) throws -> (AIMessageSearchBar, NSTextField, NSTextField) {
            pane.showSearch()
            let bar = try get(views(pane).compactMap { $0 as? AIMessageSearchBar }.first, "native AI find bar")
            let field = try get(views(bar).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "查找当前 AI 对话"
            }, "query field")
            let counter = try get(views(bar).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "查找结果"
            }, "match counter")
            try check(!bar.isHidden && AIWorkspaceView.focused(in: window) === pane, "Find focused a different pane")
            return (bar, field, counter)
        }
        func enter(_ text: String, into field: NSTextField) throws {
            try check(window.makeFirstResponder(field), "Could not focus the query")
            let editor = try get(field.currentEditor() as? NSTextView, "installed field editor")
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try check(editor.string.utf8.elementsEqual(text.utf8), "Native input silently changed the Unicode fixture")
        }
        func matches(_ pane: AIWorkspaceView) -> [String] {
            value("searchMatches", on: pane) ?? []
        }
        func selectedMatch() -> String? {
            let index: Int = value("searchIndex", on: left) ?? -1
            let ids = matches(left)
            return ids.indices.contains(index) ? ids[index] : nil
        }
        func state(_ id: String) -> AITurn? {
            let conversation: AIConversation? = value("current", on: left)
            return conversation?.turns.first { $0.id == id }
        }
        func invoke(_ item: NSButton) throws {
            let action = try get(item.action, "native find button selector")
            try check(NSApp.sendAction(action, to: item.target, from: item), "find action did not dispatch")
        }
        func escape(_ bar: AIMessageSearchBar, _ field: NSTextField, _ composer: NSTextView) throws {
            let editor = try get(field.currentEditor() as? NSTextView, "find Escape field editor")
            try check(bar.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) &&
                      bar.isHidden && window.firstResponder === composer, "Escape did not return to its own composer")
        }

        let (bar, field, count) = try search(left)
        if formal {
            let controlsBefore = visibleControls(left)
            let before = mallocBytes()
            var metrics: [[String: Any]] = []
            for query in ["回环词", "ASCII-MISSING-2635", "没有的汉字检索词", "ΑΛΛΗΣ"] {
                let start = time()
                try enter(query, into: field)
                let dispatch = elapsed(since: start)
                let expected = query == "回环词" ? ["a1", "a3"] : []
                try check(matches(left) == expected, "The paired query changed its common match set")
                try await Task.sleep(for: .milliseconds(65))
                metrics.append(["query": query, "milliseconds": dispatch, "netLiveMallocBytes": mallocBytes() - before,
                                "visibleControls": visibleControls(left)])
            }
            try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The probe changed the foreground app")
            return ["controlsBefore": controlsBefore, "measurements": metrics]
        }

        try check(state("a2")?.collapsed == true && state("a3")?.collapsed == true && state("a3")?.foldGroup != nil,
                  "The initial collapsed group did not load")
        try enter("回环词", into: field)
        try check(count.stringValue == "1/2" && selectedMatch() == "a1", "Initial match did not select the first result")
        let previous = try get(views(bar).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "上一个匹配"
        }, "previous result button")
        let next = try get(views(bar).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "下一个匹配"
        }, "next result button")
        try invoke(previous)
        try check(count.stringValue == "2/2" && selectedMatch() == "a3" &&
                  state("a2")?.collapsed == true && state("a3")?.collapsed != true && reader.string.contains("第三问"),
                  "Previous did not wrap or reveal just the intended folded turn")
        try invoke(next)
        try check(count.stringValue == "1/2" && selectedMatch() == "a1", "Next did not wrap to the first result")

        var lexical: [String: [String]] = [:]
        var lexicalStatus: [String: String] = [:]
        for query in fixture.queries {
            let first = matches(left).first
            try enter(query.text, into: field)
            let observed = matches(left)
            let expected = baseline ? query.before : query.expected
            try check(observed == expected, "Query \(query.id) matched \(observed) instead of \(expected)")
            let index = !baseline ? first.flatMap { expected.firstIndex(of: $0) } ?? 0 : 0
            try check(count.stringValue == (observed.isEmpty ? "0" : "\(index + 1)/\(observed.count)"),
                      "Match count and retained first target diverged for \(query.id)")
            lexical[query.id] = observed
            lexicalStatus[query.id] = count.stringValue
        }

        try enter("撤稿旧词", into: field)
        try check(matches(left) == ["a4"], "Could not find the original saved term")
        let oldTerm = (reader.string as NSString).range(of: "撤稿旧词")
        let layout = try get(reader.layoutManager, "native reading layout")
        let container = try get(reader.textContainer, "native reading container")
        layout.ensureLayout(forCharacterRange: oldTerm)
        let glyphs = layout.glyphRange(forCharacterRange: oldTerm, actualCharacterRange: nil)
        let glyphBox = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let point = reader.convert(glyphBox.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y), to: nil)
        let click = try get(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: point.midX, y: point.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "native revision menu event")
        let menu = try get(reader.menu(for: click), "answer context menu")
        let item = try get(menu.item(withTitle: "整理这一段"), "in-place revision menu item")
        let action = try get(item.action, "revision menu selector")
        try check(NSApp.sendAction(action, to: item.target, from: item), "Could not open the original paragraph editor")
        func revisionEditor() -> NSTextView? {
            views(left).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        try await wait("in-place answer source editor") { revisionEditor()?.string.contains("撤稿旧词") == true }
        let editor = try get(revisionEditor(), "active revision editor")
        editor.insertText(fixture.revisedTerm, replacementRange: (editor.string as NSString).range(of: "撤稿旧词"))
        first.commitAnswerIfEditing()
        try await wait("saved revision snapshot") { !first.isEditingAnswer && state("a4")?.answer.contains(fixture.revisedTerm) == true }
        let afterSave = matches(left)
        try check(count.stringValue == (baseline ? "1/1" : "0") && afterSave == (baseline ? ["a4"] : []),
                  "The match counter did not reflect the expected revision behavior")
        try enter(fixture.revisedTerm, into: field)
        try check(matches(left) == ["a4"], "Could not locate the newly saved term")

        let (otherBar, otherField, otherCount) = try search(right)
        try enter("另一栏专属", into: otherField)
        try check(otherCount.stringValue == "1/1" && matches(right) == ["b1"] && matches(left) == ["a4"],
                  "Opening the other AI pane changed the original pane's query")
        try escape(otherBar, otherField, otherComposer)
        _ = try search(left)
        try escape(bar, field, composer)
        try check(composer.string == fixture.initialDraft && otherComposer.string == fixture.otherDraft &&
                  front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "Search or revision modified the drafts or changed the foreground")
        return ["lexicalMatches": lexical, "lexicalStatus": lexicalStatus, "savedOldQueryMatches": afterSave,
                "savedNewQueryMatches": matches(left), "wrapVisits": ["a1", "a3", "a1"],
                "leftDraft": composer.string, "rightDraft": otherComposer.string, "otherPane": matches(right)]
    }

    private static func value<T>(_ name: String, on object: Any) -> T? {
        Mirror(reflecting: object).children.first { $0.label == name }?.value as? T
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    private static func visibleControls(_ root: NSView) -> Int {
        views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func time() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(since start: UInt64) -> Double { Double(time() - start) / 1_000_000 }

    private static func mallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func wait(_ description: String, until condition: () -> Bool) async throws {
        let start = time()
        while !condition() {
            try check(elapsed(since: start) < 12_000, "Timed out waiting for " + description)
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message) }
    }

    private static func get<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("Missing " + name) }
        return value
    }
}
