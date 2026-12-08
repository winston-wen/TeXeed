import AppKit
import Darwin

@MainActor private final class PlacementWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum TextPlacementProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let table = """
    | 字段 | 对照 |
    | --- | --- |
    | {{text:table-alone}} | 右侧列宽参考文字 |
    | 字段前 {{text:table-mixed}} 字段后 | 同列第二行 |
    | {{textarea:table-area}} | 同列第三行 |
    """
    static var answer: String { """
    行内单行框 {{text:inline-text}} 到此。

    句内多行标记 {{textarea:inline-area}} 到此。

    单独一行的单行框

    {{text:block-text}}

    框前定位句，原文保持可见。

    \(table)

    {{textarea:block-area}}

    表格后文。
    """ }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: [.prettyPrinted, .sortedKeys])
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func model(standaloneFixture: Bool = false) throws -> AINotebook {
        let source = standaloneFixture
            ? "前导不动\n\n\n  {{text:first}}  \n\n{{text:second}}\n\n\n\n普通后文未移。"
            : answer
        let original = source as NSString
        let cells = ["字段", "对照", "{{text:table-alone}}", "右侧列宽参考文字",
                     "字段前 {{text:table-mixed}} 字段后", "同列第二行", "{{textarea:table-area}}", "同列第三行"]
        let cellValues: [[String: Any]] = cells.map {
            let range = original.range(of: $0)
            return ["start": range.location, "length": range.length, "text": $0]
        }
        let rows = stride(from: 0, to: cellValues.count, by: 2).map { Array(cellValues[$0 ..< $0 + 2]) }
        let tableRange = original.range(of: table)
        let tables: [[String: Any]] = standaloneFixture ? [] : [["start": tableRange.location, "length": tableRange.length, "rows": rows]]
        let keys = standaloneFixture ? [("text", "first"), ("text", "second")] :
            [("textarea", "inline-area"), ("text", "inline-text"), ("text", "block-text"), ("text", "table-alone"),
             ("textarea", "table-area"), ("text", "table-mixed"), ("textarea", "block-area")]
        let fields: [[String: Any]] = keys.map { type, id in
            let token = "{{\(type):\(id)}}"
            return ["type": type, "id": id, "token": token, "start": original.range(of: token).location,
                    "value": "答 " + id, "locked": false, "attachments": []]
        }
        let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": false, "canSubmit": true,
                                   "blocks": [["segmentId": "text-placement", "fields": fields]]]
        let presentation: [String: Any] = ["formulas": [], "tables": tables]
        let segment: [String: Any] = ["id": "text-placement", "kind": "final", "revision": "original",
                                      "text": source, "presentation": presentation]
        let turn: [String: Any] = ["id": "turn", "question": "排版位置与输入方式", "answer": source, "incomplete": false,
                                   "sentTime": "", "answerTime": "", "segments": [segment], "form": form, "references": [],
                                   "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
        let session: [String: Any] = ["id": "root", "title": "文本框放置", "draft": "主输入草稿", "turns": [turn],
                                      "permission": "readOnly", "references": [], "attachments": [], "children": []]
        return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(
            withJSONObject: ["activeConversationId": "root", "conversations": [session]]))
    }

    static func run() async throws -> [String: Any] {
        let historical = CommandLine.arguments.contains("--historical")
        let window = PlacementWindow(contentRect: NSRect(x: -2600, y: 90, width: 876, height: 780),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        if !CommandLine.arguments.contains("--no-window-order") { window.orderBack(nil) }
        defer { window.close() }
        let notebook = try model()
        let initialHeap = heap()
        let initialStart = ProcessInfo.processInfo.systemUptime
        pane.show(notebook)
        pane.layoutSubtreeIfNeeded()
        let showDispatchMS = (ProcessInfo.processInfo.systemUptime - initialStart) * 1000
        try await settle(pane)
        let showSettledMS = (ProcessInfo.processInfo.systemUptime - initialStart) * 1000
        let showHeap = heap() - initialHeap
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "main reader absent")
        let grid = try require(views(reader).compactMap { $0 as? AIReadingTable }.first, "table absent")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" },
                                   "main composer absent")
        let ids = ["inline-area", "inline-text", "block-text", "table-alone", "table-area", "table-mixed", "block-area"]
        var fields: [String: NSView] = [:]
        for id in ids {
            fields[id] = try require(views(pane).first { ($0 is NSTextField || $0 is NSTextView) && $0.accessibilityLabel() == id },
                                     "field not mounted: \(id) / \(views(pane).compactMap { $0.accessibilityLabel() })")
        }
        let inline = fields["inline-area"]!
        let cell = fields["table-alone"]!
        let cellArea = fields["table-area"]!
        let mixed = fields["table-mixed"]!
        let block = fields["block-area"]!
        var edited: AIPracticeEdit?
        pane.onPracticeEdit = { _, change in edited = change }
        let showVisibleControls = visibleControls(in: pane).count

        func observe() throws -> [String: Any] {
            let bounds = Dictionary(uniqueKeysWithValues: try ids.map { id in
                let view = fields[id]!
                let row = try require(ancestor(view) { $0 as? AIPracticeControl }, "no feedback row \(id)")
                let parent = view.isDescendant(of: grid) ? grid.textView : reader
                return (id, rect(row.convert(row.bounds, to: parent)))
            })
            let inlineBox = bounds["inline-text"]!
            let textBase = try baseline(for: "行内单行框", in: reader)
            let mixedBase = try baseline(for: "字段前 ", in: grid.textView)
            let mixedBox = bounds["table-mixed"]!
            let usable = try cellContentWidth(ifTextIs: "答 table-alone", table: grid)
            let previous = try baseline(for: "单独一行的单行框", in: reader)
            let next = try baseline(for: "框前定位句，原文保持可见。", in: reader)
            let fullRow = bounds["block-text"]!
            return ["fields": bounds, "tableWidth": grid.documentWidth, "tableViewport": grid.frame.width,
                    "tablePanelX": grid.convert(grid.bounds, to: pane).minX,
                    "inlinePanelX": fields["inline-text"]!.convert(fields["inline-text"]!.bounds, to: pane).minX,
                    "standaloneNeighborBaselines": [previous - fullRow[1], next - fullRow[1] - fullRow[3]],
                    "inlineReadingBaselineFromTop": textBase - inlineBox[1],
                    "mixedReadingBaselineFromTop": mixedBase - mixedBox[1], "firstColumnContentWidth": usable]
        }
        let wide = try observe()
        let sampleStroke = CommandLine.arguments.contains("--capture")
        let resizeOnly = CommandLine.arguments.contains("--resize-only")
        let idleStroke = sampleStroke ? stroke(of: cell) : []
        let heapBefore = heap()
        let start = ProcessInfo.processInfo.systemUptime
        var active: NSTextView?
        var focusStroke: [Int] = []
        if !resizeOnly {
            try check(window.makeFirstResponder(cell), "cannot focus the table text field")
            let editor = try require(window.firstResponder as? NSTextView, "missing real field editor")
            active = editor
            if sampleStroke { focusStroke = stroke(of: cell) }
            editor.insertText("new table value", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try check(edited?.type == "text" && edited?.id == "table-alone" && edited?.value == "new table value", "edit lost identity")
        }
        let afterFocusMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let heapAfterFocus = heap() - heapBefore
        window.setContentSize(NSSize(width: 520, height: 780))
        pane.layoutSubtreeIfNeeded()
        let dispatchMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        try await settle(pane)
        let settledMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let liveBytesChanged = heap() - heapBefore
        let visible = visibleControls(in: pane)
        if let active {
            try check(window.firstResponder === active && active.string == "new table value", "table resize lost the editing focus or draft")
        }
        let narrow = try observe()
        window.setContentSize(NSSize(width: 480, height: 780))
        try await settle(pane)
        let small = try observe()
        var consecutiveFields: [String: Any] = [:]
        if !historical {
            try check([inline, cell, cellArea, mixed].allSatisfy { $0 is NSTextField } && block is NSTextView,
                      "ordinary/mixed/standalone/table text field modes differ")
            try check(window.makeFirstResponder(inline), "cannot edit the flattened inline textarea")
            let inlineEditor = try require(window.firstResponder as? NSTextView, "missing flattened textarea editor")
            inlineEditor.insertText("草稿", replacementRange: NSRange(location: 0, length: inlineEditor.string.utf16.count))
            try check(edited?.type == "textarea" && edited?.id == "inline-area" && edited?.value == "草稿",
                      "presentation changed the form's type or persisted key")
            try check(composer.string == "主输入草稿", "field edits consumed the composer draft")
            for sample in [wide, narrow, small] {
                let frames = sample["fields"] as! [String: [CGFloat]]
                let usable = sample["firstColumnContentWidth"] as! CGFloat
                try check(abs(frames["table-alone"]![2] - usable) < 0.01 && abs(frames["table-area"]![2] - usable) < 0.01,
                          "an exclusive text field doesn't use its current cell content width: \(frames), \(usable)")
                try check(near(frames["table-mixed"]![2], 120) && near(frames["inline-area"]![2], 120) &&
                          near(frames["inline-area"]![3], 36.5) && near(frames["table-mixed"]![3], 36.5),
                          "mixed reading did not use the normal one-line frame: \(frames)")
                let tableX = sample["tablePanelX"] as! CGFloat
                let inlineX = sample["inlinePanelX"] as! CGFloat
                try check(near(tableX, 56) && near(inlineX, 150.247) &&
                          near(frames["table-alone"]![0], 9) && near(frames["table-mixed"]![0], 67.247) &&
                          near(frames["table-alone"]![1], 54) && near(frames["table-mixed"]![1], 113.5) &&
                          near(frames["table-area"]![1], 173),
                          "the table's local field origins or inline prefix differ: \(frames), \(tableX), \(inlineX)")
                let baselines = sample["standaloneNeighborBaselines"] as! [CGFloat]
                try check(near(baselines[0], -15.95) && near(baselines[1], 32.17667),
                          "standalone text paragraph retained incorrect spacing: \(baselines)")
            }
            // The current reader gives the table 22 more points than the original
            // KUMA fixture. The WPF column shares and the 18-point cell insets stay fixed.
            let wideShare: CGFloat = 455.68841 / 741
            try check(near(wide["tableViewport"] as! CGFloat, 763) &&
                      near(wide["firstColumnContentWidth"] as! CGFloat, wideShare * 763 - 18) &&
                      near(narrow["tableViewport"] as! CGFloat, 407) &&
                      near(narrow["firstColumnContentWidth"] as! CGFloat, 240.74) &&
                      near(narrow["tableWidth"] as! CGFloat, 420.74),
                      "table widths don't match the KUMA fixture")
            for sample in [wide, narrow] {
                let regularBase = sample["inlineReadingBaselineFromTop"] as! CGFloat
                let mixedBase = sample["mixedReadingBaselineFromTop"] as! CGFloat
                try check(near(regularBase, 25) && near(mixedBase, 25),
                          "reading baseline relative to text control differs: \(regularBase), \(mixedBase)")
            }
        }
        if !historical {
            try check(AIReadingTypography.body.fontName == "IBMPlexSans", "The reading typography is not using the bundled IBM Plex Sans")
            if sampleStroke {
                try check(idleStroke == [64, 56, 56] && focusStroke == [86, 157, 229],
                          "the border didn't follow native focus: \(idleStroke) → \(focusStroke)")
                consecutiveFields = try await checkConsecutiveFields(pane: pane, reader: reader, window: window)
            }
        }
        let visibleInputs = visible.compactMap { $0.accessibilityLabel() }.filter { ids.contains($0) }.sorted()
        return ["wide": wide, "narrow": narrow, "small": small, "idleStroke": idleStroke, "focusStroke": focusStroke,
                "visibleInputs": visibleInputs, "consecutiveFields": consecutiveFields,
                "metrics": ["dispatchMS": dispatchMS, "settledMS": settledMS,
                            "afterFocusMS": afterFocusMS, "heapAfterFocus": heapAfterFocus,
                            "liveBytesChanged": liveBytesChanged, "visibleControls": visible.count,
                            "showDispatchMS": showDispatchMS, "showSettledMS": showSettledMS,
                            "showHeap": showHeap, "showVisibleControls": showVisibleControls]]
    }

    static func checkConsecutiveFields(pane: AIWorkspaceView, reader: AIReadingTextView, window: NSWindow) async throws -> [String: Any] {
        pane.show(try model(standaloneFixture: true))
        try await settle(pane)
        let parsed = (reader.string as NSString)
        try check(parsed.range(of: "前导不动\n\n\n\u{fffc}\n\n\u{fffc}\n\n\n\n普通后文未移。").location != NSNotFound,
                  "normalizing the visual gap lost a source separator")
        func input(_ id: String) throws -> NSTextField {
            try require(views(reader).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == id }, "missing consecutive field")
        }
        let first = try input("first"), second = try input("second")
        let firstBox = first.convert(first.bounds, to: reader), secondBox = second.convert(second.bounds, to: reader)
        let before = try baseline(for: "前导不动", in: reader) - firstBox.minY
        let after = try baseline(for: "普通后文未移。", in: reader) - secondBox.maxY
        let between = secondBox.minY - firstBox.maxY
        try check(near(firstBox.minX, secondBox.minX) && near(firstBox.width, secondBox.width) &&
                  near(before, -15.95) && near(after, 32.17667) && near(between, 10),
                  "repeated or shared separators created extra blank space: \(before), \(between), \(after)")
        try check(window.makeFirstResponder(second) && (second.currentEditor() as? NSTextView)?.string == "答 second",
                  "the consecutive full-width control lost its editable contents")
        return ["before": before, "after": after, "between": between, "width": firstBox.width]
    }

    static func baseline(for text: String, in view: NSTextView) throws -> CGFloat {
        let index = (view.string as NSString).range(of: text).location
        try check(index != NSNotFound, "unavailable baseline anchor \(text)")
        let layout = try require(view.layoutManager, "no text layout")
        layout.ensureLayout(forCharacterRange: NSRange(location: index, length: 1))
        let glyph = layout.glyphIndexForCharacter(at: index)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY +
            layout.location(forGlyphAt: glyph).y + view.textContainerOrigin.y
    }

    static func cellContentWidth(ifTextIs value: String, table: AIReadingTable) throws -> CGFloat {
        // Locate the target field by its accessibility key and use the same
        // NSTextTableBlock which participates in the actual glyph measurement.
        let text = try require(table.textView.textStorage, "missing table storage")
        let control = try require(views(table).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityLabel() == "table-alone" }, "missing table text field")
        try check(control.stringValue == value || control.currentEditor() != nil, "missing table fixture text")
        var width: CGFloat?
        text.enumerateAttribute(.texeedTableControlSource, in: NSRange(location: 0, length: text.length)) { token, range, stop in
            guard token as? String == "{{text:table-alone}}",
                  let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle else { return }
            width = style.textBlocks.first?.value(for: .width)
            stop.pointee = true
        }
        return try require(width, "missing cell width")
    }

    static func stroke(of field: NSView) -> [Int] {
        let size = field.bounds.size
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4), pixelsHigh: Int(size.height * 4),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        image.size = size
        field.cacheDisplay(in: field.bounds, to: image)
        guard let color = image.colorAt(x: image.pixelsWide / 2, y: 1)?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    static func settle(_ pane: NSView) async throws {
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
    }
    static func rect(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
    static func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
    static func visibleControls(in view: NSView) -> [NSView] {
        views(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
    }
    static func ancestor<T>(_ v: NSView, _ select: (NSView) -> T?) -> T? {
        var node = v.superview
        while let item = node {
            if let selected = select(item) { return selected }
            node = item.superview
        }
        return nil
    }
    static func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 0.3 }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func check(_ test: Bool, _ message: String) throws {
        guard test else { throw Failure(errorDescription: message) }
    }
    static func heap() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
}
