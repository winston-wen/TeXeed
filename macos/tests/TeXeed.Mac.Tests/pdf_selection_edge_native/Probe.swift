import AppKit
import Darwin
import PDFKit

@main @MainActor
private struct PDFSelectionEdgeProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Capture {
        let quotes: [AIPDFQuote]
        let revision: String
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
                let baseline = CommandLine.arguments.contains("--baseline")
                let formal = CommandLine.arguments.contains("--formal")
                let phase = CommandLine.arguments.contains("--phase")
                let legacyPhase = CommandLine.arguments.contains("--legacy-phase")
                let data = try await run(fixture: fixture, baseline: baseline, formal: formal, phase: phase, legacyPhase: legacyPhase)
                let json = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    private static func run(fixture: URL, baseline: Bool, formal: Bool, phase: Bool, legacyPhase: Bool) async throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let size = NSSize(width: 520, height: 670)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -3500, y: 50), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = size
        let host = try unwrap(window.contentView, "Missing mounted PDF host")
        let preview = PDFPreview(frame: NSRect(origin: .zero, size: size))
        preview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            preview.widthAnchor.constraint(equalToConstant: size.width),
            preview.heightAnchor.constraint(equalToConstant: size.height)
        ])
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        preview.applyAppearance(dark: false, invert: false, autoCrop: false)
        preview.display(fixture)
        let viewer = try unwrap(preview.subviews.compactMap { $0 as? PDFView }.first, "Missing native PDFKit preview")
        let scroll = try unwrap(viewer.documentView?.enclosingScrollView, "Missing native reading viewport")
        let clip = scroll.contentView
        let viewport = clip.convert(clip.bounds, to: nil)
        try check(abs(viewport.width - 520) < 0.1 && abs(viewport.height - 640) < 0.1, "Unexpected reading viewport \(viewport)")
        try check(viewer.document?.pageCount == 60, "Wrong shared PDF fixture")

        var captures: [Capture] = []
        var errors: [String] = []
        var presses = 0
        preview.onAnnotateSelection = { captures.append(Capture(quotes: $0, revision: $1)) }
        preview.onAnnotationError = { errors.append($0) }
        preview.onUserInteraction = { presses += 1 }

        func paperWindow(_ page: PDFPage) -> CGRect {
            viewer.convert(viewer.convert(page.bounds(for: viewer.displayBox), from: page), to: nil)
        }
        func configurePaper(fromBottom: Bool, compressed: Bool) throws -> PDFPage {
            preview.setPreviewZoom(automatic: false, ratio: compressed ? 3.5 : 3)
            let zoom = try unwrap(preview.readingState()?.zoom, "Missing manual zoom")
            preview.restoreReadingState(.init(page: 20, zoom: zoom, fitWidth: false, x: nil, y: nil))
            let page = try unwrap(viewer.document?.page(at: 19), "Missing page 20")
            let old = paperWindow(page)
            let oldPaperEdge = fromBottom ? old.minY : old.maxY
            let target = fromBottom ? viewport.minY - 80 : viewport.maxY + 80
            let distance = clip.convert(CGPoint(x: 0, y: oldPaperEdge), from: nil).y
                - clip.convert(CGPoint(x: 0, y: target), from: nil).y
            let rect = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: distance))
            clip.scroll(to: rect.origin)
            scroll.reflectScrolledClipView(clip)
            let aligned = paperWindow(page)
            try check(abs((fromBottom ? aligned.minY : aligned.maxY) - target) < 0.1, "Paper edge could not be paired to the matched position")
            return page
        }
        func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "Could not create native pointer event")
        }
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws {
            let mouse = try mouseEvent(type, at: point)
            if !preview.handlePreviewEvent(mouse) {
                let hitPoint = host.superview?.convert(point, from: nil) ?? point
                let hit = host.hitTest(hitPoint).map { String(describing: Swift.type(of: $0)) }
                throw Failure("Native PDF preview did not consume \(type) at \(point), "
                    + "window \(String(describing: mouse.window?.windowNumber))/\(window.windowNumber), hit \(hit ?? "none"), "
                    + "host frame/bounds \(host.frame)/\(host.bounds) at \(hitPoint), "
                    + "viewer frame/bounds \(viewer.frame)/\(viewer.bounds) at \(viewer.convert(point, from: nil))")
            }
        }
        func position(_ point: CGPoint, on page: PDFPage) -> CGPoint {
            viewer.convert(viewer.convert(point, from: nil), to: page)
        }
        func checkSource(_ quotes: [AIPDFQuote]) throws {
            for quote in quotes {
                let png = try unwrap(Data(base64Encoded: quote.imageBase64), "Missing rendered original PNG")
                try check(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10]
                          && quote.y >= 0 && quote.y + quote.height <= 300.01
                          && quote.x >= 0 && quote.x + quote.width <= 200.01,
                          "Capture escaped the physically uncut original PDF")
            }
        }

        func firstPaperMotion(_ page: PDFPage, from origin: CGFloat, entered: UInt64, direction: CGFloat)
            async throws -> (time: UInt64, seen: Double, prior: Double, distance: CGFloat) {
            var prior = elapsed(entered)
            while elapsed(entered) < 150 {
                try await Task.sleep(for: .milliseconds(2))
                let observed = time()
                let distance = paperWindow(page).minY - origin
                let seen = Double(observed - entered) / 1_000_000
                if abs(distance) > 0.01 {
                    try check(abs(distance * direction - 24) < 0.1, "Unexpected first paper step \(distance)")
                    return (observed, seen, prior, distance)
                }
                prior = seen
            }
            throw Failure("The first paper step did not arrive")
        }

        func phaseTrials() async throws -> [String: Any] {
            var samples: [[String: Any]] = []
            var earlyEntries = 0
            var earlyReturns = 0
            for fromBottom in [true, false] {
                let direction: CGFloat = fromBottom ? 1 : -1
                let physicalEdge = fromBottom ? viewport.minY : viewport.maxY
                let start = CGPoint(x: viewport.midX - 30, y: viewport.midY + direction * 30)
                let center = CGPoint(x: viewport.midX + 30, y: viewport.midY - direction * 30)
                let edge = CGPoint(x: center.x, y: physicalEdge + direction * 28)
                for dwell in [132, 144, 144] {
                    let page = try configurePaper(fromBottom: fromBottom, compressed: false)
                    let origin = paperWindow(page).minY
                    try event(.leftMouseDown, at: start)
                    try event(.leftMouseDragged, at: center)
                    let firstValid = time()
                    try await Task.sleep(for: .milliseconds(dwell))
                    try check(abs(paperWindow(page).minY - origin) < 0.01, "Central selection scrolled")
                    let entry = time()
                    try event(.leftMouseDragged, at: edge)
                    let first = try await firstPaperMotion(page, from: origin, entered: entry, direction: direction)
                    let retreat = time()
                    try event(.leftMouseDragged, at: center)
                    let firstPosition = paperWindow(page).minY
                    try await Task.sleep(for: .milliseconds(20))
                    try check(abs(paperWindow(page).minY - firstPosition) < 0.01, "Retreat to center scrolled")
                    let reentry = time()
                    try event(.leftMouseDragged, at: edge)
                    let second = try await firstPaperMotion(page, from: firstPosition, entered: reentry, direction: direction)
                    try event(.leftMouseUp, at: edge)
                    let released = paperWindow(page).minY
                    try await Task.sleep(for: .milliseconds(52))
                    try check(abs(paperWindow(page).minY - released) < 0.01, "Paper continued moving after release")
                    if first.seen < 34 { earlyEntries += 1 }
                    if second.seen < 34 { earlyReturns += 1 }
                    samples.append([
                        "edge": fromBottom ? "bottom" : "top",
                        "centralDwellMS": Double(entry - firstValid) / 1_000_000,
                        "retreatDwellMS": Double(reentry - retreat) / 1_000_000,
                        "entryObservationWindowMS": [first.prior, first.seen],
                        "reentryObservationWindowMS": [second.prior, second.seen],
                        "timeBetweenObservedMovementsMS": Double(second.time - first.time) / 1_000_000,
                        "stepPoints": [first.distance, second.distance],
                        "controls": visibleControls(preview)
                    ])
                }
            }
            if legacyPhase {
                try check(earlyEntries == 0 && earlyReturns == 0, "Baseline did not wait a full period at an edge entry")
            } else {
                try check(earlyEntries >= 4 && earlyReturns >= 4, "Edge movements did not retain the central selection timer phase")
            }
            return ["samples": samples, "earlyEntries": earlyEntries, "earlyReturns": earlyReturns]
        }

        func phaseLifecycle() async throws -> [String: Any] {
            let start = CGPoint(x: viewport.midX - 30, y: viewport.midY)
            let end = CGPoint(x: viewport.midX + 30, y: viewport.minY + 28)
            let page = try configurePaper(fromBottom: true, compressed: false)
            let origin = paperWindow(page).minY
            try event(.leftMouseDown, at: start)
            try event(.leftMouseDragged, at: CGPoint(x: start.x + 1, y: start.y + 1))
            try await Task.sleep(for: .milliseconds(112))
            try check(abs(paperWindow(page).minY - origin) < 0.01, "An invalid central selection scrolled")
            let entry = time()
            try event(.leftMouseDragged, at: end)
            let first = try await firstPaperMotion(page, from: origin, entered: entry, direction: 1)
            try check(first.seen >= 36, "A below-threshold drag armed the timer")
            try event(.leftMouseUp, at: end)

            let endings: [(String, () -> Void)] = [
                ("windowResignedKey", { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window) }),
                ("previewHidden", { preview.isHidden = true }),
                ("annotationCancelled", { preview.cancelAnnotation() }),
                ("previewUnmounted", { preview.removeFromSuperview() })
            ]
            var stopped: [String: CGFloat] = [:]
            for (ending, endDrag) in endings {
                let page = try configurePaper(fromBottom: true, compressed: false)
                let before = paperWindow(page).minY
                try event(.leftMouseDown, at: start)
                let edgeEntry = time()
                try event(.leftMouseDragged, at: end)
                _ = try await firstPaperMotion(page, from: before, entered: edgeEntry, direction: 1)
                endDrag()
                let offset = clip.bounds.origin.y
                try await Task.sleep(for: .milliseconds(100))
                let delta = clip.bounds.origin.y - offset
                try check(abs(delta) < 0.01, "The active timer survived \(ending)")
                let followUp = try mouseEvent(.leftMouseDragged, at: end)
                try check(!preview.handlePreviewEvent(followUp), "The released drag continued after \(ending)")
                stopped[ending] = delta
                if ending == "previewHidden" { preview.isHidden = false }
            }
            return [
                "invalidSelectionFirstObservationMS": [first.prior, first.seen],
                "clipDeltaAfterDragStops": stopped
            ]
        }

        func drag(inset: CGFloat, fromBottom: Bool, capture: Bool = false, compressed: Bool = false)
            async throws -> [String: Any] {
            let page = try configurePaper(fromBottom: fromBottom, compressed: compressed)
            let direction: CGFloat = fromBottom ? 1 : -1
            let initialPageOrigin = paperWindow(page).minY
            let physicalEdge = fromBottom ? viewport.minY : viewport.maxY
            let start = CGPoint(x: viewport.midX - 30, y: physicalEdge + direction * 100)
            let end = CGPoint(x: viewport.midX + 30, y: physicalEdge + direction * inset)
            let sourceStart = position(start, on: page)
            let initialCount = captures.count
            let priorPresses = presses
            let visibleBefore = visibleControls(preview)
            let beforeBytes = mallocBytes()
            let before = time()
            try event(.leftMouseDown, at: start)
            try event(.leftMouseDragged, at: end)
            let dispatch = elapsed(before)
            try check(presses == priorPresses + 1, "AppKit did not route the initiating press to the PDF preview")
            let duration = capture ? 420.0 : 150.0
            var positions = [CGFloat]()
            var positionTimes = [Double]()
            var firstMotion: Double?
            let held = time()
            repeat {
                try await Task.sleep(for: .milliseconds(8))
                let delta = paperWindow(page).minY - initialPageOrigin
                if abs(delta) > 0.01, firstMotion == nil { firstMotion = elapsed(held) }
                if positions.last.map({ abs($0 - delta) > 0.01 }) ?? true {
                    positions.append(delta)
                    positionTimes.append(elapsed(held))
                }
            } while elapsed(held) < duration
            let released = time()
            try event(.leftMouseUp, at: end)
            let releaseOrigin = paperWindow(page).minY
            var results: [String: Any] = [
                "edge": fromBottom ? "bottom" : "top",
                "inset": inset,
                "compressed": compressed,
                "zoomPercent": preview.previewZoom * 100,
                "stayedStill": firstMotion == nil,
                "distance": releaseOrigin - initialPageOrigin,
                "positions": positions,
                "positionSampleMilliseconds": positionTimes,
                "heldMilliseconds": Double(released - held) / 1_000_000,
                "dispatchMilliseconds": dispatch
            ]
            if let firstMotion { results["firstMotionMilliseconds"] = firstMotion }
            let oldBand: CGFloat = baseline ? 25 : 32
            let expectedMoving = inset < oldBand
            let diff = releaseOrigin - initialPageOrigin
            let step = baseline ? abs(clip.convert(NSSize(width: 0, height: 20), to: nil).height) : 24
            if expectedMoving {
                let measured = positions.filter { abs($0) > 0.01 }
                try check(abs(diff) >= step - 0.1 && diff * direction > 0 && !measured.isEmpty,
                          "The unchanged pointer did not extend the selection at \(inset): \(positions)")
                try check(measured.allSatisfy { abs(abs($0) / step - (abs($0) / step).rounded()) < 0.001 },
                          "Selection autoscroll stepped by an unexpected amount: \(positions)")
                try check(zip(positions, positions.dropFirst()).contains { abs(abs($0.1 - $0.0) - step) < 0.1 },
                          "Selection trace never displayed an individual \(step)-point scroll")
            } else {
                try check(abs(diff) < 0.01, "Selection autoscrolled outside its \(oldBand)-point edge band at \(inset)")
            }
            if capture {
                let inside = CGPoint(x: viewport.midX, y: physicalEdge + direction * 44)
                let menu = preview.contextMenu(at: inside)
                let mark = try unwrap(menu.items.firstIndex { $0.title == "AI 圈点" }, "Missing PDF annotation context menu action")
                menu.performActionForItem(at: mark)
                try await wait("capture to finish") { captures.count > initialCount || !errors.isEmpty }
                let captureMilliseconds = elapsed(released)
                try check(errors.isEmpty, "Unexpected error when capturing the actual selection: \(errors)")
                let output = captures[initialCount]
                let pages = Array(Set(output.quotes.map(\.page))).sorted()
                let expectedPages = expectedMoving ? (fromBottom ? [20, 21] : [19, 20]) : [20]
                try check(pages == expectedPages, "Incorrect source pages at \(inset): \(pages) instead of \(expectedPages)")
                try check(output.revision.lowercased() == "58ec2d87aa28ad7c0e83dc737114041f87b8f3b3787d6584feac8d9868029337",
                          "The annotation fingerprint did not use the original PDF")
                try checkSource(output.quotes)
                if !compressed {
                    let area = try unwrap(output.quotes.first { $0.page == 20 }, "Missing original starting page")
                    let matchesOriginal = fromBottom ? abs(area.y - (300 - sourceStart.y)) < 0.1
                        : abs(area.y + area.height - (300 - sourceStart.y)) < 0.1
                    try check(matchesOriginal && abs(area.x - sourceStart.x) < 0.1,
                              "Autoscroll moved the fixed origin of the original-page rectangle")
                }
                results["captureMillisecondsFromRelease"] = captureMilliseconds
                results["imagePayloadBase64Bytes"] = output.quotes.reduce(0) { $0 + $1.imageBase64.utf8.count }
                results["pages"] = pages
                results["sourceRegions"] = output.quotes.map {
                    ["page": Double($0.page), "x": $0.x, "y": $0.y, "width": $0.width, "height": $0.height]
                }
            }
            try await Task.sleep(for: .milliseconds(115))
            let frozen = paperWindow(page).minY - releaseOrigin
            let visibleAfter = visibleControls(preview)
            try check(abs(frozen) < 0.01, "Autoscroll did not stop at mouse release")
            try check(captures.count == initialCount + (capture ? 1 : 0), "The annotation fired an unexpected number of callbacks")
            results["afterReleaseDelta"] = frozen
            results["visibleControls"] = [visibleBefore, visibleAfter]
            results["visibleControlsAfter"] = visibleAfter
            results["netLiveMallocBytes"] = mallocBytes() - beforeBytes
            preview.cancelAnnotation()
            return results
        }

        var results = ["bottom28": try await drag(inset: 28, fromBottom: true, capture: true),
                       "bottom20": try await drag(inset: 20, fromBottom: true, capture: true)]
        if phase && !formal {
            results["phase"] = try await phaseTrials()
        }
        if !formal {
            results["top28"] = try await drag(inset: 28, fromBottom: false, capture: true)
            for inset: CGFloat in [26, 31, 32, 36] {
                results["bottom\(Int(inset))"] = try await drag(inset: inset, fromBottom: true)
            }
            preview.applyAppearance(dark: false, invert: false, autoCrop: true, compress: true)
            try await wait("compressed shared fixture") {
                let bounds = viewer.document?.page(at: 19)?.bounds(for: viewer.displayBox)
                return bounds.map { abs($0.height - 74) < 0.1 } ?? false
            }
            results["compressedBottom28"] = try await drag(inset: 28, fromBottom: true, capture: true, compressed: true)
            if phase && !legacyPhase {
                preview.applyAppearance(dark: false, invert: false, autoCrop: false)
                try await wait("return to full shared fixture") {
                    guard let page = viewer.document?.page(at: 19) else { return false }
                    return abs(page.bounds(for: viewer.displayBox).height - 300) < 0.1
                }
                results["phaseLifecycle"] = try await phaseLifecycle()
            }
        }
        try check(!window.isVisible && front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "The hidden probe changed foreground windows")
        return results
    }

    private static func visibleControls(_ view: NSView) -> Int {
        if view.isHiddenOrHasHiddenAncestor || view.visibleRect.isEmpty { return 0 }
        return (view is NSControl ? 1 : 0) + view.subviews.reduce(0) { $0 + visibleControls($1) }
    }

    private static func time() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(_ from: UInt64) -> Double { Double(time() - from) / 1_000_000 }

    private static func mallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func wait(_ reason: String, until condition: () -> Bool) async throws {
        let start = time()
        while !condition() {
            try check(elapsed(start) < 4_000, "Timed out waiting for \(reason)")
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
