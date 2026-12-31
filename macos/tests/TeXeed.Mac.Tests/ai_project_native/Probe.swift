import AppKit
import PDFKit
import Darwin

@main @MainActor struct RealProjectToolsFixture {
    static func main() async throws {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let path = CommandLine.arguments[1]
        if path.hasSuffix("/notes.md") {
            try await notes(path)
            return
        }
        let delegate = AppDelegate()
        delegate.seedWorkspace(path)
        try await wait("project open") {
            delegate.fixtureState.activeFile?.name == "main.tex" && !delegate.fixtureState.opening
        }
        let window = delegate.fixtureWindow
        let workspace = delegate.fixtureWorkspace
        let state = delegate.fixtureState
        let pdf = ProcessInfo.processInfo.environment["TEXEED_FIXTURE_PDF"] != nil
        func compile(_ expected: String) async throws -> String {
            state.settings.engine = "xeLaTeX"
            state.build()
            try await wait("compiled PDF " + expected) { !state.building && state.entry?.pdfPath != nil }
            let file = state.entry!.pdfPath!
            let text = PDFDocument(url: URL(fileURLWithPath: file))?.string ?? ""
            guard text.contains(expected) else { throw BridgeError(message: "PDF mismatch: " + text + state.status) }
            return file
        }
        if CommandLine.arguments.contains("reopened") {
            var request = BridgeRequest("aiNotebook")
            request.root = state.entry!.project.root
            let book: AINotebook = try await Bridge.required(request)
            let conversation = book.conversations.first { !$0.turns.isEmpty }!
            precondition(state.activeText.contains("模型修改"))
            precondition(conversation.turns.last!.references.contains { $0.text == "校对这个位置" && !$0.pdfBlocks.isEmpty })
            _ = try await compile("模型修改")
            print("PASS reopened annotated turn, revised source and rebuilt PDF in another process")
            let stale = AppDelegate()
            stale.seedWorkspace(path)
            try await wait("second window") { stale.fixtureState.entry != nil && !stale.fixtureState.opening }
            for owner in [delegate, stale] {
                owner.openChat(conversation.id)
                try await wait("window conversation loaded") { owner.fixtureChatPane != nil }
            }
            func type(_ text: String, in owner: AppDelegate) throws {
                let input = try findText(named: "AIComposer", in: owner.fixtureChatPane!)
                precondition(owner.fixtureWindow.makeFirstResponder(input))
                input.insertText(text, replacementRange: NSRange(location: 0, length: input.string.utf16.count))
            }
            try type("甲窗口的新草稿", in: delegate)
            var saved = false
            for _ in 0..<30 {
                let result: AINotebook = try await Bridge.required(request)
                if result.conversations.contains(where: { $0.id == conversation.id && $0.draft == "甲窗口的新草稿" }) {
                    saved = true
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            precondition(saved)
            try type("乙窗口的未发草稿", in: stale)
            stale.closeFixtureProject()
            try await wait("conflicting editor closed safely") { stale.fixtureState.entry == nil }
            let after: AINotebook = try await Bridge.required(request)
            let copy = after.conversations.filter { $0.draft == "乙窗口的未发草稿" }
            precondition(copy.count == 1 && copy[0].title.hasPrefix("草稿副本") && copy[0].turns.isEmpty && copy[0].permission == .readOnly)
            precondition(after.conversations.contains { $0.id == conversation.id && $0.draft == "甲窗口的新草稿" && !$0.turns.isEmpty })
            print("PASS two AppKit windows, close project before debounce, recover both drafts and preserve annotated turn")
            return
        }
        let initialPDF = pdf ? try await compile("原有") : nil
        let edit = try findText(named: "EditorTextView", in: workspace.editor)
        precondition(window.makeFirstResponder(edit))
        let spot = (edit.string as NSString).range(of: "原有")
        precondition(spot.location != NSNotFound)
        edit.insertText("用户草稿\r\n", replacementRange: NSRange(location: spot.location, length: 0))
        try await wait("original native dirty buffer") { state.activeText.contains("用户草稿") }
        let sourceBefore = try Data(contentsOf: URL(fileURLWithPath: path))
        precondition(!String(decoding: sourceBefore, as: UTF8.self).contains("用户草稿"))
        let scopedRoot = state.entry!.project.root
        var status = BridgeRequest("aiNotebook")
        status.root = scopedRoot
        let fixtureNotebook: AINotebook = try await Bridge.required(status)
        var permission = BridgeRequest("aiPermission")
        permission.root = scopedRoot
        permission.conversationId = fixtureNotebook.activeConversationId
        permission.permission = .fullAccess
        let _: AINotebook = try await Bridge.required(permission)
        if let initialPDF {
            var quote = BridgeRequest("aiAnnotationAdd")
            quote.root = scopedRoot
            quote.conversationId = fixtureNotebook.activeConversationId
            quote.annotation = try PDFPreview.fixtureQuote(initialPDF)
            quote.text = "校对这个位置"
            let _: AINotebook = try await Bridge.required(quote)
        }
        delegate.openChat(pdf ? fixtureNotebook.activeConversationId : nil)
        try await wait("selected conversation tab is attached") { delegate.fixtureChatPane != nil }
        let chat = delegate.fixtureChatPane!
        let composer = try findText(named: "AIComposer", in: chat)
        try await wait("chat opens") { composer.isEditable }
        precondition(window.makeFirstResponder(composer))
        let prompt = "把 main.tex 中唯一的原有改成模型修改，保存，并新建 chapters/new.tex。"
        composer.insertText(prompt, replacementRange: composer.selectedRange())
        let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(composer.performKeyEquivalent(with: press))
        let created = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("chapters/new.tex")
        let reader = try findText(named: "AIReadingTextView", in: chat)
        try await wait("host edit/create/save and completed model turn") {
            let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            return data.map { String(decoding: $0, as: UTF8.self).contains("用户草稿\r\n模型修改\r\n") } == true &&
                FileManager.default.fileExists(atPath: created.path) && reader.string.contains("项目工具核验完成。")
        }
        precondition(state.activeText.contains("模型修改"))
        precondition(state.aiFile(AIProjectToolMailbox.canonicalPath(created.path))?.file.name == "new.tex")
        precondition(!state.dirty.keys.contains(where: { $0.hasSuffix("main.tex") }))
        let saved = try Data(contentsOf: URL(fileURLWithPath: path))
        precondition(saved.starts(with: [0xef,0xbb,0xbf]))
        print("PASS actual AppDelegate, native Cmd+Enter composer, live SourceEditor tool mutation, registered side file, Core CAS save/BOM/CRLF")
        if pdf { _ = try await compile("模型修改") }
        window.makeFirstResponder(edit)
        edit.undoManager?.undo()
        try await wait("native source editor Undo") { state.activeText.contains("用户草稿") && state.activeText.contains("原有") && !state.activeText.contains("模型修改") }
        let afterUndo = try Data(contentsOf: URL(fileURLWithPath: path))
        precondition(afterUndo == saved)
        edit.undoManager?.redo()
        try await wait("native source editor Redo") { state.activeText.contains("模型修改") && !state.activeText.contains("原有") }
        if pdf { _ = try await compile("模型修改") }
        print("PASS actual editor Undo restores the prior unsaved draft, leaving previous on-disk save intact")
    }

    private static func notes(_ path: String) async throws {
        let action = CommandLine.arguments[2]
        let expected = CommandLine.arguments[3]
        let mode = AIConversationPermission(rawValue: CommandLine.arguments[4])!
        let delegate = AppDelegate()
        delegate.seedWorkspace(path)
        try await wait("actual notes.md opened") {
            delegate.fixtureState.activeFile?.name == "notes.md" && !delegate.fixtureState.opening
        }
        let observed = delegate.fixtureState.activeText
        let starting = mode == .fullAccess ? "Original note." : mode == .askBeforeShell ? "Full edit." : "Ask-mode edit."
        precondition(observed.trimmingCharacters(in: .newlines) == starting, observed)
        var request = BridgeRequest("aiNotebook")
        request.root = delegate.fixtureState.entry!.project.root
        let notebook: AINotebook = try await Bridge.required(request)
        request = BridgeRequest("aiPermission")
        request.root = delegate.fixtureState.entry!.project.root
        request.conversationId = notebook.activeConversationId
        request.permission = mode
        let _: AINotebook = try await Bridge.required(request)
        delegate.openChat()
        let window = delegate.fixtureWindow
        try await wait("selected notes conversation tab is attached") { delegate.fixtureChatPane != nil }
        let view = delegate.fixtureChatPane!
        let composer = try findText(named: "AIComposer", in: view)
        try await wait("notes chat loaded") { composer.isEditable }
        precondition(window.makeFirstResponder(composer))
        composer.insertText(action, replacementRange: composer.selectedRange())
        let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(composer.performKeyEquivalent(with: press))
        let reader = try findText(named: "AIReadingTextView", in: view)
        try await wait("same notes.md workflow finish") {
            reader.string.contains("Windows fixture \(mode.rawValue) completed") &&
                ((try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .newlines) == expected)
        }
        precondition(delegate.fixtureState.activeText.trimmingCharacters(in: .newlines) == expected)
        print("PASS new AppKit window \(mode.rawValue): \(starting) → \(expected)")
    }

    private static func findText(named name: String, in view: NSView) throws -> NSTextView {
        if let editor = view as? NSTextView, String(describing: type(of: editor)) == name { return editor }
        for child in view.subviews {
            if let found = try? findText(named: name, in: child) { return found }
        }
        throw BridgeError(message: "No \(name)")
    }

    private static func wait(_ stage: String, until condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw BridgeError(message: "Timed out: \(stage)")
    }
}
