import AppKit
import CoreText

@MainActor private final class ResizeTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor final class ResizeWheelProbeOuter: NSScrollView {
    struct Record {
        let phase, momentumPhase: NSEvent.Phase
    }

    private(set) var wheelEvents: [Record] = []

    func prepareWheelLog() { wheelEvents.reserveCapacity(12) }

    override func scrollWheel(with event: NSEvent) {
        wheelEvents.append(.init(phase: event.phase, momentumPhase: event.momentumPhase))
        super.scrollWheel(with: event)
    }
}

@main @MainActor
private struct AIResizeProbe {
    static let parentPrompt = "请解释长行内公式并附宽表。"
    static let childPrompt = "为什么加法式能在这里续排？"
    static let childAnswer = "这个选区仍是一条完整公式。"
    static let comment = "为什么折行？"
    static let ring = #"$R_p=\mathbb{Z}_p[X]/(X^N+1)$"#
    static let sum = "$z=A_1+A_2+A_3+A_4+A_5+A_6+A_7+A_8+A_9$"
    static let prefix = "结果属于"
    static let suffix = "对多项式向量或矩阵舍入时"
    static let anchorAfterTable = "表格之后的正文锚点。"
    static let formulaSource = NSAttributedString.Key("TeXeed.FormulaSource")

    struct Piece {
        let range: NSRange
        let bounds: NSRect
        let line: CGRect
    }

    struct Metric: Codable {
        let operation: String
        let windowWidth, readerWidth: CGFloat
        let milliseconds: Double
        let synchronousMilliseconds: Double?
        let netHeapBytes, visibleViews, controls, ringLines, sumLines: Int
        let ringLanes, sumLanes: [[Double]]
        let tableViewport, tableContent, tableOffset: Double?
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() async {
        do { try await run() }
        catch { log("FAIL: " + error.localizedDescription); Darwin.exit(1) }
    }

