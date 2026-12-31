import AppKit

@main @MainActor enum MarkdownProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let metrics = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: metrics), as: UTF8.self))
                exit(0)
            } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func run() async throws -> [String: Any] {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let baseline = CommandLine.arguments[2] == "baseline"
        let window = TeXeedWindow(contentRect: NSRect(x: -2000, y: -1200, width: 650, height: 580),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        window.orderBack(nil)
        func open(_ file: String, _ text: String, live: Bool = true) -> CurrencyTextView {
            editor.openDocument(path: dir.appendingPathComponent(file).path, text: text, presentMarkdown: live)
            editor.focus()
            return window.firstResponder as! CurrencyTextView
        }
        func capture(_ name: String) throws {
            window.layoutIfNeeded()
            let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds)!
            editor.cacheDisplay(in: editor.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name+".png"))
        }
        func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            window.sendEvent(event)
        }
        var metrics = [String: Any]()
        let missing = NSRange(location: NSNotFound, length: 0)
        let tick = "\u{60}"
        let long = String(repeating: "000000000101 = 5(x)", count: 12)
        let ink = "第一组是\(tick)000000000101 = 5\(tick)，那么公开\n\n正文\(tick)example(x)\(tick)后文\n\n第一组是\(tick)\(long)\(tick)，那么公开"
        let tail = "\n\n\n$$\n\\begin{aligned}\na&=\\left\\lfloor\\frac{t}{8}\\right\\rfloor,\\\\\nb&=t\\bmod 8.\n\\end{aligned}\n$$\n\n下文\n\n"+ink
        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            editor.darkTheme = dark
            let body = open(theme+".md", "1."+tail)
            let layout = body.layoutManager!, container = body.textContainer!
            body.setSelectedRange(NSRange(location: 2, length: 0))
            func position(_ text: String) -> Int { body.textStorage!.mutableString.range(of: text).location }
            func measure() -> [CGFloat] {
                window.layoutIfNeeded()
                layout.ensureLayout(for: container)
                let start = position("$$")
                let glyph = layout.glyphIndexForCharacter(at: start)
                let rect = layout.delegate?.layoutManager?(layout, boundingBoxForControlGlyphAt: glyph,
                    for: container, proposedLineFragment: .zero, glyphPosition: .zero, characterIndex: start) ?? .zero
                let top = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: position("下文")), effectiveRange: nil).minY
                return [layout.propertyForGlyph(at: glyph).contains(.controlCharacter) ? rect.width : 0, rect.height, top]
            }
            for _ in 0..<200 {
                if measure()[1] > 34 { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            try await Task.sleep(for: .milliseconds(180))
            let original = measure()
            try capture(theme+"-before")
            var rows = [[String: Any]]()
            var prefix = "1."
            for text in [" ", "标题", "续写"] {
                let before = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                body.insertText(text, replacementRange: missing)
                prefix += text
                let first = measure()
                let dispatched = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                var changes = 0
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(15))
                    if measure() != original { changes += 1 }
                }
                let end = measure()
                rows.append(["text":text, "first":first, "settled":end, "changedFrames":changes,
                    "firstMs":dispatched, "settledMs":Double(DispatchTime.now().uptimeNanoseconds-start)/1e6,
                    "netHeap":heap()-before, "visible":views(editor).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count])
                precondition(body.string == prefix+tail && body.selectedRange().location == prefix.utf16.count)
            }
            metrics[theme] = ["before":original, "rows":rows]
            try capture(theme+"-after")
            if !baseline && (original[0] == 0 || rows.contains(where: { $0["first"] as? [CGFloat] != original || $0["changedFrames"] as? Int != 0 })) {
                throw NSError(domain: "\(metrics)", code: 1)
            }
            body.breakUndoCoalescing()
            if let history = body.undoManager, history.groupingLevel == 1 { history.endUndoGrouping(); history.beginUndoGrouping() }
            body.setSelectedRange(NSRange(location: position(long)+1, length: 8))
            try await Task.sleep(for: .milliseconds(100))
            try capture(theme+"-selection")
            key("x", 7)
            body.breakUndoCoalescing()
            try await Task.sleep(for: .milliseconds(80))
            body.undoManager?.undo()
            precondition(body.string == prefix+tail, "undo result \(body.string)")
            window.setContentSize(NSSize(width: 470, height: 580))
            body.setSelectedRange(NSRange(location: 0, length: 0))
            try await Task.sleep(for: .milliseconds(180))
            try capture(theme+"-narrow")
            window.setContentSize(NSSize(width: 650, height: 580))
        }
        if baseline { return metrics }
        let selectedInput = NSTextInputContext.current?.selectedKeyboardInputSource
        for live in [false, true] {
            let sample = "甲$x\n+y$乙\n\n$$\nx\n$$\n\n~~~\n$x$\n~~~\n\n正文"
            let body = open("input-\(live).md", sample, live: live)
            for _ in 0..<2 {
                for (target, offset, active) in [("+y",2,true),("+y$",3,false),("$$\nx",4,true),
                    ("x\n$$",4,false), ("~~~\n$x",6,false), ("正文",2,false)] {
                    let at = (body.string as NSString).range(of: target).location + offset
                    body.setSelectedRange(NSRange(location: at, length: 0))
                    precondition(body.inMarkdownMath(body.selectedRange()) == active, "\(live) \(target) \(offset)")
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            body.setSelectedRange(NSRange(location: sample.utf16.count, length: 0))
            CurrencyInput.enabled = true
            body.insertText("￥", replacementRange: missing)
            for (value, code) in [("2",19),("^",22),("_",27),("$",21)] {
                precondition(body.inMarkdownMath(body.selectedRange()))
                key(value, UInt16(code), value == "2" ? [] : .shift)
            }
            precondition(body.string.hasSuffix("正文$2^_$") && !body.inMarkdownMath(body.selectedRange()), body.string)
            body.setSelectedRange(NSRange(location: body.string.utf16.count-1, length: 0))
            let board = NSPasteboard.withUniqueName()
            let literal = "\\text{中文……，——￥}"
            board.setString(literal, forType: .string)
            precondition(body.readSelection(from: board, type: .string) && body.string.hasSuffix(literal+"$"))
            board.releaseGlobally()
            _ = window.makeFirstResponder(nil)
            precondition(NSTextInputContext.current?.selectedKeyboardInputSource == nil || NSTextInputContext.current?.selectedKeyboardInputSource == selectedInput)
            let other = open("other-\(live).md", "普通正文")
            precondition(!other.inMarkdownMath(other.selectedRange()))
        }
        return metrics
    }
}
