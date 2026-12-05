import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func awaitValue<T>(_ label: String, _ value: () async throws -> T?) async throws -> T {
        for _ in 0..<200 {
            if let found = try await value() { return found }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("Timed out waiting for \(label)")
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    static func run() async throws {
        let baseline = CommandLine.arguments.contains("--baseline")
        let baselineGlyph = CommandLine.arguments.contains("--baseline-glyph")
        let testActions = CommandLine.arguments.contains("--actions")
        let draft = testActions ? "等待中的本地草稿" : "原会话未发送草稿"
        let waitingText = "等待答题的普通回答正文"
        let window = ProbeWindow(contentRect: NSRect(x: -2400, y: 60, width: 970, height: 900),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        let host = try require(window.contentView, "Missing content view")
        let pane = AIWorkspaceView(frame: host.bounds)
        host.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: CommandLine.arguments[1], selecting: "context-fixture")

        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let viewport = try require(reader.enclosingScrollView?.contentView, "Missing reader viewport")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        _ = try await awaitValue("waiting turn and saved composer draft") {
            reader.string.contains("等待答题夹具") && composer.string == draft ? true : nil
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let source = reader.string as NSString
        let tag = source.range(of: "(6)")
        let unrelated = source.range(of: "前述")
        let completed = source.range(of: waitingText)
        let waiting = source.range(of: waitingText, options: .backwards)
        try check([tag, unrelated, completed, waiting].allSatisfy { $0.location != NSNotFound } && completed != waiting,
                  "Missing exact answer fixture")
        let storage = try require(reader.textStorage, "Missing storage")
        var display = NSRange(location: NSNotFound, length: 0)
        storage.enumerateAttribute(.texeedFormulaSource, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if (value as? String)?.contains("E=mc^2") == true { display = range }
        }
        try check(display.location != NSNotFound, "Missing display equation")

        @MainActor struct Tracked {
            let menu: NSMenu
            let titles: [String]
            let enabled: [Bool]
            let start: UInt64
        }
        var tracked: [Tracked] = []
        let observed = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                let items = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }
                tracked.append(.init(menu: menu, titles: items.map(\.title), enabled: items.map(\.isEnabled),
                                     start: DispatchTime.now().uptimeNanoseconds))
                let timer = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observed) }

        func point(_ range: NSRange) -> NSPoint {
            let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        }
        let bodyMenu = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落"]
        let revisionMenu = ["整理这一段", "请 AI 改这一轮", "编辑历史"]
        let optionMenu = ["上传文件", "引用文件", "引用文件夹", "添加圈点说明", "全选圈点", "清理已完成圈点", "刷新模型", "AI 设置"]
        func visibleViews() -> [NSView] {
            views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        }
        func viewKinds() -> [String: Int] {
            Dictionary(grouping: visibleViews(), by: { String(describing: type(of: $0)) }).mapValues(\.count)
        }
        var results: [String: Any] = ["initialViews": viewKinds()]
        func click(_ name: String, _ location: NSPoint, secondary: Bool = true) throws -> Tracked {
            let original = tracked.count
            let y = viewport.bounds.minY
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let eventTypes: [NSEvent.EventType] = secondary ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
            for kind in eventTypes {
                let event = try require(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1), "Missing \(name) pointer event")
                NSApp.sendEvent(event)
            }
            try check(tracked.count == original + 1, "Missing or duplicate native menu for \(name): \(tracked.dropFirst(original).map(\.titles))")
            let hit = tracked[original]
            results[name] = ["titles": hit.titles, "enabled": hit.enabled,
                             "location": [reader.selectedRange().location, reader.selectedRange().length],
                             "openMs": Double(hit.start - start) / 1e6, "netHeapBytes": heap() - before,
                             "visibleViews": visibleViews().count, "viewportY": [y, viewport.bounds.minY]]
            try check(abs(y - viewport.bounds.minY) < 0.5, "Opening \(name) moved the reading viewport")
            return hit
        }

        reader.scrollRangeToVisible(display)
        let math = point(display)
        let number = point(tag)
        try check(number.x > math.x + 40, "Tag is not separate from the display formula: \(number), \(math)")
        for (name, hit, selected) in [("number", baselineGlyph ? math : number, false),
            ("gapWithUnrelatedSelection", NSPoint(x: (number.x + math.x) / 2, y: number.y), true),
            ("formula", math, false), ("numberWarm", number, true)] {
            reader.setSelectedRange(selected ? unrelated : NSRange(location: 0, length: 0))
            let menu = try click(name, hit)
            try check(menu.titles == bodyMenu + revisionMenu, "Wrong completed answer menu for \(name): \(menu.titles)")
            if name == "gapWithUnrelatedSelection" {
                try check(reader.selectedRange().length == 0 &&
                          Array(menu.enabled.prefix(5)) == [true, false, false, false, true],
                          "The whitespace before the tag claimed a formula selection")
            } else if name == "formula" || !baseline || name == "number" && baselineGlyph {
                try check(reader.selectedRange() == display && menu.enabled.allSatisfy { $0 } &&
                          reader.formattedSelectionForClipboard()?.contains("E=mc^2") == true, "Display formula was not selected for \(name)")
            }
        }
        reader.scrollRangeToVisible(completed)
        reader.setSelectedRange(completed)
        let sameText = try click("completedPlain", point(completed))
        try check(sameText.titles == bodyMenu + revisionMenu, "Completed prose should have revision commands")
        reader.scrollRangeToVisible(waiting)
        reader.setSelectedRange(waiting)
        let exercise = try click("waiting", point(waiting))
        try check(exercise.titles == bodyMenu + (baseline ? revisionMenu : []), "Wrong waiting menu: \(exercise.titles)")
        try check(exercise.enabled.allSatisfy { $0 }, "A selected waiting-answer command was disabled")

        let plus = try require(views(pane).compactMap { $0 as? NSButton }.first { $0.menu?.items.first?.title == optionMenu[0] },
                               "Missing composer plus")
        let options = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
        let right = try click("plusSecondary", options)
        let left = try click("plusPrimary", options, secondary: false)
        try check(right.titles == optionMenu && left.titles == optionMenu &&
                  right.enabled.allSatisfy { $0 } && left.enabled.allSatisfy { $0 }, "The plus menus disagree")
        if !baseline {
            try check(right.menu === left.menu && plus.toolTip == "添加圈点与对话操作", "Incorrect composer menu ownership")
            try check(right.menu.items[0].toolTip == "保存文本、图片或 PDF 的内容快照。" &&
                      right.menu.items[1].toolTip == "引用文件路径，按需读取当前内容。" &&
                      right.menu.items[2].toolTip == "引用文件夹路径，按需查看目录和读取当前文件。", "Missing attachment tooltips")
        }
        try check(composer.string == draft, "Opening context menus changed the draft")
        results["finalViews"] = viewKinds()
        if testActions {
            let quote = "等待答题"
            func currentNotebook() async throws -> AINotebook {
                var request = BridgeRequest("aiNotebook")
                request.root = CommandLine.arguments[1]
                return try await Bridge.required(request)
            }
            func parent() async throws -> AIConversation? {
                try await currentNotebook().conversations.first { $0.id == "context-fixture" }
            }
            func invoke(_ command: String) throws {
                let range = (reader.string as NSString).range(of: quote, options: .backwards)
                try check(range.location != NSNotFound, "Missing current waiting paragraph")
                reader.scrollRangeToVisible(range)
                reader.setSelectedRange(range)
                let current = try click(command, point(range))
                let item = try require(current.menu.item(withTitle: command), "Missing \(command) action")
                try check(item.isEnabled, "\(command) disabled in waiting turn")
                current.menu.performActionForItem(at: current.menu.index(of: item))
            }
            try invoke("批注到当前会话")
            let popup = try await awaitValue("annotation editor") {
                NSApp.windows.compactMap(\.contentView).first { view in
                    views(view).contains { $0.accessibilityLabel() == "批注文本" }
                }
            }
            let comment = try require(views(popup).compactMap { $0 as? NSTextView }
                .first { $0.accessibilityLabel() == "批注文本" }, "Missing annotation text")
            comment.insertText("等待时的批注", replacementRange: comment.selectedRange())
            try require(views(popup).compactMap { $0 as? NSButton }.first { $0.title == "✓ 完成" },
                        "Missing annotation confirmation").performClick(nil)
            _ = try await awaitValue("saved annotation") {
                try await parent()?.references.first { $0.text == "等待时的批注" && $0.answerAnchor?.quote == quote }
            }

            try invoke("添加标签")
            let sheet = try await awaitValue("bookmark sheet") { window.attachedSheet?.contentView }
            let label = try require(views(sheet).compactMap { $0 as? NSTextField }
                .first { $0.accessibilityLabel() == "标签名称" }, "Missing bookmark text")
            label.stringValue = "等待时的标签"
            try require(views(sheet).compactMap { $0 as? NSButton }.first { $0.title == "添加" },
                        "Missing bookmark confirmation").performClick(nil)
            _ = try await awaitValue("saved bookmark") {
                try await parent()?.bookmarks?.first { $0.label == "等待时的标签" && $0.anchor?.quote == quote }
            }

            try invoke("开辟新会话")
            let child = try await awaitValue("saved follow-up") {
                try await currentNotebook().conversations.first { $0.parentConversationId == "context-fixture" }
            }
            let original = try require(try await parent(), "Missing parent")
            try check(child.branchAnchor?.quote == quote && child.turns.isEmpty && original.draft == draft &&
                      original.turns.last?.endReason == "input" &&
                      original.turns.last?.form?.blocks.first { $0.segmentId == "waiting-form" }?
                        .fields.first { $0.id == "clarification" }?.value == "未确认答案",
                      "Follow-up changed the waiting parent, form draft, or source anchor")
            let origin = try await awaitValue("follow-up source link") {
                let range = (reader.string as NSString).range(of: "追问出处")
                return range.location == NSNotFound ? nil : range
            }
            try check(pane.textView(reader, clickedOnLink: "texeed-origin", at: origin.location), "Source link did not route")
            _ = try await awaitValue("returned to waiting text") {
                let range = reader.selectedRange()
                let content = reader.string as NSString
                return composer.string == draft && NSMaxRange(range) <= content.length &&
                    content.substring(with: range) == quote ? range : nil
            }
            results["savedActions"] = ["批注到当前会话", "添加标签", "开辟新会话", "回源"]
        }
        let response = try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
        print(String(decoding: response, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
