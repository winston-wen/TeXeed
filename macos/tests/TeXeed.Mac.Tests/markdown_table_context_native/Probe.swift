import AppKit

@MainActor private final class ProbeWindow: TeXeedWindow {
    var trackingMove = false
    override var isKeyWindow: Bool { trackingMove || super.isKeyWindow }
}

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let documentItems = ["AI 圈点", "AI 圈点整表", "", "撤销", "重做", "", "剪切", "复制", "粘贴", "全选", "",
        "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]
    private static let cellItems = ["剪切", "复制", "粘贴"]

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
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let measure = CommandLine.arguments.contains("--measure")
        let bytes = try Data(contentsOf: file)
        let authored = String(decoding: bytes.dropFirst(3), as: UTF8.self)
        let window = ProbeWindow(contentRect: NSRect(x: -2100, y: -1450, width: 850, height: 650),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: .zero)
        var quotes: [AISourceQuote] = []
        editor.onAnnotateSelection = { quotes = $0 }
        window.contentView = editor
        let layoutStart = DispatchTime.now().uptimeNanoseconds
        editor.openDocument(path: file.path, text: authored)
        editor.focus()
        window.orderBack(nil)
        let source = try require(views(editor).compactMap { $0 as? NSTextView }.first, "Missing Markdown source")
        source.setSelectedRange(NSRange(location: 100, length: 0))
        try await until("native Markdown table") { views(editor).contains { $0 is MarkdownNativeTable } }
        let layoutMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - layoutStart) / 1e6
        let native = try require(views(editor).compactMap { $0 as? MarkdownNativeTable }.first, "Missing native table")
        let surface = try require(views(native).compactMap { $0 as? AIReadingTable }.first?.textView, "Missing rendered cells")
        let clip = try require(surface.enclosingScrollView, "Missing cell viewport")

        @MainActor struct Observed {
            let menu: NSMenu
            let titles: [String]
            let enabled: [Bool]
            let recipient: NSTextView?
            let openedAt: UInt64
        }
        var observed: [Observed] = []
        var invoke: String?
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                let titles = menu.items.map { $0.isSeparatorItem ? "" : $0.title }
                observed.append(.init(menu: menu, titles: titles, enabled: menu.items.map(\.isEnabled),
                                      recipient: window.firstResponder as? NSTextView, openedAt: DispatchTime.now().uptimeNanoseconds))
                let action = invoke
                let dismiss = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let action, let item = menu.item(withTitle: action), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(watch) }

        let initialTable = try glyphBox("表格选择", in: surface)
        let styled = try glyphBox("加粗单元", in: surface)
        let whitespace = NSPoint(x: initialTable.maxX + 25, y: initialTable.midY)

        func activate() throws -> NSTextView {
            let box = try glyphBox("表格选择", in: surface)
            let p = surface.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            surface.mouseDown(with: try mouse(.leftMouseDown, p, control: false, in: window))
            guard let input = window.firstResponder as? NSTextView, input !== source,
                  input.string == "表格选择" else { throw Failure("Left click did not activate the original cell") }
            return input
        }
        func dispatch(_ point: NSPoint, control: Bool, action: String? = nil) async throws -> Observed? {
            let down: NSEvent.EventType = control ? .leftMouseDown : .rightMouseDown
            let up: NSEvent.EventType = control ? .leftMouseUp : .rightMouseUp
            observed.removeAll(keepingCapacity: true)
            invoke = action
            app.sendEvent(try mouse(down, point, control: control, in: window))
            app.sendEvent(try mouse(up, point, control: control, in: window))
            try await Task.sleep(for: .milliseconds(30))
            try check(observed.count <= 1, "One contextual click opened multiple menus")
            return observed.first
        }
        func document(_ observation: Observed?, sourceLocation: Int) throws {
            let menu = try require(observation, "Document menu did not open")
            try check(menu.titles == documentItems && menu.recipient === source && window.firstResponder === source,
                      "Wrong document menu or focus: \(menu.titles)")
            try check(source.selectedRange() == NSRange(location: sourceLocation, length: 0) && !native.isEditing,
                      "Document context changed caret or started an unrelated cell")
            try check(menu.menu.item(withTitle: "全选")?.target === source, "Document commands target another editor")
        }
        func local(_ observation: Observed?, editor: NSTextView, selection: NSRange) throws {
            let menu = try require(observation, "Cell menu did not open")
            try check(menu.titles == ["AI 圈点", "AI 圈点整表", ""] + cellItems + ["", "表格"] && menu.recipient === editor && window.firstResponder === editor &&
                      native.isEditing, "Wrong local menu or input focus: \(menu.titles)")
            let commands = try require(menu.menu.item(withTitle: "表格")?.submenu, "Missing table commands")
            try check(commands.item(withTitle: "在下方插入行")?.target === native &&
                      commands.item(withTitle: "删除列")?.target === native, "Table commands escaped the active table")
            try check(editor.selectedRange() == selection, "Cell contextual click changed selection or caret")
            try check(menu.menu.items.dropFirst(3).prefix(cellItems.count).allSatisfy { $0.target === editor } && menu.enabled.dropFirst(3).prefix(2).allSatisfy { $0 == (selection.length > 0) },
                      "Cell clipboard commands escaped the local input")
        }
        func center(_ frame: NSRect, in view: NSView) -> NSPoint {
            view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        }

        if measure {
            let input = try activate()
            input.setSelectedRange(NSRange(location: 0, length: 2))
            let point = try center(glyphBox("表格", in: input), in: input)
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let menu = try await dispatch(point, control: false)
            let controls = views(editor).filter { ($0 is NSControl || $0 is NSTextView) &&
                !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let result: [String: Any] = [
                "layoutMilliseconds": layoutMilliseconds,
                "openedMilliseconds": menu.map { Double($0.openedAt - start) / 1e6 } as Any? ?? NSNull(),
                "settledMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                "nativeNetHeapBytes": heap() - before,
                "visibleControls": controls,
                "menuItems": menu?.titles.filter { !$0.isEmpty }.count ?? 0,
                "cellFocusedAtMenu": menu?.recipient === input,
                "cellFocusedAfterMenu": window.firstResponder === input,
                "cellEditingAfterMenu": native.isEditing,
                "selectedCellCharacters": input.selectedRange().length
            ]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
            return
        }
        let initialMenu = try await dispatch(center(initialTable, in: surface), control: false, action: "AI 圈点整表")
        try check(initialMenu?.titles.prefix(2) == ["AI 圈点", "AI 圈点整表"] &&
                  quotes.first?.text.contains("| 表格选择 | **加粗单元** |") == true &&
                  quotes.first?.startLine == 5 && quotes.first?.endLine == 7, "Whole table source and location")
        let whole = try require(quotes.first?.text, "Missing table")
        let firstInput = try activate()
        firstInput.setSelectedRange(NSRange(location: 0, length: 2))
        _ = try await dispatch(center(glyphBox("表格", in: firstInput), in: firstInput), control: false, action: "AI 圈点")
        try check(quotes.first?.text == "表格" && quotes.first?.startLine == 7, "Cell selection source")
        let margin = firstInput.convert(NSPoint(x: firstInput.bounds.maxX - 3, y: firstInput.bounds.midY), to: nil)
        _ = try await dispatch(margin, control: false)
        for control in [false, true] {
            try document(try await dispatch(center(initialTable, in: surface), control: control), sourceLocation: 100)
            try document(try await dispatch(surface.convert(whitespace, to: nil), control: control), sourceLocation: 100)
            let input = try activate()
            let selected = NSRange(location: 0, length: 2)
            input.setSelectedRange(selected)
            let text = try glyphBox("表格", in: input)
            try local(try await dispatch(center(text, in: input), control: control), editor: input, selection: selected)
            let caret = NSRange(location: 4, length: 0)
            input.setSelectedRange(caret)
            let empty = NSPoint(x: text.maxX + 25, y: text.midY)
            try local(try await dispatch(input.convert(empty, to: nil), control: control), editor: input, selection: caret)

            let selectAll = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{01}", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0), "Missing Ctrl+A")
            app.sendEvent(selectAll)
            try check(input.selectedRange() == NSRange(location: 0, length: 4) && source.selectedRange().length == 0,
                      "Cell Ctrl+A escaped the local field")
            let padding = NSPoint(x: input.bounds.maxX - 3, y: input.bounds.midY)
            try document(try await dispatch(input.convert(padding, to: nil), control: control), sourceLocation: 100)

            let otherInput = try activate()
            otherInput.setSelectedRange(selected)
            try document(try await dispatch(center(styled, in: surface), control: control), sourceLocation: 100)
            try check(clip.documentVisibleRect.minX == 0, "Context actions moved the horizontal table viewport")
        }

        source.setSelectedRange((authored as NSString).range(of: "纯文字"))
        try document(try await dispatch(center(initialTable, in: surface), control: false), sourceLocation: 7)
        _ = try await dispatch(center(initialTable, in: surface), control: false, action: "全选")
        try check(source.selectedRange() == NSRange(location: 0, length: 111) && window.firstResponder === source,
                  "The native document menu's select-all did not select all 111 UTF-16 units")
        source.setSelectedRange(NSRange(location: 100, length: 0))
        try check(editor.text == authored && (try Data(contentsOf: file)) == bytes,
                  "Opening menus or selecting text changed source or disk")

        let input = try activate()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #if PARITY_TABLE
        let cell = try require(input as? CurrencyTextView, "Missing live cell editor")
        let keyboard = NSTextInputContext.current?.selectedKeyboardInputSource
        let missing = NSRange(location: NSNotFound, length: 0)
        let originalCurrency = CurrencyInput.enabled
        CurrencyInput.enabled = true
        cell.setSelectedRange(NSRange(location: cell.string.utf16.count, length: 0))
        cell.insertText("￥", replacementRange: missing)
        for (text, code) in [("x",7), ("_",27), ("2",19)] {
            try check(cell.inMarkdownMath(cell.selectedRange()), "cell formula ended before its delimiter")
            let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))!
            window.sendEvent(press)
        }
        pasteboard.setString("中文，￥", forType: .string)
        try check(cell.readSelection(from: pasteboard), "cell formula paste")
        cell.insertText("$", replacementRange: missing)
        try check(cell.string == "表格选择$x_2中文，￥$" && !cell.inMarkdownMath(cell.selectedRange()), "cell formula paste or exit: " + cell.string)
        cell.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: missing)
        try check(cell.hasMarkedText(), "composition did not start after cell formula")
        cell.insertText("中", replacementRange: missing)
        try check(!cell.hasMarkedText() && cell.string.hasSuffix("$中") &&
                  keyboard == NSTextInputContext.current?.selectedKeyboardInputSource, "marked input not restored")
        cell.insertText("", replacementRange: NSRange(location: 4, length: cell.string.utf16.count - 4))
        CurrencyInput.enabled = originalCurrency
        pasteboard.clearContents()
        #endif
        input.setSelectedRange(NSRange(location: 0, length: 2))
        let types = input.writablePasteboardTypes
        let written = input.writeSelection(to: pasteboard, types: types)
        let copied = pasteboard.readObjects(forClasses: [NSString.self])?.first as? String
        try check(written && copied == "表格", "Native cell copy differed: types=\(types), payload=\(copied ?? "none")")
        pasteboard.clearContents()
        pasteboard.setString("单元", forType: .string)
        try check(input.readSelection(from: pasteboard), "Named test pasteboard did not paste into the cell")
        let padding = NSPoint(x: input.bounds.maxX - 3, y: input.bounds.midY)
        try document(try await dispatch(input.convert(padding, to: nil), control: true), sourceLocation: 100)
        await editor.flushMarkdownCell()
        let draft = authored.replacingOccurrences(of: "| 表格选择 |", with: "| 单元选择 |")
        try check(editor.text == draft && (try Data(contentsOf: file)) == bytes,
                  "Document-scope secondary click lost the active cell draft or wrote to disk")
        #if PARITY_TABLE
        guard case let .native(parser) = MarkdownCellEditing.shared else { throw Failure("Need native table editing") }
        let raw = "| 甲 | 乙 |\r\n| --- | --- |\r\n| 左\\|右 | 3<br>4 |"
        for (sample, allowed) in [("plain text", true), ("", true), ("    code", false),
                                  ("$x+y$", false), ("~~~\ncode\n~~~", false), ("# 标题", false)] {
            let offset = sample.hasPrefix("~~~") ? 5 : min(2, sample.utf16.count)
            let edit = MarkdownTableTransfer.paste(raw, at: NSRange(location: offset, length: 0),
                                                   in: sample as NSString, layout: nil, parser: parser)
            try check((edit != nil) == allowed, "pending table destination: " + sample)
        }
        let model = try require(parser.restructure(raw)?.table(at: 0), "Cannot parse escaped pipe")
        for (first, last, end, expected) in [(2, 2, 3, "左\\|右"), (2, 3, 6, "左\\|右 | 3<br>4"), (3, 3, 6, "3<br>4")] {
            let r = try require(parser.sourceSelection(model, first: first, start: 0, last: last, end: end), "Missing source range")
            try check((raw as NSString).substring(with: r) == expected, "Incorrect source range for " + expected)
        }
        let doc = "首段\r\n\r\n" + raw + "\r\n\r\n末段\r\n"
        let table = try require(parser.restructure(raw)?.table(at: 6), "Cannot parse table")
        let edges = try require(parser.dropEdges(doc), "Missing block edges")
        try check(edges.count == 4 && edges[1] == 6, "Invalid edges: \(edges)")
        let move = try require(MarkdownTableTransfer.move(table, in: doc as NSString, to: doc.utf16.count), "Move table")
        try check((doc as NSString).replacingCharacters(in: move.range, with: move.text) == "首段\r\n\r\n末段\r\n\r\n" + raw + "\r\n", "Move changed CRLF")
        let editedInput = try require(views(native).compactMap { $0 as? AIReadingTable }.first?.textView, "No table")
        let box = try glyphBox("单元选择", in: editedInput)
        editedInput.mouseDown(with: try mouse(.leftMouseDown, center(box, in: editedInput), control: false, in: window))
        let field = try require(window.firstResponder as? NSTextView, "No field")
        let menu = try await dispatch(center(glyphBox("单元", in: field), in: field), control: false)
        let commands = try require(menu?.menu.item(withTitle: "表格")?.submenu, "Missing transfer commands")
        let cut = try require(commands.item(withTitle: "剪切表格"), "No cut command")
        commands.performActionForItem(at: commands.index(of: cut))
        let expected = whole.replacingOccurrences(of: "表格选择", with: "单元选择")
        try check(ProbeBoard.board.string(forType: .string) == expected && !editor.text.contains("单元选择"), "Cut lost clipboard or left table")
        // Paste in the same event cycle before asynchronous layout can finish.
        source.setSelectedRange(NSRange(location: 2, length: 0))
        source.paste(nil)
        try check(editor.text.hasPrefix("这是\r\n\r\n" + expected + "\r\n\r\n普通段落"), "Paste failed: \(editor.text)")
        try check(try Data(contentsOf: file) == bytes, "Transfer wrote to disk")
        try await until("pasted table") { views(editor).contains { $0 is MarkdownNativeTable } }
        let pasted = try require(views(editor).compactMap { $0 as? MarkdownNativeTable }.first, "Table missing after paste")
        let text = try require(views(pasted).compactMap { $0 as? AIReadingTable }.first?.textView, "No cells")
        text.mouseDown(with: try mouse(.leftMouseDown, center(glyphBox("单元选择", in: text), in: text), control: false, in: window))
        let handle = try require(views(editor).compactMap { $0 as? MarkdownMoveHandle }.first, "Move handle missing")
        window.trackingMove = true
        let from = center(handle.bounds, in: handle)
        let to = source.convert(NSPoint(x: source.visibleRect.midX, y: source.visibleRect.minY + 5), to: nil)
        app.postEvent(try mouse(.leftMouseUp, to, control: false, in: window), atStart: true)
        app.postEvent(try mouse(.leftMouseDragged, to, control: false, in: window), atStart: true)
        handle.mouseDown(with: try mouse(.leftMouseDown, from, control: false, in: window))
        try check(editor.text.hasPrefix(expected + "\r\n\r\n这是\r\n\r\n普通段落"), "Move did not reach the first block: \(editor.text)")
        ProbeBoard.board.releaseGlobally()
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="112" height="56"><rect width="112" height="56" fill="red"/></svg>"#.utf8)
        let imageURL = file.deletingLastPathComponent().appendingPathComponent("图.SVG")
        try svg.write(to: imageURL)
        let size = NSSize(width: 112, height: 56)
        try check(AIReadingPictures.localImage(imageURL)?.size == size, "Local SVG size")
        try check(AIReadingPictures.svgImage(Data(repeating: 32, count: AIReadingPictures.svgLimit + 1)) == nil, "Oversized SVG")
        let pictures = AIReadingPictures()
        var decoded: NSImage?
        pictures.onReady = { url, asset in if url == imageURL { decoded = asset.image } }
        pictures.request(imageURL)
        try await until("SVG in an AI reply") { decoded?.size == size }
        try check(decoded?.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil, "No rendered SVG")
        let probePath = file.deletingLastPathComponent().appendingPathComponent("输入.md").path
        editor.openDocument(path: probePath, text: "正文 $a$ 和 \u{60}$x$\u{60}")
        editor.focus()
        let body = try require(window.firstResponder as? NSTextView, "Markdown focus")
        body.setSelectedRange(NSRange(location: 5, length: 0))
        body.insertText("，", replacementRange: NSRange(location: NSNotFound, length: 0))
        try check(body.string.hasPrefix("正文 $a,$"), "Markdown punctuation outside the native typing path")
        body.setSelectedRange(NSRange(location: body.string.utf16.count, length: 0))
        for key in ["\\", "("] { body.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        try check(body.string.hasSuffix("\\(\\)") && body.selectedRange().location == body.string.utf16.count - 2, "Unpaired math")
        try check(try Data(contentsOf: file) == bytes, "A draft changed the fixture")
        print("PASS local SVG, AI SVG raster, native Markdown punctuation and delimiter caret")
        #endif
        print("PASS directed AppKit secondary and Ctrl-click, six table locations, local and document select-all, named-pasteboard draft")
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, control: Bool, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? .control : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1), "Missing native contextual event")
    }

    private static func glyphBox(_ word: String, in view: NSTextView) throws -> NSRect {
        let manager = try require(view.layoutManager, "Missing TextKit layout")
        let container = try require(view.textContainer, "Missing TextKit container")
        let range = (view.string as NSString).range(of: word)
        try check(range.location != NSNotFound, "Missing cell text: " + word)
        manager.ensureLayout(for: container)
        let glyph = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyph, in: container)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func until(_ description: String, _ ready: () -> Bool) async throws {
        for _ in 0..<350 {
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
}

#if PARITY_TABLE
@MainActor enum ProbeBoard {
    static let board = NSPasteboard.withUniqueName()
}
#endif