    private static func run() async throws {
        let paths = CommandLine.arguments
        let root = paths[1], parentID = paths[2]
        let reopening = paths.contains("--reopen")
        let historical = paths.contains("--baseline")
        let measureOnly = paths.contains("--measure")
        let fixedMiddle = Double(ProcessInfo.processInfo.environment["TEXEED_RESIZE_MIDDLE"] ?? "").map { CGFloat($0) }
        let matchedWidths = ProcessInfo.processInfo.environment["TEXEED_RESIZE_MATCHED_READER_WIDTHS"] == "1"
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let useLight = ProcessInfo.processInfo.environment["TEXEED_RESIZE_APPEARANCE"] == "light"
        app.appearance = NSAppearance(named: useLight ? .aqua : .darkAqua)
        let window = ResizeTestWindow(contentRect: NSRect(x: -2500, y: 70, width: 950, height: 750),
                                      styleMask: [.resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 180, height: 360)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        let owner = AIWorkspaceController(view: pane, window: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        pane.layoutSubtreeIfNeeded()
        let reader = try getView("AI 回答阅读区", inside: pane)
        let composer = try getView("AI 对话输入", inside: pane)
        let outer = try unwrap(reader.enclosingScrollView, "The transcript has no outer scroll view")
        resizeReader(to: 922, window, pane, reader)
        let start = ContinuousClock.now, openingHeap = heap()
        owner.show(root: root)

        if reopening {
            try await until("The fresh process did not reopen the child") { reader.string.contains(childAnswer) }
            let state = try await notebook(root)
            try verifyChild(in: state, parent: parentID)
            if matchedWidths { resizeReader(to: 282, window, pane, reader) }
            else { resize(228, window, pane, reader) }
            try await settle(pane, reader)
            try clickLink("texeed-reference:", in: reader, pane: pane)
            try await assertReturn(reader, root: root, parent: parentID)
            try snapshot(pane, root: root, name: "reopened-return.png")
            log("PASS reopened child returns to the current wrapped original formula")
            let continuation = try lastContinuation(of: sum, reader)
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            // TextKit's synthetic drag pumps a nested AppKit event loop. Keep it
            // last so the rest of the workflow uses normal asynchronous events.
            try selectByDrag(continuation, reader: reader, window: window)
            try atomicSelection(of: sum, reader)
            log("PASS dragging a reopened continuation selects and copies all of its formula")
            return
        }

        try await send(parentPrompt, composer: composer, window: window, pane: pane)
        try await until("The parent native answer or formula assets did not finish") {
            await ready(in: reader, pane: pane, historical: historical)
        }
        if paths.contains("--table-wheel") {
            resizeReader(to: 510, window, pane, reader)
            try await checkTableWheel(window: window, pane: pane, reader: reader, outer: outer, root: root,
                                      checkingCurrent: !paths.contains("--allow-old-table-wheel"))
            return
        }
        if matchedWidths { try requireReaderWidth(922, reader) }
        var samples = [measure("open", since: start, heapBefore: openingHeap, window: window, pane: pane, reader: reader)]
        let original = pieces(of: ring, reader)
        let first = try unwrap(original.first, "The rendered ring left no TextKit formula attachments")
        // The original WPF fixture uses the prose advance and 60% of the intact
        // formula width so the intermediate size exercises the remaining line.
        let middle = fixedMiddle ?? ceil(window.contentView!.bounds.width
            - effectiveWidth(of: reader) + first.bounds.minX - readingLeft(at: first.range.location, in: reader)
            + original.reduce(0) { $0 + $1.bounds.width } * 0.60)
        if !historical {
            try check(lineCount(original) == 1, "The 950 pt window split the initial ring")
            try verifyReadingFonts(in: reader)
            try unbrokenGroups(reader)
        }
        if !measureOnly, !historical { try snapshot(pane, root: root, name: "macro-wide.png") }

        for (op, windowWidth, readerWidth) in [("line-end", middle, 510.0), ("narrow", 228.0, 282.0),
                                                          ("wide-again", window.contentView!.bounds.width, 922.0)] {
            let before = ContinuousClock.now, bytes = heap()
            if matchedWidths { resizeReader(to: readerWidth, window, pane, reader) }
            else { resize(windowWidth, window, pane, reader) }
            let synchronous = millisecondsSince(before)
            try await settle(pane, reader)
            if matchedWidths { try requireReaderWidth(readerWidth, reader) }
            samples.append(measure(op, since: before, heapBefore: bytes, window: window, pane: pane, reader: reader,
                                   synchronous: synchronous))
            if historical { continue }
            let glyphs = pieces(of: ring, reader)
            switch op {
            case "line-end":
                try check(lineCount(glyphs) >= 2, "The middle width did not continue the ring onto a second line")
                if abs(effectiveWidth(of: reader) - 510) < 0.5 {
                    try verifyMatchedFormulaLayout(in: reader, ringPieces: glyphs, sumCounts: [9, 1], ringStart: 400.25)
                }
                let prose = try find(prefix, in: reader)
                let left = try find("对多项式舍入时", in: reader)
                try check(abs(glyphs[0].line.minY - prose.line.minY) < 1.5,
                          "The first formula piece did not fill the end of its preceding prose line")
                let continuation = try unwrap(glyphs.first { $0.line.minY > glyphs[0].line.minY + 4 }, "Missing continuing formula")
                try check(abs(continuation.bounds.minX - left.bounds.minX) < 10,
                          "Continuation starts at \(continuation.bounds.minX), prose at \(left.bounds.minX)")
            case "narrow":
                let long = pieces(of: sum, reader)
                let actual = window.contentView?.bounds.width ?? 0
                try check(lineCount(long) >= (actual <= 232 ? 3 : 2), "The long sum did not wrap at the measured narrow width \(actual) pt")
                if abs(effectiveWidth(of: reader) - 282) < 0.5 {
                    try verifyMatchedFormulaLayout(in: reader, ringPieces: glyphs, sumCounts: [4, 6], ringStart: 130.25)
                }
                let firstSum = try unwrap(long.first, "Missing first long-sum fragment")
                let edge = readingLeft(at: firstSum.range.location, in: reader) + effectiveWidth(of: reader)
                try check(long.allSatisfy { $0.bounds.maxX <= edge + 2 }, "A sum attachment crosses reading edge \(edge)")
                try unbrokenGroups(reader)
            default:
                try check(lineCount(glyphs) == 1, "Widening left stale formula line breaks")
                try check(abs(glyphs.reduce(0) { $0 + $1.bounds.width } - original.reduce(0) { $0 + $1.bounds.width }) < 2,
                          "Widening changed the formula's glyph width")
            }
            if !measureOnly { try snapshot(pane, root: root, name: "macro-\(op).png") }
        }
        let out = URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("geometry.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(samples).write(to: out)
        for sample in samples {
            log("METRIC \(sample.operation) window=\(sample.windowWidth) reader=\(sample.readerWidth) ring=\(sample.ringLines) sum=\(sample.sumLines) ms=\(sample.milliseconds) views=\(sample.visibleViews) controls=\(sample.controls)")
        }
        if measureOnly || historical { return }

        let interactionWidth = matchedWidths ? window.contentView!.bounds.width + 510 - effectiveWidth(of: reader) : middle
        try await checkTable(window: window, pane: pane, reader: reader, outer: outer, root: root, middle: interactionWidth)
        resize(interactionWidth, window, pane, reader)
        try await settle(pane, reader)
        let continuation = try lastContinuation(of: ring, reader)
        reader.scrollRangeToVisible(continuation.range)
        for piece in pieces(of: ring, reader) {
            reader.scrollRangeToVisible(piece.range)
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            _ = contextMenu(at: piece, reader: reader, window: window)
            try atomicSelection(of: ring, reader)
        }
        reader.scrollRangeToVisible(continuation.range)
        let leading = try find("对多项式舍入时", in: reader).range
        let trailing = try find(suffix, in: reader).range
        let mixed = NSUnionRange(leading, trailing)
        reader.setSelectedRange(mixed)
        _ = contextMenu(at: continuation, reader: reader, window: window)
        try check(NSEqualRanges(reader.selectedRange(), mixed), "Right-clicking an already selected formula discarded adjacent prose")
        #if !TEXEED_RESIZE_BASELINE
        let mixedCopy = (reader as? AIReadingTextView)?.formattedSelectionForClipboard()
        try check(mixedCopy?.contains(suffix) == true && mixedCopy?.components(separatedBy: ring).count == 2,
                  "Mixed prose/formula copy lost or duplicated the complete formula")
        #endif

        if matchedWidths { resizeReader(to: 282, window, pane, reader) }
        else { resize(228, window, pane, reader) }
        try await settle(pane, reader)
        for piece in pieces(of: sum, reader) {
            reader.scrollRangeToVisible(piece.range)
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            _ = contextMenu(at: piece, reader: reader, window: window)
            try atomicSelection(of: sum, reader)
        }
        let selectedSum = try lastContinuation(of: sum, reader)
        reader.scrollRangeToVisible(selectedSum.range)
        log("PASS right-clicking each ring or sum fragment highlights and copies that one complete original TeX formula")

        insertDraft("未发送的草稿", composer: composer, window: window)
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        try choose("批注到当前会话", in: contextMenu(at: selectedSum, reader: reader, window: window))
        try await enterComment()
        try await until("Saved annotation lost its full formula or changed the draft") {
            let model = try await notebook(root)
            let parent = try conversation(model, id: parentID)
            return composer.string == "未发送的草稿" && parent.references.contains {
                $0.text == comment && $0.answerAnchor?.quote == sum && $0.answerAnchor?.previewKind == "formula"
            }
        }
        try await send("", composer: composer, window: window, pane: pane)
        try await until("The local model did not receive one saved formula comment") {
            let parent = try conversation(await notebook(root), id: parentID)
            return parent.turns.last?.references.contains { $0.answerAnchor?.quote == sum && $0.text == comment } == true
                && parent.turns.last?.incomplete == false
        }
        let piece = try lastContinuation(of: sum, reader)
        reader.scrollRangeToVisible(piece.range)
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        let branchMenu = contextMenu(at: piece, reader: reader, window: window)
        let branchAction = branchMenu?.items.contains { $0.title == "开辟新会话" } == true ? "开辟新会话" : "从所选内容追问"
        try choose(branchAction, in: branchMenu)
        try await until("The branch lost its protected full-formula origin") {
            let model = try await notebook(root)
            if model.activeConversationId == parentID { return false }
            try verifyChild(in: model, parent: parentID)
            let child = try conversation(model, id: model.activeConversationId)
            return child.references.contains { $0.protected && $0.selected && $0.answerAnchor?.quote == sum }
                && walk(pane).contains { $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Header" && !$0.isHiddenOrHasHiddenAncestor }
        }
        try await send(childPrompt, composer: composer, window: window, pane: pane)
        try await until("Native branch response was not rendered") { reader.string.contains(childAnswer) }
        resizeReader(to: 922, window, pane, reader)
        try await settle(pane, reader)
        try clickLink("texeed-reference:", in: reader, pane: pane)
        try await assertReturn(reader, root: root, parent: parentID)
        try check(lineCount(pieces(of: sum, reader)) == 1, "Return to a wider window incorrectly remained wrapped")
        try clickLink("texeed-branch:", in: reader, pane: pane)
        try await until("The parent marker did not reopen the child") { reader.string.contains(childAnswer) }
        if matchedWidths { resizeReader(to: 282, window, pane, reader) }
        else { resize(228, window, pane, reader) }
        try await settle(pane, reader)
        try clickLink("texeed-reference:", in: reader, pane: pane)
        try await assertReturn(reader, root: root, parent: parentID)
        try check(lineCount(pieces(of: sum, reader)) >= 2, "Returning after narrowing lost the wrapping or source")
        try snapshot(pane, root: root, name: "macro-return.png")
        try clickLink("texeed-branch:", in: reader, pane: pane)
        try await until("The child was not saved as active for reopening") {
            let model = try await notebook(root)
            return model.activeConversationId != parentID && reader.string.contains(childAnswer)
        }
        log("PASS native annotation send, formula follow-up, and bidirectional navigation after window resize")
    }

    private static func checkTableWheel(window: NSWindow, pane: AIWorkspaceView, reader: NSTextView,
                                        outer scroll: NSScrollView, root: String, checkingCurrent: Bool) async throws {
        try await settle(pane, reader)
        let outer = try unwrap(scroll as? ResizeWheelProbeOuter, "The probe must capture events at the real outer scroll view")
        let table = try unwrap(tableView(in: pane), "No native wide table")
        let inner = try unwrap(table.documentView as? NSTextView, "No selectable native table text")
        let selected = try find("LEFT-EDGE-0620", in: inner).range
        inner.setSelectedRange(selected)
        let position = table.convert(table.bounds, to: reader)
        outer.contentView.scroll(to: NSPoint(x: 0, y: max(0, position.midY - outer.contentSize.height / 2)))
        outer.reflectScrolledClipView(outer.contentView)
        try await settle(pane, reader)
        try check(table.hasHorizontalScroller && outer.wheelEvents.isEmpty, "The fixed-width table probe did not start at the overflow")
        outer.prepareWheelLog()

        func event(_ x: Int32, _ y: Int32, phase: Int64 = 0, momentum: Int64 = 0, shift: Bool = false) throws -> NSEvent {
            let quartz = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                            wheel1: y, wheel2: x, wheel3: 0), "Cannot create a precise native wheel event")
            let local = NSPoint(x: table.bounds.midX, y: table.bounds.midY)
            let screen = window.convertPoint(toScreen: table.convert(local, to: nil))
            quartz.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
            quartz.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            quartz.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            if shift { quartz.flags = .maskShift }
            return try unwrap(NSEvent(cgEvent: quartz), "Cannot convert the wheel event to AppKit")
        }

        let elapsed = ContinuousClock.now, initialHeap = heap()
        let startY = outer.contentView.bounds.minY, startX = table.contentView.bounds.minX
        // Quartz phase values for begin, change, and end. Momentum uses 1, 2, 3.
        table.scrollWheel(with: try event(-75, -10, phase: 1))
        let horizontalX = table.contentView.bounds.minX
        let horizontalY = outer.contentView.bounds.minY
        let mixed = try event(-6, 72, phase: 2)
        table.scrollWheel(with: mixed)
        let firstDispatch = millisecondsSince(elapsed)
        try await settle(pane, reader)
        let verticalY = outer.contentView.bounds.minY
        let remaining = ContinuousClock.now
        table.scrollWheel(with: try event(0, 0, phase: 4))
        table.scrollWheel(with: try event(0, 24, momentum: 1))
        table.scrollWheel(with: try event(0, 30, momentum: 2))
        table.scrollWheel(with: try event(0, 0, momentum: 3))
        let momentumX = table.contentView.bounds.minX
        let forwardedCount = outer.wheelEvents.count
        table.scrollWheel(with: try event(-48, 0, phase: 1))
        table.scrollWheel(with: try event(0, 0, phase: 4))
        table.scrollWheel(with: try event(-36, -6, momentum: 1))
        table.scrollWheel(with: try event(0, 0, momentum: 3))
        let horizontalMomentumX = table.contentView.bounds.minX
        table.scrollWheel(with: try event(0, -30, shift: true))
        let shiftX = table.contentView.bounds.minX
        let synchronous = firstDispatch + millisecondsSince(remaining)
        try await settle(pane, reader)
        let settled = millisecondsSince(elapsed), retained = heap() - initialHeap
        let forwarded = Array(outer.wheelEvents.prefix(forwardedCount))
        let allForwarded = outer.wheelEvents.count
        let visibleControls = walk(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let directBefore = outer.contentView.bounds.minY
        // The hidden test window may lack a WindowServer scroll session. Compare
        // the visible result with the identical event sent to AppKit directly.
        outer.scrollWheel(with: mixed)
        try await settle(pane, reader)
        let directChange = outer.contentView.bounds.minY - directBefore
        let sample: [String: Any] = [
            "readerWidth": effectiveWidth(of: reader), "startX": startX, "startY": startY,
            "horizontalX": horizontalX, "horizontalY": horizontalY, "verticalY": verticalY,
            "afterVerticalMomentumX": momentumX, "afterHorizontalMomentumX": horizontalMomentumX,
            "shiftX": shiftX, "forwardedPhases": forwarded.map { $0.phase.rawValue },
            "forwardedMomentum": forwarded.map { $0.momentumPhase.rawValue },
            "allForwardedEvents": allForwarded, "selectionPreserved": inner.selectedRange() == selected,
            "dispatchMilliseconds": synchronous, "settledMilliseconds": settled,
            "netLiveHeapBytes": retained, "directVerticalChange": directChange, "visibleControls": visibleControls,
            "windowWidth": window.contentView!.bounds.width
        ]
        let url = URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("table-wheel.json")
        try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys, .prettyPrinted]).write(to: url)
        try check(horizontalX - startX > 70 && abs(horizontalY - startY) < 0.1 &&
                  abs(momentumX - horizontalX) < 0.1 && (abs(verticalY - startY) > 10 || abs(directChange) < 0.1),
                  "Mixed input did not keep horizontal scrolling in the table and vertical scrolling in the transcript")
        try check(horizontalMomentumX - momentumX > 80 && shiftX - horizontalMomentumX > 25,
                  "The native table lost horizontal momentum or Shift-wheel scrolling")
        try check(inner.selectedRange() == selected, "A wheel event disturbed the table text selection")
        if checkingCurrent {
            try check(forwarded.count == 5 && forwarded[0].phase == .changed && forwarded[1].phase == .ended &&
                      forwarded[2].momentumPhase == .began && forwarded[3].momentumPhase == .changed &&
                      forwarded[4].momentumPhase == .ended && allForwarded == forwarded.count,
                      "The table routed vertical continuation or horizontal momentum to the wrong scroll view")
        }
        log("PASS native table wheel phases, table offset, and preserved text selection")
    }

    private static func checkTable(window: NSWindow, pane: AIWorkspaceView, reader: NSTextView,
                                   outer: NSScrollView, root: String, middle: CGFloat) async throws {
        resize(middle, window, pane, reader)
        try await settle(pane, reader)
        let table = try unwrap(tableView(in: pane), "The answer did not mount a native table-only scroll view")
        let inner = try unwrap(table.documentView as? NSTextView, "Missing native table text")
        let left = try find("LEFT-EDGE-0620", in: inner)
        let right = try find("RIGHT-EDGE-0620", in: inner)
        try check(inner.string.contains("第六列") || inner.string.contains("右端列"), "The rightmost table cells did not render")
        let loc = table.convert(table.bounds, to: reader)
        outer.contentView.scroll(to: NSPoint(x: 0, y: max(0, loc.midY - outer.contentSize.height / 2)))
        outer.reflectScrolledClipView(outer.contentView)
        try await settle(pane, reader)
        try check(table.hasHorizontalScroller && inner.bounds.width > table.contentSize.width + 1,
                  "The narrow table does not overflow within its own horizontal viewport")
        let yBefore = outer.contentView.bounds.origin.y
        let xBefore = outer.contentView.bounds.origin.x
        let after = try find(anchorAfterTable, in: reader)
        let markerBefore = reader.convert(after.bounds, to: nil)
        try check(table.contentView.bounds.minX <= left.bounds.midX && right.bounds.midX > table.contentView.bounds.maxX,
                  "The fixture did not start with only the left edge visible")
        let scroll = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                       wheel1: 0, wheel2: -2400, wheel3: 0), "Could not create a horizontal native event")
        let event = try unwrap(NSEvent(cgEvent: scroll), "Could not create native NSEvent")
        table.scrollWheel(with: event)
        try await until("The table's real native horizontal scroll event did not reach the right edge") {
            table.contentView.bounds.minX > 30 && table.contentView.bounds.maxX >= right.bounds.midX - 2
        }
        let outerDelta = outer.contentView.bounds.origin.y - yBefore
        let markerDelta = reader.convert(after.bounds, to: nil).minY - markerBefore.minY
        try check(abs(outerDelta) < 0.25 && abs(outer.contentView.bounds.origin.x - xBefore) < 0.25,
                  "Horizontal table scrolling moved the outer reader")
        try check(abs(markerDelta) < 0.25,
                  "Horizontal table scrolling moved adjacent prose on screen")
        try snapshot(pane, root: root, name: "table-right.png")

