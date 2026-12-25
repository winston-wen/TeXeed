import AppKit
import PDFKit
import Darwin

@MainActor
private final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@main @MainActor
private enum PDFCornerProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(errorDescription: name) }
        return value
    }

    static func rect(_ r: CGRect) -> [CGFloat] { r.isNull ? [] : [r.minX, r.minY, r.width, r.height] }
    static func point(_ p: CGPoint) -> [CGFloat] { [p.x, p.y] }

    static func check(_ condition: @autoclosure () -> Bool, _ detail: String) throws {
        guard condition() else { throw Failure(errorDescription: detail) }
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func visibleControls(_ view: NSView) -> Int {
        if view.isHidden || view.alphaValue == 0 || view.visibleRect.isEmpty { return 0 }
        return (view is NSControl ? 1 : 0) + view.subviews.reduce(0) { $0 + visibleControls($1) }
    }

    static func settle(_ view: NSView) async throws {
        for _ in 0..<3 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    static func same(_ a: CGFloat, _ b: CGFloat, within e: CGFloat = 0.05) -> Bool { abs(a - b) < e }

    static func run() async throws -> [String: Any] {
        let path = CommandLine.arguments[1]
        let style: NSScroller.Style = CommandLine.arguments.contains("legacy") ? .legacy : .overlay
        let crop = CommandLine.arguments.contains("crop")
        let baseline = CommandLine.arguments.contains("--baseline")
        let measure = CommandLine.arguments.contains("--measure")
        let appPID = getpid()
        let startWindow = CGRect(x: -4600, y: 40, width: 520, height: 670)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = OffscreenWindow(contentRect: startWindow, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = NSView(frame: CGRect(origin: .zero, size: startWindow.size))
        let view = PDFPreview(frame: host.bounds)
        host.addSubview(view)
        window.contentView = host
        window.contentMinSize = startWindow.size
        window.setContentSize(startWindow.size)
        window.alphaValue = 0
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: (NSScreen.screens.map { $0.frame.minX }.min() ?? 0) - 4600, y: 40))
        defer { window.orderOut(nil) }
        let viewer = try need(view.subviews.compactMap { $0 as? PDFView }.first, "No PDFKit viewer")
        view.applyAppearance(dark: true, invert: true, autoCrop: crop, compress: true)
        view.setMaximumAutomaticWidth(200)
        view.display(URL(fileURLWithPath: path))
        let scroll = try need(viewer.documentView?.enclosingScrollView, "No scroll view")
        scroll.scrollerStyle = style
        if crop {
            for _ in 0..<170 where (viewer.document?.page(at: 0)?.bounds(for: viewer.displayBox).height ?? 300) > 100 {
                try await Task.sleep(for: .milliseconds(15))
            }
        }

        func axes() -> (min: CGPoint, max: CGPoint) {
            let clip = scroll.contentView
            return (clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -1e7, dy: -1e7)).origin,
                    clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 1e7, dy: 1e7)).origin)
        }
        func checkRails(_ label: String, v: NSScroller, h: NSScroller, scroll: NSScrollView) throws {
            let actual = v.frame.intersection(h.frame)
            let both = v.isEnabled && h.isEnabled && !v.isHidden && !h.isHidden
            try check(v.frame.maxX <= scroll.bounds.maxX + 0.05 && h.frame.minX >= -101, "Rail outside the view in \(label)")
            guard both else {
                if v.isEnabled && !v.isHidden {
                    try check(same(v.frame.height, scroll.bounds.height), "Single vertical rail did not reach the viewport end in \(label): \(v.frame)")
                }
                return
            }
            if baseline && scroll.scrollerStyle == .overlay {
                try check(actual.width > 1 && actual.height > 1, "The baseline did not reproduce overlap in \(label)")
                return
            }
            try check(actual.isEmpty, "Rails overlap after \(label): \(actual)")
            try check(same(v.frame.minX, h.frame.maxX) && same(v.frame.maxY, h.frame.minY)
                && same(v.frame.maxX, scroll.bounds.maxX) && same(h.frame.maxY, scroll.bounds.maxY),
                      "Corner not flush with the paper viewer in \(label): \(v.frame), \(h.frame), \(scroll.bounds)")
        }

        func testDrag(_ v: NSScroller, _ h: NSScroller) async throws -> [[String: Any]] {
            let clip = scroll.contentView
            let original = clip.bounds.origin
            defer {
                clip.scroll(to: original)
                scroll.reflectScrolledClipView(clip)
            }
            let (lo, hi) = axes()
            let startY = clip.isFlipped ? lo.y : hi.y
            var rows: [[String: Any]] = []
            for (bar, other, vertical) in [(v, h, true), (h, v, false)] {
                var samples: [[CGFloat]] = []
                for value in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    let y = startY + (clip.isFlipped ? 1 : -1) * (hi.y - lo.y) * value
                    clip.scroll(to: .init(x: lo.x + (hi.x - lo.x) * value, y: y))
                    scroll.reflectScrolledClipView(clip)
                    let thumb = bar.rect(for: .knob)
                    try check(same(bar.doubleValue, value, within: 0.006), "Native \(vertical ? "vertical" : "horizontal") ratio isn’t \(value): \(bar.doubleValue)")
                    samples.append([value, bar.doubleValue, vertical ? thumb.midY : thumb.midX])
                }
                try check(samples[4][2] > samples[0][2] + 20, "Native thumb barely travelled")
                clip.scroll(to: .init(x: lo.x + (hi.x - lo.x) / 4,
                                     y: startY + (clip.isFlipped ? 1 : -1) * (hi.y - lo.y) / 4))
                scroll.reflectScrolledClipView(clip)
                scroll.flashScrollers()
                let knob = bar.rect(for: .knob), track = bar.rect(for: .knobSlot)
                let center = CGPoint(x: knob.midX, y: knob.midY)
                let press = bar.convert(center, to: nil)
                let target = vertical ? CGPoint(x: center.x, y: center.y + (track.height - knob.height) / 2)
                                      : CGPoint(x: center.x + (track.width - knob.width) / 2, y: center.y)
                let release = bar.convert(target, to: nil)
                try check(bar.testPart(press) == .knob && other.testPart(press) != .knob, "Native thumb missed or two controls claim its press")
                func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
                    try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Could not build \(type)")
                }
                NSApp.postEvent(try event(.leftMouseDragged, at: release), atStart: false)
                NSApp.postEvent(try event(.leftMouseUp, at: release), atStart: false)
                bar.mouseDown(with: try event(.leftMouseDown, at: press))
                try await Task.sleep(for: .milliseconds(30))
                let new = clip.bounds.origin
                let x = (new.x - lo.x) / (hi.x - lo.x)
                let y = abs(new.y - startY) / (hi.y - lo.y)
                try check(same(vertical ? y : x, 0.75, within: 0.02)
                    && same(vertical ? x : y, 0.25, within: 0.02)
                    && same(bar.doubleValue, vertical ? y : x, within: 0.006),
                          "Native drag changed the wrong axis or did not travel: \(x),\(y), bar \(bar.doubleValue)")
                rows.append(["axis": vertical ? "vertical" : "horizontal", "knobTravel": samples, "draggedOffset": [x, y]])
            }
            return rows
        }

        var phases: [String: Any] = [:]
        func capture(_ name: String, endpoints: Bool = false, _ action: () -> Void = {}) async throws {
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            action()
            view.layoutSubtreeIfNeeded()
            let dispatched = DispatchTime.now().uptimeNanoseconds
            try await settle(view)
            let settled = DispatchTime.now().uptimeNanoseconds
            let after = heap()
            let clip = scroll.contentView
            let state = view.readingState()
            let v = try need(scroll.verticalScroller, "No vertical scroller")
            let h = try need(scroll.horizontalScroller, "No horizontal scroller")
            let lo = axes().min, hi = axes().max
            let range = CGPoint(x: hi.x - lo.x, y: hi.y - lo.y)
            let savedOffset = clip.bounds.origin
            let viewport = viewer.convert(clip.bounds, from: clip)
            let minInViewer = viewer.convert(lo, from: clip)
            let maxInViewer = viewer.convert(hi, from: clip)
            let oldInViewer = viewer.convert(savedOffset, from: clip)
            let viewerRange = [abs(maxInViewer.x - minInViewer.x), abs(maxInViewer.y - minInViewer.y)]
            let viewerOffset = [abs(oldInViewer.x - minInViewer.x), abs(oldInViewer.y - minInViewer.y)]
            let rawFrameOverlap = v.frame.intersection(h.frame)
            try checkRails(name, v: v, h: h, scroll: scroll)
            if scroll.scrollerStyle == .overlay {
                try check(same(viewport.width, scroll.bounds.width) && same(viewport.height, scroll.bounds.height),
                          "The overlay rails shrink the actual paper viewport in \(name): \(viewport)")
            }
            var rails: [String:Any] = [:]
            if endpoints {
                scroll.flashScrollers()
                clip.scroll(to: .init(x: hi.x, y: clip.isFlipped ? hi.y : lo.y))
                scroll.reflectScrolledClipView(clip)
                let vSlot = scroll.convert(v.rect(for: .knobSlot), from: v)
                let hSlot = scroll.convert(h.rect(for: .knobSlot), from: h)
                let a = scroll.convert(v.rect(for: .knob), from: v)
                let b = scroll.convert(h.rect(for: .knob), from: h)
                let slotOver = vSlot.intersection(hSlot)
                let knobOver = a.intersection(b)
                let corner = CGPoint(x: v.frame.midX, y: h.frame.midY)
                let windowPoint = scroll.convert(corner, to: nil)
                let parts = [v.testPart(windowPoint), h.testPart(windowPoint)]
                rails = ["verticalSlot": rect(vSlot), "horizontalSlot": rect(hSlot),
                         "slotOverlap": rect(slotOver), "knobOverlap": rect(knobOver),
                         "verticalKnob": rect(a), "horizontalKnob": rect(b),
                         "corner": point(corner), "cornerParts": parts.map(\.rawValue),
                         "hitBothKnobs": parts.allSatisfy { $0 == .knob },
                         "atEnd": [v.doubleValue, h.doubleValue]]
                try check(same(v.doubleValue, 1, within: 0.006) && same(h.doubleValue, 1, within: 0.006), "Both thumbs not at their endpoints in \(name): \(v.doubleValue), \(h.doubleValue)")
                if baseline && scroll.scrollerStyle == .overlay {
                    try check(!knobOver.isEmpty && parts.allSatisfy { $0 == .knob },
                              "Baseline did not reproduce the shared native thumb hit in \(name)")
                } else {
                    try check(knobOver.isEmpty && slotOver.isEmpty && parts.allSatisfy { $0 == .noPart },
                              "Shared native thumb or slot hit in \(name): \(parts)")
                }
                clip.scroll(to: savedOffset)
                scroll.reflectScrolledClipView(clip)
            }
            phases[name] = ["view": rect(view.bounds), "viewer": rect(viewer.bounds), "scroll": rect(scroll.bounds),
                            "clip": rect(clip.bounds), "contentInsets": [scroll.contentInsets.top, scroll.contentInsets.left, scroll.contentInsets.bottom, scroll.contentInsets.right],
                            "verticalFrame": rect(v.frame), "horizontalFrame": rect(h.frame), "overlap": rect(v.frame.intersection(h.frame)),
                            "rawFrameOverlap": rect(rawFrameOverlap),
                            "hidden": [v.isHidden, h.isHidden], "enabled": [v.isEnabled, h.isEnabled],
                            "clipRange": point(range), "normalizedClipOffset": [savedOffset.x - lo.x, savedOffset.y - lo.y],
                            "viewerRange": viewerRange, "viewerOffset": viewerOffset, "actualViewport": rect(viewport),
                            "knobSizes": [v.knobProportion,h.knobProportion],
                            "state": ["page": state?.page as Any, "x": state?.x as Any, "y": state?.y as Any, "zoom": state?.zoom as Any],
                            "endpoints": rails, "heapBytes": after - before,
                            "visibleControls": visibleControls(view),
                            "dispatchMs": Double(dispatched - start) / 1e6, "settledMs": Double(settled - start) / 1e6]
        }
        view.setFrameSize(startWindow.size)
        try await capture("fit")
        guard abs(viewer.bounds.width - 520) < 0.1 else { throw Failure(errorDescription: "Viewport width did not stay 520: \(viewer.bounds)") }

        func manual() {
            if crop {
                view.restoreReadingState(PDFReadingState(page: 20, zoom: 3.5 * 96 / 72, fitWidth: false, x: 100, y: 14))
            } else {
                view.setPreviewZoom(automatic: false, ratio: 3)
            }
        }
        try await capture("manual", endpoints: true, manual)
        let resized = NSSize(width: 600, height: 580)
        try await capture("tiled", endpoints: true) {
            for _ in 0..<8 { scroll.tile() }
        }
        try await capture("resized", endpoints: true) {
            window.contentMinSize = resized
            window.setContentSize(resized)
            view.setFrameSize(resized)
        }

        let manualState = try need(view.readingState(), "No manual reading state")
        if crop {
            try check(manualState.page == 20 && same(manualState.x ?? .nan, 100) && same(manualState.y ?? .nan, 14),
                      "Manual geometry moved the actual PDF source anchor: \(manualState)")
            if style == .overlay {
                for (phase, expected) in [("manual", [138.0, 21194.0]), ("resized", [58.0, 21194.0])] {
                    guard let result = phases[phase] as? [String: Any], let extent = result["viewerRange"] as? [CGFloat] else {
                        throw Failure(errorDescription: "Missing viewport extent in \(phase)")
                    }
                    try check(zip(extent, expected).allSatisfy { same($0.0, $0.1) }, "The scrollable PDF extent changed in \(phase): \(extent)")
                }
            }
        }
        var nativeDrags: [[String: Any]] = []
        var independent: [String: Any] = [:]
        if !measure {
            let v = try need(scroll.verticalScroller, "No vertical scroller")
            let h = try need(scroll.horizontalScroller, "No horizontal scroller")
            nativeDrags = try await testDrag(v, h)
            try await capture("styleSwitched", endpoints: true) {
                scroll.scrollerStyle = style == .overlay ? .legacy : .overlay
                manual()
            }
            try await capture("styleRestored", endpoints: true) {
                scroll.scrollerStyle = style
                manual()
            }

            let second = PDFPreview(frame: .init(x: 260, y: 160, width: 310, height: 330))
            host.addSubview(second)
            second.applyAppearance(dark: false, invert: false, autoCrop: false, compress: true)
            second.display(URL(fileURLWithPath: path))
            second.setPreviewZoom(automatic: false, ratio: 3.5)
            let secondViewer = try need(second.subviews.compactMap { $0 as? PDFView }.first, "No secondary PDFKit viewer")
            let secondScroll = try need(secondViewer.documentView?.enclosingScrollView, "No secondary scroll view")
            secondScroll.scrollerStyle = .overlay
            let secondV = try need(secondScroll.verticalScroller, "No secondary vertical")
            let secondH = try need(secondScroll.horizontalScroller, "No secondary horizontal")
            defer {
                second.display(nil)
                second.removeFromSuperview()
            }
            try await settle(second)
            try checkRails("second pane", v: secondV, h: secondH, scroll: secondScroll)
            let independentV = secondV.frame, independentH = secondH.frame
            let firstV = try need(scroll.verticalScroller, "No active vertical scroller")
            let firstH = try need(scroll.horizontalScroller, "No active horizontal scroller")
            try check(firstV !== secondV && firstH !== secondH, "Different readers must not share a scroller")
            // No client calls .update on the second reader during the first one's retile.
            scroll.tile()
            try check(secondV.frame == independentV && secondH.frame == independentH, "Primary retile affected secondary reader")
            independent = ["secondVertical": rect(independentV), "secondHorizontal": rect(independentH),
                           "primaryUnchanged": firstV.frame != independentV && firstH.frame != independentH]
            second.display(nil)
            try await settle(view)
            try checkRails("closing second pane", v: firstV, h: firstH, scroll: scroll)
        }

        try await capture("refit") { view.setPreviewZoom(automatic: true, ratio: 1) }
        try check(!NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier != appPID,
                  "Probe unexpectedly activated a user-facing app")
        return ["style": style == .legacy ? "legacy" : "overlay", "crop": crop, "fixture": URL(fileURLWithPath: path).lastPathComponent,
                "foregroundPreserved": front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "nativeDrags": nativeDrags,
                "independent": independent, "phases": phases]
    }
}
