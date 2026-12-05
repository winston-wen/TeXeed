import AppKit
import Darwin
import PDFKit

@MainActor private final class FeatureMenuTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "功能专用操作", action: nil, keyEquivalent: "")
        return menu
    }
}

@MainActor private final class PDFAnchorProbeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@main @MainActor
private struct PDFContextProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.contains("--measure-source-menus") {
                    try await measureSourceMenus()
                } else if let crop = CommandLine.arguments.firstIndex(of: "--vertical-crop") {
                    try await runVerticalCrop(fixtures: URL(fileURLWithPath: CommandLine.arguments[crop + 1]))
                } else if let index = CommandLine.arguments.firstIndex(of: "--gutters") {
                    try await gutters(fixtures: URL(fileURLWithPath: CommandLine.arguments[index + 1]),
                                      baseline: CommandLine.arguments.contains("--before-gutters"))
                } else if let index = CommandLine.arguments.firstIndex(of: "--autoscroll") {
                    try await autoscroll(file: URL(fileURLWithPath: CommandLine.arguments[index + 1]),
                                         before: CommandLine.arguments.contains("--before-autoscroll"))
                } else if let zoom = CommandLine.arguments.firstIndex(of: "--zoom-pdf") {
                    try await runZoom(source: URL(fileURLWithPath: CommandLine.arguments[zoom + 1]))
                } else {
                    try await run()
                }
            }
            catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            exit(0)
        }
        app.run()
        exit(2)
    }

    private static func scrollEndpoints(_ clip: NSClipView) -> (start: CGPoint, end: CGPoint) {
        let origin = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -1e8, dy: clip.isFlipped ? -1e8 : 1e8)).origin
        let end = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 1e8, dy: clip.isFlipped ? 1e8 : -1e8)).origin
        return (origin, end)
    }

    static func gutters(fixtures: URL, baseline: Bool) async throws {
        let source = fixtures.appendingPathComponent("body-footer-60.pdf")
        let short = fixtures.appendingPathComponent("short-page.pdf")
        let viewportSize = NSSize(width: 520, height: 640)
        let initialSize = NSSize(width: viewportSize.width, height: viewportSize.height + 30)
        let window = PDFAnchorProbeWindow(contentRect: NSRect(origin: CGPoint(x: -2500, y: 80), size: initialSize),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: CGRect(origin: .zero, size: initialSize))
        let host = try unwrap(window.contentView, "Missing gutter probe host")
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        window.orderBack(nil)
        window.setContentSize(initialSize)
        host.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        let viewer = try unwrap(preview.subviews.compactMap { $0 as? PDFView }.first, "Missing PDFKit preview")
        var statistics = malloc_statistics_t()
        let start = ContinuousClock.now
        let footer = CGPoint(x: 100, y: 14)
        var samples: [[String: Any]] = []

        func checkFooter(_ phase: String) throws {
            let reading = try unwrap(preview.readingState(), "Missing reading state after \(phase)")
            try require(reading.page == 20 && hypot((reading.x ?? 0) - footer.x, (reading.y ?? 0) - footer.y) < 0.15,
                        "Unexpected source point after \(phase): \(reading)")
        }

        func measure(_ phase: String, manualReference: Bool = false) throws {
            let document = try unwrap(viewer.document, "Missing document in \(phase)")
            let scroll = try unwrap(viewer.documentView?.enclosingScrollView, "Missing reading viewport in \(phase)")
            let clip = scroll.contentView
            let first = try unwrap(document.page(at: 0), "Missing first paper")
            let last = try unwrap(document.page(at: document.pageCount - 1), "Missing last paper")
            let viewport = viewer.convert(clip.bounds, from: clip)
            let old = clip.bounds.origin
            let edges = scrollEndpoints(clip)
            let firstEdge = viewer.convert(edges.start, from: clip)
            let lastEdge = viewer.convert(edges.end, from: clip)
            let currentEdge = viewer.convert(old, from: clip)
            let xRange = abs(lastEdge.x - firstEdge.x)
            let yRange = abs(lastEdge.y - firstEdge.y)
            let offset = [abs(currentEdge.x - firstEdge.x), abs(currentEdge.y - firstEdge.y)]

            clip.scroll(to: edges.start)
            scroll.reflectScrolledClipView(clip)
            let firstPaper = viewer.convert(first.bounds(for: viewer.displayBox), from: first)
            let firstReading = preview.readingState()
            let firstRemainder = viewport.maxY - firstPaper.maxY
            clip.scroll(to: edges.end)
            scroll.reflectScrolledClipView(clip)
            let lastPaper = viewer.convert(last.bounds(for: viewer.displayBox), from: last)
            let lastReading = preview.readingState()
            let lastRemainder = lastPaper.minY - viewport.minY
            clip.scroll(to: old)
            scroll.reflectScrolledClipView(clip)

            let wide = (0..<document.pageCount).compactMap { document.page(at: $0) }.map {
                viewer.convert($0.bounds(for: viewer.displayBox), from: $0).width
            }.max() ?? 0
            let pagesHeight = (0..<document.pageCount).compactMap { document.page(at: $0) }.map {
                viewer.convert($0.bounds(for: viewer.displayBox), from: $0).height
            }.reduce(0, +)
            let extras = phase.hasPrefix("cropped") || phase == "fitted" || phase == "resized" || phase == "reopen" ? 8.0 : 18.0
            let targetX = max(0, wide + 42 - viewport.width)
            let targetY = pagesHeight + Double(document.pageCount - 1) * extras + 2
            let verticalGutter = max(20, viewport.height / 2) + 1
            if !baseline {
                try require(abs(xRange - targetX) < 0.15 && abs(yRange - targetY) < 0.15,
                            "Unexpected scroll extents after \(phase): \(xRange) × \(yRange) expected \(targetX) × \(targetY)")
                try require(abs(firstRemainder - verticalGutter) < 0.15 && abs(lastRemainder - verticalGutter) < 0.15,
                            "The first/last paper cannot reach the viewport center after \(phase): \(firstRemainder), \(lastRemainder)")
                try require(firstReading?.page == 1 && lastReading?.page == document.pageCount,
                            "The center no longer selects the nearest edge page after \(phase)")
                if preview.isAutomaticWidth {
                    try require(abs(firstPaper.midX - viewport.midX) < 0.15 && xRange < 0.15,
                                "Fit-width shows an off-center paper or horizontal range after \(phase)")
                }
                if phase == "fitted" {
                    try require(abs(offset[1] - 308) < 0.15,
                                "The first paper did not start with the 13-point cropped margin: \(offset)")
                }
                if manualReference {
                    try require(abs(xRange - 138) < 0.15 && abs(yRange - 21194) < 0.15
                                && abs(offset[0] - 69) < 0.15 && abs(offset[1] - 7013) < 0.15,
                                "The matched Windows reading position differs in \(phase): extents \(xRange) × \(yRange), offset \(offset)")
                }
            }
            let duration = (ContinuousClock.now - start).components
            malloc_zone_statistics(nil, &statistics)
            func visibleControls(_ view: NSView) -> Int {
                guard !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty else { return 0 }
                return (view is NSControl ? 1 : 0) + view.subviews.map(visibleControls).reduce(0, +)
            }
            samples.append(["phase": phase, "viewport": [viewport.width, viewport.height],
                            "offset": offset, "range": [xRange, yRange], "firstLastGutters": [firstRemainder, lastRemainder],
                            "firstPaperLeft": firstPaper.minX, "lastPaperRight": viewport.maxX - lastPaper.maxX,
                            "elapsedMilliseconds": Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15,
                            "liveHeapBytes": statistics.size_in_use, "visibleControls": visibleControls(preview)])
        }

        preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: true)
        preview.display(source)
        try await until({
            guard let box = viewer.document?.page(at: 19)?.bounds(for: viewer.displayBox) else { return false }
            return abs(box.width - 132) < 0.01 && abs(box.height - 74) < 0.01
        }, "Missing the shared PDF and sidecar crop")
        try measure("fitted")
        preview.setPreviewZoom(automatic: false, ratio: 3.5)
        let manual = try unwrap(preview.readingState()?.zoom, "Missing the 350% scale")
        preview.restoreReadingState(.init(page: 20, zoom: manual, fitWidth: false, x: footer.x, y: footer.y))
        try checkFooter("350%")
        try measure("cropped-manual", manualReference: true)
        let saved = try unwrap(preview.readingState(), "Missing the 350% reading position")
        window.setContentSize(.init(width: 600, height: 580))
        host.layoutSubtreeIfNeeded()
        try checkFooter("resize")
        try measure("resized")
        window.setContentSize(initialSize)
        host.layoutSubtreeIfNeeded()
        preview.applyAppearance(dark: false, invert: false, autoCrop: false, compress: false)
        try checkFooter("crop off")
        try measure("uncropped")
        preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: true)
        try checkFooter("crop restored")
        try measure("cropped-again")
        preview.restoreReadingState(saved)
        try measure("cropped-350-restored", manualReference: true)
        preview.display(nil)
        preview.restoreReadingState(saved)
        preview.display(source)
        try await until({
            guard let box = viewer.document?.page(at: 19)?.bounds(for: viewer.displayBox) else { return false }
            return abs(box.width - 132) < 0.01 && abs(box.height - 74) < 0.01
        }, "Missing the restored compressed document after reopen")
        try checkFooter("reopen")
        try measure("reopen", manualReference: true)
        preview.applyAppearance(dark: false, invert: false, autoCrop: false, compress: false)
        preview.display(short)
        try require(preview.pageCount == 1, "Missing the one-page fixture")
        preview.setPreviewZoom(automatic: false, ratio: 0.25)
        try measure("short-manual")
        preview.setPreviewZoom(automatic: true, ratio: 1)
        try measure("short-fit")
        let data = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        print("PASS native PDF scroll gutters and reading anchors")
    }

    static func autoscroll(file: URL, before: Bool) async throws {
        let size = NSSize(width: 520, height: 670)
        let window = PDFAnchorProbeWindow(contentRect: NSRect(origin: CGPoint(x: -2500, y: 80), size: size),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: NSRect(origin: .zero, size: size))
        let host = try unwrap(window.contentView, "Missing PDF host")
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.widthAnchor.constraint(equalToConstant: size.width),
            preview.heightAnchor.constraint(equalToConstant: size.height)
        ])
        window.orderBack(nil)
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: true)
        preview.display(file)
        let viewer = try unwrap(preview.subviews.compactMap { $0 as? PDFView }.first, "Missing PDFKit preview")
        try await until({ viewer.document?.pageCount == 60 && viewer.document?.page(at: 20)?.bounds(for: viewer.displayBox).height ?? 0 < 245 },
                        "Could not load the shared 60-page cropped fixture")
        preview.setPreviewZoom(automatic: false, ratio: 3.5)
        let manualZoom = try unwrap(preview.readingState()?.zoom, "Missing manual PDF scale")
        preview.restoreReadingState(.init(page: 20, zoom: manualZoom, fitWidth: false, x: nil, y: nil))
        window.contentView?.layoutSubtreeIfNeeded()
        let scroll = try unwrap(viewer.documentView?.enclosingScrollView, "Could not find the native PDF scroll view")
        let clip = scroll.contentView
        try require(clip.documentRect.width > clip.bounds.width + 10 && clip.documentRect.height > clip.bounds.height + 10,
                    "The fixture must allow scrolling on both axes")
        let display = CGDisplayBounds(CGMainDisplayID())
        let center = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        var firstMovement = 0
        var readingChanges = 0
        preview.onUserInteraction = { firstMovement += 1 }
        preview.onUserScroll = { readingChanges += 1 }
        preview.onAnnotateSelection = { _, _ in }

        func pointer(_ type: CGEventType, dx: CGFloat = 0, dy: CGFloat = 0, button: CGMouseButton = .center,
                     origin: NSPoint = center) throws {
            let point = window.convertPoint(toScreen: NSPoint(x: origin.x + dx, y: origin.y + dy))
            let location = CGPoint(x: point.x, y: display.maxY - point.y)
            let cg = try unwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: button),
                                "Missing synthetic pointer event")
            let event = try unwrap(NSEvent(cgEvent: cg), "Missing AppKit pointer event")
            NSApp.sendEvent(event)
        }
        func escape() throws {
            let event = try unwrap(NSEvent.keyEvent(with: .keyDown, location: center, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53), "Missing Escape event")
            NSApp.sendEvent(event)
        }
        func marker() -> NSView? { scroll.subviews.first { String(describing: type(of: $0)) == "AutoScrollIndicator" } }
        func paperPosition() -> NSPoint {
            let point = viewer.convert(clip.bounds, from: clip)
            return CGPoint(x: clip.bounds.minX * (point.width / clip.bounds.width),
                           y: clip.bounds.minY * (point.height / clip.bounds.height) * (clip.isFlipped ? 1 : -1))
        }
        func isStationary(at point: CGPoint) -> Bool {
            let current = paperPosition()
            return hypot(current.x - point.x, current.y - point.y) < 0.01
        }
        var memory = malloc_statistics_t()
        malloc_zone_statistics(nil, &memory)
        let bytes = memory.size_in_use
        let started = DispatchTime.now().uptimeNanoseconds
        let initial = paperPosition()
        try pointer(.otherMouseDown)
        let armed = marker() != nil
        let armMs = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        try pointer(.otherMouseUp)
        try pointer(.mouseMoved, dy: -8)
        try await Task.sleep(for: .milliseconds(40))
        let near = paperPosition()
        if !before {
            try require(armed && marker() != nil && isStationary(at: initial) && firstMovement == 0 && readingChanges == 0,
                        "Middle tap ended early, moved in the dead zone or stole reading priority")
        }
        try pointer(.mouseMoved, dx: 100, dy: -100)
        try await Task.sleep(for: .milliseconds(100))
        let farther = paperPosition()
        if !before {
            try require(farther.x > near.x + 5 && farther.y > near.y + 5 && firstMovement == 1 && readingChanges > 0,
                        "The same pointer move did not scroll both axes and claim reading priority: \(near)→\(farther)")
        }
        try pointer(.mouseMoved, dx: -100, dy: 100)
        try await Task.sleep(for: .milliseconds(95))
        let reversed = paperPosition()
        if !before {
            try require(reversed.x < farther.x - 5 && reversed.y < farther.y - 5 && firstMovement == 1,
                        "Reversing pointer direction did not reverse both axes")
        }
        try pointer(.mouseMoved)
        let atCenter = paperPosition()
        try await Task.sleep(for: .milliseconds(80))
        try require(isStationary(at: atCenter) && (before || marker() != nil), "Returning to the anchor did not stop motion while staying armed")
        try pointer(.otherMouseDown)
        try pointer(.otherMouseUp)
        let steady = paperPosition()
        try await Task.sleep(for: .milliseconds(37))
        try require(marker() == nil && isStationary(at: steady), "Repeating the middle click did not stop movement")
        malloc_zone_statistics(nil, &memory)
        let allocation = Int(memory.size_in_use) - Int(bytes)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        func visibleControls(in view: NSView) -> Int {
            guard !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty else { return 0 }
            return (view is NSControl ? 1 : 0) + view.subviews.reduce(0) { $0 + visibleControls(in: $1) }
        }
        let controls = visibleControls(in: preview)
        let measuredFirstMovements = firstMovement

        if !before {
            try pointer(.otherMouseDown)
            try pointer(.otherMouseUp)
            try pointer(.mouseMoved, dy: -12)
            try await Task.sleep(for: .milliseconds(75))
            try require(isStationary(at: steady) && marker() != nil,
                        "The 12-point dead zone changed the reading position \(steady) → \(paperPosition()) or marker visibility")
            try pointer(.mouseMoved, dy: -13)
            try await Task.sleep(for: .milliseconds(250))
            try require(paperPosition().y > steady.y + 0.25, "Moving 13 points did not start scrolling")
            try pointer(.otherMouseDown)
            try pointer(.otherMouseUp)
            try pointer(.otherMouseDown)
            try require(marker() != nil, "Second reading session did not start")
            try pointer(.otherMouseDragged, dx: 80, dy: -80)
            try pointer(.otherMouseUp, dx: 80, dy: -80)
            try require(marker() == nil, "Releasing a middle drag left autonomous movement active")
            preview.beginAnnotation()
            try pointer(.otherMouseDown)
            try require(marker() != nil, "Middle scrolling could not start with marking armed")
            try escape()
            try require(marker() == nil && preview.contextMenu(at: center).items.last?.title == "结束 AI 圈点",
                        "Escape did not stop scrolling before changing annotation mode")
            preview.endAnnotationMode()
            try pointer(.otherMouseDown)
            let wheel = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0, wheel3: 0),
                                   "Could not create a vertical wheel gesture")
            let global = window.convertPoint(toScreen: center)
            wheel.location = CGPoint(x: global.x, y: display.maxY - global.y)
            NSApp.sendEvent(try unwrap(NSEvent(cgEvent: wheel), "Could not bridge the wheel gesture"))
            try require(marker() == nil, "Ordinary PDF wheel did not dismiss the auto-scroll marker")
            try await Task.sleep(for: .milliseconds(60))
            let startingCornerPosition = paperPosition()
            let rect = scroll.convert(clip.bounds, from: clip)
            let corner = scroll.convert(NSPoint(x: rect.minX + 3, y: rect.maxY - 3), to: nil)
            try pointer(.otherMouseDown, origin: corner)
            let mark = try unwrap(marker(), "No anchor for the corner click")
            try require(rect.contains(mark.frame), "The indicator clipped at the viewport edge: \(mark.frame), \(rect)")
            try pointer(.otherMouseUp, origin: corner)
            try pointer(.mouseMoved, dy: -8, origin: corner)
            try await Task.sleep(for: .milliseconds(40))
            try require(isStationary(at: startingCornerPosition), "Clamping the indicator changed the real cursor dead zone")
            preview.isHidden = true
            try require(marker() == nil, "Hiding the preview left autoscroll active")
        }
        let viewport = viewer.convert(clip.bounds, from: clip).size
        let edges = scrollEndpoints(clip)
        let nearEdge = viewer.convert(edges.start, from: clip)
        let far = viewer.convert(edges.end, from: clip)
        let scrollingRange = [abs(far.x - nearEdge.x), abs(far.y - nearEdge.y)]
        let sample: [String: Any] = ["initial": [initial.x, initial.y], "near": [near.x, near.y],
                                     "forward": [farther.x, farther.y], "reverse": [reversed.x, reversed.y],
                                     "armed": armed, "firstMovement": measuredFirstMovements, "armMilliseconds": armMs,
                                     "totalMilliseconds": elapsed, "heapBytes": allocation, "visibleControls": controls,
                                     "viewport": [viewport.width, viewport.height], "range": scrollingRange, "uiZoom": preview.previewZoom]
        print(String(decoding: try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]), as: UTF8.self))
        print("PASS native PDF middle-button autoscroll")
    }

    static func runVerticalCrop(fixtures: URL) async throws {
        let body = fixtures.appendingPathComponent("body-footer-60.pdf")
        let path = fixtures.appendingPathComponent("protected-single-path.pdf")
        let original = try Data(contentsOf: body)
        let size = NSSize(width: 520, height: 670)
        let window = PDFAnchorProbeWindow(contentRect: CGRect(origin: CGPoint(x: -2500, y: 80), size: size),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: CGRect(origin: .zero, size: size))
        let host = try unwrap(window.contentView, "Missing crop host")
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.widthAnchor.constraint(equalToConstant: size.width),
            preview.heightAnchor.constraint(equalToConstant: size.height)
        ])
        window.orderFrontRegardless()
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        let viewer = try unwrap(preview.subviews.compactMap { $0 as? PDFView }.first, "Missing PDFKit preview")
        let footer = CGPoint(x: 100, y: 14)
        var samples: [[String: Any]] = []
        var started = ContinuousClock.now
        var statistics = malloc_statistics_t()
        var initialHeap = 0

        func begin() {
            malloc_zone_statistics(nil, &statistics)
            initialHeap = Int(statistics.size_in_use)
            started = .now
        }

        func record(_ name: String, page index: Int, width: CGFloat, height: CGFloat) async throws {
            func actual() -> CGRect { viewer.document?.page(at: index)?.bounds(for: viewer.displayBox) ?? .zero }
            do {
                try await until({ abs(actual().width - width) < 0.01 && abs(actual().height - height) < 0.01 }, name)
            } catch {
                throw Failure("Missing \(name) page dimensions: \(actual())")
            }
            try await Task.sleep(for: .milliseconds(55))
            viewer.layoutSubtreeIfNeeded()
            let page = try unwrap(viewer.document?.page(at: index), "Missing \(name) page")
            let box = page.bounds(for: viewer.displayBox)
            let display = viewer.convert(box, from: page)
            let clip = try unwrap(viewer.documentView?.enclosingScrollView?.contentView, "Missing viewport")
            let viewport = viewer.convert(clip.bounds, from: clip)
            try require(abs(viewport.width - 520) < 0.01 && abs(viewport.height - 640) < 0.01,
                        "Shared crop fixture used the wrong viewport: \(viewport)")
            try require(abs(display.width - 478) < 0.02, "Fitted paper did not keep the 21-point side margins: \(display)")
            var gap: CGFloat?
            if let next = viewer.document?.page(at: index + 1) {
                let nextBounds = viewer.convert(next.bounds(for: viewer.displayBox), from: next)
                gap = display.minY - nextBounds.maxY
                try require(abs((gap ?? 0) - (name == "crop-off" ? 18 : 8)) < 0.02,
                            "Screen spacing after \(name) is \(gap ?? 0) points")
            }
            if viewer.visiblePages.isEmpty {
                try await until({ !viewer.visiblePages.isEmpty }, "PDFKit did not mount the visible pages after \(name)")
            }
            let elapsed = (ContinuousClock.now - started).components
            viewer.documentView?.displayIfNeeded()
            let image = try unwrap(viewer.bitmapImageRepForCachingDisplay(in: viewer.bounds), "Missing actual preview image")
            viewer.cacheDisplay(in: viewer.bounds, to: image)
            let evidence = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
            try image.representation(using: .png, properties: [:])?.write(to: evidence)
            let painted = try unwrap(image.cgImage, "Missing painted preview pixels")
            let rgb = try unwrap(CGColorSpace(name: CGColorSpace.sRGB), "Missing sRGB color space")
            let bitmap = try unwrap(CGContext(data: nil, width: painted.width, height: painted.height,
                                              bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                                  | CGBitmapInfo.byteOrder32Big.rawValue),
                                    "Missing preview pixel buffer")
            bitmap.draw(painted, in: CGRect(x: 0, y: 0, width: painted.width, height: painted.height))
            let pixels = try unwrap(bitmap.data?.assumingMemoryBound(to: UInt8.self), "Missing RGB bytes")
            var red = 0
            var blue = 0
            for y in stride(from: 3, to: painted.height, by: 8) {
                for x in stride(from: 3, to: painted.width, by: 8) {
                    let offset = y * bitmap.bytesPerRow + x * 4
                    let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                    if r > 166 && r - max(g, b) > 89 { red += 1 }
                    if b > 166 && b - max(g, r) > 89 { blue += 1 }
                }
            }
            if name == "compressed-load" || name == "recompress-cached" || name == "cancel-restored" {
                try require(red > 8 && blue > 3, "Visible compressed preview lost its red body or blue footer after \(name): \(red), \(blue)")
            }
            if name == "edge-only" || name == "crop-off" {
                let pageIndices = viewer.visiblePages.compactMap { viewer.document?.index(for: $0) }
                let state = String(describing: preview.readingState())
                try require(blue > 3, "The anchored footer disappeared after \(name), visible pages \(pageIndices), \(state)")
            }
            malloc_zone_statistics(nil, &statistics)
            func controls(_ view: NSView) -> Int {
                guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return 0 }
                return (view is NSControl ? 1 : 0) + view.subviews.map(controls).reduce(0, +)
            }
            samples.append(["name": name, "box": [box.minX, box.minY, box.width, box.height],
                            "displaySize": [display.width, display.height], "zoom": preview.previewZoom,
                            "viewport": [viewport.width, viewport.height], "adjacentGap": gap as Any? ?? NSNull(),
                            "netHeapBytes": Int(statistics.size_in_use) - initialHeap,
                            "visibleControls": controls(preview), "paintedRedSamples": red, "paintedBlueSamples": blue,
                            "settledMilliseconds": Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15])
        }

        func centerFooter() {
            preview.restoreReadingState(.init(page: 20, zoom: Double(viewer.scaleFactor), fitWidth: true, x: footer.x, y: footer.y))
        }

        func verifyFooter(_ operation: String) throws {
            let state = try unwrap(preview.readingState(), "Missing reading position after \(operation)")
            try require(state.page == 20 && hypot((state.x ?? 0) - footer.x, (state.y ?? 0) - footer.y) < 0.15,
                        "Footer source position after \(operation): \(state)")
        }

        func views(_ root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap(views)
        }

        func setting(_ name: String, sheet: NSWindow) throws -> NSButton {
            return try unwrap(sheet.contentView.flatMap { views($0).compactMap { $0 as? NSButton }.first { $0.title == name } },
                              "Missing \(name)")
        }

        preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: true)
        begin()
        preview.display(body)
        try await record("compressed-load", page: 19, width: 132, height: 74)
        centerFooter()
        try verifyFooter("load")
        let page = try unwrap(viewer.document?.page(at: 19), "Missing compressed source page")
        var inverse: [Double] = []
        var annotations: [AIPDFQuote]?
        preview.onInverse = { inverse = [Double($0), $1, $2] }
        preview.onAnnotateSelection = { quotes, _ in annotations = quotes }
        func mouse(_ type: NSEvent.EventType, _ pt: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
            let local = viewer.convert(viewer.convert(pt, from: page), to: nil)
            let event = try unwrap(NSEvent.mouseEvent(with: type, location: local, modifierFlags: modifiers,
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing native pointer event")
            try require(preview.handlePreviewEvent(event), "Preview did not consume \(type)")
        }
        try mouse(.leftMouseDown, CGPoint(x: 66, y: 10), modifiers: .command)
        try require(inverse.count == 3 && inverse[0] == 20 && abs(inverse[1] - 100) < 0.02 && abs(inverse[2] - 286) < 0.02,
                    "Compressed footer inverse did not recover physical coordinates: \(inverse)")
        let footerPoint = viewer.convert(viewer.convert(CGPoint(x: 66, y: 10), from: page), to: nil)
        let menu = preview.contextMenu(at: footerPoint)
        let jump = try unwrap(menu.items.first { $0.title == "跳转到源码" }, "Missing Windows PDF right-click item")
        let action = try unwrap(jump.action, "Missing PDF right-click action")
        let clicked = inverse
        inverse = []
        try require(NSApp.sendAction(action, to: jump.target, from: jump) && inverse == clicked,
                    "The PDF right-click used different source coordinates")
        preview.beginAnnotation()
        try mouse(.leftMouseDown, CGPoint(x: 15, y: 64))
        try mouse(.leftMouseDragged, CGPoint(x: 76, y: 7))
        try mouse(.leftMouseUp, CGPoint(x: 76, y: 7))
        try await until({ annotations != nil }, "No annotation for the two cropped bands")
        let regions = try unwrap(annotations, "Missing two-band annotation")
        try require(regions.count == 2 && regions.allSatisfy { $0.page == 20 }
                    && abs(regions[0].y - 32) < 0.1 && abs(regions[1].y - 276) < 0.1,
                    "The annotation did not split at the original page's removed gap: \(regions.map(\.y))")
        preview.endAnnotationMode()

        var saved: SettingsPanel.Choice?
        let panel = SettingsPanel(settings: BridgeSettings(), follow: 2, live: true, invert: false,
                                  crop: true, compress: true, debounce: 1000, preview: preview) { width, invert, crop, compress in
            preview.setMaximumAutomaticWidth(width)
            preview.applyAppearance(dark: false, invert: invert, autoCrop: crop, compress: compress)
        }
        panel.begin(for: window) { saved = $0 }
        try await until({ window.attachedSheet != nil }, "The native crop settings sheet did not open")
        let sheet = try unwrap(window.attachedSheet, "Missing crop sheet")
        let compress = try setting("压缩纵向空白", sheet: sheet)
        let crop = try setting("PDF 自动裁边", sheet: sheet)
        try require(compress.state == .on && compress.isEnabled, "Compression was not initially enabled")
        begin()
        compress.performClick(nil)
        try await record("edge-only", page: 19, width: 132, height: 274)
        try verifyFooter("edge only")
        begin()
        crop.performClick(nil)
        try require(!compress.isEnabled && compress.state == .off, "Compression stayed clickable when outer crop was disabled")
        try await record("crop-off", page: 19, width: 200, height: 300)
        try verifyFooter("crop off")
        crop.performClick(nil)
        begin()
        compress.performClick(nil)
        try await record("recompress-cached", page: 19, width: 132, height: 74)
        try verifyFooter("recompress")
        crop.performClick(nil)
        try require(!compress.isEnabled && compress.state == .on, "Disabling crop dropped the checked compression preference")
        crop.performClick(nil)
        try require(compress.isEnabled && compress.state == .on, "Re-enabling crop lost the checked compression preference")
        compress.performClick(nil)
        let sizeField = try unwrap(sheet.contentView.flatMap { views($0).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityLabel() == "编辑器字号"
        } }, "Missing font size field")
        try require(sheet.makeFirstResponder(sizeField), "The font size field did not focus")
        let editor = try unwrap(sizeField.currentEditor() as? NSTextView, "Missing font field editor")
        editor.insertText("9", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try setting("保存", sheet: sheet).performClick(nil)
        try await until({ sheet.attachedSheet != nil }, "Invalid font size did not warn during the PDF draft")
        let warning = try unwrap(sheet.attachedSheet, "Missing owned warning")
        try require(window.attachedSheet === sheet && saved == nil && compress.state == .off,
                    "A warning dismissed the settings or applied the PDF draft")
        try await until({
            viewer.document?.page(at: 19)?.bounds(for: viewer.displayBox).height == 274
        }, "The source warning rolled back the provisional PDF crop")
        try verifyFooter("invalid font setting")
        try setting("确定", sheet: warning).performClick(nil)
        try await until({ sheet.attachedSheet == nil }, "The source warning did not close")
        begin()
        try setting("取消", sheet: sheet).performClick(nil)
        try await until({ window.attachedSheet == nil }, "Cancel did not close the crop sheet")
        try await record("cancel-restored", page: 19, width: 132, height: 74)
        try verifyFooter("cancel")
        try require(saved == nil, "Cancel wrote to settings")
        try require(Data(contentsOf: body) == original, "Preview modified original PDF bytes")
        preview.printDocument()
        let printWindow = try unwrap(NSApp.windows.first { $0.windowController is AdvancedPrintWindow },
                                     "The compressed preview did not open advanced printing")
        let printController = try unwrap(printWindow.windowController, "Missing print controller")
        let printed = try unwrap(Mirror(reflecting: printController).children.first { $0.label == "source" }?.value as? PDFPrintSource,
                                  "Missing print source snapshot")
        try require(printed.readingPage == 19 && printed.data == original && printed.sizes.first == CGSize(width: 200, height: 300),
                    "Advanced printing used compressed dimensions, bytes or the wrong visible page")
        try require(abs((printed.visibleRegion?.height ?? 0) - 274) < 0.02,
                    "Current-view printing did not bound both retained bands in original coordinates")
        printWindow.close()

        begin()
        preview.display(path)
        try await record("protected-vector", page: 0, width: 200, height: 177)
        let graphic = try unwrap(viewer.document?.page(at: 0), "Missing protected graphic")
        try require(abs(graphic.bounds(for: .cropBox).minY - 84) < 0.01,
                    "Spacing inside a single vector object was removed")

        let rotated = fixtures.appendingPathComponent("body-rotated-90.pdf")
        begin()
        preview.display(rotated)
        try await record("rotated-vector", page: 0, width: 132, height: 260)
        let json = try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
        print("PASS native PDF vertical compression, crop settings, anchors and annotations")
    }

    static func runZoom(source: URL) async throws {
        let recording = CommandLine.arguments.contains("--record-zoom")
        let initial = NSSize(width: 520, height: 670)
        let window = PDFAnchorProbeWindow(contentRect: NSRect(origin: NSPoint(x: -2500, y: 50), size: initial),
                                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: NSRect(origin: .zero, size: initial))
        let host = try unwrap(window.contentView, "Missing native host")
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        let previewWidth = preview.widthAnchor.constraint(equalToConstant: initial.width)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor), previewWidth,
            preview.topAnchor.constraint(equalTo: host.topAnchor), preview.heightAnchor.constraint(equalToConstant: initial.height)
        ])
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.setContentSize(initial)
        preview.display(source)
        host.layoutSubtreeIfNeeded()
        let viewer = try unwrap(preview.subviews.first { $0 is PDFView } as? PDFView, "Missing PDFKit view")
        let document = try unwrap(viewer.document, "Missing PDF test document")
        let page = try unwrap(document.page(at: 1), "Missing landscape second page")
        let clip = try unwrap(viewer.documentView?.enclosingScrollView?.contentView, "Missing PDF scroll viewport")
        let pageBounds = page.bounds(for: viewer.displayBox)
        let center = NSPoint(x: pageBounds.midX, y: pageBounds.midY)
        let windowsManualScale = 0.65 * 96 / 72
        let buttons = preview.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        let zoomIn = try unwrap(buttons.first { $0.toolTip == "放大" }, "Missing print preview zoom-in button")
        let zoomOut = try unwrap(buttons.first { $0.toolTip == "缩小" }, "Missing print preview zoom-out button")
        let fit = try unwrap(buttons.first { $0.toolTip == "适合宽度" }, "Missing fit-width button")
        var samples: [[String: Any]] = []
        var started = ContinuousClock.now
        var heapBefore = 0

        func heap() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return Int(statistics.size_in_use)
        }

        func beginAction() {
            heapBefore = heap()
            started = .now
        }

        func controlCount(_ view: NSView) -> Int {
            if view.isHiddenOrHasHiddenAncestor || view.visibleRect.isEmpty { return 0 }
            return (view is NSControl ? 1 : 0) + view.subviews.map(controlCount).reduce(0, +)
        }

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(54))
            host.layoutSubtreeIfNeeded()
        }

        func centerPage(_ zoom: Double) async throws {
            preview.restoreReadingState(.init(page: 2, zoom: zoom, fitWidth: false, x: center.x, y: center.y))
            try await settle()
        }

        func screenPoint(_ point: NSPoint, on page: PDFPage) -> NSPoint {
            let local = viewer.convert(point, from: page)
            let viewport = viewer.convert(clip.bounds, from: clip)
            return NSPoint(x: local.x - viewport.minX, y: local.y - viewport.minY)
        }

        func report(_ name: String, point: NSPoint, page: PDFPage, before: NSPoint, beforeZoom: CGFloat,
                    adjustment: NSPoint = .zero, handled: Bool? = nil, factor: CGFloat? = nil) throws {
            let after = screenPoint(point, on: page)
            let delta = hypot(after.x - before.x - adjustment.x, after.y - before.y - adjustment.y)
            let viewport = viewer.convert(clip.bounds, from: clip)
            let elapsed = (ContinuousClock.now - started).components
            let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
            let extraHeap = heap() - heapBefore
            samples.append(["operation": name, "page": document.index(for: page) + 1, "documentPoint": [point.x, point.y],
                            "currentPage": preview.currentPageNumber ?? 0, "settledMilliseconds": milliseconds,
                            "visibleControls": controlCount(preview), "netHeapBytes": extraHeap,
                            "viewport": [viewport.width, viewport.height], "preview": [preview.bounds.width, preview.bounds.height],
                            "before": [before.x, before.y], "after": [after.x, after.y],
                            "adjustment": [adjustment.x, adjustment.y], "error": delta, "oldScale": beforeZoom, "newScale": viewer.scaleFactor,
                            "handled": handled as Any? ?? NSNull()])
            if !recording {
                try require(delta < 1.1, "\(name) moved the selected page point: \(before) → \(after), target shift \(adjustment)")
                if let handled { try require(handled, "\(name) failed to consume the modifier wheel") }
                if let factor { try require(abs(viewer.scaleFactor - beforeZoom * factor) < 0.005, "\(name) used the wrong zoom step") }
            }
        }

        func wheel(at viewPoint: NSPoint, direction: Int32) throws -> Bool {
            let quartz = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                            wheel1: direction, wheel2: 0, wheel3: 0), "Cannot make native scroll event")
            let screen = window.convertPoint(toScreen: viewer.convert(viewPoint, to: nil))
            quartz.location = NSPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
            quartz.flags = .maskControl
            return preview.handlePreviewEvent(try unwrap(NSEvent(cgEvent: quartz), "Missing native Control-wheel event"))
        }

        try await centerPage(windowsManualScale)
        let viewport = viewer.convert(clip.bounds, from: clip)
        try require(abs(viewport.width - initial.width) <= 2,
                    "Unexpected viewport \(viewport.size), preview \(preview.frame), host \(host.frame), viewer \(viewer.frame)")
        for (button, name, step) in [(zoomIn, "toolbar-in", CGFloat(1.15)), (zoomOut, "toolbar-out", CGFloat(1 / 1.15))] {
            let old = viewer.scaleFactor
            let before = screenPoint(center, on: page)
            beginAction()
            button.performClick(nil)
            try await settle()
            try report(name, point: center, page: page, before: before, beforeZoom: old, factor: step)
        }

        try await centerPage(windowsManualScale)
        let pointerPagePoint = NSPoint(x: 263.884605, y: pageBounds.maxY - 247.153846)
        for direction: Int32 in [1, -1] {
            let old = viewer.scaleFactor
            let before = screenPoint(pointerPagePoint, on: page)
            let point = viewer.convert(pointerPagePoint, from: page)
            beginAction()
            let handled = try wheel(at: point, direction: direction)
            try await settle()
            try report(direction > 0 ? "wheel-in-interior" : "wheel-out-interior", point: pointerPagePoint, page: page,
                       before: before, beforeZoom: old, handled: handled, factor: direction > 0 ? 1.1 : 1 / 1.1)
        }

        let thirdPage = try unwrap(document.page(at: 2), "Missing smaller third page")
        let thirdPageBounds = thirdPage.bounds(for: viewer.displayBox)
        preview.restoreReadingState(.init(page: 3, zoom: windowsManualScale, fitWidth: false,
                                          x: thirdPageBounds.midX, y: thirdPageBounds.midY))
        try await settle()
        let thirdPoint = NSPoint(x: 54, y: thirdPageBounds.maxY - 164.076919)
        let thirdBefore = screenPoint(thirdPoint, on: thirdPage)
        let thirdZoom = viewer.scaleFactor
        beginAction()
        let handledThird = try wheel(at: viewer.convert(thirdPoint, from: thirdPage), direction: 1)
        try await settle()
        try report("wheel-third-page", point: thirdPoint, page: thirdPage, before: thirdBefore, beforeZoom: thirdZoom,
                   handled: handledThird, factor: 1.1)

        preview.restoreReadingState(.init(page: 2, zoom: windowsManualScale, fitWidth: false, x: center.x, y: pageBounds.maxY - 45))
        try await settle()
        let firstPage = try unwrap(document.page(at: 0), "Missing portrait first page")
        let secondBounds = viewer.convert(pageBounds, from: page)
        let firstBounds = viewer.convert(firstPage.bounds(for: viewer.displayBox), from: firstPage)
        let firstBelow = firstBounds.midY < secondBounds.midY
        let edge = firstBelow ? secondBounds.minY : secondBounds.maxY
        let firstEdge = firstBelow ? firstBounds.maxY : firstBounds.minY
        let gap = NSPoint(x: secondBounds.midX, y: edge + (firstEdge - edge) / 3)
        let edgePoint = viewer.convert(NSPoint(x: gap.x, y: edge), to: page)
        try require(viewer.page(for: gap, nearest: false) == nil, "The wheel fixture did not hit a gap")
        let beforeGap = screenPoint(edgePoint, on: page)
        let gapZoom = viewer.scaleFactor
        beginAction()
        let handledGap = try wheel(at: gap, direction: 1)
        try await settle()
        try report("wheel-nearest-gap", point: edgePoint, page: page, before: beforeGap, beforeZoom: gapZoom,
                   handled: handledGap, factor: 1.1)

        for (name, autoFit, crop) in [("resize-manual", false, false), ("resize-fit", true, false),
                                     ("resize-cropped-fit", true, true)] {
            try await centerPage(windowsManualScale)
            if autoFit { fit.performClick(nil); try await settle() }
            if crop {
                let originalBounds = page.bounds(for: viewer.displayBox)
                preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: false)
                try await until({ page.bounds(for: viewer.displayBox) != originalBounds }, "PDF crop analysis did not change page two")
                let cropped = page.bounds(for: viewer.displayBox)
                preview.restoreReadingState(.init(page: 2, zoom: Double(viewer.scaleFactor), fitWidth: true,
                                                  x: cropped.midX, y: cropped.midY))
                try await settle()
            }
            let oldClip = clip.bounds
            let readingCenter = NSPoint(x: oldClip.midX, y: oldClip.midY)
            let viewerPoint = viewer.convert(readingCenter, from: clip)
            let originalPage = try unwrap(viewer.page(for: viewerPoint, nearest: false), "Reading center missed its original page")
            let readingPoint = viewer.convert(viewerPoint, to: originalPage)
            for width in [420.0, 330.0, initial.width] {
                let before = screenPoint(readingPoint, on: originalPage)
                let oldSize = viewer.convert(clip.bounds, from: clip).size
                let oldZoom = viewer.scaleFactor
                beginAction()
                window.setContentSize(NSSize(width: width, height: initial.height))
                previewWidth.constant = width
                try await settle()
                let size = viewer.convert(clip.bounds, from: clip).size
                let adjustment = NSPoint(x: (size.width - oldSize.width) / 2, y: (size.height - oldSize.height) / 2)
                try report(name, point: readingPoint, page: originalPage, before: before,
                           beforeZoom: oldZoom, adjustment: adjustment, factor: autoFit ? nil : 1)
                if autoFit && !crop && !recording {
                    let expected = (width - 42) / 792
                    try require(abs(viewer.scaleFactor - expected) < 0.005,
                                "Auto width \(width) did not leave the original 21-point side margins: \(viewer.scaleFactor) vs \(expected)")
                    let exposed = viewer.convert(pageBounds, from: page).width
                    try require(abs(exposed - (width - 42)) < 1, "Widest displayed page did not fill its fitted area")
                }
            }
        }
        if !recording {
            let readingCenter = NSPoint(x: 396, y: 331)
            preview.restoreReadingState(.init(page: 2, zoom: Double(viewer.scaleFactor), fitWidth: true,
                                              x: readingCenter.x, y: readingCenter.y))
            try await settle()
            let original = viewer.scaleFactor
            preview.setMaximumAutomaticWidth(10)
            try await settle()
            try require(preview.isAutomaticWidth && preview.maximumAutomaticWidth == 10 && viewer.scaleFactor < original,
                        "Physical width cap did not reduce the fitted viewport")
            preview.setMaximumAutomaticWidth(30)
            try await settle()
            try require(abs(viewer.scaleFactor - original) < 0.005, "Returning to the original cap did not restore fitted width")
            try await runPreviewSettings(in: window, preview: preview)
        }
        let json = try JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
        print("PASS native PDF toolbar, pointer wheel and resize anchors")
    }

    private static func runPreviewSettings(in window: NSWindow, preview: PDFPreview) async throws {
        preview.setPreviewZoom(automatic: false, ratio: 0.65)
        let initial = try unwrap(preview.readingState(), "Missing reading position for settings replay")
        var saved: SettingsPanel.Choice?

        func openSettings() async throws -> NSWindow {
            let panel = SettingsPanel(settings: BridgeSettings(), follow: 2, live: true, invert: false,
                                      crop: true, compress: false, debounce: 1000, preview: preview) { width, invert, crop, compress in
                preview.setMaximumAutomaticWidth(width)
                preview.applyAppearance(dark: false, invert: invert, autoCrop: crop, compress: compress)
            }
            panel.begin(for: window) { saved = $0 }
            try await until({ window.attachedSheet != nil }, "The native preview settings sheet did not open")
            return try unwrap(window.attachedSheet, "Missing preview settings sheet")
        }

        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }

        func control<T: NSControl>(_ type: T.Type, in sheet: NSWindow, label: String) throws -> T {
            let root = try unwrap(sheet.contentView, "Missing sheet content")
            return try unwrap(views(in: root).compactMap { $0 as? T }.first { control in
                control.accessibilityLabel() == label || (control as? NSButton)?.title == label
            }, "Missing settings control \(label)")
        }

        func enter(_ text: String, into field: NSTextField, in sheet: NSWindow) throws {
            try require(sheet.makeFirstResponder(field), "Could not focus \(field.accessibilityLabel() ?? "settings value")")
            let editor = try unwrap(field.currentEditor() as? NSTextView, "Missing settings field editor")
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }

        func close(_ sheet: NSWindow, action: String) async throws {
            try control(NSButton.self, in: sheet, label: action).performClick(nil)
            try await until({ window.attachedSheet == nil }, "The settings sheet did not close after \(action)")
        }

        func checkReading(_ action: String) throws {
            let updated = try unwrap(preview.readingState(), "Preview lost its reading position after \(action)")
            let distance = hypot((updated.x ?? 0) - (initial.x ?? 0), (updated.y ?? 0) - (initial.y ?? 0))
            try require(updated.page == initial.page && distance < 1,
                        "\(action) moved the reading position: \(initial) → \(updated)")
        }

        let manual = try await openSettings()
        try control(NSButton.self, in: manual, label: "放大").performClick(nil)
        let zoom = try control(NSTextField.self, in: manual, label: "PDF 缩放倍率")
        let value = zoom.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "%％")).replacingOccurrences(of: ",", with: ".")
        try require(!preview.isAutomaticWidth && abs(preview.previewZoom - 0.7475) < 0.0001 && Double(value) == 74.75,
                    "The live plus button did not update both the draft field and preview")
        try checkReading("live plus")
        try await close(manual, action: "取消")
        try require(abs(preview.previewZoom - 0.65) < 0.0001, "Cancel did not restore the original zoom")
        try checkReading("cancel manual zoom")

        for commit in [false, true] {
            let automatic = try await openSettings()
            try control(NSButton.self, in: automatic, label: "自动宽度").performClick(nil)
            let normal = preview.previewZoom
            let width = try control(NSTextField.self, in: automatic, label: "自动宽度上限（厘米）")
            try enter("1", into: width, in: automatic)
            try require(preview.maximumAutomaticWidth == 1 && preview.previewZoom < 0.2,
                        "Automatic width incorrectly used the manual minimum at a 1 cm cap")
            try checkReading("one centimeter cap")
            let field = try unwrap(width.currentEditor() as? NSTextView, "Live auto width moved focus away from the field")
            field.insertText("0", replacementRange: NSRange(location: field.string.utf16.count, length: 0))
            try require(preview.isAutomaticWidth && width.currentEditor() === field && preview.maximumAutomaticWidth == 10 && preview.previewZoom < normal,
                        "The physical cap did not apply live")
            try checkReading("ten centimeter cap")
            try await close(automatic, action: commit ? "保存" : "取消")
            if commit {
                try require(saved?.settings.autoWidthMaximumCm == 10 && preview.maximumAutomaticWidth == 10,
                            "Saving lost the accepted width cap")
            } else {
                try require(saved == nil && preview.maximumAutomaticWidth == 30 && !preview.isAutomaticWidth && abs(preview.previewZoom - 0.65) < 0.0001,
                            "Cancelling auto width changed saved settings or left the preview in auto mode")
                try checkReading("cancel cap change")
            }
        }
        print("PASS native typesetting settings live zoom, width cap, cancel rollback and save")
    }

    static func run() async throws {
        let app = NSApplication.shared
        var displayedMenus: [[String]] = []
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                displayedMenus.append(menu.items.map(\.title))
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(tracking) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let pdf = root.appendingPathComponent("preview.pdf")
        var paper = CGRect(x: 0, y: 0, width: 320, height: 440)
        guard let author = CGContext(pdf as CFURL, mediaBox: &paper, nil) else { throw Failure("Cannot make fixture PDF") }
        author.beginPDFPage(nil)
        author.setFillColor(CGColor(gray: 0.2, alpha: 1))
        author.fill(CGRect(x: 80, y: 160, width: 90, height: 90))
        author.endPDFPage()
        author.closePDF()

        let window = TeXeedWindow(contentRect: NSRect(x: -2500, y: 50, width: 940, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = try unwrap(window.contentView, "Missing window content")
        let primary = PDFPreview(frame: NSRect(x: 0, y: 0, width: 470, height: 560))
        let dock = PDFPreview(frame: NSRect(x: 470, y: 0, width: 470, height: 560))
        host.addSubview(primary)
        host.addSubview(dock)
        var inverse: [(Int, Double, Double)] = []
        var primaryMarkings: [Bool] = []
        var dockMarkings: [Bool] = []
        var captures: [([AIPDFQuote], String)] = []
        primary.onInverse = { inverse.append(($0, $1, $2)) }
        primary.onAnnotationModeChanged = { primaryMarkings.append($0) }
        dock.onAnnotationModeChanged = { dockMarkings.append($0) }
        primary.onAnnotateSelection = { captures.append(($0, $1)) }
        dock.onAnnotateSelection = { _, _ in }
        primary.display(pdf)
        dock.display(pdf)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        func windowPoint(_ point: CGPoint, _ preview: PDFPreview) throws -> CGPoint {
            let viewer = try unwrap(preview.subviews.first { $0 is PDFView } as? PDFView, "Missing PDF view")
            let page = try unwrap(viewer.document?.page(at: 0), "Missing fixture page")
            return viewer.convert(viewer.convert(point, from: page), to: nil)
        }

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = [], count: Int = 1,
                   in target: NSWindow? = nil) throws -> NSEvent {
            try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (target ?? window).windowNumber,
                                          context: nil, eventNumber: 0, clickCount: count, pressure: 1), "Cannot make mouse event")
        }

        let point = try windowPoint(CGPoint(x: 120, y: 200), primary)
        let dockPoint = try windowPoint(CGPoint(x: 120, y: 200), dock)
        let menu = primary.contextMenu(at: point)
        try require(menu.items.map(\.title) == ["跳转到源码", "AI 圈点"], "Unexpected PDF context menu commands")
        try require(menu.items.allSatisfy(\.isEnabled), "Loaded page commands should be enabled")
        menu.performActionForItem(at: 0)
        let location = try unwrap(inverse.last, "Missing SyncTeX position")
        try require(location.0 == 1 && abs(location.1 - 120) < 0.1 && abs(location.2 - 240) < 0.1,
                    "SyncTeX moved to a different page point: \(location)")
        app.sendEvent(try mouse(.leftMouseDown, point, flags: .command))
        try require(inverse.count == 2, "AppKit did not dispatch Command-click before PDFKit")
        let margin = primary.contextMenu(at: CGPoint(x: -900, y: -900))
        try require(!margin.items[0].isEnabled && margin.items[1].isEnabled, "Outside-page SyncTeX must be disabled")

        func click(_ point: CGPoint, control: Bool = false, in target: NSWindow? = nil) throws {
            let flags: NSEvent.ModifierFlags = control ? .control : []
            app.sendEvent(try mouse(control ? .leftMouseDown : .rightMouseDown, point, flags: flags, in: target))
            app.sendEvent(try mouse(control ? .leftMouseUp : .rightMouseUp, point, flags: flags, in: target))
        }

        try click(point)
        try await until({ displayedMenus.count == 1 }, "AppKit did not display the primary PDF context menu")
        try click(dockPoint, control: true)
        try await until({ displayedMenus.count == 2 }, "AppKit did not display the docked PDF Control-click menu")
        try require(displayedMenus == [["跳转到源码", "AI 圈点"], ["跳转到源码", "AI 圈点"]],
                    "AppKit displayed a non-TeXeed PDF context menu: \(displayedMenus)")

        let topLeft = try windowPoint(CGPoint(x: 90, y: 240), primary)
        let bottomRight = try windowPoint(CGPoint(x: 150, y: 180), primary)
        func drag() throws {
            for (type, place) in [(NSEvent.EventType.leftMouseDown, topLeft), (.leftMouseDragged, point), (.leftMouseUp, bottomRight)] {
                try require(primary.handlePreviewEvent(try mouse(type, place)), "Lost PDF rectangle gesture \(type.rawValue)")
            }
        }

        try drag()
        try require(captures.isEmpty && primaryMarkings.isEmpty, "Unarmed drag must wait for context confirmation")
        primary.contextMenu(at: point).performActionForItem(at: 1)
        try await until({ captures.count == 1 }, "First PDF drag did not produce a capture")
        try verify(captures[0])
        let expected = primary.convert(topLeft, from: nil)
        let anchor = try unwrap(primary.annotationAnchor, "Missing annotation popup anchor")
        try require(abs(anchor.minX - expected.x - 4) < 2 && abs(anchor.maxY - expected.y) < 2,
                    "Popup anchor is detached from the selected PDF area: \(anchor)")

        primary.contextMenu(at: point).performActionForItem(at: 1)
        let marking = primary.contextMenu(at: point)
        try require(primaryMarkings == [true] && dockMarkings.isEmpty, "Drawing mode should affect only the originating pane")
        try require(marking.items.map(\.title) == ["跳转到源码", "AI 圈点", "结束 AI 圈点"] && !marking.items[1].isEnabled,
                    "Drawing menu should expose End and disable empty capture")
        try drag()
        try await until({ captures.count == 2 }, "Active PDF drag did not produce a capture")
        try verify(captures[1])
        _ = primary.handlePreviewEvent(try mouse(.rightMouseDown, point, count: 2))
        _ = primary.handlePreviewEvent(try mouse(.rightMouseUp, point, count: 2))
        try require(primaryMarkings == [true, false] && primary.contextMenu(at: point).items.count == 2,
                    "Secondary double-click must end marking without opening a menu")

        let view = try unwrap(primary.subviews.first { $0 is PDFView } as? PDFView, "Missing primary PDF view")
        let shown = try unwrap(view.document, "Missing loaded PDF")
        primary.restoreReadingState(.init(page: 1, zoom: 1.37, fitWidth: false, x: nil, y: nil))
        primary.display(pdf)
        try require(view.document === shown && abs((primary.readingState()?.zoom ?? 0) - 1.37) < 0.01,
                    "Republishing identical PDF bytes replaced the document or moved its zoom")
        let rebuilt = root.appendingPathComponent("rebuilt.pdf")
        guard let writer = CGContext(rebuilt as CFURL, mediaBox: &paper, nil) else { throw Failure("Cannot make rebuilt PDF") }
        for _ in 0..<2 {
            writer.beginPDFPage(nil)
            writer.setFillColor(CGColor(gray: 0.4, alpha: 1))
            writer.fill(CGRect(x: 30, y: 50, width: 80, height: 100))
            writer.endPDFPage()
        }
        writer.closePDF()
        try Data(contentsOf: rebuilt).write(to: pdf, options: .atomic)
        primary.display(pdf)
        try require(view.document !== shown && primary.pageCount == 2,
                    "Changed PDF bytes at the same URL did not load")
        menu.performActionForItem(at: 0)
        try require(inverse.count == 2, "An old menu navigated a replaced PDF")

        let textWindow = TeXeedWindow(contentRect: NSRect(x: -3100, y: 50, width: 550, height: 430),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        textWindow.isReleasedWhenClosed = false
        let plain = NSTextView(frame: NSRect(x: 20, y: 180, width: 180, height: 80))
        plain.string = "项目搜索或编辑"
        plain.setSelectedRange(NSRange(location: 0, length: 2))
        let feature = FeatureMenuTextView(frame: NSRect(x: 250, y: 180, width: 180, height: 80))
        let passive = NSTextField(labelWithString: "说明文字")
        passive.isSelectable = true
        passive.frame = NSRect(x: 20, y: 130, width: 170, height: 30)
        let field = NSTextField(string: "当前设置")
        field.frame = NSRect(x: 250, y: 130, width: 170, height: 30)
        for view in [plain, feature, passive, field] { textWindow.contentView?.addSubview(view) }
        textWindow.orderFrontRegardless()
        defer { textWindow.orderOut(nil) }
        let editingMenu = TeXeedTextContextMenu.editing(plain)
        try require(editingMenu.items.map(\.title) == ["剪切", "复制", "粘贴"], "Unexpected text context operations")
        try require(editingMenu.items[0].isEnabled && editingMenu.items[1].isEnabled, "Selected text should enable cut and copy")
        plain.isEditable = false
        let readOnly = TeXeedTextContextMenu.editing(plain)
        try require(readOnly.items.map(\.isEnabled) == [false, true, false], "Read-only text should only allow copy")
        plain.isEditable = true

        try click(CGPoint(x: 60, y: 220), in: textWindow)
        try click(CGPoint(x: 60, y: 220), control: true, in: textWindow)
        try click(CGPoint(x: 290, y: 220), in: textWindow)
        try click(CGPoint(x: 60, y: 143), in: textWindow)
        try click(CGPoint(x: 290, y: 143), in: textWindow)
        try require(Array(displayedMenus.dropFirst(2)) == [["剪切", "复制", "粘贴"], ["剪切", "复制", "粘贴"],
                                                         ["功能专用操作"], ["剪切", "复制", "粘贴"]],
                    "Scoped fallbacks changed feature or passive control routing: \(displayedMenus)")

        plain.isEditable = false
        plain.setSelectedRange(NSRange(location: 0, length: 2))
        let selectedRect = plain.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let selectedPoint = textWindow.convertPoint(fromScreen: CGPoint(x: selectedRect.midX, y: selectedRect.midY))
        try click(CGPoint(x: 180, y: 220), in: textWindow)
        try require(displayedMenus.count == 6, "Read-only context appeared outside the selected text")
        try click(selectedPoint, in: textWindow)
        try require(displayedMenus.count == 7 && displayedMenus.last == ["剪切", "复制", "粘贴"],
                    "Read-only context did not open on the selected text: \(displayedMenus)")

        let sheet = NSAlert()
        sheet.messageText = "TeXeed context fixture"
        let accessory = NSTextField(string: "对话框输入")
        accessory.frame = NSRect(x: 0, y: 0, width: 240, height: 28)
        sheet.accessoryView = accessory
        var closed = false
        sheet.beginTeXeedSheetModal(for: textWindow) { _ in closed = true }
        try await until({ sheet.window.sheetParent === textWindow }, "Accessory sheet did not attach")
        let sheetPoint = accessory.convert(CGPoint(x: accessory.bounds.midX, y: accessory.bounds.midY), to: nil)
        try click(sheetPoint, control: true, in: sheet.window)
        try require(displayedMenus.count == 8 && displayedMenus.last == ["剪切", "复制", "粘贴"],
                    "Owned accessory sheet did not get the TeXeed text menu: \(displayedMenus)")
        textWindow.endSheet(sheet.window, returnCode: .cancel)
        try await until({ closed }, "Accessory sheet completion did not run")

        let outside = NSWindow(contentRect: NSRect(x: -3200, y: 50, width: 420, height: 300),
                               styleMask: [.titled], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        let outsideText = NSTextView(frame: NSRect(x: 20, y: 150, width: 180, height: 80))
        outsideText.string = "System text context remains available"
        outside.contentView?.addSubview(outsideText)
        outside.orderFrontRegardless()
        defer { outside.orderOut(nil) }
        try click(CGPoint(x: 60, y: 185), in: outside)
        try require(displayedMenus.count == 9 && (displayedMenus.last?.count ?? 0) > 3,
                    "A window outside the TeXeed menu policy lost its AppKit menu: \(displayedMenus)")
        let sourceFixture = SourceContextFixture()
        defer { sourceFixture.window.orderOut(nil) }
        func checkSourceMenu(_ path: String, _ text: String, editable: Bool = true) throws -> NSMenu {
            let place = try sourceFixture.select(path, text, editable: editable)
            let previous = displayedMenus.count
            try click(place.point, in: sourceFixture.window)
            let rows = ["批注到当前会话", "", "撤销", "重做", "", "剪切", "复制", "粘贴", "全选", "",
                        "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]
            try require(displayedMenus.count == previous + 1 && displayedMenus.last == rows,
                        "Unexpected native source menu rows for \(path)")
            let menu = try place.menu()
            try require(menu.items[0].isEnabled && menu.items[6].isEnabled && menu.items[5].isEnabled == editable,
                        "Source selection must enable annotation/copy and limit cut to editable text")
            return menu
        }
        var quotes: [AISourceQuote] = []
        sourceFixture.source.onAnnotateSelection = { quotes = $0 }
        let texMenu = try checkSourceMenu("example.tex", SourceContextFixture.tex)
        try require(texMenu.items.suffix(6).allSatisfy(\.isEnabled), "A TeX source command is unavailable")
        texMenu.performActionForItem(at: 0)
        try require(quotes.count == 1 && quotes[0].text == "物理", "Source annotation captured a different selection")
        texMenu.performActionForItem(at: 15)
        try require(sourceFixture.formatted == 1, "The TeX context did not invoke the formatter")
        texMenu.performActionForItem(at: 10)
        try require(sourceFixture.source.text.hasPrefix("% 物理"), "The TeX context did not toggle the comment")

        let markdownMenu = try checkSourceMenu("notes.md", SourceContextFixture.markdown)
        markdownMenu.performActionForItem(at: 15)
        try require(sourceFixture.formatted == 1, "The Markdown context invoked the TeX formatter")
        try require(markdownMenu.items.suffix(6).allSatisfy(\.isEnabled), "Markdown source command labels were disabled")
        markdownMenu.performActionForItem(at: 10)
        try require(sourceFixture.source.text == SourceContextFixture.markdown, "A TeX context command changed Markdown")

        let readOnlyMenu = try checkSourceMenu("locked.tex", SourceContextFixture.tex, editable: false)
        try require(readOnlyMenu.items.suffix(6).allSatisfy(\.isEnabled), "Read-only source command labels were disabled")
        for action in [10, 11, 12, 15] { readOnlyMenu.performActionForItem(at: action) }
        try require(sourceFixture.formatted == 1 && sourceFixture.source.text == SourceContextFixture.tex,
                    "A source command changed read-only text or invoked the formatter")
        print("PASS source context menu labels, source annotation and formatting safety")

        print("PASS native PDF and text context dispatch, exact SyncTeX point, pane routing, rectangular capture, popup anchor and marking")
    }

    @MainActor private final class SourceContextFixture {
        static let tex = "物理示例\n\\emph{A}\n"
        static let markdown = "物理示例\n\n*正文*\n"
        let window: TeXeedWindow
        let source: SourceEditor
        var formatted = 0

        init() {
            window = TeXeedWindow(contentRect: NSRect(x: -4500, y: 20, width: 640, height: 520),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            source = SourceEditor(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
            window.contentView = source
            source.onFormat = { [weak self] in self?.formatted += 1 }
            source.onAnnotateSelection = { _ in }
            window.orderBack(nil)
        }

        func select(_ filename: String, _ body: String, editable: Bool) throws -> (point: CGPoint, menu: @MainActor () throws -> NSMenu) {
            let path = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(filename).path
            source.openDocument(path: path, text: body)
            source.isEditable = editable
            source.layoutSubtreeIfNeeded()
            let editor = try unwrap(views(in: source).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor },
                                    "Missing source text editor")
            let selection = (body as NSString).range(of: "物理")
            editor.setSelectedRange(selection)
            let glyph = editor.firstRect(forCharacterRange: NSRange(location: selection.location, length: 1), actualRange: nil)
            try require(glyph.width > 0, "Source did not lay out selection")
            let point = window.convertPoint(fromScreen: CGPoint(x: glyph.midX, y: glyph.midY))
            let event = try unwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Cannot make source menu event")
            return (point, { try unwrap(editor.menu(for: event), "Missing source context menu") })
        }

        var visibleControls: Int {
            views(in: source).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        private func views(in root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { views(in: $0) }
        }
    }

    private static func measureSourceMenus() async throws {
        let fixture = SourceContextFixture()
        defer { fixture.window.orderOut(nil) }
        let rounds = 400
        let scenarios = [
            ("tex", "example.tex", SourceContextFixture.tex, true),
            ("markdown", "notes.md", SourceContextFixture.markdown, true),
            ("readOnly", "locked.tex", SourceContextFixture.tex, false)
        ]
        func inUseMallocBytes() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.size_in_use)
        }
        func dispatchFormat(in menu: NSMenu) {
            guard let command = menu.item(at: 15), command.isEnabled, let action = command.action else { return }
            NSApp.sendAction(action, to: command.target, from: command)
        }
        var readings: [[String: Any]] = []
        for (scenario, file, text, editable) in scenarios {
            let selection = try fixture.select(file, text, editable: editable)
            let menu = try selection.menu()
            let visible = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.count
            let controls = fixture.visibleControls
            for _ in 0..<25 { try autoreleasepool { dispatchFormat(in: try selection.menu()) } }
            try await Task.sleep(for: .milliseconds(120))
            let formattedAtStart = fixture.formatted
            let before = inUseMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<rounds { try autoreleasepool { dispatchFormat(in: try selection.menu()) } }
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(120))
            let net = inUseMallocBytes() - before
            readings.append([
                "scenario": scenario, "iterations": rounds, "millisecondsPerMenuAndAction": milliseconds / Double(rounds),
                "netNativeMallocBytes": net, "visibleMenuCommands": visible, "visibleEditorControls": controls,
                "formatCallbackCount": fixture.formatted - formattedAtStart
            ])
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: readings, options: .sortedKeys), as: UTF8.self))
    }

    private static func until(_ condition: () -> Bool, _ failure: String) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(failure)
    }

    private static func verify(_ capture: ([AIPDFQuote], String)) throws {
        try require(capture.0.count == 1 && capture.1.count == 64, "Wrong capture count or PDF fingerprint")
        let box = capture.0[0]
        try require(box.page == 1 && abs(box.x - 90) < 1.5 && abs(box.y - 200) < 1.5
                    && abs(box.width - 60) < 1.5 && abs(box.height - 60) < 1.5, "Wrong PDF selection rectangle")
        let png = try unwrap(Data(base64Encoded: box.imageBase64), "Missing PDF crop PNG")
        try require(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10], "Invalid PDF crop PNG")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message) }
    }
}
