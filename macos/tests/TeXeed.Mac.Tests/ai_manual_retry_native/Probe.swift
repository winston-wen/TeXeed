import AppKit

@main @MainActor struct AIRetryProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let arguments = CommandLine.arguments
        let result = URL(fileURLWithPath: arguments[2])
        let database = URL(fileURLWithPath: arguments[3])
        let recording = arguments.contains("--record-baseline")
        let file = URL(fileURLWithPath: arguments[1]).appendingPathComponent("main.tex")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 80, width: 876, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        if ProcessInfo.processInfo.environment["TEXEED_RETRY_VISIBLE"] != "1" { window.alphaValue = 0 }
        let view = AIWorkspaceView(frame: window.contentLayoutRect)
        view.applyTheme(dark: true)
        let controller = AIWorkspaceController(view: view, window: window)
        defer { withExtendedLifetime(controller) {} }
        var reads = 0
        controller.onProjectTool = { request in
            switch request.name {
            case .list: return .inventory(.init(mainFile: "main.tex", engine: "xelatex", warnings: [], knownFiles: ["main.tex"]))
            case .read:
                try check(request.path == file.path, "Model requested a source outside the fixture")
                reads += 1
                return .success(try String(contentsOf: file, encoding: .utf8))
            default: throw Failure(errorDescription: "Unexpected write or command in the read-only fixture")
            }
        }
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        controller.show(root: arguments[1], selecting: "manual")
        let composer = try textView("AI 对话输入", in: view)
        let reader = try textView("AI 回答阅读区", in: view)
        let scroll = try needed(reader.enclosingScrollView, "reading scroll")
        try await until("fixture opens") { controller.currentConversationID == "manual" && composer.isEditable }
        var measurements: [[String: Any]] = []
        let first = "合成提问 A：读取项目标记。"
        let second = "合成提问 B：服务拒绝。"
        for (index, prompt) in [first, second].enumerated() {
            write(prompt, composer, window)
            try needed(button("发送", view), "发送").performClick(nil)
            if index == 0 {
                try await until("old partial answer and completed native read") {
                    reads == 1 && reader.string.contains("旧轮只保存这一段青石残片")
                }
                try needed(button("停止", view), "停止").performClick(nil)
                try Data().write(to: result.appendingPathComponent("release-2"))
            }
            let endCaption = index == 0 ? "用户中止" : "程序中止"
            try await until("stop reason persists and retry appears") {
                let saved = turns(database)
                return saved.last?["EndReason"] as? String == (index == 0 ? "user" : "program")
                    && button("停止", view) == nil
            }
            let draft = "独立未发送草稿 \(index)"
            write(draft, composer, window)
            try await until("independent draft is persisted") { active(database)?["Draft"] as? String == draft }
            let old = try needed(turns(database).last, "unfinished round")
            let oldID = try needed(old["Id"] as? String, "old identity")
            try check(old["Prompt"] as? String == prompt && old["AnsweredAt"] is NSNull, "Unfinished turn shape or prompt")
            try Data(contentsOf: database).write(to: result.appendingPathComponent("before-\(index).json"))
            let origin = beforeScroll(scroll, to: 0)
            try check(abs(origin) < 0.6, "Reading did not reach the top")
            if !recording, let control = button("重试本轮", view) {
                try check(!reader.convert(control.bounds, from: control).intersects(scroll.documentVisibleRect),
                          "Retry was hit-testable at the top of a long conversation")
            }
            let tail = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
            try check(tail > 1_800, "Fixture does not contain a long conversation")
            _ = beforeScroll(scroll, to: tail)
            try await until("the stopped footer is visible") {
                recording || button("重试本轮", view).map {
                    reader.convert($0.bounds, from: $0).intersects(scroll.documentVisibleRect)
                } == true
            }
            view.layoutSubtreeIfNeeded()
            let controlsBefore = countControls(view)
            var geometry: [String: [Double]] = [:]
            var expectedFocus: NSResponder = reader
            var invoke: () -> Void
            if let retry = button("重试本轮", view), let footer = retry.superview?.superview {
                let cursor = retry.convert(NSPoint(x: retry.bounds.midX, y: retry.bounds.midY), to: nil)
                let footPoint = footer.superview!.convert(cursor, from: nil)
                try check(footer.hitTest(footPoint) === retry, "Retry glyph not backed by a hit-testable control")
                try check(footer.accessibilityLabel()?.hasSuffix(endCaption) == true, "Stopped footer caption")
                geometry["footer"] = rect(footer, in: view)
                geometry["button"] = rect(retry, in: view)
                for part in ["Row", "Stamp", "Rule"] {
                    if let item = descendants(footer).first(where: { $0.accessibilityIdentifier() == ("TeXeed.AI.StoppedReply" + part) }) {
                        geometry[part.lowercased()] = rect(item, in: view)
                    }
                }
                guard let box = geometry["footer"], let row = geometry["row"], let stamp = geometry["stamp"],
                      let rule = geometry["rule"], let button = geometry["button"] else {
                    throw Failure(errorDescription: "Missing ready footer geometry")
                }
                func near(_ a: Double, _ b: Double) -> Bool { abs(a-b) < 0.06 }
                try check(near(box[0],56) && near(box[2],802) && near(box[3],43.5) &&
                          near(row[3],26.5) && near(stamp[2],212.68) &&
                          near(button[0]-stamp[0]-stamp[2],12) && near(button[1]-row[1],4.8) &&
                          near(button[2],50.793) && near(button[3],16.9) &&
                          near(rule[1]-row[1]-row[3],16) && near(rule[3],1),
                          "Footer hierarchy does not match KUMA: \(geometry)")
                expectedFocus = footer
                let space = !recording && ProcessInfo.processInfo.environment["TEXEED_RETRY_SPACE"] == "1"
                let down = try needed(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49), "Space down")
                let up = try needed(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49), "Space up")
                if space {
                    try check(window.makeFirstResponder(retry), "Cannot focus retry")
                    retry.keyDown(with: down)
                    try check(!retry.isHighlighted && Self.button("停止", view) == nil, "Retry sent on key-down")
                    _ = window.makeFirstResponder(footer)
                    _ = window.makeFirstResponder(retry)
                    retry.keyUp(with: up)
                    try check(!retry.isHighlighted && Self.button("停止", view) == nil, "Blur did not cancel Space")
                    retry.keyDown(with: down)
                    retry.keyUp(with: up)
                    try check(window.firstResponder === retry && !retry.isHighlighted &&
                              Self.button("停止", view) == nil && !retry.isHiddenOrHasHiddenAncestor, "single Space")
                    let held = try needed(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        characters: " ", charactersIgnoringModifiers: " ", isARepeat: true, keyCode: 49), "Space repeat")
                    retry.keyDown(with: down)
                    retry.keyDown(with: held)
                    retry.keyUp(with: up)
                    try check(window.firstResponder === retry && !retry.isHighlighted &&
                        Self.button("停止", view) == nil && !retry.isHiddenOrHasHiddenAncestor,
                        "Space activated retry or folded the turn")
                }
                invoke = {
                    if index == 0 { retry.performClick(nil); return }
                    _ = window.makeFirstResponder(retry)
                    if let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                        retry.keyDown(with: enter)
                    }
                }
            } else {
                try check(recording, "Missing real retry button")
                let text = reader.attributedString()
                var found: (Any, Int)?
                text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, stop in
                    if let value = value as? String, value == "texeed-retry:" + oldID {
                        found = (value, range.location); stop.pointee = true
                    }
                }
                let target = try needed(found, "historical retry hyperlink")
                invoke = {
                    _ = window.makeFirstResponder(reader)
                    precondition(view.textView(reader, clickedOnLink: target.0, at: target.1))
                }
            }
            try await until("composer model preferences are ready") { button("发送", view)?.isEnabled == true }
            let sampleHeap = heap()
            let start = milliseconds()
            invoke()
            let immediate = milliseconds() - start
            try check(button("停止", view) != nil, "The retry control did not activate the workspace request")
            if !recording {
                try check(window.firstResponder === expectedFocus && button("重试本轮", view) == nil,
                          "Retry did not keep focus on the old footer while removing its command")
                try await until("new question is rendered in the native transcript") {
                    reader.string.components(separatedBy: prompt).count == 3
                }
            }
            let appeared = milliseconds() - start
            let request = index == 0 ? 3 : 6
            try await until("provider sees the newly submitted historical question") { exists(result, "request-\(request).json") }
            let accepted = milliseconds() - start
            let pending = try needed(turns(database).last, "pending round")
            let offset = scroll.contentView.bounds.minY
            if !recording {
                try check(pending["Id"] as? String != oldID && pending["SentAt"] as? String != old["SentAt"] as? String,
                          "Retry reused the stopped round or its timestamp")
                try check(reads == (index == 0 ? 1 : 2), "Host automatically repeated the previous tool call")
                try check(offset > tail - 0.6 && window.firstResponder === expectedFocus,
                          "New round did not enter view without moving keyboard focus")
            }
            try check(composer.string == draft, "Retry used or cleared the unsent draft")
            if !recording { try capture(view, to: result.appendingPathComponent("waiting-\(index).png")) }
            measurements.append(["round": index, "invokeMs": immediate, "appearMs": appeared,
                                 "requestMs": accepted, "heapDelta": heap() - sampleHeap,
                                 "controlsDelta": countControls(view) - controlsBefore, "offset": offset,
                                 "geometry": geometry])
            try Data().write(to: result.appendingPathComponent("release-\(request)"))
            let response = index == 0 ? "新轮 A 独立答复。" : "新轮 B 独立答复。"
            try await until("new reply leaves streaming") {
                button("停止", view) == nil && reader.string.contains(response)
            }
            if !recording {
                try check(window.firstResponder === expectedFocus, "Finishing retry moved focus off the old footer")
                try check(reader.string.contains("旧轮只保存这一段青石残片"), "The old partial answer was overwritten")
            }
        }
        try check(reads == 2, "Did not get exactly one tool request and one explicitly issued by the fake provider")
        let output = try JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: result.appendingPathComponent("metrics.json"))
        window.orderOut(nil)
        print("PASS manual retry after user stop and HTTP 400, native focus, request history, and independent drafts")
    }

    static func active(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file), let book = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let conversations = book["Conversations"] as? [[String: Any]] else { return nil }
        return conversations.first { $0["Id"] as? String == "manual" }
    }
    static func turns(_ file: URL) -> [[String: Any]] { active(file)?["Turns"] as? [[String: Any]] ?? [] }

    static func beforeScroll(_ scroll: NSScrollView, to value: CGFloat) -> CGFloat {
        let events = NotificationCenter.default
        events.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: value))
        scroll.reflectScrolledClipView(scroll.contentView)
        events.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        events.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        return scroll.contentView.bounds.minY
    }
    static func exists(_ dir: URL, _ name: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) }
    static func write(_ value: String, _ composer: NSTextView, _ window: NSWindow) {
        _ = window.makeFirstResponder(composer)
        composer.insertText(value, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
    }
    static func rect(_ node: NSView, in view: NSView) -> [Double] {
        let value = view.convert(node.bounds, from: node)
        return [value.minX, view.isFlipped ? value.minY : view.bounds.maxY - value.maxY, value.width, value.height]
    }
    static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    static func textView(_ name: String, in view: NSView) throws -> NSTextView {
        try needed(descendants(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == name }, name)
    }
    static func button(_ name: String, _ view: NSView) -> NSButton? {
        descendants(view).compactMap { $0 as? NSButton }.first {
            !$0.isHiddenOrHasHiddenAncestor && ($0.accessibilityLabel() == name || $0.title == name)
        }
    }
    static func countControls(_ view: NSView) -> Int {
        descendants(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }
    static func milliseconds() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func heap() -> Int {
        var memory = malloc_statistics_t()
        malloc_zone_statistics(nil, &memory)
        return Int(memory.size_in_use)
    }
    static func capture(_ view: NSView, to file: URL) throws {
        view.displayIfNeeded()
        let image = try needed(view.bitmapImageRepForCachingDisplay(in: view.bounds), "native capture")
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: file)
    }
    static func needed<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + description) }
        return value
    }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }
    static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: " + message)
    }
}
