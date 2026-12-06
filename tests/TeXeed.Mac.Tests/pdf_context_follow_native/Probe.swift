import AppKit
import Darwin
import PDFKit

@MainActor enum PDFContextFollowGate {
    static var active = false
    static var targetPage: Int?
    static var continuation: CheckedContinuation<Void, Never>?

    static func capture(_ point: PDFPoint?) async {
        guard active else { return }
        targetPage = point?.page
        await withCheckedContinuation { continuation = $0 }
    }

    static func release() {
        active = false
        continuation?.resume()
        continuation = nil
    }
}

@MainActor enum PDFContextProbeCapture {
    static var menu: NSMenu?
    static var page: Int?
    static var anchor: NSPoint?
    static var menus = 0
    static func record(_ menu: NSMenu, at point: NSPoint, page: Int?) {
        self.page = page
        self.menu = menu
        self.anchor = point
        self.menus += 1
    }
    static func clear() { menu = nil; anchor = nil; page = nil }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited && !app.isActive else { exit(2) }
        Task {
            do {
                let evidence = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let file = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let suite = try need(ProcessInfo.processInfo.environment["TEXEED_KEY_PROBE_DEFAULTS"], "Missing isolated defaults suite")
        let defaults = try need(UserDefaults(suiteName: suite), "Cannot open isolated defaults")
        defaults.setVolatileDomain(["live": false, "crop": false], forName: UserDefaults.argumentDomain)
        let frame = NSRect(x: -30000, y: -30000, width: 1270, height: 760)
        let window = TeXeedWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let root = try need(window.contentView, "Missing workspace content")
        let workspace = try need(views(root).compactMap { $0 as? WorkspaceView }.first, "Missing native workspace")
        delegate.application(app, open: [file])

        func wait(_ message: String, until condition: () -> Bool) async throws {
            let deadline = Date(timeIntervalSinceNow: 12)
            while !condition() {
                try expect(Date() < deadline, message + "; " + delegate.probeState)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await wait("Cannot open the three-page fixture") { delegate.probeReady }
        let menu = try need(app.mainMenu?.items.first { $0.title == "排版" }?.submenu, "Missing compile menu")
        let build = try need(menu.items.first { $0.title == "编译文档" }, "Missing compile action")
        let buildAction = try need(build.action, "Missing native compile selector")
        try expect(app.sendAction(buildAction, to: build.target, from: build), "Compile action did not run")
        try await wait("Cannot compile the PDF fixture") { delegate.probeReady && workspace.baseTabLayout.group(owning: file.path) != nil }
        let tab = try need(views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == file.path }, "Compiled PDF has no native tab")
        let select = try need(tab.action, "Missing native PDF tab action")
        try expect(app.sendAction(select, to: tab.target, from: tab), "Could not activate the compiled PDF tab")
        try expect(workspace.onPreviewDock?(file.path, .edge(.right)) == true, "Could not move PDF to a separate visible pane")
        let preview = try need(workspace.additionalDocks.preview(for: file.path), "Missing docked PDF preview")
        try await wait("Cannot load the three-page PDF in its actual pane") { preview.pageCount == 3 }
        root.layoutSubtreeIfNeeded()
        let pdf = try need(views(preview).compactMap { $0 as? PDFView }.first, "Missing product PDFKit view")
        let document = try need(pdf.document, "Missing compiled PDF")
        let lastPaper = try need(document.page(at: 2), "Fixture lacks page 3")
        let clip = try need(pdf.documentView?.enclosingScrollView?.contentView, "Missing PDF clip")
        let source = try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first, "Missing source editor")
        func page() -> Int {
            guard let current = pdf.currentPage else { return 0 }
            return document.index(for: current) + 1
        }
        func coordinates(_ point: NSPoint) -> [CGFloat] { [point.x, point.y] }
        func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
        func visibleControls() -> Int {
            views(root).filter { view in
                guard view is NSControl, !view.isHiddenOrHasHiddenAncestor else { return false }
                var frame = view.convert(view.bounds, to: root)
                var parent = view.superview
                while let container = parent {
                    frame = frame.intersection(container.convert(container.bounds, to: root))
                    if container === root { break }
                    parent = container.superview
                }
                return !frame.isNull && !frame.isEmpty
            }.count
        }

        func trial(control: Bool, whitespace: Bool) async throws -> [String: Any] {
            delegate.probeStopFollowing()
            workspace.editor.go(toLine: 5, column: 1)
            try expect(window.makeFirstResponder(source), "Could not focus the real source")
            let sourceSelection = source.selectedRange()
            preview.restoreReadingState(.init(page: 3, zoom: 0.62, fitWidth: false, x: nil, y: nil))
            pdf.go(to: lastPaper)
            try await Task.sleep(for: .milliseconds(120))
            root.layoutSubtreeIfNeeded()
            let viewport = pdf.convert(clip.bounds, from: clip)
            var match: NSPoint?
            sample: for xi in 1...9 {
                let x: CGFloat = viewport.minX + viewport.width * CGFloat(xi) / 10.0
                for yi in 2...8 {
                    let y: CGFloat = viewport.minY + viewport.height * CGFloat(yi) / 10.0
                    let point = NSPoint(x: x, y: y)
                    let under = pdf.page(for: point, nearest: false)
                    if whitespace ? under == nil : under === lastPaper {
                        match = point
                        break sample
                    }
                }
            }
            let hit = try need(match, "Could not choose the requested whitespace or paper point")
            let point = pdf.convert(hit, to: nil)
            let clickedPage = pdf.page(for: hit, nearest: false).map { document.index(for: $0) + 1 }
            let atPress = page(), before = clip.bounds.origin, zoom = pdf.scaleFactor
            try expect(atPress == 3 && clickedPage == (whitespace ? nil : 3), "Not positioned on the intended third page")
            PDFContextProbeCapture.clear()
            let menuCount = PDFContextProbeCapture.menus
            PDFContextFollowGate.active = true
            PDFContextFollowGate.targetPage = nil
            defer { PDFContextFollowGate.release() }
            delegate.probeQueueSync()
            let pending = try need(delegate.probeSync, "No pending source sync")
            try await wait("Real SyncTeX did not finish at the gate") { PDFContextFollowGate.continuation != nil }
            try expect(PDFContextFollowGate.targetPage == 1, "SyncTeX target should be page 1")
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? .control : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: -1, clickCount: 1, pressure: 1), "Cannot create AppKit click")
                try expect(event.window === window, "AppKit assigned click to a different window")
                return event
            }
            let down = try mouse(control ? .leftMouseDown : .rightMouseDown)
            let up = try mouse(control ? .leftMouseUp : .rightMouseUp)
            let heapBefore = liveBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            app.sendEvent(down)
            let dispatchMS = elapsed(start)
            let cancelledOnDown = pending.isCancelled
            try expect(PDFContextProbeCapture.menus == menuCount, "Menu opened before release")
            PDFContextFollowGate.release()
            await pending.value
            let followSettledMS = elapsed(start)
            try await Task.sleep(for: .milliseconds(100))
            let afterHeld = clip.bounds.origin
            let pageWhilePressed = page()
            app.sendEvent(up)
            try await wait("PDF menu did not reach the native AppKit presentation") { PDFContextProbeCapture.menus == menuCount + 1 }
            let menuReadyMS = elapsed(start)
            let menuLiveBytes = liveBytes() - heapBefore
            root.layoutSubtreeIfNeeded()
            let controls = visibleControls()
            let native = try need(PDFContextProbeCapture.menu, "No native NSMenu for the click")
            try expect(native.items.map(\.title) == ["跳转到源码", "AI 圈点"] &&
                native.items.allSatisfy { $0.submenu == nil } &&
                native.items.map(\.isEnabled) == [!whitespace, true], "Unexpected command order, nesting or disabled state")
            let menuPage = PDFContextProbeCapture.page
            try expect(menuPage == clickedPage, "The menu changed the page captured when pressed")
            let anchor = try need(PDFContextProbeCapture.anchor, "Lost menu anchor")
            try expect(window.firstResponder === source, "PDF menu took focus from the source")
            try expect(source.selectedRange() == sourceSelection, "PDF menu changed the source selection")
            try expect(pdf.document === document && pdf.scaleFactor == zoom, "PDF menu changed the document or zoom")
            try expect(!window.isVisible && !app.isActive, "The probe surfaced a window")
            if CommandLine.arguments.contains("--expect-parity") {
                try expect(cancelledOnDown && afterHeld == before && pageWhilePressed == 3, "Right press did not retire pending source follow")
            } else {
                try expect(!cancelledOnDown && afterHeld != before && pageWhilePressed == 1, "B107 did not reproduce the expected movement")
            }
            // Observe the same quiet interval on both versions, including the
            // original PDF follow highlight's two-second deferred removal.
            await delegate.probeWaitForPersistence()
            try await Task.sleep(for: .milliseconds(2_050))
            let settledMS = elapsed(start)
            let settledLiveBytes = liveBytes() - heapBefore
            try expect(clip.bounds.origin == afterHeld && page() == pageWhilePressed,
                       "Another deferred action moved this viewport")
            try expect(window.firstResponder === source && source.selectedRange() == sourceSelection,
                       "A deferred action interfered with editor focus")
            let remainingHighlights = document.page(at: 0)?.annotations.filter { !$0.shouldPrint }.count ?? 0
            try expect(remainingHighlights == 0, "The previous PDF follow highlight did not settle")
            return ["type": control ? "Control+click" : "secondary button", "whitespace": whitespace, "before": coordinates(before),
                    "dispatchMS": dispatchMS, "followSettledMS": followSettledMS, "menuReadyMS": menuReadyMS,
                    "settledMS": settledMS, "menuLiveBytes": menuLiveBytes, "settledLiveBytes": settledLiveBytes,
                    "visibleControls": controls, "remainingHighlights": remainingHighlights,
                    "afterHeldSync": coordinates(afterHeld), "pageOnDown": atPress, "pageWhileHeld": pageWhilePressed,
                    "syncTarget": PDFContextFollowGate.targetPage as Any, "syncCancelledOnDown": cancelledOnDown, "zoom": zoom,
                    "menuAnchor": coordinates(anchor), "onPaperPage": clickedPage as Any, "menuLocationPage": menuPage as Any,
                    "menu": native.items.map(\.title), "enabled": native.items.map(\.isEnabled), "sourceFirstResponder": true,
                    "sourceSelection": [sourceSelection.location,sourceSelection.length]]
        }
        let paper = try await trial(control: false, whitespace: false)
        let whitespace = try await trial(control: true, whitespace: true)
        return ["paper": paper, "blank": whitespace, "platform": "isolated NSEvent and native NSMenu; display seam only"]
    }


    static func liveBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(errorDescription: message) }
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
