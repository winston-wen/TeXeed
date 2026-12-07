import AppKit
import Darwin

@main @MainActor private enum GradeMarkProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    struct Fixture: Decodable {
        let question: String
        let answer: String
        let field: String
        let value: String
        let result: String
        let comment: String

        func notebook(grade: String? = nil, comment: String? = nil, locked: Bool = false) throws -> AINotebook {
            let token = "{{text:\(field)}}"
            var input: [String: Any] = ["type": "text", "id": field, "token": token,
                                        "start": (answer as NSString).range(of: token).location,
                                        "value": value, "locked": locked, "attachments": [String]()]
            input["grade"] = grade
            input["feedback"] = comment
            let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": locked, "canSubmit": true,
                                       "blocks": [["segmentId": "exercise-answer", "fields": [input]]]]
            let segment = ["id": "exercise-answer", "kind": "final", "revision": "unchanged-fixture", "text": answer]
            let turn: [String: Any] = ["id": "exercise", "question": question, "answer": answer, "incomplete": false,
                                       "sentTime": "", "answerTime": "", "segments": [segment], "form": form, "references": [],
                                       "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
            let conversation: [String: Any] = ["id": "root", "title": "判题对照", "draft": "保留草稿", "turns": [turn],
                                               "permission": "readOnly", "references": [], "attachments": [], "children": []]
            let root: [String: Any] = ["activeConversationId": "root", "conversations": [conversation]]
            return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: root))
        }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: source))
        let historical = CommandLine.arguments.contains("--historical")
        let frame = NSRect(x: -30_000, y: -30_000, width: 770, height: 620)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = pane
        let initial = try fixture.notebook()
        let assessed = try fixture.notebook(grade: fixture.result, comment: fixture.comment)
        try await show(initial, in: pane)
        let host = try require(views(pane).compactMap { $0 as? AIPracticeControl }.first, "Missing inline exercise control")
        let field = try require(views(host).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == fixture.field },
                                "Missing exact fixture answer input")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing native answer reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                   "Missing native composer")
        let beforeHeight = host.bounds.height
        let beforeHelp = field.accessibilityHelp()

        func visibleFeedback() -> NSTextField? {
            views(host).compactMap { $0 as? NSTextField }.first { $0 !== field && !$0.isHiddenOrHasHiddenAncestor }
        }
        func checkGrade(_ symbol: String, _ detail: String) throws -> NSTextField {
            let mark = try require(visibleFeedback(), "Missing visible native grade")
            try expect(mark.stringValue == symbol && mark.toolTip == detail && mark.accessibilityLabel() == detail &&
                       field.accessibilityHelp() == detail, "The glyph, tooltip or accessible help differs: \(mark.stringValue)")
            return mark
        }
        func sharedState() throws {
            try expect(field.stringValue == fixture.value && composer.string == "保留草稿" && reader.string.contains(fixture.question),
                       "The fixture content or main draft changed during assessment rendering")
            try expect(views(pane).contains { $0 === host }, "Grade presentation replaced the native form")
        }
        try expect(visibleFeedback() == nil, "Unassessed field has a visible feedback control")
        let beforeHeap = heap()
        let started = ProcessInfo.processInfo.systemUptime
        pane.show(assessed)
        pane.layoutSubtreeIfNeeded()
        let dispatchMS = (ProcessInfo.processInfo.systemUptime - started) * 1000
        try await settle(pane)
        let settledMS = (ProcessInfo.processInfo.systemUptime - started) * 1000
        let heapChange = heap() - beforeHeap
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try sharedState()
        let afterHeight = host.bounds.height
        let errorDetail = "AI 判定：错误\n" + fixture.comment
        let mark = try require(visibleFeedback(), "Fixture assessment did not appear")
        let markFrame = mark.convert(mark.bounds, to: host)
        let fieldFrame = field.convert(field.bounds, to: host)
        var report: [String: Any] = ["visualText": mark.stringValue, "toolTip": mark.toolTip ?? "",
                                     "fieldHelp": field.accessibilityHelp() ?? "", "markHelp": mark.accessibilityLabel() ?? "",
                                     "rowHeightBefore": beforeHeight, "rowHeightAfter": afterHeight,
                                     "markFrame": rect(markFrame), "fieldFrame": rect(fieldFrame), "dispatchMS": dispatchMS,
                                     "settledMS": settledMS, "liveBytesChanged": heapChange, "visibleControls": controls]
        if !historical {
            _ = try checkGrade("✕", errorDetail)
            try expect(abs(afterHeight - beforeHeight) < 0.5 && abs(markFrame.midY - fieldFrame.midY) < 0.5 &&
                       abs(markFrame.minX - fieldFrame.maxX - 5) < 0.5 && abs(host.bounds.maxX - markFrame.maxX - 2) < 0.5,
                       "Grade is not centered in its side column: input \(fieldFrame), mark \(markFrame), host \(host.bounds), height \(beforeHeight) → \(afterHeight)")
            try await show(fixture.notebook(grade: "correct"), in: pane)
            _ = try checkGrade("✓", "AI 判定：正确")
            let longComment = String(repeating: "请查看题目中的计算过程。", count: 20)
            try await show(fixture.notebook(grade: "uncertain", comment: longComment), in: pane)
            _ = try checkGrade("?", "AI 判定：待核实\n" + longComment)
            try expect(abs(host.bounds.height - beforeHeight) < 0.5, "A long comment reflowed the exercise line")
            pane.applyTheme(dark: false)
            try await show(fixture.notebook(grade: "incorrect", comment: fixture.comment, locked: true), in: pane)
            let lockedMark = try checkGrade("✕", errorDetail)
            let lightGradeInk = NSColor(srgbRed: 139.0 / 255, green: 100.0 / 255, blue: 40.0 / 255, alpha: 1)
            try expect(field.isEnabled && !field.isEditable && lockedMark.textColor == lightGradeInk,
                       "Locked grade or light theme is missing")
            try await show(fixture.notebook(comment: "旧提示"), in: pane)
            try expect(visibleFeedback() == nil && field.accessibilityHelp() == beforeHelp && host.bounds.height == beforeHeight,
                       "Clearing the grade left a visible mark or stale field help")
            try sharedState()
            try verifyAdditionalFields(in: pane, longComment: longComment)
            report["correctAndUncertainVerified"] = true
            report["longCommentKeptHeight"] = true
            report["clearedGradeRestoredHelp"] = true
            report["lockedGradeVisible"] = true
            report["multilineAndChoiceVerified"] = true
        }
        try expect(!window.isVisible && !NSApp.isActive && NSApp.activationPolicy() == .prohibited,
                   "The AppKit probe exposed a desktop window")
        return report
    }

    private static func verifyAdditionalFields(in pane: AIWorkspaceView, longComment: String) throws {
        func field(_ type: String, _ value: String, grade: String? = nil) throws -> AIPracticeField {
            var json: [String: Any] = ["type": type, "id": type, "token": "", "label": "可选择答案", "option": "choice",
                                       "value": value, "locked": false, "attachments": [String]()]
            json["grade"] = grade
            json["feedback"] = grade.map { _ in longComment }
            return try JSONDecoder().decode(AIPracticeField.self, from: JSONSerialization.data(withJSONObject: json))
        }
        for type in ["textarea", "radio", "checkbox"] {
            let value = type == "textarea" ? "第一行\n第二行\n第三行" : type == "radio" ? "choice" : "true"
            let row = try AIPracticeControl(field: field(type, value))
            let width: CGFloat = type == "textarea" ? 140 : 210
            let startingHeight = row.preferredHeight(forWidth: width)
            row.frame.size = NSSize(width: width, height: startingHeight)
            pane.addSubview(row)
            defer { row.removeFromSuperview() }
            try row.apply(field(type, value, grade: "correct"), enabled: true)
            row.layoutSubtreeIfNeeded()
            let mark = try require(views(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == "✓" }, "Missing \(type) mark")
            let control = try require(views(row).first { $0 is AIPracticeMultiline || $0 is NSButton }, "Missing \(type) field")
            let markFrame = mark.convert(mark.bounds, to: row)
            let controlFrame = control.convert(control.bounds, to: row)
            let expectedGap: CGFloat = type == "textarea" ? 5 : 15
            try expect(abs(startingHeight - row.preferredHeight(forWidth: width)) < 0.5 &&
                       abs(markFrame.minX - controlFrame.maxX - expectedGap) < 0.5 && abs(markFrame.midY - controlFrame.midY) < 0.5,
                       "The \(type) grade changed height or moved away from its field: \(controlFrame), \(markFrame)")
        }
    }

    static func show(_ notebook: AINotebook, in pane: AIWorkspaceView) async throws {
        pane.show(notebook)
        try await settle(pane)
    }

    static func settle(_ pane: AIWorkspaceView) async throws {
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    static func rect(_ bounds: NSRect) -> [CGFloat] { [bounds.minX, bounds.minY, bounds.width, bounds.height] }
    static func require<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(errorDescription: description) }
        return value
    }
    static func expect(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure(errorDescription: description) }
    }
    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
