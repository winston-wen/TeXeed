import AppKit
import Darwin
import QuartzCore

@MainActor private final class FrameProbeWindow: TeXeedWindow {
    var simulatedMinimization = false
    override var isMiniaturized: Bool { simulatedMinimization }

    #if PROJECT_FRAME_CANDIDATE
    var acceptsFullscreenRequests = true
    private(set) var fullscreenRequests: [NSRect] = []
    override var canRequestNativeFullscreen: Bool { acceptsFullscreenRequests }
    override func requestNativeFullscreen() { fullscreenRequests.append(frame) }
    #endif
}

@main @MainActor private enum ProjectFrameProbe {
    private struct Failure: LocalizedError { var errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else {
            fputs("Could not disable test application activation\n", stderr)
            exit(1)
        }
        Task { @MainActor in
            do {
                let result = try await run(app)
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

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try require(env["TEXEED_FRAME_FIXTURE"], "Fixture missing")).standardizedFileURL
        let a = directory.appendingPathComponent("A/main.tex")
        let b = directory.appendingPathComponent("B/main.tex")
        let c = directory.appendingPathComponent("C/main.tex")
        let d = directory.appendingPathComponent("D/main.tex")
        let e = directory.appendingPathComponent("E/main.tex")
        let f = directory.appendingPathComponent("F/main.tex")
        let g = directory.appendingPathComponent("G/main.tex")
        let unknown = directory.appendingPathComponent("Unknown/main.tex")
        let invalidMax = directory.appendingPathComponent("Invalid/max.tex")
        let invalidNormal = directory.appendingPathComponent("Invalid/normal.tex")
        let shared = directory.appendingPathComponent("S/main.tex")
        let other = directory.appendingPathComponent("S/other.tex")
        let screen = try require(NSScreen.main, "No AppKit display")
        let fixtureOrigin = NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY)
        func outer(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: fixtureOrigin.x + x, y: fixtureOrigin.y - top - height, width: width, height: height)
        }
        let frameA = outer(145, 80, 910, 565)
        let frameB = outer(60, 45, 820, 480)
        let frameC = outer(105, 54, 760, 450)
        let frameD = outer(182, 110, 760, 470)
        let frameE = outer(105, 87, 800, 450)
        let window = FrameProbeWindow(contentRect: frameA, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
        var desktop: NSRect { (window.screen ?? screen).visibleFrame }
        let delegate = AppDelegate(window: window)
        let suite = try require(env["TEXEED_FRAME_DEFAULTS"], "Preferences domain missing")
        let defaults = try require(UserDefaults(suiteName: suite), "Preferences unavailable")
        defaults.setVolatileDomain(["live": false], forName: UserDefaults.argumentDomain)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        try check(!window.isVisible && !app.isActive, "Probe must use a hidden window and a background application")
        let root = try require(window.contentView, "Missing content hierarchy")
        let workspace = try require(descendants(root).compactMap { $0 as? WorkspaceView }.first, "Missing Workspace view")
        let measuring = CommandLine.arguments.contains("--measure")
        var stages: [String: Any] = [:]

        func expect(_ expected: NSRect, _ step: String) throws {
            try check(matches(expected, window.frame), "\(step): found \(window.frame), expected \(expected)")
        }

        func expectMaximized(_ step: String) throws {
            let bounds = desktop
            let frame = window.frame
            // The live Dock may resize between the hidden window's zoom and this assertion.
            try check(abs(bounds.midX - frame.midX) <= 4 && abs(bounds.maxY - frame.maxY) <= 4 &&
                      abs(bounds.width - frame.width) <= 8 && abs(bounds.height - frame.height) <= 8,
                      "\(step): found \(frame), expected the current work area \(bounds)")
        }

        func open(_ project: URL, recent: Bool = false, stage: String,
                  afterOpen: (() async -> Void)? = nil) async throws {
            let previous = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            if recent {
                let item = NSMenuItem(title: project.lastPathComponent, action: nil, keyEquivalent: "")
                item.representedObject = project.path
                try check(app.sendAction(NSSelectorFromString("openRecent:"), to: delegate, from: item), "Could not open a recent project")
            } else {
                delegate.application(app, open: [project])
            }
            let deadline = Date(timeIntervalSinceNow: 8)
            while window.representedURL?.path != project.path || !delegate.probeReady || !workspace.editor.isEditable {
                try check(Date() < deadline, "Timed out preparing \(project.path). Window reports \(window.representedURL?.path ?? "none"), editor \(workspace.editor.documentPath ?? "none"), editable \(workspace.editor.isEditable).")
                try await Task.sleep(for: .milliseconds(4))
            }
            let ready = elapsed(from: start)
            if let afterOpen { await afterOpen() }
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            let displayed = elapsed(from: start)
            try await Task.sleep(for: .milliseconds(380))
            root.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let settled = elapsed(from: start)
            let netHeap = heap() - previous
            let visibleControls = descendants(root).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !root.bounds.intersection($0.convert($0.bounds, to: root)).isEmpty
            }.count
            stages[stage] = ["readyMs": ready, "displayedMs": displayed, "settledMs": settled,
                             "liveMallocBytes": netHeap, "visibleControls": visibleControls,
                             "outerFrame": rectangle(window.frame)]
        }

