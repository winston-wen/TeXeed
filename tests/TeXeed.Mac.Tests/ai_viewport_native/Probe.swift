import AppKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let args = CommandLine.arguments
        let width = CGFloat(Int(args[2]) ?? 876)
        let argument = CGFloat(Double(args[3]) ?? 0)
        let mode = args[4]
        let candidate = env["TEXEED_VIEWPORT_NATIVE"] == "1"
        let window = NSWindow(contentRect: NSRect(x: -1700, y: -1400, width: width, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reading text")
        let composer = try need(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "composer")
        let scroll = try need(reader.enclosingScrollView, "reading viewport")
        let layout = try need(reader.layoutManager, "reading layout")
        let container = try need(reader.textContainer, "reading text container")
        let clip = scroll.contentView
        let before = heap()
        let start = ContinuousClock.now
        controller.show(root: args[1], selecting: "root")
        try await until("actual text and existing draft") {
            reader.string.contains(mode == "hundred" ? "请说明第100轮" : "问题第07轮") && composer.string == "保留未发送的文字"
        }
        pane.layoutSubtreeIfNeeded()
        let load = ms(start)

        func lineY(_ text: String) throws -> CGFloat {
            let range = (reader.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "reading marker missing: " + text)
            layout.ensureLayout(forCharacterRange: range)
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + reader.textContainerOrigin.y
        }
        func observedTop() -> String {
            let origin = reader.textContainerOrigin
            let position = NSPoint(x: 56 - origin.x, y: max(0, clip.bounds.minY - origin.y))
            let glyph = min(layout.glyphIndex(for: position, in: container), layout.numberOfGlyphs - 1)
            var line = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            return (reader.string as NSString).substring(with: layout.characterRange(forGlyphRange: line, actualGlyphRange: nil))
        }
        func wheel(_ y: Int32) throws {
            let cg = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: y,
                                      wheel2: 0, wheel3: 0), "trackpad event")
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            scroll.scrollWheel(with: try need(NSEvent(cgEvent: cg), "native wheel event"))
        }
        func dismiss() async {
            controller.close()
            await controller.finishCleanup()
        }
        if mode == "hundred" {
            try await Task.sleep(for: .milliseconds(800))
            clip.scroll(to: .zero)
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(800))
            func sweep(_ delta: Int32) async throws -> [String: Any] {
                let initial = heap()
                var times = [Double](), questions = [Int]()
                let start = ContinuousClock.now
                func recordVisibleQuestions() {
                    let visible = layout.glyphRange(forBoundingRect: clip.bounds.offsetBy(
                        dx: -reader.textContainerOrigin.x, dy: -reader.textContainerOrigin.y), in: container)
                    let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
                    let body = (reader.string as NSString).substring(with: characters)
                    for part in body.components(separatedBy: "请说明第").dropFirst() {
                        guard let number = Int(part.prefix(while: { $0.isNumber })) else { continue }
                        if questions.last != number { questions.append(number) }
                    }
                }
                recordVisibleQuestions()
                for _ in 0..<2400 {
                    let old = clip.bounds.minY
                    let tick = ContinuousClock.now
                    try wheel(delta)
                    await Task.yield()
                    pane.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    times.append(ms(tick))
                    let newY = clip.bounds.minY
                    recordVisibleQuestions()
                    let edge = delta < 0 ? newY >= reader.frame.height - clip.bounds.height - 1 : newY <= 1
                    try check(edge || (newY - old) * CGFloat(delta) < 0, "wheel reversed at \(old) -> \(newY)")
                    if edge { break }
                    try await Task.sleep(for: .milliseconds(12))
                }
                let expected = Array(1...100)
                try check(questions == (delta < 0 ? expected : Array(expected.reversed())), "turns \(questions)")
                let top = observedTop(), y = clip.bounds.minY
                try await Task.sleep(for: .milliseconds(1000))
                try check(top == observedTop() && abs(clip.bounds.minY - y) < 1, "delayed movement")
                return ["inputMs": times, "visited": questions.count, "top": top, "offset": y,
                        "netHeapBytes": heap() - initial, "settledMs": ms(start),
                        "controls": views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            }
            let forward = try await sweep(-360)
            let reverse = try await sweep(360)
            await dismiss()
            let result: [String: Any] = ["loadMs": load, "down": forward, "up": reverse]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            return
        }
        if mode == "legacy-bounds" || mode == "legacy-deep" || mode == "legacy-measure" {
            let firstOffset = clip.bounds.minY
            let firstExtent = reader.frame.height
            let visibleHeight = clip.bounds.height
            func sample() -> [String: Any] {
                let offset = clip.bounds.minY
                let extent = reader.frame.height
                let origin = reader.textContainerOrigin
                let position = NSPoint(x: 56 - origin.x, y: max(0, offset - origin.y))
                let glyph = min(layout.glyphIndex(for: position, in: container), layout.numberOfGlyphs - 1)
                var line = NSRange()
                let frame = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
                let range = layout.characterRange(forGlyphRange: line, actualGlyphRange: nil)
                return ["offset": offset, "extent": extent, "topLine": (reader.string as NSString).substring(with: range),
                        "topLineY": frame.minY + origin.y - offset]
            }
            var readings: [[String: Any]] = []
            var restoredAt: Double?
            if mode != "legacy-bounds" {
                readings.append(sample())
                try await until("the absolute viewport restore finished") {
                    let pending = Mirror(reflecting: pane).children.first { $0.label == "pendingViewport" }?.value
                    return !(pending is AIReadingPosition)
                }
                restoredAt = ms(start)
                if mode == "legacy-deep" {
                    try await Task.sleep(for: .milliseconds(750))
                    readings.append(sample())
                    try await Task.sleep(for: .milliseconds(750))
                } else {
                    try await Task.sleep(for: .milliseconds(120))
                }
                readings.append(sample())
            }
            let stable = ms(start)
            let controls = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let bytes = heap() - before
            let savedOffset = clip.bounds.minY
            layout.ensureLayout(for: container)
            pane.layoutSubtreeIfNeeded()
            let group = try lineY("[2 ~ 4]")
            let longTurn = try lineY("问题第07轮")
            let tail = try lineY("问题第12轮")
            let lastLine = try lineY("第 12 轮第 12 段")
            let bottom = clip.constrainBoundsRect(NSRect(x: 0, y: reader.frame.height + visibleHeight, width: clip.bounds.width,
                                                       height: visibleHeight)).minY
            if candidate && mode != "legacy-bounds" {
                try check(abs(savedOffset - min(argument, bottom)) < 0.55, "old offset did not reach its visible location: \(savedOffset) wanted \(argument), bottom \(bottom)")
                if argument > bottom {
                    try check(lastLine >= savedOffset && lastLine < savedOffset + visibleHeight, "the final visible paragraph did not reach the viewport")
                }
            }
            try check(reader.string.contains("[2 ~ 4]") && !reader.string.contains("问题第03轮"), "original group was changed")
            try check(composer.string == "保留未发送的文字", "draft moved")
            var result: [String: Any] = ["readings": readings, "firstOffset": firstOffset, "firstExtent": firstExtent,
                "height": visibleHeight, "loadedMs": load, "settledMs": stable, "savedOffset": savedOffset,
                "groupTop": group, "longTurnTop": longTurn, "tailTop": tail, "lastLineY": lastLine - savedOffset,
                "bottom": bottom, "netHeapBytes": bytes,
                "visibleControls": controls.filter { $0 is NSControl }.count, "visibleViews": controls.count]
            if let restoredAt { result["restoredMs"] = restoredAt }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            await dismiss()
            return
        }
        let target = mode == "group" ? "[2 ~ 4]" : "问题第07轮"
        let initial = try lineY(target) - clip.bounds.minY
        let pressOrigin = clip.bounds.minY
        if mode == "race" { try wheel(-40) }
        try await Task.sleep(for: .milliseconds(220))
        let settled = try lineY(target) - clip.bounds.minY
        let top = observedTop()
        let stable = ms(start)
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        try check(reader.string.contains("[2 ~ 4]") && !reader.string.contains("问题第03轮"), "compacted group was altered")
        try check(composer.string == "保留未发送的文字", "draft moved")
        if candidate {
            switch mode {
            case "group":
                try check(abs(settled) <= 0.55 && top.contains("[2 ~ 4]"), "group representative not at viewport edge: \(settled) / \(top)")
            case "expanded", "reopen":
                try check(abs(settled + argument) <= 0.55, "expanded turn did not restore relative inset: \(settled) / \(argument)")
            case "legacy":
                try check(abs(clip.bounds.minY - argument) <= 0.55, "legacy absolute position not restored")
            case "race":
                try check(abs(clip.bounds.minY - pressOrigin - 40) <= 0.55, "pending restoration overwrote newer wheel input")
            default: break
            }
        }
        let interaction = ContinuousClock.now
        if mode == "save" {
            let y = try lineY("问题第07轮")
            clip.scroll(to: NSPoint(x: 0, y: y + 480))
            scroll.reflectScrolledClipView(clip)
            for delta: Int32 in [-22, -17, 9, -28, 14] { try wheel(delta) }
            try check(abs(clip.bounds.minY - y - 524) < 0.55, "wheel did not reach the expected native viewport")
        }
        let active = ms(interaction)
        var durableMs: Double?
        if mode == "save", candidate {
            let url = URL(fileURLWithPath: try need(env["TEXEED_VIEWPORT_POSITION"], "isolated notebook path"))
            try await until("wheel viewport was not durable before closing") {
                guard let data = try? Data(contentsOf: url),
                      let position = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
                return position["TurnId"] as? String == "turn-07"
                    && abs((position["TurnOffset"] as? Double ?? 0) - 524) < 0.55
            }
            durableMs = ms(interaction)
        } else {
            try await Task.sleep(for: .milliseconds(420))
        }
        let after = try lineY(target) - clip.bounds.minY
        if candidate && mode != "save" {
            try check(abs(settled - after) <= 0.55, "late callback overwrote a settled restoration")
        }
        var measurements: [String: Any] = [
            "mode": mode, "width": Double(width), "initialRelativeY": Double(initial), "settledRelativeY": Double(settled),
            "lastRelativeY": Double(after), "lastOffset": Double(clip.bounds.minY), "topLine": top,
            "dispatchMs": active, "settledMs": stable, "loadedMs": load, "netHeapBytes": heap() - before,
            "visibleControls": visible.filter { $0 is NSControl }.count,
            "visibleViews": visible.count
        ]
        if let durableMs { measurements["durableMs"] = durableMs }
        let data = try JSONSerialization.data(withJSONObject: measurements, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        await dismiss()
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(name) }
        return value
    }
    private static func check(_ on: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !on() { throw Failure(message) }
    }
    private static func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure(what)
    }
}
