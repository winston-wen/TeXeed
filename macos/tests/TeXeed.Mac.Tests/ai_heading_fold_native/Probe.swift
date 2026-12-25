import AppKit
import CoreText

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let mode = CommandLine.arguments[1]
        let path = CommandLine.arguments[2]
        let environment = ProcessInfo.processInfo.environment
        let width = environment["TEXEED_HEADING_WIDTH"].flatMap(Int.init) ?? 876
        let window = NSWindow(contentRect: NSRect(x: -1700, y: 30, width: mode == "--mixed" ? CGFloat(width) : 620, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        if mode == "--mixed" { pane.applyTheme(dark: environment["TEXEED_HEADING_LIGHT"] != "1") }
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing native reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "missing native composer")
        let scroll = try require(reader.enclosingScrollView, "missing reader scroll view")
        let before = heap()
        let start = ContinuousClock.now
        controller.show(root: path, selecting: "root")
        try await until("notebook loaded") { reader.string.contains(mode == "--mixed" ? "主标题" : "父标题") && composer.string == "保留现有草稿" }
        pane.layoutSubtreeIfNeeded()
        let loaded = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(300))
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let values: [String: Double] = ["loadedMilliseconds": loaded, "settledMilliseconds": milliseconds(since: start),
                                       "netHeapBytes": Double(heap() - before), "visibleViews": Double(visible.count),
                                       "visibleControls": Double(visible.filter { $0 is NSControl }.count),
                                       "projectedCharacters": Double(reader.string.utf16.count),
                                       "projectsExistingFold": reader.string.contains("隐藏独立正文") ? 0 : 1]
        let sample = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        print(String(decoding: sample, as: UTF8.self))
        if mode == "--measure" { return }

        func range(_ text: String) -> NSRange { (reader.string as NSString).range(of: text) }
        func line(_ text: String) throws -> NSRect {
            let chars = range(text)
            guard chars.location != NSNotFound, let layout = reader.layoutManager else {
                throw Failure("heading text missing: " + text)
            }
            layout.ensureLayout(forCharacterRange: chars)
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            return layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func charBox(_ text: String) throws -> NSRect {
            try charBox(range(text))
        }
        func charBox(_ chars: NSRange) throws -> NSRect {
            guard chars.location != NSNotFound, let layout = reader.layoutManager, let container = reader.textContainer else {
                throw Failure("heading text missing for \(chars)")
            }
            layout.ensureLayout(forCharacterRange: chars)
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func center(_ text: String) throws {
            let row = try line(text)
            let clip = scroll.contentView
            let target = NSRect(origin: NSPoint(x: clip.bounds.minX, y: row.midY - clip.bounds.height / 2), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func click(_ text: String) throws { try click(box: charBox(text)) }
        func click(box: NSRect, count: Int = 1) throws {
            let point = reader.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count,
                                                       pressure: 1), "cannot create native press")
            let up = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count,
                                                     pressure: 0), "cannot create native release")
            NSApp.postEvent(up, atStart: true)
            reader.mouseDown(with: down)
            if let pending = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                reader.mouseUp(with: pending)
            }
        }

        if mode == "--mixed" {
            try center("子标题")
            func formula(_ source: String) -> NSRange? {
                guard let storage = reader.textStorage else { return nil }
                var found: NSRange?
                storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { raw, range, stop in
                    guard let group = raw as? AIFormulaGroup, group.specification.source == source, group.isResolved else { return }
                    found = range
                    stop.pointee = true
                }
                return found
            }
            try await until("resolved inline TeX in headings and prose") {
                ["x^2", "a+b", "y_1"].allSatisfy { formula($0) != nil }
            }
            func glyph(_ chars: NSRange) throws -> [String: Any] {
                let layout = try require(reader.layoutManager, "layout manager")
                let container = try require(reader.textContainer, "container")
                let storage = try require(reader.textStorage, "text storage")
                try check(chars.location != NSNotFound, "glyph missing")
                layout.ensureLayout(forCharacterRange: chars)
                let index = layout.glyphIndexForCharacter(at: chars.location)
                let line = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
                let location = layout.location(forGlyphAt: index)
                let values = storage.attributes(at: chars.location, effectiveRange: nil)
                let attachmentBaseline = (values[.attachment] as? NSTextAttachment)?.bounds.minY ?? 0
                let origin = reader.convert(reader.textContainerOrigin, to: pane)
                let box = layout.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: container)
                let color = (values[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
                return ["x": Double(origin.x + line.minX + location.x),
                        "lineY": Double(line.minY), "baselineY": Double(line.minY + location.y + attachmentBaseline),
                        "font": (values[.font] as? NSFont)?.fontName ?? "",
                        "size": (values[.font] as? NSFont)?.pointSize ?? 0,
                        "color": color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? [],
                        "box": [box.minX, box.minY, box.width, box.height]]
            }
            func sample() throws -> [String: Any] {
                var result: [String: Any] = [:]
                for value in ["[7:1]", "主标题", " 接公式", "正文公式", "(1)", "[7:1.1]", "子标题", " 子段"] {
                    result[value] = try glyph(range(value))
                }
                for value in ["x^2", "a+b", "y_1"] {
                    result[value] = try glyph(try require(formula(value), "inline TeX " + value))
                }
                return result
            }
            func pointer(_ box: NSRect) -> String {
                String(describing: reader.readingPointer(at: NSPoint(x: box.midX, y: box.midY)))
            }
            let headingLine = try line("主标题")
            let trailing = NSRect(x: reader.visibleRect.maxX - 42, y: headingLine.midY, width: 0, height: 0)
            let titlePoints = try [
                "marker": charBox("[7:1]"), "label": charBox("主标题"),
                "formula": charBox(require(formula("x^2"), "heading formula")),
                "trailing": trailing, "prose": charBox("正文公式")
            ]
            var pointers = ["ordinary": titlePoints.mapValues(pointer)]
            let initial = try sample()
            try check(reader.string.contains("二级说明"), "fixture unexpectedly started with a folded subheading")
            let gestureStart = ContinuousClock.now
            try click("子标题")
            try check(reader.string.contains("（已折叠）") && !reader.string.contains("二级说明"), "mouse did not fold subheading")
            let folded = try glyph(range("（已折叠）"))
            pointers["ordinary"]?["foldedHint"] = pointer(try charBox("（已折叠）"))
            try click("子标题")
            let clickPair = milliseconds(since: gestureStart)
            try check(reader.string.contains("二级说明"), "second pointer activation did not reopen the heading")
            try click("子标题")
            let expected = environment["TEXEED_HEADING_PARITY"] == "1"
            let ready = ContinuousClock.now
            func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) throws {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                         characters: characters, charactersIgnoringModifiers: characters,
                                                         isARepeat: false, keyCode: code), "key event")
                window.firstResponder?.keyDown(with: event)
            }
            func focused(_ identifier: String) -> Bool {
                (window.firstResponder as? NSView)?.accessibilityIdentifier() == identifier
            }
            func metric(_ text: String, _ key: String) throws -> Double {
                try require((initial[text] as? [String: Any])?[key] as? Double, "missing metric " + text + " " + key)
            }
            func delta(_ a: String, _ b: String) throws -> Double {
                try metric(a, "baselineY") - metric(b, "baselineY")
            }
            let sameLine = try [delta("x^2", "主标题"), delta("a+b", "正文公式"), delta("y_1", "子标题"), delta("(1)", "正文公式")]
            let marker = try [delta("[7:1]", "主标题"), delta("[7:1.1]", "子标题")]
            let pitch = try [delta("正文公式", "主标题"), delta("子标题", "正文公式")]
            let x = try ["[7:1]", "主标题", "正文公式", "(1)", "子标题", "x^2", "y_1"].map { try metric($0, "x") }
            var focusSteps: [String] = []
            // Run the same gestures for both builds; only the candidate must match KUMA.
            let heading = "TeXeed.AI.HeadingLink"
            let footer = "TeXeed.AI.ReplyTimestamp"
            func checkFocus(_ description: String, actual: Bool) throws {
                focusSteps.append(description + ":" + (actual ? "matched" : "different"))
                if expected { try check(actual, description) }
            }
            let foldedY = try line("子标题").minY - scroll.documentVisibleRect.minY
            try checkFocus("click focuses title hyperlink", actual: focused(heading))
            try key(49, " ")
            try checkFocus("Space does not open the focused heading", actual: focused(heading) && !reader.string.contains("二级说明"))
            try key(36, "\r")
            try checkFocus("Enter opens the same heading without moving it",
                           actual: focused(heading) && reader.string.contains("二级说明")
                           && abs((try line("子标题").minY) - scroll.documentVisibleRect.minY - foldedY) < 0.55)
            try click("正文公式")
            try checkFocus("prose focus is reader", actual: window.firstResponder === reader)
            try key(48, "\t")
            try checkFocus("Tab from prose skips heading and equation reference", actual: focused(footer))
            try key(48, "\t")
            let question = range("Question next")
            try checkFocus("Tab from reply focuses next question",
                           actual: window.firstResponder === reader && NSLocationInRange(reader.selectedRange().location, question))
            try center("子标题")
            try click("子标题")
            try key(48, "\t", flags: .shift)
            try checkFocus("Shift+Tab from heading focuses reader", actual: window.firstResponder === reader)
            try key(48, "\t", flags: .shift)
            try checkFocus("Shift+Tab from that reader focuses sent time", actual: focused("TeXeed.AI.FoldTurnTimestamp"))
            try center("主标题")
            let tex = try require(formula("x^2"), "heading formula")
            let manager = try require(reader.layoutManager, "layout manager")
            let container = try require(reader.textContainer, "container")
            let gly = manager.glyphRange(forCharacterRange: tex, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: gly, in: container)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            let previousY = scroll.documentVisibleRect.minY
            try click(box: box)
            try checkFocus("clicking inline TeX folds its owning heading without changing the viewport",
                           actual: focused(heading) && !reader.string.contains("正文公式")
                               && abs(scroll.documentVisibleRect.minY - previousY) < 0.55)
            if expected {
                func matches(_ actual: [Double], _ reference: [Double], tolerance: Double = 0.1) -> Bool {
                    zip(actual, reference).allSatisfy { abs($0.0 - $0.1) <= tolerance }
                }
                try check(matches(x, [56, 103.27, 56, 217.98, 118.96667, 161.51667, 177.21333]),
                          "Windows horizontal baselines: \(x)")
                try check(matches(sameLine, [0, 0, 0, 0]) && matches(marker, [-0.63, -0.57667]),
                          "TeX / reference / marker baseline mismatch: \(sameLine) / \(marker)")
                try check(matches(pitch, [38.12333, 38.12334]), "title, body, subtitle pitch: \(pitch)")
                try check(abs((folded["x"] as? Double ?? 0) - 236.36) < 0.1 &&
                           abs((folded["baselineY"] as? Double ?? 0) - (try metric("子标题", "baselineY"))) < 0.1,
                          "folded hint x or baseline")
                let hexes = environment["TEXEED_HEADING_LIGHT"] == "1"
                    ? [0x8b6428, 0x1f2328, 0x0969da, 0x656d76] : [0xd8c09b, 0xfff1f3, 0xf9cc6c, 0xc3b7b8]
                for (record, target) in zip([initial["[7:1]"], initial["主标题"], initial["(1)"], folded], hexes) {
                    let colors = try require((record as? [String: Any])?["color"] as? [CGFloat], "paint samples")
                    let expected = [16, 8, 0].map { Double(target >> $0 & 0xff) / 255 }
                    try check(matches(colors.map { Double($0) }, expected, tolerance: 0.005), "reading theme brushes")
                }
            }
            let dispatched = milliseconds(since: ready)
            try await Task.sleep(for: .milliseconds(110))
            let finalViews = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let settled = milliseconds(since: ready)
            let finalHeap = heap()
            let title = try charBox("主标题")
            // The second release of a double-click can meet the same link after a reflow.
            try click(box: title)
            let reopened = reader.string.contains("正文公式")
            try click(box: title, count: 2)
            let doubleClickCloses = reopened && !reader.string.contains("正文公式")
            if expected { try check(doubleClickCloses, "both releases of a title double-click must activate") }
            if !doubleClickCloses, reader.string.contains("正文公式") {
                reader.setSelectedRange(NSRange(location: range("主标题").location, length: 0))
                try click("主标题")
            }

            func secondary(_ type: NSEvent.EventType) throws -> NSEvent {
                let point = reader.convert(NSPoint(x: trailing.midX, y: trailing.midY), to: nil)
                return try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 2,
                                                       clickCount: 1, pressure: type == .rightMouseUp ? 0 : 1), "right click event")
            }
            let oldSelection = range("主标题")
            _ = window.makeFirstResponder(composer)
            reader.setSelectedRange(oldSelection)
            reader.rightMouseDown(with: try secondary(.rightMouseDown))
            func answerMenu() -> NSWindow? {
                window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" }
            }
            let rightPressMatches = window.firstResponder === reader && answerMenu() == nil &&
                reader.selectedRange() == NSRange(location: oldSelection.location, length: 0)
            reader.rightMouseUp(with: try secondary(.rightMouseUp))
            let rightReleaseMatches = window.firstResponder === reader && answerMenu()?.canBecomeKey == false
            let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "Escape event")
            NSApp.postEvent(escape, atStart: true)
            try await until("dismissed answer context menu") { answerMenu() == nil }
            if expected {
                try check(rightPressMatches && rightReleaseMatches && window.firstResponder === reader,
                          "answer right-click focus, selection or popup timing diverged")
            }
            pane.beginAnnotation()
            pointers["marking"] = try [
                "marker": pointer(charBox("[7:1]")), "label": pointer(charBox("主标题")),
                "formula": pointer(charBox(require(formula("x^2"), "folded heading formula"))),
                "foldedHint": pointer(charBox("（已折叠）")), "trailing": pointer(trailing)
            ]
            func markedGesture(from source: NSRect, to end: NSRect, name: String, startsOnHeading: Bool = true) throws -> [String: Any] {
                let start = reader.convert(NSPoint(x: source.midX, y: source.midY), to: nil)
                let finish = reader.convert(NSPoint(x: end.midX, y: end.midY), to: nil)
                func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1), "marked heading mouse event")
                }
                let before = reader.string.contains("正文公式")
                let timer = ContinuousClock.now
                NSApp.postEvent(try event(.leftMouseUp, at: finish), atStart: true)
                if start != finish {
                    NSApp.postEvent(try event(.leftMouseDragged, at: finish), atStart: true)
                }
                reader.mouseDown(with: try event(.leftMouseDown, at: start))
                let pressed = focused(heading) && reader.string.contains("正文公式") == before && reader.selectedRange().length == 0
                while let queued = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .default, dequeue: true) {
                    if queued.type == .leftMouseDragged { reader.mouseDragged(with: queued) }
                    else { reader.mouseUp(with: queued); break }
                }
                let changed = reader.string.contains("正文公式") != before
                if expected && startsOnHeading {
                    try check(pressed && changed && reader.annotationMarking && focused(heading) && reader.selectedRange().length == 0,
                              "marked \(name) failed focus-on-press or activation-on-release")
                }
                return ["name": name, "pressed": pressed, "foldChanged": changed, "marking": reader.annotationMarking,
                        "selected": reader.selectedRange().length, "milliseconds": milliseconds(since: timer)]
            }
            let markedViewport = scroll.documentVisibleRect.minY
            var markedGestures = [try markedGesture(from: charBox("（已折叠）"), to: charBox("（已折叠）"), name: "hint")]
            if reader.string.contains("正文公式") {
                let tex = try charBox(require(formula("x^2"), "heading formula in marking mode"))
                markedGestures.append(try markedGesture(from: tex, to: tex, name: "formula"))
                markedGestures.append(try markedGesture(from: charBox("[7:1]"), to: charBox("[7:1]"), name: "marker"))
                markedGestures.append(try markedGesture(from: charBox("主"), to: charBox("标题"), name: "inside drag"))
                markedGestures.append(try markedGesture(from: charBox("主标题"), to: charBox("主标题"), name: "label"))
                let edge = try charBox("主")
                let selectionEnd = NSRect(x: edge.minX - 1, y: edge.midY, width: 0, height: 0)
                let blankDrag = try markedGesture(from: trailing, to: selectionEnd, name: "outside drag", startsOnHeading: false)
                markedGestures.append(blankDrag)
                if expected {
                    try check(blankDrag["foldChanged"] as? Bool == false &&
                                reader.selectedRange().length > 0 && abs(scroll.documentVisibleRect.minY - markedViewport) < 0.55,
                              "drag from heading whitespace did not select the title with the fold intact")
                    try await until("the annotation popup from a drag starting in heading whitespace") {
                        window.childWindows?.contains { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationPopup" } == true
                    }
                }
            }
            if expected {
                try check(pointers["ordinary"] == ["marker": "link", "label": "link", "formula": "link",
                                                    "foldedHint": "link", "trailing": "text", "prose": "text"],
                          "ordinary title cursor matrix: \(pointers)")
                try check(pointers["marking"]?.values.allSatisfy { $0 == "pen" } == true, "title pen hit area")
            }
            pane.cancelAnnotation()
            let metrics: [String: Any] = ["geometry": initial, "foldedTag": folded, "focus": focusSteps,
                                         "clickPairMs": clickPair, "dispatchMs": dispatched, "settledMs": settled,
                                         "netHeapBytes": finalHeap - before, "visibleControls": finalViews.filter { $0 is NSControl }.count,
                                         "pointers": pointers,
                                         "doubleClickCloses": doubleClickCloses,
                                         "rightClick": ["press": rightPressMatches, "release": rightReleaseMatches],
                                         "markedGestures": markedGestures,
                                         "visibleViews": finalViews.count, "pitch": pitch, "markers": marker, "sameLine": sameLine]
            let sample = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
            print(String(decoding: sample, as: UTF8.self))
            controller.close()
            await controller.finishCleanup()
            return
        }
        if mode == "--reopen" {
            try check(reader.string.contains("[1:2.2.1]\u{2002}目标标题（已折叠）") &&
                      reader.string.contains("[1:2.1]\u{2002}兄弟标题（已折叠）") &&
                      reader.string.contains("[2:0.1]\u{2002}下一轮标题（已折叠）") && composer.string == "保留现有草稿",
                      "restart lost numbered headings, independent folds or draft")
            print("PASS fresh process restored WPF heading keys, individual folds and draft")
            return
        }
        try check(reader.string.contains("[1:1]\u{2002}独立标题（已折叠）") && reader.string.contains("[1:2]\u{2002}父标题（已折叠）") &&
                  !reader.string.contains("兄弟标题") && !reader.string.contains("# 父标题"), "headings were not projected from WPF state")
        try center("父标题")
        let closedY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try click("父标题")
        try check(reader.string.contains("[1:2.1]\u{2002}兄弟标题（已折叠）") && !reader.string.contains("隐藏兄弟正文"),
                  "single click did not open the parent or disturbed its sibling")
        let openY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try check(abs(openY - closedY) < 2, "heading moved from \(closedY) to \(openY) pt on open")
        try click("父标题")
        let reclosedY = try line("父标题").minY - scroll.documentVisibleRect.minY
        try check(abs(reclosedY - closedY) < 2 && !reader.string.contains("兄弟标题"), "heading did not close at its anchor")
        let raw = try require((try await notebook(path)).conversations.first?.turns.first?.segments.first, "missing original source")
        let quote = "目标标题"
        let chars = (raw.text as NSString).range(of: quote)
        let data = try JSONSerialization.data(withJSONObject: ["turnId": "turn-a", "segmentId": raw.id,
                                                                 "offset": chars.location, "length": chars.length,
                                                                 "quote": quote, "revision": raw.revision])
        let source = try JSONDecoder().decode(AIAnswerAnchor.self, from: data)
        pane.reveal(source)
        try check(reader.string.contains("[1:2.2.1]\u{2002}目标标题（已折叠）") &&
                  reader.string.contains("兄弟标题（已折叠）") && reader.string.contains("独立标题（已折叠）") &&
                  !reader.string.contains("隐藏目标正文") && !reader.string.contains("隐藏兄弟正文"),
                  "source reveal unfolded a sibling or the target heading itself")
        let selected = reader.selectedRange()
        try check(selected.length == chars.length && (reader.string as NSString).substring(with: selected) == quote,
                  "source anchor selected the wrong raw heading text")
        let viewport = scroll.documentVisibleRect
        let targetY = try charBox(quote).midY
        try check(abs(targetY - viewport.midY) < 2 && viewport.minY > 0, "source quote did not center in the same window")
        try check(pane.textView(reader, clickedOnLink: "texeed-turn:turn-b", at: 0) &&
                  reader.string.contains("[2:0.1]\u{2002}下一轮标题（已折叠）") && !reader.string.contains("隐藏下一轮正文"),
                  "turn navigation unfolded a heading it did not target")
        controller.close()
        await controller.finishCleanup()
        print("PASS same-window heading anchor \(closedY)→\(openY)→\(reclosedY) pt, source \(targetY - viewport.minY)/\(viewport.height) pt, and target-only turn jump")
    }

    static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "root"
        request.preserveActiveConversation = true
        return try await Bridge.required(request)
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try check(condition(), "timed out: " + label)
    }
}
