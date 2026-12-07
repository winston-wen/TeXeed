import AppKit

@MainActor private final class HiddenRevisionWindow: TeXeedWindow {
    private var currentSheet: (NSWindow, ((NSApplication.ModalResponse) -> Void)?)?
    override var attachedSheet: NSWindow? { currentSheet?.0 }
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        currentSheet = (sheetWindow, completionHandler)
    }
    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard currentSheet?.0 === sheetWindow else { return }
        let completion = currentSheet?.1
        currentSheet = nil
        completion?(returnCode)
    }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
}

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    private static let instruction = "请改写第 1 轮：把约定改为 x=2，并同步确实沿用了这个定义的结论。"
    private static let original = "因此约定 $x=1$。"
    private static let latest = "因此约定 $x=2$。"

    static func main() async {
        do {
            let result = try await run()
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1], phase = args[2], childID = args[3]
        let before = args.contains("--before")
        let reopen = args.contains("--reopen")
        let model = NSApplication.shared
        model.setActivationPolicy(.prohibited)
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = HiddenRevisionWindow(contentRect: NSRect(x: -4500, y: 50, width: 970, height: reopen ? 350 : 710),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root)
        let reader = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 回答阅读区" }, "Reader missing")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "Composer missing")
        func texts(_ view: NSView) -> [String] { views(view).compactMap { ($0 as? NSTextField)?.stringValue } }
        func button(_ label: String, in view: NSView) -> NSButton? {
            views(view).compactMap { $0 as? NSButton }.first { !$0.isHiddenOrHasHiddenAncestor &&
                ($0.title == label || $0.accessibilityLabel() == label || $0.toolTip == label) }
        }
        func checkBook() async throws {
            let snapshot: AINotebook = try await Bridge.required({ var r = BridgeRequest("aiNotebook"); r.root = root; return r }())
            let parent = try require(snapshot.conversations.first { $0.id == "root" }, "Parent missing")
            let child = try require(snapshot.conversations.first { $0.id == childID }, "Child missing")
            try check(parent.turns.count == 3 && parent.turns[0].answer.contains(latest) && parent.turns[2].answer == "独立结论保持原样。",
                      "Unexpected primary, unrelated answer or extra turns")
            let expected = !before && ["full", "ask", "draft"].contains(phase) ? latest : original
            try check(parent.turns[1].answer.contains(expected) && parent.turns[1].answer.contains(#"\eqref{1:a}"#), "Dependent conclusion or cross-turn reference changed unexpectedly")
            try check(child.branchAnchor?.previewSource == "x=1" && child.draft == "保留子会话草稿",
                      "Child source snapshot or draft changed")
        }
        func followLink(_ prefix: String) throws {
            let storage = try require(reader.textStorage, "Reader storage missing")
            var destination: (String, NSRange)?
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let value = value as? String, value.hasPrefix(prefix) { destination = (value, range); stop.pointee = true }
            }
            let (link, range) = try require(destination, "Expected reader link \(prefix)")
            reader.scrollRangeToVisible(range)
            try check(pane.textView(reader, clickedOnLink: link, at: range.location), "Could not follow reader link")
        }
        if reopen {
            try await until("persisted parent rendered") { reader.string.contains("独立结论保持原样") }
            try await checkBook()
            // The standalone controller swaps conversations in one reader. The
            // separate-pane regression covers preserving a pre-existing selection.
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            try followLink("texeed-branch:")
            func returnButton() -> NSButton? {
                views(pane).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
                }
            }
            try await until("original formula preview and branch draft reopened") { returnButton() != nil && composer.string == "保留子会话草稿" }
            try require(returnButton(), "No real return-to-source button").performClick(nil)
            var readingState = ""
            do {
                try await until("branch reveals the latest source formula") {
                    guard controller.currentConversationID == "root", reader.string.contains("独立结论保持原样"),
                          let storage = reader.textStorage, let port = reader.enclosingScrollView else { return false }
                    var source: NSRange?
                    var formulas: [String] = []
                    storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                        guard let group = value as? AIFormulaGroup else { return }
                        formulas.append(group.specification.source)
                        if group.specification.display && group.specification.source == "x=2" {
                            source = range
                            stop.pointee = true
                        }
                    }
                    readingState = "formulae \(formulas)"
                    guard let source else { return false }
                    let local = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: source, actualRange: nil)), from: nil)
                    let height = port.contentSize.height
                    let expected = max(0, min(local.midY - height / 2, reader.bounds.height - height))
                    let selection = reader.selectedRange()
                    readingState += ", rect \(local), clip \(port.contentView.bounds), expected Y \(expected), selection \(selection)"
                    return reader.visibleRect.intersects(local) && abs(port.contentView.bounds.minY - expected) < 1 &&
                        (before ? NSIntersectionRange(selection, source).length > 0 : selection.length == 0)
                }
            } catch {
                throw Failure("\(error.localizedDescription); \(readingState)")
            }
            return ["reopenedLatestPrimaryFromOriginalBranch": true, "foregroundUnchanged": foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier]
        }

        try await until("initial reading and writer ready") { reader.string.contains("独立结论保持原样") && composer.isEditable }
        window.makeFirstResponder(composer)
        composer.insertText(instruction, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try await until("native send ready") { button("发送", in: pane)?.isEnabled == true }
        let startHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try require(button("发送", in: pane), "Native send missing").performClick(nil)
        var approvals: [String] = []
        var primaryPublished: Double?
        let asks = ["ask", "deny", "permission", "version"].contains(phase)
        if asks {
            try await until("primary confirmation presented") { window.attachedSheet?.contentView != nil }
            let sheet = try require(window.attachedSheet, "Missing primary confirmation")
            let content = try require(sheet.contentView, "Missing primary confirmation view")
            try check(texts(content).contains("确认写回改稿"), "Wrong first approval prompt")
            approvals.append("primary")
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            try await until("related turn has its own confirmation") { window.attachedSheet?.contentView != nil }
            let related = try require(window.attachedSheet, "Missing related confirmation")
            let body = try require(related.contentView, "Missing related confirmation view")
            try check(texts(body).contains("确认连带改稿 · 第 2 轮"), "Wrong affected turn or reused primary confirmation")
            approvals.append("related-2")
            let primary = try await revision(root, "a1")
            let pending = try await revision(root, "a2")
            try check(primary.history?.last?.source?.contains(latest) == true && pending.history?.isEmpty != false,
                      "Primary must already be durable while the affected round still awaits approval")
            if phase == "permission" {
                var change = BridgeRequest("aiPermission")
                change.root = root
                change.conversationId = "root"
                change.permission = .readOnly
                let _: AINotebook = try await Bridge.required(change)
            } else if phase == "version" {
                let row = try require(pending.rows.first, "Missing row for the late user save")
                var change = BridgeRequest("aiRevisionCommit")
                change.root = root
                change.conversationId = "root"
                change.turnId = "a2"
                change.revisionVersion = pending.version
                let parts = row.parts + [.init(kind: "text", value: " 另一个窗口的手稿。")]
                change.revisionChanges = [.init(row: row.id, position: "replace", paragraphs: [.init(level: row.level, parts: parts)])]
                let _: AIRevision = try await Bridge.required(change)
            }
            window.endSheet(related, returnCode: phase == "deny" ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        }
        try await until("AI write-back completed") {
            let values = texts(pane)
            if primaryPublished == nil && (values.contains("原轮已保存，正在复核相关轮次…") || values.contains { $0.hasPrefix("AI 修订已写回原轮") }) {
                primaryPublished = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            return values.contains { $0.hasPrefix("AI 修订已写回原轮") }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        try await Task.sleep(for: .milliseconds(520))
        pane.layoutSubtreeIfNeeded()
        let settledHeap = heap() - startHeap
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try await checkBook()
        try check(window.attachedSheet == nil && foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "A sheet remained or another app was activated")
        let primary = try await revision(root, "a1")
        let related = try await revision(root, "a2")
        return ["approvals": approvals, "elapsedMilliseconds": elapsed, "visiblePrimaryMilliseconds": primaryPublished ?? elapsed,
                "netLiveHeapAt520ms": settledHeap, "visibleControls": controls, "primaryHistory": primary.history?.count ?? 0,
                "relatedHistory": related.history?.count ?? 0, "foregroundUnchanged": true]
    }

    private static func revision(_ root: String, _ turn: String) async throws -> AIRevision {
        var request = BridgeRequest("aiRevision")
        request.root = root
        request.conversationId = "root"
        request.turnId = turn
        return try await Bridge.required(request)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws { if !value() { throw Failure(message) } }
    private static func require<T>(_ value: T?, _ message: String) throws -> T { guard let value else { throw Failure(message) }; return value }
    private static func until(_ label: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(22)
        while !test() {
            if ContinuousClock.now > deadline { throw Failure("Timeout: " + label) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
