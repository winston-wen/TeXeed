import AppKit
import WebKit

@main @MainActor struct MarkdownPerformanceProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await measure(app); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    static func measure(_ app: NSApplication) async throws {
        UserDefaults.standard.set(false, forKey: "live")
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let untouched = try Data(contentsOf: file)
        let owner = AppDelegate()
        owner.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let openHeap = liveHeap()
        let openStart = clock()
        owner.application(app, open: [file])
        let name = file.lastPathComponent
        try await until("standalone window") { app.windows.contains { $0.representedURL?.lastPathComponent == name } }
        guard let window = app.windows.first(where: { $0.representedURL?.lastPathComponent == name }),
              let workspace = views(window.contentView).compactMap({ $0 as? WorkspaceView }).first,
              let source = views(workspace.editor).compactMap({ $0 as? NSTextView }).first else { throw Failure(errorDescription: "Missing workspace editor") }
        window.setContentSize(NSSize(width: 1150, height: 760))
        let activation: () async throws -> Void
        let renderedTargets: Int
        let contentReadyMs: Double
        let contentLiveBytes: Int
        #if PREVIOUS_MARKDOWN
        guard let web = views(workspace.markdownPresentation).compactMap({ $0 as? WKWebView }).first else {
            throw Failure(errorDescription: "Missing legacy render surface")
        }
        try await until("legacy content before checking asset readiness") {
            (try? await web.callAsyncJavaScript("return Boolean(document.querySelector('table th')?.getBoundingClientRect().height);",
                                                 arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool) == true
        }
        contentReadyMs = clock() - openStart
        contentLiveBytes = liveHeap() - openHeap
        let readiness = """
        if (!document.querySelector('table th')?.getBoundingClientRect().height ||
            !document.querySelector('.katex') || !document.querySelector('img')?.complete || document.readyState !== 'complete') return -1;
        await document.fonts.ready;
        return Array.from(document.querySelectorAll('[data-texeed-table]')).filter(item => {
          const r = item.getBoundingClientRect();
          return r.top < window.innerHeight && r.bottom > 0 && r.left < window.innerWidth && r.right > 0;
        }).length;
        """
        var targets = -1
        try await until("legacy render assets") {
            targets = (try? await web.callAsyncJavaScript(readiness, arguments: [:], in: nil, contentWorld: .defaultClient) as? Int) ?? -1
            return targets >= 0
        }
        renderedTargets = targets
        activation = {
            _ = try await web.callAsyncJavaScript("""
            const cell = document.querySelector('[data-texeed-table="0"][data-texeed-row="0"][data-texeed-column="1"]');
            if (!cell) throw Error('Missing header');
            cell.scrollIntoView({block:'nearest'});
            cell.dispatchEvent(new MouseEvent('click',{bubbles:true}));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        }
        #else
        let original = source.string as NSString
        let formula = original.range(of: "$$")
        let image = original.range(of: "![进度图]")
        guard let manager = source.layoutManager, let container = source.textContainer,
              formula.location != NSNotFound, image.location != NSNotFound else { throw Failure(errorDescription: "Missing fixture assets") }
        func tableSurfaces() -> [AIReadingTable] {
            views(source).compactMap { $0 as? AIReadingTable }.filter { !$0.visibleRect.isEmpty }
        }
        try await until("native content before checking asset readiness") {
            tableSurfaces().contains { $0.textView.string.contains("数量") }
        }
        contentReadyMs = clock() - openStart
        contentLiveBytes = liveHeap() - openHeap
        try await until("native render assets") {
            manager.ensureLayout(forCharacterRange: formula)
            let glyph = manager.glyphIndexForCharacter(at: formula.location)
            let box = manager.delegate?.layoutManager?(manager, boundingBoxForControlGlyphAt: glyph, for: container,
                                                        proposedLineFragment: .zero, glyphPosition: .zero, characterIndex: formula.location) ?? .zero
            let imageGlyph = manager.glyphIndexForCharacter(at: image.location)
            return box.width > 50 && box.width < 120 && box.height > 20 && manager.propertyForGlyph(at: imageGlyph).contains(.controlCharacter)
                && tableSurfaces().contains { $0.textView.string.contains("数量") }
        }
        renderedTargets = tableSurfaces().reduce(0) { count, surface in
            count + (surface.textView.string as NSString).components(separatedBy: "\n").filter { !$0.isEmpty }.count
        }
        activation = {
            guard let table = tableSurfaces().first(where: { $0.textView.string.contains("数量") }) else {
                throw Failure(errorDescription: "Missing visible native table")
            }
            let view = table.textView
            let range = (view.string as NSString).range(of: "数量")
            guard let layout = view.layoutManager, let text = view.textContainer else { throw Failure(errorDescription: "Missing native table layout") }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: glyphs, in: text)
            let origin = view.textContainerOrigin
            let point = view.convert(NSPoint(x: origin.x + box.maxX - 0.1, y: origin.y + box.midY), to: nil)
            view.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                  clickCount: 1, pressure: 1)!)
        }
        #endif
        let openMs = clock() - openStart
        let openingBytes = liveHeap() - openHeap
        let idle = visibleControls(workspace)
        let activeStart = clock()
        try await activation()
        try await until("cell input") { (window.firstResponder as? NSTextView)?.string == "数量" }
        let activationMs = clock() - activeStart
        let focused = visibleControls(workspace)
        guard let editor = window.firstResponder as? NSTextView else { throw Failure(errorDescription: "Missing focused cell") }
        let editHeap = liveHeap()
        let editStart = clock()
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.insertText("项", replacementRange: editor.selectedRange())
        let escape = "\u{1b}"
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, characters: escape, charactersIgnoringModifiers: escape, isARepeat: false, keyCode: 53)!)
        try await until("Escape and same-buffer patch") { !workspace.isEditingMarkdownTable && source.string.contains("| 项目 | 数量项 |") }
        let keyboardMs = clock() - editStart
        try await Task.sleep(for: .milliseconds(185))
        let settledMs = clock() - editStart - 185
        let editingBytes = liveHeap() - editHeap
        let menu = app.mainMenu?.item(withTitle: "文件")?.submenu
        menu?.update()
        guard let item = menu?.item(withTitle: "保存"), let action = item.action,
              let draft = String(data: untouched.dropFirst(3), encoding: .utf8) else { throw Failure(errorDescription: "Missing Save action or UTF-8 fixture") }
        let expected = Data([0xef, 0xbb, 0xbf]) + Data(draft.replacingOccurrences(of: "| 项目 | 数量 |", with: "| 项目 | 数量项 |").utf8)
        let saveStart = clock()
        _ = app.sendAction(action, to: item.target, from: item)
        try await until("disk equals exactly the edited original bytes") { (try? Data(contentsOf: file)) == expected }
        let saveMs = clock() - saveStart
        let result: [String: Any] = ["openMs": openMs, "contentReadyMs": contentReadyMs, "contentLiveBytes": contentLiveBytes,
                                     "activationMs": activationMs, "keyboardMs": keyboardMs, "keyboardSettledMs": settledMs,
                                     "saveMs": saveMs, "openLiveBytes": openingBytes, "editLiveBytes": editingBytes,
                                     "idleControls": idle, "focusedControls": focused, "visibleTableTargets": renderedTargets]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

    private static func until(_ item: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<350 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        throw Failure(errorDescription: "Timed out waiting for \(item)")
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    private static func liveHeap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(views)
    }

    private static func visibleControls(_ root: NSView) -> Int {
        views(root).filter { ($0 is NSControl || $0 is NSTextView || $0 is WKWebView) && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
    }
}
