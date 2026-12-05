import AppKit
import Darwin
import PDFKit

@MainActor enum PDFKeyboardProbeGate {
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
        let historical = CommandLine.arguments.contains("--historical")
        let directionsOnly = CommandLine.arguments.contains("--directions")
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
        try await wait("Cannot compile the PDF fixture") { delegate.probeReady && workspace.preview.pageCount == 3 }

        root.layoutSubtreeIfNeeded()
        let preview = workspace.preview
        let pdf = try need(views(preview).compactMap { $0 as? PDFView }.first, "Missing product PDFKit view")
        let document = try need(pdf.document, "Missing compiled PDF")
        let firstPaper = try need(document.page(at: 0), "No first paper")
        let middlePaper = try need(document.page(at: 1), "No middle paper")
        let lastPaper = try need(document.page(at: document.pageCount - 1), "No last paper")
        let scroll = try need(pdf.documentView?.enclosingScrollView, "Missing PDF scroller")
        let clip = scroll.contentView
        let source = try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first, "Missing source input")
        preview.restoreReadingState(.init(page: 1, zoom: 1.8, fitWidth: false, x: 250, y: 500))
        try await Task.sleep(for: .milliseconds(100))
        let zoom = pdf.scaleFactor
        let initialBounds = clip.bounds
        let left = clip.constrainBoundsRect(initialBounds.offsetBy(dx: -100_000, dy: 0)).minX
        let right = clip.constrainBoundsRect(initialBounds.offsetBy(dx: 100_000, dy: 0)).minX
        let yDirection: CGFloat = clip.isFlipped ? 1 : -1
        let top = clip.constrainBoundsRect(initialBounds.offsetBy(dx: 0, dy: -100_000 * yDirection)).minY
        let bottom = clip.constrainBoundsRect(initialBounds.offsetBy(dx: 0, dy: 100_000 * yDirection)).minY
        let middle = (left + right) / 2
        try expect(right - left > 100 && abs(top - bottom) > 900, "The fixture does not overflow both axes")

        var reportedScrolls = 0
        var requestedNavigation = 0
        var reportedHorizontalScrolls = 0
        let reportScroll = preview.onUserScroll
        preview.onUserScroll = { reportedScrolls += 1; reportScroll?() }
        let reportInteraction = preview.onUserInteraction
        preview.onUserInteraction = { requestedNavigation += 1; reportInteraction?() }
        let persistHorizontal = preview.onHorizontalKeyboardScroll
        preview.onHorizontalKeyboardScroll = { reportedHorizontalScrolls += 1; persistHorizontal?() }

        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                     isARepeat: false, keyCode: code), "No local key event")
        }
        func page() -> Int {
            guard let activeDocument = pdf.document, let current = pdf.currentPage else { return 0 }
            let index = activeDocument.index(for: current)
            return index == NSNotFound ? 0 : index + 1
        }
        func sendPDFKey(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try key(code, characters, modifiers: modifiers)
            try expect(!preview.handlePreviewEvent(event), "Product unexpectedly swallowed key code \(code) before PDFKit")
            pdf.keyDown(with: event)
        }
        func seed(_ x: CGFloat, _ y: CGFloat) {
            clip.scroll(to: NSPoint(x: x, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        func close(_ first: CGFloat, _ second: CGFloat) -> Bool { abs(first - second) < 0.1 }
        func coordinates(_ point: NSPoint) -> [CGFloat] { [point.x, point.y] }

        workspace.editor.go(toLine: 5, column: 1)
        _ = window.makeFirstResponder(source)
        let sourcePageDown = try key(121, "\u{f72d}")
        try expect(!preview.handlePreviewEvent(sourcePageDown), "PDF intercepted Page Down from ordinary source focus")
        source.keyDown(with: sourcePageDown)
        try expect(window.firstResponder === source && !delegate.probeManualRead && reportedScrolls == 0 && requestedNavigation == 0,
                   "Ordinary source Page Down changed PDF reading ownership")

        if directionsOnly {
            func physicalDisplacement(from point: NSPoint) -> NSPoint {
                let origin = pdf.convert(point, from: clip)
                let current = pdf.convert(clip.bounds.origin, from: clip)
                return NSPoint(x: current.x - origin.x, y: pdf.isFlipped ? current.y - origin.y : origin.y - current.y)
            }
            let keys: [(name: String, code: UInt16, character: String, horizontal: Bool, trailing: Bool, fullPage: Bool)] = [
                ("Left", 123, "\u{f702}", true, false, false), ("Right", 124, "\u{f703}", true, true, false),
                ("Up", 126, "\u{f700}", false, false, false), ("Down", 125, "\u{f701}", false, true, false),
                ("Page Up", 116, "\u{f72c}", false, false, true), ("Page Down", 121, "\u{f72d}", false, true, true)
            ]
            var geometries: [[String: Any]] = []
            for geometry in [(height: CGFloat(700), zoom: 1.25), (height: CGFloat(960), zoom: 1.8)] {
                delegate.probeStopFollowing()
                window.setContentSize(NSSize(width: frame.width, height: geometry.height))
                root.layoutSubtreeIfNeeded()
                preview.restoreReadingState(.init(page: 2, zoom: geometry.zoom, fitWidth: false, x: 260, y: 420))
                try await Task.sleep(for: .milliseconds(100))
                root.layoutSubtreeIfNeeded()
                try expect(window.makeFirstResponder(pdf), "Could not focus the resized PDF")
                let scale = pdf.scaleFactor
                let viewport = pdf.convert(clip.bounds, from: clip).size
                let beforeHeap = heap()
                let started = ProcessInfo.processInfo.systemUptime
                var dispatchMS = 0.0
                var samples: [[String: Any]] = []
                for step in keys {
                    delegate.probeStopFollowing()
                    pdf.go(to: middlePaper)
                    let paper = middlePaper.bounds(for: pdf.displayBox)
                    let fraction: CGFloat = step.fullPage ? (step.trailing ? 0.25 : 0.75) : 0.5
                    let center = clip.convert(pdf.convert(NSPoint(x: paper.midX, y: paper.minY + paper.height * fraction), from: middlePaper), from: pdf)
                    let origin = NSPoint(x: center.x - clip.bounds.width / 2, y: center.y - clip.bounds.height / 2)
                    seed(origin.x, origin.y)
                    let before = clip.bounds.origin
                    let priorVertical = reportedScrolls
                    let priorHorizontal = reportedHorizontalScrolls
                    let priorRequests = requestedNavigation
                    let eventStart = ProcessInfo.processInfo.systemUptime
                    try sendPDFKey(step.code, step.character)
                    dispatchMS += (ProcessInfo.processInfo.systemUptime - eventStart) * 1000
                    let delta = physicalDisplacement(from: before)
                    let expected = (step.trailing ? 1.0 : -1.0) * (step.fullPage ? viewport.height : 16)
                    let seenPage = page()
                    if !historical {
                        try expect(close(step.horizontal ? delta.y : delta.x, 0) &&
                                   abs((step.horizontal ? delta.x : delta.y) - expected) < 0.75,
                                   "\(step.name) moved by \(delta) for viewport \(viewport); expected \(expected) on one axis")
                        let intendedPage = step.fullPage ? (step.trailing ? 3 : 1) : 2
                        try expect(seenPage == intendedPage, "\(step.name) showed page \(seenPage), expected \(intendedPage)")
                        try expect(requestedNavigation - priorRequests == 1 &&
                                   reportedScrolls - priorVertical == (step.horizontal ? 0 : 1) &&
                                   reportedHorizontalScrolls - priorHorizontal == (step.horizontal ? 1 : 0) &&
                                   delegate.probeManualRead == !step.horizontal,
                                   "\(step.name) claimed the wrong reading ownership")
                    }
                    try expect(pdf.document === document && pdf.scaleFactor == scale, "\(step.name) changed the document or zoom")
                    samples.append(["key": step.name, "viewportDelta": coordinates(delta), "page": seenPage,
                                    "manualReading": delegate.probeManualRead, "requests": requestedNavigation - priorRequests,
                                    "scrolls": reportedScrolls - priorVertical, "horizontalSaves": reportedHorizontalScrolls - priorHorizontal])
                }
                await delegate.probeWaitForPersistence()
                try await Task.sleep(for: .milliseconds(60))
                let controls = views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
                geometries.append(["viewport": [viewport.width, viewport.height], "zoom": scale, "positions": samples,
                                   "dispatchMS": dispatchMS, "settledMS": (ProcessInfo.processInfo.systemUptime - started) * 1000,
                                   "liveBytesChanged": heap() - beforeHeap, "visibleControls": controls])
            }

            var keyboardFlagsVerified = false
            if !historical {
                pdf.go(to: middlePaper)
                let paper = middlePaper.bounds(for: pdf.displayBox)
                let center = clip.convert(pdf.convert(NSPoint(x: paper.midX, y: paper.midY), from: middlePaper), from: pdf)
                let target = NSPoint(x: center.x - clip.bounds.width / 2, y: center.y - clip.bounds.height / 2)
                for arrow in keys where !arrow.fullPage {
                    seed(target.x, target.y)
                    let before = clip.bounds.origin
                    try sendPDFKey(arrow.code, arrow.character, modifiers: [.function, .numericPad])
                    let delta = physicalDisplacement(from: before)
                    let expected = arrow.trailing ? 16.0 : -16.0
                    try expect(abs((arrow.horizontal ? delta.x : delta.y) - expected) < 0.75 &&
                               close(arrow.horizontal ? delta.y : delta.x, 0), "Keyboard flags changed the logical \(arrow.name) action")
                }
                seed(target.x, target.y)
                let before = clip.bounds.origin
                try sendPDFKey(125, "\u{f72d}", modifiers: [.function])
                let delta = physicalDisplacement(from: before)
                try expect(close(delta.x, 0) && abs(delta.y - pdf.convert(clip.bounds, from: clip).height) < 0.75,
                           "AppKit Fn+Down did not use its translated Page Down action")
                keyboardFlagsVerified = true
            }

            delegate.probeStopFollowing()
            workspace.editor.go(toLine: 5, column: 1)
            pdf.go(to: firstPaper)
            let bounds = clip.bounds
            let firstX = clip.constrainBoundsRect(bounds.offsetBy(dx: -100_000, dy: 0)).minX
            let lastX = clip.constrainBoundsRect(bounds.offsetBy(dx: 100_000, dy: 0)).minX
            seed((firstX + lastX) / 2, bounds.minY)
            let visible = pdf.convert(clip.bounds, from: clip).size
            let delta = -16 * clip.bounds.width / visible.width
            try expect(clip.constrainBoundsRect(clip.bounds.offsetBy(dx: delta, dy: 0)).minX < clip.bounds.minX - 0.01,
                       "No horizontal space to test the held request")
            PDFKeyboardProbeGate.active = true
            PDFKeyboardProbeGate.targetPage = nil
            defer { PDFKeyboardProbeGate.release() }
            delegate.probeQueueSync()
            let pending = try need(delegate.probeSync, "Missing horizontal-arrow SyncTeX task")
            try await wait("SyncTeX did not enter the hold with its real result") { PDFKeyboardProbeGate.continuation != nil }
            try expect(PDFKeyboardProbeGate.targetPage == 1 && window.makeFirstResponder(pdf), "No real held SyncTeX result or focus")
            let before = clip.bounds.origin
            let priorScrolls = reportedScrolls
            let priorHorizontalScrolls = reportedHorizontalScrolls
            try sendPDFKey(123, "\u{f702}")
            let afterKey = clip.bounds.origin
            let cancelled = pending.isCancelled
            let manual = delegate.probeManualRead
            PDFKeyboardProbeGate.release()
            await pending.value
            await delegate.probeWaitForPersistence()
            if !historical {
                try expect(abs(physicalDisplacement(from: before).x + 16) < 0.75 && afterKey == clip.bounds.origin &&
                           cancelled && !manual && reportedScrolls == priorScrolls && reportedHorizontalScrolls == priorHorizontalScrolls + 1,
                           "Horizontal key failed to save its position and cancel SyncTeX without claiming vertical reading")
            }
            let limit = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -100_000, dy: 0)).minX
            seed(limit, clip.bounds.minY)
            let atLimit = clip.bounds.origin
            let limitScrolls = reportedHorizontalScrolls
            let limitRequests = requestedNavigation
            try sendPDFKey(123, "\u{f702}")
            let boundaryPreserved = close(clip.bounds.minX, atLimit.x) && close(clip.bounds.minY, atLimit.y) &&
                reportedHorizontalScrolls == limitScrolls
            if !historical {
                try expect(boundaryPreserved && requestedNavigation == limitRequests + 1,
                           "Left at the limit moved or saved the same viewport again")
            }
            pdf.go(to: firstPaper)
            let direction: CGFloat = clip.isFlipped ? 1 : -1
            let nearTop = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -100_000 * direction)).minY
            let shortStep = clip.bounds.height * 23 / visible.height
            seed((firstX + lastX) / 2, nearTop + shortStep * direction)
            let beforePageUp = clip.bounds.origin
            try sendPDFKey(116, "\u{f72c}")
            let partialPageDelta = physicalDisplacement(from: beforePageUp)
            if !historical {
                try expect(close(partialPageDelta.x, 0) && abs(partialPageDelta.y + 23) < 0.75 && close(clip.bounds.minY, nearTop),
                           "Page Up with less than one viewport left did not clamp at the top")
            }
            try expect(!window.isVisible && !app.isActive, "A direction test surfaced the hidden window")
            return ["geometries": geometries, "horizontalHeldSyncCancelled": cancelled, "horizontalDidNotClaimReading": !manual,
                    "sourceFocusPreserved": true, "boundaryPreserved": boundaryPreserved, "keyboardFlagsVerified": keyboardFlagsVerified,
                    "partialPageUpViewportDelta": coordinates(partialPageDelta)]
        }

        func holdTrial(name: String, modifiers: NSEvent.ModifierFlags, seedX: CGFloat, expectedX: CGFloat,
                       expectedY: CGFloat, expectedPage: Int, moved: Bool) async throws -> [String: Any] {
            delegate.probeStopFollowing()
            workspace.editor.go(toLine: 5, column: 1)
            pdf.go(to: firstPaper)
            seed(seedX, top)
            PDFKeyboardProbeGate.active = true
            PDFKeyboardProbeGate.targetPage = nil
            defer { PDFKeyboardProbeGate.release() }
            delegate.probeQueueSync()
            let pending = try need(delegate.probeSync, "Automatic source SyncTeX did not queue")
            try await wait("SyncTeX did not enter the hold with its real result") { PDFKeyboardProbeGate.continuation != nil }
            try expect(PDFKeyboardProbeGate.targetPage == 1, "Actual SyncTeX result did not target page 1")
            try expect(window.makeFirstResponder(pdf) && window.firstResponder === pdf, "PDF reader did not get keyboard focus")
            let before = clip.bounds.origin
            let beforeScrolls = reportedScrolls
            let beforeRequests = requestedNavigation
            let beforeHeap = heap()
            let started = ProcessInfo.processInfo.systemUptime
            try sendPDFKey(119, "\u{f72b}", modifiers: modifiers)
            let dispatch = (ProcessInfo.processInfo.systemUptime - started) * 1000
            let afterKey = clip.bounds.origin
            let pageAfterKey = page()
            let cancelledAfterKey = pending.isCancelled
            let manualAfterKey = delegate.probeManualRead
            let scrollsAfterKey = reportedScrolls - beforeScrolls
            let requestsAfterKey = requestedNavigation - beforeRequests
            PDFKeyboardProbeGate.release()
            await pending.value
            await delegate.probeWaitForPersistence()
            try await Task.sleep(for: .milliseconds(60))
            let afterRelease = clip.bounds.origin
            let settled = (ProcessInfo.processInfo.systemUptime - started) * 1000
            let pageAfterRelease = page()
            let controls = views(root).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !root.bounds.intersection($0.convert($0.bounds, to: root)).isEmpty
            }.count
            try expect(pdf.document === document && pdf.scaleFactor == zoom, "\(name) changed the rendered document or zoom")
            if !historical {
                try expect(close(afterKey.x, expectedX) && close(afterKey.y, expectedY) && pageAfterKey == expectedPage,
                           "\(name) used the wrong edge: \(before) → \(afterKey), expected \(expectedX), \(expectedY), page \(pageAfterKey)")
                try expect(cancelledAfterKey && afterRelease == afterKey && pageAfterRelease == expectedPage,
                           "\(name) lost the position after releasing the held SyncTeX result")
                try expect(requestsAfterKey == 1 && scrollsAfterKey == (moved ? 1 : 0) && manualAfterKey == moved,
                           "\(name) announced the wrong reading signals: request \(requestsAfterKey), scroll \(scrollsAfterKey), manual \(manualAfterKey)")
            }
            return ["before": coordinates(before), "afterKey": coordinates(afterKey), "afterRelease": coordinates(afterRelease),
                    "pageAfterKey": pageAfterKey, "pageAfterRelease": pageAfterRelease, "syncTeXTargetPage": 1,
                    "cancelledWhileHeld": cancelledAfterKey, "manualReadingAfterKey": manualAfterKey,
                    "requests": requestsAfterKey, "scrolls": scrollsAfterKey, "zoom": zoom,
                    "dispatchMS": dispatch, "settledMS": settled, "liveBytesChanged": heap() - beforeHeap, "visibleControls": controls]
        }

        let plainEnd = try await holdTrial(name: "End", modifiers: [], seedX: middle, expectedX: right,
                                           expectedY: top, expectedPage: 1, moved: true)
        let controlEnd = try await holdTrial(name: "Control+End", modifiers: .control, seedX: middle, expectedX: middle,
                                             expectedY: bottom, expectedPage: 3, moved: true)
        let repeatedEnd = try await holdTrial(name: "End at the right edge", modifiers: [], seedX: right, expectedX: right,
                                              expectedY: top, expectedPage: 1, moved: false)

        delegate.probeStopFollowing()
        try expect(window.firstResponder === pdf, "PDF reader lost focus after the chord trials")
        pdf.go(to: lastPaper)
        seed(right, bottom)
        try sendPDFKey(115, "\u{f729}")
        let afterHome = clip.bounds.origin
        let pageAfterHome = page()
        try sendPDFKey(115, "\u{f729}", modifiers: [.control])
        let afterControlHome = clip.bounds.origin
        let pageAfterControlHome = page()
        if !historical {
            try expect(close(afterHome.x, left) && close(afterHome.y, bottom) && pageAfterHome == 3,
                       "Home moved vertically or missed the left edge")
            try expect(close(afterControlHome.x, left) && close(afterControlHome.y, top) && pageAfterControlHome == 1,
                       "Control+Home changed the horizontal origin or missed the top")
        }

        var nativeKeys: [[String: Any]] = []
        func verifyMovement(_ title: String, _ code: UInt16, _ characters: String, positive: Bool) throws {
            let before = clip.bounds.origin
            let callbacks = reportedScrolls
            try sendPDFKey(code, characters)
            let delta = (clip.bounds.minY - before.y) * yDirection
            let viewportDelta = abs(pdf.convert(NSPoint(x: 0, y: delta), from: clip).y - pdf.convert(.zero, from: clip).y)
            try expect(close(clip.bounds.minX, before.x) && delta * (positive ? 1 : -1) > 1,
                       "Native \(title) failed to move in its normal direction")
            try expect(reportedScrolls - callbacks == 1, "Unexpected number of reading motions for \(title)")
            nativeKeys.append(["key": title, "clipDeltaY": delta, "viewportDistancePoints": viewportDelta,
                               "readingCallbacks": reportedScrolls - callbacks])
        }
        seed(middle, top)
        try verifyMovement("Down", 125, "\u{f701}", positive: true)
        try verifyMovement("Page Down", 121, "\u{f72d}", positive: true)
        try verifyMovement("Page Up", 116, "\u{f72c}", positive: false)
        try verifyMovement("Up", 126, "\u{f700}", positive: false)

        var fnFallbackVerified = false
        if !historical {
            let before = clip.bounds.origin
            try sendPDFKey(124, "\u{f72b}", modifiers: [.function])
            try expect(close(clip.bounds.minX, right) && close(clip.bounds.minY, before.y), "Translated Fn+Right missed the right edge")
            try sendPDFKey(123, "\u{f729}", modifiers: [.function, .control])
            try expect(close(clip.bounds.minX, right) && close(clip.bounds.minY, top), "Translated Control+Fn+Left did not preserve x")
            fnFallbackVerified = true
        }
        let priorScrolls = reportedScrolls
        let priorRequests = requestedNavigation
        try sendPDFKey(119, "\u{f72b}", modifiers: .command)
        try expect(reportedScrolls == priorScrolls && requestedNavigation == priorRequests, "A Command-modified key claimed PDF reading")
        let field = NSTextView(frame: NSRect(x: 2, y: 2, width: 100, height: 30))
        pdf.addSubview(field)
        try expect(window.makeFirstResponder(field), "Cannot focus an embedded text field")
        try sendPDFKey(115, "\u{f729}")
        try expect(reportedScrolls == priorScrolls && requestedNavigation == priorRequests && window.firstResponder === field,
                   "Embedded text focus claimed PDF reading")
        field.removeFromSuperview()
        try expect(!window.isVisible && !app.isActive, "A reading interaction surfaced the test window")
        try expect(pdf.document === document && pdf.scaleFactor == zoom, "Keyboard tests changed the document or zoom")
        return ["plainEnd": plainEnd, "controlEnd": controlEnd, "repeatedEnd": repeatedEnd,
                "plainHome": ["origin": coordinates(afterHome), "page": pageAfterHome],
                "controlHome": ["origin": coordinates(afterControlHome), "page": pageAfterControlHome],
                "horizontalLimits": [left, right], "verticalLimits": [top, bottom],
                "nativeKeys": nativeKeys, "unchangedDocumentAndZoom": true,
                "sourcePageDownIgnored": true, "modifierIgnored": true, "embeddedFieldIgnored": true,
                "fnFallbackVerified": fnFallbackVerified]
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
