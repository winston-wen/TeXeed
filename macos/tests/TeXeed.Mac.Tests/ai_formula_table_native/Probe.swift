import AppKit

@main @MainActor private enum Probe {
    private struct Problem: LocalizedError { let errorDescription: String? }

    private struct FormulaBox {
        let row: Int
        let frame: NSRect
        let baseline: CGFloat
        let fits: Bool

        var json: [String: Any] {
            ["row": row, "start": frame.minX, "end": frame.maxX, "top": frame.minY,
             "bottom": frame.maxY, "baseline": baseline, "fits": fits]
        }
    }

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
        let theme = args[2]
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 90, width: 880, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.applyTheme(dark: theme != "light")
        pane.setProjectRoot(args[1])
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(walk(pane).compactMap { $0 as? AIReadingTextView }.first, "outer reader")
        let outer = try require(reader.enclosingScrollView, "outer viewport")
        let storage = try require(reader.textStorage, "outer storage")
        let memoryStart = heap()
        let started = ContinuousClock.now
        controller.show(root: args[1], selecting: "root")
        var anchor: (AIReadingTable, NSRange)?
        try await until("no table appeared") {
            storage.enumerateAttribute(.texeedEmbeddedTable, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let table = (value as? NSTextView)?.enclosingScrollView as? AIReadingTable {
                    anchor = (table, range)
                    stop.pointee = true
                }
            }
            return anchor != nil
        }
        let (table, range) = try require(anchor, "table anchor")
        let hostLayout = try require(reader.layoutManager, "outer layout")
        let hostContainer = try require(reader.textContainer, "outer text container")
        let tv = try require(table.textView as? AIReadingTextView, "table reader")
        let layout = try require(tv.layoutManager, "table layout")
        let container = try require(tv.textContainer, "table text container")
        let text = try require(tv.textStorage, "table storage")

        func revealTable() {
            hostLayout.ensureLayout(forCharacterRange: range)
            let glyphs = hostLayout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = hostLayout.boundingRect(forGlyphRange: glyphs, in: hostContainer)
            let clip = outer.contentView
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
            clip.scroll(to: NSPoint(x: 0, y: max(0, box.minY + reader.textContainerOrigin.y - 28)))
            outer.reflectScrolledClipView(clip)
            pane.layoutSubtreeIfNeeded()
        }

