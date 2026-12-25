import AppKit

@main @MainActor
private struct TableRevisionOriginProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try JSONSerialization.data(withJSONObject: await run(), options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: result, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + name) }
        return value
    }

    static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }

    static func settle(_ pane: AIWorkspaceView) async throws {
        for _ in 0..<4 {
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func run() async throws -> [String: Any] {
        let previous = CommandLine.arguments.contains("--previous")
        let project = CommandLine.arguments[1]
        let fixture = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = NSWindow(contentRect: CGRect(x: -2200, y: -1000, width: 650, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: (NSScreen.screens.map { $0.frame.minX }.min() ?? 0) - 5000, y: 40))
        defer { window.orderOut(nil) }
        pane.setProjectRoot(project)
        let reader = try need(walk(pane).compactMap { $0 as? AIReadingTextView }.first, "native transcript")
        let outer = try need(reader.enclosingScrollView, "outer reading viewport")
        let formula = "$q_{19}+1$"
        let keptBody = "保留正文选区"
        let oldLeft = "行二左", newLeft = "左格更新👩🏽‍🔬"
        let oldRight = "RIGHT-EDGE-0620", newRight = "REVISED-WORD-0620"

        func locate(_ text: String, in target: NSTextView) throws -> NSRange {
            let range = (target.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "Cannot find native text: " + text)
            return range
        }

        func box(_ range: NSRange, in target: NSTextView) throws -> CGRect {
            let manager = try need(target.layoutManager, "TextKit layout manager")
            let container = try need(target.textContainer, "TextKit container")
            manager.ensureLayout(forCharacterRange: range)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: target.textContainerOrigin.x, dy: target.textContainerOrigin.y)
        }

        func formulaRange(in target: NSTextView) throws -> NSRange {
            let storage = try need(target.textStorage, "formula text storage")
            var found: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { item, span, stop in
                if let group = item as? AIFormulaGroup, group.source == formula {
                    found = span
                    stop.pointee = true
                }
            }
            return try need(found, "original inline TeX atom")
        }

        func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) < 0.6 }
        var columns: [String: [[String: Any]]] = [:]
        for revised in [false, true] {
            let phase = revised ? "revised" : "original"
            let url = fixture.appendingPathComponent(phase + ".json")
            let notebook = try JSONDecoder().decode(AINotebook.self, from: Data(contentsOf: url))
            let parent = try need(notebook.conversations.first(where: { $0.id == "parent" }), "persisted parent")
            pane.show(notebook, selectedID: parent.id)
            try await settle(pane)
            let table = try need(walk(reader).compactMap { $0 as? AIReadingTable }.first, "embedded native table")
            let inner = try need(table.textView as? AIReadingTextView, "nested table text reader")
            let view = table.contentView
            let rightWord = revised ? newRight : oldRight
            let rightRange = try locate(rightWord, in: inner)
            let leftWord = revised ? newLeft : oldLeft
            let leftRange = try locate(leftWord, in: inner)
            let formulaGlyphs = try formulaRange(in: inner)
            let header = try locate("右端列", in: inner)
            let leftOriginal = try locate("LEFT-EDGE-0620", in: inner)
            let rightLast = (inner.string as NSString).rangeOfComposedCharacterSequence(at: NSMaxRange(rightRange) - 1)
            let leftLast = (inner.string as NSString).rangeOfComposedCharacterSequence(at: NSMaxRange(leftRange) - 1)
            let far: CGFloat = 10_000
            try check(table.hasHorizontalScroller && table.documentWidth > 2 * view.bounds.width,
                      "Fixture no longer overflows the native table's horizontal viewport")
            if revised {
                try check(leftLast.length > 2, "The revised left cell must end in one composed multi-unit glyph")
            }

            func reveal(_ key: String, bookmark: Bool = false) throws {
                let link = try need(parent.children.first(where: { $0.id == key }), "persisted origin for " + key)
                pane.reveal(link.anchor, owner: link.id, bookmark: bookmark)
            }

            func present(_ range: NSRange, in target: NSTextView) throws -> Bool {
                let rect = try box(range, in: target)
                let horizontal = target === inner ? view.bounds : outer.documentVisibleRect
                return target === inner
                    ? !target.isHiddenOrHasHiddenAncestor && horizontal.intersects(rect)
                    : horizontal.intersects(rect)
            }

            func evidence(_ test: String, from x: CGFloat, target: NSRange,
                          renderedBy textView: NSTextView) throws -> [String: Any] {
                ["case": test, "xBefore": x, "xAfter": view.bounds.minX, "clipWidth": view.bounds.width,
                 "targetX": try box(target, in: textView).minX, "targetVisible": try present(target, in: textView),
                 "actualTableSelection": NSStringFromRange(inner.selectedRange()),
                 "actualBodySelection": NSStringFromRange(reader.selectedRange())]
            }

            var entries: [[String: Any]] = []
            // Real horizontal AppKit wheel input did not move the parent reading scroll.
            let outerY = outer.contentView.bounds.minY
            table.scrollHorizontally(to: 0)
            let horizontal = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                               wheel1: 0, wheel2: -2400, wheel3: 0), "CG horizontal scroll")
            try table.scrollWheel(with: need(NSEvent(cgEvent: horizontal), "native scrolling event"))
            try await settle(pane)
            try check(view.bounds.minX > 30 && near(outerY, outer.contentView.bounds.minY)
                      && (try present(rightLast, in: inner)), "Horizontal table movement escaped to the reading surface")

            // The actual context menu must still be placed on the raw source cell and expose its commands.
            let at = try box(rightRange, in: inner)
            let point = inner.convert(NSPoint(x: at.midX, y: at.midY), to: nil)
            let event = try need(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                                 "native right click")
            inner.setSelectedRange(rightRange)
            let menu = try need(inner.menu(for: event), "table right-click menu")
            try check(["批注到当前会话", "开辟新会话", "整理这一段"].allSatisfy { title in
                menu.items.contains { $0.title == title && $0.isEnabled }
            }, "Table selection lost annotation, follow-up, or revision")
            var location: AIRevisionLocation?
            pane.onEditAnswer = { _, editingLocation in location = editingLocation }
            let edit = try need(menu.items.first { $0.title == "整理这一段" }, "table edit command")
            try check(NSApp.sendAction(try need(edit.action, "table edit action"), to: edit.target, from: edit),
                      "Could not activate native table edit action")
            let edited = try need(location, "editor's actual cell source")
            let sourceCell = try need(parent.turns[0].segments[0].presentation?.tables.first?.rows.flatMap { $0 }
                .first(where: { $0.text == rightWord }), "source table cell")
            try check(edited.segmentID == "answer" && NSLocationInRange(edited.sourceOffset, sourceCell.range),
                      "Edit picked a different segment or cell")
            entries.append(["case": "existing-context-edit", "sourceOffset": edited.sourceOffset,
                            "cellStart": sourceCell.start, "cellEnd": NSMaxRange(sourceCell.range)])

            // Exact saved row/cell targets retain the same native selections even in a revised turn.
            for (key, range, initialX) in [("header", header, 0.0), ("left", leftOriginal, far), ("formula", formulaGlyphs, 0.0)] {
                table.scrollHorizontally(to: initialX)
                let x = view.bounds.minX
                reader.setSelectedRange(NSRange(location: 0, length: 0))
                try reveal(key)
                try await settle(pane)
                let expected = key == "formula" ? try formulaRange(in: inner) : range
                let selection = inner.selectedRange()
                try check(NSIntersectionRange(selection, expected) == expected && (try present(expected, in: inner)),
                          "Exact \(key) source was not framed and fully selected")
                if key == "formula" {
                    try check(inner.formattedSelectionForClipboard()?.trimmingCharacters(in: .whitespacesAndNewlines) == formula,
                              "Existing inline formula no longer copies as exactly the original single TeX atom")
                }
                entries.append(try evidence("exact-" + key, from: x, target: expected, renderedBy: inner))
            }

            // Right, and the left cell whose saved point ends after a single composed emoji.
            for (key, expectedText, lastGlyph, initialX) in [
                ("right", rightRange, rightLast, 0.0), ("left-altered", leftRange, leftLast, far)
            ] {
                table.scrollHorizontally(to: initialX)
                let x = view.bounds.minX
                try check(!(try present(lastGlyph, in: inner)), "The saved \(key) endpoint did not start offscreen")
                reader.setSelectedRange(NSRange(location: 0, length: 0))
                inner.setSelectedRange(NSRange(location: 0, length: 0))
                try reveal(key)
                try await settle(pane)
                if revised && previous {
                    try check(!(try present(lastGlyph, in: inner)) && near(x, view.bounds.minX) && reader.selectedRange().location > 0,
                              "Expected the baseline to fall back to the outer table placeholder for " + key)
                } else if revised {
                    try check(try present(lastGlyph, in: inner) && inner.selectedRange() == NSRange(location: NSMaxRange(expectedText), length: 0)
                              && reader.selectedRange() == NSRange(location: 0, length: 0),
                              "Revised \(key) did not reveal the actual saved endpoint inside its cell")
                } else {
                    try check(try present(lastGlyph, in: inner) && inner.selectedRange() == expectedText,
                              "Unchanged \(key) no longer selected its whole original excerpt")
                }
                entries.append(try evidence("endpoint-" + key, from: x, target: lastGlyph, renderedBy: inner))
            }

            if revised {
                table.scrollHorizontally(to: far)
                let x = view.bounds.minX
                try check(try present(rightLast, in: inner), "Right target not initially visible for no-movement control")
                try reveal("right")
                try await settle(pane)
                try check(near(x, view.bounds.minX), "Return to an already visible cell forced unnecessary horizontal motion")
                entries.append(try evidence("already-visible-right", from: x, target: rightLast, renderedBy: inner))

                table.scrollHorizontally(to: 0)
                let xBookmark = view.bounds.minX
                inner.setSelectedRange(leftOriginal)
                reader.setSelectedRange(NSRange(location: 0, length: 0))
                try reveal("right", bookmark: true)
                try await settle(pane)
                try check(inner.selectedRange() == leftOriginal, "Revised-cell bookmark erased existing selection")
                if !previous { try check(try present(rightLast, in: inner), "Revised-cell bookmark skipped the target") }
                entries.append(try evidence("bookmark-preserves-selection", from: xBookmark, target: rightLast, renderedBy: inner))
            }

            let bodyRange = try locate(keptBody, in: reader)
            let x = view.bounds.minX
            try reveal("body")
            try await settle(pane)
            try check(reader.selectedRange() == bodyRange && near(x, view.bounds.minX),
                      "Exact non-table source did not retain its selection and table position")
            entries.append(try evidence("exact-body", from: x, target: bodyRange, renderedBy: reader))
            if revised {
                let changed = try locate("最新底部段落定位", in: reader)
                let xBody = view.bounds.minX
                try reveal("body-altered")
                try await settle(pane)
                let caret = reader.selectedRange()
                // The saved point may sit after the rendered linked chip rather than
                // directly after the raw word. Do not resolve outside this same paragraph.
                try check(caret.length == 0 && (NSMaxRange(changed)...bodyRange.location).contains(caret.location)
                          && near(xBody, view.bounds.minX),
                          "Ordinary paragraph restored outside its source (caret \(caret), text \(changed), table \(xBody)→\(view.bounds.minX))")
                entries.append(try evidence("endpoint-body", from: xBody, target: changed, renderedBy: reader))
            }
            columns[phase] = entries
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Offscreen test changed foreground app")
        return ["version": previous ? "baseline" : "candidate", "coordinates": columns]
    }
}