        #if PROJECT_FRAME_CANDIDATE
        func completeEnter() {
            delegate.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
            window.setFrame(frameC, display: true)
            delegate.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        }

        func completeExit() async {
            delegate.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: window))
            delegate.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        func recordFullscreen(_ stage: String) {
            stages[stage] = ["requests": window.fullscreenRequests.map(rectangle),
                             "outerFrame": rectangle(window.frame),
                             "ordinaryFrame": window.projectWindowPlacement.frame.map(rectangle) ?? [],
                             "maximized": window.projectWindowPlacement.maximized,
                             "fullscreen": window.projectWindowPlacement.fullscreen]
        }

        if CommandLine.arguments.contains("--seed-d") {
            window.setFrame(frameD, display: true)
            try await open(d, stage: "fullscreenProjectD")
            completeEnter()
            recordFullscreen("fullscreenBeforeClose")
            try check(delegate.windowShouldClose(window), "Closing the fullscreen project was refused")
            defaults.synchronize()
            return stages
        }

        if CommandLine.arguments.contains("--resume-d") {
            try await open(d, stage: "coldOpenFullscreen")
            try check(window.fullscreenRequests == [frameD], "Cold launch did not request one native transition after preparing D's ordinary frame")
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameD, maximized: false, fullscreen: true), "Cold launch did not restore D's saved fullscreen state")
            completeEnter()
            recordFullscreen("coldLaunchEntered")
            await completeExit()
            try expect(frameD, "Manual exit from restored fullscreen preserves D's ordinary frame")
            try check(!window.projectWindowPlacement.fullscreen, "Manual exit kept fullscreen selected")
            recordFullscreen("coldLaunchExited")
            return stages
        }
        #endif

        let coldOpens = [("--resume-a", a, frameA), ("--resume-b", b, frameB), ("--resume-e", e, frameE)]
        if let (flag, target, expected) = coldOpens.first(where: { CommandLine.arguments.contains($0.0) }) {
            try await open(target, stage: "coldOpen")
            if flag == "--resume-b" {
                try expectMaximized("Cold launch restores maximization")
                window.zoom(nil)
            }
            try expect(expected, "Cold launch restores ordinary project placement")
            try check(!window.isMiniaturized, "Cold launch remained minimized")
            return stages
        }

        #if PROJECT_FRAME_CANDIDATE
        if CommandLine.arguments.contains("--seed-e") {
            window.setFrame(frameE, display: true)
            try await open(e, stage: "minimizedProjectE")
            window.simulatedMinimization = true
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameE, maximized: false), "Minimized window did not save its ordinary frame")
            try check(window.projectWindowPlacement.record["minimized"] == nil, "Unexpected persisted minimized flag")
            try check(delegate.windowShouldClose(window), "Closing the minimized project was refused")
            defaults.synchronize()
            return stages
        }
        #endif

        window.setFrame(frameA, display: true)
        try await open(a, stage: "firstA")
        try expect(frameA, "First project uses the existing normal frame")
        try await open(b, recent: true, stage: "firstIndependentB")
        try expect(frameA, "First independent project uses the existing normal frame")
        window.setFrame(frameB, display: true)
        window.zoom(nil)
        try expectMaximized("Maximize B")
        try await open(c, stage: "firstCMaximized")
        try expectMaximized("First project C keeps the existing maximized state")
        window.zoom(nil)
        try expect(frameB, "First project C keeps the ordinary frame behind maximization")
        window.setFrame(frameC, display: true)
        try await open(a, recent: true, stage: "reopenA")
        if !measuring { try expect(frameA, "A restores its normal frame") }
        try await open(b, stage: "reopenB")
        if !measuring {
            try expectMaximized("B resumes maximized after reopening")
            window.zoom(nil)
            try expect(frameB, "Restoring B returns to its original frame")
            window.zoom(nil)
        }
        try await open(c, stage: "reopenC")
        if !measuring { try expect(frameC, "Reopen C restores its normal frame") }
        let placementKey = "projectWindowPlacements"
        if measuring {
            var saved = defaults.dictionary(forKey: placementKey) ?? [:]
            saved[f.path] = ["version": 1, "x": frameD.minX, "y": frameD.minY,
                             "width": frameD.width, "height": frameD.height,
                             "maximized": false, "fullscreen": true]
            defaults.set(saved, forKey: placementKey)
            try await open(f, stage: "openSavedFullscreen") {
                #if PROJECT_FRAME_CANDIDATE
                completeEnter()
                #endif
            }
            try await open(a, recent: true, stage: "openOrdinaryFromSavedFullscreen") {
                #if PROJECT_FRAME_CANDIDATE
                await completeExit()
                #endif
            }
            return stages
        }
        window.setFrame(frameA, display: true)
        try await open(shared, stage: "firstSharedProject")
        try await open(other, stage: "sameProjectEntry")
        try expect(frameA, "A compile entry in the current project leaves the normal window frame alone")
        try check(defaults.dictionary(forKey: placementKey)?[other.path] == nil, "Opening a compile entry created an independent project record")
        try await open(other, recent: true, stage: "firstSameFolderIndependent")
        try expect(frameA, "First independent project in the same folder takes the current normal frame")
        window.setFrame(frameB, display: true)
        window.zoom(nil)
        try expectMaximized("Maximize the independent project sharing a folder")
        try await open(shared, recent: true, stage: "reopenSameFolderMain")
        if !measuring { try expect(frameA, "Same-folder main project kept its distinct ordinary frame") }
        try await open(other, recent: true, stage: "reopenSameFolderIndependent")
        if !measuring {
            try expectMaximized("Explicitly reopened same-folder independent project restores maximization")
            window.zoom(nil)
            try expect(frameB, "Independent project sharing the folder keeps its distinct normal frame")
            window.zoom(nil)
        }

        #if PROJECT_FRAME_CANDIDATE
        if !measuring {
            let persistedMain = defaults.dictionary(forKey: placementKey)?[shared.path] as? [String: Any]
            try check(persistedMain.flatMap(ProjectWindowPlacement.init(record:))?.frame == frameA, "Compile entry's frame was not kept under its main project")
            let storedB = try require(defaults.dictionary(forKey: placementKey)?[b.path], "Missing B snapshot")
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameB, maximized: true), "Incorrect underlying placement behind maximization")

            completeEnter()
            let fullscreenFrame = window.frame
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameB, maximized: true, fullscreen: true), "Space geometry overwrote the ordinary frame or mode")
            try await open(a, stage: "restoreWhileNativeFullscreen")
            try expect(fullscreenFrame, "Project's ordinary frame appeared before leaving fullscreen")
            try check(window.fullscreenRequests.count == 1, "Opening a normal project in fullscreen did not request an exit")
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameA, maximized: false), "Window did not retain the incoming project's deferred placement")
            await completeExit()
            try expect(frameA, "Exiting fullscreen applied the incoming normal placement")
            recordFullscreen("ordinaryAfterFullscreen")

            var fullscreenRecords = defaults.dictionary(forKey: placementKey) ?? [:]
            let fullF = ProjectWindowPlacement(frame: frameD, maximized: false, fullscreen: true)
            let fullG = ProjectWindowPlacement(frame: frameB, maximized: true, fullscreen: true)
            fullscreenRecords[f.path] = fullF.record
            fullscreenRecords[g.path] = fullG.record
            defaults.set(fullscreenRecords, forKey: placementKey)

            window.acceptsFullscreenRequests = false
            try await open(f, stage: "fullScreenTargetWhileInactive")
            try check(window.fullscreenRequests.count == 1 && window.projectWindowPlacement == fullF, "An inactive window lost its pending fullscreen placement or requested a transition")
            window.acceptsFullscreenRequests = true
            delegate.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 2, "Becoming key did not resume one fullscreen restore")
            try await open(g, stage: "replacePendingDuringEnter")
            try check(window.fullscreenRequests.count == 2 && window.projectWindowPlacement == fullG, "New project during enter changed the active request or lost its target")
            completeEnter()
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 3, "Full-to-full switch did not wait before requesting exit")
            try await open(a, recent: true, stage: "replacePendingDuringExit")
            await completeExit()
            try expect(frameA, "Older fullscreen target replaced the latest ordinary project")
            try check(window.fullscreenRequests.count == 3, "An abandoned fullscreen target requested reentry")
            recordFullscreen("latestOrdinaryAfterRapidSwitch")

            try await open(g, stage: "maximizeBeforeEnteringFullscreen")
            try check(window.fullscreenRequests.count == 4 && window.fullscreenRequests.last == window.frame, "Missing native entry after placing the maximized window")
            try expectMaximized("Fullscreen entry did not apply maximization first")
            completeEnter()
            try await open(unknown, stage: "unknownInheritsFullscreen")
            try check(window.fullscreenRequests.count == 4 && window.projectWindowPlacement == fullG, "A new project did not inherit the current fullscreen mode and ordinary frame")
            try await open(f, stage: "switchBetweenSavedFullscreenProjects")
            try check(window.fullscreenRequests.count == 5, "Incoming fullscreen project did not first leave the existing Space")
            delegate.windowDidFailToExitFullScreen(window)
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 5 && window.projectWindowPlacement == fullF, "A failed exit lost the newest target or retried immediately")
            delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification, object: app))
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 6, "Activation did not retry the failed exit")
            await completeExit()
            try check(window.fullscreenRequests.count == 7 && window.fullscreenRequests.last == frameD, "Full-to-full did not apply the destination ordinary frame before entering")
            delegate.windowDidFailToEnterFullScreen(window)
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 7 && window.projectWindowPlacement == fullF, "A failed enter lost the saved mode or retried immediately")
            delegate.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == 8, "Becoming key did not retry the failed entry")
            completeEnter()
            recordFullscreen("fullscreenAfterRetry")
            try await open(a, stage: "ordinaryAfterRetry")
            await completeExit()
            try expect(frameA, "Ordinary placement changed after repeated fullscreen transitions")

            var placements = defaults.dictionary(forKey: placementKey) ?? [:]
            placements[invalidMax.path] = ["version": 1, "x": 1e8, "y": 1e8, "width": 910, "height": 565, "maximized": true]
            placements[invalidNormal.path] = ["version": 1, "x": 1e8, "y": 1e8, "width": 910, "height": 565, "maximized": false]
            defaults.set(placements, forKey: placementKey)
            try await open(invalidMax, stage: "knownInvalidMaximized")
            try expectMaximized("Known invalid geometry still maximizes")
            try check(window.projectWindowPlacement.frame == frameA, "Known invalid maximized geometry replaced the ordinary frame")
            try await open(invalidNormal, recent: true, stage: "knownInvalidNormal")
            try expect(frameA, "Known invalid geometry restores the existing ordinary frame")

            let virtualScreens = [NSRect(x: 0, y: 0, width: 1440, height: 900), NSRect(x: -1200, y: 100, width: 1200, height: 900)]
            let minimum = window.minSize
            let crossing = ProjectWindowPlacement(frame: NSRect(x: -1300, y: 760, width: 800, height: 400), maximized: false)
            try check(crossing.fittedFrame(screens: virtualScreens, minimum: minimum) == NSRect(x: -1200, y: 600, width: 800, height: 400), "Partly visible placement did not clamp to the full virtual desktop")
            let touching = ProjectWindowPlacement(frame: NSRect(x: 1440, y: 200, width: 800, height: 400), maximized: false)
            try check(touching.fittedFrame(screens: virtualScreens, minimum: minimum) == NSRect(x: 640, y: 200, width: 800, height: 400), "A frame touching the outer edge is restorable")
            for frame in [NSRect(x: 0, y: 0, width: -800, height: 400), NSRect(x: CGFloat.infinity, y: 0, width: 800, height: 400),
                          NSRect(x: 0, y: 0, width: 279, height: 400), NSRect(x: 0, y: 0, width: 10001, height: 400)] {
                let invalid = ProjectWindowPlacement(frame: frame, maximized: true)
                try check(invalid.fittedFrame(screens: virtualScreens, minimum: minimum) == nil, "Invalid normal geometry was accepted")
            }
            try check(ProjectWindowPlacement(record: ["version": 2, "maximized": true]) == nil, "Unknown snapshot format was loaded")
            try check(defaults.dictionary(forKey: placementKey)?[b.path] as? NSDictionary == storedB as? NSDictionary, "B changed after leaving it")
            try await open(f, stage: "closeDuringNativeEntry")
            let requestsBeforeClose = window.fullscreenRequests.count
            try check(delegate.windowShouldClose(window), "Closing during an in-flight fullscreen entry was refused")
            delegate.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
            delegate.windowDidFailToEnterFullScreen(window)
            delegate.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            try await Task.sleep(for: .milliseconds(25))
            try check(window.fullscreenRequests.count == requestsBeforeClose, "Closed project's transition was retried on the welcome screen")
            try check(!window.projectWindowPlacement.fullscreen, "Closed project's pending mode leaked into the welcome window")
            let closedF = defaults.dictionary(forKey: placementKey)?[f.path] as? [String: Any]
            try check(closedF.flatMap(ProjectWindowPlacement.init(record:)) == fullF, "Closing while entering discarded F's saved fullscreen mode")
            defaults.synchronize()
        }
        #endif
        return stages
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func elapsed(from start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    private static func rectangle(_ rect: NSRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height] }

    private static func matches(_ a: NSRect, _ b: NSRect) -> Bool {
        zip(rectangle(a), rectangle(b)).allSatisfy { abs($0 - $1) <= 0.1 }
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private static func check(_ passed: Bool, _ message: String) throws {
        if !passed { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
