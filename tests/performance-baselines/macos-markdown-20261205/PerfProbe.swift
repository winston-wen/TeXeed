import AppKit
import WebKit

private struct ProbeFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main @MainActor private struct PerfProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await test(); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    static func test() async throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let mode = CommandLine.arguments[2]
        let win = NSWindow(contentRect: NSRect(x: 20, y: 80, width: 1150, height: 760), styleMask: [.titled, .resizable],
                           backing: .buffered, defer: false)
        win.ignoresMouseEvents = true
        let workspace = WorkspaceView(frame: NSRect(x: 0, y: 0, width: 1150, height: 760))
        win.contentView = workspace
        win.orderBack(nil)
        let t0 = clock()
        var open = BridgeRequest("open"); open.mainPath = fixture.path
        let project: Project = try await Bridge.required(open)
        let original = project.files.first!.content
        workspace.editor.openDocument(path: fixture.path, text: original)
        var render = BridgeRequest("markdown"); render.text = original
        let rendered: RenderedMarkdown = try await Bridge.required(render)
        #if CANDIDATE
        workspace.displayMarkdown(html: rendered.html, formulas: rendered.formulas, tables: rendered.tables, source: fixture)
        #else
        workspace.displayMarkdown(html: rendered.html, formulas: rendered.formulas, source: fixture)
        #endif
        guard let web = views(in: workspace).compactMap({ $0 as? WKWebView }).first else { throw ProbeFailure("Missing WebKit") }
        let script = """
        if (!document.querySelector('table th')?.getBoundingClientRect().height ||
            !document.querySelector('.katex') || document.readyState !== 'complete') return -1;
        await document.fonts.ready;
        return Array.from(document.querySelectorAll('[data-texeed-table]')).filter(item => {
          const r = item.getBoundingClientRect();
          return r.top < window.innerHeight && r.bottom > 0 && r.left < window.innerWidth && r.right > 0;
        }).length;
        """
        var targets = -1
        try await until("rendered text, formulas and fonts") {
            targets = (try? await evaluate(script, web: web) as? Int) ?? -1
            return targets >= 0
        }
        let openMs = clock() - t0
        let idleEditors = overlayCount(workspace)
        let value = "数量项"
        var activationMs: Double? = nil
        let editor: NSTextView
        if mode == "preview" {
            #if CANDIDATE
            let start = clock()
            _ = try await evaluate("""
            const cell = document.querySelector('[data-texeed-table="0"][data-texeed-row="0"][data-texeed-column="1"]');
            if (!cell) throw Error('Missing header cell');
            cell.scrollIntoView({block:'nearest'});
            cell.dispatchEvent(new MouseEvent('click',{bubbles:true}));
            """, web: web)
            try await until("native table editor") { (win.firstResponder as? NSTextView)?.string == "数量" }
            activationMs = clock() - start
            editor = win.firstResponder as! NSTextView
            #else
            throw ProbeFailure("Preview editing is unavailable for this baseline")
            #endif
        } else {
            guard let source = views(in: workspace.editor).compactMap({ $0 as? NSTextView }).first else { throw ProbeFailure("Missing source editor") }
            editor = source
            win.makeFirstResponder(editor)
            editor.setSelectedRange((original as NSString).range(of: "数量"))
        }
        let focusedEditors = overlayCount(workspace)
        let e0 = clock()
        editor.insertText(value, replacementRange: editor.selectedRange())
        #if CANDIDATE
        if mode == "preview" {
            let escape = "\u{1b}"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                         context: nil, characters: escape, charactersIgnoringModifiers: escape, isARepeat: false, keyCode: 53)!
            editor.keyDown(with: event)
            try await until("pending source patch and overlay close") {
                !workspace.isEditingMarkdownTable && workspace.editor.text.contains("| 项目 | 数量项 |")
            }
        }
        #endif
        let editMs = clock() - e0
        let current = workspace.editor.text
        guard current == original.replacingOccurrences(of: "| 项目 | 数量 |", with: "| 项目 | 数量项 |") else { throw ProbeFailure("Changed unrelated source") }
        let s0 = clock()
        var save = BridgeRequest("save", project: project)
        save.changes = [fixture.path: SourceChange(original: original, content: current)]
        let _: Project = try await Bridge.required(save)
        let bytes = try Data(contentsOf: fixture)
        guard bytes.starts(with: [0xef, 0xbb, 0xbf]), bytes.enumerated().allSatisfy({ i, b in
            b != 10 || (i > 0 && bytes[i - 1] == 13)
        }) else { throw ProbeFailure("BOM or CRLF changed") }
        let saveMs = clock() - s0
        let row: [String: Any] = ["mode": mode, "previewOpenMs": openMs, "activationMs": activationMs as Any? ?? NSNull(),
                                 "keyboardEditMs": editMs, "saveMs": saveMs, "visibleTargets": targets,
                                 "nativeEditorsIdle": idleEditors, "nativeEditorsFocused": focusedEditors]
        print(String(decoding: try JSONSerialization.data(withJSONObject: row, options: .sortedKeys), as: UTF8.self))
        win.orderOut(nil)
    }

    static func evaluate(_ script: String, web: WKWebView) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
    }

    static func until(_ label: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<450 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        throw ProbeFailure("Timed out waiting for \(label)")
    }

    static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func views(in root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views(in:)) }
    static func overlayCount(_ root: NSView) -> Int {
        views(in: root).filter { String(describing: type(of: $0)) == "MarkdownCellTextView"
            && !$0.isHiddenOrHasHiddenAncestor && !$0.frame.isEmpty }.count
    }
}