        let offset = table.contentView.bounds.minX
        let width = table.contentSize.width
        let nativeTableWidth = inner.bounds.width
        let rightmost = right.bounds.midX
        resizeReader(to: max(1_300, ceil(nativeTableWidth) + 2), window, pane, reader)
        let fittedWindowWidth = window.contentView!.bounds.width
        try await settle(pane, reader)
        let fitted = try unwrap(tableView(in: pane), "Widening removed the table reader")
        try check(!fitted.hasHorizontalScroller && abs(fitted.contentView.bounds.minX) < 0.5,
                  "A table that fits still has a visible horizontal scroller or lost the leftmost cells")
        resize(middle, window, pane, reader)
        try await settle(pane, reader)
        let narrowed = try unwrap(tableView(in: pane), "Repeated narrowing removed the table")
        try check(narrowed.hasHorizontalScroller && abs(narrowed.contentView.bounds.minX - offset) < 2,
                  "The table's horizontal scroll position did not return on narrowing")
        log("TABLE viewport=\(width) content=\(nativeTableWidth) offset=\(offset) rightCell=\(rightmost) outerDelta=\(outerDelta) markerDelta=\(markerDelta) refit=\(fittedWindowWidth) narrowedOffset=\(narrowed.contentView.bounds.minX)")
        log("PASS wide table scrolls independently, reaches rightmost data and hides its scrollbar when it fits")
    }

