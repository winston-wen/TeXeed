import AppKit
import QuartzCore

@MainActor private final class FixtureWindow: TeXeedWindow {
    var recordRequests: (() -> Void)?
    override var canRequestNativeFullscreen: Bool { true }
    override func requestNativeFullscreen() { recordRequests?() }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static var requests: [[String: Any]] = []
    static var stages: [[String: Any]] = []

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else { exit(2) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                let timing = try await run(app)
                try expect(!app.isActive, "A test became active")
                let data = try JSONSerialization.data(withJSONObject: [
                    "requests": requests, "stages": stages, "timing": timing,
                    "sameForeground": front == NSWorkspace.shared.frontmostApplication?.processIdentifier
                ], options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n\(requests)\n\(stages)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func frame(_ rect: CGRect) -> [CGFloat] { [rect.minX, rect.minY, rect.width, rect.height] }

    static func snapshot(_ delegate: AppDelegate, _ window: FixtureWindow) -> [String: Any] {
        ["project": delegate.diagnosticPath.components(separatedBy: "/").dropLast().last ?? "",
         "sidebar": delegate.diagnosticSidebar, "split": delegate.diagnosticSplit, "sourceRestored": delegate.diagnosticSourceReady,
         "pdfPages": delegate.diagnosticPDFPages, "rightTabs": delegate.diagnosticRightTabs,
         "window": frame(window.frame), "ordinary": frame(window.projectWindowPlacement.frame ?? window.frame),
         "content": frame(window.contentView?.frame ?? .zero), "fullscreen": window.projectWindowPlacement.fullscreen,
         "scale": window.backingScaleFactor]
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let env=ProcessInfo.processInfo.environment
        let root=try unwrap(env["TEXEED_PROBE_FIXTURE"], "Missing fixture")
        let gate=try unwrap(env["TEXEED_AUX_GATE"], "Missing gate")
        let mode=try unwrap(CommandLine.arguments.last, "Missing mode")
        func readPath(_ component: String) async throws -> String {
            var request=BridgeRequest("open")
            request.mainPath=URL(fileURLWithPath: root + "/" + component + "/main.tex").standardizedFileURL.path
            request.isolateEntryOutputs=true
            let project: Project=try await Bridge.required(request)
            return project.mainPath
        }
        let a=try await readPath("A")
        let b=try await readPath("B")
        let c=try await readPath("C")
        let secondary=URL(fileURLWithPath: a).deletingLastPathComponent().appendingPathComponent("extra.tex").path
        let window=FixtureWindow(contentRect: CGRect(x: 0, y: 0, width: 1260, height: 795),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        let delegate=AppDelegate(window:window)
        let aFrame=CGRect(x: 205, y: 85, width: 1147, height: 764)
        let bFrame=CGRect(x: 111, y: 100, width: 800, height: 545)
        delegate.fixtureSeed(a, secondary: secondary, isFullscreen: true, frame: aFrame)
        delegate.fixtureSeed(b, secondary: nil, isFullscreen: false, frame: bFrame)
        window.recordRequests={ [weak window, weak delegate] in
            if let window, let delegate { requests.append(snapshot(delegate,window)) }
        }
        delegate.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification, object:app))
        func open(_ path: String) { delegate.application(app, open: [URL(fileURLWithPath: path)]) }
        func event(_ name: Notification.Name) -> Notification { Notification(name:name,object:window) }
        func retryTriggers() {
            delegate.applicationDidBecomeActive(event(NSApplication.didBecomeActiveNotification))
            delegate.windowDidBecomeKey(event(NSWindow.didBecomeKeyNotification))
            delegate.windowDidEndSheet(event(NSWindow.didEndSheetNotification))
        }
        func record(_ phase: String) {
            var info=snapshot(delegate,window)
            info["phase"]=phase
            info["requestCount"]=requests.count
            info["controls"]=window.contentView.map { all($0).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count } ?? 0
            stages.append(info)
        }

        open(a)
        try await wait("A's saved secondary entry entered the auxiliary gate") {
            FileManager.default.fileExists(atPath:gate+".observed") && delegate.diagnosticReady
        }
        record("A-gate-held")
        let start=DispatchTime.now().uptimeNanoseconds
        let before=heap()
        retryTriggers()
        try await Task.sleep(for:.milliseconds(45))
        #if ORIGINAL
        try expect(requests.count == 1, "Reference did not issue the original early request")
        #else
        try expect(requests.isEmpty, "A requested native full screen before its other entry finished")
        try expect(window.frame == aFrame, "Waiting on the view changed ordinary geometry")
        #endif

        if mode == "race" {
            open(c)
            try await wait("replacement C") { delegate.diagnosticReady && delegate.diagnosticPath == c }
            try Data().write(to: URL(fileURLWithPath:gate+".release"))
            retryTriggers()
            try await Task.sleep(for:.milliseconds(140))
            #if !ORIGINAL
            try expect(requests.isEmpty && !window.projectWindowPlacement.fullscreen,
                       "Fresh C inherited A's unfulfilled fullscreen request")
            try expect(window.frame == aFrame, "Fresh C did not inherit the visible ordinary frame")
            #endif
            record("C-after-A-released")
        } else {
            try Data().write(to: URL(fileURLWithPath:gate+".release"))
            try await wait("final A right tabs plus single request") { delegate.diagnosticRightTabs.contains("extra.tex") && requests.count == 1 }
            window.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            record("A-restored")
            #if ORIGINAL
            try expect(requests[0]["sidebar"] as? Bool == true, "Reference unexpectedly saw the restored sidebar")
            #else
            try expect(requests[0]["sidebar"] as? Bool == false &&
                       abs((requests[0]["split"] as? Double ?? 0)-0.67)<0.001 &&
                       requests[0]["sourceRestored"] as? Bool == true &&
                       (requests[0]["rightTabs"] as? [String])?.contains("extra.tex") == true,
                       "The candidate requested before the actual source, sidebar or auxiliary layout")
            #endif
            retryTriggers()
            try await Task.sleep(for:.milliseconds(50))
            try expect(requests.count == 1 && window.frame == aFrame, "Reentry duplicated the native request or moved the frame")
            delegate.windowWillEnterFullScreen(event(NSWindow.willEnterFullScreenNotification))
            delegate.windowDidEnterFullScreen(event(NSWindow.didEnterFullScreenNotification))
            if mode == "switch" {
                open(b)
                try await wait("explicit ordinary project B requests exit") {
                    delegate.diagnosticPath == b && delegate.diagnosticReady && requests.count == 2
                }
                try expect(requests[1]["fullscreen"] as? Bool == false, "Ordinary B did not request an exit")
                delegate.windowWillExitFullScreen(event(NSWindow.willExitFullScreenNotification))
                delegate.windowDidExitFullScreen(event(NSWindow.didExitFullScreenNotification))
                try await wait("explicit ordinary B reaches the ordinary frame") {
                    window.frame == bFrame && !window.projectWindowPlacement.fullscreen
                }
                retryTriggers()
                try await Task.sleep(for:.milliseconds(45))
                try expect(requests.count == 2, "Returning to a normal project requested full screen again")
                record("B-ordinary")
            }
        }
        try expect(!app.isActive && !window.isVisible, "An isolated window became visible")
        return ["afterGateMS": Double(DispatchTime.now().uptimeNanoseconds-start)/1e6, "netHeapBytes":heap()-before]
    }

    static func heap() -> Int {
        var stats=malloc_statistics_t()
        malloc_zone_statistics(nil,&stats)
        return Int(stats.size_in_use)
    }
    static func all(_ view: NSView) -> [NSView] { [view]+view.subviews.flatMap(all) }
    static func unwrap<T>(_ value:T?,_ message:String) throws ->T {
        guard let value else { throw Failure(errorDescription:message) }
        return value
    }
    static func expect(_ ready:Bool,_ message:String) throws {
        if !ready { throw Failure(errorDescription:message) }
    }
    static func wait(_ name:String,_ ready:()->Bool) async throws {
        let deadline=ContinuousClock.now.advanced(by:.seconds(7))
        while !ready() {
            try expect(ContinuousClock.now < deadline,"Timed out: "+name)
            try await Task.sleep(for:.milliseconds(10))
        }
    }
}
