import AppKit
import CryptoKit

@main @MainActor
private struct HistoryProbe {
    struct Failure: Error { let text: String }

    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        guard let window = app.windows.first(where: { $0.title == "TeXeed" }),
              let workspace = views(window.contentView).compactMap({ $0 as? WorkspaceView }).first,
              let menu = app.mainMenu?.item(withTitle: "AI")?.submenu,
              let conversation = menu.item(withTitle: "AI 对话") else { throw Failure(text: "Missing workspace or AI command") }
        let path = CommandLine.arguments[2]
        delegate.application(app, open: [URL(fileURLWithPath: path)])
        try await wait { window.representedURL?.path == path }
        window.setContentSize(NSSize(width: 1200, height: 720))
        try await Task.sleep(for: .milliseconds(150))

        let first = try await measure(workspace) {
            try send(conversation)
        } ready: { composer(in: workspace)?.isEditable == true }
        try await Task.sleep(for: .milliseconds(100))
        guard let original = composer(in: workspace) else { throw Failure(text: "Missing visible composer") }
        original.insertText("未发送性能夹具", replacementRange: NSRange(location: 0, length: 0))
        let history = menu.item(withTitle: "AI 历史")?.submenu
        let notebookPath = try notebookURL(for: path)
        let second = try await measure(workspace, durable: { containsDraft(at: notebookPath) }) {
            try send(conversation)
        } ready: {
            guard let current = composer(in: workspace), current.isEditable else { return false }
            return history == nil || current !== original
        }
        let retainedDraft = original.string == "未发送性能夹具"
        let baseKeys = workspace.baseTabLayout.right.tabs
        let independent = baseKeys.filter { $0.hasPrefix("texeed://ai/") }.count
        var result: [String: Any] = ["firstConversation": first, "newAfterDraft": second,
                                     "independentTabs": independent, "retainedDraft": retainedDraft]
        if let history, let manage = history.item(withTitle: "管理 AI 会话历史") {
            let expected = [5, 3, 4, 6, 2].map { "已发送 \($0)" }
            try await wait { Array(history.items.prefix(5).map(\.title)) == expected }
            guard independent == 2, retainedDraft else { throw Failure(text: "New conversation lost the draft or pane") }
            result["recentItems"] = expected
            result["management"] = try await measure(workspace) {
                try send(manage)
            } ready: { labels(in: workspace).contains { $0.contains("77 条") } }
            guard let search = views(workspace).compactMap({ $0 as? NSTextField }).first(where: {
                $0.accessibilityLabel() == "搜索 AI 历史对话"
            }) else { throw Failure(text: "History search missing") }
            result["search"] = try await measure(workspace) {
                search.stringValue = "唯一答案 4"
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: search)
            } ready: { labels(in: workspace).contains { $0.contains("1 条") } }
        } else {
            result["recentItems"] = [] as [String]
            result["management"] = NSNull()
            result["search"] = NSNull()
        }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    private static func measure(_ workspace: WorkspaceView, durable: (() -> Bool)? = nil, action: () throws -> Void,
                                ready: () -> Bool) async throws -> [String: Any] {
        let initial = heap()
        let start = ContinuousClock.now
        try action()
        workspace.layoutSubtreeIfNeeded()
        let immediate = elapsed(start)
        try await wait(ready)
        workspace.layoutSubtreeIfNeeded()
        let interactive = elapsed(start)
        if let durable { try await wait(durable) }
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            workspace.layoutSubtreeIfNeeded()
        }
        let settled = elapsed(start)
        let delta = heap() - initial
        let visible = views(workspace).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return ["synchronousMs": immediate, "interactiveMs": interactive, "settledMs": settled,
                "netHeapBytes": delta, "views": visible.count, "controls": visible.filter { $0 is NSControl }.count]
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func notebookURL(for file: String) throws -> URL {
        guard let home = ProcessInfo.processInfo.environment["TEXEED_HOME"] else { throw Failure(text: "Missing isolated TeXeed home") }
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().path.uppercased()
        let key = SHA256.hash(data: Data(root.utf8)).map { String(format: "%02X", $0) }.joined()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("ai/projects/" + key + ".json")
    }

    private static func containsDraft(at path: URL) -> Bool {
        guard let data = try? Data(contentsOf: path),
              let book = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conversations = book["Conversations"] as? [[String: Any]] else { return false }
        return conversations.contains { $0["Draft"] as? String == "未发送性能夹具" }
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let value = (ContinuousClock.now - start).components
        return Double(value.seconds) * 1000 + Double(value.attoseconds) / 1e15
    }

    private static func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Failure(text: "Timed out waiting for the native view") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func send(_ item: NSMenuItem) throws {
        guard let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            throw Failure(text: "Could not dispatch " + item.title)
        }
    }

    private static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }

    private static func composer(in workspace: WorkspaceView) -> NSTextView? {
        views(workspace).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入" && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func labels(in workspace: WorkspaceView) -> [String] {
        views(workspace).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }
}
