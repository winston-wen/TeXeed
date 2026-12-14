import AppKit
import Darwin

@MainActor private final class LiveWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let json = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let control = CommandLine.arguments.contains("--record")
        let window = LiveWindow(contentRect: NSRect(x: -4000, y: 90, width: 876, height: 727),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let surface = NSView(frame: NSRect(x: 0, y: 0, width: 876, height: 727))
        window.contentView = surface
        if CommandLine.arguments.contains("--decision") {
            return try await decision(window, surface, control)
        }
        var clicks = 0
        let footer = AIRetryReplyFooter(turn: "test") { _ in clicks += 1 }
        surface.addSubview(footer)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let views = all(footer)
        func part(_ suffix: String) throws -> NSView {
            try need(views.first { $0.accessibilityIdentifier() == "TeXeed.AI." + suffix }, suffix)
        }
        let stamp = try part("StoppedReplyStamp")
        let button = try need(try part("RetryTurn") as? NSButton, "retry button")
        let rule = try part("StoppedReplyRule")
        let row = try part("StoppedReplyRow")
        func box(_ view: NSView) -> [CGFloat] {
            let frame = view.convert(view.bounds, to: footer)
            return [56 + frame.minX, frame.minY, frame.width, frame.height]
        }
        let palette = Palette(dark: true)
        let text = "2026-12-07 (+8) 01:00:00 用户中止"
        func resize(_ width: CGFloat) {
            let h = footer.fit(stamp: text, showRetry: true, width: width - 74, palette: palette)
            footer.frame = NSRect(x: 56, y: 120, width: width - 74, height: h)
        }
        resize(876)
        try await Task.sleep(for: .milliseconds(110))
        try check(window.makeFirstResponder(button), "Retry cannot take focus")
        var frames = [String: [[CGFloat]]]()
        let initial = heap(), start = ContinuousClock.now
        var sync = 0.0
        for width: CGFloat in [350, 349, 287, 286, 260, 230, 210, 876] {
            let begin = ContinuousClock.now
            resize(width)
            sync += ms(begin)
            try await Task.sleep(for: .milliseconds(70))
            footer.layoutSubtreeIfNeeded()
            let parts = [footer,row,stamp,button,rule].map(box)
            frames[String(Int(width))] = parts
            if !control {
                try check(window.firstResponder === button && !button.isHidden, "Resize lost retry focus")
                let stampWidth: CGFloat = width >= 287 ? 212.68 : width == 286 ? 199.68 : width == 260 ? 173.68 : 109.46
                let stampHeight: CGFloat = width >= 287 ? 26.5 : 53
                let rowHeight: CGFloat = width >= 350 ? 26.5 : stampHeight + 16.9
                let expected: [[CGFloat]] = [
                    [56, 0, width - 74, rowHeight + 17], [56, 0, width - 74, rowHeight],
                    [56, 0, stampWidth, stampHeight],
                    [width >= 350 ? 280.68 : 68, width >= 350 ? 4.8 : stampHeight, 50.79, 16.9],
                    [56, rowHeight + 16, width - 74, 1]
                ]
                for (actual, want) in zip(parts, expected) {
                    try check(zip(actual, want).allSatisfy { abs($0 - $1) < 0.06 }, "Retry frames at \(width): \(parts)")
                }
            }
        }
        let elapsed = ms(start), bytes = heap() - initial
        let visible = views.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        func key(_ code: UInt16, up: Bool = false, repeated: Bool = false, shift: Bool = false) throws {
            let text = code == 49 ? " " : code == 48 ? "\t" : "\r"
            let event = try need(NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero,
                modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code), "key")
            if up { window.firstResponder?.keyUp(with: event) } else { window.firstResponder?.keyDown(with: event) }
        }
        let sampler = try Sampler(button.bounds.size)
        func swatch() -> [Int] { sampler.sample(button) }
        let mouse = try need(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1,
            userData: nil), "hover")
        let normal = swatch()
        button.mouseEntered(with: mouse)
        let hover = swatch()
        button.highlight(true)
        let held = swatch()
        button.highlight(false)
        button.mouseExited(with: mouse)
        let interactionHeap = heap(), interactionStart = ContinuousClock.now
        try key(48, shift: true)
        try check(window.firstResponder === footer, "Shift+Tab missed the status")
        try key(48)
        try check(window.firstResponder === button, "Tab missed retry")
        try key(49)
        let pressed = button.isHighlighted
        let keyboard = swatch()
        var sequence = [clicks]
        try key(49, repeated: true)
        sequence.append(clicks)
        try key(49, up: true)
        sequence.append(clicks)
        try key(49)
        _ = window.makeFirstResponder(footer)
        _ = window.makeFirstResponder(button)
        try key(49, up: true)
        sequence.append(clicks)
        try key(36)
        sequence.append(clicks)
        try key(36, repeated: true)
        try key(36, repeated: true)
        sequence.append(clicks)
        if !control {
            try check(sequence == [0, 0, 0, 0, 1, 3] && !pressed && !button.isHighlighted, "Retry activation: \(sequence)")
        }
        try await Task.sleep(for: .milliseconds(80))
        let interactionTime = ms(interactionStart), interactionBytes = heap() - interactionHeap
        let colors = [normal, hover, held, keyboard]
        if !control {
            let target = [[44,37,37,216,192,155], [75,66,66,216,192,155],
                          [65,57,57,164,146,120], [44,37,37,216,192,155]]
            for (sample, reference) in zip(colors, target) {
                try check(zip(sample, reference).allSatisfy { abs($0 - $1) <= 2 }, "Retry colors: \(colors)")
            }
        }
        return ["colors": colors, "frames": frames, "clicks": sequence, "pressed": pressed, "measurement": ["keyMs": interactionTime, "keyHeap": interactionBytes, "sync": sync, "elapsed": elapsed, "heap": bytes, "visible": visible]]
    }

    @MainActor private struct Sampler {
        // Sample the native draw pass over the same Ristretto surface used on KUMA.
        let image: NSBitmapImageRep
        let graphics: NSGraphicsContext
        init(_ size: NSSize) throws {
            image = try need(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 4)), pixelsHigh: Int(ceil(size.height * 4)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "color probe")
            graphics = try need(NSGraphicsContext(bitmapImageRep: image), "graphics")
            graphics.cgContext.scaleBy(x: 4, y: 4)
        }
        func sample(_ button: NSButton) -> [Int] {
            let cg = graphics.cgContext
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            NSColor(srgbRed: 44/255, green: 37/255, blue: 37/255, alpha: 1).setFill()
            cg.fill(button.bounds)
            button.draw(button.bounds)
            NSGraphicsContext.restoreGraphicsState()
            var peak = [0, 0, 0]
            let data = image.bitmapData!
            for y in 6..<Int(button.bounds.height * 4) - 6 {
                for x in 12..<Int(button.bounds.width * 4) - 12 {
                    let offset = y * image.bytesPerRow + 4*x
                    if Int(data[offset]) > peak[0] {
                        peak = (0..<3).map { Int(data[offset + $0]) }
                    }
                }
            }
            let base = (image.pixelsHigh / 2) * image.bytesPerRow + 48
            return (0..<3).map { Int(data[base + $0]) } + peak
        }
    }

    static func decision(_ window: NSWindow, _ surface: NSView, _ control: Bool) async throws -> [String: Any] {
        let panel = AIPracticePanel(inline: true)
        panel.apply(.init(state: .waiting, canConfirm: true, canUnlock: false, canSubmit: false, blocks: []))
        let bar = try need(all(panel).compactMap { $0 as? AIPracticeDecisionBar }.first, "decision bar")
        bar.removeFromSuperview()
        bar.translatesAutoresizingMaskIntoConstraints = true
        surface.addSubview(bar)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let views = all(bar)
        let rule = try need(views.first { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeReplyRule" }, "rule")
        let sampler = try Sampler(NSSize(width: 95, height: 28))
        func resize(_ width: CGFloat) {
            let h = bar.fit(width: width - 74)
            bar.frame = NSRect(x: 56, y: 120, width: width - 74, height: h)
        }
        resize(876)
        try await Task.sleep(for: .milliseconds(90))
        var frames = [String: [[CGFloat]]]()
        let start = ContinuousClock.now, initial = heap()
        var sync = 0.0
        for width: CGFloat in [376,375,354,353,300,288,287,268,267,265,264,263,262,250,876] {
            let begin = ContinuousClock.now
            resize(width)
            sync += ms(begin)
            try await Task.sleep(for: .milliseconds(65))
            bar.layoutSubtreeIfNeeded()
            var items: [NSView] = [bar,bar.notice,bar.confirm,bar.end,rule]
            if let lamp = views.first(where: { $0 is AIPracticeLamp && !$0.isHiddenOrHasHiddenAncestor }) {
                items.append(lamp)
            }
            let parts = items.map { item -> [CGFloat] in
                let box = item.convert(item.bounds, to: bar)
                return [56 + box.minX, box.minY, box.width, box.height]
            }
            frames[String(Int(width))] = parts
            if !control {
                let joined = width >= 288
                let rowHeight: CGFloat = width >= 376 ? 28 : joined ? 56 : width >= 265 ? 54.5 : 82.5
                let endX: CGFloat = width >= 376 ? 278 : !joined && width >= 265 ? 167 : 64
                let endY: CGFloat = width >= 376 ? 0 : joined ? 28 : width >= 265 ? 26.5 : 54.5
                let expected: [[CGFloat]] = [
                    [56, 0, width - 74, rowHeight + 17], [56, joined ? 0.75 : 0, 111, 26.5],
                    [joined ? 175 : 64, joined ? 0 : 26.5, 95, 28], [endX, endY, 80, 28],
                    [56, rowHeight + 16, width - 74, 1], [154, joined ? 10.12 : 9.37, 13, 13]
                ]
                try check(parts.count == expected.count, "Waiting lamp missing")
                for (actual, want) in zip(parts, expected) {
                    try check(zip(actual, want).allSatisfy { abs($0 - $1) < 0.1 }, "Decision at \(width): \(parts)")
                }
            }
        }
        let elapsed = ms(start), bytes = heap() - initial
        let mouse = try need(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1,
            userData: nil), "hover")
        func key(_ code: UInt16, up: Bool = false, repeated: Bool = false, shift: Bool = false) throws {
            let text = code == 49 ? " " : code == 48 ? "\t" : "\r"
            let event = try need(NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero,
                modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code), "key")
            if up { window.firstResponder?.keyUp(with: event) } else { window.firstResponder?.keyDown(with: event) }
        }
        var traces = [[Int]](), colors = [[[Int]]]()
        let keyStart = ContinuousClock.now, keyHeap = heap()
        for button in [bar.confirm,bar.end] {
            var clicks = 0
            button.fire = { clicks += 1 }
            button.isEnabled = false
            let disabled = sampler.sample(button)
            button.isEnabled = true
            let normal = sampler.sample(button)
            button.mouseEntered(with: mouse)
            let hover = sampler.sample(button)
            button.highlight(true)
            let held = sampler.sample(button)
            button.highlight(false)
            button.mouseExited(with: mouse)
            try check(window.makeFirstResponder(button), "Focus decision")
            try key(49)
            let keyboard = sampler.sample(button)
            colors.append([disabled, normal, hover, held, keyboard])
            var trace = [clicks, button.isHighlighted ? 1 : 0]
            try key(49, repeated: true)
            trace.append(clicks)
            try key(49, up: true)
            trace.append(clicks)
            try key(49)
            _ = window.makeFirstResponder(window)
            _ = window.makeFirstResponder(button)
            try key(49, up: true)
            trace.append(clicks)
            try key(36)
            trace.append(clicks)
            traces.append(trace)
            if !control {
                try check(trace == [0, 1, 0, 1, 1, 2], "Decision activation: \(trace)")
                let muted = button === bar.end
                let targets = [muted ? [104,95,96] : [113,99,84], muted ? [195,183,184] : [216,192,155],
                               muted ? [195,183,184] : [216,192,155], muted ? [150,139,140] : [164,146,120],
                               muted ? [150,139,140] : [164,146,120]]
                for (index, color) in colors.last!.enumerated() {
                    let bg = index == 2 ? [75,66,66] : index == 3 ? [65,57,57] : [44,37,37]
                    try check(zip(color, bg + targets[index]).allSatisfy { abs($0 - $1) <= 2 }, "Colors: \(colors)")
                }
            }
        }
        try await Task.sleep(for: .milliseconds(80))
        let visible = views.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        return ["frames": frames, "colors": colors, "traces": traces,
                "measurement": ["elapsed": elapsed, "heap": bytes, "sync": sync, "visible": visible,
                                "keyMs": ms(keyStart), "keyHeap": heap() - keyHeap]]
    }

    static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + name) }
        return value
    }
    static func check(_ passed: Bool, _ message: String) throws {
        if !passed { throw Failure(errorDescription: message) }
    }
    static func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    static func heap() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15
    }
}
