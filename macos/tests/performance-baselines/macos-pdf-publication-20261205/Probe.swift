import AppKit
import PDFKit

@main @MainActor
private struct PDFReloadMeasurement {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: -2000, y: 65, width: 900, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let preview = PDFPreview(frame: window.contentView!.bounds)
        window.contentView = preview
        preview.applyAppearance(dark: true, invert: true, autoCrop: false)
        window.orderFrontRegardless()
        let pdf = URL(fileURLWithPath: CommandLine.arguments[1])
        let kit = preview.subviews.compactMap { $0 as? PDFView }.first!
        preview.display(pdf)
        precondition(preview.pageCount == 3)
        let before = kit.document!
        let bytes = heap()
        let start = ContinuousClock.now
        var replacements = 0
        var previous = before
        for _ in 0..<40 {
            preview.display(pdf)
            precondition(preview.pageCount == 3)
            let shown = kit.document!
            if previous !== shown { replacements += 1 }
            previous = shown
            preview.layoutSubtreeIfNeeded()
        }
        let sync = millis(from: start)
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            preview.layoutSubtreeIfNeeded()
        }
        let settled = millis(from: start)
        let nativeHeap = heap() - bytes
        func views(_ p: NSView) -> [NSView] { [p] + p.subviews.flatMap { views($0) } }
        let visible = views(preview).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let report: [String: Any] = [
            "documentReplacements": replacements, "synchronousMilliseconds": sync, "settledMilliseconds": settled,
            "netHeapBytes": nativeHeap, "controls": visible.filter { $0 is NSControl }.count, "visibleViews": visible.count,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
        window.close()
    }

    private static func millis(from start: ContinuousClock.Instant) -> Double {
        let duration = (ContinuousClock.now - start).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
