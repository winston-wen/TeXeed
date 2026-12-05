import AppKit

@MainActor private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class Background: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
    }
}

@main @MainActor private enum EdgeProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let before = CommandLine.arguments.contains("--before")
        let window = OffscreenWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 162),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -3900, y: 10))
        let host = Background(frame: NSRect(x: 0, y: 0, width: 200, height: 162))
        window.contentView = host
        let input = NSButton(title: "Message field", target: nil, action: nil)
        input.isBordered = false
        input.frame = NSRect(x: 0, y: 110, width: 200, height: 52)
        host.addSubview(input)
        let overlay = AITurnFoldOverlay()
        overlay.frame = NSRect(x: 8, y: 30, width: 184, height: 80)
        host.addSubview(overlay)
        let pin = NSButton(title: "1", target: nil, action: nil)
        pin.isBordered = false
        pin.wantsLayer = true
        pin.layer?.cornerRadius = 10
        pin.layer?.backgroundColor = NSColor.red.cgColor
        pin.frame = NSRect(x: 154, y: 70, width: 28, height: 24)
        overlay.addSubview(pin)
        window.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard window.frame.maxX < -3000, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: image)
            let inside = NSPoint(x: 170, y: 105)
            let outside = NSPoint(x: 170, y: 117)
            func isPinColor(_ point: NSPoint) -> Bool {
                let x = Int(point.x * CGFloat(image.pixelsWide) / host.bounds.width)
                let y = Int(point.y * CGFloat(image.pixelsHigh) / host.bounds.height)
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.redComponent > 0.65 && color.redComponent - color.greenComponent > 0.30 &&
                    color.redComponent - color.blueComponent > 0.30
            }
            let insideInk = isPinColor(inside)
            let outsideInk = isPinColor(outside)
            let insideHit = host.hitTest(host.convert(inside, to: host.superview)) === pin
            let inputHit = host.hitTest(host.convert(outside, to: host.superview)) === input
            let frontUnchanged = front == NSWorkspace.shared.frontmostApplication?.processIdentifier
            print("clips=\(overlay.clipsToBounds) visibleHeight=\(pin.visibleRect.height) inkInside=\(insideInk) " +
                  "inkOutside=\(outsideInk) hitInside=\(insideHit) inputHit=\(inputHit) frontUnchanged=\(frontUnchanged)")
            let passed = insideInk && outsideInk == before && insideHit && inputHit && frontUnchanged &&
                pin.visibleRect.height == (before ? 24 : 10)
            exit(passed ? 0 : 1)
        }
        app.run()
    }
}
