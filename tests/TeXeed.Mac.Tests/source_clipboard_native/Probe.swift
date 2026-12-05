import AppKit

@MainActor enum SourceClipboardProbePasteboard {
    static let board = NSPasteboard.withUniqueName()
}

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private static let marker = NSPasteboard.PasteboardType("org.texeed.source-line")
    private static let original = "甲😀一\r\n乙\t二\r\n\r\n丙三"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(app); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws {
        let board = SourceClipboardProbePasteboard.board
        defer { board.releaseGlobally() }
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let saved = try Data(contentsOf: file)
        func decoded(_ bytes: Data) throws -> String {
            try require(String(data: bytes, encoding: .utf16), "Could not read the Windows UTF-16 fixture")
        }
        try check(try decoded(saved) == original, "Windows no-terminal-newline fixture differs")
        let measureMulticaret = CommandLine.arguments.contains("--measure-multicaret")
        let measure = measureMulticaret || CommandLine.arguments.contains("--measure")
        let host = TeXeedWindow(contentRect: NSRect(x: -2120, y: -1570, width: 850, height: 650),
                                styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: .zero)
        host.contentView = editor
        editor.openDocument(path: file.path, text: try decoded(saved))
        editor.focus()
        host.orderBack(nil)
        func nativeSource() throws -> NSTextView {
            try require(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document text view")
        }
        var source = try nativeSource()
        func reset(_ text: String? = nil, at location: Int, selectionLength: Int = 0) {
            editor.text = text ?? original
            source.undoManager?.removeAllActions()
            editor.focus()
            source.setSelectedRange(NSRange(location: location, length: selectionLength))
            board.clearContents()
            board.setString("上一次", forType: .string)
        }

        var enabled: [String: Bool] = [:]
        var requestedAction: String?
        var openedAt: UInt64?
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                enabled = Dictionary(uniqueKeysWithValues: menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isEnabled) })
                openedAt = DispatchTime.now().uptimeNanoseconds
                let request = requestedAction
                let dismiss = Timer(timeInterval: 0.022, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let request, let item = menu.item(withTitle: request), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(watch) }

        func menu(_ action: String, point: NSPoint) async throws {
            enabled.removeAll(keepingCapacity: true)
            openedAt = nil
            requestedAction = action
            app.sendEvent(try pointer(.rightMouseDown, point, in: host))
            app.sendEvent(try pointer(.rightMouseUp, point, in: host))
            try await Task.sleep(for: .milliseconds(28))
            try check(openedAt != nil, "No document context menu from the AppKit secondary gesture")
        }
        func key(_ letter: String, code: UInt16, modifiers: NSEvent.ModifierFlags) throws {
            let unmodified = modifiers == .control ? (["x": "\u{18}", "c": "\u{03}", "v": "\u{16}"][letter] ?? letter) : letter
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: unmodified, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code), "Missing keyboard event")
            if modifiers == .command {
                try check(source.performKeyEquivalent(with: event), "The document did not handle its Command shortcut")
            } else {
                source.keyDown(with: event)
            }
        }
        func verifyClipboard(_ expected: String, marked: Bool = true) throws {
            let payload = board.string(forType: .string)
            let flag = board.data(forType: marker)
            try check(payload == expected && flag == (marked ? Data([1]) : nil),
                      "Pasteboard differs: expected \(expected.debugDescription), got \(payload.debugDescription), flag=\(flag.debugDescription)")
        }
        func linePoint(_ offset: Int) throws -> NSPoint {
            try point(on: NSRange(location: offset, length: 1), in: source)
        }
        func addCaret(at point: NSPoint) throws {
            source.mouseDown(with: try pointer(.leftMouseDown, point, in: host, modifiers: .option))
            source.mouseUp(with: try pointer(.leftMouseUp, point, in: host, modifiers: .option))
        }
        func undoText(_ expected: String, selection: NSRange? = nil) async throws {
            try await Task.sleep(for: .milliseconds(8))
            try check(source.undoManager?.canUndo == true, "Document action did not enter undo history")
            source.undoManager?.undo()
            try check(editor.text == expected, "One Undo did not restore the complete document")
            if let selection {
                try check(source.selectedRange() == selection, "Undo returned caret/selection \(source.selectedRange()) instead of \(selection)")
            }
        }

        reset(at: 7)
        let middlePoint = try linePoint(6)
        if measure {
            if measureMulticaret {
                reset(at: 1)
                try addCaret(at: middlePoint)
            }
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try await menu("复制", point: middlePoint)
            let result: [String: Any] = [
                "menuMilliseconds": Double((openedAt ?? start) - start) / 1e6,
                "settledMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                "nativeNetHeapBytes": heap() - before, "menuItems": enabled.count,
                "canCopy": enabled["复制"] == true, "taggedLine": board.data(forType: marker) == Data([1]),
                "clipboardUTF16": board.string(forType: .string)?.utf16.count ?? 0
            ]
            try log(result)
            return
        }

        let scenarios: [(String, Int, NSRange)] = [
            ("first", 1, NSRange(location: 0, length: 6)),
            ("middle", 7, NSRange(location: 6, length: 5)),
            ("interior-empty", 11, NSRange(location: 11, length: 2)),
            ("last-unterminated", 14, NSRange(location: 13, length: 2))
        ]
        for (name, caret, line) in scenarios {
            reset(at: caret)
            let text = (original as NSString).substring(with: line)
            try key("c", code: 8, modifiers: .command)
            try verifyClipboard(text)
            try check(editor.text == original && source.selectedRange() == NSRange(location: caret, length: 0) &&
                      source.undoManager?.canUndo == false, "Copy moved the caret or edited the draft: " + name)
            reset(at: caret)
            try key("x", code: 7, modifiers: .control)
            try verifyClipboard(text)
            let cut = (original as NSString).replacingCharacters(in: line, with: "")
            try check(editor.text == cut && source.selectedRange() == NSRange(location: line.location, length: 0), "Cut removed the wrong bytes: " + name)
            try log(["case": name, "payload": text, "utf16": text.utf16.count, "cutCaret": source.selectedRange().location, "after": editor.text])
            try await undoText(original, selection: NSRange(location: caret, length: 0))
            source.undoManager?.redo()
            try check(editor.text == cut && source.selectedRange() == NSRange(location: line.location, length: 0),
                      "Redo did not restore the whole-line edit and its caret: " + name)
        }

        let finalFile = file.deletingLastPathComponent().appendingPathComponent("with-final-crlf.tex")
        let terminal = try decoded(Data(contentsOf: finalFile))
        try check(terminal == original + "\r\n", "Windows terminal-CRLF fixture differs")
        reset(terminal, at: 14)
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("丙三\r\n")
        try check(editor.text == "甲😀一\r\n乙\t二\r\n\r\n" && source.selectedRange().location == 13,
                  "Cut did not remove the terminated last line and its CRLF")
        try await undoText(terminal, selection: NSRange(location: 14, length: 0))
        reset(terminal, at: 17)
        try key("x", code: 7, modifiers: .command)
        try verifyClipboard("")
        try check(editor.text == terminal && source.selectedRange().location == 17 &&
                  source.undoManager?.canUndo == false, "Cut on the final empty line changed the document")
        try log(["case": "terminal-empty", "payload": "", "cutCaret": 17, "canUndo": false])

        reset(at: 7)
        try await menu("复制", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["复制"] == true && enabled["剪切"] == true && source.selectedRange().location == 7,
                  "Context copy was unavailable or moved the caret")
        try await menu("剪切", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == "甲😀一\r\n\r\n丙三" && source.selectedRange().location == 6,
                  "Context cut did not share the keyboard operation")
        try await undoText(original, selection: NSRange(location: 7, length: 0))

        reset(at: 7)
        editor.isEditable = false
        try await menu("剪切", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["剪切"] == true && enabled["复制"] == true && enabled["粘贴"] == false &&
            editor.text == original && source.selectedRange().location == 7 && source.undoManager?.canUndo == false,
            "Read-only source Cut either changed bytes or lost AvalonEdit's clipboard behavior")
        try log(["case": "read-only", "cutEnabled": true, "copyEnabled": true, "pasteEnabled": false,
                 "payload": "乙\t二\r\n", "keptCaret": 7, "changed": false])
        editor.isEditable = true

        for length in [0, 2] {
            reset(at: 1)
            try key("c", code: 8, modifiers: .control)
            source.setSelectedRange(NSRange(location: 7, length: length))
            try key("v", code: 9, modifiers: .command)
            try check(editor.text == "甲😀一\r\n甲😀一\r\n乙\t二\r\n\r\n丙三" &&
                source.selectedRange() == NSRange(location: 13, length: length), "Tagged Paste changed selection or replaced it: \(source.selectedRange())")
            try log(["case": "tagged-paste", "selectionStart": 13, "selectionLength": length, "after": editor.text])
            try await undoText(original, selection: NSRange(location: 7, length: length))
        }
        reset(at: 1)
        try key("c", code: 8, modifiers: .command)
        source.setSelectedRange(NSRange(location: 4, length: 2))
        try key("v", code: 9, modifiers: .command)
        try check(source.selectedRange() == NSRange(location: 4, length: 2),
                  "Tagged insertion at the end of a selection added the inserted line to that selection")
        reset("甲\n\t乙\n丙", at: 3)
        try key("c", code: 8, modifiers: .command)
        try verifyClipboard("\t乙\r\n")
        source.setSelectedRange(NSRange(location: 5, length: 0))
        try key("v", code: 9, modifiers: .control)
        try check(editor.text == "甲\n\t乙\n  乙\n丙", "Tagged Paste did not use the destination LF and expand the tab")

        reset(at: 7, selectionLength: 2)
        let plain = NSPasteboard.withUniqueName()
        defer { plain.releaseGlobally() }
        let types = source.writablePasteboardTypes
        try check(source.writeSelection(to: plain, types: types) && plain.readObjects(forClasses: [NSString.self])?.first as? String == "\t二",
                  "Existing selected copy no longer exports the actual selection")
        plain.clearContents()
        plain.setString("甲😀一\r\n", forType: .string)
        try check(source.readSelection(from: plain) && editor.text == "甲😀一\r\n乙甲😀一\r\n\r\n\r\n丙三" &&
                  source.selectedRange() == NSRange(location: 13, length: 0), "Untagged native paste no longer replaces selection")
        reset(at: 7)
        try check(source.readSelection(from: plain) && editor.text == "甲😀一\r\n乙甲😀一\r\n\t二\r\n\r\n丙三" &&
                  source.selectedRange() == NSRange(location: 13, length: 0), "Untagged native paste did not insert at the caret")
        reset(at: 1, selectionLength: 8)
        try check(source.writeSelection(to: plain, types: source.writablePasteboardTypes) &&
                  plain.readObjects(forClasses: [NSString.self])?.first as? String == "😀一\r\n乙\t二",
                  "Existing cross-line copy did not preserve its selected CRLF and tab")

        reset(at: 1)
        try addCaret(at: middlePoint)
        let primary = source.selectedRange()
        try key("c", code: 8, modifiers: .control)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == original && source.selectedRange() == primary, "Multicaret Copy moved the primary caret or edited source")
        try await menu("复制", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["复制"] == true && enabled["剪切"] == true && source.selectedRange() == primary,
                  "Multicaret document commands did not stay available at the primary caret")
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("甲😀一\r\n乙\t二\r\n", marked: false)
        try check(editor.text == "\r\n丙三" && source.selectedRange().location == 0,
                  "Multicaret Cut did not preserve the combined ranges and caret")
        try await undoText(original)
        try log(["case": "empty-multicaret", "copy": "乙\t二\r\n", "cut": "甲😀一\r\n乙\t二\r\n", "cutTagged": false])

        reset(at: 0)
        let left = try point(on: NSRange(location: 0, length: 1), in: source, horizontalFraction: 0.10)
        let right = try point(on: NSRange(location: 6, length: 1), in: source, horizontalFraction: 0.90)
        source.mouseDown(with: try pointer(.leftMouseDown, left, in: host, modifiers: .option))
        source.mouseDragged(with: try pointer(.leftMouseDragged, right, in: host, modifiers: .option))
        source.mouseUp(with: try pointer(.leftMouseUp, right, in: host, modifiers: .option))
        try check(sourceClipboardProbeRanges(source) == [NSRange(location: 0, length: 1), NSRange(location: 6, length: 1)],
                  "The probe did not select both source glyphs")
        _ = app.sendAction(#selector(NSText.copy(_:)), to: source, from: nil)
        try verifyClipboard("甲\n乙", marked: false)

        let markdown = original + "\r\n\r\n| 项目 | 数值 |\r\n| --- | --- |\r\n| 表格选择 | 四 |\r\n"
        let markdownFile = file.deletingPathExtension().appendingPathExtension("md")
        editor.openDocument(path: markdownFile.path, text: try decoded(Data(contentsOf: markdownFile)))
        source = try nativeSource()
        if editor.isPresentingMarkdown { editor.toggleMarkdownPresentation() }
        reset(at: 7)
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == "甲😀一\r\n\r\n丙三", "Markdown source Cut did not remove the same line as TeX")
        try await undoText(original, selection: NSRange(location: 7, length: 0))
        editor.toggleMarkdownPresentation()
        reset(markdown, at: 7)
        try key("c", code: 8, modifiers: .command)
        try verifyClipboard("乙\t二\r\n")
        try await until("native inline table") { views(editor).contains { $0 is MarkdownNativeTable } }
        let surface = try require(views(editor).compactMap { $0 as? AIReadingTable }.first?.textView, "Missing rendered table")
        let cell = (surface.string as NSString).range(of: "表格选择")
        let cellPoint = try point(on: cell, in: surface)
        surface.mouseDown(with: try pointer(.leftMouseDown, cellPoint, in: host))
        let field = try require(host.firstResponder as? NSTextView, "Missing local focused cell")
        try check(field !== source && field.string == "表格选择", "Did not focus local input")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        let local = try require(field.menu(for: pointer(.rightMouseDown, cellPoint, in: host)), "Local menu missing")
        try check(local.items.map(\.title) == ["剪切", "复制", "粘贴"] && local.item(withTitle: "复制")?.isEnabled == false,
                  "Document no-selection changes leaked into the empty local selection")
        try check(board.data(forType: marker) == Data([1]) && editor.text == markdown && (try Data(contentsOf: file)) == saved,
                  "Local actions or whole-line source commands wrote the fixture to disk")
        print("PASS AppKit source line menu, keyboard, read-only, CRLF, undo, tagged/ordinary paste, existing selections and Markdown cell isolation")
    }

    private static func pointer(_ type: NSEvent.EventType, _ location: NSPoint, in window: NSWindow,
                                modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing AppKit mouse event")
    }

    private static func point(on range: NSRange, in view: NSTextView, horizontalFraction: CGFloat = 0.5) throws -> NSPoint {
        let manager = try require(view.layoutManager, "Missing native layout")
        let container = try require(view.textContainer, "Missing TextKit container")
        try check(range.location != NSNotFound, "Missing source character")
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        return view.convert(NSPoint(x: box.minX + box.width * horizontalFraction + view.textContainerOrigin.x,
                                    y: box.midY + view.textContainerOrigin.y), to: nil)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func until(_ description: String, _ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("Timed out: " + description)
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }

    private static func log(_ values: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self))
    }
}
