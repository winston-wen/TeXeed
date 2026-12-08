import AppKit

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    private static let nextDraft = "下一条未发送草稿"

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        NSApp.run()
    }

    private static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1], scenario = CommandLine.arguments[2], prompt = CommandLine.arguments[3]
        let reopen = CommandLine.arguments.contains("--reopen")
        let baseline = CommandLine.arguments.contains("--baseline")
        let window = TeXeedWindow(contentRect: NSRect(x: -4500, y: 50, width: 970, height: 710),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: root, selecting: "root")

        let reader = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 回答阅读区" }, "Reader missing")
        let composer = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "Composer missing")
        try await until("the original appears") { reader.string.contains("这句话只说明约定的范围。") }
        if reopen {
            try check(composer.string == nextDraft, "The next draft disappeared after reopening")
            try check(reader.string.contains("已写回第 1 轮的公式"), "The receipt disappeared after reopening")
            let linkedRows = sentLinks(reader)
            if scenario == "mixed" {
                try check(linkedRows.count == 4 && reader.string.contains("原文已更新"), "The reopened receipt lost references, attachments or the update marker")
            } else if scenario == "files" {
                try check(linkedRows.count == 2, "The reopened receipt lost its two attachment links")
            }
            if scenario == "mixed" || scenario == "files" {
                let attachment = (reader.string as NSString).range(of: "local-upload.txt")
                let storage = try require(reader.textStorage, "Reader storage missing")
                try check(attachment.location != NSNotFound, "Cannot locate the sent upload")
                let key = try require(storage.attribute(.link, at: attachment.location, effectiveRange: nil), "Sent upload is not a link")
                try check(view.textView(reader, clickedOnLink: key, at: attachment.location), "Could not click the attachment link")
                let heading = "原文 · \(scenario == "mixed" ? 3 : 1)"
                try await until("the attachment preview mounts in the receipt") {
                    views(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == heading }
                }
                let close = try require(views(view).compactMap { $0 as? NSButton }.first { $0.toolTip == "关闭原文预览" }, "Missing attachment preview close")
                close.performClick(nil)
                try await until("the attachment preview closes") { close.superview == nil || close.window == nil }
            }
            return ["reopenDraftPreserved": true, "reopenedLinks": linkedRows.count]
        }

        func sendButton() -> NSButton? {
            views(view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && ($0.title == "发送" || $0.accessibilityLabel() == "发送" || $0.toolTip == "发送")
            }
        }
        _ = window.makeFirstResponder(composer)
        composer.insertText(prompt, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try await until("the send button is ready") { sendButton()?.isEnabled == true }
        let startHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try require(sendButton(), "Send button missing").performClick(nil)
        let signal = URL(fileURLWithPath: root).appendingPathComponent("model-entered")
        try await until("the new receipt is visible while the model is still waiting") {
            FileManager.default.fileExists(atPath: signal.path) && (baseline || reader.string.contains(prompt) && composer.string.isEmpty)
        }
        let waiting = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let waitingHeap = heap() - startHeap
        let waitingControls = visibleControls(view)
        let attached = scenario == "mixed" || scenario == "files"
        let attachmentsVisible = reader.string.contains("local-upload.txt") && reader.string.contains("local-reference.txt")
        try check(baseline || !attached || attachmentsVisible,
                  "Both attachment names are required in the pending receipt")
        try check(scenario != "mixed" || reader.string.contains("只解释这句话，不要修改。"), "The discussion annotation disappeared")
        _ = window.makeFirstResponder(composer)
        composer.insertText(nextDraft, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        FileManager.default.createFile(atPath: URL(fileURLWithPath: root).appendingPathComponent("model-release").path, contents: Data())
        if scenario == "approval" {
            func dialog() -> NSWindow? { window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval" } }
            try await until("approval is attached to the project window") { dialog() != nil }
            let approval = try require(dialog(), "Approval window missing")
            try check(approval.parent === window && approval.defaultButtonCell == nil, "Wrong owner or default approval")
            let content = try require(approval.contentView, "Approval contents missing")
            let allow = try require(views(content).compactMap { $0 as? NSButton }.first { $0.title == "同意修改" }, "Approval button missing")
            allow.performClick(nil)
            try await until("approval closes") { dialog() == nil }
        }
        if !baseline || scenario == "mixed" {
            try await until("the explanation appears in the receipt") { reader.string.contains("限定了约定的适用范围。") }
        }
        try await until("the send button returns") { sendButton()?.isEnabled == true }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        try await Task.sleep(for: .milliseconds(520))
        try check(composer.string == nextDraft, "The next draft disappeared")
        return ["waitingMs": waiting, "elapsedMs": elapsed, "visibleControls": visibleControls(view),
                "waitingControls": waitingControls, "waitingNetHeap": waitingHeap, "settledNetHeap": heap() - startHeap,
                "sentLinks": sentLinks(reader).count, "draftPreserved": true, "attachmentsVisible": attachmentsVisible]
    }

    private static func sentLinks(_ reader: NSTextView) -> Set<String> {
        guard let storage = reader.textStorage else { return [] }
        var links = Set<String>()
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let key = value as? String, key.hasPrefix("texeed-reference:") { links.insert(key) }
        }
        return links
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func visibleControls(_ view: NSView) -> Int {
        views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func until(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Failure("Timeout: \(message)")
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
}
