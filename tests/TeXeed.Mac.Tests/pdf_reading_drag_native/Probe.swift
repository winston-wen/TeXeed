import AppKit
import Darwin
import PDFKit

@MainActor private final class DragProbeWindow: TeXeedWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let report = try await run()
                let data = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--baseline")
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        if !FileManager.default.fileExists(atPath: url.path) { try createFixture(at: url) }
        let window = DragProbeWindow(contentRect: NSRect(x: -2150, y: -900, width: 560, height: 600),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let preview = PDFPreview(frame: .zero)
        window.contentView = preview
        window.orderBack(nil)
        preview.display(url)
        preview.layoutSubtreeIfNeeded()
        let pdf = try require(descendants(preview).compactMap { $0 as? PDFView }.first, "No PDFKit view")
        let sheet = try require(pdf.document?.page(at: 0), "No PDF page")
        let clip = try require(pdf.documentView?.enclosingScrollView?.contentView, "No PDF viewport")
        let scroll = try require(clip.enclosingScrollView, "No PDF scroll view")
        var caretUpdates = 0
        var viewUpdates: [Int] = []
        var pendingActivations = 0
        var annotations = 0
        preview.onAnnotateSelection = { _, _ in annotations += 1 }
        preview.onActivate = { if $0 != nil { pendingActivations += 1 } }
        preview.allowsBidirectionalFollow = { true }
        preview.onFollowCaret = { _ in caretUpdates += 1 }
        preview.onFollowViewport = { point in viewUpdates.append(point.page) }

        func marker() -> NSPoint { pdf.convert(pdf.convert(NSPoint(x: 300, y: 460), from: sheet), to: nil) }

        func dispatch(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0), "No event for \(type)")
            NSApp.sendEvent(event)
        }

        let memoryBefore = heap()
        let start = ProcessInfo.processInfo.systemUptime
        var dispatchMilliseconds = 0.0
        var samples: [[String: Any]] = []
        for fitWidth in [false, true] {
            preview.restoreReadingState(.init(page: 1, zoom: 1.8, fitWidth: fitWidth, x: 300, y: 460))
            preview.layoutSubtreeIfNeeded()
            for (rightFirst, rightReleasedFirst) in [(false, false), (true, true), (false, true), (true, false)] {
                let reset = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: 0), size: clip.bounds.size)).origin
                clip.scroll(to: reset)
                scroll.reflectScrolledClipView(clip)
                let point = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
                let moved = NSPoint(x: point.x - 64, y: point.y + 40)
                let reversed = NSPoint(x: moved.x + 26, y: moved.y - 18)
                let firstRelease = rightReleasedFirst ? NSEvent.EventType.rightMouseUp : .leftMouseUp
                let finalRelease = rightReleasedFirst ? NSEvent.EventType.leftMouseUp : .rightMouseUp
                let origin = clip.bounds.origin
                let magnification = clip.convert(NSSize(width: 1, height: 1), to: nil)
                func offsetInWindow() -> NSPoint {
                    let offset = clip.bounds.origin - origin
                    return NSPoint(x: offset.x * abs(magnification.width), y: offset.y * abs(magnification.height))
                }
                let ink = marker()
                let initialUpdates = viewUpdates.count
                let initialActivations = pendingActivations
                let dispatchStart = ProcessInfo.processInfo.systemUptime
                try dispatch(rightFirst ? .rightMouseDown : .leftMouseDown, point)
                try dispatch(rightFirst ? .leftMouseDown : .rightMouseDown, point)
                let grab = NSCursor.current === AIReadingPointer.grabbing.cursor
                try dispatch(.leftMouseDragged, moved)
                let forward = offsetInWindow()
                try dispatch(.rightMouseDragged, reversed)
                let back = offsetInWindow()
                let content = marker() - ink
                try dispatch(firstRelease, reversed)
                let grabbingAfterRelease = NSCursor.current === AIReadingPointer.grabbing.cursor
                let continued = NSPoint(x: reversed.x - 20, y: reversed.y + 13)
                try dispatch(rightReleasedFirst ? .leftMouseDragged : .rightMouseDragged, continued)
                try dispatch(finalRelease, continued)
                dispatchMilliseconds += (ProcessInfo.processInfo.systemUptime - dispatchStart) * 1000
                let end = offsetInWindow()
                if !baseline {
                    let x: CGFloat = fitWidth ? 0 : 1
                    try check(near(forward, NSPoint(x: 64*x, y: 40)) && near(back, NSPoint(x: 38*x, y: 22)),
                              "Pan fitWidth=\(fitWidth) rightFirst=\(rightFirst) forward=\(forward) back=\(back)")
                    try check(near(content, NSPoint(x: -back.x, y: back.y)), "Visible PDF marker did not follow the viewport: \(content)")
                    try check(grab && !grabbingAfterRelease && near(end, back), "Release lost capture or cursor state")
                    try check(viewUpdates.count == initialUpdates + 2 && caretUpdates == 0 && annotations == 0,
                              "Pan must move the source viewport only: \(viewUpdates), caret \(caretUpdates), annotations \(annotations)")
                }
                samples.append(["fitWidth": fitWidth, "rightFirst": rightFirst, "rightReleasedFirst": rightReleasedFirst, "grabbing": grab,
                    "grabbingAfterFirstRelease": grabbingAfterRelease, "forward": coordinates(forward),
                    "reversed": coordinates(back), "marker": coordinates(content), "settled": coordinates(end),
                    "visiblePages": pdf.visiblePages.compactMap { pdf.document?.index(for: $0) }.map { $0 + 1 },
                    "viewportFollowPages": Array(viewUpdates.dropFirst(initialUpdates)),
                    "secondaryActivationRequests": pendingActivations - initialActivations])
            }
        }
        try await Task.sleep(for: .milliseconds(120))
        return ["dispatchMilliseconds": dispatchMilliseconds,
                "settledMilliseconds": (ProcessInfo.processInfo.systemUptime - start) * 1000,
                "netLiveHeapBytes": heap() - memoryBefore,
                "visibleControls": descendants(preview).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                "samples": samples]
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private static func createFixture(at url: URL) throws {
        var paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try require(CGContext(url as CFURL, mediaBox: &paper, nil), "Could not create vector PDF fixture")
        for page in 1...3 {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(red: 0.1, green: 0.22 + 0.16 * CGFloat(page), blue: 0.4, alpha: 1)
            for y in stride(from: 60, to: 750, by: 25) {
                pdf.fill(CGRect(x: 55, y: y, width: 355 + 11 * page, height: 5))
            }
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
    private static func coordinates(_ p: NSPoint) -> [CGFloat] { [p.x, p.y] }
    private static func near(_ p: NSPoint, _ q: NSPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) < 1 }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func require<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(errorDescription: description) }
        return value
    }
    private static func check(_ passed: Bool, _ description: String) throws {
        if !passed { throw Failure(errorDescription: description) }
    }
}

private func - (first: NSPoint, second: NSPoint) -> NSPoint { NSPoint(x: first.x-second.x, y: first.y-second.y) }
