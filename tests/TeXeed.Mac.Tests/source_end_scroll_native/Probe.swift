import AppKit

@MainActor private final class OffscreenSourceHost: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    static func main() {
        let app = NSApplication.shared
        precondition(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                try await exercise(front: front)
                exit(0)
            } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func exercise(front: pid_t?) async throws {
        let main = URL(fileURLWithPath: CommandLine.arguments[1])
        let bytes = try Data(contentsOf: main)
        let fixture = try demand(String(data: bytes, encoding: .utf8), "Expected UTF-8 ResearchNote")
        precondition(fixture.hasSuffix("\\end{document}\n"))
        let baseline = CommandLine.arguments.contains("--baseline")
        var observations: [[String: Any]] = []
        for (name, size, style) in [
            ("wideTall", NSSize(width: 625, height: 650), NSScroller.Style.legacy),
            ("narrowShort", NSSize(width: 320, height: 300), NSScroller.Style.legacy),
            ("overlay", NSSize(width: 625, height: 650), NSScroller.Style.overlay),
        ] {
            let frame = NSRect(origin: NSPoint(x: -4000, y: 50), size: size)
            let window = OffscreenSourceHost(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            window.alphaValue = 0
            let editor = SourceEditor(frame: NSRect(origin: .zero, size: size))
            window.contentView = editor
            editor.darkTheme = false
            editor.openDocument(path: main.path, text: fixture)
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
            await Task.yield()
            editor.focus()
            editor.layoutSubtreeIfNeeded()
            let source = try demand(window.firstResponder as? NSTextView, "Real source focus missing")
            let scroll = try demand(source.enclosingScrollView, "No native scroll view")
            let ruler = try demand(scroll.verticalRulerView, "No native line ruler")
            let layout = try demand(source.layoutManager, "No layout manager")
            let container = try demand(source.textContainer, "No text container")
            let clip = scroll.contentView
            let caret = NSRange(location: 2, length: 5)
            source.setSelectedRange(caret)
            scroll.verticalScrollElasticity = .none
            scroll.scrollerStyle = style
            editor.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)
            try await Task.sleep(for: .milliseconds(40))
            window.contentView?.layoutSubtreeIfNeeded()

            func measure() -> [String: Any] {
                let last = layout.extraLineFragmentRect
                let finalEntry = (fixture as NSString).range(of: "\\end{document}")
                let glyph = layout.glyphIndexForCharacter(at: finalEntry.location)
                let inkLine = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let y = source.convert(NSPoint(x: 0, y: last.minY + source.textContainerOrigin.y), to: clip).y - clip.bounds.minY
                let yInk = source.convert(NSPoint(x: 0, y: inkLine.minY + source.textContainerOrigin.y), to: clip).y - clip.bounds.minY
                let requested = NSRect(origin: NSPoint(x: 0, y: 100000), size: clip.bounds.size)
                let bar = scroll.verticalScroller
                return ["sourceEditorSize": [editor.bounds.width, editor.bounds.height],
                        "clipBounds": array(clip.bounds), "documentRect": array(clip.documentRect),
                        "maxAllowedY": clip.constrainBoundsRect(requested).minY,
                        "lastBlankPhysicalRowY": y, "endDocumentVisibleLineY": yInk,
                        "selection": [source.selectedRange().location, source.selectedRange().length],
                        "documentBodyWidth": source.frame.width, "lineNumberGutter": array(ruler.frame),
                        "viewportLine": editor.viewportLocation.line,
                        "verticalScrollerValue": bar?.doubleValue as Any? ?? NSNull(),
                        "verticalScroller": bar.map { array($0.frame) } as Any? ?? NSNull(),
                        "verticalScrollerHidden": bar?.isHidden ?? true,
                        "verticalScrollerEnabled": bar?.isEnabled ?? false,
                        "verticalScrollerFraction": bar?.knobProportion as Any? ?? NSNull()]
            }
            let initial = measure()
            let live = { mallocInUse() }
            let initialHeap = live()
            let start = DispatchTime.now().uptimeNanoseconds
            let dispatched = NSApp.sendAction(#selector(NSResponder.scrollToEndOfDocument(_:)), to: source, from: nil)
            let synchronous = elapsed(start)
            try await Task.sleep(for: .milliseconds(45))
            window.contentView?.layoutSubtreeIfNeeded()
            let settled = elapsed(start)
            let deltaHeap = live() - initialHeap
            let afterNativeEnd = measure()
            let nativeY = try demand(afterNativeEnd["lastBlankPhysicalRowY"] as? CGFloat, "No final row")
            let visibleViews = tree(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let controls = visibleViews.filter { $0 is NSControl }.count
            if baseline {
                precondition(nativeY > size.height / 4)
            } else {
                precondition(dispatched && abs(nativeY - 14) < 1.1, "Native end did not reach the final blank source row: \(afterNativeEnd)")
                precondition(scroll.verticalScroller?.isEnabled == true && scroll.verticalScroller?.isHidden == false &&
                             (scroll.verticalScroller?.doubleValue ?? 0) > 0.99, "Native vertical scroller did not reach its end")
                precondition(editor.viewportLocation.line == fixture.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
            }
            precondition(source.selectedRange() == caret && source.string == fixture && editor.text == fixture)

            var target: [String: Any]?
            var roundTrip: [String: Any]?
            if name == "narrowShort" {
                let previous = clip.bounds.origin.y
                _ = NSApp.sendAction(#selector(NSResponder.scrollToBeginningOfDocument(_:)), to: source, from: nil)
                let saved = SourceEditor.NavigationState(selectionLocation: caret.location, selectionLength: caret.length,
                                                         horizontalOffset: clip.bounds.minX, verticalOffset: previous)
                editor.restoreNavigation([main.path: saved])
                editor.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(15))
                roundTrip = measure()
                precondition(abs(clip.bounds.origin.y - previous) < 1.1 && source.selectedRange() == caret)
                let top = clip.bounds.offsetBy(dx: 0, dy: -clip.bounds.origin.y)
                clip.scroll(to: clip.constrainBoundsRect(top).origin)
                scroll.reflectScrolledClipView(clip)
                let line = fixture.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count - 1
                editor.go(toLine: line, column: 3, searchResult: true)
                try await Task.sleep(for: .milliseconds(25))
                target = measure()
                let row = try demand(target?["endDocumentVisibleLineY"] as? CGFloat, "No explicit-search row")
                precondition(abs(row - clip.bounds.height / 2) < 24 && editor.location.line == line && editor.location.column == 3,
                             "Explicit search changed its original centering or source target")
            }
            precondition(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
            observations.append(["case": name, "cold": initial, "afterNativeEnd": afterNativeEnd,
                                 "navigationRestore": roundTrip as Any? ?? NSNull(), "search": target as Any? ?? NSNull(),
                                 "syncMs": synchronous, "settledMs": settled, "netLiveMallocBytes": deltaHeap,
                                 "visibleEditorViews": visibleViews.count, "visibleNativeControls": controls])
            window.orderOut(nil)
        }
        let negative = try await checkNonSourceAndHorizontal(temporary: main.deletingLastPathComponent())
        let sameFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == front
        guard sameFront, !NSApp.isActive, try Data(contentsOf: main) == bytes else {
            throw NSError(domain: "Hidden fixture unexpectedly changed user environment", code: 1)
        }
        let data = try JSONSerialization.data(withJSONObject: ["fixture": "ResearchNote/main.tex", "frontUnchanged": sameFront,
                                                               "macOSLight": true, "observations": observations, "negativeAndHorizontal": negative],
                                              options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func checkNonSourceAndHorizontal(temporary: URL) async throws -> [String: Any] {
        let frame = NSRect(x: -4000, y: 50, width: 480, height: 430)
        let window = OffscreenSourceHost(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .aqua)
        let editor = SourceEditor(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = editor
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func sourceAndScroll() async throws -> (NSTextView, NSScrollView) {
            editor.focus()
            try await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
            let source = try demand(window.firstResponder as? NSTextView, "Missing focused native source")
            let scroll = try demand(source.enclosingScrollView, "Missing accessible raw source scroll view")
            scroll.scrollerStyle = .legacy
            try await Task.sleep(for: .milliseconds(30))
            window.contentView?.layoutSubtreeIfNeeded()
            return (source, scroll)
        }
        func max(_ scroll: NSScrollView) -> NSPoint {
            let clip = scroll.contentView
            return clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 1e5, y: 1e5), size: clip.bounds.size)).origin
        }

        let plain = "One unwrapped line."
        editor.openDocument(path: temporary.appendingPathComponent("single.tex").path, text: plain)
        editor.wordWrap = false
        let (_, short) = try await sourceAndScroll()
        let single = max(short)
        precondition(single.y < 1 && short.horizontalScroller?.isEnabled != true)
        let long = String(repeating: "Wide text ", count: 150) + "\nsecond line with no terminator"
        editor.openDocument(path: temporary.appendingPathComponent("wide.tex").path, text: long)
        let (wideView, wide) = try await sourceAndScroll()
        let maximum = max(wide)
        precondition(maximum.x > 600 && wide.horizontalScroller?.isEnabled == true && wideView.string == long)
        _ = NSApp.sendAction(#selector(NSResponder.scrollToEndOfDocument(_:)), to: wideView, from: nil)
        try await Task.sleep(for: .milliseconds(25))
        let wideEndY = wide.contentView.bounds.origin.y
        if !CommandLine.arguments.contains("--baseline") {
            precondition(abs(wideEndY - maximum.y) < 1.1 && wideEndY > 10)
        }

        editor.wordWrap = true
        let markdown = "# Research Note\n\nA small paragraph.\n\nAnother paragraph."
        editor.openDocument(path: temporary.appendingPathComponent("notes.md").path, text: markdown)
        let (reading, md) = try await sourceAndScroll()
        precondition(editor.isPresentingMarkdown && md.documentView === reading, "Markdown live view acquired a raw-source canvas")
        let readingMaximum = max(md)
        let saved = NSRange(location: 4, length: 3)
        reading.setSelectedRange(saved)
        editor.toggleMarkdownPresentation()
        let (raw, rawScroll) = try await sourceAndScroll()
        precondition(!editor.isPresentingMarkdown && raw === reading && editor.text == markdown)
        if !CommandLine.arguments.contains("--baseline") {
            precondition(max(rawScroll).y > 10, "Markdown source mode did not use raw scrolling")
        }
        editor.toggleMarkdownPresentation()
        let (back, again) = try await sourceAndScroll()
        precondition(editor.isPresentingMarkdown && again.documentView === back && editor.text == markdown &&
                     abs(max(again).y - readingMaximum.y) < 1.1, "Markdown live extent changed after restoring presentation")
        return ["singleSourceEndY": single.y, "longSourceMaxX": maximum.x, "longSourceEndY": wideEndY,
                "markdownReadingEndY": readingMaximum.y, "markdownReopenedEndY": max(again).y]
    }

    private static func tree(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(tree) }
    private static func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    private static func mallocInUse() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func demand<T>(_ v: T?, _ label: String) throws -> T {
        guard let v else { throw NSError(domain: label, code: 1) }
        return v
    }
    private static func array(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
}
