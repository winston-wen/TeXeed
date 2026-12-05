import AppKit

@main @MainActor
private struct ProcessProbe {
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
        exit(2)
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1000, width: 840, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "native transcript")
        let scroll = try require(reader.enclosingScrollView, "outer scroll view")
        let manager = try require(reader.layoutManager, "TextKit layout")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "native composer")
        controller.show(root: project, selecting: "root")
        try await until("saved transcript") { reader.string.contains("过程记录之后的原文 29。") }
        let original = reader.string as NSString
        let question = "检查公式排版"
        let sent = "2026-12-05 (+8) 23:59:55 发送"
        let read = "已读取源码 · main.tex"
        let compile = "编译成功，PDF 预览已更新。"
        let same = "保存成功"
        let notes = "正文之前的处理说明。"
        let long = "已读取完整诊断"
        let answer = "第一行正文。"
        let bodyEnd = "正文末行：系数直接相乘。"
        let math = "公式排版检查通过 · 2 个不同公式"
        let reply = "2026-12-06 (+8) 00:00:18 答复"
        let steps = [question, read, compile, same, notes, long, answer, bodyEnd, math, "不同区时记录", reply]
        var previous = -1
        for item in steps {
            let from = previous + 1
            let position = original.range(of: item, options: [], range: NSRange(location: from, length: original.length - from)).location
            try check(position != NSNotFound && position > previous, "wrong persisted order at " + item)
            previous = position
        }
        let questionRange = original.range(of: question)
        let sentRange = original.range(of: sent, options: [], range: NSRange(location: NSMaxRange(questionRange),
                                                                             length: original.length - NSMaxRange(questionRange)))
        try check(sentRange.location < original.range(of: read).location, "send time must precede process records")
        try check(!reader.string.contains("过程里不应出现的连接记录") && !reader.string.contains("documentclass"),
                  "transient status or archived detail leaked into collapsed reading")
        try check(views(reader).compactMap { $0 as? AIActivityDetailView }.isEmpty,
                  "collapsed activity eagerly allocated an editor")

        func position(_ text: String) throws -> NSRange {
            let content = reader.string as NSString
            let from = text == sent ? NSMaxRange(content.range(of: question)) : 0
            let current = content.range(of: text, options: [], range: NSRange(location: from, length: content.length - from))
            guard current.location != NSNotFound else { throw Failure("native reader does not contain " + text) }
            return current
        }
        func line(_ text: String) throws -> NSRect {
            let range = try position(text)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            manager.ensureLayout(forGlyphRange: glyphs)
            return manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func baseline(_ text: String) throws -> CGFloat {
            let range = try position(text)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            manager.ensureLayout(forCharacterRange: range)
            return manager.location(forGlyphAt: glyph).y + (try line(text)).minY
        }
        func center(_ text: String) async throws {
            let beginning = try line(text)
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = beginning.midY - bounds.height / 2
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(140))
        }
        func y(_ text: String) throws -> CGFloat { try line(text).minY - scroll.documentVisibleRect.minY }
        func toggle(_ text: String) throws {
            let offset = try position(text).location
            let target = try require(reader.textStorage?.attribute(.link, at: offset, effectiveRange: nil), "selectable process caption")
            try check(pane.textView(reader, clickedOnLink: target, at: offset), "the caption did not handle activation")
        }
        func panels() -> [AIActivityDetailView] { views(reader).compactMap { $0 as? AIActivityDetailView } }
        func stamp(_ value: String) -> Bool {
            panels().flatMap(views).compactMap { $0 as? NSTextField }.contains { $0.stringValue == value }
        }
        func codeEditor(_ matcher: (String) -> Bool) -> NSTextView? {
            panels().flatMap(views).compactMap { $0 as? NSTextView }.first { matcher($0.string) }
        }

        try await center(read)
        let pitch = try baseline(compile) - baseline(read)
        try check(abs(pitch - 26.5) < 0.5, "settled 13 pt summaries have a \(pitch) pt pitch")
        let gaps = try [
            "question_to_sent": baseline(sent) - baseline(question),
            "activity_to_activity": pitch,
            "activity_to_body": baseline(answer) - baseline(long),
            "body_to_check": baseline(math) - baseline(bodyEnd),
        ]
        print("Gray intervals \(gaps)")
        let headerY = try y(read)
        try toggle(read)
        try await until("actual saved details load") { codeEditor { $0.contains("documentclass") } != nil }
        let editor = try require(codeEditor { $0.contains("documentclass") }, "read-only detail editor")
        let code = try require(editor.enclosingScrollView, "detail viewport")
        let gutter = try require(code.verticalRulerView as? AIComposerLineNumbers, "detail line numbers")
        let detailLayout = try require(editor.layoutManager, "detail line layout")
        let nextLine = (editor.string as NSString).range(of: "\\documentclass")
        try await until("both visible detail line numbers") { gutter.visibleLabels().map(\.number) == [1, 2] }
        let nextGlyph = detailLayout.glyphIndexForCharacter(at: nextLine.location)
        let detailPitch = detailLayout.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minY
            - detailLayout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
        try check(!editor.isEditable && editor.font?.pointSize == 13 && gutter.visibleLabels().map(\.number) == [1, 2],
                  "expanded code does not provide numbered read-only 13-point detail")
        try check(abs(detailPitch - 20) < 0.5 && abs(code.bounds.height - 56) < 1 && stamp("23:59:55"),
                  "detail metrics pitch \(detailPitch) and height \(code.bounds.height)")
        try check(abs((try y(read)) - headerY) <= 2, "asynchronous detail changed the caption's reading position")
        try toggle(read)
        try await until("detail collapse") { codeEditor { $0.contains("documentclass") } == nil }
        try check(abs((try y(read)) - headerY) <= 2, "collapsing details moved the reader")

        for (title, time) in [(compile, "23:59:59"), (same, "+1d 00:00:01"), (math, "+1d 00:00:12")] {
            try await center(title)
            try toggle(title)
            try await until("time-only \(title)") { stamp(time) }
            try check(codeEditor { _ in true } == nil, "same-line or empty detail constructed a code surface")
            try toggle(title)
        }
        let load = try require(pane.onActivityDetails, "archived activity request")
        pane.onActivityDetails = { turn, id in
            try await Task.sleep(for: .milliseconds(450))
            return try await load(turn, id)
        }
        try await center(long)
        try toggle(long)
        let later = "过程记录之后的原文 10。"
        try await center(later)
        let readingY = try y(later)
        try await Task.sleep(for: .milliseconds(650))
        try check(abs((try y(later)) - readingY) <= 2, "delayed detail reclaimed a reader now looking at later prose")
        try await center(long)
        try await until("scrolled back to expanded long output") { codeEditor { $0.contains("诊断第 39 行") } != nil }
        let overflowing = try require(codeEditor { $0.contains("诊断第 39 行") }?.enclosingScrollView, "long detail scroll")
        try check(overflowing.hasHorizontalScroller && overflowing.hasVerticalScroller && overflowing.bounds.height <= 320,
                  "long tool output neither stays capped nor scrolls locally")
        try toggle(long)
        pane.onActivityDetails = load
        print("PASS saved activity placement, timestamp-only duplicates, 26.5/20/56 pt metrics and no reading jump")

        try check(composer.string == "保留原草稿", "reading disclosures changed the existing draft")
        controller.onProjectTool = { request in
            switch request.name {
            case .list: return .success("[源码] fixture.tex")
            case .read:
                let file = URL(fileURLWithPath: project).appendingPathComponent("fixture.tex")
                guard request.path == file.path else { return .failure("测试仅允许读取夹具。") }
                return .success(try String(contentsOf: file, encoding: .utf8))
            default: return .failure("测试仅允许读取夹具。")
            }
        }
        window.makeFirstResponder(composer)
        composer.insertText("读取真实测试文件。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        let send = try require(views(pane).compactMap { $0 as? NSButton }.first {
            ($0.accessibilityLabel() == "发送" || $0.toolTip?.contains("发送") == true) &&
                !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
        }, "send action")
        try check(NSApp.sendAction(try require(send.action, "send selector"), to: send.target, from: send),
                  "send did not dispatch")
        let liveCaption = "已读取源码 · fixture.tex"
        try await until("actual live tool record before final delta") {
            reader.string.contains(liveCaption) && !reader.string.contains("这轮已经完成。")
        }
        try await center(liveCaption)
        try toggle(liveCaption)
        try await until("live tool detail surface") { codeEditor { $0.contains("行内可见的测试工具数据") } != nil }
        let live = try require(codeEditor { $0.contains("行内可见的测试工具数据") }, "live tool detail")
        try check(!live.string.contains("magpie-texeed") && live.string.contains("[已隐藏凭据]"), "raw bearer escaped into process detail")
        try await until("actual saved final response with process record") {
            reader.string.contains("这轮已经完成。") && reader.string.contains(liveCaption)
        }
        try await center(liveCaption)
        try await until("expanded live detail survives final persistence") {
            codeEditor { $0.contains("行内可见的测试工具数据") } != nil
        }
        if ProcessInfo.processInfo.environment["TEXEED_PROCESS_REAL_MATH"] == "1" {
            try await until("actual proofread detail follows the final answer") {
                let text = reader.string as NSString
                let answer = text.range(of: "这轮已经完成。")
                let check = text.range(of: "公式排版检查通过 · 1 个不同公式")
                return answer.location != NSNotFound && check.location != NSNotFound && answer.location < check.location
            }
        }
        print("PASS actual live and saved bridge process records, bearer redaction, and retained final text")
        await controller.finishCleanup()
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("missing " + name) }
        return value
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(7))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(16)) }
        try check(condition(), "timed out: " + label)
    }
}
