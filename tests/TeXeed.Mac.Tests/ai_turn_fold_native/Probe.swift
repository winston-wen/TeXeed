import AppKit

@main @MainActor
private struct Probe {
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
        let path = CommandLine.arguments[2]
        let mode = CommandLine.arguments[1]
        let window = NSWindow(contentRect: NSRect(x: -1700, y: 30, width: 620, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 回答阅读区"
        }, "missing native reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "missing native composer")
        let scroll = try require(reader.enclosingScrollView, "missing reader scroll view")
        let before = heap()
        let start = ContinuousClock.now
        controller.show(root: path, selecting: "root")
        try await until("notebook loaded including draft and expanded neighbor") {
            reader.string.contains("问题第08轮") && composer.string == "折叠期间保留草稿"
        }
        pane.layoutSubtreeIfNeeded()
        let loaded = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(250))
        let settled = milliseconds(since: start)
        let displayed = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let initiallyFolded = !reader.string.contains("问题第04轮")
        let metrics = ["loadedMilliseconds": loaded, "settledMilliseconds": settled,
                       "netHeapBytes": Double(heap() - before), "visibleViews": Double(displayed.count),
                       "visibleControls": Double(displayed.filter { $0 is NSControl }.count),
                       "projectedCharacters": Double(reader.string.utf16.count), "projectsExistingFold": initiallyFolded ? 1 : 0]
        let encoded = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        print(String(decoding: encoded, as: UTF8.self))
        if mode == "--measure" { return }

        #if !FOLD_MEASUREMENT_ONLY
        try checkGroupsMerge()
        let hintInset = String(repeating: "\u{2003}", count: 4) + String(repeating: "\u{2002}", count: 2)

        func span(_ target: String) -> NSRange { (reader.string as NSString).range(of: target) }
        func rectangle(_ target: String, line: Bool = false) throws -> NSRect {
            let range = span(target)
            guard range.location != NSNotFound, let layout = reader.layoutManager, let container = reader.textContainer else {
                throw Failure("missing native TextKit range: " + target)
            }
            layout.ensureLayout(forCharacterRange: range)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = line ? layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil) :
                layout.boundingRect(forGlyphRange: glyphs, in: container)
            return box.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func viewportY(_ target: String) throws -> CGFloat {
            try rectangle(target, line: true).minY - scroll.documentVisibleRect.minY
        }
        func center(_ target: String) throws {
            let row = try rectangle(target)
            let clip = scroll.contentView
            let desired = NSRect(origin: NSPoint(x: clip.bounds.minX, y: row.midY - clip.bounds.height / 2), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(desired).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func click(_ target: String, count: Int = 2) throws {
            let box = try rectangle(target)
            try clickPoint(NSPoint(x: box.midX, y: box.midY), count: count)
        }
        func clickPoint(_ point: NSPoint, count: Int) throws {
            let event = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: reader.convert(point, to: nil),
                                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: count, pressure: 1),
                                    "cannot dispatch native mouse event")
            if let release = NSEvent.mouseEvent(with: .leftMouseUp, location: event.locationInWindow,
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: count, pressure: 0) {
                NSApp.postEvent(release, atStart: false)
            }
            reader.mouseDown(with: event)
        }
        func key(_ code: UInt16, char: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil,
                                         characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
            reader.keyDown(with: event)
        }
        func compactTail(count: Int = 2) throws {
            let label = try rectangle("[7]")
            let control = try rectangle("[7]\(hintInset)收纳")
            try clickPoint(NSPoint(x: control.maxX - 7, y: label.midY), count: count)
        }

        if mode == "--reopen" {
            try check(reader.string.contains("[4 ~ 7]") && reader.string.contains("问题第08轮") &&
                      !reader.string.contains("问题第09轮"), "saved compacted and individual fold states were not restored")
            let anchor = try require((try await notebook(path)).conversations.first?.turns[4].segments.first, "missing source segment")
            let selection: AIAnswerAnchor = try JSONDecoder().decode(AIAnswerAnchor.self, from: Data(
                "{\"turnId\":\"fold-5\",\"segmentId\":\"\(anchor.id)\",\"offset\":0,\"length\":6,\"quote\":\"正文第05轮\",\"revision\":\"original\"}".utf8))
            pane.reveal(selection)
            try await until("explicit source navigation opens only the target from the rollup") {
                reader.string.contains("问题第05轮") && !reader.string.contains("问题第04轮") &&
                    !reader.string.contains("问题第06轮") && !reader.string.contains("[4 ~ 7]")
            }
            let selected = reader.selectedRange()
            try check(selected.length == 6 && (reader.string as NSString).substring(with: selected) == "正文第05轮",
                      "source reveal lost its exact selected quote")
            await close(controller)
            let stored = try await notebook(path)
            guard let turns = stored.conversations.first?.turns else { throw Failure("missing stored turns") }
            try check(turns[3...6].map { $0.foldState.collapsed } == [true, false, true, true] &&
                      turns[3...6].allSatisfy { $0.foldGroup == nil }, "source reveal modified neighboring individual fold flags")
            print("PASS fresh AppKit process saved rollup and individual flags, source opened only the target")
            return
        }

