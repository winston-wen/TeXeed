import AppKit

@MainActor private final class BookmarkWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum BookmarkProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let baseline = CommandLine.arguments.contains("--baseline")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = BookmarkWindow(contentRect: NSRect(x: -4200, y: 50, width: 820, height: 700),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let light = ProcessInfo.processInfo.environment["BOOKMARK_THEME"] == "light"
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        defer { withExtendedLifetime(delegate) {} }
        let clock = ContinuousClock()
        var heapInfo = malloc_statistics_t()
        malloc_zone_statistics(nil, &heapInfo)
        let beforeHeap = heapInfo.size_in_use
        let beforeOpen = clock.now
        var (pane, controller) = mount()
        window.orderBack(nil)
        try await ready(pane)
        let initial = beforeOpen.duration(to: clock.now)
        try await Task.sleep(for: .milliseconds(150))
        let controlsAtRest = controls(pane)
        malloc_zone_statistics(nil, &heapInfo)
        let settledHeap = heapInfo.size_in_use - beforeHeap
        var evidence: [String: Any] = ["baseline": baseline, "openMs": ms(initial), "restControls": controlsAtRest,
                                       "restNetHeap": settledHeap]
        if baseline {
            try check(views(pane).compactMap { $0 as? NSButton }.contains { $0.accessibilityLabel() == "标签" },
                      "Old toolbar bookmark menu changed")
            try check(find("TeXeed.AIBookmarkPanel", in: pane, as: NSView.self) == nil,
                      "Old app unexpectedly has a search panel")
            controller.close()
            await controller.finishCleanup()
            return evidence
        }

        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing reading view")
        let tail = (reader.string as NSString).range(of: "尾段 30.")
        reader.scrollRangeToVisible(tail)
        try await eventually("reading starts at the end before searching") {
            (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0) > 600
        }
        let ball = try need(find("TeXeed.AIBookmarkBall", in: pane, as: NSButton.self), "missing bookmark ball")
        let originalFrame = frame(ball, in: pane)
        if ProcessInfo.processInfo.environment["BOOKMARK_CAPTURE"] != nil {
            for (x,y,hit) in [(5.0,5.0,false),(31,31,false),(5.5,5.5,true),(30.5,30.5,true),
                              (0.1,18,true),(35.9,18,true),(18,0.1,true),(18,35.9,true)] {
                let point = ball.convert(NSPoint(x:x,y:y),to:ball.superview)
                try check((ball.hitTest(point) === ball) == hit, "bookmark circle")
            }
        }
        try check(abs(originalFrame.width - 36) < 0.25 && abs(originalFrame.height - 36) < 0.25, "ball should be 36 × 36")
        try check(abs(originalFrame.minX - 3 - (pane.bounds.width - 36) * 0.98) < 0.1 &&
                  abs(originalFrame.minY - 35.29 - (pane.bounds.height - 35.29 - 36) * 0.45) < 0.1, "wrong default ball position")
        // TeX can finish above the viewport during filtering. Track visible words across that reflow.
        func tailPosition() throws -> [CGFloat] {
            let manager = try need(reader.layoutManager, "no reading layout")
            let container = try need(reader.textContainer, "no reading container")
            return try ["尾段 28.", "尾段 29.", "尾段 30."].map { text in
                let range = (reader.string as NSString).range(of: text)
                try check(range.location != NSNotFound, "missing " + text)
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
                    .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
                try check(reader.visibleRect.intersects(rect), "outside viewport: " + text)
                return reader.convert(rect, to: nil).minY
            }
        }
        let settled = try tailPosition()
        func stationary() throws -> Bool {
            let current = try tailPosition()
            return zip(settled, current).allSatisfy { abs($0 - $1) < 0.01 }
        }
        evidence["tailBefore"] = settled
        evidence["scrollBefore"] = reader.visibleRect.minY
        let composer = try need(views(pane).compactMap { $0 as? NSTextView }.first { $0.string == "保留主输入草稿" },
                                "missing composer")
        window.makeFirstResponder(composer)
        if ProcessInfo.processInfo.environment["BOOKMARK_CAPTURE"] != nil {
            window.sendEvent(try key(5,"g",modifiers:.command,in:window))
            let overlay = try need(find("TeXeed.AIBookmarkPanel",in:pane,as:NSView.self),"bookmark panel")
            let outside = pane.convert(NSPoint(x:10,y:pane.isFlipped ? 4 : pane.bounds.maxY-4),to:nil)
            NSApp.postEvent(try mouse(.leftMouseUp,at:outside,in:window),atStart:true)
            NSApp.sendEvent(try mouse(.leftMouseDown,at:outside,in:window))
            try check(overlay.isHidden && window.firstResponder === window,"navigation blank did not dismiss panel")
            window.makeFirstResponder(composer)
        }
        let prePanelHeap = heapInUse()
        let openStarted = clock.now
        let g = try key(5, "g", modifiers: .command, in: window)
        window.sendEvent(g)
        let search = try need(find("TeXeed.AIBookmarkSearch", in: pane, as: NSTextField.self), "search field did not open")
        let field = try need(search.currentEditor() as? NSTextView, "shortcut did not focus the search field")
        try check(try stationary() && window.firstResponder === field,
                  "opening bookmarks moved the main reading view or missed focus")
        let panel = try need(find("TeXeed.AIBookmarkPanel", in: pane, as: NSView.self), "missing panel")
        let panelFrame = frame(panel, in: pane)
        try check(abs(panelFrame.maxX + 11 - originalFrame.minX) < 0.7 && panelFrame.width == 360 && abs(panelFrame.height - 244.16) < 0.5,
                  "bookmark panel should sit 8 points left of the logical origin")
        let table = try need(find("TeXeed.AIBookmarkList", in: pane, as: NSTableView.self), "missing results")
        let order = try need(find("TeXeed.AIBookmarkOrder", in: pane, as: NSPopUpButton.self), "missing sorter")
        pane.layoutSubtreeIfNeeded()
        if ProcessInfo.processInfo.environment["BOOKMARK_CAPTURE"] != nil {
            let input = try need(search as? AIHistoryField, "search type")
            let enter = try need(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil), "enter")
            let focused = input.fieldBorder
            input.mouseEntered(with: enter)
            try check(input.fieldBorder == focused, "hover overrode focus")
            window.makeFirstResponder(nil)
            try check(input.fieldBorder == NSColor(srgbRed: 126/255, green: 180/255, blue: 234/255, alpha: 1), "hover lost")
            input.mouseExited(with: enter)
            window.makeFirstResponder(input)
        }
        let documentOrder = labels(table)
        let secondTitle = ProcessInfo.processInfo.environment["BOOKMARK_LONG"] ?? "B 书签"
        let expected = ["Zulu", secondTitle, "第2问", "Gamma", "Alpha", "公式", "表格", "末节"]
        try check(documentOrder == expected, "wrong document order: \(documentOrder)")
        evidence["openPanelMs"] = ms(openStarted.duration(to: clock.now))
        evidence["panelNetHeap"] = heapInUse() - prePanelHeap
        evidence["panelControls"] = controls(pane)
        evidence["sorter"] = rect(frame(order, in: panel))
        let heading = find("TeXeed.AIBookmarkHeading", in: panel, as: NSView.self)
        let clip = try need(table.enclosingScrollView?.contentView, "missing list clip")
        let viewport = try need(table.enclosingScrollView, "missing list viewport")
        let logicalClip: NSView = viewport.verticalScroller == nil ? viewport : clip
        let listRail = viewport.verticalScroller ?? find("TeXeed.AIBookmarkRail", in: panel, as: NSScroller.self)
        let geometry = [
            "heading": heading.map { rect(frame($0, in: panel)) } ?? [],
            "query": rect(frame(search, in: panel)),
            "order": rect(frame(order, in: panel)),
            "clip": rect(frame(logicalClip, in: panel)),
            "row0": rect(frame(try need(table.view(atColumn: 0, row: 0, makeIfNecessary: true), "missing first row"), in: panel)),
            "row1": rect(frame(try need(table.view(atColumn: 0, row: 1, makeIfNecessary: true), "missing second row"), in: panel))
        ]
        evidence["geometry"] = geometry

        let capture = ProcessInfo.processInfo.environment["BOOKMARK_CAPTURE"]
        func export(_ view: NSView, _ name: String) throws {
            guard let capture else { return }
            let file = URL(fileURLWithPath: capture).appendingPathComponent(name + ".pdf")
            try view.dataWithPDF(inside: view.bounds).write(to: file)
        }
        func replace(_ text: String) {
            field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            pane.layoutSubtreeIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(60))
        evidence["openSettledMs"] = ms(openStarted.duration(to: clock.now))
        evidence["openSettledHeap"] = heapInUse() - prePanelHeap
        func rowBoxes(_ index: Int) throws -> [String: [CGFloat]] {
            let cell = try need(table.view(atColumn: 0, row: index, makeIfNecessary: false), "no visible row")
            cell.layoutSubtreeIfNeeded()
            let label = try need(views(cell).compactMap { $0 as? NSTextField }.first, "row text")
            let button = try need(views(cell).compactMap { $0 as? NSButton }.first, "row deletion")
            let scroll = try need(table.enclosingScrollView, "scroll")
            return ["scroll": rect(frame(scroll, in: panel)), "clip": rect(frame(logicalClip, in: panel)),
                    "frame": rect(clip.frame), "bounds": rect(clip.bounds),
                    "row": rect(frame(cell, in: panel)), "label": rect(frame(label, in: panel)),
                    "remove": rect(frame(button, in: panel))]
        }
        if capture != nil {
            evidence["firstRow"] = try rowBoxes(0)
            evidence["secondRow"] = try rowBoxes(1)
            let second = try need(table.rowView(atRow: 1, makeIfNecessary: false), "missing hover target")
            let button = try need(views(second).compactMap { $0 as? NSButton }.first, "missing hover button")
            let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            try check(pane.hitTest(pane.convert(location, from: nil)) === button, "remove click intercepted")
            func crossing(_ type: NSEvent.EventType) throws -> NSEvent {
                try need(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, trackingNumber: 0, userData: nil), "hover event")
            }
            second.mouseEntered(with: try crossing(.mouseEntered))
            button.mouseEntered(with: try crossing(.mouseEntered))
            try export(second, "hover")
            button.mouseExited(with: try crossing(.mouseExited))
            second.mouseExited(with: try crossing(.mouseExited))
            if let rail = listRail {
                evidence["rail"] = rect(frame(rail, in: panel))
                evidence["thumb"] = rail.knobProportion
            }
        }
        try export(panel, "opened")
        if let heading { try export(heading, "heading") }
        let hint = views(panel).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("跳转到书签") }
        if let hint {
            evidence["hint"] = rect(frame(hint, in: panel))
            try export(hint, "hint")
        }
        let preEdit = heapInUse(), editStarted = clock.now
        for _ in 0..<4 {
            replace("回答")
            replace("合成 abc 012")
        }
        evidence["filterMs"] = ms(editStarted.duration(to: clock.now))
        try await Task.sleep(for: .milliseconds(60))
        evidence["filterSettledMs"] = ms(editStarted.duration(to: clock.now))
        evidence["filterHeap"] = heapInUse() - preEdit
        if ProcessInfo.processInfo.environment["BOOKMARK_REPEAT"] != nil {
            let start = heapInUse()
            var deltas: [Int] = []
            for _ in 0..<8 {
                for _ in 0..<4 {
                    replace("回答")
                    replace("合成 abc 012")
                }
                try await Task.sleep(for: .milliseconds(60))
                deltas.append(Int(heapInUse() - start))
                try check(try stationary(), "visible text moved during repeated filtering")
            }
            evidence["repeatHeap"] = deltas
        }
        evidence["hintHidden"] = hint?.isHidden
        evidence["emptyControls"] = controls(pane)
        try check(table.numberOfRows == 0 && window.firstResponder === field, "empty query result lost focus")
        let empty = try need(views(panel).compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "没有匹配的书签" && !$0.isHiddenOrHasHiddenAncestor
        }, "missing empty message")
        evidence["empty"] = rect(frame(empty, in: panel))
        evidence["emptyPanel"] = rect(frame(panel, in: pane))
        try export(empty, "empty")
        try export(search, "query")
        let manager = try need(field.layoutManager, "no search layout")
        manager.ensureLayout(for: try need(field.textContainer, "no search container"))
        let line = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let origin = frame(field, in: search).origin
        let first = manager.location(forGlyphAt: 0)
        evidence["font"] = field.font?.fontName
        evidence["text"] = [origin.x + field.textContainerOrigin.x + first.x,
                            origin.y + field.textContainerOrigin.y + line.minY + first.y, line.height]
        if capture != nil {
            replace(String(repeating: "0123456789", count: 13) + "尾")
            field.keyDown(with: try key(115, "\u{f729}", in: window))
            evidence["home"] = [field.selectedRange().location, Int(field.visibleRect.minX)]
            field.keyDown(with: try key(119, "\u{f72b}", in: window))
            evidence["end"] = [field.selectedRange().location, Int(field.visibleRect.minX)]
            replace("abcd")
            field.setSelectedRange(NSRange(location: 1, length: 2))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("首行\r\n次行", forType: .string)
            try check(field.readSelection(from: board, type: .string), "paste")
            evidence["paste"] = field.string
            evidence["pasteSelection"] = [field.selectedRange().location, field.selectedRange().length]
        }
        window.sendEvent(g)
        try check(field.string.isEmpty, "query not cleared")
        try check(table.numberOfRows == expected.count, "rows missing after clear")
        evidence["tailAfter"] = try tailPosition()
        evidence["scrollAfter"] = reader.visibleRect.minY
        try check(try stationary(), "clearing changed reader")
        field.insertText("Gamma", replacementRange: field.selectedRange())
        field.keyDown(with: try key(125, "\u{f701}", in: window))
        let preReopenHeap = heapInUse()
        let reopenStarted = clock.now
        window.sendEvent(g)
        evidence["selectedAfterReopen"] = table.selectedRow
        let resetQuery = field.string.isEmpty && table.numberOfRows == expected.count && window.firstResponder === field
        evidence["reopenFilteredMs"] = ms(reopenStarted.duration(to: clock.now))
        evidence["reopenFilteredNetHeap"] = heapInUse() - preReopenHeap
        field.setSelectedRange(NSRange(location: 0, length: field.string.utf16.count))
        field.insertText("回答标记乙", replacementRange: field.selectedRange())
        field.keyDown(with: try key(48, "\u{19}", modifiers: .shift, in: window))
        evidence["completion"] = [field.selectedRange().location, field.selectedRange().length]
        let backtabCompletes = field.string == "Alpha" && window.firstResponder === field

        let point = ball.convert(NSPoint(x: ball.bounds.midX, y: ball.bounds.midY), to: nil)
        let escape = try key(53, "\u{1b}", in: window)
        window.sendEvent(g)
        NSApp.postEvent(escape, atStart: true)
        try await Task.sleep(for: .milliseconds(35))
        let escapeFocusBall = panel.isHidden && window.firstResponder === ball
        let escapeKeepsScroll = try stationary()
        if !panel.isHidden { ball.performClick(nil) }
        window.makeFirstResponder(composer)
        NSApp.postEvent(try mouse(.leftMouseUp, at: point, in: window), atStart: true)
        window.sendEvent(try mouse(.leftMouseDown, at: point, in: window))
        let clickKeepsComposer = !panel.isHidden && window.firstResponder === composer
        NSApp.postEvent(escape, atStart: true)
        try await Task.sleep(for: .milliseconds(35))
        let composerEscapeFocusBall = panel.isHidden && window.firstResponder === ball
        window.makeFirstResponder(ball)
        if !panel.isHidden { ball.performClick(nil) }
        ball.performClick(nil)
        let toggleKeepsBall = !panel.isHidden && window.firstResponder === ball
        window.sendEvent(g)
        field.setSelectedRange(NSRange(location: 0, length: field.string.utf16.count))
        field.insertText("Alpha", replacementRange: field.selectedRange())
        let tableFocused = window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let preCommitHeap = heapInUse()
        let tableCommitStarted = clock.now
        table.keyDown(with: try key(36, "\r", in: window))
        let tableReturnJumps = tableFocused && panel.isHidden
        evidence["tableCommitMs"] = ms(tableCommitStarted.duration(to: clock.now))
        try await Task.sleep(for: .milliseconds(35))
        let tableJumpFocusWindow = window.firstResponder === window
        evidence["tableCommitSettledMs"] = ms(tableCommitStarted.duration(to: clock.now))
        evidence["tableCommitNetHeap"] = heapInUse() - preCommitHeap
        let keyboard = ["resetQuery": resetQuery, "backtabCompletes": backtabCompletes, "escapeFocusBall": escapeFocusBall,
                        "escapeKeepsScroll": escapeKeepsScroll, "clickKeepsComposer": clickKeepsComposer,
                        "composerEscapeFocusBall": composerEscapeFocusBall, "toggleKeepsBall": toggleKeepsBall,
                        "tableReturnJumps": tableReturnJumps, "tableJumpFocusWindow": tableJumpFocusWindow]
        evidence["keyboard"] = keyboard
        let parity = CommandLine.arguments.contains("--keyboard-parity")
        if parity {
            try check(keyboard.values.allSatisfy { $0 }, "bookmark keyboard route: \(keyboard)")
            let expectedRects = [
                "heading": [13.0, 13, 334, 19.95], "query": [13, 40.95, 334, 30.25],
                "order": [227, 87.2, 120, 21.96], "clip": [14, 114.16, 318, 116],
                "row0": [14, 114.16, 318, 39.29], "row1": [14, 153.45, 318, 39.29]
            ]
            for (name, expectedRect) in expectedRects {
                let actual = geometry[name] ?? []
                try check(actual.count == 4 && zip(actual, expectedRect).allSatisfy { abs($0 - $1) < 0.8 },
                          "wrong \(name) bounds: \(actual), expected \(expectedRect)")
            }
        }

        window.makeFirstResponder(composer)
        if !panel.isHidden { ball.performClick(nil) }
        window.sendEvent(g)
        window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.keyDown(with: try key(115, "\u{f729}", modifiers: .function, in: window))
        let pageHeap = heapInUse(), pageStart = clock.now
        var pages = [[CGFloat(table.selectedRow), clip.bounds.minY]]
        for code in [UInt16(121), 121, 121, 116] {
            let character = code == 121 ? "\u{f72d}" : "\u{f72c}"
            table.keyDown(with: try key(code, character, modifiers: .function, in: window))
            pages.append([CGFloat(table.selectedRow), clip.bounds.minY])
        }
        evidence["pageMs"] = ms(pageStart.duration(to: clock.now))
        try await Task.sleep(for: .milliseconds(60))
        evidence["pageSettledMs"] = ms(pageStart.duration(to: clock.now))
        evidence["pageHeap"] = heapInUse() - pageHeap
        evidence["pageControls"] = controls(pane)
        evidence["pages"] = pages
        if capture != nil {
            evidence["fifthRow"] = try rowBoxes(4)
            try export(panel, "paged")
            let row = try need(table.view(atColumn: 0, row: 4, makeIfNecessary: false), "no selected row")
            try export(row, "selected")
            let selectedRow = try need(table.rowView(atRow: 4, makeIfNecessary: false), "missing selected background")
            try export(selectedRow, "active")
            window.makeFirstResponder(search)
            try export(selectedRow, "inactive")
            let scroll = try need(table.enclosingScrollView, "list viewport")
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            let cg = try need(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                      wheel1: -1, wheel2: 0, wheel3: 0), "wheel notch")
            scroll.scrollWheel(with: try need(NSEvent(cgEvent: cg), "wheel event"))
            let rail = try need(listRail, "list rail")
            evidence["wheel"] = [clip.bounds.minY, rail.rect(for: .knob).minY, rail.rect(for: .knob).height]
            evidence["wheelRow"] = try rowBoxes(3)
            try check(window.firstResponder === search.currentEditor(), "wheel moved focus")
        }
        if parity {
            try check(pages.map { $0[0] } == [0, 1, 3, 5, 4] &&
                      zip(pages.map { $0[1] }, [0.0, 0.0, 78.58, 157.16, 157.16]).allSatisfy { abs($0 - $1) < 0.6 },
                      "list paging diverged: \(pages)")
        }

        if parity {
            window.makeFirstResponder(search)
            let input = try need(search.currentEditor() as? NSTextView, "missing sorter query editor")
            input.insertText("回答标记", replacementRange: input.selectedRange())
            window.makeFirstResponder(order)
            order.keyDown(with: try key(118, "\u{f707}", modifiers: .function, in: window))
            let popup = try need(window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.BookmarkSortChoices" },
                                 "F4 did not open the bookmark sorter")
            if capture != nil {
                let option = try need(popup.firstResponder as? NSView,"order option")
                try export(option,"order-option")
                try check(abs(option.frame.height - 25.96) < 0.005 && abs(option.frame.width - 118) < 0.005,
                          "sort option geometry \(option.frame)")
            }
            let anchor = window.convertToScreen(order.convert(order.bounds, to: nil))
            evidence["popup"] = [popup.frame.minX - anchor.minX, anchor.maxY - popup.frame.maxY,
                                 popup.frame.width, popup.frame.height]
            try check(abs(popup.frame.minX - anchor.minX) < 0.6 && abs(popup.frame.maxY - anchor.minY) < 0.6 &&
                      abs(popup.frame.width - 120) < 0.6 && abs(popup.frame.height - 53.92) < 0.6,
                      "sort popup \(popup.frame), anchor \(anchor), geometry \(evidence["geometry"] ?? "")")
            NSApp.postEvent(try key(119, "\u{f72b}", modifiers: .function, in: window), atStart: true)
            try await Task.sleep(for: .milliseconds(25))
            try check((popup.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.BookmarkOrder.alphabetical" &&
                      order.indexOfSelectedItem == 0 && labels(table) == ["Gamma", "Alpha"],
                      "End did not move only the sort highlight")
            NSApp.postEvent(escape, atStart: true)
            try await Task.sleep(for: .milliseconds(25))
            try check(panel.isHidden && popup.parent == nil && window.firstResponder === ball && order.indexOfSelectedItem == 0,
                      "Escape from the sort list missed the ball or changed sort")
            window.makeFirstResponder(composer)
            window.sendEvent(g)
            let refocused = try need(search.currentEditor() as? NSTextView, "missing reopened query")
            refocused.insertText("回答标记", replacementRange: refocused.selectedRange())
            window.makeFirstResponder(order)
            order.keyDown(with: try key(119, "\u{f72b}", modifiers: .function, in: window))
            try check(order.indexOfSelectedItem == 1 && window.firstResponder === order &&
                      search.stringValue == "回答标记" && labels(table) == ["Alpha", "Gamma"],
                      "closed End did not commit sorting with the same filter and focus")
        }

        window.makeFirstResponder(composer)
        if !panel.isHidden { ball.performClick(nil) }
        window.sendEvent(g)
        order.selectItem(at: 1)
        _ = order.sendAction(order.action, to: order.target)
        let alphabetical = labels(table)
        try check(alphabetical.count == expected.count && alphabetical.firstIndex(of: "Alpha")! < alphabetical.firstIndex(of: "Gamma")!,
                  "alphabetical sort did not reorder the names")
        let windowsAlphabetical = ["表格", "第2问", "公式", "末节", "Alpha", secondTitle, "Gamma", "Zulu"]
        if Locale.current.language.languageCode?.identifier == "zh" {
            try check(alphabetical == windowsAlphabetical, "different dictionary order from the Chinese Windows build")
        }
        field.insertText("回答标记乙", replacementRange: field.selectedRange())
        try check(labels(table) == ["Alpha"], "quote search did not match only Alpha")
        field.keyDown(with: try key(125, "\u{f701}", modifiers: [.function, .numericPad], in: window))
        try check(table.selectedRow == 0, "arrow did not select the result")
        field.keyDown(with: try key(48, "\t", in: window))
        try check(field.string == "Alpha", "Tab did not complete the label")
        let keptSelection = reader.selectedRange()
        field.keyDown(with: try key(36, "\r", in: window))
        try check(panel.isHidden && reader.selectedRange() == keptSelection, "Enter did not jump and preserve selection")
        let hit = (reader.string as NSString).range(of: "回答标记乙")
        let box = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: hit, actualRange: nil)), from: nil)
        let top = box.minY - (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0)
        try check(abs(top - 24) < 1.0, "bookmark at \(top), expected 24 points from the viewport top")
        try await Task.sleep(for: .milliseconds(35))
        let queryJumpFocusWindow = window.firstResponder === window
        evidence["queryJumpFocusWindow"] = queryJumpFocusWindow
        if parity {
            try check(queryJumpFocusWindow, "a search jump must clear focus to the window")
            window.sendEvent(g)
            try check(panel.isHidden, "the shortcut reopened from bare window focus")
            reader.scrollRangeToVisible(tail)
            window.makeFirstResponder(composer)
            window.sendEvent(g)
            let mouseQuery = try need(search.currentEditor() as? NSTextView, "missing query before mouse jump")
            mouseQuery.insertText("Alpha", replacementRange: mouseQuery.selectedRange())
            pane.layoutSubtreeIfNeeded()
            let row = try need(table.view(atColumn: 0, row: 0, makeIfNecessary: true), "missing mouse jump target")
            let hitPoint = row.convert(NSPoint(x: row.bounds.minX + 20, y: row.bounds.midY), to: nil)
            let hitView = pane.hitTest(pane.convert(hitPoint, from: nil))
            NSApp.postEvent(try mouse(.leftMouseUp, at: hitPoint, in: window), atStart: true)
            window.sendEvent(try mouse(.leftMouseDown, at: hitPoint, in: window))
            try await Task.sleep(for: .milliseconds(35))
            let clickedBox = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: hit, actualRange: nil)), from: nil)
            let clickedTop = clickedBox.minY - (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0)
            try check(panel.isHidden && window.firstResponder === window && abs(clickedTop - 24) < 1,
                      "click \(String(describing: hitView.map { type(of: $0) })) at \(hitPoint), hidden=\(panel.isHidden), focus=\(String(describing: window.firstResponder.map { type(of: $0) })), targetTop=\(clickedTop)")
            evidence["mouseJumpTopInset"] = clickedTop
        }

        window.makeFirstResponder(reader)
        window.sendEvent(try key(5, "g", modifiers: .control, in: window))
        let reopenedField = try need(search.currentEditor() as? NSTextView, "reopen did not focus search")
        reopenedField.insertText("Alpha", replacementRange: reopenedField.selectedRange())
        _ = table.view(atColumn: 0, row: 0, makeIfNecessary: true)
        let remove = try need(views(table).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "删除标签 Alpha" },
                              "no remove affordance for the row")
        _ = window.makeFirstResponder(remove)
        table.deselectAll(nil)
        remove.keyDown(with:try key(36,"\r",in:window))
        try await eventually("removal updated the actual bookmark list") { table.numberOfRows == 0 }
        try check(panel.isHidden == false, "removing one label closed the panel")
        try check(search.currentEditor() === window.firstResponder,"empty list lost search focus")
        let persistedAfterDelete = try await read(root)
        try check(persistedAfterDelete.bookmarks?.contains { $0.label == "Gamma" } == true &&
                  persistedAfterDelete.bookmarks?.count == 7, "deletion changed another bookmark")

        let moved = NSPoint(x: point.x - 100, y: point.y - 45)
        try check(pane.hitTest(pane.convert(point, from: nil)) === ball, "AppKit did not hit the bookmark button at its center")
        NSApp.postEvent(try mouse(.leftMouseUp, at: moved, in: window), atStart: true)
        NSApp.postEvent(try mouse(.leftMouseDragged, at: moved, in: window), atStart: true)
        window.sendEvent(try mouse(.leftMouseDown, at: point, in: window))
        let movedFrame = frame(ball, in: pane)
        try check(panel.isHidden && abs(movedFrame.minX - originalFrame.minX + 100) < 1 &&
                  abs(movedFrame.minY - originalFrame.minY - 45) < 1,
                  "drag at the bookmark moved from \(originalFrame) to \(movedFrame), panel hidden: \(panel.isHidden)")
        controller.close()
        await controller.finishCleanup()
        let saved = try await read(root)
        (pane, controller) = mount()
        try await ready(pane)
        let coldBall = try need(find("TeXeed.AIBookmarkBall", in: pane, as: NSButton.self), "ball missing after reopen")
        let coldFrame = frame(coldBall, in: pane)
        _ = window.makeFirstResponder(coldBall)
        coldBall.performClick(nil)
        try check(pane.moveConversationFocus(reverse:false),"ball did not enter search")
        let coldSearch = try need(find("TeXeed.AIBookmarkSearch",in:pane,as:NSTextField.self),"missing search")
        let noMatch = try need(coldSearch.currentEditor() as? NSTextView,"missing search editor")
        noMatch.insertText("无匹配的书签",replacementRange:noMatch.selectedRange())
        noMatch.keyDown(with:try key(48,"\t",in:window))
        let coldOrder = try need(find("TeXeed.AIBookmarkOrder",in:pane,as:NSPopUpButton.self),"missing order")
        try check(window.firstResponder === coldOrder,"empty result tab missed order")
        try check(pane.moveConversationFocus(reverse:false) && window.firstResponder is AIReadingTextView,"empty result tab missed history")
        coldBall.performClick(nil)
        coldBall.performClick(nil)
        let small = try need(find("TeXeed.AIBookmarkPanel",in:pane,as:NSView.self),"missing reopened panel")
        _ = window.makeFirstResponder(coldOrder)
        try check(pane.moveConversationFocus(reverse:false) && window.firstResponder is NSTableView,"missing list stop")
        try check(pane.moveConversationFocus(reverse:false) && (window.firstResponder as? NSButton)?.title == "×","missing delete stop")
        try check(pane.moveConversationFocus(reverse:true) && window.firstResponder is NSTableView,"reverse to list")
        try check(pane.moveConversationFocus(reverse:true) && window.firstResponder === coldOrder,"reverse to order")
        for _ in 0..<3 { try check(pane.moveConversationFocus(reverse:false),"list tab") }
        try check(window.firstResponder is AIReadingTextView,"delete tab missed reader")
        small.setFrameSize(NSSize(width:360,height:176.71))
        small.layoutSubtreeIfNeeded()
        let outer = try need(find("TeXeed.AIBookmarkOuterRail",in:small,as:NSScroller.self),"missing outer rail")
        try check(abs(outer.frame.height - 150.71) < 0.01 && outer.frame.width == 14,"short viewport")
        let outerClip = try need(small.subviews.first { !($0 is NSScroller) },"missing outer clip")
        if capture != nil {
            window.makeFirstResponder(coldOrder)
            try check(pane.moveConversationFocus(reverse:false),"tab to clipped list")
            let focusedTable = try need(window.firstResponder as? NSTableView,"clipped table")
            focusedTable.keyDown(with:try key(115,"\u{f729}",modifiers:.function,in:window))
            focusedTable.keyDown(with:try key(125,"\u{f701}",modifiers:.function,in:window))
            try check(abs(outerClip.bounds.minY-29.03)<0.005,"second row offset \(outerClip.bounds.minY)")
            try check(pane.moveConversationFocus(reverse:true) && pane.moveConversationFocus(reverse:true),"reverse search")
            try check(abs(outerClip.bounds.minY-27.95)<0.005,"search offset \(outerClip.bounds.minY)")
        }
        let wheel = try need(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-1,wheel2:0,wheel3:0),"wheel")
        for _ in 0..<2 { small.scrollWheel(with:try need(NSEvent(cgEvent:wheel),"native wheel")) }
        try check(abs(outerClip.bounds.minY - 67.45) < 0.6,"outer bottom")
        coldBall.performClick(nil)
        try check(abs(coldFrame.minX - movedFrame.minX) < 1 && abs(coldFrame.minY - movedFrame.minY) < 1,
                  "reopen lost the bookmark ball position")
        try check(!NSApp.isActive && front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "the hidden AppKit test changed the foreground")
        evidence["documentOrder"] = documentOrder
        evidence["alphabeticalOrder"] = alphabetical
        evidence["targetTopInset"] = top
        evidence["ball"] = rect(originalFrame)
        evidence["panel"] = rect(panelFrame)
        evidence["draggedBall"] = rect(movedFrame)
        evidence["coldBall"] = rect(coldFrame)
        evidence["draftPreserved"] = saved.draft == "保留主输入草稿"
        if parity {
            window.setContentSize(NSSize(width: 430, height: 700))
            let narrowComposer = try need(views(pane).compactMap { $0 as? NSTextView }.first { $0.string == saved.draft },
                                          "missing narrow pane composer")
            window.makeFirstResponder(narrowComposer)
            window.sendEvent(g)
            pane.layoutSubtreeIfNeeded()
            let narrowPanel = try need(find("TeXeed.AIBookmarkPanel", in: pane, as: NSView.self), "missing narrow bookmark panel")
            let narrowOrder = try need(find("TeXeed.AIBookmarkOrder", in: narrowPanel, as: NSView.self), "missing narrow sorter")
            let narrow = rect(frame(narrowOrder, in: narrowPanel))
            try check(zip(narrow, geometry["order"] ?? []).allSatisfy { abs($0 - $1) < 0.6 },
                      "narrow pane changed sorter geometry: \(narrow)")
            evidence["narrowSorter"] = narrow
        }
        controller.close()
        await controller.finishCleanup()
        return evidence

        func mount() -> (AIWorkspaceView, AIWorkspaceController) {
            let view = AIWorkspaceView(frame: window.contentLayoutRect)
            window.contentView = view
            view.applyTheme(dark: !light)
            let controller = AIWorkspaceController(view: view, window: window)
            controller.show(root: root, selecting: "root")
            return (view, controller)
        }
    }

    private static func ready(_ pane: AIWorkspaceView) async throws {
        try await eventually("saved turn and composer") {
            pane.layoutSubtreeIfNeeded()
            return views(pane).compactMap { $0 as? NSTextView }.contains { $0.string == "保留主输入草稿" } &&
                views(pane).compactMap { $0 as? AIReadingTextView }.contains { $0.string.contains("尾段 30.") }
        }
    }

    private static func read(_ root: String) async throws -> AIConversation {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        let book: AINotebook = try await Bridge.required(request)
        return try need(book.conversations.first(where: { $0.id == "root" }), "missing saved conversation")
    }

    private static func find<T: NSView>(_ name: String, in pane: NSView, as: T.Type) -> T? {
        views(pane).compactMap { $0 as? T }.first {
            $0.accessibilityIdentifier() == name && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func controls(_ root: NSView) -> Int {
        views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func labels(_ table: NSTableView) -> [String] {
        (0..<table.numberOfRows).compactMap { row in
            guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: true),
                  let label = views(view).compactMap({ $0 as? NSTextField }).first else { return nil }
            return label.stringValue.components(separatedBy: "  ").first
        }
    }

    private static func frame(_ view: NSView, in pane: NSView) -> NSRect {
        let box = pane.convert(view.bounds, from: view)
        return NSRect(x: box.minX, y: pane.isFlipped ? box.minY : pane.bounds.maxY - box.maxY,
                      width: box.width, height: box.height)
    }

    private static func rect(_ box: NSRect) -> [CGFloat] { [box.minX, box.minY, box.width, box.height] }

    private static func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), "could not make key")
    }

    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1), "could not make pointer event")
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func heapInUse() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func eventually(_ reason: String, _ ready: () -> Bool) async throws {
        for _ in 0..<220 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "timed out waiting for " + reason)
    }

    private static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func check(_ result: Bool, _ reason: String) throws {
        if !result { throw Failure(errorDescription: reason) }
    }
}
