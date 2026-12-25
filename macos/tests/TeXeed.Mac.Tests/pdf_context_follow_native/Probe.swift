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
        defaults.setVolatileDomain(["live": false, "crop": CommandLine.arguments.contains("--tab-reading")], forName: UserDefaults.argumentDomain)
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
        if CommandLine.arguments.contains("--tab-reading") {
            let checking = CommandLine.arguments.contains("--expect-parity")
            let sourceKey = WorkspaceView.sourceTabKey(file.path)
            let group = try need(workspace.baseTabLayout.group(owning: sourceKey), "Missing source grid")
            if workspace.activeBaseTab(in: group) != file.path {
                try expect(workspace.onPreviewDock?(file.path, .base(group: group, index: nil, split: false)) == true, "Dock PDF")
                delegate.probeShowPDF(file.path)
            }
            let preview = workspace.pdfPreview(in: group)
            try await wait("Load long PDF") { preview.pageCount == 14 && !preview.isHiddenOrHasHiddenAncestor }
            root.layoutSubtreeIfNeeded()
            let pdf = try need(views(preview).compactMap { $0 as? PDFView }.first, "Missing PDFKit")
            delegate.probeOpenChat()
            try await wait("Open real conversation in PDF grid") {
                workspace.activeBaseTab(in: group)?.hasPrefix("texeed://ai/") == true && preview.isHiddenOrHasHiddenAncestor
            }
            let chat = try need(workspace.activeBaseTab(in: group), "Conversation key")
            func selectTab(_ key: String) throws {
                let target = try need(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                    $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor
                }, "Missing tab " + key)
                let action = try need(target.action, "Tab action")
                try expect(app.sendAction(action, to: target.target, from: target), "Select tab")
                root.layoutSubtreeIfNeeded()
                try expect(workspace.activeBaseTab(in: group) == key, "Tab was not activated")
            }
            try selectTab(file.path)
            try await Task.sleep(for: .milliseconds(950))
            var results = [String: Any]()
            for (i, name) in ["ordinary", "hiddenReset", "manualZoom"].enumerated() {
                if i == 2 { preview.setPreviewZoom(automatic: false, ratio: 1.35) }
                preview.jumpToPage(9)
                try await Task.sleep(for: .milliseconds(100))
                let initial = try need(preview.readingState(), "No reading")
                try expect(initial.page == 9, "Could not reach page nine")
                let before = heap(), start = DispatchTime.now().uptimeNanoseconds
                try selectTab(chat)
                try expect(preview.isHiddenOrHasHiddenAncestor, "PDF still in foreground")
                // Reproduce a background reset independently of PDFKit's layout timing.
                if i != 0 { pdf.goToFirstPage(nil) }
                let hidden = preview.readingState()?.page ?? 0
                let t = DispatchTime.now().uptimeNanoseconds
                try selectTab(file.path)
                let dispatch = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
                try await Task.sleep(for: .milliseconds(350))
                let now = try need(preview.readingState(), "Lost reading")
                let error = hypot((now.x ?? -1) - (initial.x ?? -1), (now.y ?? -1) - (initial.y ?? -1))
                let page = try need(pdf.document?.page(at: 8), "Missing page nine")
                let visible = pdf.visiblePages.contains(page)
                let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                let retained = heap() - before
                let controls = views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                results[name] = ["hidden": hidden, "page": now.page, "visible": visible, "delta": error,
                                 "dispatchMS": dispatch, "settledMS": duration, "settledLiveBytes": retained, "visibleControls": controls]
                if checking || i == 0 {
                    try expect(visible && now.page == 9 && error < 0.5 && abs(initial.zoom - now.zoom) < 0.001 &&
                               now.fitWidth == initial.fitWidth, "Lost page, center or zoom: \(initial) → \(now)")
                }
                preview.jumpToPage(11)
                try await Task.sleep(for: .milliseconds(320))
                try expect(preview.visiblePageNumber == 11, "Return overrode later navigation")
            }
            if checking {
                // Re-enter the preview while the draft save and PDFKit layout can still be pending.
                let original = try need(preview.readingState(), "Missing manual reading state")
                let page = try need(pdf.document?.page(at: 10), "Missing page eleven")
                let draft = (1...12).map { "草稿第\($0)行" }.joined(separator:"\n")
                let delays = [0, 16, 40, 80, 320, 16, 0, 30, 16, 80, 40, 0]
                var distances = [Double]()
                for (index, delay) in delays.enumerated() {
                    try selectTab(chat)
                    let editor = try need(views(root).compactMap { $0 as? AIComposer }.first {
                        !$0.isHiddenOrHasHiddenAncestor
                    }, "Missing active AI composer")
                    if index == 0 {
                        try expect(editor.string.isEmpty, "Fixture conversation was not empty")
                        editor.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
                    }
                    try expect(editor.string == draft, "Lost draft on return")
                    if index % 2 == 1 { pdf.goToFirstPage(nil) }
                    if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                    try selectTab(file.path)
                    try await Task.sleep(for: .milliseconds(index == delays.count - 1 ? 650 : 16))
                    let state = try need(preview.readingState(), "Missing reading after quick return")
                    let distance = hypot((state.x ?? -1) - (original.x ?? -1), (state.y ?? -1) - (original.y ?? -1))
                    try expect(state.page == 11 && pdf.visiblePages.contains(page) && distance < 0.5 &&
                               abs(state.zoom - original.zoom) < 0.001 && state.fitWidth == original.fitWidth,
                               "Quick return \(index) lost reading: \(original) → \(state)")
                    distances.append(distance)
                }
                results["rapid"] = ["delaysMS": delays, "centerErrors": distances, "page": original.page,
                                    "zoom": original.zoom, "draftLength": draft.utf16.count]
            }
            return results
        }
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

        if CommandLine.arguments.contains("--bidirectional") {
            let enabled = CommandLine.arguments.contains("--expect-parity")
            func click(_ type: NSEvent.EventType, in target: PDFPreview, at point: PDFPoint) async throws -> (Int, TimeInterval) {
                let view = try need(views(target).compactMap { $0 as? PDFView }.first, "No active PDF")
                let page = try need(view.document?.page(at: point.page - 1), "No SyncTeX page")
                let media = page.bounds(for: .mediaBox)
                let value = NSPoint(x: media.minX + point.x + 0.5, y: media.maxY - point.y - 1)
                view.go(to: NSRect(origin: value, size: NSSize(width: 2, height: 2)), on: page)
                let clickPoint = view.convert(view.convert(value, from: page), to: nil)
                let up: NSEvent.EventType = type == .rightMouseDown ? .rightMouseUp : .leftMouseUp
                let menus = PDFContextProbeCapture.menus
                let start = DispatchTime.now().uptimeNanoseconds
                var paper = 0
                for state in [type, up] {
                    let event = try need(NSEvent.mouseEvent(with: state, location: clickPoint, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 1), "No native pointer event")
                    _ = target.handlePreviewEvent(event)
                    paper += 1
                }
                if type == .rightMouseDown { try await wait("Right click lost normal menu") { PDFContextProbeCapture.menus == menus + 1 } }
                return (paper, elapsed(start))
            }
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            let lineA = try need(lines.firstIndex(where: { $0.contains("BRAVO-THREE-PAGES") }), "Missing page-1 marker") + 1
            let lineB = try need(lines.firstIndex(where: { $0.contains("Bravo third page.") }), "Missing page-3 marker") + 1
            let a = try need(try await delegate.probePoint(file.path, line: lineA), "No first-page SyncTeX")
            let b = try need(try await delegate.probePoint(file.path, line: lineB), "No third-page SyncTeX")
            try expect(a.page == 1 && b.page == 3, "Fixture did not cross pages: line \(lineA) → page \(a.page), line \(lineB) → page \(b.page)")
            let bHit = try need(try await delegate.probeSource(.init(page: b.page, x: b.x + 0.5, y: b.y + 1)), "No inverse from page 3")
            let aHit = try need(try await delegate.probeSource(.init(page: a.page, x: a.x + 0.5, y: a.y + 1)), "No inverse from page 1")
            let editor = workspace.editor
            editor.go(toLine: 3)
            delegate.probeFollowMode(3)
            let heap = liveBytes()
            let begin = DispatchTime.now().uptimeNanoseconds
            let (_, dispatch) = try await click(.leftMouseDown, in: preview, at: b)
            if enabled { try await wait("Left click did not set source caret") { editor.location.line == bHit.line } }
            else { try await Task.sleep(for: .milliseconds(210)); try expect(editor.location.line == 3, "Historical control unexpectedly followed") }
            let leftReady = elapsed(begin)
            let (_, menu) = try await click(.rightMouseDown, in: preview, at: a)
            let caret = enabled ? aHit.line : 3
            if enabled { try await wait("Right click did not set source caret") { editor.location.line == caret } }
            else { try await Task.sleep(for: .milliseconds(210)) }
            try expect(PDFContextProbeCapture.menu?.items.first?.title == "跳转到源码", "Right click lost its existing action")
            let before = editor.viewportLocation.line
            let oldBounds = clip.bounds
            pdf.go(to: lastPaper)
            try await Task.sleep(for: .milliseconds(190))
            try expect(editor.viewportLocation.line == before, "A programmatic PDF change fed back")
            let down = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{F700}", charactersIgnoringModifiers: "\u{F700}", isARepeat: false, keyCode: 126), "No scroll key")
            pdf.keyDown(with: down)
            if enabled { try await wait("PDF scrolling did not change the source viewport") { editor.viewportLocation.line != before } }
            else { try await Task.sleep(for: .milliseconds(210)) }
            let reading = editor.viewportLocation.line
            try expect(editor.location.line == caret && clip.bounds != oldBounds, "PDF scrolling moved the source caret or did not scroll")
            let viewportReady = elapsed(begin)
            let menuBytes = liveBytes() - heap
            try await Task.sleep(for: .milliseconds(410))
            try expect(editor.location.line == caret && editor.viewportLocation.line == reading, "Delayed feedback moved the source")
            let settled = elapsed(begin)
            let settledBytes = liveBytes() - heap
            let controls = visibleControls()

            var wheelVerified = false
            var drag: [String: Any] = [:]
            if enabled {
                let scroll = try need(pdf.documentView?.enclosingScrollView, "Missing PDF scroll view")
                let wheelPoint = window.convertPoint(toScreen: pdf.convert(NSPoint(x: pdf.bounds.midX, y: pdf.bounds.midY), to: nil))
                let raw = try need(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                    wheel1: 95, wheel2: 0, wheel3: 0), "Cannot make native mouse wheel")
                raw.location = NSPoint(x: wheelPoint.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - wheelPoint.y)
                let wheel = try need(NSEvent(cgEvent: raw), "Cannot decode native mouse wheel")
                try expect(wheel.phase.isEmpty && !preview.handlePreviewEvent(wheel), "PDF consumed plain mouse-wheel input")
                let previousViewport = editor.viewportLocation.line
                let previousOrigin = clip.bounds.origin
                scroll.scrollWheel(with: wheel)
                try await wait("Mouse wheel did not scroll source and PDF") {
                    abs(clip.bounds.origin.y - previousOrigin.y) > 1 && editor.viewportLocation.line != previousViewport
                }
                try expect(editor.location.line == caret, "Mouse wheel changed the caret")
                wheelVerified = true

                // Start just inside page 2 so a 40-point pan changes the SyncTeX source page.
                let secondPaper = try need(document.page(at: 1), "No second PDF page")
                let secondBox = clip.convert(pdf.convert(secondPaper.bounds(for: pdf.displayBox), from: secondPaper), from: pdf)
                let thirdBox = clip.convert(pdf.convert(lastPaper.bounds(for: pdf.displayBox), from: lastPaper), from: pdf)
                let boundary = clip.isFlipped ? (secondBox.maxY + thirdBox.minY) / 2 : (secondBox.minY + thirdBox.maxY) / 2
                let sign: CGFloat = clip.isFlipped ? 1 : -1
                let pointsPerUnit = abs(clip.convert(NSSize(width: 1, height: 1), to: nil).height)
                let origin = NSPoint(x: clip.bounds.minX, y: boundary - clip.bounds.height / 2 - sign * 12 / pointsPerUnit)
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
                try expect(preview.readingState()?.page == 2, "Pan did not start on PDF page 2")
                let beforeDrag = clip.bounds.origin
                let startPoint = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY - sign * 55 / pointsPerUnit), to: nil)
                let endPoint = NSPoint(x: startPoint.x, y: startPoint.y + 40)
                let menusBeforeDrag = PDFContextProbeCapture.menus
                for (kind, point) in [(NSEvent.EventType.rightMouseDown, startPoint), (.leftMouseDown, startPoint),
                                      (.leftMouseDragged, endPoint), (.rightMouseUp, endPoint), (.leftMouseUp, endPoint)] {
                    let event = try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 0), "No PDF pan event")
                    NSApp.sendEvent(event)
                }
                let afterDrag = clip.bounds.origin
                let distance = sign * (afterDrag.y - beforeDrag.y) * pointsPerUnit
                try expect(abs(distance - 40) < 1 && preview.readingState()?.page == 3 && pdf.visiblePages.contains(lastPaper),
                           "Pan missed page 3 or moved \(distance) points")
                let center = pdf.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), from: clip)
                let paper = pdf.convert(center, to: lastPaper)
                let media = lastPaper.bounds(for: .mediaBox)
                let expected = try need(try await delegate.probeSource(.init(page: 3, x: paper.x - media.minX,
                    y: media.maxY - paper.y)), "No SyncTeX target at the pan's visible center")
                try await wait("Pan did not follow the source viewport") { abs(editor.viewportLocation.line - expected.line) <= 1 }
                try expect(editor.location.line == caret && PDFContextProbeCapture.menus == menusBeforeDrag,
                           "Pan moved the source caret or opened a context menu")
                drag = ["distancePoints": distance, "visiblePage": 3, "syncTeXLine": expected.line,
                        "sourceViewportLine": editor.viewportLocation.line, "sourceCaretLine": editor.location.line]

                let group = try need(workspace.baseTabLayout.group(owning: WorkspaceView.sourceTabKey(file.path)), "No source grid")
                try expect(workspace.onPreviewDock?(file.path, .base(group: group, index: nil, split: false)) == true, "Could not put both tabs in one grid")
                delegate.probeShowPDF(file.path)
                let together = workspace.pdfPreview(in: group)
                try await wait("Base PDF not mounted") { together.pageCount == 3 && !together.isHiddenOrHasHiddenAncestor }
                try expect(workspace.activeBaseTab(in: group) == file.path && editor.isHiddenOrHasHiddenAncestor, "Fixture source was not hidden")
                _ = try await click(.leftMouseDown, in: together, at: b)
                try expect(workspace.activeBaseTab(in: group) == file.path, "Follow activated the background source")
                let tabKey = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48), "No Ctrl+Tab input")
                window.sendEvent(tabKey)
                try await wait("Hidden source did not pick up reverse caret") { workspace.editor.location.line == bHit.line }
                workspace.editor.onUserInteraction?(nil)
                workspace.editor.go(toLine: lineA)
                try expect(workspace.activeBaseTab(in: group) == WorkspaceView.sourceTabKey(file.path), "Follow activated the background PDF")
                window.sendEvent(tabKey)
                try expect(workspace.activeBaseTab(in: group) == file.path, "Ctrl+Tab did not activate the PDF tab")
                try await wait("Hidden PDF did not pick up forward caret") { together.readingState()?.page == 1 }
                delegate.probeFollowMode(0)
                let last = workspace.editor.location.line
                _ = try await click(.rightMouseDown, in: together, at: b)
                try await Task.sleep(for: .milliseconds(210))
                try expect(workspace.editor.location.line == last, "Off mode followed a right click")
            }
            return ["twoWay": ["dispatchMS": dispatch, "followSettledMS": leftReady, "menuReadyMS": menu,
                    "settledMS": settled, "menuLiveBytes": menuBytes, "settledLiveBytes": settledBytes, "visibleControls": controls,
                    "caret": caret, "viewport": reading, "viewportReadyMS": viewportReady, "sameGridVerified": enabled,
                    "mouseWheelVerified": wheelVerified, "crossPageDrag": drag]]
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
            let export = CommandLine.arguments.contains("--entry-export")
            try expect(native.items.map(\.title) == (export ? ["跳转到源码", "AI 圈点", "导出 PDF…"] : ["跳转到源码", "AI 圈点"]) &&
                native.items.allSatisfy { $0.submenu == nil } &&
                native.items.map(\.isEnabled) == (export ? [!whitespace, true, true] : [!whitespace, true]), "Unexpected command order, nesting or disabled state")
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
