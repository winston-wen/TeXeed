import AppKit
import Darwin
import QuartzCore

@main @MainActor private enum ProjectFrameProbe {
    private struct Failure: LocalizedError { var errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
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
        let e = directory.appendingPathComponent("E/main.tex")
        let invalidMax = directory.appendingPathComponent("Invalid/max.tex")
        let invalidNormal = directory.appendingPathComponent("Invalid/normal.tex")
        let shared = directory.appendingPathComponent("S/main.tex")
        let other = directory.appendingPathComponent("S/other.tex")
        let screen = try require(NSScreen.main, "No AppKit display")
        let desktop = screen.visibleFrame
        func outer(_ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: desktop.minX + x, y: desktop.maxY - top - height, width: width, height: height)
        }
        let frameA = outer(145, 80, 910, 565)
        let frameB = outer(60, 45, 820, 480)
        let frameC = outer(105, 54, 760, 450)
        let frameE = outer(105, 87, 800, 450)
        let window = TeXeedWindow(contentRect: frameA, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                     backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        let suite = try require(env["TEXEED_FRAME_DEFAULTS"], "Preferences domain missing")
        let defaults = try require(UserDefaults(suiteName: suite), "Preferences unavailable")
        defaults.setVolatileDomain(["live": false], forName: UserDefaults.argumentDomain)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        defer { window.orderOut(nil) }
        let root = try require(window.contentView, "Missing content hierarchy")
        let workspace = try require(descendants(root).compactMap { $0 as? WorkspaceView }.first, "Missing Workspace view")
        let measuring = CommandLine.arguments.contains("--measure")
        var stages: [String: Any] = [:]

        func expect(_ expected: NSRect, _ step: String) throws {
            try check(matches(expected, window.frame), "\(step): found \(window.frame), expected \(expected)")
        }

        func open(_ project: URL, recent: Bool = false, stage: String) async throws {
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
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            stages[stage] = ["readyMs": ready, "displayedMs": displayed, "settledMs": settled,
                             "liveMallocBytes": netHeap, "visibleControls": visibleControls,
                             "outerFrame": rectangle(window.frame)]
        }

        let coldOpens = [("--resume-a", a, frameA), ("--resume-b", b, desktop), ("--resume-e", e, frameE)]
        if let (flag, target, expected) = coldOpens.first(where: { CommandLine.arguments.contains($0.0) }) {
            try await open(target, stage: "coldOpen")
            try expect(expected, "Cold launch restores project placement")
            if flag == "--resume-b" {
                window.zoom(nil)
                try expect(frameB, "Restore after cold launch returns to the ordinary frame")
            }
            try check(!window.isMiniaturized, "Cold launch remained minimized")
            return stages
        }

        #if PROJECT_FRAME_CANDIDATE
        if CommandLine.arguments.contains("--seed-e") {
            window.setFrame(frameE, display: true)
            try await open(e, stage: "minimizedProjectE")
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(100))
            window.miniaturize(nil)
            let minimizeDeadline = Date(timeIntervalSinceNow: 3)
            while !window.isMiniaturized {
                try check(Date() < minimizeDeadline, "AppKit did not minimize the window")
                try await Task.sleep(for: .milliseconds(10))
            }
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
        try expect(desktop, "Maximize B")
        try await open(c, stage: "firstCMaximized")
        try expect(desktop, "First project C keeps the existing maximized state")
        window.zoom(nil)
        try expect(frameB, "First project C keeps the ordinary frame behind maximization")
        window.setFrame(frameC, display: true)
        try await open(a, recent: true, stage: "reopenA")
        if !measuring { try expect(frameA, "A restores its normal frame") }
        try await open(b, stage: "reopenB")
        if !measuring {
            try expect(desktop, "B resumes maximized after reopening")
            window.zoom(nil)
            try expect(frameB, "Restoring B returns to its original frame")
            window.zoom(nil)
        }
        try await open(c, stage: "reopenC")
        if !measuring { try expect(frameC, "Reopen C restores its normal frame") }
        if measuring, matches(window.frame, desktop) { window.zoom(nil) }
        window.setFrame(frameA, display: true)
        try await open(shared, stage: "firstSharedProject")
        try await open(other, stage: "sameProjectEntry")
        try expect(frameA, "A compile entry in the current project leaves the normal window frame alone")
        let placementKey = "projectWindowPlacements"
        try check(defaults.dictionary(forKey: placementKey)?[other.path] == nil, "Opening a compile entry created an independent project record")
        try await open(other, recent: true, stage: "firstSameFolderIndependent")
        try expect(frameA, "First independent project in the same folder takes the current normal frame")
        window.setFrame(frameB, display: true)
        window.zoom(nil)
        try expect(desktop, "Maximize the independent project sharing a folder")
        try await open(shared, recent: true, stage: "reopenSameFolderMain")
        if !measuring { try expect(frameA, "Same-folder main project kept its distinct ordinary frame") }
        try await open(other, recent: true, stage: "reopenSameFolderIndependent")
        if !measuring {
            try expect(desktop, "Explicitly reopened same-folder independent project restores maximization")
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

            let fullscreen = Notification(name: NSWindow.willEnterFullScreenNotification, object: window)
            delegate.windowWillEnterFullScreen(fullscreen)
            window.setFrame(frameC, display: true)
            let fullscreenFrame = window.frame
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameB, maximized: true), "Space geometry overwrote the ordinary frame")
            try await open(a, stage: "restoreWhileNativeFullscreen")
            try expect(fullscreenFrame, "Restoring a project while fullscreen did not defer the normal window change")
            try check(window.projectWindowPlacement == ProjectWindowPlacement(frame: frameA, maximized: false), "Window did not retain new project's deferred placement")
            delegate.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
            try expect(frameA, "Exiting fullscreen applied the deferred placement")

            var placements = defaults.dictionary(forKey: placementKey) ?? [:]
            placements[invalidMax.path] = ["version": 1, "x": 1e8, "y": 1e8, "width": 910, "height": 565, "maximized": true]
            placements[invalidNormal.path] = ["version": 1, "x": 1e8, "y": 1e8, "width": 910, "height": 565, "maximized": false]
            defaults.set(placements, forKey: placementKey)
            try await open(invalidMax, stage: "knownInvalidMaximized")
            try expect(desktop, "Known invalid geometry still maximizes")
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
