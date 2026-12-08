import AppKit
import CoreText

@MainActor private final class ProbeApp: NSApplication {
    weak var testWindow: NSWindow?
    override var mainWindow: NSWindow? { testWindow ?? super.mainWindow }
    override var keyWindow: NSWindow? { testWindow ?? super.keyWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = ProbeApp.shared as! ProbeApp
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: ProbeApp) async throws -> [String: Any] {
        let args = Array(CommandLine.arguments.dropFirst())
        let project = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
        let document = project.appendingPathComponent("main.tex")
        try Data("\\documentclass{article}\n\\begin{document}\nSynthetic fixture.\n\\end{document}\n".utf8).write(to: document)
        let wantedWidth = CGFloat(Int(args[2]) ?? 876)
        let table = args[3] == "table"
        let dark = args[4] == "dark"
        let quote = args[5]
        let inspectDrawing = args[6] == "verify"
        let before = args.contains("--baseline")

        let window = ProbeWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1500, height: 810),
                                  styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        app.testWindow = window
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.setContentSize(NSSize(width: 1500, height: 810))
        delegate.application(app, open: [document])
        let workspace: WorkspaceView = try await eventually("project workspace") {
            guard window.representedURL?.path == document.path else { return nil }
            return allViews(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }

        func conversation(_ id: String, with text: String) -> (AIWorkspaceView, AIReadingTextView)? {
            guard let pane = allViews(workspace).compactMap({ $0 as? AIWorkspaceView }).first(where: {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id
            }), let reader = allViews(pane).compactMap({ $0 as? AIReadingTextView }).first(where: {
                $0.enclosingScrollView != nil && $0.string.contains(text)
            }) else { return nil }
            return (pane, reader)
        }
        func focus() -> String {
            guard let current = window.firstResponder as? NSView else { return "window" }
            let value = current.accessibilityIdentifier()
            return value.isEmpty ? String(describing: type(of: current)) : value
        }
        func grid(_ id: String) -> String {
            switch workspace.tabLocation(owning: "texeed://ai/" + id) {
            case let .base(group): return group == .left ? "base-left" : "base-right"
            case let .dock(group): return "dock-" + group
            case nil: return "missing"
            }
        }
        func composer(_ pane: AIWorkspaceView) -> AIComposer? {
            allViews(pane).compactMap { $0 as? AIComposer }.first
        }
        func span(_ reader: AIReadingTextView) -> NSRange? {
            guard let storage = reader.textStorage else { return nil }
            var found: NSRange?
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard value as? String == "texeed-branch:child" else { return }
                found = range
                stop.pointee = true
            }
            return found
        }
        func lines(_ range: NSRange, of reader: AIReadingTextView) throws -> [[CGFloat]] {
            let manager = try need(reader.layoutManager, "text layout")
            let container = try need(reader.textContainer, "text container")
            manager.ensureLayout(forCharacterRange: range)
            let subset = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var result: [[CGFloat]] = []
            manager.enumerateLineFragments(forGlyphRange: subset) { _, _, _, glyphs, _ in
                let slice = NSIntersectionRange(subset, glyphs)
                guard slice.length > 0 else { return }
                let r = manager.boundingRect(forGlyphRange: slice, in: container)
                result.append([r.minX + reader.textContainerOrigin.x, r.minY + reader.textContainerOrigin.y,
                               r.width, r.height])
            }
            return result
        }
        func pointer(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 13, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0), "native click")
        }

        let menu = try need(app.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 历史")?.submenu,
                            "native recent chat menu")
        let recent: NSMenuItem = try await eventually("parent in the recent chats menu") {
            menu.items.first { ($0.representedObject as? String) == "parent" }
        }
        delegate.menuWillOpen(menu)
        let action = try need(recent.action, "recent chat click")
        try check(app.sendAction(action, to: recent.target, from: recent), "opening source did not dispatch")
        delegate.menuDidClose(menu)
        let (parent, outer) = try await eventually("source conversation and real transcript") {
            conversation("parent", with: "原会话的第 1 段。")
        }
        parent.applyTheme(dark: dark)
        let split = try need(allViews(workspace).first { $0.accessibilityIdentifier() == "TeXeed.BaseSplit" }, "actual grid split")
        for _ in 0..<5 {
            workspace.layoutSubtreeIfNeeded()
            let step = wantedWidth - parent.bounds.width
            if abs(step) < 0.1 { break }
            let width = split.bounds.width - 2
            if width < wantedWidth + 240 {
                let size = window.contentView?.bounds.size ?? .zero
                window.setContentSize(NSSize(width: size.width + wantedWidth + 245 - width, height: size.height))
            } else {
                workspace.restoreBaseSplitLeftFraction(1 - wantedWidth / width)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        let paneWidth = parent.bounds.width
        try check(abs(paneWidth - wantedWidth) < 0.5, "fixture could not set the requested pane width: \(paneWidth)")
        try await Task.sleep(for: .milliseconds(160))
        let wrapper = try need(outer.enclosingScrollView, "source scroll")
        if table, let storage = outer.textStorage {
            var tableAnchor: NSRange?
            storage.enumerateAttribute(.texeedEmbeddedTable, in: NSRange(location: 0, length: storage.length)) { attribute, range, stop in
                if attribute != nil { tableAnchor = range; stop.pointee = true }
            }
            let box = try need(lines(try need(tableAnchor, "table marker for foreground"), of: outer).first, "source table's real placement")
            wrapper.contentView.scroll(to: NSPoint(x: 0, y: max(0, box[1] - 32)))
            wrapper.reflectScrolledClipView(wrapper.contentView)
            outer.needsLayout = true
        } else {
            let anchor = (outer.string as NSString).range(of: quote)
            try check(anchor.location != NSNotFound, "no flow anchor text")
            outer.scrollRangeToVisible(anchor)
        }
        let (reader, range): (AIReadingTextView, NSRange) = try await eventually("visible source branch inline") {
            workspace.layoutSubtreeIfNeeded()
            let candidates = table ? allViews(outer).compactMap { $0 as? AIReadingTextView }.filter { $0 !== outer } : [outer]
            return candidates.lazy.compactMap { view in span(view).map { (view, $0) } }.first
        }
        let initialLines = try lines(range, of: reader)
        let attachment = reader.textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment
        let drawing = attachment?.attachmentCell as? NSTextAttachmentCell
        let expectedReading = (reader.string as NSString).range(of: table ? "表格正文" : "段落正文")
        try check(expectedReading.location != NSNotFound, "trailing source text lost")
        reader.setSelectedRange(expectedReading)
        let text = try need(composer(parent), "parent composer")
        let expectedComposer = NSRange(location: 1, length: 3)
        text.setSelectedRange(expectedComposer)
        let first = try need(initialLines.first, "first inline line")
        let hitPoint = NSPoint(x: first[0] + min(13, first[2] / 2), y: first[1] + min(15, first[3] / 2))
        if drawing != nil {
            guard case .link = reader.readingPointer(at: hitPoint) else {
                throw Failure(errorDescription: "test point did not hit the actual button: \(hitPoint) / \(initialLines) / \(reader.visibleRect)")
            }
        }
        let hit = reader.convert(hitPoint, to: nil)
        let down = try pointer(.leftMouseDown, at: hit), up = try pointer(.leftMouseUp, at: hit)
        let parentGrid = grid("parent")
        let parentFocus = focus()
        let parentOffset = wrapper.contentView.bounds.minY
        let crop = NSRect(x: first[0], y: first[1], width: first[2], height: first[3]).intersection(reader.visibleRect).integral
        func capture() throws -> NSBitmapImageRep {
            let rep = try need(reader.bitmapImageRepForCachingDisplay(in: crop), "visible native title pixels")
            reader.cacheDisplay(in: crop, to: rep)
            return rep
        }
        func pixels(_ rep: NSBitmapImageRep) -> [UInt8] {
            Array(UnsafeBufferPointer(start: rep.bitmapData, count: rep.bytesPerRow * rep.pixelsHigh))
        }
        func diff(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a,b).filter { $0.0 != $0.1 }.count }
        var drawingProbe: [String: Int] = [:]
        var hoverPixels: [UInt8]?
        if drawing != nil && inspectDrawing {
            let initial = try capture()
            if let png = initial.representation(using: .png, properties: [:]) {
                try png.write(to: project.deletingLastPathComponent().appendingPathComponent("button-initial.png"))
            }
            let rgb: [CGFloat] = dark ? [201, 121, 140] : [9, 105, 218]
            let reference = NSColor(srgbRed: rgb[0]/255, green: rgb[1]/255, blue: rgb[2]/255, alpha: 1)
            let converted = try need(reference.usingColorSpace(initial.colorSpace), "title color in capture profile")
            let expected = [converted.redComponent, converted.greenComponent, converted.blueComponent]
            var titleInk = 0
            for y in stride(from: 0, to: initial.pixelsHigh, by: 3) {
                for x in stride(from: 0, to: initial.pixelsWide, by: 3) {
                    if let color = initial.colorAt(x: x, y: y),
                       zip([color.redComponent, color.greenComponent, color.blueComponent], expected)
                        .allSatisfy({ abs($0.0 - $0.1) < 6/255 }) { titleInk += 1 }
                }
            }
            drawingProbe["titleInkSamples"] = titleInk
            try check(titleInk >= 8, "the inline cell did not draw the actual vector title: \(titleInk) samples in \(crop)")
            reader.mouseMoved(with: try pointer(.mouseMoved, at: hit))
            let hover = try pixels(capture())
            hoverPixels = hover
            drawingProbe["hoverChangedBytes"] = diff(pixels(initial), hover)
            try check(drawingProbe["hoverChangedBytes", default: 0] > 40, "no actual hover surface")
        }
        let memory = heap()
        let start = ContinuousClock.now
        if drawing == nil { NSApp.postEvent(up, atStart: true) }
        reader.mouseDown(with: down)
        let focusOnPress = focus()
        if drawing != nil {
            try check(focusOnPress == "TeXeed.AI.CrossConversationLink" && grid("child") == "missing"
                      && wrapper.contentView.bounds.minY == parentOffset, "physical press switched chat before release: \(focusOnPress)")
            if let hoverPixels {
                drawingProbe["pressChangedBytes"] = try diff(hoverPixels, pixels(capture()))
                try check(drawingProbe["pressChangedBytes", default: 0] > 40, "press did not change the vector group")
            }
            reader.mouseUp(with: up)
        }
        let synchronous = ms(start)

        let (child, _): (AIWorkspaceView, AIReadingTextView) = try await eventually("target conversation tab") {
            conversation("child", with: quote)
        }
        let childGrid = grid("child")
        let childFocus = focus()
        try check(composer(child)?.string == "保留子会话未发送草稿", "child draft changed")
        if drawing != nil { try check(childFocus == "window" && childGrid == parentGrid, "cross-chat focus or grid changed: \(childFocus) \(childGrid)") }
        try await Task.sleep(for: .milliseconds(160))
        let count = allViews(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let settled = ms(start), allocated = heap() - memory
        let back = try need(allViews(child).compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor },
            "actual 返回原文 button in the source preview")
        let returnHeap = heap(), returnStart = ContinuousClock.now
        back.performClick(nil)
        let returnDispatch = ms(returnStart)
        _ = try await eventually("return to the source") { conversation("parent", with: "原会话的第 1 段。") }
        try check(composer(parent)?.string == "保留父会话未发送草稿", "parent draft changed")
        try await Task.sleep(for: .milliseconds(130))
        let returnSettled = ms(returnStart), returnAllocation = heap() - returnHeap
        let after = wrapper.contentView.bounds.minY
        let returnedReader = try await eventually("source reader after return") {
            table ? allViews(outer).compactMap { $0 as? AIReadingTextView }.first { $0 !== outer && $0.string.contains(quote) } : outer
        }
        let quoteRange = (returnedReader.string as NSString).range(of: quote)
        let nativeFrame = returnedReader.firstRect(forCharacterRange: quoteRange, actualRange: nil)
        let local = outer.convert(window.convertFromScreen(nativeFrame), from: nil)
        let centerDelta = local.minY - after - wrapper.contentView.bounds.height / 2
        let readingPreserved = returnedReader.selectedRange() == expectedReading
        let composerPreserved = text.selectedRange() == expectedComposer
        let layout = drawing.map { Mirror(reflecting: $0).descendant("layout", "lines") as? [CTLine] ?? [] }
        let linesMeasured = layout?.map { CTLineGetTypographicBounds($0, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth($0) }
        if drawing != nil {
            let offset = before ? centerDelta + local.height / 2 : centerDelta
            try check(focus() == "window" && abs(offset) < 1 && readingPreserved && composerPreserved,
                      "return changed source selection, focus or center: \(focus()) \(centerDelta) \(readingPreserved) \(composerPreserved)")
            if inspectDrawing {
                let selected = returnedReader.selectedRange()
                let selectedFrame = try need(lines(selected, of: returnedReader).first, "selected text actual row")
                let selectedCrop = NSRect(x: selectedFrame[0], y: selectedFrame[1], width: selectedFrame[2],
                                          height: selectedFrame[3]).intersection(returnedReader.visibleRect).integral
                func selectionInk() throws -> [UInt8] {
                    let image = try need(returnedReader.bitmapImageRepForCachingDisplay(in: selectedCrop), "source selection art")
                    returnedReader.cacheDisplay(in: selectedCrop, to: image)
                    return pixels(image)
                }
                let preservedInk = try selectionInk()
                returnedReader.setSelectedRange(NSRange(location: selected.location, length: 0))
                let withoutSelection = try selectionInk()
                returnedReader.setSelectedRange(selected)
                let difference = diff(preservedInk, withoutSelection)
                drawingProbe["inactiveSelectionChangedBytes"] = difference
                try check(difference == 0, "the preserved range still paints an inactive selection on return")
            }
        }
        let chipSize = drawing.flatMap { Mirror(reflecting: $0).descendant("layout", "size") as? NSSize }
        return ["paneWidth": paneWidth, "sourceLines": initialLines, "parentGrid": parentGrid, "drawing": drawingProbe,
                "focusOnPress": focusOnPress, "actualButtonSize": chipSize.map { [$0.width, $0.height] } ?? [],
                "titleLineAdvances": linesMeasured ?? [], "returnCenterDelta": centerDelta,
                "readingSelectionPreserved": readingPreserved, "composerSelectionPreserved": composerPreserved,
                "parentFocus": parentFocus, "parentOffset": parentOffset, "childGrid": childGrid,
                "childFocus": childFocus, "returnedGrid": grid("parent"), "returnedFocus": focus(),
                "returnedOffset": after, "dispatchMs": synchronous, "settledMs": settled,
                "returnDispatchMs": returnDispatch, "returnSettledMs": returnSettled, "returnNetHeapBytes": returnAllocation,
                "visibleControls": count, "netHeapBytes": allocated]
    }

    private static func allViews(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }; return [view] + view.subviews.flatMap(allViews)
    }
    private static func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        if !condition() { throw Failure(errorDescription: label) }
    }
    private static func need<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(errorDescription: label) }; return value
    }
    private static func eventually<T>(_ label: String, _ query: () -> T?) async throws -> T {
        for _ in 0..<400 {
            if let value = query() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "timed out at " + label)
    }
    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let c = start.duration(to: .now).components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
