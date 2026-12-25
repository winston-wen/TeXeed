import AppKit

@main @MainActor private enum FixedPromptProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        let foreground = ProcessInfo.processInfo.environment["TEXEED_FIXED_PROMPT_FOREGROUND"] == "1"
        app.setActivationPolicy(foreground ? .accessory : .prohibited)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let previous = NSWorkspace.shared.frontmostApplication
        let foreground = ProcessInfo.processInfo.environment["TEXEED_FIXED_PROMPT_FOREGROUND"] == "1"
        let owner = TeXeedWindow(contentRect: NSRect(x: -3400, y: -1800, width: 880, height: 660),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
        owner.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["PROMPT_THEME"] == "light" ? .aqua : .darkAqua)
        let source = ActionButton("原控件", fire: {})
        source.frame = NSRect(x: 12, y: 15, width: 130, height: 30)
        owner.contentView?.addSubview(source)
        if foreground {
            owner.center()
            owner.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await until("foreground owner") { owner.isKeyWindow }
        } else {
            owner.alphaValue = 0
            owner.orderBack(nil)
        }
        _ = owner.makeFirstResponder(source)
        defer {
            owner.orderOut(nil)
            if foreground { previous?.activate() }
        }
        func open(_ name: String, action: () -> Void) async throws -> NSWindow {
            if !foreground && !owner.isVisible { owner.orderBack(nil) }
            action()
            try await until("opened " + name) { NSApp.modalWindow?.accessibilityIdentifier() == "TeXeed.AI." + name }
            let dialog = try need(NSApp.modalWindow, "no modal")
            try check(dialog.parent === owner && owner.attachedSheet == nil && !dialog.styleMask.contains(.resizable), "Not a fixed owned window")
            if foreground { try check(dialog.isKeyWindow && !owner.isKeyWindow, "Owner stayed key") }
            return dialog
        }
        func closed() async throws {
            try await until("closed and restored") {
                NSApp.modalWindow == nil && (owner.childWindows ?? []).isEmpty && (!foreground || owner.isKeyWindow)
            }
            try check(owner.firstResponder === source, "Previous owner focus was lost")
        }
        func key(_ dialog: NSWindow, _ code: UInt16, _ characters: String, _ mods: NSEvent.ModifierFlags = []) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code), "no key")
            dialog.sendEvent(event)
        }
        func children(_ dialog: NSWindow) throws -> (NSView, NSTextField?, NSButton, NSButton) {
            let root = try need(dialog.contentView, "no frame")
            let id = dialog.accessibilityIdentifier()
            func find(_ name: String) -> NSView? { views(root).first { $0.accessibilityIdentifier() == id + "." + name } }
            return (try need(find("Client"), "no client"), find("Input") as? NSTextField,
                    try need(find("Cancel") as? NSButton, "no cancel"), try need(find("Accept") as? NSButton, "no accept"))
        }
        func geometry(_ dialog: NSWindow) throws -> [String: Any] {
            let (client, _, _, _) = try children(dialog)
            let box = client.convert(client.bounds, to: dialog.contentView)
            let roles: [[String: Any]] = views(client).dropFirst().map { view in
                let r = view.convert(view.bounds, to: client)
                let id = view.accessibilityIdentifier().split(separator: ".").last.map(String.init) ?? ""
                return ["role": id, "box": [r.minX, r.minY, r.width, r.height]]
            }
            return ["window": [dialog.frame.width, dialog.frame.height], "client": [box.minX, box.minY, box.width, box.height], "roles": roles]
        }
        func replace(_ field: NSTextField, _ string: String) throws -> NSTextView {
            let editor = try need(field.currentEditor() as? NSTextView, "Missing active field editor")
            editor.insertText(string, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return editor
        }
        func editKeys(_ dialog: NSWindow, field: NSTextField, cancel: NSButton, accept: NSButton, initial: String) throws {
            let editor = try need(field.currentEditor() as? NSTextView, "No initial field-editor focus")
            try check(editor.string == initial && editor.selectedRange() == NSRange(location: 0, length: initial.utf16.count), "Initial text not selected")
            try key(dialog,48,"\t"); try check(dialog.firstResponder === cancel, "Cancel is not first after the field")
            try key(dialog,48,"\t"); try check(dialog.firstResponder === accept, "Accept is not second")
            try key(dialog,48,"\t"); try check(dialog.firstResponder === field.currentEditor(), "Tab did not return to field")
            try key(dialog,48,"\u{19}",.shift); try check(dialog.firstResponder === accept, "Reverse Tab did not wrap")
            try key(dialog,48,"\u{19}",.shift); try check(dialog.firstResponder === cancel, "Reverse Tab did not reach cancel")
            try key(dialog,48,"\u{19}",.shift); try check(dialog.firstResponder === field.currentEditor(), "Reverse Tab did not reach field")
        }

        var metrics: [String: Any] = [:]
        func heap() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return stats.size_in_use
        }
        func elapsed(_ start: UInt64) -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        func measure(_ name: String, _ dialog: NSWindow, _ field: NSTextField, _ start: UInt64, _ prior: Int) async throws {
            dialog.contentView?.layoutSubtreeIfNeeded()
            let entry = elapsed(start)
            try await Task.sleep(for: .milliseconds(60))
            let settled = elapsed(start)
            let editing = DispatchTime.now().uptimeNanoseconds
            for index in 0..<10 {
                _ = try replace(field, "合成 abc 012" + String(repeating: "春", count: index % 2 == 0 ? 30 : 0))
                dialog.contentView?.layoutSubtreeIfNeeded()
            }
            let edit = elapsed(editing)
            try await Task.sleep(for: .milliseconds(60))
            let end = elapsed(editing), delta = heap() - prior
            let editor = try need(field.currentEditor() as? NSTextView, "missing editor")
            let layout = try need(editor.layoutManager, "missing layout")
            layout.ensureLayout(for: try need(editor.textContainer, "missing container"))
            let clip = try need(editor.superview, "missing clip").frame
            let frame = editor.convert(editor.bounds, to: field)
            let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let glyph = layout.location(forGlyphAt: 0)
            let controls = views(try need(dialog.contentView, "content")).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            var sample: [String:Any] = ["openAndTabMs":entry, "settledMs":settled, "editMs":edit, "editSettledMs":end,
                "netHeapBytes":delta, "controls":controls, "font":editor.font?.fontName ?? "",
                "clip":[clip.minX,clip.minY,clip.width,clip.height], "height":line.height,
                "x":frame.minX + editor.textContainerOrigin.x + glyph.x,
                "baseline":frame.minY + editor.textContainerOrigin.y + line.minY + glyph.y]
            if let output = ProcessInfo.processInfo.environment["PROMPT_CAPTURE"] {
                func capture(_ suffix: String) throws {
                    let file = URL(fileURLWithPath: output).appendingPathComponent(name + suffix + ".pdf")
                    try field.dataWithPDF(inside: field.bounds).write(to: file)
                }
                try capture("-editing")
                try key(dialog,48,"\t")
                try capture("-idle")
                try key(dialog,48,"\u{19}",.shift)
                let long = try replace(field, String(repeating: "0123456789", count: 11) + "尾")
                sample["longWidth"] = field.frame.width
                try key(dialog,115,"\u{f729}")
                sample["home"] = [long.selectedRange().location, Int(long.visibleRect.minX)]
                try key(dialog,119,"\u{f72b}")
                sample["end"] = [long.selectedRange().location, Int(long.visibleRect.minX)]
                try key(dialog,48,"\t")
                try key(dialog,48,"\u{19}",.shift)
                sample["return"] = [long.selectedRange().location, Int(long.visibleRect.minX)]
                let paste = try replace(field, "abcd")
                paste.setSelectedRange(NSRange(location: 1, length: 2))
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                board.setString("首行\r\n次行", forType: .string)
                try check(paste.readSelection(from: board, type: .string), "paste failed")
                sample["paste"] = paste.string
                sample["selection"] = [paste.selectedRange().location,paste.selectedRange().length]
            }
            metrics[name] = sample
        }

        var renamed: [String] = []
        var saveStarted = false
        let renameHeap = heap(), renameStart = DispatchTime.now().uptimeNanoseconds
        let rename = try await open("RenameConversation") {
            AIFixedPrompt.rename("原题会话", over: owner) { text in
                saveStarted = true
                try await Task.sleep(for: .milliseconds(140))
                renamed.append(text)
            }
        }
        let renameGeometry = try geometry(rename)
        let (_, renameField, renameCancel, renameAccept) = try children(rename)
        let title = try need(renameField, "no title")
        try editKeys(rename, field: title, cancel: renameCancel, accept: renameAccept, initial: "原题会话")
        try await measure("rename", rename, title, renameStart, renameHeap)
        _ = try replace(title, "  ")
        try check(!renameAccept.isEnabled, "Whitespace did not disable rename")
        try key(rename,36,"\r")
        try check(rename.firstResponder === title.currentEditor() && NSApp.modalWindow === rename && renamed.isEmpty, "Whitespace renamed")
        _ = try replace(title, String(repeating: "x", count: 80))
        try check(title.frame.width == 542, "Expected 542 points for 80 ASCII: \(title.frame.width)")
        _ = try replace(title, String(repeating: "春", count: 80))
        try check(title.frame.width == 1062, "Expected 1062 points for 80 Han: \(title.frame.width)")
        let longTitle = try replace(title, String(repeating: "a", count: 201))
        try check(longTitle.string.utf16.count == 200, "Title field did not enforce 200 UTF-16 units")
        _ = try replace(title, "  春雨对话  ")
        try check(title.frame.width == 280, "Rename did not shrink back to the minimum width")
        try key(rename,36,"\r")
        try await until("durable save still in progress") { saveStarted }
        try check(!renameCancel.isEnabled && !renameAccept.isEnabled && !title.isEnabled, "Saving did not lock native actions")
        try key(rename,53,"\u{1b}")
        try check(NSApp.modalWindow === rename, "Escape closed a saving rename")
        try await closed()
        try check(renamed == ["春雨对话"], "Rename did not save trimmed value exactly once")
        let quote = "标签选取样本：Alpha beta gamma delta epsilon zeta eta theta。"
        var labels: [String] = []
        func showBookmark() { AIFixedPrompt.bookmark(quote, over: owner) { labels.append($0) } }
        let bookHeap = heap(), bookStart = DispatchTime.now().uptimeNanoseconds
        let bookmark = try await open("AddBookmark", action: showBookmark)
        let bookmarkGeometry = try geometry(bookmark)
        let (_, bookField, bookCancel, bookAccept) = try children(bookmark)
        let label = try need(bookField, "no label")
        try editKeys(bookmark, field: label, cancel: bookCancel, accept: bookAccept, initial: "标签选取样本：Alpha beta gamma delta epsilon ze")
        try await measure("bookmark", bookmark, label, bookStart, bookHeap)
        _ = try replace(label, "  ")
        try check(bookAccept.isEnabled, "Empty bookmark disabled the Add button")
        try key(bookmark,36,"\r")
        try check(bookmark.firstResponder === label.currentEditor() && NSApp.modalWindow === bookmark && labels.isEmpty, "Empty bookmark closed")
        let longLabel = try replace(label, String(repeating: "段", count: 121))
        try check(longLabel.string.utf16.count == 120, "Bookmark field did not enforce 120 UTF-16 units")
        try key(bookmark,53,"\u{1b}")
        try await closed()
        try check(labels.isEmpty, "Esc saved a bookmark")
        let saveBookmark = try await open("AddBookmark", action: showBookmark)
        let (_, savedField, _, _) = try children(saveBookmark)
        _ = try replace(try need(savedField, "no save label"), "  春雨标签  ")
        try key(saveBookmark,36,"\r")
        try await closed()
        try check(labels == ["春雨标签"], "Bookmark confirmation did not receive trimmed label")

        var removals = 0
        func showDelete() {
            AIFixedPrompt.deleteConnection(name: "测试待删连接", provider: "Magpie",
                detail: "将移除本机保存的连接配置与凭据。", over: owner) { removals += 1 }
        }
        let delete = try await open("DeleteConnection", action: showDelete)
        let deleteGeometry = try geometry(delete)
        let (_, _, deleteCancel, deleteAccept) = try children(delete)
        try check(delete.firstResponder === deleteCancel, "Deletion default did not start with Cancel")
        try key(delete,48,"\t"); try check(delete.firstResponder === deleteAccept, "Tab did not reach Delete")
        try key(delete,48,"\u{19}",.shift); try check(delete.firstResponder === deleteCancel, "Reverse did not reach Cancel")
        try key(delete,36,"\r")
        try await closed()
        try check(removals == 0, "Default Enter deleted")
        let escape = try await open("DeleteConnection", action: showDelete)
        try key(escape,53,"\u{1b}")
        try await closed()
        try check(removals == 0, "Escape deleted")
        let confirm = try await open("DeleteConnection", action: showDelete)
        try key(confirm,48,"\t")
        try key(confirm,36,"\r")
        try await closed()
        try check(removals == 1, "Explicit confirmation failed")

        try check(foreground || NSWorkspace.shared.frontmostApplication?.processIdentifier == previous?.processIdentifier,
                  "Probe unexpectedly activated")
        return ["metrics": metrics, "foreground": foreground, "rename": renameGeometry, "bookmark": bookmarkGeometry, "delete": deleteGeometry]
    }

    static func until(_ stage: String, _ result: () -> Bool) async throws {
        for _ in 0..<250 {
            if result() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure("Timed out: " + stage)
    }
    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func check(_ condition: @autoclosure () -> Bool, _ diagnostic: String) throws {
        if !condition() { throw Failure(diagnostic) }
    }
    static func need<T>(_ value: T?, _ diagnostic: String) throws -> T {
        guard let value else { throw Failure(diagnostic) }
        return value
    }
}
