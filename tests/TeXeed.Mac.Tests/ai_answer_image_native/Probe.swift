import AppKit
import PDFKit
import ApplicationServices
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    var permitOrdering = false
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if permitOrdering { super.order(place, relativeTo: otherWin) }
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Fixture: Decodable {
        struct Picture: Decodable {
            let kind: String
            let alternative: String
            let file: String
            let destination: String
            let width: Int
            let height: Int
            let colors: [String]
            let turnId: String
            let segmentId: String
            let offset: Int
            let length: Int
            let quote: String
            let clipboard: String
        }
        let cases: [Picture]
        let draft: String
        let comment: String
    }

    private struct ReaderHost {
        let window: ProbeWindow
        let pane: AIWorkspaceView
        let reader: AIReadingTextView
        let scroll: NSScrollView
        let composer: NSTextView
        let controller: AIWorkspaceController
    }

#if !AI_IMAGE_BASELINE
    private struct Atom {
        let picture: AIReadingPicture
        let range: NSRange
        let image: NSImage?
    }
#endif

    static func main() {
        let app = NSApplication.shared
        let foreground = CommandLine.arguments.contains("--preview-lifecycle")
        let policy: NSApplication.ActivationPolicy = foreground ? .regular : .prohibited
        if app.activationPolicy() != policy {
            _ = app.setActivationPolicy(policy)
        }
        if !foreground && app.activationPolicy() != .prohibited { exit(1) }
        Task {
            do {
                let args = CommandLine.arguments
                let fixture = try JSONDecoder().decode(Fixture.self,
                    from: Data(contentsOf: URL(fileURLWithPath: args[2])))
                if args.count > 5, args[3] == "--status" {
#if AI_IMAGE_BASELINE || AI_ANSWER_PICTURE_FLOW_BASELINE || AI_PICTURE_STATUS_BASELINE
                    throw Failure("This fixture requires a native picture attachment")
#else
                    let width = try require(Int(args[4]), "Missing status fixture width")
                    try await measureStatus(root: args[1], fixture: fixture, width: width, gate: args[5])
#endif
                } else if args.count > 3, args[3] == "--preview" {
#if AI_IMAGE_BASELINE || AI_ANSWER_PICTURE_FLOW_BASELINE
                    throw Failure("This fixture requires the projected answer image")
#else
                    try await measurePreview(root: args[1], sample: fixture.cases[0])
#endif
                } else if foreground {
#if AI_IMAGE_BASELINE || AI_ANSWER_PICTURE_FLOW_BASELINE
                    throw Failure("This fixture requires the projected answer image")
#else
                    try await measureForegroundLifecycle(root: args[1], sample: fixture.cases[0])
#endif
                } else if args.count > 3 {
                    let width = try require(Int(args[3]), "Missing performance window width")
                    try await measure(root: args[1], fixture: fixture, width: width)
                } else {
#if AI_IMAGE_BASELINE || AI_ANSWER_PICTURE_FLOW_BASELINE
                    throw Failure("The baseline is a performance control")
#else
                    try await run(root: args[1], fixture: fixture)
#endif
                }
                exit(0)
            }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func makeHost(root: String, width: Int, foreground: Bool = false) throws -> ReaderHost {
        let frame = foreground ? NSRect(x: 0, y: 0, width: width, height: 690)
            : NSRect(x: -30_000, y: -30_000, width: width, height: 810)
        let window = ProbeWindow(contentRect: frame,
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        if foreground {
            window.title = "TeXeed 图片预览测试"
            window.permitOrdering = true
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
        let host = try require(window.contentView, "Missing offscreen window content")
        let pane = AIWorkspaceView(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "root")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reading surface")
        let scroll = try require(reader.enclosingScrollView, "Missing reading viewport")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "Missing composer")
        return .init(window: window, pane: pane, reader: reader, scroll: scroll, composer: composer, controller: controller)
    }

    private static func measure(root: String, fixture: Fixture, width: Int) async throws {
        let prior = heap()
        let priorPurgeable = heap(in: malloc_default_purgeable_zone())
        let start = ContinuousClock.now
        let host = try makeHost(root: root, width: width)
        func marker(_ index: Int) -> NSRange {
            (host.reader.string as NSString).range(of: "图前\(index + 1)。")
        }
        try await until("visible literal answer and draft") {
            host.pane.layoutSubtreeIfNeeded()
            let first = marker(0)
            return first.location != NSNotFound && host.composer.string == fixture.draft &&
                ((try? glyphBox(first, reader: host.reader).height) ?? 0) > 0
        }
        let first = milliseconds(since: start)
        var images = 0
        for (index, sample) in fixture.cases.enumerated() {
            let range = marker(index)
            try check(range.location != NSNotFound, "Missing picture performance marker")
#if !AI_IMAGE_BASELINE
            if sample.kind != "data" {
                let pending = try require(atom(sample, in: host.reader, pending: true), "Missing performance image token")
                try center(pending.range, reader: host.reader, scroll: host.scroll)
                try await until("visible " + sample.kind + " image") {
                    guard let image = atom(sample, in: host.reader) else { return false }
                    #if AI_ANSWER_PICTURE_FLOW_BASELINE
                    return true
                    #else
                    return pictureControl(image.range, in: host.reader) != nil
                    #endif
                }
                images += 1
                continue
            }
#endif
            try center(range, reader: host.reader, scroll: host.scroll)
        }
        let ready = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(220))
        let visible = views(host.pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        try check(!host.window.isVisible && NSApp.activationPolicy() == .prohibited, "Performance probe ordered a visible window")
        try emit(["width": width, "firstAnswerMilliseconds": first, "readyMilliseconds": ready,
                  "settledMilliseconds": milliseconds(since: start), "settleIntervalMilliseconds": 220,
                  "netLiveHeapBytes": heap() - prior, "visibleControls": visible.filter { $0 is NSControl }.count,
                  "netPurgeableHeapBytes": heap(in: malloc_default_purgeable_zone()) - priorPurgeable,
                  "visibleViews": visible.count, "imagesResolved": images])
        if let report = ProcessInfo.processInfo.environment["TEXEED_PICTURE_HEAP_SNAPSHOT"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
            process.arguments = ["-s", String(ProcessInfo.processInfo.processIdentifier)]
            let file = URL(fileURLWithPath: report)
            try Data().write(to: file)
            let output = try FileHandle(forWritingTo: file)
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            try output.close()
        }
        withExtendedLifetime(host.controller) {}
    }

#if !AI_IMAGE_BASELINE && !AI_ANSWER_PICTURE_FLOW_BASELINE
#if !AI_PICTURE_STATUS_BASELINE
    private static func measureStatus(root: String, fixture: Fixture, width: Int, gate: String) async throws {
        let sample = try require(fixture.cases.last, "Missing held HTTP picture")
        let prior = heap()
        let start = ContinuousClock.now
        let host = try makeHost(root: root, width: max(width, 620))
        host.pane.frame.size.width = CGFloat(width)
        host.pane.autoresizingMask = []
        host.pane.applyTheme(dark: true)
        let reader = host.reader
        let storage = try require(reader.textStorage, "Missing picture reader storage")
        try await until("held picture atom") {
            host.pane.layoutSubtreeIfNeeded()
            return atom(sample, in: reader, pending: true) != nil
        }
        let (pending, placement) = try await awaitValue("loading status is projected in the real reader") { () -> (Atom, AIReadingTextView.PictureStatusPlacement)? in
            guard let current = atom(sample, in: reader, pending: true) else { return nil }
            if let placement = reader.pictureStatusPlacements.first(where: { $0.range == current.range }) {
                return (current, placement)
            }
            let box = try glyphBox(current.range, reader: reader)
            if !reader.visibleRect.contains(CGPoint(x: box.midX, y: box.midY)) {
                try center(current.range, reader: reader, scroll: host.scroll)
            }
            return nil
        }
        let range = pending.range
        let after = (storage.string as NSString).range(of: "图后4。")
        try check(after.location != NSNotFound, "Missing text after picture")

        func geometry(_ placement: AIReadingTextView.PictureStatusPlacement) throws -> [String: Any] {
            let cell = try require(storage.attribute(.attachment, at: range.location, effectiveRange: nil)
                                   as? NSTextAttachment, "Missing status attachment")
            let box = placement.frame
            let manager = try require(reader.layoutManager, "Missing status layout manager")
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = manager.location(forGlyphAt: glyph).y
            let data = NSMutableData()
            let consumer = try require(CGDataConsumer(data: data), "Cannot capture vector status")
            var media = CGRect(x: 0, y: 0, width: CGFloat(width), height: 1200)
            let pdf = try require(CGContext(consumer: consumer, mediaBox: &media, nil), "Cannot open vector capture")
            pdf.beginPDFPage(nil)
            pdf.translateBy(x: 0, y: media.height)
            pdf.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
            placement.cell.drawLabel(in: box.offsetBy(dx: 0, dy: 600 - box.maxY), flipped: true)
            NSGraphicsContext.restoreGraphicsState()
            pdf.endPDFPage()
            pdf.closePDF()
            let lines: [[String: Any]] = PDFDocument(data: data as Data)?.page(at: 0).map { page in
                (page.selection(for: media)?.selectionsByLine() ?? []).map {
                    let rect = $0.bounds(for: page)
                    return ["text": $0.string ?? "", "y": media.height - rect.maxY - 600]
                }
            } ?? []
            return ["imageBacked": cell.image != nil,
                    "box": [box.minX, box.minY, box.width, box.height],
                    "anchorHeight": fragment.height, "anchorBaseline": baseline, "drawnLines": lines,
                    "afterY": try glyphBox(after, reader: reader).minY]
        }
        let held = milliseconds(since: start)
        let pendingGeometry = try geometry(placement)
        try check(!pending.picture.resolved && pendingGeometry["imageBacked"] as? Bool == false,
                  "Held picture used an image for the text")
        let copy = storage.attribute(.texeedPictureText, at: range.location, effectiveRange: nil) as? String
        try check(copy == sample.clipboard, "Status text became part of the picture's source pairing")
        let leading = NSPoint(x: placement.visible.minX + 4, y: placement.visible.minY + 2)
        try check(reader.pictureIndex(at: leading) == range.location, "Projected status is missing its picture target")
        let clip = host.scroll.contentView
        let original = clip.bounds.origin
        var projectionOnly = clip.bounds
        projectionOnly.origin.y = placement.frame.maxY - 45 - projectionOnly.height
        clip.scroll(to: clip.constrainBoundsRect(projectionOnly).origin)
        host.scroll.reflectScrolledClipView(clip)
        try await until("status draws above an offscreen anchor") {
            reader.pictureStatusPlacements.contains {
                $0.range == range && $0.visible.maxY < $0.frame.maxY - 20 && $0.visible.height > 20
            }
        }
        clip.scroll(to: original)
        host.scroll.reflectScrolledClipView(clip)
        let table = try require(views(host.pane).compactMap { $0 as? AIReadingTable }.first, "Missing picture table")
        let tableReader = try require(table.textView as? AIReadingTextView, "Missing nested picture reader")
        let tableAtom = try require(atoms(in: tableReader, pending: true).first, "Missing picture in the table cell")
        let tableBox = try glyphBox(tableAtom.range, reader: tableReader)
        let tableAttachment = tableReader.textStorage?.attribute(.attachment, at: tableAtom.range.location, effectiveRange: nil) as? NSTextAttachment
        let tableStatus = try require(tableAttachment?.attachmentCell as? AIReadingPictureStatusCell, "Table status used an image")
        try check(tableStatus.projectedSize.height == 25 && tableStatus.projectedSize.width < table.documentWidth,
                  "Table status wrapped to the cell width or escaped the cell")
        try Data().write(to: URL(fileURLWithPath: gate))
        let updated = try await awaitValue("failed request updated in the same atom") {
            reader.pictureStatusPlacements.first { pending.picture.resolved && $0.range == range && $0.cell !== placement.cell }
        }
        let ready = milliseconds(since: start)
        let failed = try geometry(updated)
        try check(failed["imageBacked"] as? Bool == false && failed["afterY"] as? CGFloat == pendingGeometry["afterY"] as? CGFloat,
                  "Picture failure changed the following line or used an image for the text")
        try check(updated.frame.maxY == placement.frame.maxY && abs(updated.frame.maxY - placement.frame.minY) > 28.125,
                  "Wrapped status moves its bottom edge or occupies one line")
        try check((pendingGeometry["drawnLines"] as? [[String: Any]])?.last?["text"] is String &&
                  (failed["drawnLines"] as? [[String: Any]])?.last?["text"] is String, "Missing vector text in the capture")
        try check(host.composer.string == fixture.draft, "Picture state replaced the unsent draft")
        let afterScreenY = try glyphBox(after, reader: reader).minY - reader.visibleRect.minY
        host.pane.applyTheme(dark: false)
        let light = try await awaitValue("failed status in the light theme") {
            reader.pictureStatusPlacements.first { $0.range == range && $0.cell !== updated.cell }
        }
        try await Task.sleep(for: .milliseconds(100))
        let lightAfterY = try glyphBox(after, reader: reader).minY - reader.visibleRect.minY
        try check(abs(lightAfterY - afterScreenY) < 0.5 && light.frame.size == updated.frame.size,
                  "Switching themes moved the picture status or the following text")
        try await Task.sleep(for: .milliseconds(220))
        let visible = views(host.pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        try emit(["width": width, "held": pendingGeometry, "failed": failed,
                  "heldMilliseconds": held, "readyMilliseconds": ready, "settledMilliseconds": milliseconds(since: start),
                  "afterScreenY": afterScreenY, "lightAfterScreenY": lightAfterY,
                  "table": ["documentWidth": table.documentWidth, "clipWidth": tableStatus.projectedSize.width,
                            "lineHeight": tableStatus.projectedSize.height, "boxWidth": tableBox.width],
                  "netLiveHeapBytes": heap() - prior, "visibleControls": visible.filter { $0 is NSControl }.count,
                  "visibleViews": visible.count])
        withExtendedLifetime(host.controller) {}
    }
#endif

    private static func measureForegroundLifecycle(root: String, sample: Fixture.Picture) async throws {
        try check(CGPreflightPostEventAccess() && AXIsProcessTrusted(), "Foreground input and Dock access are required")
        let previousApplication = NSWorkspace.shared.frontmostApplication
        let pointer = CGEvent(source: nil)?.location
        let host = try makeHost(root: root, width: 730, foreground: true)
        defer {
            host.window.orderOut(nil)
            if let pointer { CGWarpMouseCursorPosition(pointer) }
            if previousApplication?.processIdentifier != getpid() { previousApplication?.activate() }
            withExtendedLifetime(host.controller) {}
        }
        NSApp.activate(ignoringOtherApps: true)
        try await until("foreground fixture") { host.window.isKeyWindow && NSApp.isActive }
        try await until("picture token in answer") { atom(sample, in: host.reader, pending: true) != nil }
        let pending = try require(atom(sample, in: host.reader, pending: true), "Missing picture token")
        try center(pending.range, reader: host.reader, scroll: host.scroll)
        let trigger = try await awaitValue("visible picture control") { pictureControl(pending.range, in: host.reader) }
        try check(host.window.makeFirstResponder(trigger), "Could not focus the answer picture")
        try await Task.sleep(for: .milliseconds(300))
        let selectedText = (host.reader.string as NSString).range(of: "图后")
        try check(selectedText.location != NSNotFound, "Missing prose to select beside the picture")
        host.reader.setSelectedRange(selectedText)
        let draft = host.composer.string
        let selection = host.reader.selectedRange()
        let clipOffset = host.scroll.contentView.bounds.origin

        func windowIsDrawn(_ window: NSWindow) -> Bool {
            let onscreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
            return onscreen.contains { $0[kCGWindowNumber as String] as? Int == window.windowNumber }
        }

        func dockWindow(titled title: String) -> AXUIElement? {
            guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
            func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
                var result: CFTypeRef?
                return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
            }
            func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
                guard depth < 6 else { return nil }
                if attribute(kAXTitleAttribute, of: element) as? String == title,
                   attribute(kAXRoleAttribute, of: element) as? String == "AXDockItem" { return element }
                let children = attribute(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
                return children.lazy.compactMap { find($0, depth: depth + 1) }.first
            }
            return find(AXUIElementCreateApplication(dock.processIdentifier), depth: 0)
        }

        func click(_ button: NSButton, in window: NSWindow) throws {
            let screen = window.convertPoint(toScreen: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
            let point = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
            CGWarpMouseCursorPosition(point)
            for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = try require(CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
                                               mouseButton: .left), "Could not create a Quartz mouse event")
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.post(tap: .cghidEventTap)
            }
        }

        var stage = "open"
        var stageStart = ContinuousClock.now
        var preview: NSWindow?
        var zoomFocus: NSButton?
        var previewClip: NSClipView?
        var pan: NSPoint?
        var readingOffset: [CGFloat] = []
        var previewScale: NSTextField?
        var records: [[String: Any]] = []
        var events: [String] = []
        var ownerKeyEvents = 0
        var failure: Error?
        host.window.onKeyDown = { event in
            guard event.keyCode == 126 else { return false }
            ownerKeyEvents += 1
            return true
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            if let modal = preview, event.window === modal, let content = modal.contentView {
                let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                let hit = content.hitTest(point)?.accessibilityIdentifier() ?? "unknown"
                events.append("\(event.type.rawValue):\(hit)")
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        func record(_ name: String, _ modal: NSWindow) {
            let key = NSApp.keyWindow === modal ? "preview" : NSApp.keyWindow === host.window ? "owner" : "none"
            records.append(["stage": name, "key": key, "modal": NSApp.modalWindow === modal,
                            "drawn": windowIsDrawn(modal), "miniaturized": modal.isMiniaturized,
                            "previewFocus": (modal.firstResponder as? NSButton)?.title ?? "",
                            "previewScale": previewScale?.stringValue ?? "",
                            "sourceSelection": [host.reader.selectedRange().location, host.reader.selectedRange().length],
                            "previewOffset": readingOffset,
                            "frontmost": NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()])
        }

        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            MainActor.assumeIsolated {
                do {
                    if stageStart.duration(to: .now) > .seconds(6) {
                        if let modal = preview { record("timeout", modal) }
                        throw Failure("Preview lifecycle timed out at \(stage): \(records); mouse events \(events)")
                    }
                    switch stage {
                    case "open":
                        guard stageStart.duration(to: .now) > .milliseconds(250),
                              let modal = NSApp.modalWindow, modal.isKeyWindow, windowIsDrawn(modal) else { return }
                        preview = modal
                        let content = try require(modal.contentView, "No preview client")
                        let buttons = views(content).compactMap { $0 as? NSButton }
                        let toolbar = try previewToolbar(modal)
                        previewScale = toolbarItems(toolbar).compactMap { $0 as? NSTextField }.first
                        try check((modal.firstResponder as? NSButton)?.title == "关闭", "Wrong opening focus")
                        record("open", modal)
                        let actual = try require(buttons.first { $0.title == "100%" }, "Missing actual size command")
                        actual.performClick(nil)
                        let scroller = try require(views(content).compactMap { $0 as? NSScrollView }.first, "Missing preview scroll view")
                        previewClip = scroller.contentView
                        scroller.contentView.scroll(to: NSPoint(x: 40, y: 50))
                        scroller.reflectScrolledClipView(scroller.contentView)
                        pan = scroller.contentView.bounds.origin
                        readingOffset = [pan?.x ?? 0, pan?.y ?? 0]
                        zoomFocus = try require(buttons.first { $0.title == "+" }, "Missing zoom command")
                        try check(modal.makeFirstResponder(zoomFocus), "Could not focus the zoom command")
                        let minimize = try require(buttons.first { $0.accessibilityIdentifier() == "TeXeed.AI.ToolCaption.minimize" },
                                                   "Missing actual minimize control")
                        try click(minimize, in: modal)
                        stage = "minimize"
                    case "minimize":
                        guard let modal = preview, modal.isMiniaturized, !windowIsDrawn(modal) else { return }
                        record("minimized", modal)
                        for down in [true, false] {
                            try require(CGEvent(keyboardEventSource: nil, virtualKey: 126, keyDown: down),
                                        "Could not create the minimized-state keyboard probe").post(tap: .cghidEventTap)
                        }
                        stage = "dock tile"
                    case "dock tile":
                        guard stageStart.duration(to: .now) > .milliseconds(100),
                              let modal = preview, let tile = dockWindow(titled: modal.title) else { return }
                        try check(modal.isMiniaturized && NSApp.modalWindow === modal && ownerKeyEvents == 0,
                                  "Minimized preview: iconic=\(modal.isMiniaturized), modal=\(NSApp.modalWindow === modal), " +
                                  "project received \(ownerKeyEvents) key events")
                        try check(AXUIElementPerformAction(tile, kAXPressAction as CFString) == .success, "Dock refused the minimized window")
                        stage = "restore"
                    case "restore":
                        guard let modal = preview, !modal.isMiniaturized, modal.isKeyWindow, windowIsDrawn(modal), NSApp.isActive else { return }
                        try check(modal.firstResponder === zoomFocus && previewScale?.stringValue == "100%" &&
                                  previewClip?.bounds.origin == pan && pan == NSPoint(x: 40, y: 50),
                                  "Dock restore changed preview focus or the image offset")
                        record("restored", modal)
                        for down in [true, false] {
                            try require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down),
                                        "Could not create the Escape key").post(tap: .cghidEventTap)
                        }
                        stage = "close"
                    default: return
                    }
                    stageStart = .now
                } catch {
                    failure = error
                    timer.invalidate()
                    NSApp.stopModal()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        trigger.performClick(nil)
        timer.invalidate()
        if let failure { throw failure }
        let modal = try require(preview, "Preview never opened in the foreground")
        try await until("owner focus after Escape") {
            host.window.isKeyWindow && host.window.firstResponder === trigger && !windowIsDrawn(modal)
        }
        try check(stage == "close" && NSApp.modalWindow == nil && !modal.isVisible,
                  "Escape left the preview window visible or modal: \(records)")
        try check(records.allSatisfy { ($0["sourceSelection"] as? [Int]) == [selection.location, selection.length] } &&
                  host.reader.selectedRange() == selection && host.composer.string == draft &&
                  host.scroll.contentView.bounds.origin == clipOffset,
                  "Closing changed the answer. Viewport \(clipOffset) → \(host.scroll.contentView.bounds.origin), " +
                  "selection \(selection) → \(host.reader.selectedRange()), draft preserved \(host.composer.string == draft); \(records)")
        record("closed", modal)
        try emit(["stages": records, "mouseEvents": events, "ownerKeyEventsWhileMinimized": ownerKeyEvents,
                  "sourceFocusRestored": true, "sourceStateRetained": true])
    }

    private static func measurePreview(root: String, sample: Fixture.Picture) async throws {
        let host = try makeHost(root: root, width: 620)
        try await until("picture token in answer") {
            host.pane.layoutSubtreeIfNeeded()
            return atom(sample, in: host.reader, pending: true) != nil
        }
        let pending = try require(atom(sample, in: host.reader, pending: true), "Missing picture token")
        try center(pending.range, reader: host.reader, scroll: host.scroll)
        let trigger = try await awaitValue("visible picture control") { pictureControl(pending.range, in: host.reader) }
        let selectedText = (host.reader.string as NSString).range(of: "图后")
        try check(selectedText.location != NSNotFound, "Missing prose to select beside the picture")
        host.reader.setSelectedRange(selectedText)
        _ = host.window.makeFirstResponder(trigger)
        let prior = heap()
        let start = ContinuousClock.now
        var result: Result<[String: Any], Error>?
        // Use the first iteration of the real AppKit modal loop as the ready boundary.
        let timer = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let modal = NSApp.modalWindow else { return }
                result = Result {
                    try check(modal.parent === host.window && modal.sheetParent == nil, "Preview lost modal ownership")
                    let opened = milliseconds(since: start)
                    let geometry = try previewGeometry(modal)
                    let toolbar = try previewToolbar(modal)
                    let keys = toolbarItems(toolbar).flatMap(views).compactMap { $0 as? NSButton }
                    let close = try require(keys.first { $0.title == "关闭" }, "Missing close command")
                    try check(modal.firstResponder === close, "Preview did not activate its close command first")
                    let keyViews = keys.map { command in
                        let next = command.nextKeyView
                        return (next as? NSButton)?.title ?? (next is NSScrollView ? "scroll" : "")
                    }
                    let interactions = ContinuousClock.now
                    try verifyPreview(modal, size: NSSize(width: sample.width, height: sample.height))
                    let interactionTime = milliseconds(since: interactions)
                    let shown = views(try require(modal.contentView, "Missing preview")).filter {
                        !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }
                    let viewTypes = Dictionary(grouping: shown, by: { String(describing: type(of: $0)) }).mapValues(\.count)
                    modal.performClose(nil)
                    return ["openMilliseconds": opened, "interactionMilliseconds": interactionTime,
                            "netLiveHeapBytes": heap() - prior, "visibleViews": shown.count,
                            "visibleControls": shown.filter { $0 is NSControl }.count,
                            "geometry": geometry, "nextKeyViews": keyViews, "visibleTypes": viewTypes]
                }
                if case .failure = result { NSApp.stopModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        trigger.performClick(nil)
        timer.invalidate()
        var report = try require(result, "Preview never entered its modal loop").get()
        try check(NSApp.modalWindow == nil && host.window.firstResponder === trigger, "Closing lost the source control")
        try await Task.sleep(for: .milliseconds(100))
        report["settledMilliseconds"] = milliseconds(since: start)
        report["settledLiveHeapBytes"] = heap() - prior
        report["sourceFocusRestored"] = true
        try emit(report)
        withExtendedLifetime(host.controller) {}
    }

    private static func run(root: String, fixture: Fixture) async throws {
        let setup = try makeHost(root: root, width: 620)
        let window = setup.window
        let reader = setup.reader
        let pane = setup.pane
        let scroll = setup.scroll
        let composer = setup.composer
        let host = try require(window.contentView, "Missing offscreen window content")
        let localWithAlt = fixture.cases[0]
        let localWithoutAlt = fixture.cases[1]
        let inline = fixture.cases[2]
        let http = fixture.cases[3]
        let supported = [localWithAlt, localWithoutAlt, http]
        func locate(_ sample: Fixture.Picture, pending: Bool = false) -> Atom? {
            atom(sample, in: reader, pending: pending)
        }
        var pictureColors: [String: [String]] = [:]
        try await until("loaded fixture turns and draft") {
            supported.allSatisfy { locate($0, pending: true) != nil } && composer.string == fixture.draft
        }
        try check(atoms(in: reader, pending: true).count == 3 && reader.string.contains(inline.quote) &&
                  !reader.string.contains(inline.destination), "A Markdown data URI did not use the Windows text fallback")
        for sample in supported {
            let located = try require(locate(sample, pending: true), "Missing " + sample.kind)
            try center(located.range, reader: reader, scroll: scroll)
            let rendered = try await awaitValue("decoded " + sample.kind + " picture") { locate(sample) }
            let pixels = try require(rendered.image, "Decoded picture has no image")
            let measured = try sampleColors(pixels, width: sample.width, height: sample.height)
            try check(zip(measured, sample.colors).allSatisfy(colorsMatch), "Wrong pixels for \(sample.kind): \(measured)")
            try check(rendered.picture.alternative == sample.alternative, "Wrong alternative for " + sample.kind)
            pictureColors[sample.kind] = measured
        }
        var sizes: [String: [String: [Double]]] = [:]
        var geometry: [String: [String: [Double]]] = [:]
        func horizontal(_ rect: NSRect) -> [Double] { [rect.minX, rect.maxX, rect.width] }
        func resizePane(_ width: Int) {
            // A narrow grid is smaller than AppKit permits a titled window to be.
            pane.autoresizingMask = []
            pane.setFrameSize(NSSize(width: width, height: 810))
            host.layoutSubtreeIfNeeded()
        }
        for width in [620, 430, 513, 323] {
            resizePane(width)
            try await Task.sleep(for: .milliseconds(120))
            var measurements: [String: [Double]] = [:]
            var positions = ["pane": horizontal(pane.convert(pane.bounds, to: nil)),
                             "scroll": horizontal(scroll.convert(scroll.bounds, to: nil)),
                             "clip": horizontal(scroll.contentView.convert(scroll.contentView.bounds, to: nil))]
            for sample in supported {
                let rendered = try require(locate(sample), "Image disappeared during reflow")
                let projection = try projectedBox(rendered.range, reader: reader)
                let size = projection.size
                try check(size.width > 0 && size.height > 0 && size.width <= CGFloat(sample.width) &&
                          abs(size.height * CGFloat(sample.width) / CGFloat(sample.height) - size.width) < 1,
                          "Picture overflowed or stretched at \(width): \(size)")
                measurements[sample.kind] = [Double(size.width), Double(size.height)]
                let box = reader.convert(projection, to: nil)
                positions[sample.kind] = horizontal(box)
                if width == 620 || width == 430 {
                    let expected = min(CGFloat(sample.width), CGFloat(width - 113))
                    try check(abs(box.minX - pane.convert(pane.bounds, to: nil).minX - 56) < 0.5 &&
                              abs(size.width - expected) < 0.5 && abs(box.width - expected) < 0.5,
                              "Picture did not stay in the Windows-aligned answer lane at \(width): \(box); expected \(expected), viewport \(positions), window \(window.frame), text container \(String(describing: reader.textContainer?.size))")
                }
            }
            sizes[String(width)] = measurements
            geometry[String(width)] = positions
        }
        resizePane(430)
        try await Task.sleep(for: .milliseconds(120))
        for sample in [localWithAlt, localWithoutAlt] {
            let wide = try require(sizes["620"]?[sample.kind]?.first, "Missing 620 size")
            let narrow = try require(sizes["430"]?[sample.kind]?.first, "Missing 430 size")
            try check(wide < Double(sample.width) && wide - narrow > 100, "Wide picture did not reflow: \(wide), \(narrow)")
        }
        try check(sizes["620"]?[http.kind] == [144, 112] && sizes["430"]?[http.kind] == [144, 112],
                  "Native-size HTTP picture was enlarged")
        print("Measured decoded PNG quadrants and reading widths: \(pictureColors), \(sizes)")
        print("Pane, clip and image coordinates [left, right, width]: \(geometry)")

        let expectedMenu = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落",
                            "整理这一段", "请 AI 改这一轮", "编辑历史"]
        func locateControl(_ image: Atom) async throws -> AIReadingPictureSurface {
            try center(image.range, reader: reader, scroll: scroll)
            return try await awaitValue("mounted picture control " + image.picture.alternative) {
                pictureControl(image.range, in: reader)
            }
        }
        func menu(for sample: Fixture.Picture) async throws -> NSMenu {
            let image = try require(locate(sample), "Picture missing before right-click")
            let surface = try await locateControl(image)
            let point = reader.convert(NSPoint(x: surface.frame.midX, y: surface.frame.midY), to: nil)
            let hit = reader.pictureIndex(at: reader.convert(point, from: nil))
            let priorY = scroll.contentView.bounds.minY
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            let event = try mouse(at: point, in: window, type: .rightMouseDown)
            let menu = try require(surface.menu(for: event), "Native picture did not build its right-click menu")
            let visible = menu.items.filter { !$0.isHidden }
            let items = visible.filter { !$0.isSeparatorItem }
            let separators = visible.indices.filter { visible[$0].isSeparatorItem }
            try check(items.map(\.title) == expectedMenu && items.allSatisfy(\.isEnabled) && separators == [5],
                      "Picture menu or separators differ: \(items.map(\.title)), \(separators)")
            let shortcut = try require(menu.item(withTitle: "复制所选"), "Missing picture copy command")
            try check(shortcut.keyEquivalent == "c" && shortcut.keyEquivalentModifierMask == .control,
                      "Picture menu lost the Windows copy shortcut label")
            let selected = reader.selectedRange()
            let copy = reader.formattedSelectionForClipboard()
            try check(hit == image.range.location && selected == image.range && copy == sample.clipboard,
                      "Right-click \(sample.kind): hit \(String(describing: hit)), expected \(image.range), selected \(selected), copied \(String(describing: copy)), expected copy \(sample.clipboard.debugDescription)")
            try check(abs(priorY - scroll.contentView.bounds.minY) < 0.5, "Picture menu moved the viewport")
            return menu
        }
        _ = try await menu(for: localWithAlt)
        _ = try await menu(for: localWithoutAlt)

        let picture = try require(locate(localWithAlt), "Missing image for single-click preview")
        let previewControl = try await locateControl(picture)
        let prose = (reader.string as NSString).range(of: "图后")
        try check(prose.location != NSNotFound, "Missing prose selection for the image preview")
        reader.setSelectedRange(prose)
        _ = window.makeFirstResponder(previewControl)
        var result: Result<[Double], Error>?
        let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let modal = NSApp.modalWindow else { return }
                result = Result {
                    try check(modal.parent === window && modal.sheetParent == nil && !window.isKeyWindow &&
                              modal.title == localWithAlt.alternative, "Preview must be the owned active dialog")
                    return try verifyPreview(modal, size: NSSize(width: localWithAlt.width, height: localWithAlt.height))
                }
                if let content = modal.contentView,
                   let close = views(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == "关闭" }) {
                    close.performClick(nil)
                } else { NSApp.stopModal(); result = .failure(Failure("Missing preview close button")) }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        previewControl.performClick(nil)
        timer.invalidate()
        let previewScales = try require(result, "Missing preview dialog").get()
        try await until("preview closure and restored reading focus") {
            NSApp.modalWindow == nil && window.firstResponder === previewControl &&
                reader.selectedRange() == prose
        }

        func invoke(_ name: String, for sample: Fixture.Picture) async throws {
            let native = try await menu(for: sample)
            let item = try require(native.item(withTitle: name), "Missing " + name)
            native.performActionForItem(at: native.index(of: item))
        }
        func notebook() async throws -> AINotebook {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            return try await Bridge.required(request)
        }
        func checkAnchor(_ anchor: AIAnswerAnchor?, against sample: Fixture.Picture) throws {
            let selection = try require(anchor, "Missing persisted picture anchor")
            try check(selection.turnId == sample.turnId && selection.segmentId == sample.segmentId &&
                      selection.offset == sample.offset && selection.length == sample.length &&
                      selection.quote == sample.quote && !selection.revision.isEmpty &&
                      selection.previewKind == "image" && selection.previewSource == sample.alternative &&
                      selection.previewImageUri.flatMap(URL.init(string:))?.path.hasSuffix("/" + sample.file) == true,
                      "Picture anchor did not retain source and rendered identity: \(selection)")
        }
        var annotation: AIAnswerSelection?
        pane.onAnswerAnnotation = { selection, _ in annotation = selection }
        try await invoke("批注到当前会话", for: localWithAlt)
        let source = try require(annotation, "The native annotation action did not produce a selection")
        try check(source.offset == localWithAlt.offset && source.length == localWithAlt.length,
                  "Annotation action did not capture the complete Markdown token")
        var add = BridgeRequest("aiAnnotationAdd")
        add.root = root
        add.conversationId = "root"
        add.text = fixture.comment
        add.annotation = .init(kind: "answer", answer: source)
        let written: AINotebook = try await Bridge.required(add)
        let note = try require(written.conversations.first { $0.id == "root" }?.references.first { $0.text == fixture.comment },
                               "Annotation did not persist through the production bridge")
        try checkAnchor(note.answerAnchor, against: localWithAlt)
        try check(composer.string == fixture.draft, "Annotation replaced the composer draft")
        try await invoke("开辟新会话", for: localWithoutAlt)
        let branch = try await awaitValue("persisted new branch") {
            try await notebook().conversations.first { $0.parentConversationId == "root" }
        }
        try checkAnchor(branch.branchAnchor, against: localWithoutAlt)
        try check(branch.turns.isEmpty && branch.references.contains { $0.protected && $0.selected },
                  "The new branch can discard its unsent image source")
        let back = try await awaitValue("branch return button plus native image") {
            guard locate(localWithoutAlt) != nil else { return nil as NSButton? }
            return views(pane).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        back.performClick(nil)
        try await until("back at original source image in the viewport") {
            guard let original = locate(localWithoutAlt), let box = pictureControl(original.range, in: reader)?.frame else { return false }
            return composer.string == fixture.draft && scroll.documentVisibleRect.contains(NSPoint(x: box.midX, y: box.midY))
        }
        let returned = try require(locate(localWithoutAlt), "Missing source image after navigation")
        let sourceBox = try require(pictureControl(returned.range, in: reader)?.frame, "Missing mounted source image")
        let viewport = scroll.documentVisibleRect
        try check(reader.selectedRange().length == 0, "Returning to an image unexpectedly selected it")
        try check(NSApp.modalWindow == nil && window.childWindows?.contains(where: { $0.title == localWithAlt.alternative }) != true,
                  "The preview remained active or owned after dismissal")
        let report: [String: Any] = ["pixels": pictureColors, "sizesAtWindowWidth": sizes, "geometry": geometry,
                                     "dataFallback": inline.quote,
                                     "menu": expectedMenu, "previewWidths": previewScales, "clipboards":
                                         [localWithAlt.clipboard, localWithoutAlt.clipboard],
                                     "returnedSource": localWithoutAlt.segmentId, "sourceSelectionLength": reader.selectedRange().length,
                                     "sourceCenterDelta": sourceBox.midY - viewport.midY, "sourceFullyVisible": viewport.contains(sourceBox)]
        try emit(report)
        print("PASS AppKit image rendering, fit and resize, Win context commands, whole-picture anchors, preview and return to source")
        withExtendedLifetime(setup.controller) {}
    }
    #endif

    #if !AI_IMAGE_BASELINE
    @discardableResult private static func verifyPreview(_ modal: NSWindow, size: NSSize) throws -> [Double] {
        let content = try require(modal.contentView, "Missing preview contents")
        content.layoutSubtreeIfNeeded()
        let items = toolbarItems(try previewToolbar(modal))
        let scale = try require(items.compactMap { $0 as? NSTextField }.first, "Missing preview scale")
        let labels = items.map { slot in
            slot === scale ? "scale" : views(slot).compactMap { $0 as? NSButton }.first?.title ?? ""
        }
        try check(labels == ["−", "scale", "+", "适应", "100%", "关闭"], "Wrong image preview toolbar: \(labels)")
        try check((modal.firstResponder as? NSButton)?.title == "关闭", "The modal did not focus 关闭 first")
        let requiresTabCycle = items.first is NSButton
        func verifyTabCycle() throws {
            for (modifiers, labels): (NSEvent.ModifierFlags, [String]) in [
                ([], ["−", "+", "适应", "100%", "关闭"]), (.shift, ["100%", "适应", "+", "−", "关闭"])
            ] {
                for label in labels {
                    try key("\t", code: 48, in: modal, modifiers: modifiers)
                    if requiresTabCycle {
                        try check((modal.firstResponder as? NSButton)?.title == label, "Tab did not focus \(label)")
                    }
                }
            }
        }
        try verifyTabCycle()
        let scroll = try require(views(content).compactMap { $0 as? NSScrollView }.first, "Missing preview zoom viewport")
        let image = try require(scroll.documentView?.subviews.compactMap { $0 as? NSImageView }.first, "Missing preview PNG")
        try check(image.frame.width > 0 && image.frame.width < size.width && !scale.stringValue.isEmpty, "Missing initial preview fit")
        let fitted = image.frame.width
        func press(_ title: String) throws {
            let button = try require(views(content).compactMap { $0 as? NSButton }.first { $0.title == title },
                                     "Missing preview control " + title)
            let action = try require(button.action, "Missing preview action " + title)
            try check(NSApp.sendAction(action, to: button.target, from: button), "Could not run preview action " + title)
        }
        try press("100%")
        try check(image.frame.size == size && scroll.hasHorizontalScroller && scroll.hasVerticalScroller &&
                  scroll.horizontalScroller is AIReadingScrollbar && scroll.verticalScroller is AIReadingScrollbar &&
                  image.frame.width > scroll.contentSize.width && image.frame.height > scroll.contentSize.height,
                  "Actual-size image did not overflow independently in both axes")
        try verifyTabCycle()
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 40, y: 50))
        scroll.reflectScrolledClipView(clip)
        try check(clip.bounds.origin == NSPoint(x: 40, y: 50), "The native preview did not pan on both axes")
        try press("−")
        let down = image.frame.width
        try check(down == size.width / 1.25, "Preview minus step differs")
        try key("+", code: 69, in: modal)
        try check(image.frame.width == size.width, "Preview keyboard plus step differs")
        try key("-", code: 78, in: modal)
        try check(image.frame.width == down, "Preview keyboard minus step differs")
        for _ in 0..<20 { try press("+") }
        let maximum = image.frame.width
        try check(maximum == size.width * 8, "Preview maximum scale differs")
        for _ in 0..<30 { try press("−") }
        let minimum = image.frame.width
        try check(minimum == size.width * 0.05, "Preview minimum scale differs")
        try press("适应")
        try check(abs(image.frame.width - fitted) < 2, "Fit did not restore the original downscale")
        return [fitted, down, maximum, minimum]
    }

    private static func previewGeometry(_ modal: NSWindow) throws -> [String: Any] {
        let content = try require(modal.contentView, "Missing preview content")
        content.layoutSubtreeIfNeeded()
        let toolbar = try previewToolbar(modal)
        let items = toolbarItems(toolbar)
        let scroll = try require(views(content).compactMap { $0 as? NSScrollView }.first, "Missing scroll view")
        let picture = try require(scroll.documentView?.subviews.compactMap { $0 as? NSImageView }.first, "Missing preview picture")
        func frame(_ view: NSView) -> [CGFloat] {
            let rect = view.convert(view.bounds, to: nil)
            return [rect.minX, modal.frame.height - rect.maxY, rect.width, rect.height]
        }
        func command(_ label: String) throws -> NSButton {
            try require(items.flatMap(views).compactMap { $0 as? NSButton }.first { $0.title == label },
                        "Missing toolbar command \(label)")
        }
        func stage() -> [String: Any] {
            let clip = scroll.contentView
            let scale = items.compactMap { $0 as? NSTextField }.first?.stringValue ?? ""
            var result: [String: Any] = ["outer": [modal.frame.width, modal.frame.height],
                                         "clip": frame(clip), "picture": frame(picture), "scale": scale,
                                         "offset": [clip.bounds.minX, clip.bounds.minY]]
            if scroll.hasHorizontalScroller, let rail = scroll.horizontalScroller { result["horizontalRail"] = frame(rail) }
            if scroll.hasVerticalScroller, let rail = scroll.verticalScroller { result["verticalRail"] = frame(rail) }
            return result
        }
        func press(_ label: String) throws {
            let button = try command(label)
            let action = try require(button.action, "Missing zoom action")
            try check(NSApp.sendAction(action, to: button.target, from: button), "Missing zoom action")
        }
        var layout: [String: Any] = ["outer": [modal.frame.width, modal.frame.height],
                                     "client": toolbar.superview.map(frame) ?? [], "toolbar": frame(toolbar), "scroll": frame(scroll),
                                     "items": items.map { item in
            if let scale = item as? NSTextField {
                let label = scale.attributedStringValue
                let font = label.length > 0 ? label.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : scale.font
                return ["label": "%", "frame": frame(scale), "fontSize": font?.pointSize ?? 0, "fontName": font?.fontName ?? ""]
            }
            let button = views(item).compactMap { $0 as? NSButton }.first
            return ["label": button?.title ?? "", "frame": button.map(frame) ?? [], "slot": frame(item)]
        }]
        layout["titleBar"] = views(content).filter {
            $0.accessibilityIdentifier().hasPrefix("TeXeed.AI.ToolCaption")
        }.map { ["id": $0.accessibilityIdentifier(), "frame": frame($0)] }
        layout["fit"] = stage()
        try press("+")
        layout["plus"] = stage()
        try press("100%")
        layout["actual"] = stage()
        scroll.contentView.scroll(to: NSPoint(x: 428.35, y: 420.56))
        scroll.reflectScrolledClipView(scroll.contentView)
        layout["panned"] = stage()
        try press("适应")
        layout["fitAgain"] = stage()
        let original = modal.frame
        modal.setFrame(NSRect(origin: original.origin, size: NSSize(width: 600, height: 420)), display: false)
        content.layoutSubtreeIfNeeded()
        layout["smallerFit"] = stage()
        modal.setFrame(NSRect(origin: original.origin, size: NSSize(width: 1180, height: 820)), display: false)
        content.layoutSubtreeIfNeeded()
        layout["largerFit"] = stage()
        modal.setFrame(original, display: false)
        content.layoutSubtreeIfNeeded()
        return layout
    }

    private static func previewToolbar(_ modal: NSWindow) throws -> NSView {
        let content = try require(modal.contentView, "Missing preview contents")
        return try require(views(content).first { $0.accessibilityIdentifier() == "TeXeed.AI.ImagePreview.Toolbar" || $0 is NSStackView },
                           "Missing preview toolbar")
    }

    private static func toolbarItems(_ toolbar: NSView) -> [NSView] {
        (toolbar as? NSStackView)?.arrangedSubviews ?? toolbar.subviews
    }

    private static func atom(_ sample: Fixture.Picture, in reader: AIReadingTextView, pending: Bool = false) -> Atom? {
        atoms(in: reader, pending: pending).first {
            sample.kind == "http" ? $0.picture.url.absoluteString == sample.destination :
                $0.picture.url.path.hasSuffix("/" + sample.file)
        }
    }

    private static func atoms(in reader: NSTextView, pending: Bool = false) -> [Atom] {
        guard let storage = reader.textStorage else { return [] }
        var result: [Atom] = []
        storage.enumerateAttribute(.texeedReadingPicture, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let picture = value as? AIReadingPicture,
                  let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                  pending || (picture.resolved && attachment is AIReadingPictureAttachment) else { return }
            result.append(.init(picture: picture, range: range, image: attachment.image))
        }
        return result
    }

    private static func sampleColors(_ image: NSImage, width: Int, height: Int) throws -> [String] {
        let data = try require(image.tiffRepresentation, "Missing rendered bitmap data")
        let bitmap = try require(NSBitmapImageRep(data: data), "Missing rendered pixels")
        try check(bitmap.pixelsWide == width && bitmap.pixelsHigh == height, "Wrong native picture resolution")
        try check(bitmap.bitsPerSample == 8 && bitmap.samplesPerPixel >= 3, "Unexpected PNG sample layout")
        return [(width / 4, height / 4), (width * 3 / 4, height / 4),
                (width / 4, height * 3 / 4), (width * 3 / 4, height * 3 / 4)].map { x, y in
            var components = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            bitmap.getPixel(&components, atX: x, y: y)
            return components.prefix(3).map { String(format: "%02X", $0) }.joined()
        }
    }

    private static func colorsMatch(_ sample: String, _ expected: String) -> Bool {
        guard let actual = Int(sample, radix: 16), let target = Int(expected, radix: 16) else { return false }
        return [0, 8, 16].allSatisfy { abs(((actual >> $0) & 255) - ((target >> $0) & 255)) <= 2 }
    }

#endif

    private static func heap(in zone: UnsafeMutablePointer<malloc_zone_t>? = nil) -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(zone, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    private static func emit(_ values: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self))
    }

    #if !AI_ANSWER_PICTURE_FLOW_BASELINE && !AI_IMAGE_BASELINE
    private static func pictureControl(_ range: NSRange, in reader: NSTextView) -> AIReadingPictureSurface? {
        reader.subviews.compactMap { $0 as? AIReadingPictureSurface }.first { $0.sourceOffset == range.location }
    }

    private static func projectedBox(_ range: NSRange, reader: NSTextView) throws -> NSRect {
        let manager = try require(reader.layoutManager, "Missing picture layout manager")
        let container = try require(reader.textContainer, "Missing picture container")
        let picture = try require(reader.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? AIReadingPictureAttachment,
                                  "Missing decoded picture")
        manager.ensureLayout(forCharacterRange: range)
        let glyph = manager.glyphIndexForCharacter(at: range.location)
        let position = manager.location(forGlyphAt: glyph)
        return picture.projectedFrame(in: container, at: range.location, line: manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil),
                                      glyph: position, baseline: position.y)
            .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }
    #endif

    private static func glyphBox(_ range: NSRange, reader: NSTextView) throws -> NSRect {
        let manager = try require(reader.layoutManager, "Missing native layout manager")
        let container = try require(reader.textContainer, "Missing native text container")
        manager.ensureLayout(forCharacterRange: range)
        let glyph = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyph, in: container)
            .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }

    private static func center(_ range: NSRange, reader: NSTextView, scroll: NSScrollView) throws {
        let box = try glyphBox(range, reader: reader)
        let clip = scroll.contentView
        var target = clip.bounds
        target.origin.y = box.midY - clip.bounds.height / 2
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func mouse(at point: NSPoint, in window: NSWindow, type: NSEvent.EventType) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1), "Missing local mouse event")
    }

    private static func key(_ character: String, code: UInt16, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: character, charactersIgnoringModifiers: character,
                                                isARepeat: false, keyCode: code), "Missing native key event")
        window.sendEvent(event)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func awaitValue<T>(_ label: String, _ value: () async throws -> T?) async throws -> T {
        for _ in 0..<250 {
            if let result = try await value() { return result }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("Timed out waiting for " + label)
    }

    private static func until(_ label: String, _ ready: () async throws -> Bool) async throws {
        _ = try await awaitValue(label) { try await ready() ? true : nil }
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