    private static func atomicSelection(of source: String, _ reader: NSTextView) throws {
        let selection = reader.selectedRange()
        let all = pieces(of: source, reader)
        try check(!all.isEmpty && all.allSatisfy { NSIntersectionRange($0.range, selection).length == $0.range.length },
                  "Selecting one continuation did not highlight every fragment of the same formula")
        #if !TEXEED_RESIZE_BASELINE
        try check((reader as? AIReadingTextView)?.formattedSelectionForClipboard()?.trimmingCharacters(in: .whitespacesAndNewlines) == source,
                  "Copying a selected formula did not emit exactly one original TeX string")
        #endif
    }

    private static func assertReturn(_ reader: NSTextView, root: String, parent: String) async throws {
        try await until("Returning to the source did not reveal the saved formula and entire selection") {
            let model = try await notebook(root)
            let glyphs = pieces(of: sum, reader)
            let selection = reader.selectedRange()
            return model.activeConversationId == parent && !glyphs.isEmpty
                && glyphs.allSatisfy { NSIntersectionRange($0.range, selection).length == $0.range.length }
                && glyphs.contains { reader.visibleRect.intersects($0.bounds) }
        }
        try atomicSelection(of: sum, reader)
    }

    private static func verifyChild(in notebook: AINotebook, parent: String) throws {
        let child = try conversation(notebook, id: notebook.activeConversationId)
        try check(child.parentConversationId == parent && child.branchAnchor?.quote == sum
                  && child.branchAnchor?.previewKind == "formula", "Branch stored the wrong parent or a partial formula")
    }

