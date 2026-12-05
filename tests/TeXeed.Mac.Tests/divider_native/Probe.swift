import AppKit
import Darwin
import QuartzCore

@MainActor private final class DividerProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    var testPointer = NSPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { testPointer }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@main @MainActor private struct DividerProbe {
    private struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private enum Edge: String, CaseIterable {
        case sidebar, center
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let widths = CommandLine.arguments.dropFirst().compactMap { Double($0) }
                let result = try (widths.isEmpty ? [1040, 1280] : widths).map { try run(app, width: $0) }
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication, width: CGFloat) throws -> [String: Any] {
        let size = NSSize(width: width, height: 635)
        let window = DividerProbeWindow(contentRect: CGRect(origin: CGPoint(x: -4500, y: 100), size: size),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: CGRect(origin: .zero, size: size))
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let options = ProcessInfo.processInfo.environment
        let dispatchNatively = options["TEXEED_DIVIDER_APP_DISPATCH"] == "1"
        let path = options["TEXEED_DIVIDER_SOURCE"] ?? "/synthetic/ResearchNote/main.tex"
        let content = (try? String(contentsOfFile: path, encoding: .utf8)) ?? "\\documentclass{article}"
        workspace.setTabs([WorkspaceView.TabDefinition(path: path, title: "main.tex", selected: true)],
                          selection: { _ in }, close: { _ in }, show: { _ in })
        workspace.setPreviewTabs([WorkspaceView.TabDefinition(path: path, title: "预览 · main.tex", selected: true)],
                                 selection: { _ in }, close: { _ in })
        workspace.updateBaseVisibility()
        workspace.showSourceTab(in: .left, path: path, text: content, wrap: true, editable: true)
        let preview = workspace.pdfPreview(in: .right)
        workspace.showBaseTab(in: .right, view: preview)
        if let path = options["TEXEED_DIVIDER_PDF"] { preview.display(URL(fileURLWithPath: path)) }

        let sidebar = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarDivider" },
                               "Sidebar divider not found")
        #if WORKSPACE_DIVIDER
        let split = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.BaseSplit" },
                             "Workspace split not found")
        let panes = split.subviews.filter { $0.accessibilityIdentifier() != "TeXeed.PreviewDivider" }
        let thickness: CGFloat = 2
        #else
        let split = try need(views(workspace).compactMap { $0 as? NSSplitView }
            .first { $0.arrangedSubviews.count == 2 }, "Workspace split not found")
        let panes = split.arrangedSubviews
        let thickness = split.dividerThickness
        #endif
        let outline = try need(views(workspace).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.outline" }, "Outline tab not found")
        let files = try need(views(workspace).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "TeXeed.Sidebar.files" }, "Files tab not found")

        func cleanLayout() {
            workspace.layoutSubtreeIfNeeded()
        }

        func reset(sidebar: CGFloat = 294, left: CGFloat? = nil) {
            workspace.restoreSidebar(visible: true, width: sidebar)
            #if WORKSPACE_DIVIDER
            workspace.restoreBaseSplitLeftFraction(nil)
            #endif
            cleanLayout()
            #if WORKSPACE_DIVIDER
            if let left { workspace.restoreBaseSplitLeftFraction(left / (split.bounds.width - thickness)) }
            #else
            split.setPosition(left ?? (split.bounds.width - thickness) / 1.95, ofDividerAt: 0)
            #endif
            cleanLayout()
        }

        func dividerCenter(_ edge: Edge) -> NSPoint {
            if edge == .sidebar {
                return sidebar.convert(CGPoint(x: sidebar.bounds.midX, y: sidebar.bounds.midY), to: nil)
            }
            return split.convert(CGPoint(x: panes[0].frame.maxX + thickness / 2,
                                         y: split.bounds.midY), to: nil)
        }

        func geometry() -> [String: Any] {
            let editorLeft = split.convert(.zero, to: nil).x
            let centerGrip = views(split).first { $0.accessibilityIdentifier() == "TeXeed.PreviewDivider" }
            let sidebarLine: CGFloat = sidebar.isHidden ? 0 : editorLeft - workspace.sidebarWidth()
            return ["windowHeight": workspace.bounds.height, "windowWidth": workspace.bounds.width, "sidebarWidth": workspace.sidebarWidth(),
             "sidebarVisible": workspace.sidebarVisible, "sidebarLineWidth": sidebarLine,
             "sidebarHitFrameWidth": sidebar.frame.width, "centerHitFrameWidth": centerGrip?.frame.width ?? 0,
             "centerGripVisible": centerGrip.map { !$0.isHiddenOrHasHiddenAncestor } ?? true,
             "gridWidth": editorLeft + split.bounds.width,
             "sidebarCenter": dividerCenter(.sidebar).x, "editorWidth": panes[0].isHidden ? 0 : panes[0].frame.width,
             "previewWidth": panes[1].isHidden ? 0 : panes[1].frame.width,
             "centerLineWidth": panes.contains(where: \.isHidden) ? 0 : thickness,
             "centerCenter": dividerCenter(.center).x,
             "editorLeft": editorLeft]
        }

        func actualHit(at point: NSPoint) -> NSView? {
            workspace.hitTest(workspace.superview?.convert(point, from: nil) ?? point)
        }

        func signature(of initial: NSView?) -> [String] {
            var hit = initial
            var names = [String]()
            while let view = hit {
                let identifier = view.accessibilityIdentifier()
                names.append(identifier.isEmpty ? String(describing: type(of: view)) : identifier)
                hit = view.superview
            }
            return names
        }

        func isGrip(_ view: NSView?, edge: Edge) -> Bool {
            switch edge {
            case .sidebar: return view === sidebar
            case .center: return view === split || view?.accessibilityIdentifier() == "TeXeed.PreviewDivider"
            }
        }

        func heap() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return Int(statistics.size_in_use)
        }

        let timestamp = ProcessInfo.processInfo.systemUptime
        var number = 0
        func event(_ kind: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws -> NSEvent {
            number += 1
            return try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: timestamp + Double(number) * 0.001, windowNumber: window.windowNumber, context: nil,
                eventNumber: number, clickCount: clicks, pressure: kind == .leftMouseUp ? 0 : 1), "Cannot create native mouse event")
        }

        func key(_ code: UInt16, character: String, at point: NSPoint) throws -> NSEvent {
            try need(NSEvent.keyEvent(with: .keyDown, location: point, modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: code), "Cannot create native key event")
        }

        func drag(_ edge: Edge, pickup: CGFloat, movements: [CGFloat], reuseLayout: Bool = false,
                  escape: Bool = false, clicks: Int = 1, settle: Bool = false, releaseAway: Bool = false) throws -> [String: Any] {
            if !reuseLayout { reset() }
            let center = dividerCenter(edge)
            let start = CGPoint(x: center.x + pickup, y: center.y)
            let end = CGPoint(x: start.x + (movements.last ?? 0), y: start.y)
            let before = geometry()
            let target = actualHit(at: start)
            let owner = signature(of: target)
            let hit = isGrip(target, edge: edge)
            let down = try event(.leftMouseDown, at: start, clicks: clicks)
            let dragged = try movements.map { try event(.leftMouseDragged, at: CGPoint(x: start.x + $0, y: start.y)) }
            let release = CGPoint(x: end.x + (releaseAway ? 12 : 0), y: end.y)
            let up = try event(.leftMouseUp, at: release, clicks: clicks)
            let beginHeap = heap()
            let startTime = DispatchTime.now().uptimeNanoseconds
            var steps: [[String: Any]] = []
            if let target, hit {
                if target === split {
                    // The previous NSSplitView tracks on the native AppKit event queue.
                    window.testPointer = start
                    app.postEvent(up, atStart: true)
                    for move in dragged.reversed() { app.postEvent(move, atStart: true) }
                    target.mouseDown(with: down)
                    while app.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast,
                                        inMode: .default, dequeue: true) != nil {}
                } else {
                    // Dispatch to the AppKit hit target. The offscreen window receives
                    // no WindowServer pointer events, so this is the captured responder.
                    func send(_ event: NSEvent, to handler: (NSEvent) -> Void) {
                        if dispatchNatively {
                            window.testPointer = event.locationInWindow
                            app.sendEvent(event)
                        } else {
                            handler(event)
                        }
                    }
                    send(down, to: target.mouseDown)
                    for move in dragged {
                        send(move, to: target.mouseDragged)
                        cleanLayout()
                        if movements.count > 1 { steps.append(geometry()) }
                    }
                    if escape {
                        target.keyDown(with: try key(53, character: "\u{1b}", at: end))
                    }
                    send(up, to: target.mouseUp)
                }
            }
            cleanLayout()
            let syncMS = Double(DispatchTime.now().uptimeNanoseconds - startTime) / 1e6
            let syncHeap = heap() - beginHeap
            window.displayIfNeeded()
            CATransaction.flush()
            let displayMS = Double(DispatchTime.now().uptimeNanoseconds - startTime) / 1e6
            let liveHeap = heap() - beginHeap
            if settle { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065)) }
            let settledMS = Double(DispatchTime.now().uptimeNanoseconds - startTime) / 1e6
            let settledHeap = heap() - beginHeap
            let controls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            return ["pickup": pickup, "movements": movements, "hit": hit, "hitPath": owner, "before": before, "after": geometry(),
                    "steps": steps, "syncMS": syncMS, "displayMS": displayMS, "settledMS": settledMS,
                    "syncHeap": syncHeap, "liveHeap": liveHeap, "settledHeap": settledHeap, "visibleControls": controls]
        }

        func keyboard(_ edge: Edge) throws -> [String: Any] {
            reset()
            let point = dividerCenter(edge)
            guard let target = actualHit(at: point), isGrip(target, edge: edge), target !== split else { return [:] }
            target.mouseDown(with: try event(.leftMouseDown, at: point))
            target.mouseUp(with: try event(.leftMouseUp, at: point))
            let before = geometry()
            target.keyDown(with: try key(124, character: "\u{f703}", at: point))
            cleanLayout()
            let right = geometry()
            target.keyDown(with: try key(123, character: "\u{f702}", at: point))
            cleanLayout()
            return ["before": before, "right": right, "left": geometry(), "focused": window.firstResponder === target]
        }

        cleanLayout()
        var cases: [String: Any] = ["initial": geometry()]
        let pickups: [CGFloat] = [-5, -4, -3.5, -3, -2, -1.5, -1, -0.5, 0, 0.5, 1, 1.5, 2, 3, 3.5, 4, 5]
        for edge in Edge.allCases {
            let hitMap = try pickups.map { try drag(edge, pickup: $0, movements: [25]) }
            let noMove = try [-3.0, -0.5, 0, 0.5, 3].map { try drag(edge, pickup: $0, movements: [0]) }
            let limits = try [-600.0, 600.0].map { try drag(edge, pickup: 0, movements: [$0]) }
            let sequence = try drag(edge, pickup: 3, movements: [0, 1, 5, 25, 0, -25])
            let singleClick = try drag(edge, pickup: 0, movements: [])
            let doubleClick = try drag(edge, pickup: 0, movements: [], clicks: 2)
            let escape = try drag(edge, pickup: 0, movements: [25], escape: true)
            cases[edge.rawValue] = ["hits": hitMap, "noMove": noMove, "limits": limits, "sequence": sequence,
                                   "singleClick": singleClick, "doubleClick": doubleClick, "escape": escape,
                                   "keyboard": try keyboard(edge)]
        }

        reset(sidebar: 333, left: 360.5128205128)
        cases["windowsCenterPickup"] = try drag(.center, pickup: 3, movements: [0, 1, 5, 25, 0, -25], reuseLayout: true)

        reset(sidebar: 333, left: 431)
        let sizing = geometry()
        let expanded = geometry()
        outline.performClick(nil)
        cleanLayout()
        let collapsed = geometry()
        files.performClick(nil)
        cleanLayout()
        let reopened = geometry()
        workspace.setPreviewTabs([], selection: { _ in }, close: { _ in })
        workspace.updateBaseVisibility()
        cleanLayout()
        let closedPreview = geometry()
        workspace.setPreviewTabs([WorkspaceView.TabDefinition(path: path, title: "预览 · main.tex", selected: true)],
                                 selection: { _ in }, close: { _ in })
        workspace.updateBaseVisibility()
        cleanLayout()
        let reopenedPreview = geometry()
        let maxBeforeWiden = try drag(.sidebar, pickup: 0, movements: [600])
        resetWindowWidth(window, to: width + 240)
        cleanLayout()
        let widenAfterExtreme = geometry()

        resetWindowWidth(window, to: width)
        reset()
        let maxBeforeCollapse = try drag(.sidebar, pickup: 0, movements: [600])
        files.performClick(nil)
        cleanLayout()
        let maxWhileCollapsed = geometry()
        resetWindowWidth(window, to: width + 240)
        outline.performClick(nil)
        cleanLayout()

        cases["collapseRestore"] = ["sizing": sizing, "expanded": expanded, "collapsed": collapsed, "reopened": reopened,
                                    "maxBeforeWiden": maxBeforeWiden, "widenAfterExtreme": widenAfterExtreme,
                                    "maxBeforeCollapse": maxBeforeCollapse, "maxWhileCollapsed": maxWhileCollapsed,
                                    "widenAndReopen": geometry(), "closedPreview": closedPreview,
                                    "reopenedPreview": reopenedPreview]
        resetWindowWidth(window, to: width)
        reset(sidebar: 269)
        cases["sidebarClampBacktracking"] = try drag(.sidebar, pickup: 3, movements: [-600, -29, -28, -27, -26, -27], reuseLayout: true)
        cases["sidebarOverrun"] = try drag(.sidebar, pickup: 3, movements: [600, 790, 1000, 790, 600], reuseLayout: true)
        reset(sidebar: 333, left: 335.5128205128)
        cases["centerLeftClampBacktracking"] = try drag(.center, pickup: 3, movements: [-600, -98, -97, -96, -95, -96], reuseLayout: true)
        cases["centerRightClampBacktracking"] = try drag(.center, pickup: 3, movements: [600, 225, 224, 223, 222, 223], reuseLayout: true)

        #if WORKSPACE_DIVIDER
        reset(sidebar: 333, left: 431)
        let saved = workspace.baseSplitLeftFraction
        resetWindowWidth(window, to: 700)
        cleanLayout()
        let narrow = geometry()
        resetWindowWidth(window, to: width)
        reset()
        workspace.restoreSidebar(visible: true, width: 333)
        workspace.restoreBaseSplitLeftFraction(saved)
        cleanLayout()
        cases["reload"] = ["narrow": narrow, "restored": geometry(), "savedFraction": saved]
        #endif
        resetWindowWidth(window, to: width)
        reset()
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065))
        cases["performance"] = [
            "sidebar": try drag(.sidebar, pickup: 0, movements: [25], settle: true),
            "center": try drag(.center, pickup: 0, movements: [25], settle: true),
            "sidebarReleaseAway": try drag(.sidebar, pickup: 0, movements: [25], settle: true, releaseAway: true)
        ]
        cases["requestedWidth"] = width
        return cases
    }

    private static func resetWindowWidth(_ window: NSWindow, to newWidth: CGFloat) {
        var frame = window.frame
        frame.size.width = newWidth
        window.setFrame(frame, display: false)
    }

    private static func views(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