        revealTable()
        try await until("table formulas did not resolve") {
            revealTable()
            guard table.superview != nil else { return false }
            var count = 0
            var resolved = true
            text.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                if let formula = value as? AIFormulaGroup {
                    count += 1
                    resolved = resolved && formula.isResolved
                }
            }
            return count >= 6 && resolved
        }
        let load = ms(started)
        let composer = try require(walk(pane).compactMap { $0 as? AIComposer }.first, "composer")

        func fragment(at offset: Int) -> (NSRect, NSPoint, Int) {
            let glyph = layout.glyphIndexForCharacter(at: offset)
            let frame = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = layout.location(forGlyphAt: glyph)
            return (frame, NSPoint(x: frame.minX + location.x, y: frame.minY + location.y), glyph)
        }

        func sweeps(header: Int, last: Int) throws -> [String: Any] {
            func caretPoint(_ offset: Int, fraction: CGFloat) -> NSPoint {
                let (line, origin, glyph) = fragment(at: offset)
                let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                return tv.convert(NSPoint(x: origin.x + box.width * fraction, y: line.midY), to: nil)
            }
            func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1), "mouse event")
            }
            func sweep(from first: NSPoint, to final: NSPoint) throws {
                NSApp.postEvent(try event(.leftMouseUp, final), atStart: true)
                for step in (1...8).reversed() {
                    let f = CGFloat(step) / 8
                    let point = NSPoint(x: first.x + (final.x - first.x) * f, y: first.y + (final.y - first.y) * f)
                    NSApp.postEvent(try event(.leftMouseDragged, point), atStart: true)
                }
                tv.mouseDown(with: try event(.leftMouseDown, first))
            }
            let start = ContinuousClock.now
            _ = window.makeFirstResponder(composer)
            let startedInComposer = window.firstResponder === composer
            let outerY = outer.contentView.bounds.minY
            tv.setSelectedRange(NSRange(location: header, length: 0))
            try sweep(from: caretPoint(header, fraction: 0.1), to: caretPoint(last, fraction: 0.8))
            let first = tv.formattedSelectionForClipboard() ?? ""
            let firstRange = tv.selectedRange()
            let previousOffset = table.contentView.bounds.minX
            try sweep(from: caretPoint(header + 1, fraction: 0.1), to: caretPoint(header + 2, fraction: 0.9))
            let second = tv.selectedRange()
            return ["first": first, "firstRange": [firstRange.location, firstRange.length],
                    "secondRange": [second.location, second.length],
                    "second": (tv.string as NSString).substring(with: second),
                    "startedInComposer": startedInComposer, "focus": window.firstResponder === tv,
                    "scrollDrift": table.contentView.bounds.minX - previousOffset, "verticalDrift": outer.contentView.bounds.minY - outerY,
                    "ms": ms(start)]
        }
        var captures: [[String: Any]] = []
        var resizeMs = 0.0
        for width in [880, 480] {
            let resizing = ContinuousClock.now
            // Match KUMA's inner Markdown viewports in the standalone Mac AI pane.
            window.setContentSize(NSSize(width: width - 13, height: 720))
            pane.layoutSubtreeIfNeeded()
            revealTable()
            await Task.yield()
            revealTable()
            resizeMs += ms(resizing)
            table.scrollHorizontally(to: table.documentWidth)
            layout.ensureLayout(for: container)
            var columns: [CGFloat] = []
            var boxes: [FormulaBox] = []
            var headerSource = ""
            var header: Int?
            var last: Int?
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { item, span, _ in
                guard let style = item as? NSParagraphStyle, let block = style.textBlocks.last as? NSTextTableBlock else { return }
                if block.startingRow == 0 {
                    columns.append(block.value(for: .width) + 18)
                    if block.startingColumn == 2 {
                        header = span.location
                        headerSource = (text.string as NSString).substring(with: span)
                    }
                }
                if block.startingColumn != 2 { return }
                text.enumerateAttribute(.attachment, in: span) { item, piece, _ in
                    guard let image = item as? NSTextAttachment,
                          text.attribute(.texeedFormulaGroup, at: piece.location, effectiveRange: nil) is AIFormulaGroup else { return }
                    let (_, point, _) = fragment(at: piece.location)
                    let x = point.x - table.contentView.bounds.minX
                    if block.startingRow == 3 { last = piece.location }
                    let frame = NSRect(x: x, y: point.y - image.bounds.height,
                                       width: image.bounds.width, height: image.bounds.height)
                    let fits = frame.minX >= -0.05 && frame.maxX <= table.contentView.bounds.width + 0.05
                    boxes.append(FormulaBox(row: block.startingRow, frame: frame, baseline: point.y + image.bounds.minY, fits: fits))
                }
            }
            var ink: [[Double]] = []
            if args[3] != "geometry", let bitmap = table.contentView.bitmapImageRepForCachingDisplay(in: table.contentView.bounds) {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                table.contentView.cacheDisplay(in: table.contentView.bounds, to: bitmap)
                let file = URL(fileURLWithPath: args[1]).deletingLastPathComponent().appendingPathComponent("table-\(width).png")
                try bitmap.representation(using: .png, properties: [:])?.write(to: file)
                if args[3] == "selection" {
                    let scale = CGFloat(bitmap.pixelsWide) / table.contentView.bounds.width
                    for box in boxes.map(\.frame) {
                        var hits = NSRect.null
                        for y in max(0, Int(box.minY * scale))..<min(bitmap.pixelsHigh, Int(ceil(box.maxY * scale))) {
                            for x in max(0, Int(box.minX * scale))..<min(bitmap.pixelsWide, Int(ceil(box.maxX * scale))) {
                                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                                let visible = theme == "light" ? pixel.greenComponent < 0.65 : pixel.greenComponent > 0.72
                                if pixel.alphaComponent > 0.6, visible {
                                    hits = hits.union(NSRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                                              width: 1 / scale, height: 1 / scale))
                                }
                            }
                        }
                        ink.append(hits.isNull ? [] : [hits.minX, hits.minY, hits.maxX, hits.maxY])
                    }
                }
            }
            let selection: [String: Any]
            if args[3] == "selection" {
                selection = try sweeps(header: require(header, "header"), last: require(last, "last formula"))
            } else { selection = [:] }
            let scrollEnd = table.contentView.bounds.minX
            let thumb = table.hasHorizontalScroller ? table.horizontalScroller?.rect(for: .knob) : nil
            var backscrollFits = false
            if args[3] == "long", width == 480 {
                table.scrollHorizontally(to: scrollEnd - 22)
                let shift = scrollEnd - table.contentView.bounds.minX
                backscrollFits = boxes.filter { $0.row == 3 }.allSatisfy {
                    $0.frame.minX + shift >= 0 && $0.frame.maxX + shift <= table.contentView.bounds.width
                }
            }
            captures.append(["width": width, "viewport": table.contentView.bounds.width, "clipHeight": table.contentView.bounds.height,
                             "height": table.bounds.height, "document": table.documentWidth, "columns": columns,
                             "scrollEnd": scrollEnd, "boxes": boxes.map(\.json), "selection": selection,
                             "headerSource": headerSource, "ink": ink, "backscrollFits": backscrollFits,
                             "thumb": thumb.map { [$0.minX, $0.width, $0.height] } ?? []])
        }
        try await Task.sleep(for: .milliseconds(520))
        let settled = ms(started)
        let views = walk(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let controls = views.filter { $0 is NSControl }.count
        let net = heap() - memoryStart
        controller.close()
        await controller.finishCleanup()
        return ["captures": captures, "loadMs": load, "resizeMs": resizeMs, "settledMs": settled,
                "visibleControls": controls, "netHeapBytes": net, "visibleViews": views.count]
    }

    private static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }

    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func until(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<900 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Problem(errorDescription: message)
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Problem(errorDescription: message) }
        return value
    }
}
