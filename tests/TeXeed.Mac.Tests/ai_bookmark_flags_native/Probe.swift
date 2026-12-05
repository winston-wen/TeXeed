import AppKit
import Darwin

@MainActor private final class BookmarkFlagWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor @main private enum BookmarkFlagProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let bytes = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: bytes, as: UTF8.self))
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
        let notebook = try JSONDecoder().decode(AINotebook.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let output = URL(fileURLWithPath: args[3])
        let baseline = args.contains("--baseline")
        let mute = args.contains("--mute")
        let functional = args.contains("--functional")
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = BookmarkFlagWindow(contentRect: NSRect(x: -4700, y: 45, width: 820, height: 850),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = try require(window.contentView, "missing host")
        let pane = AIWorkspaceView(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        pane.setProjectRoot(args[2])
        window.orderBack(nil)
        let reader = pane.fixtureReader
        let scroll = pane.fixtureScroll
        let overlay = pane.fixtureOverlay
        let clip = scroll.contentView
        let clock = ContinuousClock()
        let openStart = clock.now
        pane.show(notebook)
        try await settle(host)
        scrollTo(.zero)
        try await settle(host)
        let initialMilliseconds = elapsed(openStart.duration(to: clock.now)) - 100
        let formulaStart = clock.now
        for _ in 0..<180 {
            if pane.fixtureFormulaReady { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        try check(pane.fixtureFormulaReady, "the fixture formula is still waiting for layout")
        let formulaWaitMilliseconds = elapsed(formulaStart.duration(to: clock.now))
        if mute { pane.fixtureMuteFlags() }
        try await settle(host)
        let composer = try require(descendants(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "missing composer")
        try check(composer.string == "保留主输入草稿", "original composer draft changed")
        try check(notebook.conversations.first?.bookmarks?.count == 8, "fixture must have eight manually saved labels")

        func scrollTo(_ point: CGPoint) {
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: point, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
        }

        func flagLocations() -> [[Double]] {
            pane.fixtureFlags.map { [$0.x, $0.y] }
        }

        func assertFullFlags(_ phase: String) throws {
            guard !baseline && !mute else {
                try check(pane.fixtureFlags.isEmpty, "baseline unexpectedly contains flags")
                return
            }
            let flags = pane.fixtureFlags
            try check(flags.count == 6, "\(phase): expected six flags for eight labels, got \(flagLocations())")
            let cases = [("首问标记甲", 37.0, 16.0), ("第二问行标记", 21, 2), ("回答标记甲", 21, 2),
                         ("a+b", 21, 2), ("表格标记", 21, 2), ("末节标记", 21, 2)]
            for (phrase, left, top) in cases {
                let glyph = try require(pane.fixtureGlyph(phrase), "\(phase): \((phrase)) not laid out")
                let point = CGPoint(x: pane.fixtureTextLeading - left, y: glyph.minY + top)
                try check(flags.contains { abs($0.x - point.x) < 0.2 && abs($0.y - point.y) < 1.5 },
                          "\(phase): missing \(phrase) at \(point), have \(flags)")
            }
            for flag in flags {
                try check(flag.x + 0.375 >= overlay.bounds.minX && flag.x + 9.625 <= overlay.bounds.maxX,
                          "bookmark stroke exceeds the horizontal reading viewport")
                let hitPoint = overlay.convert(CGPoint(x: flag.x + 5, y: flag.y + 6), to: overlay.superview)
                try check(overlay.hitTest(hitPoint) == nil, "flag intercepts ordinary pointer hit")
            }
        }

        let source = (reader.string as NSString).range(of: "回答标记甲")
        try check(source.location != NSNotFound, "missing selected answer text")
        reader.setSelectedRange(source)
        try assertFullFlags("wide")
        let wide = flagLocations()
        let visibleControls = descendants(pane).compactMap { $0 as? NSControl }
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        var result: [String: Any] = ["wide": wide, "visibleControls": visibleControls, "initialMilliseconds": initialMilliseconds,
                                     "formulaWaitMilliseconds": formulaWaitMilliseconds]
        if functional {
            let pixels = try capture(pane: pane, output: output.appendingPathComponent("wide.png"))
            result["flagsWithPaintedInk"] = pixels
            try check(pixels == 6, "all six flags must paint their native path")
            let narrowGutterOrigin = try require(pane.fixtureNarrowGutterOrigin, "missing narrow-gutter measurement")
            try check(narrowGutterOrigin == CGPoint(x: 0, y: 16), "an inset narrower than the flag offset clips the stroke")
            result["clampedNarrowGutterOrigin"] = [narrowGutterOrigin.x, narrowGutterOrigin.y]
        }

        let beforeScroll = heap()
        let scrollStart = clock.now
        scrollTo(CGPoint(x: 0, y: reader.bounds.height))
        let immediateScrollHeap = heap() - beforeScroll
        try await settle(host)
        let afterScroll = elapsed(scrollStart.duration(to: clock.now)) - 50
        let scrollHeap = heap() - beforeScroll
        try check(clip.bounds.minY > 200 && pane.fixtureFlags.isEmpty, "old flags remained on another page")
        try check(reader.selectedRange() == source, "scrolling flags changed selected text")
        scrollTo(.zero)
        try await settle(host)

        let beforeResize = heap()
        let resizeStart = clock.now
        window.setContentSize(NSSize(width: 620, height: 850))
        let immediateResizeHeap = heap() - beforeResize
        try await settle(host)
        let resizeTime = elapsed(resizeStart.duration(to: clock.now)) - 50
        let resizeHeap = heap() - beforeResize
        try assertFullFlags("narrow")
        result["narrow"] = flagLocations()
        if functional {
            let pixels = try capture(pane: pane, output: output.appendingPathComponent("narrow.png"))
            try check(pixels == 6, "narrow view did not paint its six flags")
            result["narrowFlagsWithPaintedInk"] = pixels
            pane.fixtureToggleHeading("可折叠章节")
            try await settle(host)
            let flags = pane.fixtureFlags
            try check(!reader.string.contains("回答标记甲") && flags.count == 3, "fold retained hidden content's flags")
            result["folded"] = flagLocations()
            pane.fixtureToggleHeading("可折叠章节")
            try await settle(host)
            try assertFullFlags("reopened")
            result["reopened"] = flagLocations()
        }
        try check(composer.string == "保留主输入草稿", "reading operations changed the composer")
        try check(foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive,
                  "probe activated its hidden window")
        result["scrollMilliseconds"] = afterScroll
        result["scrollNetLiveBytes"] = scrollHeap
        result["scrollImmediateNetLiveBytes"] = immediateScrollHeap
        result["resizeMilliseconds"] = resizeTime
        result["resizeNetLiveBytes"] = resizeHeap
        result["resizeImmediateNetLiveBytes"] = immediateResizeHeap
        return result
    }

    private static func settle(_ view: NSView) async throws {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    private static func capture(pane: AIWorkspaceView, output: URL) throws -> Int {
        let overlay = pane.fixtureOverlay
        let bitmap = try require(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds), "no overlay bitmap")
        overlay.cacheDisplay(in: overlay.bounds, to: bitmap)
        let file = try require(bitmap.representation(using: .png, properties: [:]), "could not encode overlay")
        try file.write(to: output)
        let color = try require(pane.fixtureFlagColor.usingColorSpace(.deviceRGB), "could not convert flag color")
        let scale = CGFloat(bitmap.pixelsWide) / overlay.bounds.width
        func samples(at point: CGPoint, flipped: Bool) -> Int {
            var hits = 0
            for dx in 0...10 {
                for dy in 1...13 {
                    let x = Int((point.x + CGFloat(dx)) * scale)
                    let logicalY = Int((point.y + CGFloat(dy)) * scale)
                    let y = flipped ? bitmap.pixelsHigh - 1 - logicalY : logicalY
                    guard (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y),
                          let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if pixel.alphaComponent > 0.65,
                       abs(pixel.redComponent - color.redComponent) < 0.18,
                       abs(pixel.greenComponent - color.greenComponent) < 0.18,
                       abs(pixel.blueComponent - color.blueComponent) < 0.18 { hits += 1 }
                }
            }
            return hits
        }
        return max(pane.fixtureFlags.filter { samples(at: $0, flipped: false) >= 5 }.count,
                   pane.fixtureFlags.filter { samples(at: $0, flipped: true) >= 5 }.count)
    }

    private static func elapsed(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func require<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(reason) }
        return value
    }

    private static func check(_ assertion: Bool, _ reason: String) throws {
        guard assertion else { throw Failure(reason) }
    }
}
