import AppKit
import CoreText
import Darwin

@MainActor private final class FoldGeometryWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum FoldGeometryProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    struct FoldFixture {
        let name: String
        let numbers: [String]
        let folded: ClosedRange<Int>
        let group: Bool

        func model() throws -> AINotebook {
            let turns: [[String: Any]] = (1...8).map { i in
                let body = "第 \(i) 轮普通答复。"
                let segment: [String: Any] = ["id": "answer-\(i)", "kind": "final", "text": body, "revision": "original"]
                var turn: [String: Any] = ["id": "turn-\(i)", "question": "问题 \(i)", "answer": body, "incomplete": false,
                                           "sentTime": "合成时间 发送", "answerTime": "合成时间 答复",
                                           "collapsed": folded.contains(i), "segments": [segment],
                                           "references": [], "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
                if group, folded.contains(i) { turn["foldGroup"] = "compact-" + name }
                return turn
            }
            let conversation: [String: Any] = ["id": "root", "title": "轮次布局合成夹具", "draft": "保留输入稿", "turns": turns,
                                               "permission": "readOnly", "references": [], "attachments": [], "children": []]
            return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(
                withJSONObject: ["activeConversationId": "root", "conversations": [conversation]]))
        }
    }

    static func run() async throws -> [String: Any] {
        let capture = CommandLine.arguments.contains("--capture")
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let frame = NSRect(x: -2800, y: 75, width: 876, height: 727)
        let window = FoldGeometryWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = pane
        if !CommandLine.arguments.contains("--no-window-order") { window.orderBack(nil) }
        defer { window.close() }
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing answer reader")
        let roller = try require(reader.enclosingScrollView, "missing native scroll clip")
        let overlay = try require(views(pane).compactMap { $0 as? AITurnFoldOverlay }.first, "missing fold paint layer")
        let data = [
            FoldFixture(name: "solo", numbers: ["[2]"], folded: 2...2, group: false),
            FoldFixture(name: "ordinary", numbers: ["[2]", "[3]", "[4]"], folded: 2...4, group: false),
            FoldFixture(name: "pair", numbers: ["[2, 3]"], folded: 2...3, group: true),
            FoldFixture(name: "triple", numbers: ["[2 ~ 4]"], folded: 2...4, group: true)
        ]
        let models = try data.map { try $0.model() }
        var snapshots: [[String: Any]] = []
        var focusVerified = false
        let before = heap(), started = ProcessInfo.processInfo.systemUptime
        for (fixture, model) in zip(data, models) {
            pane.applyTheme(dark: true)
            window.setContentSize(frame.size)
            pane.show(model)
            pane.layoutSubtreeIfNeeded()
            if capture {
                for (width, dark) in [(876.0, true), (520.0, true), (876.0, false), (520.0, false)] {
                    pane.applyTheme(dark: dark)
                    window.setContentSize(NSSize(width: width, height: frame.height))
                    pane.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(40))
                    let lead = try characterRange(fixture.numbers[0], in: reader)
                    let measurement = try geometry(lead, in: reader)
                    let clip = roller.contentView
                    var scroll = clip.bounds
                    scroll.origin.y = measurement.line.midY - scroll.height * 0.35
                    clip.scroll(to: clip.constrainBoundsRect(scroll).origin)
                    roller.reflectScrolledClipView(clip)
                    pane.layoutSubtreeIfNeeded()
                    var rows: [[String: Any]] = []
                    for number in fixture.numbers {
                        let range = try characterRange(number, in: reader)
                        let painted = try geometry(range, in: reader)
                        let overlayRow = reader.convert(painted.line, to: overlay)
                        let expectedDivider = dark ? [68, 58, 54] : [140, 149, 159]
                        #if FOLD_NATIVE_SURFACES
                        let runs = try foldLines(in: overlay, around: overlayRow, color: expectedDivider)
                        #else
                        let runs = try foldLines(in: overlay, around: overlayRow, color: nil)
                        #endif
                        let composed = (reader.string as NSString).lineRange(for: range)
                        let hints = ["收纳", "展开"].compactMap { candidate -> [String: Any]? in
                            let hint = (reader.string as NSString).range(of: candidate, options: [], range: composed)
                            guard hint.location != NSNotFound, let box = try? geometry(hint, in: reader) else { return nil }
                            let frame = reader.convert(box.glyph, to: pane)
                            return ["text": candidate, "frame": rect(frame), "baselineFromRowTop": box.baseline - painted.line.minY]
                        }
                        let previewPoint = NSPoint(x: clip.bounds.maxX - 18, y: painted.line.midY)
                        var row = [
                            "number": number, "rowInPanel": rect(reader.convert(painted.line, to: pane)),
                            "numberInPanel": rect(reader.convert(painted.glyph, to: pane)),
                            "baselineFromRowTop": painted.baseline - painted.line.minY, "ink": rect(painted.ink),
                            "rulesRelativeToRowTop": runs, "hints": hints,
                            "cursor": String(describing: reader.readingPointer(at: previewPoint)),
                            "color": painted.color
                        ] as [String: Any]
                        #if FOLD_NATIVE_SURFACES
                        let rendered = try require(views(overlay).compactMap { $0 as? AITurnFoldFocusTarget }.first {
                            $0.part == .row && $0.accessibilityLabel()?.hasPrefix(number + " ") == true
                        }, "no native focus surface for \(number)")
                        let target = rendered.convert(rendered.bounds, to: pane)
                        let numberOrigin = rendered.convert(rendered.paintedInkOrigin, to: pane)
                        row["paintedControl"] = rect(target)
                        row["paintedNumber"] = [numberOrigin.x, rendered.paintedInkOrigin.y]
                        if let hint = rendered.subviews.compactMap({ $0 as? AITurnFoldFocusTarget }).first {
                            row["paintedHint"] = rect(hint.convert(hint.bounds, to: pane))
                            row["paintedHintBaseline"] = [hint.convert(hint.paintedInkOrigin, to: pane).x, hint.paintedInkOrigin.y]
                        }
                        try verifyGeometry(row, fixture: fixture.name, number: number, panelWidth: width,
                                           overlayX: overlay.convert(overlay.bounds, to: pane).minX)
                        #endif
                        rows.append(row)
                    }
                    snapshots.append(["phase": fixture.name, "width": width, "theme": dark ? "dark" : "light", "rows": rows])
                    #if FOLD_NATIVE_SURFACES
                    if fixture.name == "ordinary", dark, width == 876 {
                        try await verifyFocus(pane: pane, window: window, overlay: overlay, reader: reader)
                        focusVerified = true
                        pane.show(model)
                        pane.layoutSubtreeIfNeeded()
                    }
                    #endif
                }
            }
        }
        pane.applyTheme(dark: true)
        window.setContentSize(NSSize(width: 520, height: frame.height))
        pane.layoutSubtreeIfNeeded()
        let dispatch = (ProcessInfo.processInfo.systemUptime - started) * 1000
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
        let settled = (ProcessInfo.processInfo.systemUptime - started) * 1000
        let bytes = heap() - before
        let controls = views(pane).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        if capture {
            let evidence = try JSONSerialization.data(withJSONObject: snapshots, options: [.sortedKeys, .prettyPrinted])
            try evidence.write(to: output.appendingPathComponent("fold-geometry.json"))
        }
        return ["snapshots": snapshots, "focusVerified": focusVerified,
                "metrics": ["dispatchMS": dispatch, "settledMS": settled, "liveBytesChanged": bytes,
                                                   "visibleControls": controls]]
    }

    #if FOLD_NATIVE_SURFACES
    static func verifyGeometry(_ row: [String: Any], fixture: String, number: String, panelWidth: CGFloat, overlayX: CGFloat) throws {
        let control = row["paintedControl"] as! [CGFloat]
        try check(near(control[0], 8) && near(control[2], panelWidth - 48) && near(control[3], 28.125),
                  "WPF folded row bounds differ: \(control)")
        let expectedNumberX: CGFloat = fixture == "pair" || fixture == "triple" ? 8 : 23.78667
        let numberAxis = row["paintedNumber"] as! [CGFloat]
        try check(near(numberAxis[0], expectedNumberX) && near(numberAxis[1], 20.8125), "round number paint position differs: \(numberAxis)")
        let expectedHintX: CGFloat? = fixture == "pair" ? 135.15667 : fixture == "triple" ? 145.30667
            : fixture == "ordinary" && number != "[3]" ? 131 : nil
        let rules = row["rulesRelativeToRowTop"] as! [[CGFloat]]
        let ruleX: CGFloat = fixture == "pair" ? 60.15667 : fixture == "triple" ? 70.30667 : 56
        let expected: [[CGFloat]]
        if let expectedHintX {
            let hint = try require(row["paintedHint"] as? [CGFloat], "missing WPF group hint")
            let hintAxis = row["paintedHintBaseline"] as! [CGFloat]
            try check(near(hint[0], expectedHintX) && near(hint[2], 41.6) && near(hint[3], 28.125) &&
                      near(hintAxis[0], expectedHintX + 8) && near(hintAxis[1], 18.8625),
                      "hint hit area or actual painting does not match WPF: \(hint), \(hintAxis)")
            let rightRule = expectedHintX + 41.6 + 3
            expected = [[ruleX, 13.5625, 72], [rightRule, 13.5625, panelWidth - 40 - rightRule]]
        } else {
            try check(row["paintedHint"] == nil, "the middle or lone row emitted an extra group command")
            expected = [[ruleX, 13.5625, panelWidth - 40 - ruleX]]
        }
        try check(rules.count == expected.count && zip(rules, expected).allSatisfy { actual, wpf in
            abs(actual[0] + overlayX - wpf[0]) <= 0.6 && abs(actual[1] - wpf[1]) <= 0.6 && abs(actual[2] - wpf[2]) <= 0.75
        }, "actual colored separator runs differ: \(rules), expected \(expected) with overlay x \(overlayX)")
    }

    static func verifyFocus(pane: AIWorkspaceView, window: NSWindow, overlay: AITurnFoldOverlay, reader: AIReadingTextView) async throws {
        func surface(_ part: AITurnFoldFocusTarget.Part, _ id: String) throws -> AITurnFoldFocusTarget {
            try require(views(overlay).compactMap { $0 as? AITurnFoldFocusTarget }
                .first { $0.part == part && $0.turnID == id }, "missing native target \(id) \(part)")
        }
        func key(_ key: UInt16, _ value: String) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     characters: value, charactersIgnoringModifiers: value,
                                                     isARepeat: false, keyCode: key), "missing key event")
            window.firstResponder?.keyDown(with: event)
        }
        let row = try surface(.row, "turn-2")
        let scroll = try require(reader.enclosingScrollView, "missing focusable reading viewport")
        let startOffset = scroll.contentView.bounds.origin
        func single(_ target: AITurnFoldFocusTarget) throws {
            let center = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let click = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                "missing single click event")
            target.mouseDown(with: click)
        }
        _ = window.makeFirstResponder(reader)
        try single(row)
        try check(window.firstResponder === scroll && scroll.contentView.bounds.origin == startOffset &&
                  !reader.string.contains("问题 2"),
                  "ordinary single click: responder \(String(describing: window.firstResponder)), offset \(startOffset) → \(scroll.contentView.bounds.origin), open \(reader.string.contains("问题 2"))")
        try single(try surface(.hint, "turn-2"))
        try check(window.firstResponder === scroll && scroll.contentView.bounds.origin == startOffset &&
                  !reader.string.contains("[2 ~ 4]"), "single-clicking a group hint changed state or took focus")
        _ = window.makeFirstResponder(row)
        try key(48, "\t")
        try check(window.firstResponder === reader && !reader.string.contains("问题 2"), "Tab from folded row did not focus the answer reader")
        _ = window.makeFirstResponder(row)
        try key(36, "\r")
        pane.layoutSubtreeIfNeeded()
        try check(reader.string.contains("问题 2"), "Enter did not expand the selected round")
        let timestamp = try surface(.timestamp, "turn-2")
        try check(window.firstResponder === timestamp, "Enter did not move native focus to the timestamp")
        try key(49, " ")
        pane.layoutSubtreeIfNeeded()
        let folded = try surface(.row, "turn-2")
        try check(window.firstResponder === folded && !reader.string.contains("问题 2"),
                  "Space on timestamp did not restore the folded focus target")
        _ = window.makeFirstResponder(try surface(.hint, "turn-2"))
        try key(49, " ")
        pane.layoutSubtreeIfNeeded()
        let expansion = try surface(.hint, "turn-2")
        try check(window.firstResponder === expansion && expansion.accessibilityLabel() == "展开" && reader.string.contains("[2 ~ 4]"),
                  "group hint did not switch to the expand command without losing native keyboard focus")
    }
    #endif

    struct GlyphGeometry {
        let line: NSRect
        let glyph: NSRect
        let ink: NSRect
        let baseline: CGFloat
        let color: [Int]
    }

    static func geometry(_ range: NSRange, in view: NSTextView) throws -> GlyphGeometry {
        let layout = try require(view.layoutManager, "no TextKit layout")
        let container = try require(view.textContainer, "no TextKit container")
        let storage = try require(view.textStorage, "no TextKit strings")
        layout.ensureLayout(forCharacterRange: range)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = view.textContainerOrigin
        let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        let glyph = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        let baseline = line.minY + layout.location(forGlyphAt: glyphs.location).y
        let bounds = AIReadingTypography.inkBounds(for: storage.attributedSubstring(from: range))
        let ink = NSRect(x: bounds.minX, y: baseline - bounds.maxY - line.minY, width: bounds.width, height: bounds.height)
        let color = (storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
        let rgb = color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent].map { Int(($0 * 255).rounded()) } } ?? []
        return GlyphGeometry(line: line, glyph: glyph, ink: ink, baseline: baseline, color: rgb)
    }

    static func foldLines(in overlay: NSView, around row: NSRect, color: [Int]?) throws -> [[CGFloat]] {
        let bounds = NSRect(x: 0, y: row.minY, width: overlay.bounds.width, height: row.height).intersection(overlay.bounds)
        guard !bounds.isEmpty else { return [] }
        let scale: CGFloat = 2
        let raster = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
            pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "unable to render fold overlay")
        raster.size = bounds.size
        overlay.cacheDisplay(in: bounds, to: raster)
        var best: [[CGFloat]] = []
        var painted = 0
        for y in 0 ..< raster.pixelsHigh {
            var runs: [[CGFloat]] = []
            var start: Int?
            for x in 0 ... raster.pixelsWide {
                var ink = false
                if x < raster.pixelsWide, let pixel = raster.colorAt(x: x, y: y), pixel.alphaComponent >= 0.4 {
                    if let color, let srgb = pixel.usingColorSpace(.sRGB) {
                        let channels = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
                        ink = zip(channels, color).allSatisfy { abs($0 * 255 - CGFloat($1)) <= 3 }
                    } else { ink = true }
                }
                if ink && start == nil { start = x }
                if !ink, let from = start {
                    if x - from > 20 { runs.append([CGFloat(from) / scale, CGFloat(y) / scale, CGFloat(x - from) / scale]) }
                    start = nil
                }
            }
            let drawn = Int(runs.reduce(0) { $0 + $1[2] } * scale)
            if drawn > painted { painted = drawn; best = runs }
        }
        return best
    }

    static func characterRange(_ value: String, in view: NSTextView) throws -> NSRange {
        let result = (view.string as NSString).range(of: value)
        guard result.location != NSNotFound else { throw Failure(errorDescription: "missing " + value) }
        return result
    }
    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    static func rect(_ box: NSRect) -> [CGFloat] { [box.minX, box.minY, box.width, box.height] }
    static func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.3 }
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(errorDescription: message) }
    }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
