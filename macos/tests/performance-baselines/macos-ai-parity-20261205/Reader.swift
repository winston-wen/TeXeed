import AppKit
import Darwin

@main @MainActor struct ReaderMeasurement {
    struct Sample: Codable {
        var openMilliseconds: Double
        var switchMilliseconds: Double
        var residentHeapChangeBytes: Int
        var visibleControls: Int
    }

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let notebook = try fixture()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        var samples: [Sample] = []
        for index in 0..<9 {
            let view = AIWorkspaceView(frame: window.contentView!.bounds)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            let before = liveHeap()
            let open = measure {
                view.show(notebook, selectedID: "root")
                settle(view)
            }
            let changed = measure {
                view.show(notebook, selectedID: "child")
                settle(view)
                view.show(notebook, selectedID: "root")
                settle(view)
            }
            if index >= 2 {
                samples.append(.init(openMilliseconds: open, switchMilliseconds: changed,
                                     residentHeapChangeBytes: liveHeap() - before, visibleControls: controls(in: view)))
            }
            window.contentView = NSView(frame: view.frame)
        }
        let result = try JSONEncoder().encode(samples)
        FileHandle.standardOutput.write(result)
    }

    private static func fixture() throws -> AINotebook {
        func turns(_ count: Int) -> [[String: Any]] {
            (1...count).map { index in
                let prose = Array(repeating: "选定文字的上下文与原生阅读换行。 Reference passage 0620, x = a+b.", count: index == 1 ? 35 : 9).joined(separator: "\n\n")
                let id = "turn-\(index)"
                return ["id": id, "question": "第 \(index) 轮的验证问题", "prompt": "第 \(index) 轮的验证问题",
                        "answer": prose, "incomplete": false, "sentTime": "01:00 发送", "answerTime": "01:00 答复",
                        "hasRevisions": false, "hasRevisionDraft": false, "references": [], "attachmentNames": [],
                        "segments": [["id": "s-\(index)", "text": prose, "revision": "baseline"]]]
            }
        }
        let root: [String: Any] = ["id": "root", "title": "主会话", "draft": "原有草稿", "permission": "fullAccess",
                                   "attachments": [], "references": [], "children": [], "turns": turns(40)]
        let child: [String: Any] = ["id": "child", "title": "追问会话", "draft": "", "permission": "fullAccess",
                                    "attachments": [], "references": [], "children": [], "turns": turns(3)]
        let data = try JSONSerialization.data(withJSONObject: ["activeConversationId": "root", "conversations": [root, child]])
        return try JSONDecoder().decode(AINotebook.self, from: data)
    }

    private static func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        for item in view.subviews { settleText(item) }
        for _ in 0..<4 { CFRunLoopRunInMode(.defaultMode, 0, true) }
    }

    private static func settleText(_ view: NSView) {
        if let text = view as? NSTextView, let container = text.textContainer { text.layoutManager?.ensureLayout(for: container) }
        for child in view.subviews { settleText(child) }
    }

    private static func controls(in view: NSView) -> Int {
        guard !view.isHidden, !view.visibleRect.isEmpty else { return 0 }
        return (view is NSControl ? 1 : 0) + view.subviews.reduce(0) { $0 + controls(in: $1) }
    }

    private static func measure(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func liveHeap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
