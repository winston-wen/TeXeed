import AppKit
import Darwin

@main @MainActor
private struct TabSwipeProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: .sortedKeys)
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let previous = CommandLine.arguments.contains("--previous")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let size = CGSize(width: 1040, height: 720)
        let window = TeXeedWindow(contentRect: CGRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let workspace = WorkspaceView(frame: CGRect(origin: .zero, size: size))
        window.contentView = workspace
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: (NSScreen.screens.map { $0.frame.minX }.min() ?? 0) - 5000, y: 40))
        defer { window.orderOut(nil) }
        let names = ["A-very-long-study-note-supplement", "B-very-long-independent-formula-source",
                     "C-very-long-separate-research-bibliography", "D-very-long-additional-appendix"]
        let left = names.map { "/synthetic/\($0).tex" }
        let right = names.map { "/synthetic/preview-\($0).tex" }
        let independent = names.map { "/synthetic/dock-\($0).tex" }
        let single = "/synthetic/single.tex"
        let sourceKeys = left.map(WorkspaceView.sourceTabKey)
        let definition: (String) -> WorkspaceView.TabDefinition = {
            .init(path: $0, title: URL(fileURLWithPath: $0).lastPathComponent)
        }
        var selectedSources: [String] = []
        var selectedPreviews: [String] = []
        var selectedIndependent: [String] = []
        workspace.setTabs(left.map(definition), selection: { path in
            selectedSources.append(path)
            workspace.activateBaseTab(WorkspaceView.sourceTabKey(path))
        }, close: { _ in }, show: { _ in })
        workspace.setPreviewTabs(right.map(definition), selection: { selectedPreviews.append($0) }, close: { _ in })
        workspace.updateBaseVisibility()
        let docks = workspace.additionalDocks
        docks.onSelect = { path in
            selectedIndependent.append(path)
            docks.select(path)
        }
        let dock = AdditionalPDFDocks.Group(id: "dock", tabs: independent, active: independent[1])
        let only = AdditionalPDFDocks.Group(id: "single", tabs: [single], active: single)
        docks.restoreLayout(.split(axis: .rows, ratio: 0.62, first: .workspace,
                                  second: .split(axis: .columns, ratio: 0.36, first: .group(dock), second: .group(only))))
        workspace.activateBaseTab(sourceKeys[1])
        workspace.activateBaseTab(right[1])
        await settle(workspace)

        func strip(_ key: String) throws -> WorkspaceTabStrip {
            try require(tab(key, in: workspace).enclosingScrollView as? WorkspaceTabStrip, "Missing strip for \(key)")
        }
        let leftStrip = try strip(sourceKeys[1])
        let rightStrip = try strip(right[1])
        let dockStrip = try strip(independent[1])
        let singleStrip = try strip(single)
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[1] && workspace.activeBaseTab(in: .right) == right[1],
                  "Incorrect initial selection")
        try check(Set([leftStrip, rightStrip, dockStrip, singleStrip].map(ObjectIdentifier.init)).count == 4,
                  "Expected four distinct tab strips")

        // Consume a native phase sequence through a tab's responder chain. Synthetic CGEvents
        // are in non-inverted device coordinates: a positive horizontal delta moves left.
        func swipe(_ path: String, _ strip: WorkspaceTabStrip, direction: Int32) throws {
            let target = try tab(path, in: strip)
            for (phase, dx, dy) in [(128, 0, 0), (1, 2, 0), (2, 17, 2), (2, 25, 1),
                                    (2, 80, 1), (4, 0, 0)] {
                // Selection makes a new chip. Subsequent events are delivered to the live strip.
                let responder: NSView = target.window != nil ? target : strip
                try responder.scrollWheel(with: event(phase, x: Int32(dx) * direction, y: Int32(dy)))
            }
            for momentum in [1, 2, 3] {
                try strip.scrollWheel(with: event(0, momentum: momentum, x: 68 * direction))
            }
        }

        func measure(_ task: () throws -> Void) async rethrows -> [String: Any] {
            let controlsBefore = controls(workspace)
            let before = heap()
            let now = DispatchTime.now().uptimeNanoseconds
            try task()
            let handling = elapsed(now)
            await settle(workspace)
            return ["dispatchMs": handling, "settledMs": elapsed(now), "heapDelta": heap() - before,
                    "controlsBefore": controlsBefore, "controlsAfter": controls(workspace)]
        }
        let history = try await measure {
            let button = try tab(sourceKeys[2], in: leftStrip)
            let action = try require(button.action, "Missing tab action")
            try check(NSApp.sendAction(action, to: button.target, from: button), "Click command did not dispatch")
        }
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[2], "Click selection failed")
        workspace.activateBaseTab(sourceKeys[1])
        selectedSources.removeAll()
        await settle(workspace)

        let first = try await measure { try swipe(sourceKeys[1], leftStrip, direction: 1) }
        try check(workspace.activeBaseTab(in: .right) == right[1], "Left swipe changed active right tab")
        if previous {
            try check(workspace.activeBaseTab(in: .left) == sourceKeys[1] && selectedSources.isEmpty,
                      "Baseline unexpectedly switched via a gesture")
        } else {
            try check(workspace.activeBaseTab(in: .left) == sourceKeys[2] && selectedSources == [left[2]],
                      "Expected exactly one switch, including after momentum (left=\(String(describing: workspace.activeBaseTab(in: .left))), callbacks=\(selectedSources))")
            let active = try tab(sourceKeys[2], in: leftStrip)
            try check(active.visibleRect.width >= 15, "Switched tab stayed offscreen")
            try swipe(sourceKeys[2], leftStrip, direction: -1)
            try check(workspace.activeBaseTab(in: .left) == sourceKeys[1], "Reverse swipe did not go back")
            try swipe(right[1], rightStrip, direction: -1)
            try swipe(right[0], rightStrip, direction: -1)
            try check(workspace.activeBaseTab(in: .right) == right[0] && selectedPreviews == [right[0]],
                      "Right strip did not switch or wrapped around the first tab")
            try swipe(independent[1], dockStrip, direction: 1)
            try swipe(single, singleStrip, direction: 1)
            try check(docks.layoutState?.group(id: "dock")?.active == independent[2] &&
                      docks.layoutState?.group(id: "single")?.active == single && selectedIndependent == [independent[2]],
                      "Independent preview or single-tab selection was wrong")
        }
        workspace.activateBaseTab(sourceKeys[1])
        workspace.activateBaseTab(right[1])
        docks.select(independent[1])
        await settle(workspace)

        func reset(_ strip: WorkspaceTabStrip) {
            strip.contentView.scroll(to: .zero)
            strip.reflectScrolledClipView(strip.contentView)
        }
        reset(rightStrip)
        let beforeVertical = rightStrip.contentView.bounds.minX
        let activeRight = workspace.activeBaseTab(in: .right)
        let vertical = try await measure {
            for (phase, dx, dy) in [(1, 0, -4), (2, 1, -15), (2, 7, -30), (4, 0, 0)] {
                try rightStrip.scrollWheel(with: event(phase, x: Int32(dx), y: Int32(dy)))
            }
        }
        let scrolled = rightStrip.contentView.bounds.minX - beforeVertical
        try check(scrolled == 49 && workspace.activeBaseTab(in: .right) == activeRight,
                  "Vertical gesture changed selection or scrolled \(scrolled) instead of 49 points")
        if !previous {
            try rightStrip.scrollWheel(with: event(1, x: 5))
            try rightStrip.scrollWheel(with: event(8))
            try rightStrip.scrollWheel(with: event(0, momentum: 2, x: 99))
            try check(workspace.activeBaseTab(in: .right) == activeRight && rightStrip.contentView.bounds.minX == scrolled,
                      "Cancelled input or its momentum changed the tab strip")
        }
        var location: WorkspaceTabLocation = .base(.left)
        workspace.activateBaseTab(sourceKeys[1])
        workspace.activateBaseTab(right[1])
        docks.select(independent[1])
        selectedSources.removeAll()
        selectedPreviews.removeAll()
        selectedIndependent.removeAll()
        await settle(workspace)
        #if TEXEED_TAB_NAVIGATION
        window.onSwitchWorkspaceTab = { direction, wrapping in
            workspace.switchTab(in: location, direction: direction, wrapping: wrapping)
        }
        #endif
        func key(_ flags: NSEvent.ModifierFlags) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48), "No Tab event")
            window.sendEvent(event)
        }
        let keyboard = try await measure { try key(.control) }
        #if TEXEED_TAB_NAVIGATION
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[2] && selectedSources == [left[2]],
                  "Ctrl+Tab did not select the next tab from a window key event")
        try check(workspace.activeBaseTab(in: .right) == right[1], "Keyboard moved a different pane")
        try key([.control, .shift])
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[1], "Ctrl+Shift+Tab did not select the previous tab")
        workspace.activateBaseTab(sourceKeys[3])
        try key(.control)
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[0], "Forward Ctrl+Tab did not wrap")
        try key([.control, .shift])
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[3], "Reverse Ctrl+Tab did not wrap")
        try key([]); try key([.control, .option]); try key(.shift)
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[3], "Unrelated Tab command switched workspace tabs")
        #else
        try check(workspace.activeBaseTab(in: .left) == sourceKeys[1], "Historical version unexpectedly switched via Control+Tab")
        #endif
        workspace.activateBaseTab(sourceKeys[1])
        selectedSources.removeAll()
        await settle(workspace)
        let trackpad = try await measure {
            #if TEXEED_TAB_NAVIGATION
            func contacts(_ dx: CGFloat = 0, _ dy: CGFloat = 0, count: Int = 3) -> [WorkspaceThreeFingerSwipe.Contact] {
                (0..<count).map { index in .init(id: index, position: CGPoint(x: 0.35 + CGFloat(index) * 0.08 + dx, y: 0.42 + dy)) }
            }
            window.dispatchWorkspaceContacts(contacts(count: 2))
            window.dispatchWorkspaceContacts(contacts())
            window.dispatchWorkspaceContacts(contacts(-0.2, 0.01))
            try check(workspace.activeBaseTab(in: .left) == sourceKeys[1], "Switched before the fingers lifted")
            window.dispatchWorkspaceContacts(contacts(-0.2, count: 2))
            window.dispatchWorkspaceContacts([])
            window.dispatchWorkspaceContacts([])
            try check(workspace.activeBaseTab(in: .left) == sourceKeys[2] && selectedSources == [left[2]], "Raw triplet did not switch once")
            location = .dock("dock")
            try key(.control)
            try check(docks.layoutState?.group(id:"dock")?.active == independent[2], "Dock keyboard navigation missed its own grid")
            window.dispatchWorkspaceContacts(contacts())
            window.dispatchWorkspaceContacts(contacts(0.2))
            window.dispatchWorkspaceContacts([])
            try check(docks.layoutState?.group(id:"dock")?.active == independent[1], "Reverse swipe missed the dock")
            for bad in [contacts(0.01, -0.22), contacts(-0.22, count: 4), contacts(-0.035)] {
                window.dispatchWorkspaceContacts(contacts())
                window.dispatchWorkspaceContacts(bad)
                window.dispatchWorkspaceContacts([])
            }
            window.dispatchWorkspaceContacts(contacts())
            window.dispatchWorkspaceContacts(contacts(-0.2))
            window.dispatchWorkspaceContacts([], cancelled: true)
            try check(docks.layoutState?.group(id:"dock")?.active == independent[1], "Vertical, short, fourth touch, or cancelled sequence switched")
            try check(workspace.activeBaseTab(in: .right) == right[1], "Trackpad navigation changed a different grid")
            #else
            _ = location
            #endif
        }
        try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "Probe affected foreground")
        return ["clickNeighbor": history, "swipeNeighbor": first, "verticalOverflow": vertical,
                "keyboardNeighbor": keyboard, "threeContacts": trackpad,
                "verticalOffset": scrolled, "viewport": [size.width, size.height], "previous": previous]
    }

    private static func event(_ phase: Int, momentum: Int = 0, x: Int32 = 0, y: Int32 = 0) throws -> NSEvent {
        let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                        wheel1: y, wheel2: x, wheel3: 0), "Cannot construct scrolling event")
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
        return try require(NSEvent(cgEvent: event), "Cannot construct AppKit scrolling event")
    }

    private static func tab(_ key: String, in view: NSView) throws -> PDFDockTab {
        try require(walk(view).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key }, "Missing tab \(key)")
    }
    private static func settle(_ view: NSView) async {
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        view.layoutSubtreeIfNeeded()
    }
    private static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    private static func controls(_ view: NSView) -> Int {
        walk(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }
    private static func elapsed(_ from: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - from) / 1_000_000
    }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    private static func check(_ ok: @autoclosure () -> Bool, _ message: String) throws {
        guard ok() else { throw Failure(errorDescription: message) }
    }
}
