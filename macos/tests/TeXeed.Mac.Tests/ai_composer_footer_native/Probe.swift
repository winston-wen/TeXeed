import AppKit
import Darwin

@MainActor private final class FooterTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class FooterFocusWindow: TeXeedWindow {
    var simulatedKey = false
    override var isKeyWindow: Bool { simulatedKey }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum FooterProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                if CommandLine.arguments.contains("--viewport-layout") {
                    try await runViewportLayout()
                } else if CommandLine.arguments.contains("--keyboard-order") {
                    try runKeyboardOrder()
                } else {
                    try await run()
                }
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func runKeyboardOrder() throws {
        let priorForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = FooterFocusWindow(contentRect: CGRect(x: -2700, y: 40, width: 970, height: 650),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        window.orderBack(nil)
        window.simulatedKey = true
        defer { window.orderOut(nil) }

        let draft = "先不发送"
        let turns: [[String: Any]] = (1...2).map { index in
            ["id": "turn-\(index)", "question": "定位第 \(index) 轮", "answer": "回环词", "incomplete": false,
             "sentTime": "2026-12-09 00:00 发送", "answerTime": "2026-12-09 00:00 答复",
             "segments": [["id":"answer", "kind":"final", "revision":"original", "text":"回环词"]],
             "hasRevisions": false, "hasRevisionDraft": false, "references": [], "attachmentNames": []]
        }
        let conversation: [String: Any] = ["id":"root", "title":"键盘焦点", "draft":draft, "permission":"fullAccess",
                                           "selectedModelId":"fixture", "selectedReasoningEffort":"", "turns":turns,
                                           "references":[], "attachments":[], "children":[]]
        let fixture = try JSONSerialization.data(withJSONObject: ["activeConversationId":"root", "conversations":[conversation]])
        let profile = AIProfile(id: "fixture", name: "GPT", baseUrl: "", model: "fixture", reasoningEffort: "", kind: "responses")
        let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
            [{"id":"fixture","name":"Offline Fixture","reasoningEfforts":[],"effortChoices":[{"value":"","name":"服务端默认"}]}]
            """.utf8))
        pane.showComposerConnection("GPT")
        pane.showComposerCatalog(.init(profile: profile, models: models))
        pane.show(try JSONDecoder().decode(AINotebook.self, from: fixture))
        pane.layoutSubtreeIfNeeded()
        let composer = try require(descendants(pane).compactMap { $0 as? AIComposer }.first, "Missing main editor")
        let reader = try require(descendants(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing transcript")
        let labels = ["添加圈点与对话操作", "会话权限", "引用 · 0", "附件 · 0", "AI 对话模型", "AI 推理强度", "发送", "会话关系", "书签与跳转"]
        let anchors = try labels.map { label in
            try require(descendants(pane).compactMap { $0 as? NSButton }.first { ($0.accessibilityLabel() ?? $0.title) == label }, label)
        }
        try check(anchors.allSatisfy { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }, "A footer stop did not load")

        func focusName() -> String {
            var target = window.firstResponder as? NSView
            if let fieldEditor = target as? NSTextView, fieldEditor.isFieldEditor { target = fieldEditor.delegate as? NSView }
            return target?.accessibilityLabel() ?? (target as? NSButton)?.title ?? target?.accessibilityIdentifier() ??
                window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        }
        func press(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], ignoring: String? = nil) throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: ignoring ?? text, isARepeat: false, keyCode: code), "Missing key event")
            }
            window.sendEvent(try event(.keyDown))
            if code == 49 { window.sendEvent(try event(.keyUp)) }
        }
        func tab(_ reverse: Bool) throws {
            try press(48, reverse ? "\u{19}" : "\t", reverse ? .shift : [], ignoring: "\t")
        }

        var states: [String: Any] = [:]
        let verify = CommandLine.arguments.contains("--verify-order")
        let started = ProcessInfo.processInfo.systemUptime
        let heapStart = heap()
        for width in [970, 520] {
            window.setContentSize(NSSize(width: CGFloat(width), height: 650))
            pane.layoutSubtreeIfNeeded()
            window.recalculateKeyViewLoop()
            var focus: [String: [String]] = [:]
            for anchor in anchors {
                try check(window.makeFirstResponder(anchor), "Cannot focus \(anchor.title)")
                try tab(false)
                let next = focusName()
                try check(window.makeFirstResponder(anchor), "Cannot refocus \(anchor.title)")
                try tab(true)
                focus[anchor.accessibilityLabel() ?? anchor.title] = [next, focusName()]
            }
            if verify {
                let order = ["AI 对话输入"] + labels
                for (index, label) in labels.enumerated() {
                    let pair = try require(focus[label], "Missing \(label) focus readings")
                    try check(pair[1] == order[index], "Shift+Tab from \(label) went to \(pair[1])")
                    if index + 1 < labels.count {
                        try check(pair[0] == labels[index + 1], "Tab from \(label) went to \(pair[0])")
                    }
                }
            }
            var editorKeys: [[String: Any]] = []
            for reverse in [false, true] {
                composer.string = draft
                composer.setSelectedRange(NSRange(location: 1, length: 0))
                try check(window.makeFirstResponder(composer), "Cannot focus main editor")
                try tab(reverse)
                editorKeys.append(["shift": reverse, "focus": focusName(), "draft": composer.string, "caret": composer.selectedRange().location])
                if verify {
                    try check(composer.string == "先\t不发送" && composer.selectedRange().location == 2 &&
                              window.firstResponder === composer, "A Tab key did not insert one tab in the composer")
                }
            }
            composer.string = draft
            states[String(width)] = ["footer": focus, "editorKeys": editorKeys,
                                     "readerOffset": reader.enclosingScrollView?.documentVisibleRect.minY ?? 0]
        }
        pane.showSearch()
        let bar = try require(descendants(pane).compactMap { $0 as? AIMessageSearchBar }.first, "Missing message search")
        let field = try require(descendants(bar).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "查找当前 AI 对话" }, "Missing query")
        let editor = try require(field.currentEditor() as? NSTextView, "Missing field editor")
        editor.insertText("回环词", replacementRange: NSRange(location: 0, length: 0))
        let counter = try require(descendants(bar).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "查找结果" }, "Missing count")
        try press(36, "\r")
        let queryEnter = counter.stringValue
        let arrows = try ["上一个匹配", "下一个匹配"].map { label in
            try require(descendants(bar).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }, label)
        }
        var findFocus: [String: [String]] = [:]
        window.recalculateKeyViewLoop()
        for source in [field as NSView] + arrows {
            try check(window.makeFirstResponder(source), "Cannot focus search control")
            try tab(false)
            let next = focusName()
            try check(window.makeFirstResponder(source), "Cannot refocus search control")
            try tab(true)
            findFocus[source.accessibilityLabel() ?? ""] = [next, focusName()]
        }
        var findKeys: [String] = []
        for (key, text) in [(UInt16(36), "\r"), (49, " ")] {
            try check(window.makeFirstResponder(arrows[0]), "Cannot focus previous match")
            try press(key, text)
            findKeys.append(counter.stringValue)
        }
        try press(53, "\u{1b}")
        if verify {
            try check(findFocus["查找当前 AI 对话"] == ["AI 回答阅读区", "上一个匹配"] &&
                      findFocus["上一个匹配"] == ["查找当前 AI 对话", "下一个匹配"] &&
                      findFocus["下一个匹配"]?.first == "上一个匹配", "The search Tab order diverged: \(findFocus)")
            try check(queryEnter == "1/2" && findKeys == ["2/2", "1/2"] &&
                      bar.isHidden && window.firstResponder === composer, "Search command sequence diverged: \(queryEnter), \(findKeys), \(focusName())")
        }
        states["search"] = ["focus": findFocus, "queryEnter": queryEnter, "previousEnterAndSpace": findKeys,
                            "escape": focusName(), "hidden": bar.isHidden]
        states["metrics"] = ["dispatchMs": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                             "netLiveBytes": heap() - heapStart,
                             "visibleControls": descendants(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count]
        try check(priorForeground == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The probe changed the foreground app")
        let json = try JSONSerialization.data(withJSONObject: states, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    }

    static func runViewportLayout() async throws {
        let window = FooterTestWindow(contentRect: CGRect(x: -3000, y: 50, width: 850, height: 700),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = window.contentView!
        let view = AIWorkspaceView(frame: host.bounds)
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        let width = view.widthAnchor.constraint(equalToConstant: 780)
        NSLayoutConstraint.activate([width, view.heightAnchor.constraint(equalToConstant: 700),
                                     view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                     view.topAnchor.constraint(equalTo: host.topAnchor)])
        window.alphaValue = 0
        window.orderBack(nil)
        let reading = try require(descendants(view).compactMap { $0 as? NSScrollView }.first {
            $0.accessibilityIdentifier() == "TeXeed.AI.ReadingHistoryScroll"
        }, "Missing reading viewport")
        let composer = try require(descendants(view).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "Missing composer")
        let reader = try require(reading.documentView as? NSTextView, "Missing rendered transcript")
        let capture = CommandLine.arguments.contains("--capture")
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let profile = AIProfile(id: "fixture", name: "回环测试连接", baseUrl: "", model: "fixture",
                                reasoningEffort: "low", kind: "responses")
        let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"fixture","name":"测试模型","reasoningEfforts":["low"],"effortChoices":[{"value":"low","name":"低"}],"contextWindow":8192}]
          """.utf8))
        let segments: [[String: String]] = (1...32).map { index in
            ["id": "segment-\(index)", "kind": "text", "revision": "original",
             "text": "这是用于核对阅读位置的第 \(index) 段。"]
        }
        let turn: [String: Any] = ["id": "one", "question": "检查视口",
                                   "answer": segments.compactMap { $0["text"] }.joined(separator: "\n\n"),
                                   "segments": segments, "incomplete": false, "sentTime": "2026-12-08 18:00 发送",
                                   "answerTime": "2026-12-08 18:01 答复", "hasRevisions": false,
                                   "hasRevisionDraft": false, "references": [], "attachmentNames": []]

