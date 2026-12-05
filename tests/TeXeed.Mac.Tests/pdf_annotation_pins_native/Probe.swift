import AppKit
import Darwin
import PDFKit

@MainActor private final class PDFPinWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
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
                let result = try await run()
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
                    try check(local != nil, "missing PDF pending pin")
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
            let next = try require(button("下一页", in: previews[0]), "missing next page control")
            next.performClick(nil)
        }
        try await wait("second page (\(pageKeys))") { previews[0].currentPageNumber == 2 }
        try await Task.sleep(for: .milliseconds(120))
        try record("off-original-page")
        if keyboard { try sendKey(116, "\u{f72c}", in: viewers[0]) }
        else {
            let back = try require(button("上一页", in: previews[0]), "missing previous page control")
            back.performClick(nil)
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
        let caret = field.selectedRange()
        try check(field.string == notes[0] && caret == NSRange(location: (notes[0] as NSString).length, length: 0),
                  "annotation popup did not focus at the end of the correct saved comment")
        field.insertText("续", replacementRange: caret)
        try check((composer == nil || composer?.string == draft) && field.string == notes[0] + "续",
                  "native input changed main draft or wrong annotation")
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
        return ["baseline": baseline, "coldWithoutAIPane": cold, "keyboardNavigation": keyboard, "pageKeys": pageKeys, "rows": observations, "usedReferencesList": baseline, "caret": caret.location,
                "savedAnnotations": final.references.map(\.text), "draft": final.draft, "turnCount": final.turns.count,
                "reopenMilliseconds": reopenMilliseconds, "saveAndSettleMilliseconds": saveAndSettleMilliseconds,
                "netLiveHeapBytes": netLiveHeapBytes, "previewControls": previewControls]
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
