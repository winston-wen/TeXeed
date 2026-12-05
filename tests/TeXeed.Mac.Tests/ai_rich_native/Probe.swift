import AppKit

@main @MainActor
private struct NativeAIRichProbe {
    private static let rootPrompt = "请说明分式约分，并给我公式和表格。"
    private static let childPrompt = "分式消去条件是什么？"
    private static let childAnswer = "分母 b 不能为零。"
    private static let instruction = "请改写第 1 轮：把公式右边改为 d，表格中「比例」改为「比值」，保留公式标签和原有引用。"
    private static let comment = "为什么？"

    private struct Formula {
        let range: NSRange
        let image: NSImage
        let png: Data
    }

    static func main() async {
        do {
            try await run()
        } catch {
            print("FAIL: \(error.localizedDescription)")
            Darwin.exit(1)
        }
    }

    private static func run() async throws {
        let root = CommandLine.arguments[1]
        let parentID = CommandLine.arguments[2]
        let reopened = CommandLine.arguments.contains("--reopen")
        let requireRichSource = ProcessInfo.processInfo.environment["TEXEED_TEST_RICH_SOURCE"] == "1"
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: -2500, y: 80, width: 940, height: 710),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        let owner = AIWorkspaceController(view: pane, window: window)
        window.orderFrontRegardless()
        pane.layoutSubtreeIfNeeded()
        owner.show(root: root)
        let reader = try textView("AI 回答阅读区", in: pane)
        let composer = try textView("AI 对话输入", in: pane)
        try await until("AI workspace initialized") { try button("发送", in: pane) != nil }

        if reopened {
            try await until("child reopens after new process") { reader.string.contains(childAnswer) }
            let state = try await notebook(root)
            let child = try conversation(state, state.activeConversationId)
            try check(child.parentConversationId == parentID, "The saved child points to the wrong parent")
            try check(child.branchAnchor?.quote.contains("=c") == true, "The saved original quote changed")
            try clickLink(prefix: "texeed-reference:", reader: reader, pane: pane)
            try await until("reopened return link reaches revised parent") {
                reader.string.contains("比值") && formulas(in: reader).count >= 3
            }
            try check(glyphInViewport(formulas(in: reader)[1], reader: reader), "Latest formula was not revealed after new process")
            log("PASS: fresh application restores revised formula, original c quote and return navigation")
            window.orderOut(nil)
            return
        }

