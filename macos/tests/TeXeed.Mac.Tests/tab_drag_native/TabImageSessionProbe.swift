import AppKit

@MainActor private final class TransparentTabWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor enum TabImageSessionProbe {
    private static var handoff: NSDraggingSession?
    private static var launchBounds: NSRect?
    private static var launchPoint: NSPoint?
    private static var launchComponents: Int?
    private static var launchBitmaps: Int?

    // Instrument only the handoff. This is still an actual AppKit dragging session.
    static func begin(_ tab: PDFDockTab, item: NSDraggingItem, event: NSEvent) {
        launchBounds = item.draggingFrame
        launchPoint = event.locationInWindow
        let components = item.imageComponents ?? []
        launchComponents = components.count
        launchBitmaps = components.compactMap { $0.contents as? NSImage }
            .flatMap(\.representations).filter { $0 is NSBitmapImageRep }.count
        handoff = tab.beginDraggingSession(with: [item], event: event, source: tab)
    }

    static func main() {
        let app = NSApplication.shared
        precondition(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do { try await run(in: app, foreground: front); exit(0) }
            catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(in app: NSApplication, foreground: pid_t?) async throws {
        let expectedBitmap = CommandLine.arguments.contains("--expect-tab-bitmap")
        let frame = NSRect(x: -4200, y: 50, width: 530, height: 375)
        let window = TransparentTabWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let body = NSView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = body
        let tab = PDFDockTab(path: "/scratch/ResearchNote/main.tex", title: "预览 · main.tex")
        tab.setTitleColor(.labelColor)
        tab.frame = NSRect(x: 28, y: 290, width: 132, height: 31)
        body.addSubview(tab)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        precondition(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.displayIfNeeded()
        let start = tab.convert(NSPoint(x: 37, y: 15), to: nil)
        let moved = start.applying(CGAffineTransform(translationX: 18, y: -12))
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let before = heap()
        let time = DispatchTime.now().uptimeNanoseconds
        app.postEvent(mouse(.leftMouseUp, moved), atStart: true)
        app.postEvent(mouse(.leftMouseDragged, moved), atStart: true)
        tab.mouseDown(with: mouse(.leftMouseDown, start))
        let sync = elapsed(time)
        guard let session = handoff else { throw NSError(domain: "The real dragging session did not begin", code: 2) }
        session.animatesToStartingPositionsOnCancelOrFail = false
        let nativePoint = session.draggingLocation
        let targetPoint = window.convertPoint(toScreen: moved)
        let payload = session.draggingPasteboard.string(forType: AdditionalPDFDocks.dragType)
        var nativeImages: [String] = []
        session.enumerateDraggingItems(options: [], for: tab, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            nativeImages += (item.imageComponents ?? []).compactMap {
                $0.contents.map { String(describing: type(of: $0)) }
            }
        }
        precondition(payload == tab.tabKey && launchBounds == tab.bounds && launchPoint == moved &&
                     abs(nativePoint.x - targetPoint.x) < 1.1 && abs(nativePoint.y - targetPoint.y) < 1.1,
                     "Native WindowServer handoff changed frame, payload or starting coordinates")
        precondition(expectedBitmap ? launchBitmaps == 1 && nativeImages == ["NSImage"]
                                     : launchComponents == 0 && nativeImages.isEmpty)
        try await Task.sleep(for: .milliseconds(45))
        body.layoutSubtreeIfNeeded()
        let settled = elapsed(time)
        let heapChange = heap() - before
        let unchanged = NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground
        precondition(!app.isActive && unchanged && window.alphaValue == 0)
        let evidence: [String: Any] = [
            "syncMs": sync, "settledMs": settled, "netLiveMallocBytes": heapChange,
            "visibleControls": body.subviews.filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
            "sourceComponents": launchComponents ?? -1, "nativeImageContents": nativeImages,
            "sourceBitmaps": launchBitmaps ?? -1, "payload": payload ?? "", "foregroundUnchanged": unchanged,
            "frame": [tab.bounds.minX, tab.bounds.minY, tab.bounds.width, tab.bounds.height],
            "pointerDisplacement": [nativePoint.x - start.x - window.frame.minX, nativePoint.y - start.y - window.frame.minY]
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]), as: UTF8.self))
        window.orderOut(nil)
    }

    private static func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    private static func heap() -> Int {
        var sample = malloc_statistics_t()
        malloc_zone_statistics(nil, &sample)
        return Int(sample.size_in_use)
    }
}