    private static func unbrokenGroups(_ reader: NSTextView) throws {
        for atom in ["$x_i$", #"$\frac{a+b}{c-d}$"#, #"$\left(\frac{x_1+x_2+x_3}{y_1-y_2-y_3}\right)^{m+n}$"#] {
            try check(pieces(of: atom, reader).count == 1, "Protected nested formula split: \(atom)")
        }
    }

    private static func lastContinuation(of source: String, _ reader: NSTextView) throws -> Piece {
        let items = pieces(of: source, reader)
        return try unwrap(items.last { $0.line.minY > (items.first?.line.minY ?? .infinity) + 4 },
                          "No rendered continuation-line piece to interact with")
    }

    private static func lineCount(_ items: [Piece]) -> Int { Set(items.map { Int(($0.line.minY * 2).rounded()) }).count }

    private static func effectiveWidth(of reader: NSTextView) -> CGFloat {
        guard let container = reader.textContainer else { return reader.bounds.width }
        #if !TEXEED_RESIZE_BASELINE
        let source = (reader.string as NSString).range(of: prefix)
        if source.location != NSNotFound,
           let style = reader.textStorage?.attribute(.paragraphStyle, at: source.location, effectiveRange: nil) as? NSParagraphStyle {
            return container.containerSize.width - style.headIndent + style.tailIndent - 2 * container.lineFragmentPadding
        }
        if let scroll = reader.enclosingScrollView, scroll.accessibilityIdentifier() == "TeXeed.AI.ReadingHistoryScroll" {
            // Before the answer arrives the native scroll frame already has its 30-point outer inset.
            return max(0, scroll.bounds.width - 105)
        }
        #endif
        return container.containerSize.width - container.lineFragmentPadding * 2
    }

