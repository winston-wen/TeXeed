import AppKit

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let documentItems = ["批注到当前会话", "", "撤销", "重做", "", "剪切", "复制", "粘贴", "全选", "",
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
        let window = TeXeedWindow(contentRect: NSRect(x: -2100, y: -1450, width: 850, height: 650),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: .zero)
        editor.onAnnotateSelection = { _ in }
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
            try check(menu.titles == cellItems + ["", "表格"] && menu.recipient === editor && window.firstResponder === editor &&
                      native.isEditing, "Wrong local menu or input focus: \(menu.titles)")
            let commands = try require(menu.menu.item(withTitle: "表格")?.submenu, "Missing table commands")
            try check(commands.item(withTitle: "在下方插入行")?.target === native &&
                      commands.item(withTitle: "删除列")?.target === native, "Table commands escaped the active table")
            try check(editor.selectedRange() == selection, "Cell contextual click changed selection or caret")
            try check(menu.menu.items.prefix(cellItems.count).allSatisfy { $0.target === editor } && menu.enabled.prefix(2).allSatisfy { $0 == (selection.length > 0) },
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
