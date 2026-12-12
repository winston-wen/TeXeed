import AppKit
import Darwin

@main @MainActor
private struct OverflowProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--allow-old-overflow")
        let size = NSSize(width: 1367, height: 710)
        let window = TeXeedWindow(contentRect: CGRect(origin: CGPoint(x: -4900, y: 40), size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: CGRect(origin: .zero, size: size))
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        workspace.restoreSidebar(visible: true, width: 296)
        let names = ["A-principal-review-notes", "B-research-companion-preview", "C-appendix-separate-entry"]
        let paths = names.map { "/synthetic/\($0).tex" }
        let source = paths.map { WorkspaceView.TabDefinition(path: $0, title: URL(fileURLWithPath: $0).lastPathComponent) }
        let preview = paths.map { WorkspaceView.TabDefinition(path: $0, title: "预览 · " + URL(fileURLWithPath: $0).lastPathComponent,
                                                              selected: $0 == paths[2]) }

        let initialBytes = inUseBytes()
        let initial = DispatchTime.now().uptimeNanoseconds
        workspace.setTabs(source, selection: { _ in }, close: { _ in }, show: { _ in })
        workspace.setPreviewTabs(preview, selection: { _ in }, close: { _ in })
        workspace.updateBaseVisibility()
        workspace.layoutSubtreeIfNeeded()
        if let grip = walk(workspace).first(where: { $0.accessibilityIdentifier() == "TeXeed.PreviewDivider" }) {
            let split = try need(grip.superview, "Preview divider has no pane host")
            let start = grip.convert(NSPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
            let target = split.convert(NSPoint(x: split.bounds.maxX - 331, y: split.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                    "Cannot dispatch preview divider event")
            }
            grip.mouseDown(with: try mouse(.leftMouseDown, at: start))
            grip.mouseDragged(with: try mouse(.leftMouseDragged, at: target))
            grip.mouseUp(with: try mouse(.leftMouseUp, at: target))
        } else {
            let split = try need(walk(workspace).compactMap { $0 as? NSSplitView }.first { $0.subviews.count > 1 },
                                 "Missing base workspace split")
            split.setPosition(split.bounds.width - 330 - split.dividerThickness, ofDividerAt: 0)
        }
        try await settle(workspace)
        let docks = workspace.additionalDocks
        let right = try need(strip(for: paths[0], in: workspace), "Missing preview tab strip")
        let width = right.contentSize.width
        let limit = (right.documentView?.bounds.width ?? 0) - width
        try check(abs(width - 330) < 2 && limit > 160, "Fixture did not overflow the 330-point source pane: \(width), max \(limit)")
        let warm = [
            "settledMs": elapsed(initial), "netMallocBytes": inUseBytes() - initialBytes,
            "revealedOffset": right.contentView.bounds.minX,
            "visibleControls": visibleControls(in: right), "arrowCount": visibleArrows(in: right).count
        ] as [String: Any]

        func setOffset(_ offset: CGFloat, in strip: NSScrollView) {
            strip.contentView.scroll(to: CGPoint(x: offset, y: 0))
            strip.reflectScrolledClipView(strip.contentView)
        }

        func drag(_ key: String, in strip: NSScrollView, nearRightEdge: Bool,
                  immediate: Bool = true) async throws -> [String: Any] {
            let from = strip.contentView.bounds.minX
            let local = CGPoint(x: nearRightEdge ? strip.bounds.maxX - 14 : strip.bounds.minX + 14, y: strip.bounds.midY)
            let location = strip.convert(local, to: nil)
            let button = try need(walk(strip).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key },
                                  "Missing source label \(key)")
            let info = DockDrag(source: button, point: location)
            let bytes = inUseBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            let target = docks.destination(for: key, at: location)?.destination
            let dockedPaths = Set(docks.paths)
            let originalDockActive = docks.layoutState?.group(containing: key)?.active
            guard docks.draggingEntered(info) == .move else { throw Failure(errorDescription: "Drag rejected preview strip") }
            let dispatchMS = elapsed(start)
            let arrival = strip.contentView.bounds.minX
            var samples: [[String: Double]] = []
            for pause in [80, 80, 160] {
                try await Task.sleep(for: .milliseconds(pause))
                samples.append(["ms": elapsed(start), "x": strip.contentView.bounds.minX])
            }
            let active = workspace.activeBaseTab(in: .right)
            let dock = docks.layoutState?.group(containing: key)
            let order = dock?.tabs ?? workspace.baseTabLayout.right.tabs
            let after = strip.contentView.bounds.minX
            let bytesAfter = inUseBytes()
            let nextTarget = docks.destination(for: key, at: location)?.destination
            docks.draggingEnded(info)
            try await Task.sleep(for: .milliseconds(110))
            try check(strip.contentView.bounds.minX == after, "Edge scrolling persisted after cancellation")
            let placementUnchanged: Bool
            if case let (.base(first, _, false), .base(second, _, false)) = (target, nextTarget) {
                placementUnchanged = first == second
            } else if case let (.dock(first, _), .dock(second, _)) = (target, nextTarget) {
                placementUnchanged = first == second
            } else {
                placementUnchanged = target == nextTarget
            }
            try check(active == paths[2] && dock?.active == originalDockActive &&
                      placementUnchanged && dockedPaths == Set(docks.paths),
                      "Edge hover changed the active PDF or global placement")
            if baseline {
                try check(after == from, "Baseline unexpectedly scrolls during a stationary hover")
            } else {
                let distance = (nearRightEdge ? 1.0 : -1.0) * (after - from)
                let fractionalSteps = distance / 24
                try check(distance >= 72 && abs(fractionalSteps.rounded() - fractionalSteps) < 0.01,
                          "Stationary drag did not scroll in 24-point steps: \(samples)")
                try check(abs(arrival - from - (immediate ? (nearRightEdge ? 24 : -24) : 0)) < 0.01,
                          "Unexpected initial step from \(from) to \(arrival)")
            }
            return ["start": from, "arrival": arrival, "samples": samples, "final": after, "dispatchMs": dispatchMS,
                    "netMallocBytes": bytesAfter - bytes, "visibleControls": visibleControls(in: strip),
                    "arrowCount": visibleArrows(in: strip).count, "order": order.map { URL(fileURLWithPath: $0).lastPathComponent },
                    "destination": String(describing: target)]
        }

        setOffset(0, in: right)
        let rightDrag = try await drag(paths[0], in: right, nearRightEdge: true)
        try check(workspace.baseTabLayout.right.tabs == paths,
                  "Edge scrolling committed a canceled drag")
        setOffset(min(limit, 272), in: right)
        let leftDrag = try await drag(paths[0], in: right, nearRightEdge: false)
        try check(workspace.baseTabLayout.right.tabs == paths, "The reverse scroll did not return the original tab order")
        setOffset(0, in: right)
        let forward = visibleArrows(in: right).first { $0.accessibilityIdentifier() == "TeXeed.TabScroll.Right" }
        let mousePoint = forward.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: right.superview) }
        if let forward, let mousePoint {
            try check(right.hitTest(mousePoint) === forward, "The right overflow button is obscured by the clip view")
        }
        let arrowBegan = DispatchTime.now().uptimeNanoseconds
        forward?.performClick(nil)
        try await settle(workspace)
        let arrowOffset = right.contentView.bounds.minX
        let arrowMs = elapsed(arrowBegan)
        let back = visibleArrows(in: right).first { $0.accessibilityIdentifier() == "TeXeed.TabScroll.Left" }
        back?.performClick(nil)
        try await settle(workspace)
        let backOffset = right.contentView.bounds.minX
        let wheel = try need(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: -1, wheel2: 0, wheel3: 0).flatMap { NSEvent(cgEvent: $0) },
                             "Missing AppKit wheel event")
        let wheelBegan = DispatchTime.now().uptimeNanoseconds
        right.scrollWheel(with: wheel)
        try await settle(workspace)
        let wheelOffset = right.contentView.bounds.minX
        let wheelMs = elapsed(wheelBegan)
        let reverseWheel = try need(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                            wheel1: 1, wheel2: 0, wheel3: 0).flatMap { NSEvent(cgEvent: $0) },
                                    "Missing reverse AppKit wheel event")
        right.scrollWheel(with: reverseWheel)
        try await settle(workspace)
        try check(right.contentView.bounds.minX < 1, "Reversing the wheel did not restore the left edge")
        workspace.activateBaseTab(paths[0])
        try await settle(workspace)
        workspace.activateBaseTab(paths[2])
        try await settle(workspace)
        if !baseline {
            let active = try need(walk(right).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == paths[2] },
                                  "Missing activated tab after its real selection changed")
            let rect = active.convert(active.bounds, to: right.contentView)
            try check(right.contentView.bounds.intersection(rect).width > 40,
                      "An activated offscreen tab was not revealed")
        }

        let dockPaths = paths.map { "/synthetic/docked-" + URL(fileURLWithPath: $0).lastPathComponent }
        let group = AdditionalPDFDocks.Group(id: "overflow-probe", tabs: dockPaths, active: dockPaths[2])
        let above = AdditionalPDFDocks.Group(id: "above-probe", tabs: ["/synthetic/above.tex"], active: "/synthetic/above.tex")
        let column = AdditionalPDFDocks.Layout.split(axis: .rows, ratio: 0.5, first: .group(above), second: .group(group))
        docks.restoreLayout(.split(axis: .columns, ratio: 0.25, first: column, second: .workspace))
        try await settle(workspace)
        let extra = try need(strip(for: dockPaths[0], in: workspace), "Missing overflow in the added preview group")
        setOffset(0, in: extra)
        let extraDrag = try await drag(dockPaths[0], in: extra, nearRightEdge: true, immediate: true)
        if baseline {
            try check(forward == nil && back == nil, "Baseline unexpectedly has tab-strip navigation buttons")
        } else {
            try check(abs(arrowOffset - width * 0.65) < 2 && backOffset < 1 && abs(wheelOffset - 120) < 1,
                      "Overflow buttons or vertical wheel did not scroll the expected distance: \(arrowOffset), \(backOffset), \(wheelOffset)")
        }
        return ["opened": warm, "viewport": width, "horizontalLimit": limit, "right": rightDrag, "left": leftDrag,
                "additionalGroup": extraDrag, "arrow": arrowOffset, "arrowBack": backOffset, "arrowMs": arrowMs,
                "wheel": wheelOffset, "wheelMs": wheelMs]
    }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func inUseBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func settle(_ workspace: WorkspaceView) async throws {
        workspace.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(45))
        workspace.layoutSubtreeIfNeeded()
    }

    private static func strip(for key: String, in root: NSView) -> NSScrollView? {
        guard let tab = walk(root).compactMap({ $0 as? PDFDockTab }).first(where: { $0.tabKey == key }) else { return nil }
        return tab.enclosingScrollView
    }

    private static func visibleArrows(in strip: NSScrollView) -> [NSButton] {
        strip.subviews.compactMap { $0 as? NSButton }.filter {
            !$0.isHidden && $0.accessibilityIdentifier().hasPrefix("TeXeed.TabScroll.")
        }
    }

    private static func visibleControls(in strip: NSScrollView) -> Int {
        walk(strip).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(errorDescription: message) }
    }
}