    private static func readingLeft(at offset: Int, in reader: NSTextView) -> CGFloat {
        let paragraph = reader.textStorage?.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
        return reader.textContainerOrigin.x + (reader.textContainer?.lineFragmentPadding ?? 0) + (paragraph?.firstLineHeadIndent ?? 0)
    }

    private static func requireReaderWidth(_ target: CGFloat, _ reader: NSTextView) throws {
        let width = effectiveWidth(of: reader)
        try check(abs(width - target) < 0.5, "Expected an effective reading width of \(target), measured \(width)")
    }

    private static func verifyMatchedFormulaLayout(in reader: NSTextView, ringPieces: [Piece],
                                                   sumCounts: [Int], ringStart: CGFloat) throws {
        // Compare with the native WPF fragments for the shared conversation at each effective width.
        for (items, counts, start) in [(ringPieces, [2, 1], ringStart), (pieces(of: sum, reader), sumCounts, 112.25)] {
            let lines = Dictionary(grouping: items, by: { $0.line.minY }).sorted { $0.key < $1.key }
            try check(lines.map { $0.value.count } == counts, "Formula split differs from WPF at \(effectiveWidth(of: reader)) points")
            let first = try unwrap(lines.first?.value.first, "Missing first formula fragment")
            let continued = try unwrap(lines.last?.value.first, "Missing continuing formula fragment")
            let left = readingLeft(at: first.range.location, in: reader)
            try check(abs(first.bounds.minX - left - start) < 0.1 && abs(continued.bounds.minX - left) < 0.1,
                      "Formula advance differs from the WPF reading line")
            try check(abs(continued.line.minY - first.line.minY - 28.125) < 0.1,
                      "The formula continuation did not use the 28.125-point reading line frame")
        }
    }

