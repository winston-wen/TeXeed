import AppKit

@MainActor private final class SearchTestWindow: TeXeedWindow {
    override func center() {}
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum SourceSearchProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(app); print("PASS native source find and replace"); exit(0) }
            catch { fputs("FAIL \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws {
        UserDefaults.standard.set(false, forKey: "live")
        let main = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let project = main.deletingLastPathComponent()
        let other = project.appendingPathComponent("other.tex")
        let original = try Data(contentsOf: main)
        let second = try Data(contentsOf: other)
        let window = SearchTestWindow(contentRect: NSRect(x: -2500, y: 55, width: 1200, height: 760),
                                      styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        try await until("The first source document did not open") {
            window.representedURL?.resolvingSymlinksInPath() == main.resolvingSymlinksInPath()
        }
        let workspace = try need(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let pane = workspace.editor
        func source() throws -> NSTextView {
            try need(views(pane).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor }, "No actual source editor")
        }
        let editor = try source()
        let originalSource = editor.string
        func panel() -> NSView? {
            views(pane).first { $0.accessibilityIdentifier() == "TeXeed.SourceSearchPanel" }
        }
        func field(_ title: String) throws -> NSTextField {
            try need(views(panel()).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.accessibilityLabel() == title },
                     "Missing search field \(title)")
        }
        func button(_ name: String) throws -> NSButton {
            try need(views(panel()).compactMap { $0 as? NSButton }.first { $0.title == name || $0.accessibilityLabel() == name },
                     "Missing search button \(name)")
        }
        func input(_ field: NSTextField, _ value: String) throws {
            window.makeFirstResponder(field)
            let text = try need(field.currentEditor() as? NSTextView, "Missing field editor")
            text.insertText(value, replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        }
        func key(_ code: UInt16, value: String, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code), "Missing key event")
            NSApp.sendEvent(event)
        }
        func open(_ title: String) throws {
            let edit = app.mainMenu?.item(withTitle: "编辑")?.submenu
            edit?.update()
            let item = try need(edit?.item(withTitle: title), "Missing Edit menu command \(title)")
            let action = try need(item.action, "Missing command action")
            try check(app.sendAction(action, to: item.target, from: item), "Could not dispatch search menu")
        }
        func selected() -> NSRange { editor.selectedRange() }
        func highlights(_ offsets: [Int]) -> Bool {
            offsets.allSatisfy { editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil }
        }
        func status(_ text: String) -> Bool {
            views(panel()).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(text) && !$0.isHiddenOrHasHiddenAncestor }
        }

        try check(editor.string.utf16.count == 126, "Expected the authoritative 126-byte source fixture")
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 57, length: 3))
        try open("查找")
        let query = try field("查找")
        try await until("Selection-prefilled query and five literal matches") {
            query.stringValue == "cat" && highlights([57, 61, 66, 73, 77])
        }
        try check(window.firstResponder === query.currentEditor(), "Find did not focus the query")
        try key(99, value: "\u{F706}")
        try check(selected() == NSRange(location: 61, length: 3), "F3 did not move to Cat")
        try key(99, value: "\u{F706}", modifiers: .shift)
        try check(selected() == NSRange(location: 57, length: 3), "Shift+F3 did not return to cat")
        try key(36, value: "\r")
        try check(selected() == NSRange(location: 61, length: 3), "Return did not move to Cat")
        try key(36, value: "\r", modifiers: .shift)
        try check(selected() == NSRange(location: 57, length: 3), "Shift+Return did not return to cat")
        try button("上一个匹配").performClick(nil)
        try check(selected() == NSRange(location: 77, length: 3), "The previous button did not wrap to the last match")
        try button("下一个匹配").performClick(nil)
        try check(selected() == NSRange(location: 57, length: 3), "The next button did not wrap to the first match")
        try key(5, value: "g", modifiers: .command)
        try check(selected() == NSRange(location: 61, length: 3), "Command+G did not advance the match")
        try key(53, value: "\u{1b}")
        try check(panel() == nil && window.firstResponder === editor && selected() == NSRange(location: 61, length: 3),
                  "Escape changed the source selection or focus")

        try open("替换")
        try check(query.stringValue == "Cat", "From a closed panel Replace did not prefill the source selection")
        let replacement = try field("替换为")
        try input(query, "cat")
        try button("全词匹配").performClick(nil)
        try await until("Whole-word matches do not include scatter") { highlights([57, 61, 73, 77]) && !highlights([66]) }
        try button("区分大小写").performClick(nil)
        try await until("Case-sensitive matches are exactly the two lowercase words") { highlights([57, 73]) && !highlights([61, 77]) }
        try input(query, #"([a-z]+)=(\d+)"#)
        try button("正则表达式").performClick(nil)
        try await until("Four case-sensitive regex matches") { highlights([83, 88, 95, 106]) && !highlights([99]) }
        try input(replacement, "$2:$1")
        editor.setSelectedRange(NSRange(location: 83, length: 4))
        try button("替换当前").performClick(nil)
        editor.setSelectedRange(NSRange(location: 88, length: 6))
        try await until("Moving the selection while a replacement waits rejects the old edit") {
            status("选区已移动") && editor.string == originalSource && selected() == NSRange(location: 88, length: 6)
        }
        editor.setSelectedRange(NSRange(location: 83, length: 4))
        try button("替换当前").performClick(nil)
        pane.isHidden = true
        pane.isHidden = false
        try await Task.sleep(for: .milliseconds(240))
        try await until("Hiding the pane cancels the pending replacement and restores search on reveal") {
            highlights([83, 88, 95, 106]) && editor.string == originalSource
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try button("替换当前").performClick(nil)
        try await until("First current replacement only selects a=12") {
            selected() == NSRange(location: 83, length: 4) && status("已选中下一处匹配")
        }
        try check(window.firstResponder === replacement.currentEditor() && editor.string == originalSource,
                  "Selecting the first match edited the file or lost replacement focus")
        try key(36, value: "\r")
        do {
            try await until("Numeric replacement and selection advance") {
                editor.string.contains("12:a bee=34") && selected() == NSRange(location: 88, length: 6) && status("已替换 1 处")
            }
        } catch {
            print("Source \(editor.string.debugDescription) selection \(selected()) focus \(String(describing: window.firstResponder))")
            print(views(panel()).compactMap { ($0 as? NSTextField)?.stringValue })
            throw error
        }
        try check(window.firstResponder === editor, "Replacing current did not focus the document for Undo")
        editor.undoManager?.undo()
        try await until("First replacement undone") { editor.string == originalSource }
        try check(selected() == NSRange(location: 83, length: 4), "Undo did not restore the original matched selection")
        try key(53, value: "\u{1b}")
        editor.setSelectedRange(NSRange(location: 81, length: 13))
        try open("查找")
        try check(query.stringValue == #"%\ a=12\ bee=34"# && replacement.isHiddenOrHasHiddenAncestor,
                  "Regex prefill did not escape the two literal spaces")
        try open("替换")

        try input(query, #"(?<name>[a-z]+)=(?<value>\d+)"#)
        try await until("Named capture matches are ready") { highlights([83, 88, 95, 106]) }
        editor.setSelectedRange(NSRange(location: 88, length: 6))
        try input(replacement, "${value}:${name}")
        try button("全部替换").performClick(nil)
        try await until("Named group replace all modified four matches, keeping source selection") {
            editor.string.contains("12:a 34:bee 7:c A=99") && editor.string.contains("42:z")
                && selected() == NSRange(location: 88, length: 6) && status("已替换 4 处")
        }
        try check(editor.undoManager?.canUndo == true && window.firstResponder === editor,
                  "Replace all did not focus the document with undo ready")
        editor.undoManager?.undo()
        try await until("One document undo restored all four matches") { editor.string == originalSource }
        try check(selected() == NSRange(location: 88, length: 6), "Group undo did not restore the active match selection")
        editor.undoManager?.redo()
        try check(editor.string.contains("12:a 34:bee 7:c A=99") && selected() == NSRange(location: 88, length: 6),
                  "Group redo did not restore the replacement selection")
        editor.undoManager?.undo()
        try input(query, "[")
        try await until("Invalid regex surfaced in query") { status("查找表达式无效") }
        try button("全部替换").performClick(nil)
        try await until("Invalid regex leaves replacement focus and bytes") {
            editor.string == originalSource && selected() == NSRange(location: 88, length: 6)
                && status("查找表达式无效") && window.firstResponder === replacement.currentEditor()
        }

        workspace.onRow?(SidebarRow(title: other.lastPathComponent, path: other.path))
        try await until("The other tab loaded without closing or resetting the search input") {
            pane.documentPath == other.path && panel() != nil && query.stringValue == "[" && status("仅替换当前文件")
        }
        let otherEditor = try source()
        try check(otherEditor !== editor && otherEditor.string == String(decoding: second, as: UTF8.self),
                  "The second document or its text was replaced")
        workspace.onRow?(SidebarRow(title: main.lastPathComponent, path: main.path))
        try await until("Original active tab and search state restored") { pane.documentPath == main.path && panel() != nil }
        try check(try source() === editor && editor.string == originalSource && query.stringValue == "[",
                  "A source tab switch lost document or search field identity")
        let data = try Data(contentsOf: main)
        let otherData = try Data(contentsOf: other)
        try check(data == original && otherData == second, "Find and replace unexpectedly wrote either source file")

        window.makeFirstResponder(editor)
        editor.insertText("a😀z", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try check(editor.string == "a😀z", "Could not edit the in-memory Unicode fixture")
        try button("全词匹配").performClick(nil)
        try check(try button("全词匹配").state == .off, "Unicode fixture retained whole-word matching")
        try input(query, #"\uD83D"#)
        try input(replacement, "X")
        try button("全部替换").performClick(nil)
        do {
            try await until("A partial surrogate replacement rejects the whole edit") {
                status("无法保留的 Unicode 字符") && editor.string == "a😀z"
            }
        } catch {
            print("Unicode source \(editor.string.debugDescription), selection \(selected())")
            print(views(panel()).compactMap { ($0 as? NSTextField)?.stringValue })
            throw error
        }
        try input(query, ".")
        try button("全部替换").performClick(nil)
        try await until("A valid replacement of all four UTF-16 units succeeds") {
            status("已替换 4 处") && editor.string == "XXXX"
        }
        editor.undoManager?.undo()
        try check(editor.string == "a😀z", "Unicode replacement failed to undo")

        try verifyGeometry(main: main, text: originalSource)
    }

    static func verifyGeometry(main: URL, text: String) throws {
        let frame = NSRect(x: -2400, y: 55, width: 800, height: 600)
        let window = SearchTestWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = SourceEditor(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = pane
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        pane.openDocument(path: main.path, text: text)
        pane.find(replacing: true)
        for width: CGFloat in [800, 300] {
            window.setContentSize(NSSize(width: width, height: 600))
            pane.layoutSubtreeIfNeeded()
            let panel = try need(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.SourceSearchPanel" }, "Missing geometry panel")
            let fields = views(panel).compactMap { $0 as? NSTextField }.filter(\.isEditable)
            let query = try need(fields.first { $0.accessibilityLabel() == "查找" }, "Missing query field")
            let replace = try need(fields.first { $0.accessibilityLabel() == "替换为" }, "Missing replacement field")
            let queryFrame = query.convert(query.bounds, to: pane)
            let replaceFrame = replace.convert(replace.bounds, to: pane)
            let queryPosition = NSPoint(x: queryFrame.minX, y: pane.bounds.height - queryFrame.maxY)
            let replacePosition = NSPoint(x: replaceFrame.minX, y: pane.bounds.height - replaceFrame.maxY)
            let panelFrame = panel.convert(panel.bounds, to: pane)
            print("Search source width \(pane.bounds.width), query \(queryPosition) \(queryFrame.size), replacement \(replacePosition) \(replaceFrame.size)")
            try check(pane.bounds.contains(queryFrame) && pane.bounds.contains(replaceFrame), "Narrow source clipped search controls")
            try check(abs(queryPosition.x - (pane.bounds.width - 226)) < 1 && abs(queryPosition.y - 20) < 1
                      && abs(queryFrame.width - 144) < 1 && abs(queryFrame.height - 28) < 1
                      && abs(replacePosition.x - (pane.bounds.width - 250)) < 1 && abs(replacePosition.y - 88.5) < 1
                      && abs(replaceFrame.width - 244) < 1 && abs(replaceFrame.height - 28) < 1
                      && abs(panelFrame.width - 256) < 1 && abs(panelFrame.height - 159.5) < 1,
                      "Source search geometry differed from the Windows reference")
        }
    }

    static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(message)
    }

    static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure(message) }
    }
}
