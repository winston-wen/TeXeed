import AppKit
import Darwin

@main @MainActor
private struct ConversationSearchProbe {
    struct Query: Decodable {
        let id: String
        let text: String
        let expected: [String]
        let before: [String]
    }

    struct Fixture: Decodable {
        let initialDraft: String
        let otherDraft: String
        let revisedTerm: String
        let queries: [Query]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let args = CommandLine.arguments
                let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
                let result = try await run(root: args[1], fixture: fixture, baseline: args.contains("--baseline"),
                                           formal: args.contains("--formal"))
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    private static func run(root: String, fixture: Fixture, baseline: Bool, formal: Bool) async throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let controls = CommandLine.arguments.contains("--controls")
        let measureGlyphs = CommandLine.arguments.contains("--glyphs")
        let width: CGFloat = measureGlyphs ? (CommandLine.arguments.contains("--narrow") ? 380 : 860) : controls ? 780 : 620
        let height: CGFloat = measureGlyphs ? 727 : controls ? 700 : 760
        let window = TeXeedWindow(contentRect: NSRect(x: -4200, y: 20, width: width + 500, height: height),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let host = try get(window.contentView, "native window content")
        let left = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let right = AIWorkspaceView(frame: NSRect(x: width, y: 0, width: 500, height: height))
        host.addSubview(left)
        host.addSubview(right)
        window.orderBack(nil)
        window.setContentSize(NSSize(width: width + 500, height: height))
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        let first = AIWorkspaceController(view: left, window: window)
        let second = AIWorkspaceController(view: right, window: window)
        first.show(root: root, selecting: "conversation-a")
        second.show(root: root, selecting: "conversation-b")
        let reader = try get(views(left).compactMap { $0 as? AIReadingTextView }.first, "AI transcript")
        let composer = try get(views(left).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "original composer")
        let otherComposer = try get(views(right).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "second composer")
        try await wait("two loaded conversations") { composer.string == fixture.initialDraft && otherComposer.string == fixture.otherDraft }
        let glyphTest = CommandLine.arguments.contains("--glyphs")
        try check(reader.string.contains(glyphTest ? "第一轮问题" : "撤稿旧词"), "Original transcript did not contain the saved answer")

        func search(_ pane: AIWorkspaceView) throws -> (AIMessageSearchBar, NSTextField, NSTextField) {
            pane.showSearch()
            let bar = try get(views(pane).compactMap { $0 as? AIMessageSearchBar }.first, "native AI find bar")
            let field = try get(views(bar).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "查找当前 AI 对话"
            }, "query field")
            let counter = try get(views(bar).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "查找结果"
            }, "match counter")
            try check(!bar.isHidden && AIWorkspaceView.focused(in: window) === pane, "Find focused a different pane")
            return (bar, field, counter)
        }
        func enter(_ text: String, into field: NSTextField) throws {
            try check(window.makeFirstResponder(field), "Could not focus the query")
            let editor = try get(field.currentEditor() as? NSTextView, "installed field editor")
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try check(editor.string.utf8.elementsEqual(text.utf8), "Native input silently changed the Unicode fixture")
        }
        func matches(_ pane: AIWorkspaceView) -> [String] {
            value("searchMatches", on: pane) ?? []
        }
        func selectedMatch() -> String? {
            let index: Int = value("searchIndex", on: left) ?? -1
            let ids = matches(left)
            return ids.indices.contains(index) ? ids[index] : nil
        }
        func state(_ id: String) -> AITurn? {
            let conversation: AIConversation? = value("current", on: left)
            return conversation?.turns.first { $0.id == id }
        }
        func invoke(_ item: NSButton) throws {
            let action = try get(item.action, "native find button selector")
            try check(NSApp.sendAction(action, to: item.target, from: item), "find action did not dispatch")
        }
        func escape(_ bar: AIMessageSearchBar, _ field: NSTextField, _ composer: NSTextView) throws {
            let editor = try get(field.currentEditor() as? NSTextView, "find Escape field editor")
            try check(bar.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) &&
                      bar.isHidden && window.firstResponder === composer, "Escape did not return to its own composer")
        }

        func click(_ button: NSButton) throws {
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try get(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "find button mouse event")
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            window.sendEvent(try event(.leftMouseDown))
        }
        if glyphTest { composer.setSelectedRange(NSRange(location: 1, length: 3)) }
        let (bar, field, count) = try search(left)
        let previous = try get(views(bar).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "上一个匹配"
        }, "previous result button")
        let next = try get(views(bar).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "下一个匹配"
        }, "next result button")
        if glyphTest {
            try check(AIReadingTypography.body.fontName == "IBMPlexSans", "Missing release reading font")
            let dark = !CommandLine.arguments.contains("--light")
            left.applyTheme(dark: dark)
            let palette = Palette(dark: dark)
            try check(count.textColor == palette.chatInk && field.textColor == palette.chatInk, "find text ink")
            for button in [previous, next] {
                let arrow = try get(button as? AIBranchNavigationButton, "find button")
                try check(arrow.titleColor(palette) == palette.chatInk, "find arrow ink")
            }
            let clip = try get(reader.enclosingScrollView?.contentView,"reading area")
            func frame(_ item:NSView) -> [CGFloat] {
                let rect = item.convert(item.bounds,to:left)
                return [rect.minX,left.isFlipped ? rect.minY : left.bounds.height-rect.maxY,rect.width,rect.height]
            }
            func export(_ view:NSView,_ label:String) throws {
                let url = URL(fileURLWithPath:root).appendingPathComponent(label+".pdf")
                try view.dataWithPDF(inside:view.bounds).write(to:url)
            }
            func key(_ code:UInt16,_ chars:String,_ modifiers:NSEvent.ModifierFlags = []) throws {
                let event = try get(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code),"Key")
                window.sendEvent(event)
            }
            func focused() -> String {
                if window.firstResponder === field.currentEditor() { return "query" }
                if window.firstResponder === next { return "next" }
                if window.firstResponder === previous { return "previous" }
                if window.firstResponder === reader { return "reader" }
                if window.firstResponder === composer { return "composer" }
                return "other"
            }
            host.layoutSubtreeIfNeeded()
            clip.scroll(to: NSPoint(x: 0, y: 220))
            reader.enclosingScrollView?.reflectScrolledClipView(clip)
            let initial = clip.bounds.minY
            try check(state("a3")?.collapsed == true, "Expected folded last turn")
            try enter("合成 abc",into:field)
            try await Task.sleep(for:.milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let editor = try get(field.currentEditor() as? NSTextView,"Query field editor")
            let manager = try get(editor.layoutManager,"Editor layout")
            manager.ensureLayout(for:editor.textContainer!)
            let rect = manager.lineFragmentRect(forGlyphAt:0,effectiveRange:nil)
            let glyph = manager.location(forGlyphAt:0)
            let origin = editor.textContainerOrigin
            let start = frame(editor)
            let baseline = start[1]+origin.y+rect.minY+glyph.y
            var report:[String:Any] = ["frames":[bar,field,count,previous,next,editor].map(frame),
                "font":editor.font?.fontName ?? "", "first":[start[0]+origin.x+glyph.x,baseline],
                "lineHeight":rect.height,"count":count.stringValue,"scroll":clip.bounds.minY]
            try export(editor,"editing")
            try export(count,"counter")
            try export(previous,"previous")
            try export(next,"next")
            var order = [focused()]
            for flags: NSEvent.ModifierFlags in [[],.shift] {
                try key(36,"\r",flags)
                order.append(focused())
            }
            _ = try search(left)
            for reverse in [true,true,false,false,false] {
                try key(48,"\t",reverse ? .shift : [])
                if reverse && window.firstResponder === next {
                    try key(48,"\t",.shift)
                    let ball = try get(window.firstResponder as? NSButton,"bookmark stop")
                    try check(ball.accessibilityIdentifier() == "TeXeed.AIBookmarkBall", "reverse Tab skipped bookmark")
                    try key(48,"\t")
                    try check(window.firstResponder === next, "Tab skipped find arrows")
                }
                order.append(focused())
                for arrow in [previous, next] {
                    let marked = (arrow as? AIItemsFocusable)?.keyboardFocus == true
                    try check(marked == (window.firstResponder === arrow), "incorrect arrow focus ring")
                }
            }
            report["initial"] = initial
            report["order"] = order
            report["afterKeys"] = [count.stringValue, field.stringValue]
            func firstLine(_ token: String, last: Bool = false) throws -> [CGFloat] {
                let range = (reader.string as NSString).range(of: token)
                try check(range.location != NSNotFound, token)
                let layout = try get(reader.layoutManager, "reading layout")
                layout.ensureLayout(forCharacterRange: range)
                let end = (reader.string as NSString).lineRange(for: range).upperBound - 1
                let glyph = layout.glyphIndexForCharacter(at: last ? end : range.location)
                let box = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    .offsetBy(dx: 0, dy: reader.textContainerOrigin.y)
                let y = left.bounds.height - reader.convert(box, to: nil).maxY + left.convert(left.bounds, to: nil).minY
                let x = box.minX + reader.textContainerOrigin.x + layout.location(forGlyphAt: glyph).x
                return [reader.convert(NSPoint(x: x, y: box.minY), to: left).x, y, box.height]
            }
            func lineY(_ token: String) throws -> CGFloat {
                try firstLine(token)[1]
            }
            _ = window.makeFirstResponder(previous)
            try export(field,"idle")
            for (step, button) in [("down", next), ("up", previous), ("again", next)] {
                try click(button)
                try await Task.sleep(for: .milliseconds(100))
                report[step] = [count.stringValue, focused()]
                let question = try firstLine("第三轮问题")
                report[step+"Y"] = question[1]
                report[step+"Line"] = question
                report[step+"Offset"] = clip.bounds.minY
                if step == "up" {
                    report["paragraphBottoms"] = try (1...16).map {
                        let line = try firstLine(String(format: "第 1 轮段落 %02d", $0), last: true)
                        return line[1] + line[2]
                    }
                    report["paragraphs"] = try (1...16).map { try lineY(String(format: "第 1 轮段落 %02d", $0)) }
                }
            }
            try key(53,"\u{1b}")
            report["selection"] = [composer.selectedRange().location,composer.selectedRange().length]
            report["escape"] = [String(bar.isHidden),focused()]
            _ = try search(left)
            report["selected"] = field.currentEditor()?.selectedRange.length ?? -1
            report["draft"] = composer.string
            try await Task.sleep(for: .milliseconds(100))
            report["reopenY"] = try lineY("第三轮问题")
            report["reopen"] = count.stringValue
            try enter("∅没有这串字", into: field)
            try key(36,"\r")
            try click(next)
            report["miss"] = [count.stringValue, focused()]
            report["missY"] = try lineY("第三轮问题")
            let longQuery = String(repeating: "0123456789", count: 13) + "尾"
            func capture(_ stage: String) async throws {
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()
                if let current = field.currentEditor() as? NSTextView {
                    let range = current.selectedRange()
                    let box = frame(current)
                    report[stage + "Text"] = [box[0] + current.textContainerOrigin.x + 2,
                                              box[1] + current.textContainerOrigin.y]
                    report[stage] = [frame(current), frame(current.superview!), [current.visibleRect.minX,
                        current.visibleRect.width, CGFloat(range.location), CGFloat(range.length)]]
                }
                try export(field, stage)
            }
            let begin = time(), heap = mallocBytes()
            try enter(longQuery, into: field)
            try await capture("typed")
            try key(119, "\u{f72b}")
            try await capture("end")
            try click(next)
            try await capture("blur")
            _ = try search(left)
            try await capture("selectAll")
            try key(115, "\u{f729}")
            try await capture("home")
            try click(previous)
            try await capture("blurHome")
            _ = try search(left)
            let privateBoard = NSPasteboard.withUniqueName()
            defer { privateBoard.releaseGlobally() }
            privateBoard.setString("abc\r\ndef", forType: .string)
            let active = try get(field.currentEditor() as? NSTextView, "Paste editor")
            try check(active.readSelection(from: privateBoard, type: .string), "Private paste")
            try await Task.sleep(for: .milliseconds(60))
            report["paste"] = active.string
            report["pasteRange"] = [active.selectedRange().location, active.selectedRange().length]
            report["longMetrics"] = [elapsed(since: begin), Double(mallocBytes() - heap), Double(visibleControls(left))]
            // Read the insertion coordinates from the installed field editor after
            // horizontal scrolling and the field's delayed layout have both settled.
            let keyBegin = time(), keyHeap = mallocBytes()
            var navigation: [[CGFloat]] = []
            func recordKey(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) async throws {
                try key(code, chars, flags)
                try await Task.sleep(for: .milliseconds(45))
                let current = try get(field.currentEditor() as? NSTextView, "query navigation")
                let range = current.selectedRange()
                func x(_ index: Int) -> CGFloat {
                    let rect = current.firstRect(forCharacterRange: NSRange(location: index, length: 0),
                                                 actualRange: nil)
                    return left.convert(window.convertFromScreen(rect), from: nil).minX
                }
                navigation.append([CGFloat(range.location), CGFloat(range.length), current.visibleRect.minX,
                                   x(range.location), x(NSMaxRange(range)), frame(current)[1] + current.textContainerOrigin.y,
                                   frame(current)[0] + current.textContainerOrigin.x + 2])
            }
            try enter(longQuery, into: field)
            try await recordKey(119, "\u{f72b}")
            try await recordKey(123, "\u{f702}", .shift)
            try await recordKey(123, "\u{f702}")
            try await recordKey(115, "\u{f729}")
            try await recordKey(119, "\u{f72b}", .shift)
            try await recordKey(124, "\u{f703}")
            try await recordKey(0, "a", .control)
            try await recordKey(123, "\u{f702}")
            try await recordKey(0, "a", .control)
            try key(53,"\u{1b}")
            try check(focused() == "composer", "Escape did not return to the composer")
            _ = try search(left)
            try await capture("reopenedLong")
            try await recordKey(119, "\u{f72b}")
            try await recordKey(115, "\u{f729}", .shift)
            try enter("合成 abc", into: field)
            try await recordKey(119, "\u{f72b}")
            try await recordKey(115, "\u{f729}")
            report["navigation"] = navigation
            report["keyMetrics"] = [elapsed(since: keyBegin), Double(mallocBytes() - keyHeap), Double(visibleControls(left))]
            try key(53,"\u{1b}")
            try await Task.sleep(for: .milliseconds(50))
            try key(3, "f", .control)
            report["findShortcut"] = [focused(), count.stringValue, field.stringValue]
            if focused() != "query" { _ = try search(left) }
            try check(views(right).compactMap { $0 as? AIMessageSearchBar }.allSatisfy(\.isHidden),
                      "Search shortcut leaked into the other pane")
            // Exercise both limits after TextKit has laid out the unfolded third turn.
            for open in [true, false] {
                if !open { try key(53,"\u{1b}") }
                host.layoutSubtreeIfNeeded()
                let state = open ? "open" : "closed"
                for bottom in [true, false] {
                    var bounds = clip.bounds
                    bounds.origin.y = bottom ? reader.frame.height : 0
                    clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                    reader.enclosingScrollView?.reflectScrolledClipView(clip)
                    try await Task.sleep(for: .milliseconds(50))
                    // Build 299 pins the last laid-out line, not NSTextView’s rounded frame.
                    let layout = try get(reader.layoutManager, "reading layout")
                    let container = try get(reader.textContainer, "reading text")
                    let end = reader.textContainerOrigin.y + layout.usedRect(for: container).maxY
                    let edge = bottom ? end - reader.visibleRect.maxY : reader.visibleRect.minY
                    if bottom { report[state + "FrameRounding"] = reader.bounds.maxY - end }
                    report[state + (bottom ? "BottomGap" : "TopGap")] = edge
                }
                report[state + "First"] = try firstLine("第一轮问题")
            }
            _ = try search(left)
            try enter("合成 abc", into: field)
            for arrow in [previous, next] {
                _ = window.makeFirstResponder(arrow)
                func send(_ type: NSEvent.EventType, _ code: UInt16, repeated: Bool = false) throws {
                    let chars = code == 49 ? " " : "\r"
                    window.sendEvent(try get(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeated,
                        keyCode: code), "arrow activation"))
                }
                let start = count.stringValue
                try send(.keyDown, 36)
                try check(count.stringValue != start && !arrow.isHighlighted, "Enter down")
                try send(.keyDown, 36, repeated: true)
                try send(.keyUp, 36)
                try check(count.stringValue == start, "Enter repeat")
                try send(.keyDown, 49)
                try send(.keyDown, 49, repeated: true)
                try check(count.stringValue == start && arrow.isHighlighted, "Space held")
                try send(.keyUp, 49)
                try check(count.stringValue != start && !arrow.isHighlighted, "Space release")
            }
            return report
        }
        if formal {
            let controlsBefore = visibleControls(left)
            let before = mallocBytes()
            var metrics: [[String: Any]] = []
            for query in ["回环词", "ASCII-MISSING-2635", "没有的汉字检索词", "ΑΛΛΗΣ"] {
                let start = time()
                try enter(query, into: field)
                let dispatch = elapsed(since: start)
                let expected = query == "回环词" ? ["a1", "a3"] : []
                try check(matches(left) == expected, "The paired query changed its common match set")
                try await Task.sleep(for: .milliseconds(65))
                metrics.append(["query": query, "milliseconds": dispatch, "netLiveMallocBytes": mallocBytes() - before,
                                "visibleControls": visibleControls(left)])
            }
            try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The probe changed the foreground app")
            var result: [String: Any] = ["controlsBefore": controlsBefore, "measurements": metrics]
            if controls {
                let clip = try get(reader.enclosingScrollView?.contentView, "reader viewport")
                func pressEscape() throws {
                    let event = try get(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "Esc key")
                    window.sendEvent(event)
                }
                func frame(_ view: NSView) -> [CGFloat] {
                    let rect = view.convert(view.bounds, to: left)
                    return [rect.minX, left.isFlipped ? rect.minY : left.bounds.height - rect.maxY, rect.width, rect.height]
                }
                func frames() -> [[CGFloat]] {
                    left.layoutSubtreeIfNeeded()
                    return [field, count, previous, next].map(frame)
                }
                let beforeControls = CommandLine.arguments.contains("--before-controls")
                let start = time(), heap = mallocBytes()
                var outcomes: [String: Any] = [:]
                outcomes["zeroFrames"] = frames()
                outcomes["zeroEnabled"] = [previous.isEnabled, next.isEnabled]
                let zeroOffset = clip.bounds.origin
                try click(next)
                outcomes["zeroClickFocused"] = window.firstResponder === next
                try check(count.stringValue == "0" && zeroOffset == clip.bounds.origin, "An empty navigation changed the match or scroll position")
                try enter("回环词", into: field)
                try click(previous)
                outcomes["hitClickFocused"] = window.firstResponder === previous
                outcomes["hitClickStatus"] = count.stringValue
                outcomes["hitFrames"] = frames()
                for (name, responder) in [("arrow", previous as NSView), ("reader", reader), ("composer", composer), ("query", field)] {
                    _ = try search(left)
                    _ = window.makeFirstResponder(responder)
                    try pressEscape()
                    outcomes["escape-\(name)"] = bar.isHidden && window.firstResponder === composer
                    if !bar.isHidden {
                        _ = try search(left)
                        try escape(bar, field, composer)
                    }
                }
                let anchor = (reader.string as NSString).range(of: "第17轮正文第18段")
                let layout = try get(reader.layoutManager, "reader layout")
                let container = try get(reader.textContainer, "reader text container")
                try check(anchor.location != NSNotFound, "The viewport test passage did not load")
                layout.ensureLayout(forCharacterRange: anchor)
                let glyphs = layout.glyphRange(forCharacterRange: anchor, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                    .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
                clip.scroll(to: NSPoint(x: 0, y: box.minY - 160))
                reader.enclosingScrollView?.reflectScrolledClipView(clip)
                try await Task.sleep(for: .milliseconds(100))
                func anchorY() -> CGFloat { reader.convert(box, to: nil).midY }
                let originalY = anchorY()
                _ = try search(left)
                try await Task.sleep(for: .milliseconds(80))
                let openedY = anchorY()
                try pressEscape()
                try await Task.sleep(for: .milliseconds(160))
                let closedY = anchorY()
                outcomes["anchorY"] = [originalY, openedY, closedY]
                let tolerance: CGFloat = beforeControls ? 1 : 0.005
                try check(abs(openedY - originalY) < tolerance && abs(closedY - originalY) < tolerance, "The same reading line moved when toggling search: \(outcomes)")
                outcomes["elapsedMilliseconds"] = elapsed(since: start)
                outcomes["netLiveMallocBytes"] = mallocBytes() - heap
                outcomes["visibleControls"] = visibleControls(left)
                if !beforeControls {
                    try check(outcomes["zeroEnabled"] as? [Bool] == [true, true], "Zero matches must keep both arrows available")
                    try check(outcomes["zeroClickFocused"] as? Bool == true && outcomes["hitClickFocused"] as? Bool == true &&
                              outcomes["hitClickStatus"] as? String == "2/2", "Match clicks did not focus and navigate like WPF: \(outcomes)")
                    for name in ["arrow", "reader", "composer", "query"] {
                        try check(outcomes["escape-\(name)"] as? Bool == true, "Esc did not close search from \(name)")
                    }
                    let references = [
                        "zeroFrames": [[20, 35.29, 678.72, 30.25], [704.72, 41.77, 7.01, 17.29],
                                       [720.73, 35.29, 18.14, 30.25], [744.86, 35.29, 18.14, 30.25]],
                        "hitFrames": [[20, 35.29, 666.65, 30.25], [692.65, 41.77, 19.08, 17.29],
                                      [720.73, 35.29, 18.14, 30.25], [744.86, 35.29, 18.14, 30.25]],
                    ]
                    for (key, reference) in references {
                        let measured = try get(outcomes[key] as? [[CGFloat]], key)
                        try check(zip(measured.flatMap { $0 }, reference.flatMap { $0 }).allSatisfy { abs($0 - $1) <= 0.6 },
                                  "The \(key) did not match the KUMA frames within 0.6 points: \(measured)")
                    }
                }
                result["controlInteractions"] = outcomes
            }
            return result
        }

        try check(state("a2")?.collapsed == true && state("a3")?.collapsed == true && state("a3")?.foldGroup != nil,
                  "The initial collapsed group did not load")
        try enter("回环词", into: field)
        try check(count.stringValue == "1/2" && selectedMatch() == "a1", "Initial match did not select the first result")
        try invoke(previous)
        try check(count.stringValue == "2/2" && selectedMatch() == "a3" &&
                  state("a2")?.collapsed == true && state("a3")?.collapsed != true && reader.string.contains("第三问"),
                  "Previous did not wrap or reveal just the intended folded turn")
        try invoke(next)
        try check(count.stringValue == "1/2" && selectedMatch() == "a1", "Next did not wrap to the first result")

        var lexical: [String: [String]] = [:]
        var lexicalStatus: [String: String] = [:]
        for query in fixture.queries {
            let first = matches(left).first
            try enter(query.text, into: field)
            let observed = matches(left)
            let expected = baseline ? query.before : query.expected
            try check(observed == expected, "Query \(query.id) matched \(observed) instead of \(expected)")
            let index = !baseline ? first.flatMap { expected.firstIndex(of: $0) } ?? 0 : 0
            try check(count.stringValue == (observed.isEmpty ? "0" : "\(index + 1)/\(observed.count)"),
                      "Match count and retained first target diverged for \(query.id)")
            lexical[query.id] = observed
            lexicalStatus[query.id] = count.stringValue
        }

        try enter("撤稿旧词", into: field)
        try check(matches(left) == ["a4"], "Could not find the original saved term")
        let oldTerm = (reader.string as NSString).range(of: "撤稿旧词")
        let layout = try get(reader.layoutManager, "native reading layout")
        let container = try get(reader.textContainer, "native reading container")
        layout.ensureLayout(forCharacterRange: oldTerm)
        let glyphs = layout.glyphRange(forCharacterRange: oldTerm, actualCharacterRange: nil)
        let glyphBox = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let point = reader.convert(glyphBox.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y), to: nil)
        let click = try get(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: point.midX, y: point.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "native revision menu event")
        let menu = try get(reader.menu(for: click), "answer context menu")
        let item = try get(menu.item(withTitle: "整理这一段"), "in-place revision menu item")
        let action = try get(item.action, "revision menu selector")
        try check(NSApp.sendAction(action, to: item.target, from: item), "Could not open the original paragraph editor")
        func revisionEditor() -> NSTextView? {
            views(left).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        try await wait("in-place answer source editor") { revisionEditor()?.string.contains("撤稿旧词") == true }
        let editor = try get(revisionEditor(), "active revision editor")
        editor.insertText(fixture.revisedTerm, replacementRange: (editor.string as NSString).range(of: "撤稿旧词"))
        let save = try get(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1), "Save revision")
        window.sendEvent(save)
        try await wait("saved revision snapshot") { !first.isEditingAnswer && state("a4")?.answer.contains(fixture.revisedTerm) == true }
        let afterSave = matches(left)
        try check(count.stringValue == (baseline ? "1/1" : "0") && afterSave == (baseline ? ["a4"] : []),
                  "The match counter did not reflect the expected revision behavior")
        try enter(fixture.revisedTerm, into: field)
        try check(matches(left) == ["a4"], "Could not locate the newly saved term")

        let (otherBar, otherField, otherCount) = try search(right)
        try enter("另一栏专属", into: otherField)
        try check(otherCount.stringValue == "1/1" && matches(right) == ["b1"] && matches(left) == ["a4"],
                  "Opening the other AI pane changed the original pane's query")
        try escape(otherBar, otherField, otherComposer)
        _ = try search(left)
        try escape(bar, field, composer)
        try check(composer.string == fixture.initialDraft && otherComposer.string == fixture.otherDraft &&
                  front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "Search or revision modified the drafts or changed the foreground")
        return ["lexicalMatches": lexical, "lexicalStatus": lexicalStatus, "savedOldQueryMatches": afterSave,
                "savedNewQueryMatches": matches(left), "wrapVisits": ["a1", "a3", "a1"],
                "leftDraft": composer.string, "rightDraft": otherComposer.string, "otherPane": matches(right)]
    }

    private static func value<T>(_ name: String, on object: Any) -> T? {
        Mirror(reflecting: object).children.first { $0.label == name }?.value as? T
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    private static func visibleControls(_ root: NSView) -> Int {
        views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func time() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(since start: UInt64) -> Double { Double(time() - start) / 1_000_000 }

    private static func mallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func wait(_ description: String, until condition: () -> Bool) async throws {
        let start = time()
        while !condition() {
            try check(elapsed(since: start) < 12_000, "Timed out waiting for " + description)
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message) }
    }

    private static func get<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("Missing " + name) }
        return value
    }
}
