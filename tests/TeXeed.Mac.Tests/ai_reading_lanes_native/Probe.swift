import AppKit
import CoreText
import Darwin

@MainActor private final class HiddenLaneWindow: NSWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum LaneProbe {
    private static let quote = "北岸的观察记录从清晨开始，沿着河谷继续向东，经过两座桥和一段石阶，最后在山脚的旧路牌旁结束。这段话需要随窗口宽度自然折行。"
    private static let opening = "正文起点。"
    private static let heading = "一级标题校样"
    private static let tableText = """
    | 样本位置标签长列名称一 | 样本位置标签长列名称二 | 样本位置标签长列名称三 |
    | --- | --- | --- |
    | 样本左端详细标签甲 | 样本中间详细标签乙 | 样本右端详细标签丙 |
    """

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else {
            fputs("FAIL: could not prohibit application activation\n", stderr)
            exit(1)
        }
        Task {
            do {
                if CommandLine.arguments.contains("--measure") {
                    try await measure()
                } else {
                    try await checkGeometry()
                }
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    private static func fixture() throws -> AINotebook {
        let titleLine = "# " + heading + "\n\n"
        let text = titleLine + opening + "\n\n" + tableText + "\n\n正文终点。"
        let source = text as NSString
        let table = source.range(of: tableText)
        let cells = [
            ["样本位置标签长列名称一", "样本位置标签长列名称二", "样本位置标签长列名称三"],
            ["样本左端详细标签甲", "样本中间详细标签乙", "样本右端详细标签丙"]
        ].map { row in
            row.map { cell -> [String: Any] in
                let range = source.range(of: cell)
                return ["start": range.location, "length": range.length, "text": cell]
            }
        }
        let segment: [String: Any] = ["id": "lane-source-body", "text": text, "revision": "fixture",
            "presentation": ["formulas": [], "tables": [["start": table.location, "length": table.length, "rows": cells]],
                             "headings": [["key": "heading", "level": 1, "start": 0, "end": titleLine.utf16.count,
                                           "titleStart": 2, "titleLength": heading.utf16.count]]]]
        let sent: [String: Any] = ["segmentId": "@question:1", "revision": "fixture",
                                  "rows": [["index": 0, "prefix": "1. ", "parts": [["text": quote, "display": false]]]]]
        func turn(_ id: String, prompt: String, answer: String, segments: [[String: Any]],
                  citation: [String: Any]? = nil) -> [String: Any] {
            var result: [String: Any] = ["id": id, "question": prompt, "prompt": prompt, "answer": answer,
                "incomplete": false, "sentTime": "01:00 发送", "answerTime": "01:01 答复",
                "segments": segments, "hasRevisions": false, "hasRevisionDraft": false, "references": [], "attachmentNames": []]
            if let citation { result["sentQuestion"] = citation }
            return result
        }
        var folded = turn("folded", prompt: "折叠轮提问", answer: "折叠轮正文。", segments: [])
        folded["collapsed"] = true
        let root: [String: Any] = ["id": "root", "title": "阅读区尺寸夹具", "draft": "保留原稿", "permission": "fullAccess",
            "attachments": [], "references": [], "children": [], "turns": [
                turn("source", prompt: "阅读区正文和表格", answer: text, segments: [segment]),
                turn("cite", prompt: "保留带提问的引文", answer: "答复。", segments: [], citation: sent),
                turn("cite-only", prompt: "", answer: "答复。", segments: [], citation: sent),
                folded
            ]]
        let data = try JSONSerialization.data(withJSONObject: ["activeConversationId": "root", "conversations": [root]])
        return try JSONDecoder().decode(AINotebook.self, from: data)
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func makeHost(width: CGFloat) throws -> (HiddenLaneWindow, AIWorkspaceView, AIReadingTextView) {
        let window = HiddenLaneWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: width, height: 920),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let root = try require(window.contentView, "Missing window content view")
        let view = AIWorkspaceView(frame: root.bounds)
        view.autoresizingMask = [.width, .height]
        root.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let reading = try require(descendants(view).compactMap { $0 as? AIReadingTextView }.first,
                                  "Missing reading surface")
        return (window, view, reading)
    }

    private static func settle(_ view: AIWorkspaceView, reader: AIReadingTextView) async throws {
        view.layoutSubtreeIfNeeded()
        if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
        try await Task.sleep(for: .milliseconds(135))
        view.layoutSubtreeIfNeeded()
    }

    private static func paintReadingOverlay(_ view: AIWorkspaceView, reader: AIReadingTextView? = nil)
        throws -> (AITurnFoldOverlay, NSBitmapImageRep) {
        let overlay = try require(descendants(view).compactMap { $0 as? AITurnFoldOverlay }.first,
                                  "Missing reading overlay")
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(overlay.bounds.width)),
            pixelsHigh: Int(ceil(overlay.bounds.height)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "Missing hidden bitmap")
        let context = try require(NSGraphicsContext(bitmapImageRep: bitmap), "Missing hidden graphics context")
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
        context.cgContext.scaleBy(x: 1, y: -1)
        if let reader, let layout = reader.layoutManager, let container = reader.textContainer {
            let viewport = reader.visibleRect
            let origin = reader.textContainerOrigin
            let glyphs = layout.glyphRange(forBoundingRect: viewport.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            let drawOrigin = NSPoint(x: origin.x - viewport.minX, y: origin.y - viewport.minY)
            layout.drawBackground(forGlyphRange: glyphs, at: drawOrigin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: drawOrigin)
        }
        overlay.draw(overlay.bounds)
        return (overlay, bitmap)
    }

    private static func pointer(_ point: NSPoint, in reader: AIReadingTextView, window: NSWindow,
                                button: NSEvent.EventType = .rightMouseDown, clicks: Int = 1) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: button, location: reader.convert(point, to: nil), modifierFlags: [],
                                       timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: clicks, pressure: 1), "Failed to construct local pointer event")
    }

    private static func checkGeometry() async throws {
        let notebook = try fixture()
        let (window, pane, reader) = try makeHost(width: 780)
        var samples: [[String: Any]] = []
        for width: CGFloat in [780, 620, 430, 780] {
            // A grid can be narrower than an entire AppKit window with the same controls.
            pane.setFrameSize(NSSize(width: width, height: pane.bounds.height))
            let scrolling = try require(reader.enclosingScrollView, "Missing reading scroll")
            pane.show(nil)
            try await settle(pane, reader: reader)
            let emptyClipWidth = scrolling.contentSize.width
            pane.show(notebook)
            try await settle(pane, reader: reader)
            try check(scrolling.contentSize.width == emptyClipWidth, "First overflow changed the reserved reading width")
            let layout = try require(reader.layoutManager, "Missing layout manager")
            let container = try require(reader.textContainer, "Missing text container")
            let text = reader.string as NSString
            let source = text.range(of: opening)
            let first = text.range(of: "1. " + quote)
            try check(first.location != NSNotFound, "Missing sent citation")
            let second = text.range(of: "1. " + quote, options: [],
                                    range: NSRange(location: NSMaxRange(first), length: text.length - NSMaxRange(first)))
            try check(second.location != NSNotFound, "Missing citation without prompt")
            func firstCharacterX(_ range: NSRange) -> CGFloat {
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return reader.convert(NSPoint(x: reader.textContainerOrigin.x + line.minX + layout.location(forGlyphAt: glyph).x,
                                              y: 0), to: pane).x
            }
            func lineCount(_ range: NSRange) -> Int {
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var count = 0
                layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
                return count
            }
            func laneWidth(_ range: NSRange) throws -> CGFloat {
                let style = try require(reader.textStorage?.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                                        "Missing paragraph style")
                return container.containerSize.width - style.headIndent + style.tailIndent
            }
            let table = try require(descendants(reader).compactMap { $0 as? AIReadingTable }.first, "Table was not mounted")
            let tableRect = table.convert(table.bounds, to: pane)
            let answerLaneWidth = try laneWidth(source)
            let citationLaneWidth = try laneWidth(first)
            let citationOnlyLaneWidth = try laneWidth(second)
            let question = text.range(of: "阅读区正文和表格")
            let footer = text.range(of: "01:01 答复")
            let positions = [firstCharacterX(source), firstCharacterX(first), firstCharacterX(second), tableRect.minX,
                             firstCharacterX(question), firstCharacterX(footer)]
            let clip = scrolling.contentView
            let outer = try require(scrolling.superview, "Missing reading region")
            let rail = try require(scrolling.verticalScroller, "Missing reading rail")
            let outerBox = outer.convert(outer.bounds, to: pane)
            let historyBox = scrolling.convert(scrolling.bounds, to: pane)
            let clipBox = clip.convert(clip.bounds, to: pane)
            let railBox = rail.convert(rail.bounds, to: pane)
            try check(abs(outerBox.minX - 8) < 0.5 && abs(outerBox.maxX - width) < 0.5 &&
                      abs(historyBox.minX - 8) < 0.5 && abs(historyBox.maxX - width) < 0.5 &&
                      abs(clipBox.minX - 8) < 0.5 && abs(clipBox.maxX - (width - 14)) < 0.5 &&
                      abs(railBox.minX - clipBox.maxX) < 0.5 && abs(railBox.width - 14) < 0.5 && abs(railBox.maxX - width) < 0.5,
                      "Reading guides at \(width), pane \(pane.bounds): region \(outerBox), history \(historyBox), clip \(clipBox), rail \(railBox)")
            try check(positions.allSatisfy { abs($0 - 56) < 0.5 }, "Wrong left edges at \(width): \(positions)")
            try check(abs(answerLaneWidth - (width - 113)) < 0.5 && abs(tableRect.width - answerLaneWidth) < 0.5,
                      "Wrong shared answer and table widths at \(width): \(answerLaneWidth), \(tableRect.width)")
            try check(abs(citationLaneWidth - (width - 87)) < 0.5 && abs(citationOnlyLaneWidth - citationLaneWidth) < 0.5,
                      "Wrong citation width at \(width): \(citationLaneWidth), \(citationOnlyLaneWidth)")
            let citationLines = [lineCount(first), lineCount(second)]
            let expected = width >= 780 ? 2 : width == 620 ? 3 : 4
            try check(citationLines == [expected, expected], "Citation wrap changed at \(width): \(citationLines)")
            let documentWidth = try require(table.documentView, "Missing table document").frame.width
            let tableOverflows = documentWidth - tableRect.width > 0.5
            try check(table.hasHorizontalScroller == tableOverflows && (width != 430 || tableOverflows),
                      "Wide table did not keep its own horizontal scrolling")
            var citationMenus: [[String]] = []
            for (range, turnID) in [(first, "cite"), (second, "cite-only")] {
                let phrase = text.range(of: "清晨开始", options: [], range: range)
                try check(phrase.location != NSNotFound, "Missing citation menu target")
                reader.setSelectedRange(phrase)
                let glyphs = layout.glyphRange(forCharacterRange: phrase, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                let origin = reader.textContainerOrigin
                let at = reader.convert(NSPoint(x: origin.x + box.midX, y: origin.y + box.midY), to: nil)
                let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [],
                                                           timestamp: 1, windowNumber: window.windowNumber, context: nil,
                                                           eventNumber: 1, clickCount: 1, pressure: 1),
                                        "Failed to construct local context event")
                let menu = try require(reader.menu(for: event), "Missing sent-citation menu")
                let titles = menu.items.map(\.title)
                try check(titles == ["为所选内容添加标签", "复制", "全选"] && menu.items.allSatisfy(\.isEnabled),
                          "Sent citation opened the wrong menu: \(titles)")
                let bookmark = try require(menu.items[0].representedObject as? AIAnswerSelection, "Missing citation bookmark selection")
                let copy = try require(menu.items[1].representedObject as? NSValue, "Missing citation copy range")
                let scope = try require(menu.items[2].representedObject as? NSValue, "Missing citation select-all scope")
                try check(bookmark.turnId == turnID && bookmark.quote == "清晨开始" && copy.rangeValue == phrase &&
                          scope.rangeValue.location == range.location && NSMaxRange(scope.rangeValue) == NSMaxRange(range) + 1,
                          "Citation menu did not preserve its original local scope")
                citationMenus.append(titles)
            }
            func lineRect(_ range: NSRange) -> NSRect {
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return rect.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            }
            func inkAxis(_ range: NSRange) throws -> CGFloat {
                let value = try require(reader.textStorage?.attributedSubstring(from: range), "Missing ink sample")
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(value), .useGlyphPathBounds)
                return lineRect(range).minY + layout.location(forGlyphAt: glyph).y -
                    ink.midY
            }
            clip.scroll(to: .zero)
            scrolling.reflectScrolledClipView(clip)
            let (overlay, bitmap) = try paintReadingOverlay(pane)
            let overlayLeft = overlay.convert(.zero, to: pane).x
            func ordinalInk(for range: NSRange) throws -> NSRect {
                let inkY = try inkAxis(range)
                let origin = clip.bounds.origin
                let needsScroll = inkY - 12 < clip.documentVisibleRect.minY || inkY + 13 > clip.documentVisibleRect.maxY
                if needsScroll {
                    clip.scroll(to: clip.constrainBoundsRect(NSRect(x: origin.x, y: inkY - 32,
                                                                   width: clip.bounds.width, height: clip.bounds.height)).origin)
                    scrolling.reflectScrolledClipView(clip)
                }
                defer {
                    if needsScroll { clip.scroll(to: origin); scrolling.reflectScrolledClipView(clip) }
                }
                let sample = needsScroll ? try paintReadingOverlay(pane).1 : bitmap
                let point = overlay.convert(NSPoint(x: 0, y: inkY), from: reader)
                let expected = Int(point.y.rounded())
                let lower = max(0, expected - 12), upper = min(sample.pixelsHigh, expected + 13)
                try check(lower < upper, "Ordinal is outside the painted viewport at \(width): \(point)")
                let yRange = lower..<upper
                var rows: [Int] = []
                var columns: [Int] = []
                for y in yRange {
                    for x in 0..<48 where (sample.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
                        rows.append(y)
                        columns.append(x)
                    }
                }
                let left = try require(columns.min(), "The hidden overlay did not paint an ordinal at \(point)")
                let right = columns.max() ?? left
                let top = rows.min() ?? 0
                let bottom = rows.max() ?? top
                let box = NSRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
                try check(abs(box.midY - point.y) <= 1.25 && abs(box.maxX + overlayLeft - 46) <= 2,
                          "Ordinal ink placement differs from the question at \(width): \(box) / \(point)")
                return box.offsetBy(dx: overlayLeft, dy: 0)
            }
            let firstOrdinal = try ordinalInk(for: question)
            let citationOrdinal = try ordinalInk(for: NSRange(location: second.location, length: 30))
            let headingRange = text.range(of: heading)
            let headingNumber = text.range(of: "[1:1]")
            let headingDelta = try inkAxis(headingNumber) - inkAxis(headingRange)
            try check(abs(headingDelta) < 1.5, "Visible heading number axis differs by \(headingDelta)")
            let footerWidth = try laneWidth(footer)
            try check(abs(footerWidth - (width - 74)) < 0.5, "Footer has the wrong width: \(footerWidth)")
            let footerRow = lineRect(footer)
            let footerOrigin = overlay.convert(footerRow.origin, from: reader)
            let lower = max(0, Int(footerOrigin.y)), upper = min(bitmap.pixelsHigh, Int(footerOrigin.y + 60))
            try check(lower < upper, "Footer is outside the painted viewport: \(footerOrigin)")
            let dividerY = try require((lower..<upper).first { y in
                let left = Int(56 - overlayLeft), right = Int(width - 19 - overlayLeft)
                return (bitmap.colorAt(x: left - 1, y: y)?.alphaComponent ?? 0) < 0.2 &&
                    (bitmap.colorAt(x: right + 1, y: y)?.alphaComponent ?? 0) < 0.2 &&
                    (left...right).allSatisfy { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.2 }
            }, "Footer divider did not end at the reading guide: \(footerRow)")
            func paneX(_ x: CGFloat) -> CGFloat { reader.convert(NSPoint(x: x, y: 0), from: pane).x }
            let footerPoint = NSPoint(x: paneX(width - 19), y: footerRow.midY)
            let footerMenu = try require(reader.menu(for: pointer(footerPoint, in: reader, window: window)),
                                         "Missing footer menu at right edge")
            try check(footerMenu.items.map(\.title) == ["整理这一轮", "请 AI 改这一轮", "编辑历史"],
                      "Footer opened the wrong menu")
            let outside = try pointer(NSPoint(x: paneX(45), y: footerPoint.y), in: reader, window: window)
            try check(reader.menu(for: outside) == nil, "Left gutter leaked a footer menu")
            let folded = text.range(of: "[4]")
            let foldRow = lineRect(folded)
            let previous = clip.bounds.origin
            if !clip.documentVisibleRect.contains(NSPoint(x: paneX(9), y: foldRow.midY)) {
                clip.scroll(to: NSPoint(x: previous.x, y: max(0, foldRow.maxY - clip.bounds.height + 4)))
                scrolling.reflectScrolledClipView(clip)
            }
            let outsideFold = try pointer(NSPoint(x: paneX(7), y: foldRow.midY), in: reader, window: window, button: .leftMouseDown)
            let insideFold = try pointer(NSPoint(x: paneX(9), y: foldRow.midY), in: reader, window: window, button: .leftMouseDown)
            let foldHit = [reader.foldClick?(outsideFold), reader.foldClick?(insideFold)]
            try check(foldHit == [false, true],
                      "Folded row did not follow the left edge at \(width): \(foldHit), row=\(foldRow), viewport=\(clip.documentVisibleRect)")
            clip.scroll(to: previous)
            scrolling.reflectScrolledClipView(clip)
            try check(!window.isVisible, "Probe ordered a window")
            samples.append(["paneWidth": width, "leftEdges": positions, "answerWidth": answerLaneWidth,
                            "tableWidth": tableRect.width, "citationWidth": citationLaneWidth, "citationLines": citationLines,
                            "tableDocumentWidth": documentWidth, "citationMenus": citationMenus,
                            "footerWidth": footerWidth, "footerRowHeight": footerRow.height,
                            "footerDividerOffset": CGFloat(dividerY) - footerOrigin.y, "headingInkDelta": headingDelta,
                            "readerRegions": [outerBox, historyBox, clipBox, railBox].map { [$0.minX, $0.width] },
                            "emptyClipWidth": emptyClipWidth,
                            "questionOrdinalInk": [firstOrdinal.minX, firstOrdinal.minY, firstOrdinal.width, firstOrdinal.height],
                            "citationOrdinalInk": [citationOrdinal.minX, citationOrdinal.minY, citationOrdinal.width, citationOrdinal.height],
                            "footerMenu": footerMenu.items.map(\.title), "foldedLeftHit": 9])
        }
        try printJSON(samples)
    }

    private static func measure() async throws {
        let notebook = try fixture()
        var samples: [[String: Any]] = []
        for width: CGFloat in [620, 430] {
            let (window, pane, reader) = try makeHost(width: width)
            let baseline = heap()
            let clock = ContinuousClock()
            let start = clock.now
            pane.show(notebook)
            pane.layoutSubtreeIfNeeded()
            if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
            let initial = clock.now
            try await settle(pane, reader: reader)
            if !CommandLine.arguments.contains("--without-paint") {
                _ = try paintReadingOverlay(pane, reader: reader)
            }
            let complete = clock.now
            let controls = descendants(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            samples.append(["paneWidth": width, "initialMilliseconds": milliseconds(start.duration(to: initial)),
                            "settledMilliseconds": milliseconds(start.duration(to: complete)) - 135,
                            "visibleControls": controls, "heapDeltaBytes": heap() - baseline])
            try check(!window.isVisible, "Probe ordered a window")
        }
        try printJSON(samples)
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func printJSON(_ value: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
    }
}
