import AppKit
import CoreText
import Darwin

@MainActor private final class FoldGeometryWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum FoldGeometryProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(CommandLine.arguments.contains("--edge-open") ? .prohibited : .accessory)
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
        let edge = CommandLine.arguments.contains("--edge-open")
        let frame = NSRect(x: -2800, y: 75, width: edge ? 780 : 876, height: 727)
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
        #if FOLD_NATIVE_SURFACES
        if edge { return try await openAtViewportEdge(pane: pane, window: window, reader: reader, scroll: roller) }
        #endif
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
    private static func edgeNotebook(_ id: String) throws -> AINotebook {
        let turns: [[String: Any]] = (1...39).map { i in
            let question = i == 39 ? "末轮短问。" : i >= 9 ? "折叠夹具第 \(i) 轮。" : "合成提问 \(i)。"
            let body: String
            if i == 1 {
                body = (1...90).map { "首轮长文 " + String(format: "%02d", $0) + "。后文记录已知条件。" }.joined(separator: "\n\n")
            } else if i == 3 { body = "合成短答 3，保留正常阅读内容。" }
            else { body = i == 39 ? "末轮短答。" : "短答。" }
            let segment: [String: Any] = ["id": "answer-\(i)", "kind": "final", "text": body, "revision": "original"]
            var turn: [String: Any] = ["id": "turn-\(i)", "question": question, "answer": body, "incomplete": false,
                                       "sentTime": "2026-12-07 (+8) 13:48:00 发送", "answerTime": "2026-12-07 (+8) 13:48:06 答复",
                                       "collapsed": (2...38).contains(i), "segments": [segment],
                                       "references": [], "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
            if (6...8).contains(i) { turn["foldGroup"] = "later-compact" }
            if i == 3 {
                turn["sentQuestion"] = ["segmentId": "sent-3", "revision": "original",
                    "rows": [["index": 1, "prefix": "#1 · 合成引文：", "copyText": "回源标记",
                              "parts": [["text": "回源标记", "display": false]]]]]
                turn["references"] = [["id": "sent-3-1", "ownerId": "turn:turn-3:1", "title": "合成引文",
                                        "text": "回源标记", "selected": true, "protected": false, "selectionLocked": false,
                                        "sources": [], "pdfBlocks": [], "imageCount": 0, "readingNumber": 1]]
            }
            return turn
        }
        let conversation: [String: Any] = ["id": id, "title": "轮次布局合成夹具", "draft": "保留输入稿", "turns": turns,
                                           "permission": "readOnly", "references": [], "attachments": [], "children": []]
        return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(
            withJSONObject: ["activeConversationId": id, "conversations": [conversation]]))
    }

    static func openAtViewportEdge(pane: AIWorkspaceView, window: NSWindow, reader: AIReadingTextView,
                                   scroll: NSScrollView) async throws -> [String: Any] {
        let historical = CommandLine.arguments.contains("--historical")
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var trials: [[String: Any]] = []
        for startY in [CGFloat(-10), 46] {
            pane.applyTheme(dark: true)
            pane.show(try edgeNotebook("edge-\(startY)"))
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            let fold = try geometry(characterRange("[3]", in: reader), in: reader).line
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = fold.minY - startY
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            pane.layoutSubtreeIfNeeded()
            let baseY = scroll.documentVisibleRect.minY
            let rowY = fold.minY - baseY
            try check(abs(rowY - startY) < 0.5, "could not position folded row: \(rowY) instead of \(startY)")
            let point = NSPoint(x: reader.convert(NSPoint(x: 78, y: 0), from: pane).x,
                                y: baseY + startY + (startY < 0 ? 17 : 7))
            let viewPoint = reader.convert(point, to: nil)
            let hit = pane.hitTest(pane.superview?.convert(viewPoint, from: nil) ?? viewPoint)
            let control = try require(hit as? AITurnFoldFocusTarget, "pointer did not hit the native folded row: \(String(describing: hit))")
            try check(control.part == .row && control.turnID == "turn-3", "wrong row received the click")
            func mouse(_ count: Int) throws {
                let event = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: viewPoint,
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    eventNumber: count, clickCount: count, pressure: 1), "could not produce native double click")
                control.mouseDown(with: event)
            }
            try mouse(1)
            try check(window.firstResponder === scroll && scroll.documentVisibleRect.minY == baseY,
                      "folded row single click changed viewport or focus")
            let before = heap()
            let began = ContinuousClock.now
            try mouse(2)
            pane.layoutSubtreeIfNeeded()
            func state(at delay: Int) throws -> [String: Any] {
                let visible = scroll.documentVisibleRect
                let questionRange = try characterRange("合成提问 3。", in: reader)
                let answerRange = try characterRange("合成短答 3，保留正常阅读内容。", in: reader)
                let question = try geometry(questionRange, in: reader).line.minY
                let body = try geometry(answerRange, in: reader).line.minY
                let text = reader.string as NSString
                let timestamp = text.range(of: "2026-12-07 (+8) 13:48:00 发送", options: [], range: NSRange(location: NSMaxRange(questionRange),
                                      length: answerRange.location - NSMaxRange(questionRange)))
                try check(timestamp.location != NSNotFound, "unfolded turn lost the send timestamp")
                let sentInk = try geometry(timestamp, in: reader)
                let sent = sentInk.line.minY
                let point = NSPoint(x: 12, y: visible.minY + 1)
                let offset = reader.characterIndexForInsertion(at: point)
                let line = offset < text.length ? text.substring(with: text.lineRange(for: NSRange(location: offset, length: 0))) : ""
                let elapsed = began.duration(to: .now).components
                return ["delayMS": delay, "elapsedMS": Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15,
                        "scrollY": visible.minY, "questionY": question - visible.minY, "sentY": sent - visible.minY,
                        "sentBaselineY": sentInk.baseline - visible.minY, "answerY": body - visible.minY,
                        "visibleTopLine": line.trimmingCharacters(in: .whitespacesAndNewlines),
                        "focusInViewport": window.firstResponder === scroll,
                        "netLiveBytes": heap() - before,
                        "visibleControls": views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            }
            var frames = [try state(at: 0)]
            var previous = 0
            for delay in [50, 200, 750] {
                try await Task.sleep(for: .milliseconds(delay - previous))
                pane.layoutSubtreeIfNeeded()
                frames.append(try state(at: delay))
                previous = delay
            }
            try check(reader.string.contains("合成提问 3。") && !reader.string.contains("合成提问 2。") &&
                      !reader.string.contains("合成提问 4。") && reader.string.contains("[6 ~ 8]"), "unfolding changed other rows")
            if !historical {
                let expectedSent = startY + 59.247
                let expectedTop = startY < 0 ? "[3]" : "[2]"
                try check(frames.allSatisfy { frame in
                    abs((frame["sentY"] as? CGFloat ?? 0) - expectedSent) < 0.25 &&
                    abs((frame["sentBaselineY"] as? CGFloat ?? 0) - expectedSent - 20.893) < 0.25 &&
                    (frame["visibleTopLine"] as? String)?.hasPrefix(expectedTop) == true &&
                    frame["focusInViewport"] as? Bool == true
                }, "Expansion moved the viewport or sent timestamp: \(frames)")
            }
            let draft = views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }
            try check(draft?.string == "保留输入稿", "unfolding changed the original draft")
            trials.append(["foldedRowY": rowY, "clickY": point.y - baseY, "initialScrollY": baseY,
                           "frames": frames])
        }
        try check(foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier, "probe changed foreground app")
        return ["trials": trials, "metrics": [:]]
    }

    static func verifyGeometry(_ row: [String: Any], fixture: String, number: String, panelWidth: CGFloat, overlayX: CGFloat) throws {
        let control = row["paintedControl"] as! [CGFloat]
        try check(near(control[0], 8) && near(control[2], panelWidth - 26) && near(control[3], 28.125),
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
            expected = [[ruleX, 13.5625, 72], [rightRule, 13.5625, panelWidth - 18 - rightRule]]
        } else {
            try check(row["paintedHint"] == nil, "the middle or lone row emitted an extra group command")
            expected = [[ruleX, 13.5625, panelWidth - 18 - ruleX]]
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