        func display(_ draft: String, connected: Bool) throws {
            var row: [String: Any] = ["id": "fixture", "title": "会话几何", "draft": draft, "turns": [turn],
                                      "permission": "askBeforeShell", "references": [], "attachments": [], "children": []]
            if connected { row["selectedModelId"] = "fixture"; row["selectedReasoningEffort"] = "low" }
            let payload = try JSONSerialization.data(withJSONObject: ["activeConversationId": "fixture", "conversations": [row]])
            view.showComposerConnection(connected ? profile.name : nil)
            view.showComposerCatalog(connected ? .init(profile: profile, models: models) : nil)
            view.show(try JSONDecoder().decode(AINotebook.self, from: payload))
        }

        let ids = ["TeXeed.AIBranchToolbar", "TeXeed.AI.BranchNavigationDock", "TeXeed.AI.ReadingRegion",
                   "TeXeed.AI.ReadingHistoryScroll", "TeXeed.AI.ComposerNotice", "TeXeed.AI.ComposerPanel",
                   "TeXeed.AI.ComposerEditor", "TeXeed.AIComposerLineNumbers", "TeXeed.AI.ComposerFooter",
                   "TeXeed.AIComposerResizeHandle", "TeXeed.AI.Steer", "TeXeed.AI.Enqueue"]
        let labels = ["添加圈点与对话操作", "会话权限", "引用", "附件", "上下文使用百分比", "当前工作区",
                      "AI 对话模型", "AI 推理强度", "发送", "停止", "查找当前 AI 对话", "查找结果", "上一个匹配", "下一个匹配"]
        func snapshot() -> [String: Any] {
            let children = descendants(view).filter { !$0.isHiddenOrHasHiddenAncestor }
            var frames: [String: [CGFloat]] = [:]
            for node in children {
                let id = node.accessibilityIdentifier()
                if ids.contains(id) { frames[id] = dimensions(rasterFrame(node, in: view)) }
                if let label = node.accessibilityLabel(), labels.contains(label) { frames[label] = dimensions(rasterFrame(node, in: view)) }
            }
            frames["viewport"] = dimensions(rasterFrame(reading.contentView, in: view))
            frames["composerClip"] = composer.enclosingScrollView.map { dimensions(rasterFrame($0.contentView, in: view)) }
            if let search = children.first(where: { $0 is AIMessageSearchBar }) { frames["searchBar"] = dimensions(rasterFrame(search, in: view)) }
            if let notice = children.first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerNotice" }),
               let label = notice.subviews.first(where: {
                   $0.accessibilityIdentifier() == "TeXeed.AI.ComposerNoticeText" || $0 is NSTextField
               }) {
                frames["noticeText"] = dimensions(rasterFrame(label, in: view))
            }
            return ["frames": frames, "origin": [reading.documentVisibleRect.minX, reading.documentVisibleRect.minY],
                    "documentHeight": reader.frame.height,
                    "focused": (window.firstResponder as? NSView)?.accessibilityLabel() ?? "",
                    "draft": composer.string]
        }
        func take(_ stage: String) throws -> [String: Any] {
            var data = snapshot()
            if capture, let frames = data["frames"] as? [String: [CGFloat]], let frame = frames["noticeText"] {
                let image = try Self.snapshot(view)
                let box = CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
                data["noticeInk"] = ink(in: box, image: image, scale: 4).map(dimensions)
                try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(stage + ".png"))
            }
            return data
        }
        func arrange() {
            host.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()
        }
        func settle() async throws {
            arrange()
            try await Task.sleep(for: .milliseconds(36))
            arrange()
        }
        try display("", connected: false)
        try await settle()
        var samples: [String: [String: Any]] = [:]
        for w: CGFloat in [780, 650, 850, 440, 380] {
            width.constant = w
            try display("", connected: false)
            try await settle()
            samples["empty-\(Int(w))"] = snapshot()
            try display("保留草稿", connected: true)
            try await settle()
            samples["connected-\(Int(w))"] = snapshot()
        }
        width.constant = 780
        let multilineDraft = "第一行\n第二行\n第三行\n第四行\n第五行\n第六行"
        try display(multilineDraft, connected: true)
        try await settle()
        samples["multiline-780"] = snapshot()
        let wheel = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                        wheel1: -400, wheel2: 0, wheel3: 0), "Missing scroll input")
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        reading.scrollWheel(with: try require(NSEvent(cgEvent: wheel), "Could not convert scroll input"))
        try await settle()
        samples["reading-middle"] = snapshot()
        let phrase = "这里是用于核对折行的临时状态提示。"
        let notices = [("notice-one", "这里是临时状态提示。"),
                       ("notice-wrap", String(repeating: phrase, count: 7)),
                       ("notice-three", String(repeating: phrase, count: 8)),
                       ("notice-long", String(repeating: phrase, count: 18)),
                       ("notice-mixed", "AI connection timed out；请重试。"),
                       ("notice-cleared", "")]
        let oldHeap = heap()
        let start = ProcessInfo.processInfo.systemUptime
        var dispatch: Double = 0
        for (stage, message) in notices {
            let begin = ProcessInfo.processInfo.systemUptime
            view.showNotice(message)
            arrange()
            dispatch += (ProcessInfo.processInfo.systemUptime - begin) * 1000
            try await settle()
            samples[stage] = try take(stage)
        }
        let openingSearch = ProcessInfo.processInfo.systemUptime
        view.showSearch()
        arrange()
        dispatch += (ProcessInfo.processInfo.systemUptime - openingSearch) * 1000
        try await settle()
        samples["search-open"] = snapshot()
        view.showNotice(notices[1].1)
        try await settle()
        samples["search-and-notice"] = try take("search-and-notice")
        view.showNotice("")
        try await settle()
        if let bar = descendants(view).compactMap({ $0 as? AIMessageSearchBar }).first,
           let query = descendants(bar).compactMap({ $0 as? NSTextField }).first(where: { $0.accessibilityLabel() == "查找当前 AI 对话" }),
           let fieldEditor = query.currentEditor() as? NSTextView {
            let closingSearch = ProcessInfo.processInfo.systemUptime
            _ = bar.control(query, textView: fieldEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            arrange()
            dispatch += (ProcessInfo.processInfo.systemUptime - closingSearch) * 1000
            try await settle()
            samples["search-closed"] = snapshot()
        }
        let visible = descendants(view).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let metrics: [String: Any] = ["dispatchMilliseconds": dispatch,
            "settledMilliseconds": (ProcessInfo.processInfo.systemUptime - start) * 1000,
            "netHeapBytes": heap() - oldHeap, "visibleViews": visible.count,
            "visibleControls": visible.filter { $0 is NSControl }.count]
        if !CommandLine.arguments.contains("--record-baseline") {
            let before = try require(samples["reading-middle"]?["origin"] as? [CGFloat], "Missing initial reading position")
            try check(before[1] >= 350, "Mouse wheel did not enter the transcript")
            for width in [650, 780, 850, 440] {
                for stage in ["empty", "connected"] {
                    let frames = try require(samples["\(stage)-\(width)"]?["frames"] as? [String: [CGFloat]],
                                             "Missing \(stage) panel at \(width)")
                    let clip = try require(frames["viewport"], "Missing \(stage) viewport at \(width)")
                    let expected: CGFloat = width == 440 ? 481.71 : 507.71
                    try check(abs(clip[3] - expected) <= 0.5, "Unexpected full-panel viewport height at \(width)")
                }
            }
            for (stage, expected) in [("notice-one", 14.63), ("notice-wrap", 29.26), ("notice-three", 43.89),
                                      ("notice-long", 44), ("notice-mixed", 14.63), ("search-and-notice", 29.26)] {
                let sample = try require(samples[stage], "Missing \(stage)")
                let frames = try require(sample["frames"] as? [String: [CGFloat]], "Missing \(stage) frames")
                let text = try require(frames["noticeText"], "Missing \(stage) label")
                let viewport = try require(frames["viewport"], "Missing \(stage) viewport")
                try check(text[0] == 26 && abs(text[2] - 732) < 0.1 && abs(text[3] - expected) <= 0.5 &&
                          abs(viewport[1] + viewport[3] + 4 - text[1]) <= 0.5,
                          "\(stage) uses incorrect margins, height or docking: \(text)")
                let offset = try require(sample["origin"] as? [CGFloat], "Missing \(stage) reading position")
                let searchOffset: CGFloat = stage == "search-and-notice" ? 38 : 0
                try check(abs(offset[1] - before[1] - searchOffset) <= 0.5, "\(stage) disturbed reading")
                try check(sample["draft"] as? String == multilineDraft, "\(stage) changed the saved draft")
            }
            for stage in ["notice-cleared", "search-closed"] {
                let sample = try require(samples[stage], "Missing \(stage)")
                let frames = try require(sample["frames"] as? [String: [CGFloat]], "Missing \(stage) frames")
                let offset = try require(sample["origin"] as? [CGFloat], "Missing \(stage) reading position")
                try check(frames["noticeText"] == nil && frames["searchBar"] == nil &&
                          abs(offset[1] - before[1]) <= 0.5, "\(stage) left space or shifted the text")
            }

            let directory = AIComposerModelDirectory()
            directory.attach(view)
            try check(snapshot()["frames"].flatMap { ($0 as? [String: [CGFloat]])?["noticeText"] } == nil,
                      "An unresolved profile displayed a missing-connection hint")
            directory.profileChanged(nil, credentialsChanged: true)
            try await settle()
            let notice = try require(descendants(view).first {
                $0.accessibilityIdentifier() == "TeXeed.AI.ComposerNoticeText" && !$0.isHiddenOrHasHiddenAncestor
            }, "Confirmed missing profile did not display a hint")
            try check(notice.accessibilityValue() as? String == "请在 AI 设置中激活已配置的连接。",
                      "The missing-connection hint differs from Windows")
            samples["missing-connection"] = try take("missing-connection")
            directory.profileChanged(profile, credentialsChanged: true)
            try await settle()
            try check(notice.isHiddenOrHasHiddenAncestor, "Activating a connection did not remove its hint")
            view.showNotice("保存失败")
            directory.profileChanged(nil, credentialsChanged: true)
            try check(notice.accessibilityValue() as? String == "保存失败", "An existing status was replaced")
        }
        let data = try JSONSerialization.data(withJSONObject: ["samples": samples, "metrics": metrics],
                                               options: [.sortedKeys, .prettyPrinted])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    static func run() async throws {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let baseline = CommandLine.arguments.contains("--record-baseline")
        let capture = CommandLine.arguments.contains("--capture")
        let timing = CommandLine.arguments.contains("--timing-only")
        let openBytes = heap()
        let openStart = ProcessInfo.processInfo.systemUptime
        let window = FooterTestWindow(contentRect: CGRect(x: -3000, y: 50, width: 850, height: 510),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = window.contentView!
        let view = AIWorkspaceView(frame: host.bounds)
        // A split pane has an independently decided width, unlike a window's intrinsic content size.
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let paneWidth = view.widthAnchor.constraint(equalToConstant: 850)
        NSLayoutConstraint.activate([paneWidth,
            view.heightAnchor.constraint(equalToConstant: 510),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor)])
        func resizePane(_ width: CGFloat) {
            paneWidth.constant = width
            host.layoutSubtreeIfNeeded()
        }
        window.alphaValue = 0
        window.orderBack(nil)
        let fixture = Data("""
          {"activeConversationId":"fixture","conversations":[{"id":"fixture","title":"标签 A","draft":"保留草稿 A-23","turns":[],"selectedModelId":"fixture-a","selectedReasoningEffort":"low","contextUsage":{"model":"fixture-a","display":"10.5%","description":"105 tokens, context 1000"},"permission":"askBeforeShell","references":[{"id":"ref1","title":"引文 A","text":"保留批注","selected":true,"protected":false,"selectionLocked":false,"sources":[],"pdfBlocks":[],"imageCount":0}],"attachments":[{"id":"att1","name":"记录.txt","kind":"reference","selected":true,"fileCount":1,"isFolder":false}],"children":[]}]}
          """.utf8)
        let notebook = try JSONDecoder().decode(AINotebook.self, from: fixture)
        let profile = AIProfile(id: "fixture", name: "本地双模型长连接名称用于核对底栏提示", baseUrl: "",
                                model: "fixture-a", reasoningEffort: "low", kind: "responses")
        let choices = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"fixture-a","name":"模型 A","reasoningEfforts":["low","high"],"effortChoices":[{"value":"low","name":"低"},{"value":"high","name":"高"}],"contextWindow":1000}]
          """.utf8))
        view.showComposerConnection(profile.name)
        view.showComposerCatalog(.init(profile: profile, models: choices))
        view.show(notebook)
        let footer = try require(descendants(view).compactMap { $0 as? AIComposerFooter }.first, "Missing native footer")
        let editor = try require(descendants(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                 "Missing composer")
        let items: [(id: String, label: String, value: String?)] = [
            ("add", "添加圈点与对话操作", nil), ("permission", "会话权限", "执行前询问"), ("usage", "上下文使用百分比", "10.5%"),
            ("connection", "当前工作区", profile.name), ("model", "AI 对话模型", "模型 A"), ("effort", "AI 推理强度", "低"),
            ("send", "发送", nil)
        ]
        func named(_ id: String) -> NSView? {
            descendants(view).first { $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor }
        }
        func citeButton(_ prefix: String) throws -> NSButton {
            try require(descendants(view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.title.hasPrefix(prefix)
            }, "Missing \(prefix) button")
        }
        func arrange() {
            view.layoutSubtreeIfNeeded()
            footer.layoutSubtreeIfNeeded()
        }
        func locate(_ name: String) throws -> NSControl {
            try require(descendants(footer).compactMap { $0 as? NSControl }.first {
                $0.accessibilityLabel() == name && !$0.isHiddenOrHasHiddenAncestor
            }, "Missing or hidden \(name)")
        }

        view.focusComposer()
        let selected = NSRange(location: 2, length: 2)
        editor.setSelectedRange(selected)
        arrange()
        let openLayout = (ProcessInfo.processInfo.systemUptime - openStart) * 1000
        try await Task.sleep(for: .milliseconds(36))
        arrange()
        let openSettled = (ProcessInfo.processInfo.systemUptime - openStart) * 1000
        let openControls = descendants(footer).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        func visibleCount(_ root: NSView) -> Double {
            Double(descendants(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)
        }
        var measurements = ["open": ["layoutMs": openLayout, "settledMs": openSettled,
                                     "liveBytes": Double(heap() - openBytes), "controls": Double(openControls.count),
                                     "paneControls": visibleCount(view)]]
        var samples: [[String: Any]] = []
        for dark in timing ? [] : [true, false] {
            view.applyTheme(dark: dark)
            for width: CGFloat in [850, 380] {
                resizePane(width)
                arrange()
                arrange()
                let image = try snapshot(footer)
                let scale = CGFloat(image.pixelsWide) / footer.bounds.width
                var centers: [CGFloat: [CGFloat]] = [:]
                var controls: [[String: Any]] = []
                for (id, label, expectedValue) in items {
                    let control = try locate(label)
                    let frame = rasterFrame(control, in: footer)
                    let painted = try require(ink(in: frame, image: image, scale: scale), "No painted pixels for \(label) at \(width) \(frame) in \(footer.bounds), \(control.visibleRect): \(control.stringValue)")
                    let row = frame.midY
                    centers[row, default: []].append(painted.midY)
                    let value = (control as? NSTextField)?.stringValue ?? (control as? NSButton)?.title ?? ""
                    if let expectedValue {
                        try check(value == expectedValue, "\(label) displays \(value) instead of \(expectedValue)")
                    }
                    var sample: [String: Any] = ["name": id, "frame": dimensions(frame), "ink": dimensions(painted), "value": value]
                    if !baseline {
                        try check(footer.bounds.width >= frame.maxX && frame.minX >= 0 &&
                                  control.visibleRect.width >= control.bounds.width - 0.5, "\(label) escapes the footer")
                        if id == "connection" {
                            try check(control.font?.pointSize == 13 && control.toolTip == profile.name,
                                      "The connection label size or full tooltip differs")
                        } else if id == "add" || id == "send" {
                            try check(frame.size == CGSize(width: 24, height: 24), "\(label) hit target differs")
                            let glyph = id == "add" ? painted : try require(outputGlyph(in: frame, image: image, scale: scale), "Missing send arrow")
                            let target = id == "add" ? 16.0 : 14.0
                            try check(abs(glyph.height - target) <= 0.5 && abs(glyph.midY - row) < 0.5,
                                      "\(label) glyph size or center differs: \(glyph)")
                            sample["glyph"] = dimensions(glyph)
                        }
                    }
                    controls.append(sample)
                }
                let spreads = centers.keys.sorted().compactMap { row in centers[row].flatMap { values in
                    (values.max() ?? 0) - (values.min() ?? 0)
                } }
                try check(spreads.count == (width == 850 ? 1 : 2), "Footer rows differ at \(width), actual panel \(view.bounds) footer \(footer.bounds), row centers \(centers.keys.sorted())")
                let add = rasterFrame(try locate("添加圈点与对话操作"), in: footer)
                let permission = rasterFrame(try locate("会话权限"), in: footer)
                let send = rasterFrame(try locate("发送"), in: footer)
                let model = rasterFrame(try locate("AI 对话模型"), in: footer)
                try check(add.midY == permission.midY && send.midY == model.midY &&
                          (width == 850 ? add.midY == send.midY : add.midY < send.midY),
                          "Permission and model controls did not move to the expected rows")
                if !baseline { try check(spreads.allSatisfy { $0 < 1 }, "The displayed ink axes diverged: \(spreads)") }
                try check(editor.string == notebook.conversations[0].draft && editor.selectedRange() == selected &&
                          window.firstResponder === editor, "Changing width or theme lost the draft, selection or focus")
                if capture, let png = image.representation(using: .png, properties: [:]) {
                    try png.write(to: directory.appendingPathComponent("\(dark ? "dark" : "light")-\(Int(width)).png"))
                }
                samples.append(["theme": dark ? "dark" : "light", "width": width, "spreads": spreads, "controls": controls])
            }
        }

        for (phase, width) in [("widen", 850.0), ("narrow", 380.0)] {
            let bytes = heap()
            let start = ProcessInfo.processInfo.systemUptime
            resizePane(width)
            arrange()
            let layout = (ProcessInfo.processInfo.systemUptime - start) * 1000
            try await Task.sleep(for: .milliseconds(36))
            arrange()
            let settled = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let delta = heap() - bytes
            let visible = descendants(footer).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            measurements[phase] = ["layoutMs": layout, "settledMs": settled, "liveBytes": Double(delta),
                                   "controls": Double(visible.count), "paneControls": visibleCount(view)]
        }
        var geometry: [[String: Any]] = []
        for width: CGFloat in timing ? [] : [850, 540, 380, 260] {
            resizePane(width)
            arrange(); arrange()
            let reference = try citeButton("引用")
            let attachment = try citeButton("附件")
            let guide = try require(named("TeXeed.AI.Steer"), "Missing guide")
            let queue = try require(named("TeXeed.AI.Enqueue"), "Missing queue")
            let lines = try require(named("TeXeed.AIComposerLineNumbers"), "Missing ruler")
            let editorBox = named("TeXeed.AI.ComposerEditor")
            let editorFrame = rasterFrame(editorBox ?? editor.enclosingScrollView!, in: view)
            let guideFrame = rasterFrame(guide, in: view)
            let queueFrame = rasterFrame(queue, in: view)
            let refFrame = rasterFrame(reference, in: view)
            let attachmentFrame = rasterFrame(attachment, in: view)
            let footerFrame = rasterFrame(footer, in: view)
            let rulerFrame = rasterFrame(lines, in: view)
            let modelFrame = rasterFrame(try locate("AI 对话模型"), in: view)
            let sendFrame = rasterFrame(try locate("发送"), in: view)
            let addFrame = rasterFrame(try locate("添加圈点与对话操作"), in: view)
            let panel = named("TeXeed.AI.ComposerPanel")
            if !baseline {
                let row = try require(named("TeXeed.AI.ComposerBadgesViewport"), "Missing reference row")
                try check(panel != nil && footer.isDescendant(of: panel!) && editor.isDescendant(of: panel!) &&
                          reference.isDescendant(of: row) && attachment.isDescendant(of: row) &&
                          refFrame.maxY + 3 == editorFrame.minY && refFrame.minX == 27 &&
                          refFrame.midY == attachmentFrame.midY && refFrame.maxX + 6 == attachmentFrame.minX,
                          "References row: \(refFrame), \(attachmentFrame), editor \(editorFrame)")
                try check(addFrame.minX == 32 && abs(guideFrame.maxX - (width - 26)) <= 0.25 &&
                          guideFrame.size == CGSize(width: 24, height: 24) &&
                          queueFrame.size == CGSize(width: 24, height: 24) &&
                          guideFrame.midX == queueFrame.midX && guideFrame.minY - editorFrame.minY == 8 &&
                          queueFrame.minY - guideFrame.maxY == 7 &&
                          abs(rulerFrame.minX - 21) <= 0.25 && rulerFrame.width == 33 &&
                          abs(footerFrame.maxY - view.bounds.height) <= 0.25,
                          "Composer shell axes do not match Windows source: add \(addFrame), editor \(editorFrame), guide \(guideFrame), queue \(queueFrame), rule \(rulerFrame), footer \(footerFrame)")
                if width < 420 {
                    try check(modelFrame.minY > refFrame.minY && modelFrame.midY == sendFrame.midY, "Narrow compact model/send did not move below references")
                } else {
                    try check(modelFrame.midY == addFrame.midY && modelFrame.midY == sendFrame.midY, "Normal compact threshold moved model unexpectedly at \(width)")
                }
                try check(abs(view.bounds.width - width) < 0.1 && abs(footerFrame.width - (width - 36)) < 0.1,
                          "Composer controls expanded the pane beyond requested width")
            }
            try check(reference.title == "引用 · 1" && attachment.title == "附件 · 1", "Lost reference or attachment count")
            geometry.append(["width": width, "editor": dimensions(editorFrame), "ruler": dimensions(rulerFrame),
                             "references": dimensions(refFrame), "attachments": dimensions(attachmentFrame),
                             "footer": dimensions(footerFrame), "guide": dimensions(guideFrame), "queue": dimensions(queueFrame),
                             "add": dimensions(addFrame), "send": dimensions(sendFrame), "model": dimensions(modelFrame),
                             "inFooter": reference.isDescendant(of: footer)])
        }
        if !timing {
            var referenceAnchor: NSView?
            var attachmentAnchor: NSView?
            view.onReferences = { referenceAnchor = $0 }
            view.onAttachments = { attachmentAnchor = $0 }
            let reference = try citeButton("引用")
            let attachment = try citeButton("附件")
            reference.performClick(nil)
            attachment.performClick(nil)
            try check(referenceAnchor === reference && attachmentAnchor === attachment, "Moved buttons lost their popover anchors")
            let footerBeforeNotice = rasterFrame(footer, in: view)
            view.showNotice("活动状态不应插入底部工具栏")
            arrange(); arrange()
            if !baseline {
                let notice = try require(named("TeXeed.AI.ComposerNotice"), "Nonempty notice row is missing")
                let panel = try require(named("TeXeed.AI.ComposerPanel"), "Composer panel is missing")
                try check(rasterFrame(notice, in: view).maxY <= rasterFrame(panel, in: view).minY &&
                          rasterFrame(footer, in: view) == footerBeforeNotice, "Notice changed footer geometry or overlaps the composer")
            }
            view.showNotice("")
            arrange()
            if !baseline { try check(named("TeXeed.AI.ComposerNotice") == nil, "Empty status row kept space") }
            try check(window.firstResponder === editor && editor.selectedRange() == selected, "Reference, attachment, or status UI lost editor focus/selection")
            var sent: String?
            view.onSend = { sent = $0 }
            try require(try locate("发送") as? NSButton, "Missing send button").performClick(nil)
            try check(sent == editor.string, "Send did not deliver the selected draft")
            var modelAnchor: NSView?
            view.onModel = { _, anchor in modelAnchor = anchor }
            let model = try require(try locate("AI 对话模型") as? NSButton, "Missing model button")
            model.performClick(nil)
            try check(modelAnchor === model, "Model menu lost its native anchor")
            var stopped = false
            view.onStop = { stopped = true }
            view.setActivity("正在生成", sending: true)
            arrange()
            let stop = try require(try locate("停止回答") as? NSButton, "Missing stop button")
            if !baseline {
                let image = try snapshot(footer)
                let scale = CGFloat(image.pixelsWide) / footer.bounds.width
                let frame = rasterFrame(stop, in: footer)
                let glyph = try require(outputGlyph(in: frame, image: image, scale: scale), "Missing stop square")
                try check(frame.size == CGSize(width: 24, height: 24) && abs(glyph.height - 9) <= 0.5 &&
                          abs(glyph.midY - frame.midY) < 0.5, "Stop glyph or hit target differs")
            }
            stop.performClick(nil)
            try check(stopped && editor.string == notebook.conversations[0].draft, "Stopping changed the draft or missed the action")
            view.setActivity("", sending: false)
            var backed = try require(JSONSerialization.jsonObject(with: fixture) as? [String: Any], "Malformed fixture")
            var conversations = try require(backed["conversations"] as? [[String: Any]], "Missing fixture conversations")
            conversations[0]["followUps"] = ["paused": false, "canDispatch": true, "items": [
                ["id":"queued", "kind":"queue", "prompt":"下一条草稿", "state":"pending", "entryCount":0]
            ]]
            backed["conversations"] = conversations
            let queuedNotebook = try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: backed))
            // Return from the send/stop actions to editing before testing queue insertion.
            view.focusComposer()
            try check(editor.selectedRange() == selected, "Send or stop changed the draft selection")
            view.show(queuedNotebook, replaceDraft: false)
            arrange(); arrange()
            let queuePanel = try require(named("TeXeed.AI.FollowUps"), "Missing pending queue panel")
            if !baseline {
                let editorBox = try require(named("TeXeed.AI.ComposerEditor"), "Missing editor box")
                let panel = try require(named("TeXeed.AI.ComposerPanel"), "Missing composer box")
                try check(queuePanel.isDescendant(of: panel) && rasterFrame(queuePanel, in: view).maxY <= rasterFrame(editorBox, in: view).minY,
                          "Queued message dock is not the first part of the shared composer")
            }
            try check(editor.string == notebook.conversations[0].draft && window.firstResponder === editor &&
                      editor.selectedRange() == selected, "Queued message panel lost the pending draft or selection")
            if !baseline { try checkFocusBoundary(notebook) }
        }
        let toolbar = timing ? [] : try checkToolbar(baseline: baseline)
        let icons = timing ? [] : try checkIcons(view, window: window, baseline: baseline)
        let titleWidths = timing ? [] : try checkColdTitles(directory, baseline: baseline, capture: capture)
        try check(!NSApp.isActive, "The native probe activated itself")
        let output = try JSONSerialization.data(withJSONObject: ["samples": samples, "measurements": measurements, "geometry": geometry,
            "toolbar": toolbar, "icons": icons, "titleWidths": titleWidths,
            "foregroundUnchanged": NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground], options: [.sortedKeys])
        FileHandle.standardOutput.write(output + Data([10]))
        window.close()
    }

    private static func checkColdTitles(_ directory: URL, baseline: Bool, capture: Bool) throws -> [[String: Any]] {
        let window = FooterTestWindow(contentRect: NSRect(x: -2800, y: 40, width: 850, height: 510),
                                      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        defer { window.close() }
        let host = window.contentView!
        let view = AIWorkspaceView(frame: .zero)
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let paneWidth = view.widthAnchor.constraint(equalToConstant: 572)
        NSLayoutConstraint.activate([paneWidth, view.heightAnchor.constraint(equalToConstant: 510),
            view.topAnchor.constraint(equalTo: host.topAnchor), view.leadingAnchor.constraint(equalTo: host.leadingAnchor)])
        window.alphaValue = 0
        window.orderBack(nil)
        view.applyTheme(dark: true)
        host.layoutSubtreeIfNeeded()
        let fixture = Data("""
          {"activeConversationId":"cold","conversations":[{"id":"cold","title":"空会话","draft":"","turns":[],"selectedModelId":"gpt","selectedReasoningEffort":"high","contextUsage":{"model":"gpt","display":"21.1%","description":"fixture"},"permission":"fullAccess","references":[],"attachments":[],"children":[]}]}
          """.utf8)
        let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"gpt","name":"GPT-6.2-Astra","reasoningEfforts":["high"],"effortChoices":[{"value":"high","name":"高"}],"contextWindow":1000}]
          """.utf8))
        view.showComposerConnection("GPT")
        view.showComposerCatalog(.init(profile: AIProfile(id: "gpt", name: "GPT", baseUrl: "", model: "gpt",
            reasoningEffort: "high", kind: "responses"), models: models))
        view.show(try JSONDecoder().decode(AINotebook.self, from: fixture))
        _ = try require(descendants(view).compactMap { $0 as? AIComposerFooter }.first, "Missing cold footer")
        let badges = descendants(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerBadgesViewport" }
        var samples: [[String: Any]] = []
        func inspect(_ stage: String, count: Int, compact: Bool) throws {
            host.layoutSubtreeIfNeeded()
            let image = try snapshot(view)
            let scale = CGFloat(image.pixelsWide) / view.bounds.width
            let expected = ["完全访问", "引用 · \(count)", "附件 · \(count)", "GPT-6.2-Astra", "高"]
            let controls = try expected.map { title in
                try require(descendants(view).compactMap { $0 as? NSButton }.first {
                    $0.title == title && !$0.isHiddenOrHasHiddenAncestor
                }, "Missing \(title) at \(stage)")
            }
            var info: [[String: Any]] = []
            for control in controls {
                let frame = rasterFrame(control, in: view)
                let visible = badges.flatMap {
                    control.isDescendant(of: $0) ? frame.intersection(rasterFrame($0, in: view)) : nil
                } ?? frame
                let textWidth = AIBranchNavigationTypography.advance(control.title, size: 13)
                let painted = ink(in: frame, image: image, scale: scale)
                // Use an unclipped footer caption with the same typefaces as an independent ink reference.
                let reference: NSButton
                let extended = NSRect(x: 0, y: 0, width: 220, height: control.bounds.height)
                if control is AIComposerKeyboardButton || !baseline {
                    reference = AIComposerKeyboardButton(control.title, fire: {})
                    reference.frame = extended
                    reference.contentTintColor = control.contentTintColor ?? Palette(dark: true).chatMuted
                    reference.layoutSubtreeIfNeeded()
                } else {
                    reference = NSButton(frame: extended)
                    reference.cell = control.cell?.copy() as? NSCell
                }
                let referenceImage = try snapshot(reference)
                let full = ink(in: reference.bounds, image: referenceImage, scale: 4)
                if !baseline && (stage != "minimum-grid-260" || control === controls[0] || control === controls[1] || control === controls[2]) {
                    try check(frame.minX >= 0 && frame.maxX <= view.bounds.width + 0.25 &&
                              frame.width >= textWidth && visible.width >= frame.width - 0.25 && control.visibleRect.width >= frame.width - 0.25 &&
                              painted != nil && full != nil && abs(painted!.width - full!.width) <= 0.5,
                              "\(stage) clipped \(control.title): frame \(frame), text \(textWidth), ink \(String(describing: painted)), full \(String(describing: full))")
                }
                info.append(["title": control.title, "width": frame.width, "textWidth": textWidth,
                             "inkWidth": painted?.width ?? 0, "fullInkWidth": full?.width ?? 0, "visibleWidth": visible.width])
            }
            let offset = rasterFrame(controls[3], in: view).midY - rasterFrame(controls[0], in: view).midY
            if !baseline { try check(offset == (compact ? 26 : 0), "Wrong row at \(stage): \(offset)") }
            if !baseline {
                try check(rasterFrame(controls[1], in: view).midY == rasterFrame(controls[2], in: view).midY &&
                          rasterFrame(controls[1], in: view).maxY < rasterFrame(controls[0], in: view).minY,
                          "Counts left the reference row")
            }
            samples.append(["stage": stage, "width": view.bounds.width, "rowOffset": offset, "controls": info])
            if capture && (stage == "cold-572" || stage == "same-width-128" || stage == "minimum-grid-260") {
                try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(stage + ".png"))
            }
        }
        try inspect("cold-572", count: 0, compact: false)
        paneWidth.constant = 490
        try inspect("one-row-pressure-490", count: 0, compact: false)
        paneWidth.constant = 380
        try inspect("shrink-380", count: 0, compact: true)
        paneWidth.constant = 572
        try inspect("grow-572", count: 0, compact: false)
        var record = try require(JSONSerialization.jsonObject(with: fixture) as? [String: Any], "Missing cold fixture")
        var conversations = try require(record["conversations"] as? [[String: Any]], "Missing cold conversation")
        conversations[0]["references"] = (0..<128).map {
            ["id": "ref-\($0)", "title": "引文", "text": "", "selected": true, "protected": false,
             "selectionLocked": false, "sources": [], "pdfBlocks": [], "imageCount": 0] as [String: Any]
        }
        conversations[0]["attachments"] = (0..<128).map {
            ["id": "att-\($0)", "name": "记录.txt", "kind": "reference", "selected": true, "fileCount": 1, "isFolder": false] as [String: Any]
        }
        record["conversations"] = conversations
        view.show(try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: record)), replaceDraft: false)
        try inspect("same-width-128", count: 128, compact: false)
        paneWidth.constant = 520
        try inspect("one-row-pressure-520", count: 128, compact: false)
        paneWidth.constant = 380
        try inspect("shrink-128", count: 128, compact: true)
        paneWidth.constant = 260
        try inspect("minimum-grid-260", count: 128, compact: true)
        return samples
    }

    private static func checkFocusBoundary(_ notebook: AINotebook) throws {
        // Invoke the native window's key/responder callbacks without taking the user's foreground.
        let window = FooterFocusWindow(contentRect: CGRect(x: -2700, y: 40, width: 850, height: 510),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.show(notebook)
        view.layoutSubtreeIfNeeded()
        let panel = try require(descendants(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerPanel" },
                                "Missing composer panel in focus window")
        let inner = try require(panel.subviews.first { $0.frame.height == 1 }, "Missing inner divider")
        let divider = try require(descendants(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerOuterLine" }, "Missing focus divider")
        let editor = try require(descendants(panel).compactMap { $0 as? NSTextView }.first { $0 is AIComposer },
                                 "Missing native composer")
        let reader = try require(descendants(view).compactMap { $0 as? AIReadingTextView }.first,
                                 "Missing keyboard reader")
        let footerInput = NSTextField(frame: CGRect(x: 1, y: 1, width: 32, height: 20))
        panel.addSubview(footerInput)
        for dark in [true, false] {
            view.applyTheme(dark: dark)
            let palette = Palette(dark: dark)
            let faint = (dark ? palette.line : palette.practiceGuide).cgColor
            let start = divider.layer?.backgroundColor
            try check(inner.layer?.backgroundColor == faint && start == (dark ? palette.practiceGuide : palette.line).cgColor, "Divider contrast")
            try check(window.makeFirstResponder(editor) && divider.layer?.backgroundColor == start,
                      "First responder in an inactive window colored the focus divider")
            window.simulatedKey = true
            window.becomeKey()
            let focused = divider.layer?.backgroundColor
            try check(focused == palette.chatFocus.cgColor && focused != start && inner.layer?.backgroundColor == faint, "Key activation did not highlight the composer")
            try check(window.makeFirstResponder(footerInput) && divider.layer?.backgroundColor == focused,
                      "Moving to another child turned off focus within its composer")
            let refs = try require(descendants(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.References" }, "Missing reference button")
            try check(window.makeFirstResponder(refs) && divider.layer?.backgroundColor == start &&
                      inner.layer?.backgroundColor == faint, "Reference button inherited input focus")
            try check(window.makeFirstResponder(reader) && divider.layer?.backgroundColor == start,
                      "Moving focus to reading did not clear the divider")
            try check(window.makeFirstResponder(editor) && divider.layer?.backgroundColor == focused,
                      "Re-entering the composer did not highlight the divider")
            window.simulatedKey = false
            window.resignKey()
            try check(divider.layer?.backgroundColor == start && editor.string == notebook.conversations[0].draft,
                      "Inactive window kept the focus border or changed its draft")
        }
    }

    private static func checkToolbar(baseline: Bool) throws -> [[String: Any]] {
        let window = FooterTestWindow(contentRect: CGRect(x: -2600, y: 50, width: 876, height: 727),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let notebook = try JSONDecoder().decode(AINotebook.self, from: Data("""
          {"activeConversationId":"bar","conversations":[{"id":"bar","title":"底栏","draft":"","turns":[],"selectedModelId":"demo","selectedReasoningEffort":"","contextUsage":{"model":"demo","display":"6.6%","description":"fixture"},"permission":"fullAccess","references":[],"attachments":[],"children":[]}]}
          """.utf8))
        let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
          [{"id":"demo","name":"测试模型","reasoningEfforts":[],"effortChoices":[{"value":"","name":"服务端默认"}],"contextWindow":1000}]
          """.utf8))
        pane.showComposerConnection("个人账户")
        pane.showComposerCatalog(.init(profile: AIProfile(id:"demo", name:"个人账户", baseUrl:"", model:"demo",
                                                      reasoningEffort:"", kind:"responses"), models:models))
        pane.show(notebook)
        _ = try require(descendants(pane).compactMap { $0 as? AIComposerFooter }.first, "Missing footer")
        let samples: [(String, [CGFloat])] = [
            ("会话权限",[64,692,68,24]), ("引用 · 0",[27,580,52.95,24]), ("附件 · 0",[85.95,580,52.95,24]),
            ("上下文使用百分比",[548.75,696.68,23.25,14.63]), ("当前工作区",[579,695.36,52,17.29]),
            ("AI 对话模型",[638,692,94,24]), ("AI 推理强度",[737,692,81,24])
        ]
        var data: [[String: Any]] = []
        for dark in [true, false] {
            pane.applyTheme(dark: dark)
            pane.layoutSubtreeIfNeeded()
            let pointer = try require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil), "pointer")
            for (label, expected) in samples {
                let control = try require(descendants(pane).compactMap { $0 as? NSControl }.first {
                    ($0.accessibilityLabel() ?? ($0 as? NSButton)?.title) == label
                }, label)
                let box = dimensions(rasterFrame(control, in: pane))
                let image = try snapshot(control)
                let glyph = try require(ink(in: control.bounds, image: image, scale: 4), "Missing ink \(label)")
                func peak(_ image: NSBitmapImageRep) -> NSColor {
                    var best = NSColor.clear
                    _ = pixels(in: control.bounds, image: image, scale: 4) { _, color in
                        if color.alphaComponent > best.alphaComponent { best = color }
                        return false
                    }
                    return best.usingColorSpace(.sRGB)!
                }
                func rgb(_ color: NSColor) -> [Int] {
                    [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
                }
                let color = rgb(peak(image))
                var row: [String: Any] = ["dark":dark,"name":label,"frame":box,"rgb":color,"ink":dimensions(glyph)]
                if let button = control as? ActionButton {
                    button.mouseEntered(with: pointer)
                    let hover = try snapshot(button)
                    let background = rgb(hover.colorAt(x: 8, y: 48)!.usingColorSpace(.sRGB)!)
                    row["hover"] = background
                    if !baseline {
                        let target = dark ? [75,66,66] : [221,244,255]
                        try check(zip(background,target).allSatisfy { abs($0 - $1) <= 3 }, "Hover \(row)")
                    }
                    button.mouseExited(with: pointer)
                    if !(button is AIComposerKeyboardButton) {
                        let original = button.fire
                        defer { button.fire = original }
                        var count = 0, hits: [Int] = []
                        button.fire = { count += 1 }
                        for (code, up, repeated) in [(49,false,false),(49,false,true),(49,true,false),(36,false,false),(36,false,true)] {
                            let text = code == 49 ? " " : "\r"
                            let event = try require(NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero,
                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: UInt16(code)), label)
                            if up { button.keyUp(with: event) } else { button.keyDown(with: event) }
                            hits.append(count)
                            if code == 49 && !up {
                                let alpha = peak(try snapshot(button)).alphaComponent
                                row["pressed"] = alpha
                                if !baseline { try check(abs(alpha - 0.7) < 0.04, "Press \(row)") }
                            }
                        }
                        row["hits"] = hits
                        if !baseline { try check(hits == [0,0,1,2,3], "Key activation \(row)") }
                    }
                    button.isEnabled = false
                    let alpha = peak(try snapshot(button)).alphaComponent
                    button.isEnabled = true
                    row["disabled"] = alpha
                    if !baseline { try check(abs(alpha - (button is AIComposerKeyboardButton ? 0.45 : 0.4)) < 0.04, "Disabled \(row)") }
                }
                if !baseline {
                    let target = dark ? [195,183,184] : [101,109,118]
                    try check(zip(color,target).allSatisfy { abs($0 - $1) <= 4 }, "Ink \(row)")
                    if CommandLine.arguments.contains("--windows-fonts") {
                        try check(zip(box,expected).allSatisfy { abs($0 - $1) < 0.51 }, "Geometry \(row)")
                    }
                }
                data.append(row)
            }
        }
        return data
    }

    private static func checkIcons(_ pane: AIWorkspaceView, window: NSWindow, baseline: Bool) throws -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let expected: [String: [CGFloat]] = [
            "添加圈点与对话操作": [4.2, 4.2, 15.6, 15.6], "引导当前任务": [4, 5.4343, 16, 13.3657],
            "排队作为下一轮": [4, 6.0571, 16, 11.6514], "发送": [5.8857, 5, 12.2286, 14], "停止回答": [7.5, 7.5, 9, 9]
        ]
        for dark in [true, false] {
            pane.applyTheme(dark: dark)
            for busy in [false, true] {
                pane.setActivity("", sending: busy)
                pane.layoutSubtreeIfNeeded()
                let buttons = descendants(pane).compactMap { $0 as? ActionButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
                for name in busy ? ["停止回答"] : ["添加圈点与对话操作", "引导当前任务", "排队作为下一轮", "发送"] {
                    let button = try require(buttons.first { $0.accessibilityLabel() == name }, "Missing icon \(name)")
                    let output = name == "发送" || busy
                    let enabled = button.isEnabled
                    let callback = button.fire
                    var hits = 0
                    button.fire = { hits += 1 }
                    button.isEnabled = true
                    defer { button.fire = callback; button.isEnabled = enabled }
                    func key(_ type: NSEvent.EventType, _ space: Bool, repeatKey: Bool = false) throws {
                        let text = space ? " " : "\r"
                        let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                            isARepeat: repeatKey, keyCode: space ? 49 : 36), "Missing icon key")
                        if type == .keyDown { button.keyDown(with: event) } else { button.keyUp(with: event) }
                    }
                    let pointer = try require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil), "pointer")
                    var alpha: [CGFloat] = []
                    var counts: [Int] = []
                    var box: [CGFloat] = []
                    var rgb: [Int] = []
                    for state in 0...3 {
                        switch state {
                        case 0: button.mouseExited(with: pointer)
                        case 1: button.mouseEntered(with: pointer)
                        case 2:
                            if baseline { button.highlight(true) }
                            else {
                                try key(.keyDown, true); counts.append(hits)
                                try key(.keyDown, true, repeatKey: true); counts.append(hits)
                            }
                        default:
                            if baseline { button.highlight(false) }
                            else {
                                try key(.keyUp, true); counts.append(hits)
                                try key(.keyDown, false); counts.append(hits)
                                try key(.keyDown, false, repeatKey: true); counts.append(hits)
                            }
                            button.mouseExited(with: pointer)
                            button.isEnabled = false
                        }
                        let image = try snapshot(button)
                        var peak: CGFloat = 0
                        var ink: NSColor?
                        let bounds = pixels(in: button.bounds, image: image, scale: 4) { point, color in
                            peak = max(peak, color.alphaComponent)
                            guard color.alphaComponent > 0.5 else { return false }
                            if output && (hypot(point.x - 12, point.y - 12) > 10 ||
                                (dark ? color.redComponent > 0.48 : color.redComponent < 0.5)) { return false }
                            if ink == nil || (output && (dark ? color.redComponent < ink!.redComponent : color.redComponent > ink!.redComponent)) ||
                                (!output && color.alphaComponent > ink!.alphaComponent) { ink = color }
                            return true
                        }
                        alpha.append(peak)
                        if state == 0 {
                            if let bounds { box = dimensions(bounds) }
                            if let color = ink?.usingColorSpace(.sRGB) {
                                rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
                            }
                        }
                    }
                    let row: [String: Any] = ["button": name, "dark": dark, "alpha": alpha, "clicks": counts, "ink": box, "rgb": rgb]
                    rows.append(row)
                    if !baseline {
                        let target = output ? (dark ? [44,37,37] : [255,255,255]) : (dark ? [195,183,184] : [101,109,118])
                        try check(box.count == 4 && zip(box, expected[name]!).allSatisfy { abs($0 - $1) < 0.51 }
                            && rgb.count == 3 && zip(rgb, target).allSatisfy { abs($0 - $1) <= 4 }
                            && zip(alpha, [1,0.8,0.6,0.4]).allSatisfy { abs($0 - $1) < 0.025 }
                            && counts == [0,0,1,2,3], "Unexpected icon \(row)")
                    }
                }
            }
        }
        pane.setActivity("", sending: false)
        return rows
    }

    private static func snapshot(_ view: NSView) throws -> NSBitmapImageRep {
        let image = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 4),
            pixelsHigh: Int(view.bounds.height * 4), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "Could not render native pixels")
        image.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    private static func rasterFrame(_ control: NSView, in footer: NSView) -> CGRect {
        let frame = footer.convert(control.bounds, from: control)
        return CGRect(x: frame.minX, y: footer.isFlipped ? frame.minY : footer.bounds.height - frame.maxY,
                      width: frame.width, height: frame.height)
    }

    private static func ink(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat) -> CGRect? {
        let background = image.colorAt(x: max(0, Int(ceil(frame.minX * scale))), y: max(0, Int(ceil(frame.minY * scale))))?
            .usingColorSpace(.deviceRGB)
        return pixels(in: frame, image: image, scale: scale) { _, color in
            guard let background else { return false }
            let alpha = abs(color.alphaComponent - background.alphaComponent)
            let red = abs(color.redComponent * color.alphaComponent - background.redComponent * background.alphaComponent)
            let green = abs(color.greenComponent * color.alphaComponent - background.greenComponent * background.alphaComponent)
            let blue = abs(color.blueComponent * color.alphaComponent - background.blueComponent * background.alphaComponent)
            return max(alpha, red, green, blue) > 0.10
        }
    }

    private static func outputGlyph(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat) -> CGRect? {
        pixels(in: frame, image: image, scale: scale) { point, color in
            let distance = hypot(point.x - frame.midX, point.y - frame.midY)
            return distance < 10 && (color.redComponent < 0.48 && color.blueComponent < 0.42 || color.redComponent > 0.6 && color.greenComponent > 0.72)
        }
    }

    private static func pixels(in frame: CGRect, image: NSBitmapImageRep, scale: CGFloat,
                               matching: (CGPoint, NSColor) -> Bool) -> CGRect? {
        let left = max(0, Int(ceil(frame.minX * scale)))
        let right = min(image.pixelsWide, Int(floor(frame.maxX * scale)))
        let top = max(0, Int(ceil(frame.minY * scale)))
        let bottom = min(image.pixelsHigh, Int(floor(frame.maxY * scale)))
        guard right > left, bottom > top else { return nil }
        var minX = right, minY = bottom, maxX = left, maxY = top
        for y in top..<bottom {
            for x in left..<right {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      matching(point, color) else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x + 1)
                maxY = max(maxY, y + 1)
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                      width: CGFloat(maxX - minX) / scale, height: CGFloat(maxY - minY) / scale)
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func dimensions(_ frame: CGRect) -> [CGFloat] { [frame.minX, frame.minY, frame.width, frame.height] }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ item: T?, _ message: String) throws -> T {
        guard let item else { throw Failure(errorDescription: message) }
        return item
    }
}
