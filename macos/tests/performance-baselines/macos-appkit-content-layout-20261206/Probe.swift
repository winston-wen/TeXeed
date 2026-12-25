import AppKit
import QuartzCore

@MainActor private enum FrameTrace {
    static var resizes: [[String: Any]] = []
    static var stages: [[String: Any]] = []

    static func dimensions(_ value: CGRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }

    static func record(_ phase: String, _ window: NSWindow) {
        let info = dimensions(window.contentView?.frame ?? .zero)
        resizes.append(["phase": phase, "frame": info, "backingScale": window.backingScaleFactor])
    }
}

@MainActor private final class FixtureWindow: TeXeedWindow {
    private(set) var nativeRequests: [[String: Any]] = []
    override var canRequestNativeFullscreen: Bool { true }

    override func requestNativeFullscreen() {
        nativeRequests.append(["outer": FrameTrace.dimensions(frame),
                               "content": FrameTrace.dimensions(contentView?.frame ?? .zero)])
    }
}

@main @MainActor enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else {
            fputs("Cannot obtain prohibited AppKit activation policy\n", stderr)
            exit(2)
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                let result = try await run(app)
                try require(!app.isActive, "The hidden test became active.")
                // A different frontmost app can be the result of routine input outside this test.
                var reported = result
                reported["sameForegroundAtEnd"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == front
                let data = try JSONSerialization.data(withJSONObject: reported, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func record(_ phase: String, window: NSWindow) { FrameTrace.record(phase, window) }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let environment = ProcessInfo.processInfo.environment
        let path = URL(fileURLWithPath: environment["TEXEED_DIAG_PROJECT"]!).standardizedFileURL.path
        let defaults = UserDefaults(suiteName: environment["TEXEED_DIAG_DEFAULTS"]!)!
        defaults.setVolatileDomain(["live": false, "crop": false], forName: UserDefaults.argumentDomain)
        let options = CommandLine.arguments
        let seed = options.contains("--seed")
        let fullscreen = options.contains("--saved-fullscreen")
        let small = CGRect(x: 202, y: 85, width: 640, height: 500)
        let saved = CGRect(x: 205, y: 85, width: 1147, height: 764)
        let wide = CGRect(x: 52, y: 47, width: 1280, height: 800)
        if !seed {
            defaults.set([path: ProjectWindowPlacement(frame: saved, maximized: false, fullscreen: fullscreen).record],
                         forKey: "projectWindowPlacements")
            _ = defaults.synchronize()
        }

        let window = FixtureWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 795),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let content = try need(window.contentView, "Missing content view.")

        func visibleChildren() -> [NSView] { content.subviews.filter { !$0.isHidden } }
        func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
        func match(_ x: NSRect, _ y: NSRect) -> Bool {
            zip(FrameTrace.dimensions(x), FrameTrace.dimensions(y)).allSatisfy { abs($0.0 - $0.1) < 0.02 }
        }
        func layout() {
            content.layoutSubtreeIfNeeded()
            CATransaction.flush()
        }

        func record(_ label: String, expected: CGRect, className: String) throws {
            layout()
            let children = visibleChildren()
            try require(!window.isVisible, "The probe unexpectedly ordered its window.")
            try require(match(window.frame, expected), "\(label) outer frame \(window.frame) differs from \(expected).")
            try require(match(content.frame, window.contentLayoutRect), "\(label) content and AppKit layout differ.")
            try require(children.count == 1 && String(describing: type(of: children[0])) == className,
                        "\(label) contains the wrong visible root \(children.map { String(describing: type(of: $0)) }).")
            try require(match(children[0].frame, content.bounds), "\(label) does not fill the native content frame.")
            let controls = allViews(content).filter { view in
                view is NSControl && !view.isHiddenOrHasHiddenAncestor &&
                    view.convert(view.bounds, to: content).intersects(content.bounds)
            }
            FrameTrace.stages.append(["phase": label, "frame": FrameTrace.dimensions(window.frame),
                "content": FrameTrace.dimensions(content.frame), "layout": FrameTrace.dimensions(window.contentLayoutRect),
                "backingScale": window.backingScaleFactor, "visibleControls": controls.count,
                "view": className, "pageCount": delegate.geometryPreviewPages])
        }

        func resize(_ frame: CGRect) {
            window.setFrame(frame, display: false)
            layout()
        }

        resize(small)
        try record("welcome-narrow", expected: small, className: "WelcomeView")
        resize(wide)
        try record("welcome-wide", expected: wide, className: "WelcomeView")
        resize(small)

        delegate.application(app, open: [URL(fileURLWithPath: path)])
        let expires = ContinuousClock.now.advanced(by: .seconds(9))
        while !delegate.geometryProjectReady || delegate.geometryPreviewPages != 3 {
            try require(ContinuousClock.now < expires, "The fixture did not open its actual three-page PDF.")
            try await Task.sleep(for: .milliseconds(10))
        }
        try record("opened", expected: seed ? small : saved, className: "WorkspaceView")
        try require(window.nativeRequests.count == (fullscreen ? 1 : 0), "Unexpected number of native full-screen requests.")
        if seed {
            try require(delegate.windowShouldClose(window), "Could not persist an ordinary project through normal close.")
            _ = defaults.synchronize()
            return ["stages": FrameTrace.stages, "resizes": FrameTrace.resizes, "nativeRequests": window.nativeRequests]
        }

        let memory = heap()
        let started = DispatchTime.now().uptimeNanoseconds
        resize(wide)
        try record("workspace-wide", expected: wide, className: "WorkspaceView")
        resize(small)
        try record("workspace-narrow", expected: small, className: "WorkspaceView")
        resize(saved)
        try record("workspace-restore", expected: saved, className: "WorkspaceView")
        let immediate = millis(started)
        await delegate.waitForGeometryPersistence()
        layout()
        let settled = millis(started)
        let allocated = heap() - memory
        let postResize = FrameTrace.resizes.filter { $0["phase"] as? String == "did-resize-after-production-layout" }
        let preResize = FrameTrace.resizes.filter { $0["phase"] as? String == "did-resize-before-production-layout" }
        try require(preResize.count == postResize.count, "Production resize callbacks did not pair.")
        let manualChanges = zip(preResize, postResize).filter { ($0.0["frame"] as? [CGFloat]) != ($0.1["frame"] as? [CGFloat]) }.count

        let image: [String: Int]
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]),
               let snapshot = environment["TEXEED_DIAG_BITMAP"] {
                try png.write(to: URL(fileURLWithPath: snapshot))
            }
            image = ["width": bitmap.pixelsWide, "height": bitmap.pixelsHigh]
        } else { image = [:] }

        return ["stages": FrameTrace.stages, "resizes": FrameTrace.resizes, "nativeRequests": window.nativeRequests,
                "contentChangesInCallback": manualChanges, "bitmap": image,
                "timing": ["synchronousMS": immediate, "settledMS": settled, "netHeapBytes": allocated]]
    }

    private static func millis(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    private static func heap() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return Int(info.size_in_use)
    }
    private static func require(_ value: Bool, _ note: String) throws {
        if !value { throw Failure(errorDescription: note) }
    }
    private static func need<T>(_ value: T?, _ note: String) throws -> T {
        guard let value else { throw Failure(errorDescription: note) }
        return value
    }
}
