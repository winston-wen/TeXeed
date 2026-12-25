import AppKit
import CoreText

@MainActor private final class ReaderFocusWindow: TeXeedWindow {
    override var isKeyWindow: Bool {
        CommandLine.arguments.contains("--practice-table-display") ? super.isKeyWindow : true
    }
    var didChangeResponder: (() -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let changed = super.makeFirstResponder(responder)
        if changed { didChangeResponder?() }
        return changed
    }
}

@main @MainActor
private struct ReaderProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Geometry {
        let prose: CGFloat
        let table: CGFloat
        let neighbor: CGFloat

        func drift(from prior: Geometry) -> CGFloat {
            max(abs(prose - prior.prose), abs(table - prior.table), abs(neighbor - prior.neighbor))
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(CommandLine.arguments.contains("--practice-table-display") ? .regular : .accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let store = URL(fileURLWithPath: CommandLine.arguments[2])
        let mixedInline = CommandLine.arguments.contains("--inline-practice")
        // The archived mixed-table studies use a 645-point inner viewport,
        // measured before the reading track moved 22 points to the right.
        let archivedTable = CommandLine.arguments.contains("--mixed-geometry") ||
            CommandLine.arguments.contains("--mixed-grading") || CommandLine.arguments.contains("--mixed-grading-cold")
        let width: CGFloat = mixedInline ? 876 : (archivedTable ? 758 : 780)
        let displayProbe = CommandLine.arguments.contains("--practice-table-display")
        var frame = NSRect(x: -2200, y: -1000, width: width, height: mixedInline ? 727 : 700)
        if displayProbe, let screen = NSScreen.main {
            frame.origin = NSPoint(x: screen.visibleFrame.midX - frame.width / 2, y: screen.visibleFrame.midY - (frame.height + 28) / 2)
        }
        let practiceFocus = CommandLine.arguments.contains("--practice-focus")
        let window: NSWindow = practiceFocus || mixedInline
            ? ReaderFocusWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            : NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        let previouslyActive = displayProbe ? NSWorkspace.shared.frontmostApplication : nil
        defer {
            window.orderOut(nil)
            if NSApp.isActive, let previouslyActive, previouslyActive.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previouslyActive.activate()
            }
        }
        if displayProbe {
            window.title = "TeXeed 宽表逐帧测试"
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await until("the capture fixture owns the keyboard") { NSApp.isActive && window.isKeyWindow }
        } else { window.orderFront(nil) }
        let controller = AIWorkspaceController(view: pane, window: window)
        let baselineHeap = heap()
        let loadStart = ContinuousClock.now
        controller.show(root: root, selecting: "root")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "main transcript")
        let outer = try require(reader.enclosingScrollView, "outer reading scroll")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "composer")
        let initialNeedle = mixedInline ? "收尾标记。" : practiceFocus ? "这是表后另一段独立正文。" : "表后观察点3。"
        try await until("original conversation loaded") { reader.string.contains(initialNeedle) }
        let loadTime = milliseconds(since: loadStart)
        if mixedInline {
            let geometry = try await inlinePracticeLayout(in: reader, outer: outer, pane: pane, window: window,
                                                          composer: composer, directory: store.deletingLastPathComponent())
            let data = try JSONSerialization.data(withJSONObject: geometry, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            controller.close()
            await controller.finishCleanup()
            return
        }

        if practiceFocus {
            let fullPanel = CommandLine.arguments.contains("--full-practice-panel")
            if fullPanel {
                let notice = CommandLine.arguments.contains("--practice-status") ? "请在 AI 设置中激活已配置的连接。" : ""
                // Let the catalog lookup settle before controlling the shared status row.
                try await Task.sleep(for: .milliseconds(180))
                pane.showNotice(notice)
                pane.layoutSubtreeIfNeeded()
            }
            let report: [String: Any]
            if CommandLine.arguments.contains("--practice-layout") {
                report = try await practiceTurnLayout(in: reader, outer: outer, pane: pane,
                                                     directory: store.deletingLastPathComponent())
            } else {
                report = try await practiceNavigation(in: reader, outer: outer, window: window, pane: pane,
                                                       fullPanel: fullPanel, scenario: CommandLine.arguments.last ?? "normal",
                                                       directory: store.deletingLastPathComponent())
            }
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            print(String(decoding: data, as: UTF8.self))
            await controller.finishCleanup()
            return
        }

        func center(_ section: Int) async throws -> AIReadingTable {
            let clip = outer.contentView
            var bounds = clip.bounds
            let marker = try box("表后观察点\(section)。", in: reader)
            bounds.origin.y = marker.midY - bounds.height * 0.7
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            outer.reflectScrolledClipView(clip)
            let visible = {
                tables(in: reader).first { $0.originalSource.contains("第\(section)表文字") }
            }
            try await until("table \(section) mounted when visible") { visible() != nil }
            try await Task.sleep(for: .milliseconds(180))
            let table = try require(visible(), "mounted table \(section)")
            try check(outer.documentVisibleRect.intersects(table.frame), "positioned table did not enter viewport")
            return table
        }

        func geometry(_ table: AIReadingTable, section: Int) throws -> Geometry {
            let top = outer.documentVisibleRect.minY
            let before = try box("第 \(section) 组说明 34：这里是用于定位的普通正文。", in: reader)
            let after = try box("表后观察点\(section)。", in: reader)
            return Geometry(prose: before.minY - top, table: table.frame.minY - top, neighbor: after.minY - top)
        }

        func stable(_ table: AIReadingTable, section: Int, while description: String, _ action: () throws -> Void) async throws {
            let baseline = try geometry(table, section: section)
            try action()
            var shift: CGFloat = 0
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(16))
                shift = max(shift, try geometry(table, section: section).drift(from: baseline))
            }
            try check(shift <= 2, "\(description) displaced the table or adjacent prose by \(shift) pt")
            trace("PASS \(description), max frame displacement \(shift) pt")
        }

        if CommandLine.arguments.contains("--mixed-geometry") {
            var tables: [[String: Any]] = []
            for section in 1...3 {
                let table = try await center(section)
                tables.append(try mixedGeometry(in: table))
            }
            let wide = try await center(2)
            let originalWidth = wide.contentView.bounds.width
            let originalDocument = wide.documentWidth
            let columns = try require(tables[1]["widths"] as? [CGFloat], "wide table column widths")
            wide.resize(to: originalDocument + originalDocument * 0.002 / columns[2])
            let widened = try mixedGeometry(in: wide)
            wide.resize(to: originalWidth)
            let restored = try mixedGeometry(in: wide)
            let json = try JSONSerialization.data(withJSONObject: ["tables": tables, "widened": widened, "restored": restored],
                                                  options: [.sortedKeys])
            print(String(decoding: json, as: UTF8.self))
            return
        }

        let coldGrading = CommandLine.arguments.contains("--mixed-grading-cold")
        if coldGrading || CommandLine.arguments.contains("--mixed-grading") {
            func send(_ question: String) throws {
                window.makeFirstResponder(composer)
                composer.insertText(question, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
                let sendButton = views(pane).compactMap { $0 as? NSButton }.first {
                    ($0.accessibilityLabel() == "发送" || $0.toolTip?.hasPrefix("发送 · ") == true) &&
                        !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
                }
                try click(try require(sendButton, "send button"))
            }

            func seek(_ section: Int) async throws -> (AIReadingTable, NSTextField) {
                let table = try await center(section)
                table.reveal(try find("输入", in: table.textView))
                let field = try await waitForField("field\(section)", in: table)
                table.reveal(try fieldSource(in: table.textView, field: field))
                return (table, field)
            }

            func capture() async throws -> [[String: Any]] {
                var records: [[String: Any]] = []
                for section in 1...3 {
                    let (table, field) = try await seek(section)
                    table.layoutSubtreeIfNeeded()
                    var current = try mixedGeometry(in: table)
                    current.merge(try gradeGeometry(in: table, field: field)) { _, new in new }
                    records.append(current)
                }
                return records
            }

            if coldGrading {
                let report = try await capture()
                let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: json, as: UTF8.self))
                return
            }

            for section in 1...3 {
                let (_, field) = try await seek(section)
                window.makeFirstResponder(field)
                let editor = try require(field.currentEditor() as? NSTextView, "practice field editor")
                editor.insertText("测", replacementRange: editor.selectedRange())
            }
            try await until("three answers saved") {
                (storedTurns(store).first?["texeedFormDraftV1"] as? [String: String])?.count == 3
            }
            try send("保存练习。")
            try await until("first submission is complete") { reader.string.contains("练习已可靠提交。") }
            let locked = try await capture()
            try check(locked.allSatisfy { $0["editable"] as? Bool == false && $0["value"] as? String == "测" && $0["mark"] == nil },
                      "ordinary submission did not lock the entered values")

            try send("请判题。")
            let fixtureDirectory = store.deletingLastPathComponent()
            try await until("grading request reached the loopback service") {
                FileManager.default.fileExists(atPath: fixtureDirectory.appendingPathComponent("grade-requested").path)
            }
            let wide = try await seek(2).0
            let beforeGrade = try geometry(wide, section: 2)
            let gradingHeap = heap()
            let gradingStart = ContinuousClock.now
            try Data().write(to: fixtureDirectory.appendingPathComponent("release-grade"))
            try await until("graded answer is displayed") { reader.string.contains("请查看原题旁的反馈。") }
            let firstReply = milliseconds(since: gradingStart)
            var gradeDisplacement: CGFloat = 0
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(16))
                let current = try require(tables(in: reader).first { $0.originalSource.contains("第2表文字") },
                                          "wide table remains visible during feedback")
                gradeDisplacement = max(gradeDisplacement, try geometry(current, section: 2).drift(from: beforeGrade))
            }
            let graded = try await capture()
            let visible = views(outer).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let gradingMetrics: [String: Any] = [
                "replyMilliseconds": firstReply, "settledMilliseconds": milliseconds(since: gradingStart),
                "netHeapBytes": heap() - gradingHeap, "visibleViews": visible.count,
                "visibleControls": visible.filter { $0 is NSControl }.count,
            ]
            try check(graded.map { $0["symbol"] as? String } == ["✓", "✕", "?"] &&
                      graded.allSatisfy { $0["editable"] as? Bool == true && $0["value"] as? String == "测" },
                      "feedback did not reopen all three original fields")
            try Data(contentsOf: store).write(to: store.deletingLastPathComponent().appendingPathComponent("graded-fixture.json"))

            let (table, field) = try await seek(2)
            window.makeFirstResponder(composer)
            composer.insertText("保留主草稿", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            window.makeFirstResponder(field)
            let editor = try require(field.currentEditor() as? NSTextView, "reopened practice field editor")
            let before = try geometry(table, section: 2)
            editor.insertText("再次作答", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await until("edited answer saved") {
                (storedTurns(store).first?["texeedFormDraftV1"] as? [String: String])?["text:field2"] == "再次作答"
            }
            try await until("edited field lost its obsolete feedback") {
                tables(in: reader).flatMap { views($0) }.compactMap { $0 as? NSTextField }.contains {
                    $0.accessibilityLabel() == "field2" && ($0.accessibilityHelp() ?? "").isEmpty
                }
            }
            let mounted = try require(tables(in: reader).first { $0.originalSource.contains("第2表文字") }, "edited table still in view")
            let activeField = try await waitForField("field2", in: mounted)
            mounted.layoutSubtreeIfNeeded()
            let after = try geometry(mounted, section: 2)
            var edited = try mixedGeometry(in: mounted)
            edited.merge(try gradeGeometry(in: mounted, field: activeField)) { _, new in new }
            edited["displacement"] = before.drift(from: after)
            edited["fieldRetainedFocus"] = activeField.currentEditor() != nil
            edited["caret"] = (activeField.currentEditor() as? NSTextView)?.selectedRange().location
            try check(edited["mark"] == nil && composer.string == "保留主草稿",
                      "editing an answer did not clear only its obsolete feedback")
            try send("再次提交。")
            try await until("second submission is complete") { reader.string.contains("修改后的练习已提交。") }
            let resubmitted = try await capture()
            try check(resubmitted[1]["editable"] as? Bool == false && resubmitted[1]["value"] as? String == "再次作答" &&
                      resubmitted[1]["mark"] == nil, "resubmission did not lock the revised answer")
            let report: [String: Any] = ["locked": locked, "graded": graded, "gradeDisplacement": gradeDisplacement, "edited": edited,
                                         "resubmitted": resubmitted, "metrics": gradingMetrics]
            let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            print(String(decoding: json, as: UTF8.self))
            await controller.finishCleanup()
            return
        }

        #if !READER_BASELINE
        if CommandLine.arguments.contains("--pointers") {
            let table = try await center(2)
            let cell = try require(table.textView as? AIReadingTextView, "table text pointer target")
            let external = try require(outer.verticalScroller as? AIReadingScrollbar, "outer reading rail")
            let internalTable = try require(table.horizontalScroller as? AIReadingScrollbar, "inner table rail")
            let formula = try require(views(reader).compactMap { $0 as? AIReadingFormulaScrollView }.first, "wide display formula scroller")
            let internalFormula = try require(formula.horizontalScroller as? AIReadingScrollbar, "inner formula rail")
            func point(_ range: NSRange, _ target: AIReadingTextView) throws -> NSPoint {
                let ink = try box(NSRange(location: range.location, length: 1), in: target)
                return NSPoint(x: ink.midX, y: ink.midY)
            }
            func sample(_ value: String, _ target: AIReadingTextView) throws -> NSPoint {
                try point(find(value, in: target), target)
            }
            let body = try sample("第 2 组说明 34：", reader)
            let heading = try sample("第 2 组\n", reader)
            let tableText = try sample("第2表文字", cell)
            let tableLink = try sample("第2表链接", cell)
            let tableMath = try require(cell.textStorage, "table formula text storage")
            var mathRange: NSRange?
            tableMath.enumerateAttribute(.texeedFormulaSource, in: NSRange(location: 0, length: tableMath.length)) { value, range, stop in
                if value is String { mathRange = range; stop.pointee = true }
            }
            let math = try point(require(mathRange, "table inline math"), cell)
            try check(reader.readingPointer(at: body) == .text && reader.readingPointer(at: heading) == .link,
                      "body and heading pointer differ from the reading reference")
            try check(cell.readingPointer(at: tableText) == .text && cell.readingPointer(at: tableLink) == .link &&
                      cell.readingPointer(at: math) == .arrow, "table cell, link and inline math pointers diverged")
            try check([external, internalTable, internalFormula].allSatisfy { $0.idlePointer == .arrow },
                      "resting scrollbar was not an arrow")

            pane.beginAnnotation()
            try check(reader.readingPointer(at: body) == .pen && reader.readingPointer(at: heading) == .pen &&
                      cell.readingPointer(at: tableLink) == .pen && cell.readingPointer(at: math) == .pen,
                      "answer marking did not override every sample in the answer")
            try check(external.idlePointer == .arrow && internalTable.idlePointer == .pen && internalFormula.idlePointer == .pen,
                      "answer marking leaked onto the outer rail or missed an inner rail")
            pane.cancelAnnotation()
            try check(reader.readingPointer(at: body) == .text && internalFormula.idlePointer == .arrow,
                      "ending answer marking did not restore regular cursors")
            let idle = Date()
            var states = AIReadingThumbPointer(origin: .zero, now: idle)
            states.update(position: NSPoint(x: 1.9, y: 1.9), now: idle.addingTimeInterval(0.39))
            try check(states.phase == .arrow, "motion under two points opened a hand before the hold deadline")
            states.update(position: .zero, now: idle.addingTimeInterval(0.4))
            try check(states.phase == .grab, "400 ms hold did not open the hand")
            states.update(position: NSPoint(x: 0, y: 2), now: idle.addingTimeInterval(0.42))
            try check(states.phase == .grabbing && states.pointer(marking: true) == .pen, "drag or scope override failed")
            try check(AIReadingPointer.pen.cursor.image.size == NSSize(width: 32, height: 32) &&
                      AIReadingPointer.pen.cursor.hotSpot == .zero &&
                      AIReadingPointer.grab.cursor.hotSpot == NSPoint(x: 16, y: 18) &&
                      AIReadingPointer.grabbing.cursor.hotSpot == NSPoint(x: 16, y: 18), "portable vector asset metrics")

            func track(_ rail: AIReadingScrollbar, offset: () -> CGFloat, movement: NSPoint,
                       marking: Bool = false) throws -> [String] {
                let thumb = rail.rect(for: .knob)
                try check(rail.isEnabled && !thumb.isEmpty, "cannot hit disabled rail thumb")
                let p = rail.convert(NSPoint(x: thumb.midX, y: thumb.midY), to: nil)
                let q = NSPoint(x: p.x + movement.x, y: p.y + movement.y)
                let started = try mouse(.leftMouseDown, at: p, in: window)
                var transitions: [AIReadingPointer] = []
                let first = Timer(timeInterval: 0.10, repeats: false) { _ in
                    MainActor.assumeIsolated { transitions.append(rail.drawingPointer) }
                }
                let second = Timer(timeInterval: 0.48, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        transitions.append(rail.drawingPointer)
                        if let event = try? mouse(.leftMouseDragged, at: q, in: window) { NSApp.postEvent(event, atStart: false) }
                    }
                }
                let third = Timer(timeInterval: 0.55, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        transitions.append(rail.drawingPointer)
                        if let event = try? mouse(.leftMouseUp, at: q, in: window) { NSApp.postEvent(event, atStart: false) }
                    }
                }
                for timer in [first, second, third] { RunLoop.main.add(timer, forMode: .eventTracking) }
                defer { for timer in [first, second, third] { timer.invalidate() } }
                let start = offset()
                rail.mouseDown(with: started)
                transitions.append(rail.drawingPointer)
                let expected: [AIReadingPointer] = marking ? [.pen, .pen, .pen, .pen] : [.arrow, .grab, .grabbing, .arrow]
                try check(transitions == expected && abs(offset() - start) > 1,
                          "native thumb not moved through \(expected): \(transitions), \(start) → \(offset())")
                return transitions.map { String(describing: $0) }
            }
            let vertical = try track(external, offset: { outer.contentView.bounds.minY }, movement: .init(x: 0, y: -4))
            _ = try await center(2)
            let horizontal = try track(internalTable, offset: { table.contentView.bounds.minX }, movement: .init(x: 11, y: 0))
            pane.beginAnnotation()
            let formulaThumb = try track(internalFormula, offset: { formula.contentView.bounds.minX }, movement: .init(x: 13, y: 0),
                                         marking: true)
            if CommandLine.arguments.contains("--rail-paint") {
                let evidence = try await railEvidence(external, outer: outer, formula: formula,
                    table: table, window: window)
                trace("RAILS " + String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]), as: UTF8.self))
            }
            let question = try find("后续问题 3", in: reader)
            reader.scrollRangeToVisible(question)
            try check(reader.readingPointer(at: point(question, reader)) == .text,
                      "answer marking changed the question pointer")
            let citation = try require(reader.textStorage, "received citation text storage")
            var citeRange: NSRange?
            citation.enumerateAttribute(.link, in: NSRange(location: 0, length: citation.length)) { value, range, stop in
                if (value as? String)?.hasPrefix("texeed-reference:short-3") == true { citeRange = range; stop.pointee = true }
            }
            try check(reader.readingPointer(at: point(require(citeRange, "received quote"), reader)) == .link,
                      "answer marking changed the received reference pointer")
            pane.cancelAnnotation()
            try check(composer.string.isEmpty, "reading pointer test changed the composer")
            let numbers = ["outer": vertical, "table": horizontal, "markedFormula": formulaThumb]
            print(String(decoding: try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys]), as: UTF8.self))
            withExtendedLifetime(controller) {}
            return
        }
        #endif

        let interactionStart = ContinuousClock.now
        var synchronousSelection: Double = 0
        for index in [1, 0, 2, 1] {
            let table = try await center(index + 1)
            try check(table.hasHorizontalScroller == (index == 1), "table \(index + 1) horizontal geometry changed")
            let text = "第\(index + 1)表文字"
            let cell = try require(table.textView as? AIReadingTextView, "table reader")
            try await stable(table, section: index + 1, while: "table \(index + 1) plain selection") {
                let start = ContinuousClock.now
                let range = try find(text, in: cell)
                cell.setSelectedRange(range)
                synchronousSelection += milliseconds(since: start)
                let selected = (cell.string as NSString).substring(with: cell.selectedRange())
                try check(selected == text, "text selection escaped the current cell")
            }
        }

        let table = try await center(2)
        let cell = try require(table.textView as? AIReadingTextView, "second table reader")
        try await stable(table, section: 2, while: "status notice opens") {
            pane.showNotice("这里是会话里的临时状态提示，用于检查相邻文字位置。")
            pane.layoutSubtreeIfNeeded()
        }
        try await stable(table, section: 2, while: "status notice closes") {
            pane.showNotice("")
            pane.layoutSubtreeIfNeeded()
        }

        if CommandLine.arguments.contains("--measure") {
            let visible = views(outer).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let numbers: [String: Double] = [
                "loadedMilliseconds": loadTime, "selectionMilliseconds": synchronousSelection,
                "settledMilliseconds": milliseconds(since: interactionStart),
                "netHeapBytes": Double(heap() - baselineHeap), "visibleViews": Double(visible.count),
                "visibleControls": Double(visible.filter { $0 is NSControl }.count),
                "outerCharacters": Double(reader.string.utf16.count), "tableCharacters": Double(cell.string.utf16.count),
            ]
            print(String(decoding: try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys]), as: UTF8.self))
            return
        }

        #if !READER_BASELINE
        func closeSearch(_ bar: AIMessageSearchBar, _ field: NSTextField) throws {
            let editor = try require(field.currentEditor() as? NSTextView, "search field editor")
            try check(bar.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))),
                      "Escape was not handled inside search")
        }
        window.makeFirstResponder(cell)
        try check(AIWorkspaceView.focused(in: window) === pane, "search did not resolve the focused table's AI pane")
        let sourceWindow = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        let source = NSTextView()
        sourceWindow.contentView = source
        sourceWindow.makeFirstResponder(source)
        try check(AIWorkspaceView.focused(in: sourceWindow) == nil, "source focus was redirected to AI search")
        let proseSample = "表后观察点2。"
        func screenY(_ text: String) throws -> CGFloat { reader.convert(try box(text, in: reader), to: nil).midY }
        let beforeSearch = try screenY(proseSample)
        pane.showSearch()
        let bar = try require(views(pane).compactMap { $0 as? AIMessageSearchBar }.first, "native AI search bar")
        let query = try require(views(bar).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityLabel() == "查找当前 AI 对话"
        }, "native AI search box")
        try await Task.sleep(for: .milliseconds(100))
        try check(!bar.isHidden && abs((try screenY(proseSample)) - beforeSearch) <= 2, "opening search moved adjacent visible prose")
        try check(AIWorkspaceView.focused(in: window) === pane && query.currentEditor() != nil,
                  "search did not focus its own field")
        try closeSearch(bar, query)
        try await Task.sleep(for: .milliseconds(100))
        try check(bar.isHidden && abs((try screenY(proseSample)) - beforeSearch) <= 2 && window.firstResponder === composer,
                  "closing search moved adjacent prose or skipped the composer")
        pane.showSearch()
        try require(query.currentEditor() as? NSTextView, "search editor").insertText("后续问题", replacementRange: NSRange(location: 0, length: 0))
        let count = try require(views(bar).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "查找结果" },
                                "native search match counter")
        func targetVisible(_ value: String) -> Bool {
            guard let bounds = try? box(value, in: reader) else { return false }
            return outer.documentVisibleRect.contains(bounds)
        }
        try await until("search reached the first folded match") { count.stringValue == "1/12" && targetVisible("后续问题 1") }
        let next = try require(views(bar).compactMap { $0 as? NSButton }.first { $0.title == "↓" }, "next search match")
        try click(next)
        try await until("next search match is visible") { count.stringValue == "2/12" && targetVisible("后续问题 2") }
        try closeSearch(bar, query)
        _ = try await center(2)
        trace("PASS focused AI search scope, folded targets and adjacent visible prose held through search bar open/close")
        #endif

        let linkText = try find("第2表链接", in: cell)
        let link = try require(cell.textStorage?.attribute(.link, at: linkText.location, effectiveRange: nil), "original table hyperlink")
        try check(String(describing: link).contains("#missing"), "table link target changed")
        try check(!cell.string.contains("[第2表链接](#missing)"), "table still shows Markdown link delimiters")
        try await stable(table, section: 2, while: "original missing local hyperlink") {
            table.reveal(linkText)
            try check(pane.textView(cell, clickedOnLink: link, at: linkText.location),
                      "a missing local target escaped to the system")
        }
        try check(cell.textStorage?.attribute(.toolTip, at: linkText.location, effectiveRange: nil) as? String == "未找到公式：missing",
                  "a missing formula link did not expose its navigation result")
        let reference = try attributeLink(in: cell, with: "texeed-equation:")
        try await stable(table, section: 2, while: "formula reference preview in wide table") {
            table.reveal(reference.range)
            try check(pane.textView(cell, clickedOnLink: reference.href, at: reference.range.location),
                      "the reader did not handle the internal formula reference")
        }
        try check(NSApp.windows.filter { $0 !== window }.flatMap { $0.contentView.map(views) ?? [] }
            .contains { ($0 as? NSImageView)?.image != nil && ($0.accessibilityLabel() ?? "").contains("x_1") },
                  "the formula reference popup did not contain the target asset")
        let jump = try attributeLink(in: cell, with: "texeed-equation-jump:")
        try check(pane.textView(cell, clickedOnLink: jump.href, at: jump.range.location), "local formula hyperlink did not navigate")

        _ = try await center(2)
        let fieldLabel = try find("输入", in: cell)
        table.reveal(fieldLabel)
        let field = try await waitForField("field2", in: table)
        table.reveal(try fieldSource(in: cell, field: field))
        let fieldGeometry = try geometry(table, section: 2)
        window.makeFirstResponder(field)
        let fieldEditor = try require(field.currentEditor() as? NSTextView, "native practice field editor")
        fieldEditor.insertText("持续保存的练习答案", replacementRange: fieldEditor.selectedRange())
        try await until("editor write reached the actual notebook") {
            storedTurns(store).first?["texeedFormDraftV1"] as? [String: String] == ["text:field2": "持续保存的练习答案"]
        }
        try await Task.sleep(for: .milliseconds(150))
        try check(try geometry(table, section: 2).drift(from: fieldGeometry) <= 2,
                  "entering and persisting the answer displaced its table")
        window.makeFirstResponder(composer)
        composer.insertText("保存练习。", replacementRange: composer.selectedRange())
        try click(try require(views(pane).compactMap { $0 as? NSButton }.first {
            ($0.accessibilityLabel() == "发送" || $0.toolTip?.hasPrefix("发送 · ") == true) &&
                !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
        }, "send button"))
        try await until("saved and locked exercise appears in the reader") {
            reader.string.contains("练习已可靠提交。") && storedTurns(store).count == 14
        }
        let lockedTable = try await center(2)
        lockedTable.reveal(try find("输入", in: lockedTable.textView))
        let locked = try await waitForField("field2", in: lockedTable)
        try check(locked.isEnabled && locked.isSelectable && !locked.isEditable &&
                  locked.stringValue == "持续保存的练习答案", "practice field was not read-only with its saved answer")
        let lockedGeometry = try geometry(lockedTable, section: 2)
        let control = try require(views(lockedTable).compactMap { $0 as? AIPracticeControl }.first {
            locked.isDescendant(of: $0)
        }, "locked practice input host")
        control.mouseDown(with: try mouse(.leftMouseDown, at: control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil),
                                          in: window))
        func unlockButton() -> NSButton? {
            NSApp.windows.filter { $0 !== window && $0.isVisible }.flatMap { $0.contentView.map(views) ?? [] }
                .compactMap { $0 as? NSButton }.first { $0.title == "解锁本轮题目" && !$0.isHiddenOrHasHiddenAncestor }
        }
        try await until("field-local unlock popup") { unlockButton() != nil }
        try click(try require(unlockButton(), "field-local unlock button"))
        var maximumDrift: CGFloat = 0
        for _ in 0..<22 {
            try await Task.sleep(for: .milliseconds(16))
            let currentTable = tables(in: reader).first { $0.originalSource.contains("第2表文字") }
            if let currentTable { maximumDrift = max(maximumDrift, try geometry(currentTable, section: 2).drift(from: lockedGeometry)) }
        }
        let reopenedTable = try await center(2)
        reopenedTable.reveal(try find("输入", in: reopenedTable.textView))
        let reopened = try await waitForField("field2", in: reopenedTable)
        try check(reopened.isEditable, "the field did not become editable after unlock")
        try check(maximumDrift <= 2 && (try geometry(reopenedTable, section: 2).drift(from: lockedGeometry)) <= 2,
                  "reopening the saved exercise moved the viewport by \(maximumDrift) pt")
        try check(reopened.stringValue == "持续保存的练习答案" && storedTurns(store).count == 14,
                  "unlock discarded a saved practice value or its submitted turn")
        trace("PASS native editor → persisted draft → mock submission → field-local unlock, max frame displacement \(maximumDrift) pt")
        await controller.finishCleanup()

        // TextKit pumps a nested input loop during a real drag; leave it after async operations.
        let dragTable = try await center(2)
        let dragCell = try require(dragTable.textView as? AIReadingTextView, "unlocked table reader")
        let selection = try find("第2表文字", in: dragCell)
        dragTable.reveal(selection)
        let prior = try geometry(dragTable, section: 2)
        let bounds = try box(selection, in: dragCell)
        let localLeft = NSPoint(x: bounds.minX + 1, y: bounds.midY)
        let localRight = NSPoint(x: bounds.maxX - 1, y: bounds.midY)
        let left = dragCell.convert(localLeft, to: nil)
        let right = dragCell.convert(localRight, to: nil)
        NSApp.postEvent(try mouse(.leftMouseDragged, at: right, in: window), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseUp, at: right, in: window), atStart: false)
        dragCell.mouseDown(with: try mouse(.leftMouseDown, at: left, in: window))
        try check(dragCell.selectedRange() == selection && (try geometry(dragTable, section: 2).drift(from: prior)) <= 2,
                  "native drag selected \(dragCell.selectedRange()) instead of \(selection) or displaced prose")
        trace("PASS native pointer drag selects the normal cell phrase")
    }

    #if !READER_BASELINE
    static func railEvidence(_ vertical: AIReadingScrollbar, outer: NSScrollView,
                             formula: AIReadingFormulaScrollView, table: AIReadingTable,
                             window: NSWindow) async throws -> [String: Any] {
        let horizontal = try require(formula.horizontalScroller as? AIReadingScrollbar, "formula scrollbar")
        let tableBar = try require(table.horizontalScroller as? AIReadingScrollbar, "table scrollbar")
        let innerRegion = outer.contentView.bounds.origin
        try check(vertical.bounds.width == 14 && horizontal.bounds.height == 12 && tableBar.bounds.height == 12,
                  "scroll rail cross-axis thickness: \(vertical.bounds.width), \(horizontal.bounds.height), \(tableBar.bounds.height)")
        func point(_ rail: NSScroller, _ part: NSScroller.Part) -> NSPoint {
            let box = rail.rect(for: part)
            return NSPoint(x: box.midX, y: box.midY)
        }
        func sample(_ rail: AIReadingScrollbar, _ part: NSScroller.Part, dark: Bool) throws -> [Int] {
            let w = max(1, Int(ceil(rail.bounds.width))), h = max(1, Int(ceil(rail.bounds.height)))
            let colorSpace = try require(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
            let context = try require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "test color context")
            context.setFillColor(Palette(dark: dark).editor.cgColor)
            context.fill(rail.bounds)
            let old = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            rail.draw(rail.bounds)
            NSGraphicsContext.current = old
            let p = point(rail, part), bytes = try require(context.data, "test samples").assumingMemoryBound(to: UInt8.self)
            let row = h - 1 - max(0, min(h - 1, Int(p.y)))
            let offset = 4 * (max(0, min(w - 1, Int(p.x))) + w * row)
            return (0..<3).map { Int(bytes[offset + $0]) }
        }
        func rgb(_ actual: [Int], _ expected: [Int], _ state: String) throws {
            try check(zip(actual, expected).allSatisfy { abs($0 - $1) <= 2 }, "\(state) painted \(actual), expected \(expected)")
        }
        func set(_ origin: NSPoint, _ owner: NSScrollView) {
            let clip = owner.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            owner.reflectScrolledClipView(clip)
        }
        func click(_ rail: AIReadingScrollbar, _ part: NSScroller.Part, hold: Double = 0.025) throws {
            let p = rail.convert(point(rail, part), to: nil)
            try check(rail.testPart(p) == part, "test press did not hit \(part)")
            let press = try mouse(.leftMouseDown, at: p, in: window)
            let releaseTimer = Timer(timeInterval: hold, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let release = try? mouse(.leftMouseUp, at: p, in: window) { NSApp.postEvent(release, atStart: false) }
                }
            }
            RunLoop.main.add(releaseTimer, forMode: .eventTracking)
            rail.mouseDown(with: press)
            releaseTimer.invalidate()
        }
        try await Task.sleep(for: .milliseconds(560))
        var runs: [[String: Any]] = []
        for dark in [true, false] {
            vertical.applyTheme(dark: dark)
            vertical.mouseExited(with: try mouse(.mouseMoved, at: .zero, in: window))
            let idle = try sample(vertical, .knob, dark: dark)
            let part: NSScroller.Part = vertical.rect(for: .incrementPage).height > 30 ? .incrementPage : .decrementPage
            let track = try sample(vertical, part, dark: dark)
            let thumb = vertical.convert(point(vertical, .knob), to: nil)
            vertical.mouseMoved(with: try mouse(.mouseMoved, at: thumb, in: window))
            let hover = try sample(vertical, .knob, dark: dark)
            let start = outer.contentView.bounds.minY
            try click(vertical, part)
            let distance = outer.contentView.bounds.minY - start
            try check(abs(abs(distance) - outer.contentSize.height) <= 1, "track click scrolled \(distance), not one viewport")
            let during = try sample(vertical, .knob, dark: dark)
            try await Task.sleep(for: .milliseconds(375))
            let before = vertical.hasScrollHighlight
            try await Task.sleep(for: .milliseconds(175))
            let after = vertical.hasScrollHighlight
            try check(before && !after, "scroll did not relinquish activity around 500 ms")
            try rgb(track, dark ? [49,42,42] : [245,247,248], "track")
            try rgb(idle, dark ? [118,98,65] : [51,130,223], "idle")
            try rgb(hover, dark ? [161,140,106] : [77,131,197], "hover")
            try rgb(during, dark ? [199,164,92] : [108,164,230], "active")
            runs.append(["dark": dark, "idle": idle, "track": track, "hover": hover, "active": during,
                         "pageDelta": distance, "activeAt375": before, "activeAt550": after])
        }
        set(.zero, outer)
        try await Task.sleep(for: .milliseconds(550))
        let repeatStart = outer.contentView.bounds.minY
        try click(vertical, .incrementPage, hold: 0.9)
        let held = outer.contentView.bounds.minY - repeatStart
        try check(held > outer.contentSize.height * 1.8, "holding track did not repeat: \(held)")
        // Remount the exact scroll position that contained the formula before paging.
        set(innerRegion, outer)
        let document = try require(outer.documentView, "reading document")
        func visibleFormula() -> AIReadingFormulaScrollView? {
            views(document).compactMap { $0 as? AIReadingFormulaScrollView }.first
        }
        try await until("remounted formula scrollbar") { visibleFormula() != nil }
        let formula = try require(visibleFormula(), "remounted formula scroll view")
        let inner = try require(formula.horizontalScroller as? AIReadingScrollbar, "remounted formula scrollbar")
        try await Task.sleep(for: .milliseconds(550))
        let y = outer.contentView.bounds.minY
        set(.zero, formula)
        let gesture = try require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
            wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0), "missing discrete wheel input")
        gesture.flags = .maskShift
        let routed = formula.scrollFormula(with: try require(NSEvent(cgEvent: gesture), "missing native wheel"))
        let x = formula.contentView.bounds.minX
        try check(routed && abs(x - 48) <= 1 && inner.hasScrollHighlight && !vertical.hasScrollHighlight
                  && y == outer.contentView.bounds.minY,
                  "formula scroll: routed \(routed), x \(x), inner active \(inner.hasScrollHighlight), outer active \(vertical.hasScrollHighlight), y \(y) → \(outer.contentView.bounds.minY)")
        return ["verticalWidth": vertical.bounds.width, "horizontalHeight": horizontal.bounds.height,
                "tableHeight": tableBar.bounds.height, "heldDelta": held, "paint": runs]
    }
    #endif

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    static func trace(_ text: String) { fputs(text + "\n", stderr) }

    static func storedTurns(_ url: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: url),
              let book = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let conversations = book["Conversations"] as? [[String: Any]],
              let root = conversations.first(where: { $0["Id"] as? String == "root" }) else { return [] }
        return root["Turns"] as? [[String: Any]] ?? []
    }

    static func fieldSource(in reader: NSTextView, field: NSTextField) throws -> NSRange {
        let control = try require(views(reader).compactMap { $0 as? AIPracticeControl }.first {
            field.isDescendant(of: $0)
        }, "input attachment")
        let point = reader.convert(NSPoint(x: control.bounds.minX + 1, y: control.bounds.midY), from: control)
        return NSRange(location: reader.characterIndexForInsertion(at: point), length: 1)
    }

    static func attributeLink(in reader: NSTextView, with prefix: String) throws -> (href: String, range: NSRange) {
        let data = try require(reader.textStorage, "table text storage")
        var result: (String, NSRange)?
        data.enumerateAttribute(.link, in: NSRange(location: 0, length: data.length)) { value, range, stop in
            if let href = value as? String, href.hasPrefix(prefix) { result = (href, range); stop.pointee = true }
        }
        return try require(result, prefix)
    }

    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "local AppKit pointer event")
    }

    static func box(_ text: String, in reader: NSTextView) throws -> NSRect {
        try box(find(text, in: reader), in: reader)
    }

    static func box(_ range: NSRange, in reader: NSTextView) throws -> NSRect {
        let layout = try require(reader.layoutManager, "TextKit layout")
        let container = try require(reader.textContainer, "TextKit container")
        layout.ensureLayout(forCharacterRange: range)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let result = layout.boundingRect(forGlyphRange: glyphs, in: container)
        return result.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }

    static func find(_ text: String, in reader: NSTextView) throws -> NSRange {
        let range = (reader.string as NSString).range(of: text)
        try check(range.location != NSNotFound, "reader did not render \(text)")
        return range
    }

    static func tables(in reader: NSView) -> [AIReadingTable] {
        reader.subviews.compactMap { $0 as? AIReadingTable }.sorted { $0.frame.minY < $1.frame.minY }
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }

    static func mixedGeometry(in table: AIReadingTable) throws -> [String: Any] {
        let text = table.textView
        let storage = try require(text.textStorage, "practice table storage")
        let layout = try require(text.layoutManager, "practice table layout")
        let container = try require(text.textContainer, "practice text container")
        layout.ensureLayout(for: container)
        var widths: [CGFloat] = []
        var header: [CGFloat] = []
        var link: [[String: Any]] = []
        var formula: [CGFloat] = []
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, let block = style.textBlocks.first as? NSTextTableBlock else { return }
            if block.startingRow == 0 {
                widths.append(block.value(for: .width) + block.width(for: .padding, edge: .minX)
                              + block.width(for: .padding, edge: .maxX))
            }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let first = layout.location(forGlyphAt: glyphs.location)
            let frame = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            if block.startingRow == 0, block.startingColumn == 0 {
                header = [frame.minX + first.x, frame.minY, frame.minY + first.y]
            } else if block.startingRow == 1, block.startingColumn == 1,
                      let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment {
                let bottom = frame.minY + first.y
                formula = [frame.minX + first.x, bottom - attachment.bounds.height, attachment.bounds.width,
                           attachment.bounds.height, bottom + attachment.bounds.minY]
            } else if block.startingRow == 1, block.startingColumn == 2 {
                layout.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, line, _ in
                    let portion = NSIntersectionRange(line, glyphs)
                    let characters = layout.characterRange(forGlyphRange: portion, actualGlyphRange: nil)
                    let lineText = (storage.string as NSString).substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !lineText.isEmpty {
                        let p = layout.location(forGlyphAt: portion.location)
                        link.append(["text": lineText, "position": [frame.minX + p.x, frame.minY, frame.minY + p.y]])
                    }
                }
            }
        }
        let control = try require(views(text).compactMap { $0 as? AIPracticeControl }.first, "practice field host")
        // At the resize threshold the overlay has not yet been placed again.
        // Capture its current frame as well as the bounds of the text layout.
        let field = text.convert(control.bounds, from: control)
        return ["viewport": table.contentView.bounds.width, "document": table.documentWidth, "height": text.bounds.height,
                "totalHeight": table.preferredHeight, "widths": widths, "header": header, "link": link, "formula": formula,
                "field": [field.minX, field.minY, field.width, field.height]]
    }

    static func waitForField(_ label: String, in table: AIReadingTable) async throws -> NSTextField {
        let field = { views(table).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == label } }
        try await until(label) { field() != nil }
        return try require(field(), label)
    }

    static func inlinePracticeLayout(in reader: AIReadingTextView, outer: NSScrollView, pane: AIWorkspaceView,
                                     window: NSWindow, composer: NSTextView, directory: URL) async throws -> [[String: Any]] {
        let layout = try require(reader.layoutManager, "inline exercise layout")
        let storage = try require(reader.textStorage, "inline exercise text")
        let container = try require(reader.textContainer, "inline exercise container")
        func formulas() -> [(AIFormulaGroup, NSRange, NSTextAttachment)] {
            var values: [(AIFormulaGroup, NSRange, NSTextAttachment)] = []
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let group = value as? AIFormulaGroup,
                   let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                   group.isResolved, attachment.image != nil { values.append((group, range, attachment)) }
            }
            return values
        }
        try await until("all three inline formula assets are resolved") { formulas().count == 3 }
        pane.showNotice("")
        func panel(_ rect: NSRect, in view: NSView) -> [CGFloat] {
            let box = pane.convert(rect, from: view)
            return [box.minX, pane.isFlipped ? box.minY : pane.bounds.height - box.maxY, box.width, box.height]
        }
        var frames: [[String: Any]] = []
        for width in [CGFloat(876), 479, 876] {
            let heapBefore = heap(), start = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 727))
            pane.layoutSubtreeIfNeeded()
            outer.contentView.scroll(to: .zero)
            outer.reflectScrolledClipView(outer.contentView)
            layout.ensureLayout(for: container)
            let dispatch = milliseconds(since: start)
            try await Task.sleep(for: .milliseconds(180))
            let settled = milliseconds(since: start), bytes = heap() - heapBefore
            let text = storage.string as NSString
            let origin = reader.textContainerOrigin
            var lines: [[String: Any]] = []
            let scope = NSRange(location: 0, length: storage.length)
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: scope, actualCharacterRange: nil)) { line, used, _, glyphs, _ in
                let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let baseline = line.minY + origin.y + layout.location(forGlyphAt: glyphs.location).y
                lines.append(["text": text.substring(with: chars).trimmingCharacters(in: .newlines),
                              "baseline": panel(NSRect(x: 0, y: baseline, width: 0, height: 0), in: reader)[1],
                              "frame": panel(line.offsetBy(dx: origin.x, dy: origin.y), in: reader),
                              "inkRange": panel(used.offsetBy(dx: origin.x, dy: origin.y), in: reader)])
            }
            let boxes = formulas().map { group, range, attachment -> [String: Any] in
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let location = layout.location(forGlyphAt: glyph)
                let baseline = line.minY + origin.y + location.y + attachment.bounds.minY
                let frame = NSRect(x: line.minX + origin.x + location.x, y: baseline - attachment.bounds.maxY,
                                   width: attachment.bounds.width, height: attachment.bounds.height)
                return ["tex": group.specification.source, "frame": panel(frame, in: reader),
                        "baseline": panel(NSRect(x: frame.minX, y: baseline, width: 0, height: 0), in: reader)[1]]
            }
            let controls = views(reader).compactMap { item -> [String: Any]? in
                guard !item.isHiddenOrHasHiddenAncestor else { return nil }
                if let button = item as? AIPracticeChoice {
                    return ["title": button.title, "frame": panel(button.bounds, in: button), "checked": button.state == .on]
                }
                if let button = item as? AIPracticeFileButton {
                    return ["title": button.accessibilityLabel() ?? button.title, "frame": panel(button.bounds, in: button)]
                }
                if let field = item as? NSTextField, field.accessibilityLabel() == "answer" {
                    return ["title": "answer", "frame": panel(field.bounds, in: field), "value": field.stringValue]
                }
                return nil
            }
            try check(controls.count == 4 && controls.contains { $0["title"] as? String == "看推导" && $0["checked"] as? Bool == true } &&
                      controls.contains { $0["title"] as? String == "answer" && $0["value"] as? String == "已有答案" } &&
                      composer.string == "保留独立的下一条草稿", "mixed choices or composer draft were lost")
            frames.append(["width": pane.bounds.width, "viewport": panel(outer.contentView.bounds, in: outer.contentView),
                           "scroll": outer.contentView.bounds.minY, "lines": lines, "formulas": boxes, "controls": controls,
                           "dispatchMs": dispatch, "settledMs": settled, "netHeap": bytes])
        }
        let radio = try require(views(reader).compactMap { $0 as? AIPracticeChoice }.first { $0.title == "看推导" }, "inline radio")
        let answer = try require(views(reader).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "answer" },
                                 "inline answer")
        let file = try require(views(reader).compactMap { $0 as? AIPracticeFileButton }.first, "inline attachment")
        func focusName() -> String {
            let view = window.firstResponder as? NSView
            if let editor = answer.currentEditor(), view === editor { return "answer" }
            if view === reader { return "reader" }
            if let choice = view as? AIPracticeChoice { return choice.title }
            if view === file { return "file" }
            return view?.accessibilityIdentifier() ?? view?.accessibilityLabel() ?? ""
        }
        func traverse(from view: NSView, backward: Bool) throws -> [String] {
            try check(window.makeFirstResponder(view), "could not focus inline practice control")
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: backward ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: backward ? "\u{19}" : "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48),
                "inline practice tab")
            return (0..<4).map { _ in window.sendEvent(event); return focusName() }
        }
        window.setContentSize(NSSize(width: 479, height: 727))
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let forward = try traverse(from: radio, backward: false)
        let backward = try traverse(from: file, backward: true)
        try check(forward == ["answer", "勾选确认", "file", "TeXeed.AI.ReplyTimestamp"] &&
                  backward == ["勾选确认", "answer", "看推导", "reader"], "inline practice traversal differs: \(forward), \(backward)")
        frames[1]["forwardTab"] = forward
        frames[1]["backwardTab"] = backward
        if CommandLine.arguments.contains("--capture-practice-layout") {
            let text = storage.string as NSString
            let opening = text.range(of: "开头标记。")
            let closing = text.range(of: "收尾标记。")
            let scope = NSRange(location: opening.location, length: closing.upperBound - opening.location)
            let bounds = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: scope, actualCharacterRange: nil),
                                             in: container).offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            try reader.dataWithPDF(inside: bounds).write(to: directory.appendingPathComponent("inline-practice.pdf"))
        }
        return frames
    }

    static func practiceTurnLayout(in reader: AIReadingTextView, outer: NSScrollView, pane: AIWorkspaceView,
                                   directory: URL) async throws -> [String: Any] {
        try await until("first turn's practice table and multiline control are visible") {
            !tables(in: reader).isEmpty && views(reader).contains { $0 is AIPracticeMultiline }
        }
        let layout = try require(reader.layoutManager, "practice turn layout")
        let storage = try require(reader.textStorage, "practice turn storage")
        let text = storage.string as NSString
        let footer = text.range(of: "未记录 答复")
        try check(footer.location != NSNotFound, "practice turn footer is missing")
        let followingQuestion = text.range(of: "下一轮测试")
        try check(followingQuestion.location != NSNotFound, "the second practice question is missing")
        let rest = NSRange(location: followingQuestion.upperBound, length: text.length - followingQuestion.upperBound)
        var nextTable = NSRange(location: NSNotFound, length: 0)
        storage.enumerateAttribute(.texeedEmbeddedTable, in: rest) { table, range, stop in
            if table != nil { nextTable = range; stop.pointee = true }
        }
        try check(nextTable.location != NSNotFound, "the second practice table is missing")
        let firstTwoTurns = NSRange(location: 0, length: text.lineRange(for: nextTable).upperBound)
        layout.ensureLayout(forCharacterRange: firstTwoTurns)

        func panelRect(_ local: NSRect, in view: NSView) -> [CGFloat] {
            let rect = pane.convert(local, from: view)
            let y = pane.isFlipped ? rect.minY : pane.bounds.maxY - rect.maxY
            return [rect.minX, y, rect.width, rect.height]
        }
        func frame(_ view: NSView) -> [CGFloat] { panelRect(view.bounds, in: view) }
        let origin = reader.textContainerOrigin
        var lines: [[String: Any]] = []
        var timestampRuns: [String: Any] = [:]
        let glyphs = layout.glyphRange(forCharacterRange: firstTwoTurns, actualCharacterRange: nil)
        layout.enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, range, _ in
            let characters = layout.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            let style = storage.attribute(.paragraphStyle, at: characters.location, effectiveRange: nil) as? NSParagraphStyle
            let baseline = layout.location(forGlyphAt: range.location).y
            let anchor = line.offsetBy(dx: origin.x, dy: origin.y)
            let content = used.offsetBy(dx: origin.x, dy: origin.y)
            let label = text.substring(with: characters).trimmingCharacters(in: .newlines)
            lines.append([
                "text": label,
                "line": panelRect(anchor, in: reader),
                "used": panelRect(content, in: reader),
                "baselineY": panelRect(NSRect(x: anchor.minX, y: anchor.minY + baseline, width: 1, height: 0), in: reader)[1],
                "paragraphSpacing": [style?.paragraphSpacingBefore ?? 0, style?.paragraphSpacing ?? 0],
                "lineHeight": [style?.minimumLineHeight ?? 0, style?.maximumLineHeight ?? 0],
            ])
            if label.hasSuffix(" 发送") || label.hasSuffix(" 答复") {
                let timestamp = storage.attributedSubstring(from: NSRange(location: characters.location, length: label.utf16.count))
                let line = CTLineCreateWithAttributedString(timestamp)
                timestampRuns[label] = ["advance": CTLineGetTypographicBounds(line, nil, nil, nil),
                                        "runs": (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).map { run -> [String: Any] in
                    let attributes = CTRunGetAttributes(run) as NSDictionary
                    let font = attributes[kCTFontAttributeName] as? NSFont
                    var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
                    var advances = [CGSize](repeating: .zero, count: glyphs.count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
                    return ["font": font?.fontName ?? "", "size": font?.pointSize ?? 0,
                            "glyphs": glyphs, "advances": advances.map(\.width)]
                }]
            }
        }
        let table = try require(tables(in: reader).first, "native practice table")
        let multiple = try require(views(reader).compactMap { $0 as? AIPracticeMultiline }.first, "practice multiline host")
        let multipleScroll = try require(multiple.editor.enclosingScrollView, "practice multiline scroll")
        let ruler = try require(views(multiple).first {
            $0.accessibilityIdentifier() == "TeXeed.AIPracticeMultilineRuler"
        }, "practice multiline ruler")
        var frames = [
            "pane": frame(pane), "viewport": frame(outer.contentView),
            "table": frame(table), "tableClip": frame(table.contentView), "tableDocument": frame(table.textView),
            "multiline": frame(multiple), "multilineScroll": frame(multipleScroll),
            "multilineClip": frame(multipleScroll.contentView), "multilineRuler": frame(ruler),
        ]
        for node in views(reader) where !node.isHiddenOrHasHiddenAncestor {
            if let name = node.accessibilityLabel(), ["pre", "post", "table-text", "甲", "乙"].contains(name) {
                frames[name] = frame(node)
            } else if node.accessibilityLabel()?.hasPrefix("添加附件：") == true {
                frames["attachment"] = frame(node)
            }
        }
        if CommandLine.arguments.contains("--capture-practice-layout"),
           let image = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) {
            pane.cacheDisplay(in: pane.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("practice-layout.png"))
        }
        return ["lines": lines, "frames": frames, "documentY": outer.documentVisibleRect.minY, "timestamps": timestampRuns]
    }

    static func practiceNavigation(in reader: AIReadingTextView, outer: NSScrollView, window: NSWindow,
                                   pane: AIWorkspaceView, fullPanel: Bool, scenario: String,
                                   directory: URL) async throws -> [String: Any] {
        func name(_ view: NSView) -> String? {
            if view === reader { return "reader" }
            if view.accessibilityIdentifier() == "TeXeed.AI.ReplyTimestamp" { return "reply" }
            if view.accessibilityLabel()?.hasPrefix("添加附件：") == true { return "attachment" }
            return view.accessibilityLabel() ?? (view as? NSButton)?.title
        }
        func target(_ label: String) -> NSView? {
            views(reader).first { name($0) == label && !$0.isHiddenOrHasHiddenAncestor }
        }
        func fieldFocus(_ label: String) {
            if let field = target(label) { _ = window.makeFirstResponder(field) }
        }
        func panelFrame(_ view: NSView) -> [CGFloat] {
            let rect: NSRect
            if let other = view.window, other !== window {
                let screen = other.convertToScreen(view.convert(view.bounds, to: nil))
                rect = pane.convert(window.convertFromScreen(screen), from: nil)
            } else {
                rect = pane.convert(view.bounds, from: view)
            }
            let top = pane.isFlipped ? rect.minY : pane.bounds.maxY - rect.maxY
            return [rect.minX, top, rect.width, rect.height]
        }
        func visibleText() -> String {
            guard let layout = reader.layoutManager, let container = reader.textContainer, layout.numberOfGlyphs > 0 else {
                return ""
            }
            let origin = reader.textContainerOrigin
            let y = outer.documentVisibleRect.minY - origin.y
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: max(0, y)), in: container)
            guard glyph < layout.numberOfGlyphs else { return "" }
            var line = NSRange()
            let frame = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            if frame.maxY <= y, NSMaxRange(line) < layout.numberOfGlyphs {
                _ = layout.lineFragmentRect(forGlyphAt: NSMaxRange(line), effectiveRange: &line)
            }
            let characters = layout.characterRange(forGlyphRange: line, actualGlyphRange: nil)
            return (reader.string as NSString).substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func bodyInk() -> [[String: Any]] {
            guard let storage = reader.textStorage, let layout = reader.layoutManager else { return [] }
            let contents = storage.string as NSString
            let origin = reader.textContainerOrigin
            return [1, 2, 21, 22, 23, 24, 25, 26, 33, 34].compactMap { number in
                let phrase = "表前远距离段落 \(number)。仅用于隔离键盘测试。"
                let range = contents.range(of: phrase)
                guard range.location != NSNotFound else { return nil }
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let baseline = fragment.minY + origin.y + layout.location(forGlyphAt: glyph).y
                let ink = AIReadingTypography.inkBounds(for: storage.attributedSubstring(from: range))
                return ["paragraph": number, "line": [origin.y + fragment.minY, origin.y + fragment.maxY],
                        "ink": [baseline - ink.maxY, baseline - ink.minY], "baseline": baseline]
            }
        }
        func focusSample() -> [String: Any] {
            var responder = window.firstResponder as? NSView
            if let editor = responder as? NSTextView, editor.isFieldEditor { responder = editor.delegate as? NSView }
            let table = tables(in: reader).first
            let popup = NSApp.windows.first { $0.isVisible && $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlock" }
            var result: [String: Any] = [
                "focus": responder.flatMap(name) ?? "",
                "y": outer.documentVisibleRect.minY, "x": table?.documentVisibleRect.minX ?? 0,
                "tableMounted": table != nil, "popup": popup != nil,
                "commandFocused": (popup?.firstResponder as? NSButton)?.title == "解锁本轮题目",
            ]
            if let table {
                result["tableViewportWidth"] = table.documentVisibleRect.width
            }
            if fullPanel {
                result["viewport"] = panelFrame(outer.contentView)
                result["topText"] = visibleText()
                if let responder {
                    result["focusRect"] = panelFrame(responder)
                    if responder === reader {
                        let selected = reader.selectedRange().location
                        let contents = reader.string as NSString
                        if selected < contents.length {
                            result["focusedText"] = contents.substring(with: contents.lineRange(for: NSRange(location: selected, length: 0)))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
                if let popup {
                    if let canvas = popup.contentView, let body = views(canvas).first(where: {
                        $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlockSurface"
                    }) {
                        result["popupRect"] = panelFrame(body)
                    }
                    if let command = popup.firstResponder as? NSButton {
                        result["commandRect"] = panelFrame(command)
                    }
                }
            }
            if let responder, responder.isDescendant(of: reader) {
                let vertical = outer.documentVisibleRect
                let rect = reader.convert(responder.bounds, from: responder)
                result["verticalEdges"] = [rect.minY - vertical.minY, vertical.maxY - rect.maxY]
                if let table, responder.isDescendant(of: table) {
                    let horizontal = table.documentVisibleRect
                    let inner = table.textView.convert(responder.bounds, from: responder)
                    result["horizontalEdges"] = [inner.minX - horizontal.minX, horizontal.maxX - inner.maxX]
                }
            }
            return result
        }
        var dispatchMS: Double = 0
        func key(_ code: UInt16 = 48, backward: Bool = false, appDispatch: Bool = false,
                 afterDispatch: (() -> Void)? = nil) async throws -> [String: Any] {
            let flags: NSEvent.ModifierFlags = backward ? .shift : []
            let codepoint: UInt8 = code == 53 ? 27 : backward ? 25 : 9
            let character = switch code {
            case 123: String(UnicodeScalar(0xf702)!)
            case 124: String(UnicodeScalar(0xf703)!)
            default: String(UnicodeScalar(codepoint))
            }
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: code == 48 ? String(UnicodeScalar(9 as UInt8)) : character,
                isARepeat: false, keyCode: code), "practice navigation key event")
            let start = ContinuousClock.now
            if appDispatch { NSApp.sendEvent(event) } else { window.sendEvent(event) }
            dispatchMS += milliseconds(since: start)
            afterDispatch?()
            try await Task.sleep(for: .milliseconds(60))
            return focusSample()
        }

        let initialField = fullPanel && scenario == "locked" ? "table-text" : "pre"
        try await until("first field is mounted") { target(initialField) != nil }
        if fullPanel, scenario != "distant" {
            let clip = outer.contentView
            var bounds = clip.bounds
            let control = try require(target(initialField), "first practice field")
            let panelY = panelFrame(control)[1]
            let inset: CGFloat = scenario == "normal" ? 60 : 120
            bounds.origin.y += panelY - panelFrame(clip)[1] - inset
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            outer.reflectScrolledClipView(clip)
        }
        fieldFocus(initialField)
        let measuredHeap = heap()
        let measuredStart = ContinuousClock.now
        var result: [String: Any] = ["initial": focusSample()]
        if scenario == "locked" {
            result["open"] = try await key()
            result["escape"] = try await key(53, appDispatch: true)
            fieldFocus("table-text")
            result["reverse"] = try await key(backward: true)
        } else {
            result["leading"] = try await key(backward: true)
            fieldFocus("pre")
            var forward: [[String: Any]] = []
            var backward: [[String: Any]] = []
            forward.append(try await key())
            if CommandLine.arguments.contains("--practice-ink") {
                let clip = outer.documentVisibleRect
                result["firstTableFocusInk"] = ["clip": [clip.minY, clip.maxY], "paragraphs": bodyInk()]
                if let image = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) {
                    pane.cacheDisplay(in: pane.bounds, to: image)
                    try image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("practice-viewport.png"))
                }
            }
            for _ in 1..<7 { forward.append(try await key()) }
            if fullPanel && scenario == "normal" {
                var following: [[String: Any]] = []
                for _ in 0..<5 { following.append(try await key()) }
                result["afterReply"] = following
            }
            fieldFocus("post")
            for _ in 0..<6 { backward.append(try await key(backward: true)) }
            result["forward"] = forward
            result["backward"] = backward
            if scenario == "distant", let bottom = forward.first?["y"] as? CGFloat,
               let top = (backward.last?["verticalEdges"] as? [CGFloat])?.first,
               let offset = backward.last?["y"] as? CGFloat {
                func moveViewport(to y: CGFloat) async throws {
                    let clip = outer.contentView
                    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
                    clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y),
                                                                    size: clip.bounds.size)).origin)
                    outer.reflectScrolledClipView(clip)
                    try await Task.sleep(for: .milliseconds(60))
                }
                try await moveViewport(to: bottom - 15.5)
                result["bottomClippedBefore"] = focusSample()
                result["bottomClippedAfter"] = try await key()
                try await moveViewport(to: top + offset + 16.5)
                result["topClippedBefore"] = focusSample()
                result["topClippedAfter"] = try await key(backward: true)
            }
            if scenario == "normal" {
                fieldFocus("甲")
                if fullPanel {
                    result["beforeFirstLeft"] = focusSample()
                    result["firstLeft"] = try await key(123)
                    fieldFocus("甲")
                }
                let first = try await key(124)
                let second = try await key(123)
                fieldFocus("乙")
                let third = try await key(124)
                fieldFocus("attachment")
                let fourth = try await key(123)
                fieldFocus("attachment")
                let fifth = try await key(124)
                result["arrows"] = [first, second, third, fourth, fifth]
                if let table = tables(in: reader).first {
                    let revealX = table.documentVisibleRect.minX
                    table.scrollHorizontally(to: 350)
                    try await Task.sleep(for: .milliseconds(70))
                    result["leftClipped"] = try await key(backward: true)
                    fieldFocus("attachment")
                    table.scrollHorizontally(to: revealX - 26)
                    try await Task.sleep(for: .milliseconds(70))
                    result["rightClippedBefore"] = focusSample()
                    result["rightClippedAfter"] = try await key()
                    table.scrollHorizontally(to: 0)
                    try await Task.sleep(for: .milliseconds(70))
                }
                fieldFocus("table-text")
                (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 2, length: 0))
                _ = try await key(123)
                let leftCaret = (window.firstResponder as? NSTextView)?.selectedRange().location ?? -1
                _ = try await key(124)
                result["caret"] = [2, leftCaret, (window.firstResponder as? NSTextView)?.selectedRange().location ?? -1]
                result["checked"] = views(reader).compactMap { $0 as? AIPracticeChoice }.filter { $0.state == .on }.map { $0.title }
            }
        }
        let visible = views(outer).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        result["metrics"] = ["dispatchMilliseconds": dispatchMS, "settledMilliseconds": milliseconds(since: measuredStart),
                              "netHeapBytes": heap() - measuredHeap, "visibleViews": visible.count,
                              "visibleControls": visible.filter { $0 is NSControl }.count]
        if fullPanel, scenario == "normal", let table = tables(in: reader).first {
            let layout = try require(table.textView.layoutManager, "focus table layout")
            let storage = try require(table.textView.textStorage, "focus table storage")
            let container = try require(table.textView.textContainer, "focus table text container")
            layout.ensureLayout(for: container)
            var columns: [[CGFloat]] = []
            storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let style = value as? NSParagraphStyle, let cell = style.textBlocks.first as? NSTextTableBlock,
                      cell.startingRow == 0 else { return }
                let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
                let leading = cell.width(for: .padding, edge: .minX)
                let trailing = cell.width(for: .padding, edge: .maxX)
                columns.append([line.minX - leading, cell.value(for: .width) + leading + trailing])
            }
            result["table"] = ["outer": panelFrame(table), "clip": panelFrame(table.contentView),
                               "documentWidth": table.documentWidth, "documentHeight": table.textView.frame.height,
                               "columns": columns, "rail": table.horizontalScroller.map(panelFrame) ?? [],
                               "readerOffset": outer.documentVisibleRect.minY]
            if CommandLine.arguments.contains("--practice-table-tabs"), let focusWindow = window as? ReaderFocusWindow {
                let end = try require((result["rightClippedAfter"] as? [String: Any])?["x"] as? CGFloat, "far offset")
                func traceTab(to name: String, backward: Bool = false) async throws -> [String: Any] {
                    let before = focusSample()
                    var focused: [String: Any] = [:]
                    var origin: [String: Any] = [:]
                    focusWindow.didChangeResponder = {
                        let sample = focusSample()
                        if sample["focus"] as? String == name, focused.isEmpty { focused = sample }
                    }
                    defer { focusWindow.didChangeResponder = nil }
                    let settled = try await key(backward: backward) { origin = focusSample() }
                    return ["before": before, "focused": focused, "origin": origin, "settled": settled]
                }
                var transitions: [[String: Any]] = []
                for offset in [CGFloat(100), 200, 350, end - 26, end] {
                    table.scrollHorizontally(to: 0)
                    try await Task.sleep(for: .milliseconds(55))
                    fieldFocus("attachment")
                    table.scrollHorizontally(to: offset)
                    transitions.append(try await traceTab(to: "far"))
                }
                table.scrollHorizontally(to: 200)
                result["reverseTabTransition"] = try await traceTab(to: "attachment", backward: true)
                table.scrollHorizontally(to: 0)
                try await Task.sleep(for: .milliseconds(55))
                fieldFocus("attachment")
                table.scrollHorizontally(to: 200)
                let interrupted = try await key { table.scrollHorizontally(to: 160) }
                result["tabTransitions"] = transitions
                result["tabInterruptedByScroll"] = interrupted
                if CommandLine.arguments.contains("--practice-table-display") {
                    let rail = try require(table.horizontalScroller, "captured table rail")
                    let capture = try await TableDisplayCapture.start(window: window, table: table, rail: rail)
                    let offsets = [CGFloat(0), 100, 200, 350, end - 26, end]
                    var fingerprints: [CGFloat: UInt64] = [:]
                    var calibration: [[String: Any]] = []
                    for offset in offsets {
                        let start = TableDisplayCapture.hostTime
                        table.scrollHorizontally(to: offset)
                        window.displayIfNeeded()
                        try await Task.sleep(for: .milliseconds(180))
                        let visible = capture.frames(from: start, until: TableDisplayCapture.hostTime)
                        let frame = try require(visible.last, "display calibration at X=\(offset)")
                        calibration.append(["offset": table.documentVisibleRect.minX, "frames": visible.count,
                                            "fingerprint": String(frame.fingerprint, radix: 16)])
                        fingerprints[offset] = frame.fingerprint
                    }
                    let atOrigin = try require(fingerprints[0], "fingerprint for the left edge")
                    let atTarget = try require(fingerprints[end], "fingerprint for the target")
                    let unambiguous = atOrigin != atTarget &&
                        offsets.dropFirst().dropLast().allSatisfy { fingerprints[$0] != atOrigin && fingerprints[$0] != atTarget }
                    try check(unambiguous, "Displayed rail endpoints were not distinguishable: \(calibration)")
                    var displayTransitions: [[String: Any]] = []
                    for offset in offsets.dropFirst() {
                        table.scrollHorizontally(to: 0)
                        try await Task.sleep(for: .milliseconds(70))
                        fieldFocus("attachment")
                        table.scrollHorizontally(to: offset)
                        window.displayIfNeeded()
                        try await Task.sleep(for: .milliseconds(120))
                        let start = TableDisplayCapture.hostTime
                        var origin: [String: Any] = [:]
                        let settled = try await key { origin = focusSample() }
                        try await Task.sleep(for: .milliseconds(130))
                        let frames = capture.frames(from: start, until: TableDisplayCapture.hostTime)
                        displayTransitions.append(["start": offset, "origin": origin, "settled": settled, "frames": frames.map { frame in
                            let offset = frame.fingerprint == atOrigin ? 0 : frame.fingerprint == atTarget ? end : nil
                            return ["afterKeyMs": (frame.displayTime - start) * 1_000,
                                    "offset": offset as Any? ?? NSNull(), "fingerprint": String(frame.fingerprint, radix: 16)]
                        }])
                    }
                    try await capture.stop()
                    result["displayCalibration"] = calibration
                    result["displayTransitions"] = displayTransitions
                }
            }
        }
        return result
    }

    static func gradeGeometry(in table: AIReadingTable, field: NSTextField) throws -> [String: Any] {
        let host = try require(views(table).compactMap { $0 as? AIPracticeControl }.first { field.isDescendant(of: $0) },
                               "answer field container")
        func frame(_ view: NSView) -> [CGFloat] {
            let rect = table.textView.convert(view.bounds, from: view)
            return [rect.minX, rect.minY, rect.width, rect.height]
        }
        var record: [String: Any] = ["input": frame(field), "editable": field.isEditable, "value": field.stringValue,
                                     "help": field.accessibilityHelp() ?? ""]
        if let mark = views(host).compactMap({ $0 as? NSTextField }).first(where: {
            $0 !== field && !$0.isHiddenOrHasHiddenAncestor
        }) {
            record["symbol"] = mark.stringValue
            record["mark"] = frame(mark)
            record["markBaseline"] = frame(mark)[1] + mark.firstBaselineOffsetFromTop
            record["font"] = mark.font?.fontName
            record["tooltip"] = mark.toolTip
        }
        return record
    }

    static func click(_ button: NSButton) throws {
        let action = try require(button.action, "button selector")
        try check(NSApp.sendAction(action, to: button.target, from: button), "click did not dispatch")
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("missing " + name) }
        return value
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(7))
        while !condition() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        try check(condition(), "timed out: " + label)
    }
}
