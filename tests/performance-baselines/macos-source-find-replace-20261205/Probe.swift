import AppKit
import Darwin

@MainActor private final class MeasureWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@main @MainActor private enum SearchMeasure {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
        }
        app.run()
    }
    static func run() async throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let variant = CommandLine.arguments[2]
        let current = try String(contentsOf: file, encoding: .utf8)
        let size = CGSize(width: 800, height: 600)
        let window = MeasureWindow(contentRect: NSRect(origin: CGPoint(x: -2500, y: 55), size: size),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = SourceEditor(frame: CGRect(origin: .zero, size: size))
        window.contentView = pane
        window.orderBack(nil)
        window.setContentSize(size)
        pane.openDocument(path: file.path, text: current)
        pane.layoutSubtreeIfNeeded()
        guard let source = views(pane).compactMap({ $0 as? NSTextView }).first else {
            throw NSError(domain: "No source", code: 1)
        }
        window.makeFirstResponder(source)
        source.setSelectedRange(NSRange(location: 57, length: 3))
        try await Task.sleep(for: .milliseconds(45))
        func visibleControls() -> Int {
            views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        func heap() -> Int {
            var s = malloc_statistics_t()
            malloc_zone_statistics(nil, &s)
            return Int(s.size_in_use)
        }
        func elapsed(_ epoch: UInt64) -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - epoch) / 1_000_000
        }

        let startControls = visibleControls(), startHeap = heap()
        let begun = DispatchTime.now().uptimeNanoseconds
        pane.find(replacing: true)
        pane.layoutSubtreeIfNeeded()
        let elapsedSync = elapsed(begun)
        try await Task.sleep(for: .milliseconds(175))
        pane.layoutSubtreeIfNeeded()
        let elapsedSettled = elapsed(begun)
        let settledHeap = heap() - startHeap
        let externalBar = source.enclosingScrollView?.isFindBarVisible == true
        let integrated = views(pane).first { $0.accessibilityIdentifier() == "TeXeed.SourceSearchPanel" }
        guard variant == "before" ? externalBar : integrated != nil else { throw NSError(domain: "Missing native search UI", code: 2) }
        let marks = [57, 61, 66, 73, 77].filter {
            source.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil
        }.count
        if variant != "before" && marks != 5 { throw NSError(domain: "Incomplete literal results", code: marks) }
        let box = (integrated ?? source.enclosingScrollView?.findBarView)?.frame
        let result: [String: Any] = [
            "controlsBefore": startControls, "controlsAfter": visibleControls(), "syncMs": elapsedSync,
            "settledMs": elapsedSettled, "heapBytes": settledHeap, "projectWidth": pane.bounds.width,
            "searchPanelSize": [box?.width ?? 0, box?.height ?? 0], "highlightedFixtureMatches": marks
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
}
