import AppKit
import CoreText

@main @MainActor private enum Probe {
    private struct Problem: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
    private static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let emptyCell = args.contains("--empty-cell")
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 90, width: 876, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        let dark = args[2] != "light"
        pane.applyTheme(dark: dark)
        pane.setProjectRoot(args[1])
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(walk(pane).compactMap { $0 as? AIReadingTextView }.first, "transcript")
        let port = try require(reader.enclosingScrollView, "outer reading viewport")
        let manager = try require(reader.layoutManager, "reading layout")
        let container = try require(reader.textContainer, "reading container")
        let memoryStart = heap()
        let start = ContinuousClock.now
        controller.show(root: args[1], selecting: "root")
        try await until("loaded tables") { reader.string.contains(emptyCell ? "空白格补测。" : "表后正文 B1") }
        try await Task.sleep(for: .milliseconds(140))
        let load = ms(start)

        func glyphBox(_ range: NSRange) -> NSRect {
            manager.ensureLayout(forCharacterRange: range)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(
                dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func tableAnchors() throws -> [(AIReadingTable, NSRange)] {
            let storage = try require(reader.textStorage, "source storage")
            var anchors: [(AIReadingTable, NSRange)] = []
            storage.enumerateAttribute(.texeedEmbeddedTable, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let table = (value as? NSTextView)?.enclosingScrollView as? AIReadingTable { anchors.append((table, range)) }
            }
            let expected = emptyCell ? 1 : 2
            try check(anchors.count == expected, "expected \(expected) real Markdown tables, found \(anchors.count)")
            return anchors
        }
        func clickAndTab(_ cellReader: AIReadingTextView, at point: NSPoint) throws -> [String: Any] {
            func responder() -> String {
                if window.firstResponder === cellReader { return "table reader" }
                guard let view = window.firstResponder as? NSView else { return "window" }
                let name = view.accessibilityIdentifier()
                return name.isEmpty ? String(describing: type(of: view)) : name
            }
            let location = cellReader.convert(point, to: nil)
            func event(_ kind: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                    pressure: kind == .leftMouseDown ? 1 : 0), "visible cell click")
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            cellReader.mouseDown(with: try event(.leftMouseDown))
            let click = responder()
            let selection = (cellReader.string as NSString).substring(with: cellReader.selectedRange())
            let key = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48), "physical Tab")
            let start = ContinuousClock.now
            window.firstResponder?.keyDown(with: key)
            return ["clickFocus": click, "clickSelection": selection, "tabFocus": responder(), "tabDispatchMs": ms(start)]
        }
        if emptyCell {
            let composer = try require(walk(pane).compactMap { $0 as? AIComposer }.first, "composer")
            var captures: [[String: Any]] = []
            for width in [876, 450] {
                window.setContentSize(NSSize(width: width, height: 727))
                pane.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(145))
                let (table, _) = try tableAnchors()[0]
                let cellReader = try require(table.textView as? AIReadingTextView, "cell reader")
                let layout = try require(cellReader.layoutManager, "cell layout")
                let storage = try require(cellReader.textStorage, "cell text")
                var hit: NSPoint?
                storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                    guard let block = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock,
                          block.startingRow == 1 && block.startingColumn == 1,
                          (cellReader.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    let glyph = layout.glyphIndexForCharacter(at: range.location)
                    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let top = line.minY - block.width(for: .padding, edge: .minY)
                    let bottom = line.maxY + block.width(for: .padding, edge: .maxY) + block.width(for: .border, edge: .maxY)
                    hit = NSPoint(x: line.maxX + block.width(for: .padding, edge: .maxX) - 4.5, y: (top + bottom) / 2)
                }
                let point = try require(hit, "empty cell in the second column")
                try check(cellReader.visibleRect.contains(point), "empty cell hit point is clipped: \(point)")
                _ = window.makeFirstResponder(composer)
                var result = try clickAndTab(cellReader, at: point)
                let rail = try require(port.verticalScroller, "outer rail")
                result["pane"] = width
                result["hit"] = [point.x, point.y]
                result["verticalRailWidth"] = rail.frame.width
                result["verticalRailThumb"] = !rail.rect(for: .knob).isEmpty
                captures.append(result)
            }
            controller.close()
            await controller.finishCleanup()
            return ["captures": captures]
        }
        func lineInk(_ text: String) throws -> NSPoint {
            let range = (reader.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "missing " + text)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let offset = manager.location(forGlyphAt: glyph)
            return NSPoint(x: fragment.minX + offset.x + reader.textContainerOrigin.x,
                           y: fragment.minY + offset.y + reader.textContainerOrigin.y)
        }
        func hex(_ color: NSColor?) -> String {
            guard let s = color?.usingColorSpace(.sRGB) else { return "" }
            return String(format: "#%02X%02X%02X", Int((s.redComponent*255).rounded()),
                          Int((s.greenComponent*255).rounded()), Int((s.blueComponent*255).rounded()))
        }
        func values(table: AIReadingTable, id: String, focus: Bool) async throws -> [String: Any] {
            let tv = table.textView
            let storage = try require(tv.textStorage, "cell storage")
            let layout = try require(tv.layoutManager, "cell glyph layout")
            let cellContainer = try require(tv.textContainer, "cell container")
            let text = storage.string as NSString
            var rows: [Int: [(Int,[String: Any])]] = [:]
            var firstSelectable: NSPoint?
            storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { item, range, _ in
                guard let style = item as? NSParagraphStyle, let block = style.textBlocks.last as? NSTextTableBlock else { return }
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var lines: [[String: Any]] = []
                layout.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, glyphRange, _ in
                    let portion = NSIntersectionRange(glyphs, glyphRange)
                    guard portion.length > 0 else { return }
                    let whereGlyph = layout.location(forGlyphAt: portion.location)
                    let contents = layout.characterRange(forGlyphRange: portion, actualGlyphRange: nil)
                    let font = storage.attribute(.font, at: min(contents.location, storage.length-1), effectiveRange: nil) as? NSFont
                    let shape = CTLineCreateWithAttributedString(storage.attributedSubstring(from: contents))
                    let faces = (CTLineGetGlyphRuns(shape) as? [CTRun] ?? []).compactMap {
                        (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont
                    }.map(\.fontName)
                    if firstSelectable == nil, block.startingRow == 1 && block.startingColumn == 0 {
                        firstSelectable = NSPoint(x: frame.maxX - 3, y: frame.midY)
                    }
                    lines.append(["text": text.substring(with: contents).trimmingCharacters(in: .newlines),
                                  "firstX": frame.minX + whereGlyph.x,
                                  "top": frame.minY, "height": frame.height,
                                  "baseline": frame.minY + whereGlyph.y, "pointSize": font?.pointSize ?? 0,
                                  "font": font?.fontName ?? "", "inkFaces": faces])
                }
                guard !lines.isEmpty else { return }
                let right = block.width(for: .padding, edge: .maxX), left = block.width(for: .padding, edge: .minX)
                rows[block.startingRow, default: []].append((block.startingColumn, [
                    "width": block.value(for: .width) + left + right, "align": style.alignment.rawValue,
                    "lineMin": style.minimumLineHeight, "topPad": block.width(for: .padding, edge: .minY),
                    "bottomPad": block.width(for: .padding, edge: .maxY), "rowTop": (lines[0]["top"] as? CGFloat ?? 0) - block.width(for: .padding, edge: .minY),
                    "header": hex(block.backgroundColor), "lineColor": hex(block.borderColor(for: .maxY)),
                    "lines": lines]))
            }
            let ordered = rows.keys.sorted().map { ($0, rows[$0, default: []].sorted { $0.0 < $1.0 }.map(\.1)) }
            let rowTops = ordered.map { $0.1.first?["rowTop"] as? CGFloat ?? 0 } + [tv.bounds.height]
            let rowHeights = zip(rowTops.dropFirst(),rowTops).map { $0 - $1 }
            let columns = ordered.first?.1.compactMap { $0["width"] as? CGFloat } ?? []
            let rect = pane.convert(table.bounds, from: table)
            let at = reader.convert(table.bounds, from: table)
            let before = try lineInk("表前正文 " + id + "0")
            let after = try lineInk("表后正文 " + id + "1")
            let headGap = at.minY - before.y - 4.95
            let tailGap = after.y - 18.45 - at.maxY
            var focusResult: [String: Any] = ["clickFocus": "", "clickSelection": "", "tabFocus": "", "tabDispatchMs": 0]
            if focus, let firstSelectable, let t = tv as? AIReadingTextView {
                focusResult = try clickAndTab(t, at: firstSelectable)
            }
            let start = table.contentView.bounds.minX
            let marker = text.range(of: id == "A" ? "短行" : "末格", options: .backwards)
            try check(marker.location != NSNotFound, "missing final cell marker")
            let ink = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: marker, actualCharacterRange: nil), in: cellContainer)
            func textVisibility() -> (complete: Bool, partiallyVisible: Bool) {
                let clip = table.contentView.bounds
                let complete = clip.minX <= ink.minX && clip.maxX >= ink.maxX
                return (complete, !complete && clip.minX < ink.maxX && clip.maxX > ink.minX)
            }
            let beforeScroll = textVisibility()
            let scrollStart = ContinuousClock.now
            if table.hasHorizontalScroller {
                let input = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                                wheel1: 0, wheel2: -4000, wheel3: 0), "horizontal physical wheel")
                table.scrollWheel(with: try require(NSEvent(cgEvent: input), "wrapped horizontal wheel"))
            }
            let afterScroll = textVisibility()
            return ["id": id, "documentWidth": table.documentWidth, "viewport": table.bounds.width,
                    "paneX": rect.minX, "paneY": rect.minY, "rows": ordered.map(\.1), "rowHeights": rowHeights,
                    "leadingFromBody": at.minX - before.x,
                    "lastCellTextComplete": [beforeScroll.complete, afterScroll.complete],
                    "lastCellTextPartlyVisible": [beforeScroll.partiallyVisible, afterScroll.partiallyVisible],
                    "columns": columns, "precedingGap": headGap, "followingGap": tailGap,
                    "scrollStart": start, "scrollEnd": table.contentView.bounds.minX,
                    "railHeight": table.hasHorizontalScroller ? table.horizontalScroller?.frame.height ?? 0 : 0,
                    "scrollDispatchMs": ms(scrollStart)].merging(focusResult) { measured, _ in measured }
        }
        var captures: [[String: Any]] = []
        var resizeTotal: Double = 0
        for width in [876,450,876] {
            let resize = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 727))
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(145))
            resizeTotal += ms(resize)
            var data: [[String: Any]] = []
            for (index,pair) in try tableAnchors().enumerated() {
                let (table, anchor) = pair
                let y = glyphBox(anchor).minY
                port.contentView.scroll(to: NSPoint(x: 0, y: max(0, y-35)))
                port.reflectScrolledClipView(port.contentView)
                reader.needsLayout = true
                pane.layoutSubtreeIfNeeded()
                try await until("mounted table") { table.superview != nil && !table.visibleRect.isEmpty }
                try await Task.sleep(for: .milliseconds(20))
                let clip = table.contentView
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY))
                table.reflectScrolledClipView(clip)
                data.append(try await values(table: table, id: index == 0 ? "A" : "B", focus: index == 0))
            }
            let readingClip = port.contentView.convert(port.contentView.bounds, to: pane)
            let rail = port.verticalScroller.map { $0.convert($0.bounds, to: pane) } ?? .zero
            captures.append(["pane": width, "tables": data,
                             "readingClip": ["left": readingClip.minX, "width": readingClip.width],
                             "verticalRail": ["left": rail.minX, "width": rail.width]])
        }
        let controls = walk(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let net = heap() - memoryStart
        controller.close()
        await controller.finishCleanup()
        return ["captures": captures, "loadMs": load, "resizeMs": resizeTotal,
                "visibleControls": controls, "netHeapBytes": net]
    }
    private static func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let d=start.duration(to:.now).components
        return Double(d.seconds)*1000 + Double(d.attoseconds)/1e15
    }
    private static func heap() -> Int { var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use) }
    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<350 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Problem(errorDescription: message)
    }
    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Problem(errorDescription: message) }
    }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Problem(errorDescription: message) }
        return value
    }
}
