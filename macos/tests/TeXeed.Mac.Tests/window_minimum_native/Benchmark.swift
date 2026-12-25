import AppKit
import Darwin
import QuartzCore

@main @MainActor private enum WelcomeResizeBenchmark {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in measure() }
        app.run()
    }

    private static func measure() -> Never {
        let window = NSWindow(contentRect: NSRect(x: -4500, y: 100, width: 750, height: 430),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        let welcome = WelcomeView(frame: .zero)
        welcome.onRemoveRecents = { _ in }
        welcome.update(recents: (1...10).map { "/minimum-test/ResearchNote \($0)/main.tex" }, dark: true)
        window.contentView = welcome
        window.orderBack(nil)
        welcome.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065))

        let transitions = [
            ("compact700", NSSize(width: 700, height: 675)),
            ("width280", NSSize(width: 280, height: 480)),
            ("min280x320", NSSize(width: 280, height: 320)),
            ("restore700", NSSize(width: 700, height: 675)),
        ]
        var metrics: [String: [String: Any]] = [:]
        for (name, size) in transitions {
            let initialHeap = heap()
            let begin = DispatchTime.now().uptimeNanoseconds
            window.setFrame(NSRect(origin: NSPoint(x: -4500, y: 100), size: size), display: false)
            welcome.layoutSubtreeIfNeeded()
            let layout = elapsed(since: begin)
            window.displayIfNeeded()
            CATransaction.flush()
            let display = elapsed(since: begin)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065))
            let settled = elapsed(since: begin)
            let netHeap = heap() - initialHeap
            let controls = descendants(welcome).compactMap { $0 as? NSControl }
            let shown = controls.filter { !visibleRect($0, in: welcome).isEmpty }.count
            let complete = controls.filter {
                let visible = visibleRect($0, in: welcome)
                return !visible.isEmpty && visible.size == $0.bounds.size
            }.count
            metrics[name] = ["layoutMS": layout, "displayMS": display, "settledMS": settled,
                             "netHeap": netHeap, "visibleControls": shown, "unclippedControls": complete]
        }
        window.orderOut(nil)
        do {
            let json = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys, .prettyPrinted])
            print(String(decoding: json, as: UTF8.self))
            exit(0)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func elapsed(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private static func visibleRect(_ view: NSView, in root: NSView) -> NSRect {
        guard !view.isHiddenOrHasHiddenAncestor else { return .zero }
        var rect = root.bounds.intersection(view.convert(view.bounds, to: root))
        var parent = view.superview
        while let ancestor = parent, ancestor !== root {
            rect = rect.intersection(ancestor.convert(ancestor.bounds, to: root))
            parent = ancestor.superview
        }
        return rect
    }
}
