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
        // Sample the native draw pass over the same Ristretto surface used on KUMA.
        let image = try need(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 204, pixelsHigh: 68,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "color probe")
        let graphics = try need(NSGraphicsContext(bitmapImageRep: image), "graphics")
        let cg = graphics.cgContext
        cg.scaleBy(x: 4, y: 4)
        func swatch() -> [Int] {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            NSColor(srgbRed: 44/255, green: 37/255, blue: 37/255, alpha: 1).setFill()
            cg.fill(button.bounds)
            button.draw(button.bounds)
            NSGraphicsContext.restoreGraphicsState()
            var peak = [0, 0, 0]
            let data = image.bitmapData!
            for y in 0..<66 {
                for x in 12..<190 {
                    let offset = y * image.bytesPerRow + 4*x
                    if Int(data[offset]) > peak[0] {
                        peak = (0..<3).map { Int(data[offset + $0]) }
                    }
                }
            }
            let base = 32 * image.bytesPerRow + 48
            return (0..<3).map { Int(data[base + $0]) } + peak
        }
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
            try check(sequence == [0, 0, 1, 1, 2, 4] && pressed && !button.isHighlighted, "Retry activation: \(sequence)")
        }
        try await Task.sleep(for: .milliseconds(80))
        let interactionTime = ms(interactionStart), interactionBytes = heap() - interactionHeap
        let colors = [normal, hover, held, keyboard]
        if !control {
            let target = [[44,37,37,216,192,155], [75,66,66,216,192,155],
                          [65,57,57,164,146,120], [44,37,37,164,146,120]]
            for (sample, reference) in zip(colors, target) {
                try check(zip(sample, reference).allSatisfy { abs($0 - $1) <= 2 }, "Retry colors: \(colors)")
            }
        }
        return ["colors": colors, "frames": frames, "clicks": sequence, "pressed": pressed, "measurement": ["keyMs": interactionTime, "keyHeap": interactionBytes, "sync": sync, "elapsed": elapsed, "heap": bytes, "visible": visible]]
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
