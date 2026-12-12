import AppKit
import Darwin
import PDFKit

@MainActor private final class PDFPinWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class PDFMenuTrackingTrace {
    var menus: [(menu: NSMenu, started: ContinuousClock.Instant)] = []
}

@main @MainActor private enum PDFPinProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await (CommandLine.arguments.contains("--marking-menu") ? markingMenus() : run())
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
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
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let paths = ["a", "b"].map { root.appendingPathComponent("\($0).tex").path }
        let notes = ["甲区原稿", "乙区原稿"]
        let draft = "保留主草稿"
        let baseline = CommandLine.arguments.contains("--baseline")
        let cold = CommandLine.arguments.contains("--cold")
        let keyboard = CommandLine.arguments.contains("--keyboard")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = PDFPinWindow(contentRect: NSRect(x: -4200, y: 50, width: 1380, height: keyboard ? 1300 : 920),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.openPDFPinFixture(paths[0])
        window.orderBack(nil)
        let state = delegate.pdfPinFixtureState
        try await wait("fixture A") { !state.opening && state.mainPath == paths[0] }
        state.open(paths[1])
        try await wait("fixture B") { !state.opening && state.mainPath == paths[1] }
        let initial = try await book(root)
        delegate.showPDFPinFixture(paths, notebook: cold ? nil : initial)
        if keyboard { window.setContentSize(NSSize(width: 1380, height: 1300)) }
        let host = try require(window.contentView, "missing main workspace")
        let previews = try paths.map { try require(delegate.pdfPinFixturePreview($0), "missing fixture preview") }
        let viewers = try previews.map { try require($0.subviews.compactMap { $0 as? PDFView }.first, "missing PDFKit view") }
        try await wait("both loaded PDFKit documents") { previews.allSatisfy { $0.pageCount == 3 && !$0.isHiddenOrHasHiddenAncestor } }
        let composer = views(host).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" && !$0.isHiddenOrHasHiddenAncestor }
        let references = try require(initial.conversations.first?.references, "fixture references missing")
        try check(references.map(\.text) == notes && references.map { $0.pdfBlocks.count } == [1, 1],
                  "fixture annotations were not loaded from persistence")
        try check(cold ? composer == nil : composer?.string == draft, "unexpected AI pane or draft before opening a pin")
        let ids = references.map(\.id)
        let points = [NSPoint(x: 75, y: 710), NSPoint(x: 220, y: 635)]
        var observations: [[String: Any]] = []

        func pin(_ id: String, in preview: PDFPreview) -> NSButton? {
            views(preview).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.AIPDFAnnotation.\(id)" &&
                !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }
        }

        func frame(_ rect: NSRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height] }

        func record(_ phase: String, firstRegionVisible: Bool? = nil) throws {
            host.layoutSubtreeIfNeeded()
            var row: [[String: Any]] = []
            for (index, preview) in previews.enumerated() {
                let viewer = viewers[index]
                let page = try require(viewer.document?.page(at: 0), "missing first page")
                let pagePoint = preview.convert(viewer.convert(points[index], from: page), from: viewer)
                let hit = preview.hitTest(preview.convert(pagePoint, to: preview.superview))
                let local = pin(ids[index], in: preview)
                let foreign = pin(ids[1 - index], in: preview)
                var entry: [String: Any] = [
                    "page": preview.currentPageNumber ?? 0, "zoom": preview.previewZoom,
                    "viewport": frame(viewer.frame), "sourcePoint": [pagePoint.x, pagePoint.y],
                    "pagePointHit": hit.map { String(describing: type(of: $0)) } ?? "none",
                    "ownPin": local != nil, "foreignPin": foreign != nil
                ]
                if let local {
                    let box = preview.convert(local.bounds, from: local)
                    entry["pin"] = frame(box)
                    let drawn = preview.convert(local.visibleRect, from: local).intersection(viewer.frame)
                    entry["visiblePin"] = frame(drawn)
                    let hitAtPin = preview.hitTest(preview.convert(NSPoint(x: drawn.midX, y: drawn.midY), to: preview.superview))
                    try check(hitAtPin === local, "numbered pin failed hit test")
                    try check(local.title == String(index + 1), "unexpected PDF pin number")
                }
                if baseline || preview.currentPageNumber != 1 || (index == 0 && firstRegionVisible == false) {
                    try check(local == nil, "unexpected PDF pending pin")
                } else {
                    try check(local != nil, "missing PDF pending pin: \(phase), preview \(index), \(entry)")
                }
                try check(foreign == nil, "marker leaked into a different PDF preview")
                row.append(entry)
            }
            observations.append(["phase": phase, "previews": row])
        }

        for (index, preview) in previews.enumerated() {
            preview.setPreviewZoom(automatic: false, ratio: 0.7)
            preview.restoreReadingState(.init(page: 1, zoom: Double(viewers[index].scaleFactor),
                                              fitWidth: false, x: points[index].x, y: points[index].y))
        }
        try await Task.sleep(for: .milliseconds(300))
        for (index, viewer) in viewers.enumerated() {
            guard let page = viewer.document?.page(at: 0), let scroll = viewer.documentView?.enclosingScrollView else { continue }
            let clip = scroll.contentView
            let point = clip.convert(viewer.convert(points[index], from: page), from: viewer)
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: point.x - clip.bounds.midX,
                                                                           dy: point.y - clip.bounds.midY)).origin)
            scroll.reflectScrolledClipView(clip)
        }
        try await Task.sleep(for: .milliseconds(100))
        try check(previews.allSatisfy { abs($0.previewZoom - 0.7) < 0.000_001 }, "incorrect initial PDF zoom")
        try record("at-original-pages")
        if CommandLine.arguments.contains("--target") {
            delegate.openPDFTargetPair(initial.activeConversationId)
            let pdf = previews[0], viewer = viewers[0]
            try await wait("both PDF annotation destinations") {
                pdf.annotationDestinations?().map(\.id) == [initial.activeConversationId, "target"]
            }
            let active = delegate.selectedPDFConversationKey
            try check(active == initial.activeConversationId, "original conversation not visible")
            let page = try require(viewer.document?.page(at:0), "first PDF page")
            let closing = CommandLine.arguments.contains("--close-target")
            viewer.currentSelection = closing ? nil : page.selection(for: NSRange(location: 0, length: 6))
            let menu = pdf.contextMenu(at: viewer.convert(viewer.convert(points[0], from:page),to:nil))
            let index = try require(menu.items.firstIndex { ($0 as? AIAnnotationMenuItem)?.conversationID == "target" }, "PDF target item")
            menu.performActionForItem(at:index)
            if closing {
                try check(pdf.pdfPinFixtureIsMarking, "PDF not armed")
                delegate.closeProbeTarget()
                let doc = try require(viewer.documentView, "PDF document")
                let box = CGRect(origin:points[0],size:CGSize(width:40,height:18))
                pdf.finishProbeRegion(doc.convert(viewer.convert(box, from:page),from:viewer))
                try await wait("PDF closed target") { delegate.probeStatus == "批注目标会话已关闭。" }
                try check(pdf.pdfPinFixtureIsMarking && input() == nil, "PDF should stay armed")
                return ["closedTarget":true, "stillMarking":true]
            }
            try await wait("PDF annotation input") { input() != nil }
            let field = try require(input(), "PDF annotation input")
            try check(pdf.annotationDestinations?().first?.id == "target" && delegate.selectedPDFConversationKey == active,
                      "PDF tab \(String(describing:active)) -> \(String(describing:delegate.selectedPDFConversationKey)), targets \(String(describing:pdf.annotationDestinations?().map(\.id)))")
            field.insertText("发给乙", replacementRange:field.selectedRange())
            let key = try require(NSEvent.keyEvent(with: .keyDown, location:.zero, modifierFlags:.control,timestamp:0,
                windowNumber:field.window?.windowNumber ?? 0,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                isARepeat:false,keyCode:36),"confirmation key")
            try check(field.performKeyEquivalent(with:key),"PDF confirm")
            try await wait("PDF confirmation") { input() == nil }
            let saved = try await book(root)
            let target = try require(saved.conversations.first { $0.id == "target" }, "background destination")
            let added = try require(target.references.last, "stored PDF annotation")
            try check(saved.activeConversationId == "target" && added.text == "发给乙" && target.draft == "乙的草稿" &&
                      saved.conversations.first { $0.id == initial.activeConversationId }?.draft == draft &&
                      !added.pdfBlocks.isEmpty, "PDF entry or draft missing")
            try await wait("new PDF annotation pin") { pin(added.id, in:pdf) != nil && pin(ids[0], in:pdf) == nil }
            try click(try require(pin(added.id, in:pdf), "new pin"), in:window)
            try await wait("reopened PDF annotation") { input()?.string == "发给乙" }
            return ["pdfTarget":true, "reopened":true, "bothDrafts":true]
        }
        previews[0].setPreviewZoom(automatic: false, ratio: 0.84)
        try await Task.sleep(for: .milliseconds(250))
        try record("after-zoom")
        var pageKeys: [[String: Any]] = []
        if keyboard {
            let viewer = viewers[0]
            try check(window.makeFirstResponder(viewer) && window.firstResponder === viewer, "missing keyboard focus in PDF A")
            let clip = try require(viewer.documentView?.enclosingScrollView?.contentView, "missing PDF scroll clip")
            for _ in 0..<2 {
                let old = clip.bounds
                try sendKey(121, "\u{f72d}", in: viewer)
                try await Task.sleep(for: .milliseconds(40))
                pageKeys.append(["clip": frame(old), "scroll": frame(clip.bounds), "page": previews[0].currentPageNumber ?? 0])
            }
        } else {
            previews[0].restoreReadingState(.init(page: 2, zoom: previews[0].previewZoom, fitWidth: false, x: nil, y: nil))
        }
        try await wait("second page (\(pageKeys))") { previews[0].currentPageNumber == 2 }
        try await Task.sleep(for: .milliseconds(120))
        try record("off-original-page")
        if keyboard { try sendKey(116, "\u{f72c}", in: viewers[0]) }
        else {
            // Restoring only the page centers the paper. Reopen the actual annotation region.
            previews[0].restoreReadingState(.init(page: 1, zoom: Double(viewers[0].scaleFactor),
                                                  fitWidth: false, x: points[0].x, y: points[0].y))
        }
        try await wait("return to first page (currently \(previews[0].currentPageNumber ?? 0))") { previews[0].currentPageNumber == 1 }
        try await Task.sleep(for: .milliseconds(120))
        if keyboard {
            try record("back-to-first-page-above-viewport", firstRegionVisible: false)
            try sendKey(115, "\u{f729}", modifiers: .control, in: viewers[0])
            try await Task.sleep(for: .milliseconds(120))
        }
        try record("back-to-original-page")
        let previewControls = previews.reduce(0) { count, preview in
            count + views(preview).compactMap { $0 as? NSControl }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        let clock = ContinuousClock()
        let beforeAllocation = liveHeapBytes()
        let reopenStart = clock.now
        if baseline {
            try require(button("引用 · 2", in: host), "references button missing").performClick(nil)
            try await wait("references popover") {
                popoverViews().compactMap { $0 as? NSButton }.filter { $0.title == "编辑批注" }.count == 2
            }
            try require(popoverViews().compactMap { $0 as? NSButton }.first { $0.title == "编辑批注" },
                        "list cannot reopen existing PDF reference").performClick(nil)
        } else {
            let selected = try require(pin(ids[0], in: previews[0]), "no PDF pin to reopen")
            try click(selected, in: window)
        }
        try await wait("annotation input has keyboard focus") { input() != nil }
        let reopenMilliseconds = milliseconds(reopenStart.duration(to: clock.now))
        let field = try require(input(), "missing active annotation field")
        let popup = field.window
        let popupWidth = popup?.frame.width ?? 0
        let popupHeight = popup?.frame.height ?? 0
        let popupControls = popup?.contentView.map { views($0).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count } ?? 0
        if popup?.accessibilityIdentifier() == "TeXeed.AI.DocumentAnnotationPopup" {
            try check(abs(popupWidth - 340) < 1 && abs(popupHeight - 158.29) < 1, "unexpected popup size \(popupWidth) × \(popupHeight)")
            if let panel = popup, let surface = panel.contentView {
                func local(_ control: NSView) -> NSRect {
                    let r = panel.convertToScreen(control.convert(control.bounds, to:nil))
                    return NSRect(x:r.minX-panel.frame.minX, y:panel.frame.maxY-r.maxY,width:r.width,height:r.height)
                }
                let scroll = field.enclosingScrollView!
                let input = local(field)
                try check(abs(input.minX-30.5) < 1.1 && abs(input.minY-50.5) < 1.1 &&
                          abs(input.width-295) < 1.1 && abs(input.height-72) < 1.1,"input frame \(input), ruler \(String(describing:scroll.verticalRulerView?.frame)), text \(local(field)), bounds \(scroll.contentView.bounds)")
                for (name,x,w) in [("Done",273.0,54.0),("Delete",243.0,28.0)] {
                    guard let item = views(surface).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotation"+name })
                         else { throw NSError(domain:"Missing "+name,code:1) }
                    let r = local(item)
                    try check(abs(r.minX-x) < 1 && abs(r.width-w) < 1 && abs(r.minY-13) < 1 && abs(r.height-28) < 1,"button \(name) \(r)")
                }
            }
            let esc = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:popup?.windowNumber ?? 0,context:nil,characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",
                isARepeat:false,keyCode:53)!
            field.keyDown(with:esc)
            try check(popup?.firstResponder === field && popup?.isVisible == true,"Esc dismissed the annotation")
        }
        let caret = field.selectedRange()
        try check(field.string == notes[0] && caret == NSRange(location: (notes[0] as NSString).length, length: 0),
                  "annotation popup did not focus at the end of the correct saved comment")
        field.insertText("续", replacementRange: caret)
        try check((composer == nil || composer?.string == draft) && field.string == notes[0] + "续",
                  "native input changed main draft or wrong annotation")
        if CommandLine.arguments.contains("--context-change") {
            func scroll(_ index: Int) throws {
                let clip = try require(viewers[index].documentView?.enclosingScrollView?.contentView, "missing viewport")
                let start = clip.bounds.origin
                let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 12))
                clip.scroll(to: target.origin)
                try check(clip.bounds.origin != start, "scroll did not move")
            }
            try scroll(1)
            try await Task.sleep(for: .milliseconds(100))
            try check(input() === field && popup?.isVisible == true, "another PDF dismissed this annotation")
            for operation in ["scroll", "move", "resize", "zoom"] {
                let panel = try require(input()?.window, "missing popup before "+operation)
                switch operation {
                case "scroll": try scroll(0)
                case "move": window.setFrameOrigin(NSPoint(x: window.frame.minX + 10, y: window.frame.minY))
                case "resize": window.setContentSize(NSSize(width: 1360, height: 910))
                default: previews[0].setPreviewZoom(automatic: false, ratio: previews[0].previewZoom * 1.025)
                }
                try await wait("close annotation on "+operation) { !panel.isVisible }
                try await Task.sleep(for: .milliseconds(130))
                let selected = try require(pin(ids[0], in: previews[0]), "no annotation pin after "+operation)
                try click(selected, in: window)
                try await wait("restore annotation after "+operation) { input()?.string == notes[0] + "续" }
            }
            try check(composer?.string == draft, "context changes overwrote composer")
            return ["sameDraft": true, "otherPaneUnaffected": true, "closedOn": ["scroll", "move", "resize", "zoom"]]
        }
        let confirm = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: 0, windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "no Ctrl+Enter event")
        let saveStart = clock.now
        try check(field.performKeyEquivalent(with: confirm), "Ctrl+Enter did not confirm annotation")
        try await wait("annotation popup closes") { input() == nil }
        try await Task.sleep(for: .milliseconds(50))
        let saveAndSettleMilliseconds = milliseconds(saveStart.duration(to: clock.now)) - 50
        let netLiveHeapBytes = liveHeapBytes() - beforeAllocation
        let final = try require(try await book(root).conversations.first, "missing persisted conversation")
        try check(final.references.map(\.id) == ids && final.references.map(\.text) == [notes[0] + "续", notes[1]] &&
                  final.draft == draft && final.turns.count == 1 && (composer == nil || composer?.string == draft),
                  "local edit changed pending IDs, main draft or turn count")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive,
                  "offscreen probe changed the foreground")
        return ["baseline": baseline, "coldWithoutAIPane": cold, "keyboardNavigation": keyboard, "pageKeys": pageKeys, "rows": observations, "usedReferencesList": baseline, "caret": caret.location, "popupWidth": popupWidth, "popupHeight": popupHeight, "popupControls": popupControls,
                "savedAnnotations": final.references.map(\.text), "draft": final.draft, "turnCount": final.turns.count,
                "reopenMilliseconds": reopenMilliseconds, "saveAndSettleMilliseconds": saveAndSettleMilliseconds,
                "netLiveHeapBytes": netLiveHeapBytes, "previewControls": previewControls]
    }

    private static func markingMenus() async throws -> [String: Any] {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let paths = ["a", "b"].map { root.appendingPathComponent("\($0).tex").path }
        let before = CommandLine.arguments.contains("--baseline")
        let timingOnly = CommandLine.arguments.contains("--timing-only")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = PDFPinWindow(contentRect: NSRect(x: -4200, y: 50, width: 1380, height: 1250),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.openPDFPinFixture(paths[0])
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let state = delegate.pdfPinFixtureState
        try await wait("first fixture entry") { !state.opening && state.mainPath == paths[0] }
        state.open(paths[1])
        try await wait("second fixture entry") { !state.opening && state.mainPath == paths[1] }
        let original = try await book(root)
        delegate.showPDFPinFixture(paths, notebook: nil)
        let host = try require(window.contentView, "Missing workspace")
        window.setContentSize(NSSize(width: 1380, height: 1250))
        host.layoutSubtreeIfNeeded()
        let previews = try paths.map { try require(delegate.pdfPinFixturePreview($0), "Missing wired preview") }
        let viewers = try previews.map { try require($0.subviews.compactMap { $0 as? PDFView }.first, "Missing PDFKit view") }
        let pageNumbers = [2, 1]
        let boxes = [CGRect(x: 340, y: 255, width: 110, height: 90), CGRect(x: 192, y: 304, width: 116, height: 92)]
        func marking() -> [Bool] { previews.map(\.pdfPinFixtureIsMarking) }
        try await wait("both fixture PDFs") { previews.map(\.pageCount) == [3, 2] }
        for (side, viewer) in viewers.enumerated() {
            let box = boxes[side]
            let page = try require(viewer.document?.page(at: pageNumbers[side] - 1), "Missing fixture page")
            previews[side].setPreviewZoom(automatic: false, ratio: 0.7)
            previews[side].restoreReadingState(.init(page: pageNumbers[side], zoom: Double(viewer.scaleFactor),
                fitWidth: false, x: box.midX, y: page.bounds(for: .mediaBox).maxY - box.midY))
        }
        try await wait("both requested pages") { previews.map(\.currentPageNumber) == pageNumbers.map(Optional.some) }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        for (side, viewer) in viewers.enumerated() {
            let page = try require(viewer.document?.page(at: pageNumbers[side] - 1), "Missing layout page")
            let clip = try require(viewer.documentView?.enclosingScrollView?.contentView, "Missing PDF scroll viewport")
            let requested = CGPoint(x: boxes[side].midX, y: page.bounds(for: .mediaBox).maxY - boxes[side].midY)
            let focus = clip.convert(viewer.convert(requested, from: page), from: viewer)
            let offset = clip.bounds.offsetBy(dx: focus.x - clip.bounds.midX, dy: focus.y - clip.bounds.midY)
            clip.scroll(to: clip.constrainBoundsRect(offset).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        host.layoutSubtreeIfNeeded()

        let clock = ContinuousClock()
        let trace = PDFMenuTrackingTrace()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                               object: nil, queue: nil) { notice in
            MainActor.assumeIsolated {
                guard let menu = notice.object as? NSMenu, menu.items.first?.title == "跳转到源码" else { return }
                trace.menus.append((menu, clock.now))
                let dismiss = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        func point(_ source: CGPoint, side: Int) throws -> CGPoint {
            let viewer = viewers[side]
            let page = try require(viewer.document?.page(at: pageNumbers[side] - 1), "Missing current page")
            let pagePoint = CGPoint(x: source.x, y: page.bounds(for: .mediaBox).maxY - source.y)
            let local = viewer.convert(pagePoint, from: page)
            try check(viewer.bounds.contains(local), "Fixture pane \(side) local \(local) is outside viewer bounds \(viewer.bounds)")
            return viewer.convert(local, to: nil)
        }

        func pointer(_ type: NSEvent.EventType, _ location: NSPoint, control: Bool = false, count: Int = 1) throws {
            let event = try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: control ? .control : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: count, pressure: 1), "Missing process-local pointer event")
            NSApp.sendEvent(event)
        }

        func menuState(_ menu: NSMenu, armed isArmed: Bool) throws {
            let titles = isArmed ? ["跳转到源码", "AI 圈点", "结束 AI 圈点"] : ["跳转到源码", "AI 圈点"]
            try check(menu.items.map(\.title) == titles && menu.items.map(\.isEnabled) == (isArmed ? [true, false, true] : [true, true]),
                      "Unexpected PDF context menu rows or enabled states")
        }

        func tracked(_ count: Int) async throws -> (menu: NSMenu, started: ContinuousClock.Instant) {
            try await wait("the window's real NSMenu tracking") { trace.menus.count > count }
            return trace.menus[count]
        }

        func openMenu(side: Int, control: Bool = false, expectedArmed: Bool) async throws
            -> (menu: NSMenu, milliseconds: Double) {
            let count = trace.menus.count
            let box = boxes[side]
            let press = try point(CGPoint(x: box.midX, y: box.midY), side: side)
            let release = try point(CGPoint(x: box.midX + 20, y: box.midY + 15), side: side)
            try pointer(control ? .leftMouseDown : .rightMouseDown, press, control: control)
            try check(trace.menus.count == count, "Menu appeared before secondary release")
            let started = clock.now
            try pointer(control ? .leftMouseUp : .rightMouseUp, release, control: control)
            let event = try await tracked(count)
            try menuState(event.menu, armed: expectedArmed)
            return (event.menu, milliseconds(started.duration(to: event.started)))
        }

        let first = try await openMenu(side: 0, expectedArmed: false)
        first.menu.performActionForItem(at: 1)
        try check(marking() == [true, false], "Marking began in the wrong pane")
        let heapStart = liveHeapBytes()
        let single = try await openMenu(side: 0, expectedArmed: true)
        try await Task.sleep(for: .milliseconds(70))
        let heapChange = liveHeapBytes() - heapStart
        let clickInterval = NSEvent.doubleClickInterval * 1000
        let controlCount = previews.flatMap(views).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let measurement: [String: Any] = [
            "releaseToTrackingMilliseconds": single.milliseconds, "ordinaryMenuMilliseconds": first.milliseconds,
            "doubleClickIntervalMilliseconds": clickInterval, "netLiveHeapBytes": heapChange,
            "visibleControls": controlCount, "visibleMenuCommands": single.menu.items.count
        ]
        if before {
            try check(single.milliseconds >= clickInterval, "The old armed delay could not be reproduced")
        } else {
            try check(single.milliseconds < clickInterval, "Armed right-click still waits for double-click recognition")
        }
        if timingOnly {
            try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive,
                      "The isolated menu changed the foreground")
            return measurement
        }

        var inverse: (Int, Double, Double)?
        previews[0].onInverse = { inverse = ($0, $1, $2) }
        single.menu.performActionForItem(at: 0)
        let source = try require(inverse, "The captured source location was unavailable")
        try check(source.0 == pageNumbers[0] && abs(source.1 - boxes[0].midX) < 0.3 && abs(source.2 - boxes[0].midY) < 0.3,
                  "The menu used the mouse-up point instead of the original press")
        let control = try await openMenu(side: 0, control: true, expectedArmed: true)
        try check(before || control.milliseconds < clickInterval, "Control-click still waits for double-click recognition")

        let repeatStart = trace.menus.count
        let contextPoint = try point(CGPoint(x: boxes[0].midX, y: boxes[0].midY), side: 0)
        let firstPress = clock.now
        try pointer(.rightMouseDown, contextPoint)
        try pointer(.rightMouseUp, contextPoint)
        try await Task.sleep(for: .milliseconds(55))
        let repeatMilliseconds = milliseconds(firstPress.duration(to: clock.now))
        try pointer(.rightMouseDown, contextPoint, count: 2)
        try pointer(.rightMouseUp, contextPoint, count: 2)
        if before {
            try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.10))
            try check(trace.menus.count == repeatStart && marking() == [false, false], "Old repeat-to-exit behavior was not reproduced")
            let restore = try await openMenu(side: 0, expectedArmed: false)
            restore.menu.performActionForItem(at: 1)
        } else {
            let earlier = try await tracked(repeatStart)
            let later = try await tracked(repeatStart + 1)
            try menuState(earlier.menu, armed: true)
            try menuState(later.menu, armed: true)
            try check(marking() == [true, false], "Repeated right-click ended marking")
        }
        let repeatedMenus = before ? 0 : trace.menus.count - repeatStart
        let escape = try require(NSEvent.keyEvent(with: .keyDown, location: contextPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53),
            "Missing local Escape")
        NSApp.sendEvent(escape)
        try check(marking() == [false, false], "Escape did not end PDF marking after the menu")

        func drag(side: Int) throws {
            let box = boxes[side]
            try pointer(.leftMouseDown, point(CGPoint(x: box.minX, y: box.minY), side: side))
            try pointer(.leftMouseDragged, point(CGPoint(x: box.midX, y: box.midY), side: side))
            try pointer(.leftMouseUp, point(CGPoint(x: box.maxX, y: box.maxY), side: side))
        }

        let prior = try require(original.conversations.first, "Missing original conversation")
        let known = Set(prior.references.map(\.id))
        var observedIDs = known
        func verifyAndFinish(side: Int, comment: String) async throws -> [String: Any] {
            try await wait("PDF annotation opens with focus in its own pane") {
                delegate.pdfPinFixtureAnnotationAnchor === previews[side] && input() != nil
            }
            let notebook = try await book(root)
            let conversation = try require(notebook.conversations.first, "Missing persisted annotations")
            let reference = try require(conversation.references.first { !observedIDs.contains($0.id) }, "Missing rendered PDF region")
            observedIDs.insert(reference.id)
            var request = BridgeRequest("aiAnnotationDetail")
            request.root = root.path
            request.conversationId = conversation.id
            request.referenceId = reference.id
            let detail: AIAnnotationDetail = try await Bridge.required(request)
            let quote = try require(reference.pdfBlocks.first, "Missing annotation box")
            let target = boxes[side]
            let png = try require(detail.pdfPreviewImage.flatMap { Data(base64Encoded: $0) }, "Missing annotation PNG")
            try check(reference.pdfBlocks.count == 1 && quote.page == pageNumbers[side] && abs(quote.x - target.minX) < 1.5 &&
                      abs(quote.y - target.minY) < 1.5 && abs(quote.width - target.width) < 1.5 && abs(quote.height - target.height) < 1.5 &&
                      Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10],
                      "Annotation did not render the original page rectangle")
            let top = try point(CGPoint(x: target.minX, y: target.minY), side: side)
            let relative = previews[side].convert(top, from: nil)
            let anchor = try require(previews[side].annotationAnchor, "Missing viewport popup anchor")
            try check(abs(anchor.minX - relative.x - 4) < 2 && abs(anchor.maxY - relative.y) < 2,
                      "Annotation popup moved away from the selected rectangle")
            let field = try require(input(), "Annotation editor lost focus")
            field.insertText(comment, replacementRange: field.selectedRange())
            let confirm = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                timestamp: 0, windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "Missing local Ctrl+Enter")
            try check(field.performKeyEquivalent(with: confirm), "Annotation confirmation did not dispatch")
            try await wait("annotation editor closes") { input() == nil }
            return ["page": quote.page, "region": [quote.x, quote.y, quote.width, quote.height],
                    "anchor": [anchor.minX, anchor.minY, anchor.width, anchor.height], "revision": reference.pdfRevision ?? ""]
        }

        try drag(side: 0)
        let afterDrag = try await book(root)
        try check(Set(afterDrag.conversations.first?.references.map(\.id) ?? []) == known,
                  "Ordinary drag created an annotation before context confirmation")
        let other = try await openMenu(side: 1, expectedArmed: false)
        other.menu.performActionForItem(at: 1)
        try check(marking() == [false, true], "Only the second pane should be armed")
        let retained = try await openMenu(side: 0, expectedArmed: false)
        try check(marking() == [false, false], "Right-click on one pane left the other armed")
        retained.menu.performActionForItem(at: 1)
        let primary = try await verifyAndFinish(side: 0, comment: "左栏矩形")
        let rearm = try await openMenu(side: 1, expectedArmed: false)
        rearm.menu.performActionForItem(at: 1)
        try drag(side: 1)
        let secondary = try await verifyAndFinish(side: 1, comment: "右栏矩形")
        let finish = try await openMenu(side: 1, expectedArmed: true)
        finish.menu.performActionForItem(at: 2)
        try check(marking() == [false, false], "Explicit End Marking did not affect the originating pane")
        let final = try await book(root)
        let updated = try require(final.conversations.first, "Missing persisted conversation")
        let added = updated.references.filter { !known.contains($0.id) }
        try check(added.count == 2 && Set(added.map(\.text)) == ["左栏矩形", "右栏矩形"] &&
                  Set(added.compactMap(\.pdfRevision)).count == 2 && updated.draft == prior.draft,
                  "The two pane annotations lost their independent identity or the main draft")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive,
                  "The isolated PDF probe changed the foreground")
        return ["measurement": measurement, "controlClickMilliseconds": control.milliseconds,
                "repeatPointerMilliseconds": repeatMilliseconds, "repeatedMenus": repeatedMenus,
                "sourcePointFromPress": [Double(source.0), source.1, source.2],
                "escapeAndMenuEnd": true, "isolatedAnchors": [primary, secondary], "savedAnnotations": added.map(\.text)]
    }

    private static func click(_ button: NSButton, in window: NSWindow) throws {
        let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "missing in-process pointer event")
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
    }

    private static func sendKey(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], in viewer: PDFView) throws {
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: viewer.window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code), "missing PDF navigation key")
        viewer.keyDown(with: event)
    }

    private static func input() -> NSTextView? {
        popoverViews().compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "批注文本" && $0.window?.firstResponder === $0
        }
    }

    private static func book(_ root: URL) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root.path
        return try await Bridge.required(request)
    }

    private static func wait(_ reason: String, condition: () -> Bool) async throws {
        for _ in 0..<220 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("timed out waiting for \(reason)")
    }

    private static func button(_ title: String, in root: NSView) -> NSButton? {
        views(root).compactMap { $0 as? NSButton }.first {
            ($0.title == title || $0.accessibilityLabel() == title || $0.toolTip == title) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func popoverViews() -> [NSView] {
        NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func liveHeapBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    private static func require<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(reason) }
        return value
    }

    private static func check(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure(reason) }
    }
}