    private static func verifyReadingFonts(in reader: NSTextView) throws {
        #if !TEXEED_RESIZE_BASELINE
        let range = try find(prefix, in: reader).range
        let prose = try unwrap(reader.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
                               "The body lacks its 18-point reading font")
        let font = AIReadingTypography.body
        try check(abs(prose.pointSize - 18) < 0.01 && abs(font.pointSize - 18) < 0.01,
                  "Unexpected reading font size: \(prose.pointSize)/\(font.pointSize)")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "0中", attributes: [.font: font]))
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        try check(runs.count == 2, "Latin and CJK did not shape in separate font runs")
        let latin = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName] as! CTFont
        let latinName = CTFontCopyPostScriptName(latin) as String
        try check(latinName == "IBMPlexSans", "Reading Latin resolved to \(latinName)")
        if NSFont(name: "HiraginoSansGB-W3", size: 18) != nil {
            let attributes = CTRunGetAttributes(runs[1]) as NSDictionary
            let cjk = attributes[kCTFontAttributeName] as! CTFont
            try check(CTFontCopyPostScriptName(cjk) as String == "HiraginoSansGB-W3", "Reading CJK did not resolve to Hiragino Sans GB W3")
        }
        var renderedZero: CGGlyph = 0
        CTRunGetGlyphs(runs[0], CFRange(location: 0, length: 1), &renderedZero)
        let plain = CTFontCreateWithName("IBMPlexSans" as CFString, 18, nil)
        var zero: UniChar = 48
        var ordinaryZero: CGGlyph = 0
        CTFontGetGlyphsForCharacters(plain, &zero, &ordinaryZero, 1)
        try check(ordinaryZero != 0 && renderedZero != ordinaryZero, "IBM Plex Sans ss04 did not shape the dotted zero")
        #endif
    }

    private static func measure(_ op: String, since: ContinuousClock.Instant, heapBefore: Int, window: NSWindow,
                                pane: AIWorkspaceView, reader: NSTextView, synchronous: Double? = nil) -> Metric {
        let millis = millisecondsSince(since)
        let bytes = heap() - heapBefore
        let table = tableView(in: pane)
        let ringPieces = pieces(of: ring, reader)
        let sumPieces = pieces(of: sum, reader)
        func lanes(_ items: [Piece]) -> [[Double]] {
            items.map { [Double($0.bounds.minX), Double($0.line.minY), Double($0.bounds.width)] }
        }
        let visible = walk(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return .init(operation: op, windowWidth: window.contentView?.bounds.width ?? 0, readerWidth: effectiveWidth(of: reader),
                     milliseconds: millis, synchronousMilliseconds: synchronous, netHeapBytes: bytes,
                     visibleViews: visible.count, controls: visible.filter { $0 is NSControl }.count,
                     ringLines: lineCount(ringPieces), sumLines: lineCount(sumPieces),
                     ringLanes: lanes(ringPieces), sumLanes: lanes(sumPieces),
                     tableViewport: table.map { Double($0.contentSize.width) },
                     tableContent: table?.documentView.map { Double($0.bounds.width) },
                     tableOffset: table.map { Double($0.contentView.bounds.minX) })
    }

    private static func millisecondsSince(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    private static func ready(in reader: NSTextView, pane: NSView, historical: Bool) async -> Bool {
        let r = pieces(of: ring, reader)
        return reader.string.contains(prefix) && !r.isEmpty && !pieces(of: sum, reader).isEmpty
            && !pieces(of: "$x_i$", reader).isEmpty
            && (historical ? reader.string.contains("RIGHT-EDGE-0620") : tableView(in: pane)?.documentView is NSTextView)
    }

    private static func resize(_ width: CGFloat, _ window: NSWindow, _ pane: NSView, _ reader: NSTextView) {
        window.setContentSize(NSSize(width: width, height: 750))
        pane.layoutSubtreeIfNeeded()
        if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
    }

    private static func resizeReader(to width: CGFloat, _ window: NSWindow, _ pane: NSView, _ reader: NSTextView) {
        let outer = window.contentView?.bounds.width ?? window.frame.width
        resize(outer + width - effectiveWidth(of: reader), window, pane, reader)
    }

    private static func settle(_ pane: NSView, _ reader: NSTextView) async throws {
        pane.layoutSubtreeIfNeeded()
        if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            pane.layoutSubtreeIfNeeded()
            if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
        }
    }

    private static func pieces(of source: String, _ reader: NSTextView) -> [Piece] {
        guard let storage = reader.textStorage else { return [] }
        var result: [Piece] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { values, range, _ in
            guard let raw = values[formulaSource] as? String, raw == source,
                  (values[.link] as? String)?.hasPrefix("texeed-reference:") != true,
                  let attachment = values[.attachment] as? NSTextAttachment,
                  attachment.bounds.height != 19 || attachment.bounds.minY != -4,
                  attachment.image?.isValid == true, let glyph = locate(range, in: reader)
            else { return }
            result.append(glyph)
        }
        return result
    }

    private static func locate(_ range: NSRange, in view: NSTextView) -> Piece? {
        guard let manager = view.layoutManager, let container = view.textContainer,
              range.location != NSNotFound else { return nil }
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let bounds = manager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        return .init(range: range, bounds: bounds, line: manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil))
    }

    private static func find(_ text: String, in reader: NSTextView) throws -> Piece {
        let range = (reader.string as NSString).range(of: text)
        return try unwrap(locate(range, in: reader), "Missing reader text: \(text)")
    }

    private static func contextMenu(at piece: Piece, reader: NSTextView, window: NSWindow) -> NSMenu? {
        let center = reader.convert(NSPoint(x: piece.bounds.midX, y: piece.bounds.midY), to: nil)
        return reader.menu(for: mouse(.rightMouseDown, point: center, window: window))
    }

    private static func selectByDrag(_ piece: Piece, reader: NSTextView, window: NSWindow) throws {
        reader.scrollRangeToVisible(piece.range)
        let first = reader.convert(NSPoint(x: piece.bounds.minX + 1, y: piece.bounds.midY), to: nil)
        let last = reader.convert(NSPoint(x: piece.bounds.maxX - 1, y: piece.bounds.midY), to: nil)
        NSApp.postEvent(mouse(.leftMouseDragged, point: last, window: window), atStart: false)
        NSApp.postEvent(mouse(.leftMouseUp, point: last, window: window), atStart: false)
        reader.mouseDown(with: mouse(.leftMouseDown, point: first, window: window))
    }

    private static func mouse(_ type: NSEvent.EventType, point: CGPoint, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private static func choose(_ title: String, in menu: NSMenu?) throws {
        let item = try unwrap(menu?.items.first(where: { $0.title == title }), "Missing native contextual action '\(title)'")
        let action = try unwrap(item.action, "Missing native menu action")
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private static func enterComment() async throws {
        try await until("The native annotation editor did not appear") {
            NSApp.windows.contains { window in
                window.contentView.map { (try? getView("批注文本", inside: $0)) != nil } == true
            }
        }
        let popup = try unwrap(NSApp.windows.first { window in
            window.contentView.map { (try? getView("批注文本", inside: $0)) != nil } == true
        }, "Missing annotation popover window")
        let view = try getView("批注文本", inside: popup.contentView!)
        try await until("The native annotation editor did not get focus") { popup.firstResponder === view }
        view.insertText(comment, replacementRange: view.selectedRange())
        try click(unwrap(button("✓ 完成", in: popup.contentView!), "Missing annotation submit"))
    }

    private static func clickLink(_ prefix: String, in reader: NSTextView, pane: AIWorkspaceView) throws {
        let storage = try unwrap(reader.textStorage, "Missing transcript")
        var link: (String, NSRange)?
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if let value = value as? String, value.hasPrefix(prefix) { link = (value, range); stop.pointee = true }
        }
        let target = try unwrap(link, "Missing navigation link \(prefix)")
        reader.scrollRangeToVisible(target.1)
        try check(pane.textView(reader, clickedOnLink: target.0, at: target.1.location), "TextKit did not activate navigation link")
    }

    private static func insertDraft(_ text: String, composer: NSTextView, window: NSWindow) {
        window.makeFirstResponder(composer)
        composer.insertText(text, replacementRange: NSRange(location: 0, length: (composer.string as NSString).length))
    }

    private static func send(_ text: String, composer: NSTextView, window: NSWindow, pane: NSView) async throws {
        try await until("Composer never became ready") { composer.isEditable }
        insertDraft(text, composer: composer, window: window)
        try await until("Send never became enabled") { button("发送", in: pane)?.isEnabled == true }
        try click(unwrap(button("发送", in: pane), "Missing Send"))
    }

    private static func click(_ button: NSButton) throws {
        let action = try unwrap(button.action, "Missing button action")
        try check(button.isEnabled, "Button is disabled")
        NSApp.sendAction(action, to: button.target, from: button)
    }

    private static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        return try await Bridge.required(request)
    }

    private static func conversation(_ state: AINotebook, id: String) throws -> AIConversation {
        try unwrap(state.conversations.first(where: { $0.id == id }), "Conversation \(id) disappeared")
    }

    private static func tableView(in pane: NSView) -> NSScrollView? {
        walk(pane).compactMap { $0 as? NSScrollView }.first { $0.accessibilityIdentifier() == "TeXeed.AIReadingTable" }
    }

    private static func getView(_ label: String, inside view: NSView) throws -> NSTextView {
        try unwrap(walk(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == label }, "Missing \(label)")
    }

    private static func button(_ label: String, in view: NSView) -> NSButton? {
        walk(view).compactMap { $0 as? NSButton }.first {
            ($0.title == label || $0.accessibilityLabel() == label || $0.toolTip == label) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func snapshot(_ view: NSView, root: String, name: String) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let output = URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent(name)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output)
    }

    private static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func until(_ message: String, _ predicate: @MainActor () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while try await !predicate() {
            if ContinuousClock.now >= deadline { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(35))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func log(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
}
