import AppKit

@MainActor private final class RevisionProbeWindow: NSWindow {
    // Cached offscreen drawing still exercises the focused editor's caret path.
    override var isKeyWindow: Bool { true }
}

@main @MainActor struct RevisionViewportProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        if CommandLine.arguments.contains("--structure") {
            try await runStructure(project: project)
            return
        }
        if CommandLine.arguments.contains("--navigation") {
            try await runNavigation(project: project)
            return
        }
        let baseline = CommandLine.arguments.contains("--baseline")
        let escape = CommandLine.arguments.contains("--escape")
        let measure = CommandLine.arguments.contains("--measure")
        let window = RevisionProbeWindow(contentRect: NSRect(x: 90, y: 75, width: 740, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        let controller = AIWorkspaceController(view: pane, window: window)
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        controller.show(root: project, selecting: "main")
        let reader = try require("native transcript", walk(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 回答阅读区"
        })
        try await until("40 turns with paragraph 44") {
            reader.string.contains("第 39 轮") && reader.string.contains("第 44 段")
        }
        pane.layoutSubtreeIfNeeded()

        let target = "第 44 段"
        let place = (reader.string as NSString).range(of: target)
        let clip = try require("outer viewport", reader.enclosingScrollView?.contentView)
        let targetTop = clip.convert(clip.bounds, to: nil).maxY - 150
        for _ in 0..<3 {
            scroll(try textTop(target, in: reader), to: targetTop, clip: clip)
            try await Task.sleep(for: .milliseconds(45))
            if abs(try textTop(target, in: reader) - targetTop) < 1 { break }
        }
        let before = try textTop(target, in: reader)
        try check(abs(before - targetTop) <= 2, "fixture did not put paragraph 44 at y150: \(before) expected \(targetTop)")
        let hit = NSRange(location: place.location + 2, length: 1)
        let point = try textRect(hit, in: reader)
        let click = try require("secondary mouse hit", NSEvent.mouseEvent(with: .rightMouseDown,
            location: NSPoint(x: point.midX, y: point.midY), modifierFlags: [], timestamp: clock() / 1000,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let context = try require("reader right-click menu", reader.menu(for: click))
        let item = try require("整理这一段", context.item(withTitle: "整理这一段"))
        let start = clock(), memory = heap()
        try check(NSApp.sendAction(try require("open editor action", item.action), to: item.target, from: item), "menu dispatch failed")
        func active() -> NSTextView? {
            walk(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        do {
            try await until("right click placed editing focus at paragraph 44") {
                active()?.string.hasPrefix(target) == true && window.firstResponder === active()
            }
        } catch {
            let statuses = walk(pane).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }.suffix(14)
            throw Failure(errorDescription: "\(error.localizedDescription). Source: \(active()?.string ?? "none"). Focus: \(String(describing: window.firstResponder)). Status: \(statuses). Sheet: \(window.attachedSheet as Any)")
        }
        let editor = try require("only revision source", active())
        let editingBox = try require("source editing row", editor.enclosingScrollView)
        let entry = editingBox.convert(editingBox.bounds, to: nil).maxY
        let opened = clock() - start
        let openBytes = Double(heap() - memory)
        let openViews = walk(pane).filter { !$0.isHiddenOrHasHiddenAncestor }
        let readerBounds = clip.convert(clip.bounds, to: nil)
        var measures: [String: Double] = [
            "openingMs": opened, "openingNetBytes": openBytes,
            "currentRowJump": abs(entry - before),
            "visibleSources": Double(openViews.filter {
                $0 is NSTextView && $0.accessibilityLabel() == "正在整理的回答段落"
            }.count),
            "visibleReaderControls": Double(openViews.filter {
                ($0 is NSControl || $0 is NSTextView) && $0.convert($0.bounds, to: nil).intersects(readerBounds)
            }.count)
        ]
        if !baseline { try check(abs(entry - before) <= 4, "opening shifted the selected reading line: \(before) → \(entry)") }
        let prior = "第 43 段"
        let oldPreviousTop = try textTop(prior, in: reader)
        if !baseline {
            try check(!reader.isHiddenOrHasHiddenAncestor && reader.string.contains("第 39 轮"),
                      "opening the paragraph hid the rest of the conversation")
            try check(walk(pane).filter { $0 is NSTextView && $0.accessibilityLabel() == "正在整理的回答段落" }.count == 1,
                      "editing created additional source editors")
        }

        let paragraph = editor.string
        let splitOffset = 4
        let continuation = (paragraph as NSString).substring(from: splitOffset)
        editor.setSelectedRange(NSRange(location: splitOffset, length: 0))
        if !baseline, !measure {
            let lit = try caretPixels(in: editor, window: window, output: output, name: "caret-on")
            try await Task.sleep(for: .milliseconds(315))
            let dark = try caretPixels(in: editor, window: window, output: output, name: "caret-off")
            try await Task.sleep(for: .milliseconds(235))
            let renewed = try caretPixels(in: editor, window: window, output: output, name: "caret-on-next")
            try check(lit > 0 && dark == 0 && renewed > 0,
                      "caret did not paint in 250 ms phases: \(lit), \(dark), \(renewed)")
            measures["caretLitPixels"] = Double(lit)
            measures["caretDarkPixels"] = Double(dark)
        }
        let splitStart = clock(), splitHeap = heap()
        try check(editor.string == paragraph && editor.selectedRange() == NSRange(location: splitOffset, length: 0),
                  "the selected source changed before splitting: \(editor.string) at \(editor.selectedRange())")
        editor.keyDown(with: try key(window, code: 36, characters: "\r"))
        try await until("Enter split and transferred to the continuation") {
            guard let editor = active() else { return false }
            return editor.string == continuation && editor.isEditable && window.firstResponder === editor
        }
        let splitCaret = try require("continuation caret", active())
        let sameReader = walk(pane).contains { $0 === reader && !$0.isHiddenOrHasHiddenAncestor }
        measures["splitMs"] = clock() - splitStart
        measures["splitNetBytes"] = Double(heap() - splitHeap)
        if !baseline {
            try check(sameReader, "splitting replaced the shared reader")
            let splitTop = try textTop(prior, in: reader)
            try check(abs(splitTop - oldPreviousTop) <= 4, "splitting moved the adjacent paragraph: \(oldPreviousTop) → \(splitTop)")
            try check(splitCaret.selectedRange().location == 0, "split caret did not land at the continuation start")
        }
        if baseline { splitCaret.setSelectedRange(NSRange(location: 0, length: 0)) }
        splitCaret.keyDown(with: try key(window, code: 51, characters: "\u{7f}"))
        try await until("Backspace joined and focused the original paragraph") {
            guard let editor = active() else { return false }
            return editor.string == paragraph && editor.isEditable && window.firstResponder === editor
        }
        let joined = try require("joined source", active())
        if !baseline { try check(joined.selectedRange().location == 4, "join caret did not land at the seam") }
        joined.insertText("已校对。", replacementRange: NSRange(location: joined.string.utf16.count, length: 0))
        let saveBefore: CGFloat
        let shortcutTarget: NSTextView
        if escape {
            joined.keyDown(with: try key(window, code: 53, characters: "\u{1b}"))
            try await until("Escape re-typeset the unsaved draft in the shared reader") {
                active() == nil && reader.string.contains("已校对。") && window.firstResponder === reader
            }
            saveBefore = try textTop(target, in: reader)
            shortcutTarget = reader
        } else {
            saveBefore = try require("joined row", joined.enclosingScrollView).convert(editingBox.bounds, to: nil).maxY
            shortcutTarget = joined
        }
        let saveStart = clock(), saveHeap = heap()
        try check(shortcutTarget.performKeyEquivalent(with: try key(window, code: 1, characters: "s",
             modifiers: baseline ? .command : .control)), "save shortcut not consumed")
        try await until("the exact revised paragraph returned to native reading") {
            let saved = walk(pane).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "已保存用户修订。" }
            return (baseline || saved) && active() == nil && !reader.isHiddenOrHasHiddenAncestor && reader.string.contains("已校对。")
        }
        let after = try textTop(target, in: reader)
        try await Task.sleep(for: .milliseconds(250))
        let stable = try textTop(target, in: reader)
        measures["saveMs"] = clock() - saveStart
        measures["saveNetBytes"] = Double(heap() - saveHeap)
        measures["settledSaveJump"] = abs(stable - saveBefore)
        try JSONSerialization.data(withJSONObject: measures, options: .sortedKeys).write(to: output.appendingPathComponent("metrics.json"))
        if !baseline { try check(abs(after - saveBefore) <= 4 && abs(stable - saveBefore) <= 4,
                                 "saving moved the edited paragraph: \(saveBefore) → \(after) → \(stable)") }
        let reopened = AIWorkspaceView(frame: .zero)
        let nextWindow = NSWindow(contentRect: window.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let nextController = AIWorkspaceController(view: reopened, window: nextWindow)
        nextWindow.contentView = reopened
        nextWindow.orderFront(nil)
        nextController.show(root: project, selecting: "main")
        try await until("a fresh native reader reopened the saved revision") {
            walk(reopened).compactMap { $0 as? NSTextView }.contains {
                $0.accessibilityLabel() == "AI 回答阅读区" && $0.string.contains("已校对。")
            }
        }
        print("PASS AppKit paragraph 44 \(before) → \(entry) and saved \(saveBefore) → \(after) → \(stable), single caret, actual split/join")
    }

    static func runStructure(project: String) async throws {
        let window = RevisionProbeWindow(contentRect: NSRect(x: 100, y: 85, width: 740, height: 720),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        let controller = AIWorkspaceController(view: pane, window: window)
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        controller.show(root: project, selecting: "main")
        let reader = try require("native transcript", walk(pane).compactMap { $0 as? AIReadingTextView }.first {
            $0.accessibilityLabel() == "AI 回答阅读区"
        })
        try await until("same Windows protected-link fixture") { reader.string.contains("命题甲") && reader.string.contains("承接段。") }
        pane.layoutSubtreeIfNeeded()
        let reading = try require("lettering in the answer", reader.textStorage)
        try checkBubbleTypeface(in: reading, bubble: "💬")
        let literal = AIReadingTypography.chatText("字💬🗨️", attributes: [.font: AIReadingTypography.body])
        try checkBubbleTypeface(in: literal, bubble: "💬")
        try checkBubbleTypeface(in: literal, bubble: "🗨️")

        func editor() -> NSTextView? {
            walk(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        func click(_ word: String, secondary: Bool) throws {
            let range = (reader.string as NSString).range(of: word)
            try check(range.location != NSNotFound, "missing rendered row \(word)")
            let text = try textRect(NSRange(location: range.location + 1, length: 1), in: reader)
            let event = try require("native reader click", NSEvent.mouseEvent(with: secondary ? .rightMouseDown : .leftMouseDown,
                location: NSPoint(x: text.midX, y: text.midY), modifierFlags: [], timestamp: clock() / 1000,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if secondary {
                let menu = try require("native answer menu", reader.menu(for: event))
                let edit = try require("整理这一段", menu.item(withTitle: "整理这一段"))
                _ = NSApp.sendAction(try require("edit action", edit.action), to: edit.target, from: edit)
            } else { reader.mouseDown(with: event) }
        }
        func source(_ prefix: String, after action: String = "") async throws -> NSTextView {
            do {
                try await until("focused source at \(prefix) \(action)") {
                    editor()?.string.hasPrefix(prefix) == true && window.firstResponder === editor()
                }
            } catch {
                let controls = walk(pane).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }.suffix(10)
                throw Failure(errorDescription: "\(error.localizedDescription). Source: \(editor()?.string ?? "none"). Controls: \(controls)")
            }
            return try require("focused source", editor())
        }
        func press(_ view: NSTextView, _ code: UInt16, _ character: String) throws {
            view.keyDown(with: try key(window, code: code, characters: character))
        }
        func undo(_ view: NSTextView) throws {
            try check(view.performKeyEquivalent(with: try key(window, code: 6, characters: "z", modifiers: .control)),
                      "Ctrl+Z did not reach the revision")
        }

        try click("命题甲", secondary: true)
        let starting = try await source("命题甲")
        let marker = "💬"
        try check(starting.string == "命题甲\(marker)与乙\(marker)。", "source did not contain the two protected atoms")
        try checkBubbleTypeface(in: try require("editable source lettering", starting.textStorage), bubble: marker)
        let typedAt = (starting.string as NSString).range(of: "与").location
        starting.setSelectedRange(NSRange(location: typedAt, length: 0))
        starting.insertText("中", replacementRange: starting.selectedRange())
        let staged = starting.string
        let splitAt = starting.selectedRange().location
        try press(starting, 36, "\r")
        let continuation = try await source("与乙")
        try check(continuation.string == "与乙\(marker)。" && continuation.selectedRange().location == 0,
                  "split lost the second atom or moved the start caret")

        try undo(continuation)
        let restored = try await source("命题甲")
        try check(restored.string == staged && restored.selectedRange().location == splitAt,
                  "undo split changed \(staged) at \(splitAt) to \(restored.string) at \(restored.selectedRange().location)")
        try press(restored, 36, "\r")
        try press(try await source("与乙"), 51, "\u{7f}")
        let joined = try await source("命题甲")
        try check(joined.string == staged && joined.selectedRange().location == splitAt,
                  "Backspace did not join at the protected seam")
        try undo(joined)
        let resplit = try await source("与乙")
        try check(resplit.selectedRange().location == 0, "undo join did not restore the new paragraph start")
        try press(resplit, 51, "\u{7f}")
        let restoredBody = try await source("命题甲")
        restoredBody.setSelectedRange(NSRange(location: 0, length: restoredBody.string.utf16.count))
        try press(restoredBody, 51, "\u{7f}")

        let previous = try await source("承接段。", after: "after clearing a row")
        try check(previous.string == "承接段。\(marker)\(marker)" && previous.selectedRange().location == 4,
                  "clearing a paragraph lost one of the protected links or moved the previous caret")
        try undo(previous)
        let recovered = try await source("命题甲")
        try check(recovered.string == staged && recovered.selectedRange().location == 0,
                  "undo clearing a paragraph failed to restore the original owner and caret")
        try press(recovered, 53, "\u{1b}")
        try await until("Escape restored the reading view") { editor() == nil && window.firstResponder === reader }
        try click("承接段。", secondary: false)
        let forward = try await source("承接段。", after: "after clicking the previous row")
        forward.setSelectedRange(NSRange(location: forward.string.utf16.count, length: 0))
        try press(forward, 117, "\u{f728}")
        let mergedForward = try await source("承接段。命题甲")
        try check(mergedForward.string == "承接段。" + staged && mergedForward.selectedRange().location == 4,
                  "Delete did not join with the same seam before the retained references")
        try undo(mergedForward)
        try await until("forward Delete undo restored the previous paragraph") {
            editor()?.string == "承接段。" && window.firstResponder === editor()
        }
        let restoredPrevious = try require("previous paragraph after undo Delete", editor())
        try check(restoredPrevious.selectedRange().location == 4, "undo Delete moved the original caret")
        try press(restoredPrevious, 36, "\r")
        try await until("Enter at paragraph end kept an editable empty paragraph") {
            editor()?.string == "" && window.firstResponder === editor()
        }
        try press(try require("empty paragraph", editor()), 51, "\u{7f}")
        let beforeBlank = try await source("承接段。")
        try check(beforeBlank.selectedRange().location == 4, "Backspace in an empty paragraph moved the prior caret")
        try undo(beforeBlank)
        try await until("undo empty deletion restored the blank source") { editor()?.string == "" && window.firstResponder === editor() }
        try undo(try require("restored empty paragraph", editor()))
        try await until("undo empty split restored only the original paragraph") {
            editor()?.string == "承接段。" && window.firstResponder === editor()
        }
        print("PASS two protected references, actual Ctrl+Z after split, Backspace, clearing a row, and forward Delete")
    }

    static func checkBubbleTypeface(in text: NSAttributedString, bubble: String) throws {
        let raw = text.string as NSString
        let emoji = raw.range(of: bubble, options: .literal)
        try check(emoji.location != NSNotFound, "missing chat bubble \(bubble)")
        let face = text.attribute(.font, at: emoji.location, effectiveRange: nil) as? NSFont
        try check(face?.fontName == "AppleColorEmoji", "chat bubble used \(face?.fontName ?? "no explicit font")")
        if emoji.location > 0 {
            let neighbour = text.attribute(.font, at: emoji.location - 1, effectiveRange: nil) as? NSFont
            let before = raw.substring(with: raw.rangeOfComposedCharacterSequence(at: emoji.location - 1))
            if before != "💬" && before != "🗨️" {
                try check(neighbour?.fontName != "AppleColorEmoji", "the bubble font changed the neighbouring text")
            }
        }
    }

    static func runNavigation(project: String) async throws {
        let window = RevisionProbeWindow(contentRect: NSRect(x: 110, y: 75, width: 445, height: 720),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        let controller = AIWorkspaceController(view: pane, window: window)
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        controller.show(root: project, selecting: "main")
        let reader = try require("native transcript", walk(pane).compactMap { $0 as? AIReadingTextView }.first {
            $0.accessibilityLabel() == "AI 回答阅读区"
        })
        let wrapped = "This paragraph wraps"
        try await until("the wrapped and locked paragraphs") { reader.string.contains(wrapped) && reader.string.contains("表格后。") }
        pane.layoutSubtreeIfNeeded()

        func editor() -> NSTextView? {
            walk(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        func source(_ prefix: String) async throws -> NSTextView {
            try await until("focused source at \(prefix)") {
                editor()?.string.hasPrefix(prefix) == true && window.firstResponder === editor()
            }
            return try require("focused source", editor())
        }
        func click(_ word: String, secondary: Bool) throws {
            let range = (reader.string as NSString).range(of: word)
            try check(range.location != NSNotFound, "missing rendered row \(word)")
            let target = NSRange(location: range.location + 1, length: 1)
            reader.scrollRangeToVisible(target)
            let text = try textRect(target, in: reader)
            let event = try require("native click", NSEvent.mouseEvent(with: secondary ? .rightMouseDown : .leftMouseDown,
                location: NSPoint(x: text.midX, y: text.midY), modifierFlags: [], timestamp: clock() / 1000,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if secondary {
                let menu = try require("answer context menu", reader.menu(for: event))
                let edit = try require("整理这一段", menu.item(withTitle: "整理这一段"))
                _ = NSApp.sendAction(try require("editing action", edit.action), to: edit.target, from: edit)
            } else { reader.mouseDown(with: event) }
        }
        func press(_ view: NSTextView, _ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws {
            view.keyDown(with: try key(window, code: code, characters: text, modifiers: modifiers))
        }
        func undo(_ view: NSTextView) throws {
            try check(view.performKeyEquivalent(with: try key(window, code: 6, characters: "z", modifiers: .control)),
                      "Ctrl+Z did not reach the revision editor")
        }

        try click(wrapped, secondary: true)
        let initial = try await source(wrapped)
        try check(initial.selectedRange().location == 0, "clicked row did not start at its beginning")
        try press(initial, 123, "\u{f702}")
        let previous = try await source("承接段。")
        try check(previous.string == "承接段。" + AIReadingTypography.chatBubble && previous.selectedRange().location == 4,
                  "Left should leave the caret before the preceding row's trailing anchor")
        previous.setSelectedRange(NSRange(location: previous.string.utf16.count, length: 0))
        try press(previous, 124, "\u{f703}")
        let again = try await source(wrapped)
        try check(again.selectedRange().location == 0, "Right should enter the next paragraph at zero")
        let font = try require("source font", again.typingAttributes[.font] as? NSFont)
        try check(font.pointSize == AIReadingTypography.bodySize, "the revision source did not use the reading point size")
        let manager = try require("source line layout", again.layoutManager)
        let container = try require("source text container", again.textContainer)
        let narrowWidth = container.containerSize.width
        window.setContentSize(NSSize(width: 570, height: 720))
        try await until("a wider editor in the same paragraph") {
            container.containerSize.width > narrowWidth + 100 && window.firstResponder === again
        }
        try check(again.selectedRange().location == 0, "widening the pane moved the source caret")
        window.setContentSize(NSSize(width: 445, height: 720))
        try await until("the restored narrow source width") {
            abs(container.containerSize.width - narrowWidth) < 1 && window.firstResponder === again
        }
        manager.ensureLayout(for: container)
        var lines: [NSRange] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, glyphs, _ in
            lines.append(glyphs)
        }
        try check(lines.count >= 3, "the shared question must occupy at least three displayed source rows")
        let offsets = lines.map { manager.characterRange(forGlyphRange: $0, actualGlyphRange: nil) }
        let sourceWidth = container.containerSize.width
        let middle = manager.characterIndexForGlyph(at: lines[1].location + 2)
        again.setSelectedRange(NSRange(location: middle, length: 0))
        try press(again, 126, "\u{f700}")
        try check(again.string.hasPrefix(wrapped), "Up from an interior display row left the paragraph")
        again.setSelectedRange(NSRange(location: 0, length: 0))
        try press(again, 126, "\u{f700}")
        let top = try await source("承接段。")
        try check(top.selectedRange().location == 4, "Up from the first display row landed after the protected link")
        top.setSelectedRange(NSRange(location: top.string.utf16.count, length: 0))
        try press(top, 124, "\u{f703}")
        let body = try await source(wrapped)
        body.setSelectedRange(NSRange(location: middle, length: 0))
        try press(body, 125, "\u{f701}")
        try check(body.string.hasPrefix(wrapped), "Down from an interior display row left the paragraph")
        let lastLine = manager.characterIndexForGlyph(at: lines.last!.location)
        body.setSelectedRange(NSRange(location: lastLine, length: 0))
        try press(body, 125, "\u{f701}")
        let beforeFormula = try await source("下一段。")
        try check(beforeFormula.selectedRange().location == 0, "Down from the final display line did not enter at zero")

        beforeFormula.setSelectedRange(NSRange(location: beforeFormula.string.utf16.count, length: 0))
        try press(beforeFormula, 124, "\u{f703}")
        try await until("locked formula has read-only focus") { editor() == nil && window.firstResponder === reader }
        try press(reader, 36, "\r")
        try await until("Enter opened an empty paragraph after the formula") { editor()?.string == "" && window.firstResponder === editor() }
        try undo(try require("new paragraph after the formula", editor()))
        try await until("undo restored the formula's read-only focus") { editor() == nil && window.firstResponder === reader }
        try click("公式后。", secondary: false)
        let beforeTable = try await source("公式后。")
        beforeTable.setSelectedRange(NSRange(location: beforeTable.string.utf16.count, length: 0))
        try press(beforeTable, 124, "\u{f703}")
        try await until("locked table has read-only focus") { editor() == nil && window.firstResponder === reader }
        try press(reader, 36, "\r", modifiers: .shift)
        try await until("Shift+Enter opened an empty paragraph before the table") { editor()?.string == "" && window.firstResponder === editor() }
        try undo(try require("new paragraph before the table", editor()))
        try await until("undo restored the table's read-only focus") { editor() == nil && window.firstResponder === reader }
        print("PASS native arrow navigation through \(lines.count) source lines, two protected rows and one trailing reference")
        print("Source width \(sourceWidth), font \(font.fontName), displayed ranges \(offsets)")
    }

    static func caretPixels(in editor: NSTextView, window: NSWindow, output: URL, name: String) throws -> Int {
        let ink = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        let local = editor.convert(window.convertFromScreen(ink), from: nil)
        let crop = NSRect(x: local.minX - 2, y: local.minY, width: 8, height: local.height).integral
        let rep = try require("capture focused source caret", editor.bitmapImageRepForCachingDisplay(in: crop))
        editor.cacheDisplay(in: crop, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        var colored = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.alphaComponent > 0.5 && color.greenComponent - color.redComponent > 0.18 &&
                    color.blueComponent - color.greenComponent > 0.04 {
                    colored += 1
                }
            }
        }
        return colored
    }

    static func key(_ window: NSWindow, code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require("native keyboard event", NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: clock() / 1000, windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    static func textTop(_ text: String, in reader: NSTextView) throws -> CGFloat {
        let range = (reader.string as NSString).range(of: text)
        try check(range.location != NSNotFound, "paragraph not rendered: \(text)")
        return try textRect(NSRange(location: range.location, length: 1), in: reader).maxY
    }

    static func textRect(_ range: NSRange, in reader: NSTextView) throws -> NSRect {
        let manager = try require("reader layout manager", reader.layoutManager)
        let container = try require("reader text container", reader.textContainer)
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        return reader.convert(box.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y), to: nil)
    }

    static func scroll(_ from: CGFloat, to: CGFloat, clip: NSClipView) {
        var bounds = clip.bounds
        bounds.origin.y += (from - to) * (clip.isFlipped ? -1 : 1)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: \(label)")
    }

    static func require<T>(_ label: String, _ value: T?) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing \(label)") }
        return value
    }

    static func check(_ condition: Bool, _ failure: String) throws {
        if !condition { throw Failure(errorDescription: failure) }
    }
}
