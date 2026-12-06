import AppKit
import Darwin
import PDFKit

@MainActor private final class ProbeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func visibleControls(_ view: NSView) -> Int {
        guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return 0 }
        return (view is NSControl ? 1 : 0) + view.subviews.reduce(0) { $0 + visibleControls($1) }
    }

    static func rect(_ value: NSRect) -> [Double] {
        [value.minX, value.minY, value.width, value.height]
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let layout = NSScroller.Style(rawValue: args[2] == "legacy" ? 0 : 1)!
        let baseline = args.contains("--baseline")
        let singlePage = args.contains("--single")
        let measure = args.contains("--measure")
        let probeID = ProcessInfo.processInfo.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4000, y: 50, width: 650, height: 670),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = try require(window.contentView, "Missing test window content")
        let preview = PDFPreview(frame: host.bounds)
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        window.orderBack(nil)
        let screens = NSScreen.screens.map(\.frame)
        let farLeft = (screens.map(\.minX).min() ?? 0) - 4000
        window.setFrameOrigin(NSPoint(x: farLeft, y: 50))
        try check(screens.allSatisfy { !$0.intersects(window.frame) },
                  "The test window \(window.frame) intersects a display \(screens)")
        let viewer = try require(preview.subviews.compactMap { $0 as? PDFView }.first, "Missing product PDFKit viewer")
        let source = URL(fileURLWithPath: args[1])
        preview.applyAppearance(dark: true, invert: false, autoCrop: false, compress: false)
        preview.display(source)
        try check(preview.pageCount == (singlePage ? 1 : 60), "Unexpected fixture #{\(preview.pageCount)}")
        let scroll = try require(viewer.documentView?.enclosingScrollView, "Missing product scroll")
        scroll.scrollerStyle = layout
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let expectedOrdinaryScrollerInsets = NSEdgeInsets()
        var samples: [[String: Any]] = []
        let steps: [(String, CGFloat, CGSize)] = [
            ("initial", 1, .init(width: 650, height: 670)),
            ("manual", 2.5, .init(width: 650, height: 670)),
            ("resize", 2.5, .init(width: 480, height: 780)),
            ("refit", 1, .init(width: 860, height: 610)),
        ]
        for (step, scale, size) in steps {
            let before = heap()
            let began = DispatchTime.now().uptimeNanoseconds
            window.setContentSize(size)
            preview.setPreviewZoom(automatic: scale == 1, ratio: scale)
            host.layoutSubtreeIfNeeded()
            viewer.layoutSubtreeIfNeeded()
            let dispatched = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(45))
            let settled = DispatchTime.now().uptimeNanoseconds
            let after = heap()
            let clip = scroll.contentView
            let bar = try require(scroll.verticalScroller, "Missing vertical scrollbar at \(step)")
            let vertical = bar.frame
            let span = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 1e8)).minY
                - clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -1e8)).minY
            try check(span > 50 && scroll.scrollerStyle == layout, "No intended scrollable range at \(step)")
            let startOffset = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.isFlipped ? -1e8 : 1e8)).minY
            let stored = clip.bounds.origin
            let byRatio = { (ratio: Double) in startOffset + (clip.isFlipped ? 1 : -1) * ratio * span }
            var knobRows: [[Double]] = []
            for ratio in [0.0, 0.25, 0.5, 0.75, 1.0] {
                clip.scroll(to: NSPoint(x: stored.x, y: byRatio(ratio)))
                scroll.reflectScrolledClipView(clip)
                try check(abs(bar.doubleValue - ratio) < 0.006, "Wrong native scroller ratio at \(step) / \(ratio)")
                knobRows.append([ratio, bar.doubleValue, bar.knobProportion, bar.rect(for: .knob).midY])
            }
            if !baseline {
                try check(abs(vertical.maxX - scroll.bounds.maxX) < 1 && vertical.minY >= -1
                          && vertical.maxY <= scroll.bounds.maxY + 1 && vertical.height >= scroll.bounds.height - 23,
                          "Unexpected native scrollbar frame \(vertical) in \(scroll.bounds) at \(step)")
                try check(knobRows.last![3] > knobRows.first![3] + 30, "The knob scarcely travels at \(step)")
            }
            var dragged: Double?
            if step == "manual", vertical.height > 100, !measure {
                clip.scroll(to: NSPoint(x: stored.x, y: byRatio(0.25)))
                scroll.reflectScrolledClipView(clip)
                scroll.flashScrollers()
                let knob = bar.rect(for: .knob)
                let track = bar.rect(for: .knobSlot)
                let press = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
                let release = bar.convert(NSPoint(x: knob.midX, y: knob.midY + (track.height - knob.height) / 2), to: nil)
                try check(bar.testPart(press) == .knob, "The native thumb could not receive a mouse press")
                func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Could not build \(type)")
                }
                NSApp.postEvent(try event(.leftMouseDragged, at: release), atStart: false)
                NSApp.postEvent(try event(.leftMouseUp, at: release), atStart: false)
                bar.mouseDown(with: try event(.leftMouseDown, at: press))
                try await Task.sleep(for: .milliseconds(30))
                let observed = abs(clip.bounds.minY - startOffset) / span
                try check(abs(observed - 0.75) < 0.015 && abs(bar.doubleValue - observed) < 0.006,
                          "Dragging the actual thumb did not scroll the PDF at \(step): \(observed)")
                dragged = observed
            }
            clip.scroll(to: stored)
            scroll.reflectScrolledClipView(clip)
            samples.append(["step": step, "vertical": rect(vertical), "horizontal": scroll.horizontalScroller.map { rect($0.frame) } ?? [],
                            "scrollBounds": rect(scroll.bounds), "span": span, "knob": knobRows,
                            "draggedRatio": dragged.map { $0 as Any } ?? NSNull(),
                            "page": preview.currentPageNumber ?? -1, "clipOrigin": [clip.bounds.minX, clip.bounds.minY],
                            "visibleControls": visibleControls(preview), "heapBytes": after - before,
                            "dispatchMs": Double(dispatched - began) / 1e6, "settledMs": Double(settled - began) / 1e6])
        }
        preview.display(nil)
        try check(NSEdgeInsetsEqual(scroll.scrollerInsets, expectedOrdinaryScrollerInsets), "Closing did not restore PDFKit scroller insets")
        try check(!NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier != probeID,
                  "A probe unexpectedly activated an application")
        let result = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
    }
}
