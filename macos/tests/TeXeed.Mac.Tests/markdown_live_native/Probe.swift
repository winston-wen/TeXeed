import AppKit

@MainActor private final class MarkdownVerifierWindow: TeXeedWindow {
    override func center() {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor struct MarkdownLiveProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await verify(app); print("PASS live Markdown document"); exit(0) }
            catch { FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    private static var checksCommandState: Bool { CommandLine.arguments.contains("--command-state") }

    private static var expectedPointSize: CGFloat? {
        CommandLine.arguments.dropFirst(2).compactMap { Double($0).map { CGFloat($0) } }.first
    }

    static func verify(_ app: NSApplication) async throws {
        UserDefaults.standard.set(false, forKey: "live")
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let untouched = try Data(contentsOf: file)
        let owner: AppDelegate
        if CommandLine.arguments.contains("--offscreen") {
            let window = MarkdownVerifierWindow(contentRect: NSRect(x: -2500, y: 110, width: 1150, height: 760),
                                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                                backing: .buffered, defer: false)
            owner = AppDelegate(window: window)
        } else { owner = AppDelegate() }
        owner.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        owner.application(app, open: [file])
        let name = file.lastPathComponent
        do { try await until("standalone document launched") { app.windows.contains { $0.representedURL?.lastPathComponent == name } } }
        catch { print("Visible windows: \(app.windows.map { ($0.title, $0.representedURL?.path ?? "") })"); throw error }
        guard let window = app.windows.first(where: { $0.representedURL?.lastPathComponent == name }),
              let workspace = walk(window.contentView).compactMap({ $0 as? WorkspaceView }).first,
              let source = walk(workspace.editor).compactMap({ $0 as? NSTextView }).first,
              let storage = source.textStorage, let layout = source.layoutManager, let container = source.textContainer else {
            throw Failure("Missing the native document editor")
        }
        let edit = NSApp.mainMenu?.item(withTitle: "编辑")?.submenu
        let filesMenu = NSApp.mainMenu?.item(withTitle: "文件")?.submenu
        let viewMenu = NSApp.mainMenu?.item(withTitle: "视图")?.submenu
        if checksCommandState {
            for menu in [edit, filesMenu, viewMenu] { menu?.update() }
            try check(edit?.item(withTitle: "切换到 Markdown 源码")?.isEnabled == true
                      && edit?.item(withTitle: "格式化文档")?.isEnabled == false
                      && filesMenu?.item(withTitle: "保存")?.isEnabled == true
                      && viewMenu?.item(withTitle: "编译输出")?.isEnabled == false,
                      "Markdown menus did not reflect the active in-place editor")
            let chrome = walk(workspace).compactMap { $0 as? NSButton }
            try check(chrome.contains { $0.title == "⌃ 展开输出" && $0.accessibilityLabel() == "展开输出" && $0.isHidden }
                      && chrome.contains { $0.title == "就地编辑" && !$0.isHiddenOrHasHiddenAncestor
                          && $0.accessibilityLabel() == "切换到 Markdown 源码" },
                      "Markdown status bar showed compiler output or the wrong mode action")
        }

        let authored = source.string
        let original = authored as NSString
        let plain = original.range(of: "这是一段")
        let bold = original.range(of: "**粗体文字**")
        let italic = original.range(of: "*斜体*")
        guard plain.location != NSNotFound, bold.location != NSNotFound, italic.location != NSNotFound else {
            throw Failure("Markdown fixture was not the common Windows document")
        }

        func hidden(_ offset: Int) -> Bool {
            layout.ensureLayout(for: container)
            let glyph = layout.glyphIndexForCharacter(at: offset)
            return layout.propertyForGlyph(at: glyph).contains(.null)
        }
        func move(_ at: Int) {
            window.makeFirstResponder(source)
            source.setSelectedRange(NSRange(location: at, length: 0))
        }
        move(plain.location + 1)
        try await until("inactive bold and italic delimiters are hidden in the actual TextKit layout") {
            hidden(bold.location) && hidden(italic.location)
        }
        try check(source.string == authored, "Rendered source offsets or characters were replaced")
        try check(workspace.markdownPresentation == nil, "Standalone document allocated a separate render pane")
        let heading = original.range(of: "行内编辑与预览")
        let formula = original.range(of: "$$")
        let graphic = original.range(of: "![进度图]")
        let paragraphSize = (storage.attribute(.font, at: plain.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        let headingSize = (storage.attribute(.font, at: heading.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0
        try check(headingSize > paragraphSize + 2, "The actual heading glyphs must be larger than paragraph glyphs")
        if let expectedPointSize {
            try check(paragraphSize == expectedPointSize, "Unexpected rendered point size: \(paragraphSize) vs \(expectedPointSize)")
        }
        func projected(_ range: NSRange) -> Bool {
            layout.ensureLayout(forCharacterRange: range)
            return layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: range.location)).contains(.controlCharacter)
        }
        func hasTypesetFormula() -> Bool {
            let glyph = layout.glyphIndexForCharacter(at: formula.location)
            let bounds = layout.delegate?.layoutManager?(layout, boundingBoxForControlGlyphAt: glyph, for: container,
                                                         proposedLineFragment: .zero, glyphPosition: .zero, characterIndex: formula.location) ?? .zero
            // The TeX box is narrower and taller than the temporary monospace source label for this expression.
            return projected(formula) && bounds.width > 50 && bounds.width < 120 && bounds.height > 20
        }
        try await until("the TeX typeset display formula and local image are in the native editor") {
            hasTypesetFormula() && projected(graphic)
        }
        let inline = original.range(of: "$a+b$")
        if inline.location != NSNotFound {
            try await until("native inline formula is projected") { projected(inline) }
            move(inline.location + 2)
            try await until("inline formula reveal does not expose the independent display math") {
                !projected(inline) && projected(formula)
            }
            move(plain.location)
            try await until("leaving inline formula restores the two separate render boxes") { projected(inline) && projected(formula) }
            let glyph = layout.glyphIndexForCharacter(at: inline.location)
            let box = layout.delegate?.layoutManager?(layout, boundingBoxForControlGlyphAt: glyph, for: container,
                                                        proposedLineFragment: .zero, glyphPosition: .zero, characterIndex: inline.location) ?? .zero
            try check(box.width > 7 && box.height > 5, "Inline formula has no visible native layout box")
            print("APPKIT_MARKDOWN_METRICS body=\(paragraphSize) heading=\(headingSize) inline=\(box.size)")
        }
        try capture(workspace, to: file.deletingLastPathComponent().appendingPathComponent("markdown-rendered.png"))
        try toggleMode()
        try toggleMode()
        try check(hasTypesetFormula(), "Switching back to presentation discarded the already typeset TeX box")
        move(bold.location + 3)
        try await until("entering bold reveals only that syntax") { !hidden(bold.location) && hidden(italic.location) }
        move(italic.location + 1)
        try await until("crossing within the same line rerenders the neighboring span") { hidden(bold.location) && !hidden(italic.location) }
        move(NSMaxRange(bold))
        try await until("closing boundary is still inside the author syntax") { !hidden(bold.location) && hidden(italic.location) }
        move(NSMaxRange(bold) + 1)
        try await until("leaving the boundary restores bold while entering the neighboring italic span") {
            hidden(bold.location) && !hidden(italic.location)
        }

        move(bold.location + 4)
        source.insertText("新", replacementRange: source.selectedRange())
        let draft = source.string
        let location = source.selectedRange()
        try toggleMode()
        try await until("source mode switches the same text view into raw editing") { !hidden(bold.location) && !hidden(italic.location + 1) }
        try check(source.textStorage === storage && source.selectedRange() == location && source.string == draft && window.firstResponder === source,
                  "Source toggle replaced the view, raw buffer, insertion position or draft")
        try capture(workspace, to: file.deletingLastPathComponent().appendingPathComponent("markdown-source.png"))
        try toggleMode()
        source.undoManager?.undo()
        try await until("document undo stays in the same source after switching modes") { source.string == authored }
        try check(source.textStorage === storage, "Returning to presentation replaced NSTextStorage")
        try await until("display formula after undo has settled") { projected(formula) }
        move(formula.location)
        try await until("entering the formula makes its TeX source editable") { !projected(formula) }
        let mathCode = (source.string as NSString).range(of: "x^2 + y^2 = z^2")
        source.setSelectedRange(mathCode)
        source.insertText("x^2 + y^2 = r^2", replacementRange: mathCode)
        move(plain.location + 1)
        try await until("the edited formula renders in place from the document draft") {
            source.string.contains("x^2 + y^2 = r^2") && projected(formula)
        }
        source.undoManager?.undo()
        try await until("formula undo restores the original raw source") { source.string == authored }
        try await until("local image projection returned") { projected(graphic) }
        let imageGlyph = layout.glyphIndexForCharacter(at: graphic.location)
        let imageRow = layout.lineFragmentRect(forGlyphAt: imageGlyph, effectiveRange: nil)
        let imagePosition = layout.location(forGlyphAt: imageGlyph)
        let inset = source.textContainerOrigin
        let imagePoint = source.convert(NSPoint(x: inset.x + imageRow.minX + imagePosition.x + 22,
                                                y: inset.y + imageRow.minY + imagePosition.y - 15), to: nil)
        source.mouseDown(with: click(at: imagePoint, in: window))
        try await until("clicking the rendered image reveals the author syntax in the same editor") {
            source.selectedRange() == NSRange(location: graphic.location + 2, length: 3) && !projected(graphic)
        }
        let missingImages = [
            ("![本地坏图](missing-parity.png)", ")  无法读取"),
            ("![内联坏图](missing-inline.png)", ")  无法读取"),
            ("![远程图片](https://invalid.example/parity.png)", "[图片] 远程图片")
        ]
        for (markup, caption) in missingImages {
            let range = original.range(of: markup)
            try check(range.location != NSNotFound, "Missing image fixture was not installed")
            move(plain.location + 1)
            source.scrollRangeToVisible(range)
            let local = markup.contains("missing-")
            let object = local ? NSRange(location: NSMaxRange(range) - 1, length: 1) : range
            try await until("Markdown image should render the fallback \(caption)") { projected(object) }
            let glyph = layout.glyphIndexForCharacter(at: object.location)
            let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let position = layout.location(forGlyphAt: glyph)
            let bounds = layout.delegate?.layoutManager?(layout, boundingBoxForControlGlyphAt: glyph, for: container,
                                                        proposedLineFragment: row, glyphPosition: position,
                                                        characterIndex: object.location) ?? .zero
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 15)
            let label = NSMutableAttributedString(string: caption, attributes: [.font: font])
            if local {
                label.addAttribute(.font, value: NSFont.systemFont(ofSize: font.pointSize * 0.85),
                                   range: NSRange(location: 1, length: label.length - 1))
            }
            let captionWidth = label.size().width
            try check(abs(bounds.width - captionWidth) < 2, "Unexpected fallback width for \(caption): \(bounds.width), expected \(captionWidth)")
            if markup.contains("missing-parity.png") {
                try capture(workspace, to: file.deletingLastPathComponent().appendingPathComponent("markdown-image-fallback.png"))
            }
            if local {
                let path = original.range(of: "missing-", options: .literal, range: range)
                let run = layout.glyphRange(forCharacterRange: path, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: run, in: container)
                try check(!projected(range) && box.width > 0, "Local image path must be readable before a click")
                clickAndRelease(source, at: source.convert(NSPoint(x: inset.x + box.minX + 1, y: inset.y + box.midY), to: nil), in: window)
                try check(source.selectedRange() == NSRange(location: path.location, length: 0) && window.firstResponder === source &&
                          projected(object) && source.string == authored, "Local path click changed the document or warning")
                continue
            }
            let point = source.convert(NSPoint(x: inset.x + row.minX + position.x + bounds.width * 0.75,
                                               y: inset.y + row.minY + position.y - bounds.midY), to: nil)
            clickAndRelease(source, at: point, in: window)
            try check(source.selectedRange() == NSRange(location: range.location, length: 0) && window.firstResponder === source,
                      "Clicking \(caption) should place the caret at the start of its source, got \(source.selectedRange())")
            try await until("image fallback reveals its original Markdown") { !projected(range) && source.string == authored }
        }
        try await verifyViewport(window: window, source: source, layout: layout, marker: original.range(of: "样例清单"))
        let bytes = try Data(contentsOf: file)
        try check(bytes == untouched && bytes.starts(with: [0xef, 0xbb, 0xbf]) && bytes.enumerated().allSatisfy { index, value in
            value != 10 || (index > 0 && bytes[index - 1] == 13)
        }, "Loading, typing, toggling or undo changed the untouched fixture file bytes")
        try await verifyTable(in: window, source: source, workspace: workspace, authored: authored, file: file, originalBytes: bytes)

        if checksCommandState {
            let typesetting = NSApp.mainMenu?.item(withTitle: "排版")?.submenu
            try await until("Markdown save finished before opening another project") {
                typesetting?.update()
                return typesetting?.item(withTitle: "停止编译")?.isEnabled == false
            }
            let latex = file.deletingLastPathComponent().appendingPathComponent("ResearchNote/main.tex")
            owner.application(app, open: [latex])
            try await until("TeX source opened after the Markdown project") {
                workspace.editor.documentPath == latex.path
            }
            try await until("Returning to TeX restores compiler and source menu commands") {
                for menu in [edit, filesMenu, viewMenu] { menu?.update() }
                return edit?.item(withTitle: "切换注释")?.isEnabled == true
                    && edit?.item(withTitle: "格式化文档")?.isEnabled == true
                    && filesMenu?.item(withTitle: "保存并编译")?.isEnabled == true
                    && viewMenu?.item(withTitle: "编译输出")?.isEnabled == true
                    && walk(workspace).compactMap { $0 as? NSButton }.contains {
                        $0.title == "⌃ 展开输出" && $0.accessibilityLabel() == "展开输出" && !$0.isHiddenOrHasHiddenAncestor
                    }
            }
            print("PASS Markdown commands, compiler disclosure, source switch and TeX restoration")
        }
    }

    static func verifyTable(in window: NSWindow, source: NSTextView, workspace: WorkspaceView,
                            authored: String, file: URL, originalBytes: Data) async throws {
        let tableSource = (source.string as NSString).range(of: "| 项目 |")
        source.scrollRangeToVisible(tableSource)
        func tableScroll() -> AIReadingTable? {
            walk(source).compactMap { $0 as? MarkdownNativeTable }
                .filter { !$0.visibleRect.isEmpty }
                .flatMap(walk)
                .compactMap { $0 as? AIReadingTable }
                .first { $0.textView.string.contains("数量") }
        }
        try await until("projected table inside the same AppKit source view") {
            tableScroll() != nil
        }
        guard let scroll = tableScroll() else {
            throw Failure("Missing native table text")
        }
        let tableText = scroll.textView
        let marker = (tableText.string as NSString).range(of: "数量")
        guard marker.location != NSNotFound, let layout = tableText.layoutManager, let container = tableText.textContainer else {
            throw Failure("Missing actual rendered header")
        }
        let glyphs = layout.glyphRange(forCharacterRange: marker, actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
        if let expectedPointSize {
            let font = tableText.textStorage?.attribute(.font, at: marker.location, effectiveRange: nil) as? NSFont
            try check(font?.pointSize == expectedPointSize, "Rendered table does not use the Markdown body size")
        }
        let origin = tableText.textContainerOrigin
        let point = tableText.convert(NSPoint(x: origin.x + box.maxX - 0.1, y: origin.y + box.midY), to: nil)
        tableText.mouseDown(with: click(at: point, in: window))
        try await until("cell receives native focus without replacing the document") {
            (window.firstResponder as? NSTextView)?.string == "数量" && workspace.isEditingMarkdownTable
        }
        let cell = window.firstResponder as! NSTextView
        if let expectedPointSize {
            try check(cell.font?.pointSize == expectedPointSize, "The cell editor uses a different point size from the rendered table")
        }
        try check(cell.selectedRange() == NSRange(location: 2, length: 0) && cell.alignment == .right,
                  "Header click should put the caret at cell end and keep right alignment")
        try capture(workspace, to: file.deletingLastPathComponent().appendingPathComponent("markdown-table-editing.png"))
        cell.insertText("项", replacementRange: cell.selectedRange())
        try await until("cell edit reached the same backing raw storage") { source.string.contains("| 项目 | 数量项 |") }
        cell.keyDown(with: key(48, "\t", window: window))
        try await until("Tab visits next native table cell") {
            (window.firstResponder as? NSTextView)?.string == "纸笔" && (window.firstResponder as? NSTextView)?.selectedRange().length == 2
        }
        (window.firstResponder as? NSTextView)?.keyDown(with: key(48, "\t", modifiers: .shift, window: window))
        try await until("Shift+Tab revisits edited header") { (window.firstResponder as? NSTextView)?.string == "数量项" }
        let active = window.firstResponder as! NSTextView
        try check(active.performKeyEquivalent(with: key(6, "z", modifiers: .command, window: window)), "Cell undo did not reach the document stack")
        try await until("document undo preserves the active native cell") { source.string == authored && window.firstResponder === active && active.string == "数量" }
        try check(active.performKeyEquivalent(with: key(6, "z", modifiers: [.command, .shift], window: window)), "Cell redo did not reach the document stack")
        try await until("document redo preserves the active native cell") {
            source.string.contains("| 项目 | 数量项 |") && window.firstResponder === active && active.string == "数量项"
        }
        active.keyDown(with: key(53, "\u{1b}", window: window))
        try await until("Escape returns to the same live Markdown document") { !workspace.isEditingMarkdownTable && window.firstResponder === source }
        let buffer = source.string as NSString
        let lastRow = buffer.range(of: "| 草稿 | 1 |")
        let afterTable = NSMaxRange(buffer.lineRange(for: lastRow))
        try check(source.selectedRange() == NSRange(location: afterTable, length: 0), "Escape did not place the source caret at the next line")
        let disk = try Data(contentsOf: file)
        try check(disk == originalBytes, "Live table edit or Escape wrote unsaved file bytes")
        let files = NSApp.mainMenu?.item(withTitle: "文件")?.submenu
        files?.update()
        guard let save = files?.item(withTitle: "保存"), let action = save.action, NSApp.sendAction(action, to: save.target, from: save) else {
            throw Failure("Markdown editor did not dispatch the existing document Save")
        }
        guard let expected = String(data: originalBytes.dropFirst(3), encoding: .utf8) else { throw Failure("Expected a UTF-8 fixture") }
        let expectedBytes = Data([0xef, 0xbb, 0xbf]) + Data(expected.replacingOccurrences(of: "| 项目 | 数量 |", with: "| 项目 | 数量项 |").utf8)
        try await until("native save preserved exact BOM, CRLF and neighboring source bytes") {
            (try? Data(contentsOf: file)) == expectedBytes
        }
    }

    static func verifyViewport(window: NSWindow, source: NSTextView, layout: NSLayoutManager, marker: NSRange) async throws {
        let previous = window.contentView!.bounds.size
        window.setContentSize(NSSize(width: previous.width, height: 385))
        defer { window.setContentSize(previous) }
        try await until("document viewport can locate the rendered heading") {
            source.enclosingScrollView.map { $0.documentVisibleRect.height < 385 } == true
        }
        guard let scroll = source.enclosingScrollView else { throw Failure("Missing document scroll host") }
        layout.ensureLayout(forCharacterRange: marker)
        let row = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: marker.location), effectiveRange: nil)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: row.minY + source.textContainerOrigin.y + 3))
        scroll.reflectScrolledClipView(scroll.contentView)
        guard let before = MarkdownSourceViewport.capture(in: source) else { throw Failure("Missing visible source anchor") }
        let selection = source.selectedRange()
        try toggleMode()
        let raw = MarkdownSourceViewport.capture(in: source)
        try check(raw?.offset == before.offset && abs((raw?.inset ?? -9) - before.inset) <= 1,
                  "Source mode moved the visible line or screen position, rendered=\(before) raw=\(String(describing: raw))")
        try toggleMode()
        try await until("rendered mode restores the same visible line and selection") {
            let live = MarkdownSourceViewport.capture(in: source)
            return source.selectedRange() == selection && live?.offset == before.offset && abs((live?.inset ?? -9) - before.inset) <= 1
        }
    }

    static func toggleMode() throws {
        let edit = NSApp.mainMenu?.item(withTitle: "编辑")?.submenu
        edit?.update()
        let toSource = "切换到 Markdown 源码"
        let toLive = "切换到就地编辑"
        guard let item = edit?.items.first(where: { $0.keyEquivalent == "/" }), let action = item.action,
              item.title == toSource || item.title == toLive || (!checksCommandState && item.title == "切换源码与排版") else {
            throw Failure("The native Edit menu did not expose the current Markdown mode action")
        }
        let nextTitle = item.title == toSource ? toLive : toSource
        guard NSApp.sendAction(action, to: item.target, from: item) else {
            throw Failure("The native Edit menu did not dispatch Markdown mode switching")
        }
        if checksCommandState {
            edit?.update()
            try check(item.title == nextTitle, "The native Edit menu kept a stale Markdown mode action")
        }
    }

    static func capture(_ view: NSView, to url: URL) throws {
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Missing native snapshot") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    static func click(at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    static func clickAndRelease(_ source: NSTextView, at point: NSPoint, in window: NSWindow) {
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        NSApp.postEvent(up, atStart: true)
        source.mouseDown(with: click(at: point, in: window))
    }

    static func check(_ condition: Bool, _ context: String) throws {
        if !condition { throw Failure(context) }
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(label)
    }

    static func walk(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(walk)
    }
}