        try check(initiallyFolded && reader.string.contains("[4]\(hintInset)收纳") && reader.string.contains("[7]\(hintInset)收纳") &&
                  !reader.string.contains("[5]\(hintInset)收纳"), "saved individual rows were not projected with first/last hints")
        let lead = try rectangle("[7]\(hintInset)收纳").maxX - rectangle("收纳").width - rectangle("[7]").maxX - 18
        try check(abs(lead - 4 * AIReadingTypography.bodySize) < 2, "fold hint lead did not measure four body characters: \(lead)")
        try center("[7]")
        if let reading = reader as? AIReadingTextView {
            let center = try rectangle("[7]", line: true).midY
            let point = NSPoint(x: scroll.documentVisibleRect.maxX - 12, y: center)
            try check(reading.readingPointer(at: point) == .link, "the folded divider's empty right lane did not expose the hand cursor")
        }
        let pitch = try viewportY("[6]") - viewportY("[5]")
        try check(abs(pitch - 28.125) < 2, "ordinary fold line pitch: \(pitch) pt")
        // The 30-point margin is outside the next turn's 8-point question inset.
        let gap = try rectangle("[8]", line: true).minY - 8 - rectangle("[7]", line: true).maxY
        try check(abs(gap - 30) < 2, "gap after collapsed run: \(gap) pt")
        let tailY = try viewportY("[7]")
        try compactTail(count: 1)
        try check(!reader.string.contains("[4 ~ 7]"), "single click changed the group")
        try compactTail()
        try check(reader.string.contains("[4 ~ 7]\(hintInset)展开"), "double click tail did not compact the run")
        let compactY = try viewportY("[4 ~ 7]")
        try check(abs(compactY - tailY) < 2, "compacting shifted from \(tailY) to \(compactY) pt")
        try click("展开", count: 1)
        key(36, char: "\r")
        try check(reader.string.contains("[7]\(hintInset)收纳") && !reader.string.contains("[4 ~ 7]"), "keyboard did not expand the compact run")
        let expandedY = try viewportY("[4]")
        try check(abs(expandedY - compactY) < 2, "expanding shifted from \(compactY) to \(expandedY) pt")
        let groupHintX = try rectangle("[7]\(hintInset)收纳").maxX
        for width in [CGFloat(420), 1480, 620] {
            window.setContentSize(NSSize(width: width, height: 850))
            pane.layoutSubtreeIfNeeded()
            try check(abs(try rectangle("[7]\(hintInset)收纳").maxX - groupHintX) < 2, "resizing displaced the fold hint")
        }
        try center("[5]")
        let individual = try rectangle("[5]", line: true)
        try clickPoint(NSPoint(x: scroll.documentVisibleRect.maxX - 12, y: individual.midY), count: 2)
        try check(reader.string.contains("问题第05轮") && !reader.string.contains("问题第06轮"), "individual expand changed neighbors")
        let turn5 = try require((try await notebook(path)).conversations.first?.turns[4], "missing expanded turn")
        let question = try rectangle("问题第05轮", line: true)
        let answer = try rectangle("正文第05轮", line: true)
        let questionEnd = NSMaxRange(span("问题第05轮"))
        let stampIndex = (reader.string as NSString).range(of: turn5.sentTime,
                        range: NSRange(location: questionEnd, length: span("正文第05轮").location - questionEnd))
        try check(stampIndex.location != NSNotFound, "the target turn's timestamp is missing")
        let manager = try require(reader.layoutManager, "missing text layout")
        let container = try require(reader.textContainer, "missing text container")
        let box = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: stampIndex, actualCharacterRange: nil), in: container)
        let y = box.minY + reader.textContainerOrigin.y
        try check(question.minY < y && y < answer.minY, "timestamp is not between this turn's question and answer")
        let origin = reader.textContainerOrigin
        try clickPoint(NSPoint(x: box.midX + origin.x, y: box.midY + origin.y), count: 2)
        try check(!reader.string.contains("问题第05轮"), "double-click timestamp did not fold the round")
        try center("[7]")
        try compactTail()
        try check(reader.string.contains("[4 ~ 7]") && composer.string == "折叠期间保留草稿", "folding changed the composer draft")
        await close(controller)
        let stored = try await notebook(path)
        let turns = try require(stored.conversations.first?.turns, "missing stored turns")
        try check(Set(turns[3...6].compactMap(\.foldGroup)).count == 1 && turns[3...6].allSatisfy { $0.foldState.collapsed } &&
                  turns[8].foldGroup == nil && turns[8].foldState.collapsed, "native storage lost compacted or individual flags")
        print("PASS AppKit pitch \(pitch) pt and gap \(gap) pt, compacted at \(tailY)→\(compactY) pt, expanded at \(expandedY) pt; exact draft persisted")
        #endif
    }

    #if !FOLD_MEASUREMENT_ONLY
    static func checkGroupsMerge() throws {
        var states = Array(repeating: AITurnFoldState(), count: 9)
        for index in [0, 2, 3, 6, 7, 8] { states[index].collapsed = true }
        for index in [2, 3] { states[index].group = "upper" }
        for index in [6, 7] { states[index].group = "lower" }
        var layout = AITurnFoldLayout(states)
        for (index, expected) in [(1, "[2 ~ 4]"), (4, "[2 ~ 5]"), (5, "[2 ~ 8]")] {
            try check(layout.change(.toggle, at: index) == 1 && layout.rows.contains(where: { $0.number == expected }),
                      "joining compacted runs did not produce \(expected)")
        }
        try check(layout.states[0].group == nil && layout.states[8].group == nil &&
                  layout.states[1...7].allSatisfy { $0.collapsed && $0.group == "upper" }, "group merge changed exterior rows")
    }
    #endif

    static func close(_ controller: AIWorkspaceController) async {
        controller.close()
        await controller.finishCleanup()
    }

    static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "root"
        request.preserveActiveConversation = true
        return try await Bridge.required(request)
    }

    static func views(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views($0) }
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try check(condition(), "timed out: " + label)
    }
}