        let firstRenderOnly = CommandLine.arguments.contains("--first-render-only")
        let expectPlain = CommandLine.arguments.contains("--expect-plain")
        let clock = ContinuousClock()
        let started = clock.now
        let beforeMemory = liveHeap()
        try await send(rootPrompt, composer: composer, pane: pane, window: window)
        try await until("first answer text reaches native transcript") { reader.string.contains("下面的推导") }
        let rawReady = clock.now
        if expectPlain {
            try await until("historical reader displays raw formula and table") {
                reader.string.contains(#"\frac{a}{b}=c"#) && reader.string.contains("| 比例 |")
            }
        } else {
            try await until("rich reader showing actual formula images and table geometry") {
                reader.string.contains("比例") && formulas(in: reader).count == 3 && tableCells(in: reader).count >= 4
            }
        }
        pane.layoutSubtreeIfNeeded()
        let visibleControls = walk(pane).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
        log("METRIC baseline=\(expectPlain) firstText=\(milliseconds(started.duration(to: rawReady)))ms "
            + "complete=\(milliseconds(started.duration(to: clock.now)))ms"
            + " heapDelta=\(Int64(liveHeap()) - Int64(beforeMemory))B controls=\(visibleControls)")
        if firstRenderOnly {
            window.orderOut(nil)
            return
        }
        let original = formulas(in: reader)
        try check(Set(original.map(\.png)).count == 3, "The reader reused one placeholder for three formulas")
        try check(!reader.string.contains(#"\frac"#) && !reader.string.contains("| ---"), "Rendered TeX or table separators appeared as raw syntax")
        try check(tableCells(in: reader).contains("1,1,2"), "The table formula did not occupy its native rendered body cell")
        try check(reader.string.contains("(1)") && reader.string.contains("见 (1)"), "Numbered formula reference was not resolved to (1)")
        let main = try conversation(await notebook(root), parentID)
        let originalTurn = try require(main.turns.first, "Native send did not persist a source round")
        try check(originalTurn.answer.contains(#"\frac{a}{b}=c"#), "The reading layer consumed the raw authored source")
        try snapshot(pane, file: "original.png", root: root)
        pane.applyTheme(dark: false)
        try await until("the light reader has the same formula/table layout") {
            formulas(in: reader).count == 3 && tableCells(in: reader).count >= 4
        }
        try check(formulas(in: reader).map { $0.image.size } == original.map { $0.image.size },
                  "Changing theme changed formula size")
        try snapshot(pane, file: "original-light.png", root: root)
        pane.applyTheme(dark: true)
        log("PASS: native reader rendered three distinct images and a two-column, two-row table without displaying raw TeX")

        replaceComposerDraft("主输入框草稿", composer: composer, window: window)
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        try choose("批注到当前会话", menu: contextMenu(for: original[1], in: reader, window: window))
        try await enterComment(comment)
        try await until("formula note is persisted") {
            try conversation(await notebook(root), parentID).references.contains { ref in
                ref.text == comment && ref.answerAnchor?.quote.contains(#"\frac{a}{b}=c"#) == true
            }
        }
        try check(composer.string == "主输入框草稿", "Native annotation overwrote composer draft")
        log("PASS: contextual selection on the rendered fraction went to real annotation editor, saved whole original formula and kept composer draft")
        try await send("", composer: composer, pane: pane, window: window)
        try await until("comment and formula snapshot were sent in the parent conversation") {
            let state = try conversation(await notebook(root), parentID)
            return state.turns.count == 2 && state.turns.last?.incomplete == false
                && state.turns.last?.references.contains {
                    $0.text == comment && $0.answerAnchor?.quote.contains(#"\frac{a}{b}=c"#) == true
                } == true
        }
        log("PASS: real native send carried the saved formula comment in the same parent conversation")

        let display = try require(formulas(in: reader).dropFirst().first, "Formula disappeared after annotating")
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        try choose("从所选内容追问", menu: contextMenu(for: display, in: reader, window: window))
        try await until("selected formula's branch appears") {
            let state = try await notebook(root)
            let child = try conversation(state, state.activeConversationId)
            return child.parentConversationId == parentID && child.branchAnchor?.quote.contains(#"\frac{a}{b}=c"#) == true
                && reader.string.contains("追问出处")
        }
        let created = try await notebook(root)
        let childID = created.activeConversationId
        let child = try conversation(created, childID)
        try check(child.references.contains(where: { $0.protected && $0.selectionLocked }),
                  "The first native branch prompt can lose the selected formula")
        if requireRichSource {
            try await until("pre-send origin is a native rendered formula") {
                !formulas(in: reader).isEmpty
            }
        }
        try await send(childPrompt, composer: composer, pane: pane, window: window)
        try await until("actual child answer appears in the UI") {
            reader.string.contains(childAnswer)
        }
        try clickLink(prefix: "texeed-reference:", reader: reader, pane: pane)
        try await until("child's native source link reveals original parent") {
            let state = try await notebook(root)
            return state.activeConversationId == parentID && reader.string.contains("比例")
                && formulas(in: reader).count >= 3
        }
        let returned = formulas(in: reader)
        try check(glyphInViewport(returned[1], reader: reader), "Initial return did not reveal the displayed formula")
        try clickLink(prefix: "texeed-branch:", reader: reader, pane: pane)
        try await until("parent links to child") { reader.string.contains(childAnswer) }
        try clickLink(prefix: "texeed-reference:", reader: reader, pane: pane)
        try await until("child links back to original parent") {
            let state = try await notebook(root)
            return state.activeConversationId == parentID && reader.string.contains("下面的推导")
        }
        log("PASS: formula branch starts with protected source and native links traverse both directions")

        let paragraph = (reader.string as NSString).range(of: "下面的推导")
        try check(paragraph.location != NSNotFound, "Cannot locate the formula-containing paragraph")
        reader.setSelectedRange(NSRange(location: paragraph.location, length: 0))
        try choose("整理这一段", menu: reader.menu(for: mouse(.rightMouseDown, point(of: paragraph, in: reader), window)))
        try await until("real revision paragraph editor opened") {
            try? textView("正在整理的回答段落", in: pane).string.contains("x^2")
        }
        let editor = try textView("正在整理的回答段落", in: pane)
        let edit = (editor.string as NSString).range(of: "x^2")
        try check(edit.location != NSNotFound, "The requested inline formula was not editable as source")
        editor.insertText("x^3", replacementRange: edit)
        let save = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                    context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!
        try check(editor.performKeyEquivalent(with: save), "Command-S did not reach the native revision control")
        try await until("user revision persisted and rendered") {
            let data = try await revision(root, conversation: parentID, turn: originalTurn.id)
            return data.history?.last?.source?.contains("$x^3$") == true && data.history?.last?.author == "user"
                && formulas(in: reader).count >= 3 && formulas(in: reader)[0].png != original[0].png
        }
        log("PASS: native paragraph source edit changed x² to x³ and rerendered after Command-S")

        try await send(instruction, composer: composer, pane: pane, window: window)
        try await until("model's table and formula revision saved") {
            let data = try await revision(root, conversation: parentID, turn: originalTurn.id)
            return data.history?.last?.source?.contains(#"\frac{a}{b}=d"#) == true
                && data.history?.last?.source?.contains("| 比值 | $a/b$ |") == true
                && data.history?.last?.source?.contains(#"\eqref{eq:ratio}"#) == true
                && data.history?.last?.author == "ai" && reader.string.contains("比值")
                && formulas(in: reader).count >= 3 && formulas(in: reader)[1].png != original[1].png
        }
        let revised = try await revision(root, conversation: parentID, turn: originalTurn.id)
        try check(revised.history?.map(\.author).suffix(3).elementsEqual(["ai", "user", "ai"]) == true,
                  "Original, user and AI revisions were not stored separately")
        try check(tableCells(in: reader).contains("1,1,2"), "AI comment removed a table cell's rendered formula")
        try snapshot(pane, file: "revised.png", root: root)
        try clickLink(prefix: "texeed-branch:", reader: reader, pane: pane)
        try await until("latest answer still links to branch with original c quote") {
            let state = try await notebook(root)
            let restoredBranch = try conversation(state, childID)
            return state.activeConversationId == childID && reader.string.contains(childAnswer)
                && restoredBranch.branchAnchor?.quote.contains("=c") == true
        }
        try clickLink(prefix: "texeed-reference:", reader: reader, pane: pane)
        try await until("old c quote reaches latest d formula and edited table") {
            let state = try await notebook(root)
            return state.activeConversationId == parentID && reader.string.contains("比值") && formulas(in: reader).count >= 3
        }
        try check(glyphInViewport(formulas(in: reader)[1], reader: reader), "Old c quote did not reveal latest d glyph")
        try check(formulas(in: reader)[1].png != original[1].png, "Return landed on stale c glyph")
        try clickLink(prefix: "texeed-branch:", reader: reader, pane: pane)
        try await until("child is ready for a fresh process") { try await notebook(root).activeConversationId == childID }
        log("PASS: AI modified the selected display equation and table on the latest round, preserved original quote and source links")
        window.orderOut(nil)
    }

    private static func textView(_ label: String, in pane: NSView) throws -> NSTextView {
        try require(walk(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == label }, "Missing NSTextView '\(label)'")
    }

    private static func button(_ label: String, in pane: NSView) throws -> NSButton? {
        walk(pane).compactMap { $0 as? NSButton }.first {
            ($0.title == label || $0.accessibilityLabel() == label || $0.toolTip == label) && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func enterComment(_ text: String) async throws {
        try await until("annotation popup native editor is visible") {
            NSApp.windows.contains { window in
                guard let content = window.contentView else { return false }
                return (try? textView("批注文本", in: content)) != nil
            }
        }
        let popup = try require(NSApp.windows.first { window in
            guard let content = window.contentView else { return false }
            return (try? textView("批注文本", in: content)) != nil
        }, "Missing native annotation popup")
        let input = try textView("批注文本", in: popup.contentView!)
        try await until("native annotation editor automatically focused") { popup.firstResponder === input }
        input.insertText(text, replacementRange: input.selectedRange())
        try check(input.string == text, "Annotation textbox did not receive the entered text")
        try click(require(button("✓ 完成", in: popup.contentView!), "Missing annotation commit button"))
    }

    private static func replaceComposerDraft(_ text: String, composer: NSTextView, window: NSWindow) {
        window.makeFirstResponder(composer)
        let previous = NSRange(location: 0, length: (composer.string as NSString).length)
        composer.insertText(text, replacementRange: previous)
    }

    private static func send(_ text: String, composer: NSTextView, pane: NSView, window: NSWindow) async throws {
        try await until("notebook accepted composing in the native editor") { composer.isEditable }
        replaceComposerDraft(text, composer: composer, window: window)
        try await until("native Send button became enabled") { try button("发送", in: pane)?.isEnabled == true }
        try click(require(button("发送", in: pane), "Send button unavailable"))
    }

    private static func click(_ button: NSButton) throws {
        let action = try require(button.action, "Action unavailable")
        try check(button.isEnabled, "Action was disabled: \(button.title)")
        NSApp.sendAction(action, to: button.target, from: button)
    }

    private static func clickLink(prefix: String, reader: NSTextView, pane: AIWorkspaceView) throws {
        guard let storage = reader.textStorage else { throw ProbeError("Missing reader storage") }
        var link: (String, NSRange)?
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if let value = value as? String, value.hasPrefix(prefix) {
                link = (value, range)
                stop.pointee = true
            }
        }
        guard let link else { throw ProbeError("Missing reader link \(prefix)") }
        reader.scrollRangeToVisible(link.1)
        let success = pane.textView(reader, clickedOnLink: link.0, at: link.1.location)
        try check(success, "TextKit could not invoke navigation role for \(prefix) at \(link.1.location)")
        log("TRACE: native TextKit clickedOnLink invoked for \(prefix) at \(link.1.location)")
    }

    private static func contextMenu(for formula: Formula, in reader: NSTextView, window: NSWindow) -> NSMenu? {
        reader.scrollRangeToVisible(formula.range)
        return reader.menu(for: mouse(.rightMouseDown, point(of: formula.range, in: reader), window))
    }

    private static func choose(_ title: String, menu: NSMenu?) throws {
        guard let item = menu?.items.first(where: { $0.title == title }), let selector = item.action else {
            throw ProbeError("Context menu did not offer '\(title)' (offered \(menu?.items.map(\.title) ?? []))")
        }
        NSApp.sendAction(selector, to: item.target, from: item)
    }

    private static func point(of range: NSRange, in view: NSTextView) -> CGPoint {
        guard let manager = view.layoutManager, let textContainer = view.textContainer else { return .zero }
        manager.ensureLayout(for: textContainer)
        let glyph = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let bounds = manager.boundingRect(forGlyphRange: glyph, in: textContainer)
        return view.convert(CGPoint(x: view.textContainerOrigin.x + bounds.midX,
                                    y: view.textContainerOrigin.y + bounds.midY), to: nil)
    }

    private static func glyphInViewport(_ formula: Formula, reader: NSTextView) -> Bool {
        let local = reader.convert(point(of: formula.range, in: reader), from: nil)
        return reader.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(local)
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private static func formulas(in reader: NSTextView) -> [Formula] {
        guard let source = reader.textStorage else { return [] }
        var result: [Formula] = []
        source.enumerateAttribute(.attachment, in: NSRange(location: 0, length: source.length)) { value, range, _ in
            guard let value = value as? NSTextAttachment,
                  value.bounds.height != 19 || value.bounds.minY != -4,
                  let image = value.image ?? (value.attachmentCell as? NSTextAttachmentCell)?.image,
                  image.isValid, image.size.width >= 4, image.size.height >= 4,
                  let rendered = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let png = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:])
            else { return }
            result.append(.init(range: range, image: image, png: png))
        }
        return result
    }

    private static func tableCells(in reader: NSTextView) -> Set<String> {
        guard let source = reader.textStorage else { return [] }
        var result: Set<String> = []
        source.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: source.length)) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            for case let cell as NSTextTableBlock in style.textBlocks {
                result.insert("\(cell.startingRow),\(cell.startingColumn),\(cell.table.numberOfColumns)")
            }
        }
        return result
    }

    private static func conversation(_ state: AINotebook, _ id: String) throws -> AIConversation {
        try require(state.conversations.first(where: { $0.id == id }), "Conversation \(id) is missing")
    }

    private static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        return try await Bridge.required(request)
    }

    private static func revision(_ root: String, conversation: String, turn: String) async throws -> AIRevision {
        var request = BridgeRequest("aiRevision")
        request.root = root
        request.conversationId = conversation
        request.turnId = turn
        return try await Bridge.required(request)
    }

    private static func snapshot(_ pane: NSView, file: String, root: String) throws {
        guard let bitmap = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) else { return }
        pane.cacheDisplay(in: pane.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent(file))
        }
    }

    private static func walk(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(walk) }

    private static func until(_ label: String, _ predicate: @escaping @MainActor () async throws -> Bool?) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(18))
        while try await predicate() != true {
            if clock.now >= deadline { throw ProbeError(label) }
            try await Task.sleep(for: .milliseconds(75))
        }
    }

    private static func check(_ test: @autoclosure () -> Bool, _ message: String) throws {
        if !test() { throw ProbeError(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw ProbeError(message) }
        return value
    }

    private static func liveHeap() -> UInt64 {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return UInt64(stats.size_in_use)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }

    private static func log(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private struct ProbeError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
