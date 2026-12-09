import AppKit
import CoreText

@MainActor private final class RevisionProbeWindow: NSWindow {
    // Cached offscreen drawing still exercises the focused editor's caret path.
    override var isKeyWindow: Bool { true }
}

@MainActor private final class RevisionMenuProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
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
        if let recovery = CommandLine.arguments.firstIndex(of: "--recovery") {
            let mode = CommandLine.arguments[recovery + 1]
            if mode == "cross" {
                try await runCrossTurn(project: project, output: output, observe: CommandLine.arguments.contains("--observe-recovery"))
            } else {
                try await runRecovery(project: project, gate: output.appendingPathComponent("gate"), mode: mode, output: output)
            }
            return
        }
        if CommandLine.arguments.contains("--menus") {
            try await runMenus(project: project, output: output, baseline: CommandLine.arguments.contains("--baseline"))
            return
        }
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
        let traceLayout = CommandLine.arguments.contains("--trace-layout")
        let bottomSplit = CommandLine.arguments.contains("--bottom-split")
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
        func topGuide() -> CGFloat { clip.convert(clip.bounds, to: nil).maxY }
        func targetTop() -> CGFloat {
            bottomSplit ? topGuide() - clip.bounds.height + AIReadingTypography.lineHeight + 1.5 : topGuide() - 150
        }
        for _ in 0..<8 {
            scroll(try textTop(target, in: reader), to: targetTop(), clip: clip)
            try await Task.sleep(for: .milliseconds(45))
            if abs(try textTop(target, in: reader) - targetTop()) < 1 { break }
        }
        let before = try textTop(target, in: reader)
        let beforeReadingPrevious = topGuide() - (try textTop("第 43 段", in: reader))
        try check(abs(before - targetTop()) <= 2, "fixture did not position paragraph 44: \(before) expected \(targetTop())")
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
        try await Task.sleep(for: .milliseconds(120))
        if bottomSplit {
            scroll(editingBox.convert(editingBox.bounds, to: nil).maxY, to: targetTop(), clip: clip)
            try await Task.sleep(for: .milliseconds(45))
        }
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
        if !baseline, !traceLayout {
            try check(abs(entry - before) <= 4, "opening shifted the selected reading line: \(before) → \(entry)")
        }
        let prior = "第 43 段"
        let oldPreviousTop = try textTop(prior, in: reader)
        let beforeSplitGuide = topGuide()
        let beforeSplitScroll = clip.bounds.minY
        let beforeNext = try textTop("第 45 段", in: reader)
        let composerNotice = walk(pane).compactMap { $0 as? AIComposerNotice }.first
        let beforeNotice = composerNotice?.text
        measures["viewportHeight"] = Double(clip.bounds.height)
        measures["beforePreviousTop"] = Double(beforeSplitGuide - oldPreviousTop)
        measures["beforeEditedTop"] = Double(beforeSplitGuide - editingBox.convert(editingBox.bounds, to: nil).maxY)
        measures["beforeEditedHeight"] = Double(editingBox.bounds.height)
        measures["beforeNextTop"] = Double(beforeSplitGuide - beforeNext)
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
        let firstSplitTop = try textTop(prior, in: reader)
        let afterSplitGuide = topGuide()
        try await Task.sleep(for: .milliseconds(120))
        let splitTop = try textTop(prior, in: reader)
        measures["splitPreviousImmediateDelta"] = Double((afterSplitGuide - firstSplitTop) - (beforeSplitGuide - oldPreviousTop))
        measures["splitPreviousDelta"] = Double((topGuide() - splitTop) - (beforeSplitGuide - oldPreviousTop))
        measures["splitNextDelta"] = Double((topGuide() - (try textTop("第 45 段", in: reader))) - (beforeSplitGuide - beforeNext))
        measures["splitScrollDelta"] = Double(clip.bounds.minY - beforeSplitScroll)
        let splitBox = try require("split editor viewport", splitCaret.enclosingScrollView)
        measures["splitEditedTop"] = Double(topGuide() - splitBox.convert(splitBox.bounds, to: nil).maxY)
        measures["splitEditedHeight"] = Double(splitBox.bounds.height)
        measures["splitViewportHeight"] = Double(clip.bounds.height)
        let caretRect = window.convertFromScreen(splitCaret.firstRect(forCharacterRange: splitCaret.selectedRange(), actualRange: nil))
        let caretTop = topGuide() - caretRect.maxY
        let caretBottom = topGuide() - caretRect.minY
        let caretVisible = caretRect.height > 0 && caretTop < clip.bounds.height && caretBottom > 0
        if caretRect.height > 0 {
            measures["splitCaretTop"] = Double(caretTop)
            measures["splitCaretBottom"] = Double(caretBottom)
        }
        measures["splitCaretVisible"] = caretVisible ? 1 : 0
        if !baseline {
            try check(sameReader, "splitting replaced the shared reader")
            if !traceLayout {
                try check(abs(measures["splitPreviousDelta"] ?? .infinity) <= 1,
                          "splitting moved the adjacent paragraph: \(oldPreviousTop) → \(splitTop)")
                try check(composerNotice?.text == beforeNotice && abs((measures["viewportHeight"] ?? 0) - Double(clip.bounds.height)) <= 1,
                          "splitting changed the composer notice or reading viewport height")
                if bottomSplit {
                    try check(!caretVisible && (measures["splitEditedTop"] ?? 0) >= Double(clip.bounds.height),
                              "splitting at the bottom brought the continuation into the reading viewport")
                }
            }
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
        try await Task.sleep(for: .milliseconds(120))
        let joinDelta = (topGuide() - (try textTop(prior, in: reader))) - (beforeSplitGuide - oldPreviousTop)
        measures["joinPreviousDelta"] = Double(joinDelta)
        measures["joinScrollDelta"] = Double(clip.bounds.minY - beforeSplitScroll)
        joined.insertText("已校对。", replacementRange: NSRange(location: joined.string.utf16.count, length: 0))
        let saveBefore: CGFloat
        let shortcutTarget: NSTextView
        if escape {
            joined.keyDown(with: try key(window, code: 53, characters: "\u{1b}"))
            try await until("Escape re-typeset the unsaved draft in the shared reader") {
                active() == nil && reader.string.contains("已校对。") && window.firstResponder === reader
            }
            saveBefore = try textTop(target, in: reader)
            let escapeDelta = (topGuide() - (try textTop(prior, in: reader))) - (beforeSplitGuide - oldPreviousTop)
            measures["escapePreviousDelta"] = Double(escapeDelta)
            if !baseline, !traceLayout {
                try check(abs(escapeDelta - joinDelta) <= 1.5, "Escape moved the preceding paragraph by \(escapeDelta - joinDelta) points")
            }
            shortcutTarget = reader
        } else {
            saveBefore = try require("joined row", joined.enclosingScrollView).convert(editingBox.bounds, to: nil).maxY
            shortcutTarget = joined
        }
        let saveStart = clock(), saveHeap = heap()
        try check(shortcutTarget.performKeyEquivalent(with: try key(window, code: 1, characters: "s",
             modifiers: baseline ? .command : .control)), "save shortcut not consumed")
        try await until("the exact revised paragraph returned to native reading") {
            return (baseline || !controller.isEditingAnswer) && active() == nil &&
                !reader.isHiddenOrHasHiddenAncestor && reader.string.contains("已校对。")
        }
        let after = try textTop(target, in: reader)
        try await Task.sleep(for: .milliseconds(250))
        let stable = try textTop(target, in: reader)
        measures["saveMs"] = clock() - saveStart
        measures["saveNetBytes"] = Double(heap() - saveHeap)
        measures["settledSaveJump"] = abs(stable - saveBefore)
        measures["savePreviousDelta"] = Double((topGuide() - (try textTop(prior, in: reader))) - (beforeSplitGuide - oldPreviousTop))
        measures["savePreviousFromReading"] = Double((topGuide() - (try textTop(prior, in: reader))) - beforeReadingPrevious)
        try JSONSerialization.data(withJSONObject: measures, options: .sortedKeys).write(to: output.appendingPathComponent("metrics.json"))
        if !baseline, !traceLayout {
            try check(abs(joinDelta) <= 1.5, "joining moved the preceding paragraph by \(joinDelta) points")
            try check(abs(after - saveBefore) <= 4 && abs(stable - saveBefore) <= 4,
                      "saving moved the edited paragraph: \(saveBefore) → \(after) → \(stable)")
        }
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

    static func runRecovery(project: String, gate: URL, mode: String, output: URL) async throws {
        let window = RevisionProbeWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 740, height: 720),
                                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.order(.below, relativeTo: 0)
        defer { window.orderOut(nil) }
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: project, selecting: "main")
        func reader(in view: AIWorkspaceView) -> NSTextView? {
            walk(view).compactMap { $0 as? AIReadingTextView }.first
        }
        func editing(in view: AIWorkspaceView) -> NSTextView? {
            walk(view).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        try await until("original reply opened") { reader(in: pane)?.string.contains("第二段原文。") == true }
        let start = clock(), memory = heap()
        pane.onEditAnswer?("target", nil)
        try await until("first paragraph focused") {
            editing(in: pane)?.string == "第一段原文。" && window.firstResponder === editing(in: pane)
        }
        let panel = try require("active revision panel", pane.focusedRevisionPanel)
        let first = try require("first editor", editing(in: pane))
        let draftFault = gate.appendingPathComponent("fail-aiRevisionDraft")
        let commitFault = gate.appendingPathComponent("fail-aiRevisionCommit")
        let draftHold = gate.appendingPathComponent("hold-draft")
        try Data().write(to: mode == "retire" ? draftHold : draftFault)
        if mode == "commit" { try Data().write(to: commitFault) }
        first.insertText("第一段修改保留。", replacementRange: NSRange(location: 0, length: first.string.utf16.count))
        let secondRow = try require("second source row", panel.rows.first { $0.text == "第二段原文。" })
        panel.activate(secondRow, top: nil)
        try await until("second paragraph focused") {
            editing(in: pane)?.string == "第二段原文。" && window.firstResponder === editing(in: pane)
        }
        let second = try require("second editor", editing(in: pane))
        second.insertText("第二段修改。", replacementRange: NSRange(location: 0, length: second.string.utf16.count))
        if mode == "retire" {
            second.insertText("再继续", replacementRange: NSRange(location: second.string.utf16.count - 1, length: 0))
            panel.activate(try require("protected table row", panel.rows.first(where: \.locked)), top: nil)
            try await until("draft is already writing with no editable row focused") {
                editing(in: pane) == nil && FileManager.default.fileExists(atPath: gate.appendingPathComponent("draft-awaiting-release").path)
            }
            controller.close()
            var finished = false
            let cleanup = Task { await controller.finishCleanup(); finished = true }
            try await Task.sleep(for: .milliseconds(450))
            let waited = !finished
            try FileManager.default.removeItem(at: draftHold)
            await cleanup.value
            try check(waited, "Closing the workspace finished before the in-flight draft write")
            let reopened = AIWorkspaceView(frame: .zero)
            window.contentView = reopened
            let returning = AIWorkspaceController(view: reopened, window: window)
            returning.show(root: project, selecting: "main")
            try await until("reopen after an in-flight write") { reader(in: reopened)?.string.contains("第二段原文。") == true }
            reopened.onEditAnswer?("target", nil)
            try await until("in-flight draft is available when editing again") { editing(in: reopened)?.string == "第一段修改保留。" }
            returning.close()
            await returning.finishCleanup()
            return
        }
        let beforeFailure = clock()
        if mode == "commit" {
            try check(second.performKeyEquivalent(with: try key(window, code: 1, characters: "s", modifiers: .control)),
                      "The first save command did not reach the editor")
            try await until("commit failed and the paragraph was enabled again") {
                FileManager.default.fileExists(atPath: gate.appendingPathComponent("denied-aiRevisionCommit").path)
                    && !panel.busy && second.isEditable
            }
            try FileManager.default.removeItem(at: commitFault)
        } else {
            pane.onEditAnswer?("other", nil)
            try await until("the next turn takes focus while the prior turn shows its error") {
                window.attachedSheet == nil && editing(in: pane)?.string == "其他轮次保持原样。" &&
                    reader(in: pane)?.string.contains("模拟整理存盘故障") == true &&
                    FileManager.default.fileExists(atPath: gate.appendingPathComponent("denied-aiRevisionDraft").path)
            }
            panel.activate(secondRow, top: nil)
            try await until("editing returns to the old turn") {
                window.attachedSheet == nil && !panel.busy && second.isEditable
            }
        }
        let failed = clock()
        try check(second.string == "第二段修改。" && window.firstResponder === second,
                  "Failure lost the draft or displaced the editing focus")
        second.insertText("再继续", replacementRange: NSRange(location: second.string.utf16.count - 1, length: 0))
        try FileManager.default.removeItem(at: draftFault)
        if mode == "commit" {
            try check(second.performKeyEquivalent(with: try key(window, code: 1, characters: "s", modifiers: .control)),
                      "The retry save command did not reach the editor")
            try await until("the retry returns to the published answer") {
                !controller.isEditingAnswer && reader(in: pane)?.string.contains("第二段修改再继续。") == true
            }
        } else {
            pane.onEditAnswer?("other", nil)
            try await until("the other turn opens after the old draft is saved") {
                editing(in: pane)?.string == "其他轮次保持原样。"
            }
        }
        let ready = clock()
        controller.close()
        await controller.finishCleanup()
        let reopened = AIWorkspaceView(frame: .zero)
        window.contentView = reopened
        let returning = AIWorkspaceController(view: reopened, window: window)
        returning.show(root: project, selecting: "main")
        try await until("new controller opened the saved conversation") {
            reader(in: reopened)?.string.contains("其他轮次保持原样。") == true
        }
        let returned = clock()
        if mode == "switch" {
            reopened.onEditAnswer?("target", nil)
            try await until("the original turn reopened in the editor") { editing(in: reopened) != nil }
        }
        let visible = walk(reopened).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        let metrics: [String: Any] = [
            "openAndEditMs": beforeFailure - start, "failureMs": failed - beforeFailure,
            "retryMs": ready - failed, "reopenMs": returned - ready, "netHeapBytes": heap() - memory,
            "visibleControls": visible.filter { $0 is NSControl }.count
        ]
        try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys, .prettyPrinted])
            .write(to: output.appendingPathComponent("recovery-metrics.json"))
        returning.close()
        await returning.finishCleanup()
    }

    static func runCrossTurn(project: String, output: URL, observe: Bool) async throws {
        let window = RevisionProbeWindow(contentRect: NSRect(x: 90, y: 75, width: 880, height: 900),
                                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: project, selecting: "main")
        let reader = try require("shared reading view", walk(pane).compactMap { $0 as? AIReadingTextView }.first)
        let firstOriginal = "第一段原文。", secondOriginal = "其他轮次保持原样。"
        let firstDraft = "甲轮的新稿。", secondDraft = "乙轮的新稿。"
        func editor() -> NSTextView? {
            guard let source = window.firstResponder as? NSTextView,
                  source.accessibilityLabel() == "正在整理的回答段落" else { return nil }
            return source
        }
        func open(_ turn: String, expecting: String) async throws -> NSTextView {
            pane.onEditAnswer?(turn, nil)
            try await until("source focus in \(turn)") { editor()?.string == expecting }
            return try require("focused source", editor())
        }
        func replace(_ old: NSTextView, _ value: String) {
            old.insertText(value, replacementRange: NSRange(location: 0, length: old.string.utf16.count))
        }
        func suffix(_ source: NSTextView, _ value: String) {
            source.insertText(value, replacementRange: NSRange(location: source.string.utf16.count, length: 0))
        }
        func hit(_ text: String, code: NSEvent.EventType, offset: Int = 0, reveal: Bool = true) throws -> NSEvent {
            let range = (reader.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "missing rendered text \(text)")
            if reveal { reader.scrollRangeToVisible(range) }
            let rect = try textRect(NSRange(location: range.location + offset, length: 1), in: reader)
            return try require("pointer event", NSEvent.mouseEvent(with: code,
                location: NSPoint(x: rect.minX + 1, y: rect.midY), modifierFlags: [], timestamp: clock() / 1000,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func save(_ source: NSTextView) throws {
            try check(source.performKeyEquivalent(with: try key(window, code: 1, characters: "s", modifiers: .control)),
                      "Ctrl+S did not reach the turn")
        }
        func undo(_ source: NSTextView) throws {
            try check(source.performKeyEquivalent(with: try key(window, code: 6, characters: "z", modifiers: .control)),
                      "Ctrl+Z did not reach the turn")
        }
        try await until("two original replies rendered") { reader.string.contains(firstOriginal) && reader.string.contains(secondOriginal) }
        let a = try await open("target", expecting: firstOriginal)
        replace(a, firstDraft)
        suffix(a, "待")
        let start = clock(), memory = heap()
        let b = try await open("other", expecting: secondOriginal)
        try await Task.sleep(for: .milliseconds(350))
        let firstRemains = reader.string.contains(firstDraft + "待")
        let metrics: [String: Any] = ["openSecondSettledMs": clock() - start, "netHeapBytes": heap() - memory,
            "firstDraftVisible": firstRemains, "focusedSecond": editor() === b,
            "visibleSources": walk(pane).filter { $0.accessibilityLabel() == "正在整理的回答段落" && !$0.visibleRect.isEmpty }.count]
        try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys, .prettyPrinted])
            .write(to: output.appendingPathComponent("cross-turn-metrics.json"))
        if observe {
            controller.close()
            await controller.finishCleanup()
            return
        }
        try check(firstRemains, "Opening the second turn closed the first revision")
        replace(b, secondDraft)
        suffix(b, "末")
        try undo(b)
        try check(b.string == secondDraft && reader.string.contains(firstDraft + "待"), "Undo affected the wrong turn")
        reader.mouseDown(with: try hit(firstDraft, code: .leftMouseDown, offset: 3))
        try await until("pointer returned to the first source") { editor() === a }
        try check(a.selectedRange().location == 3, "The edit caret missed the pointer's paragraph offset")
        try undo(a)
        try check(a.string == firstDraft, "The first turn lost its own undo stack")
        a.keyDown(with: try key(window, code: 53, characters: "\u{1b}"))
        try await until("Escape kept focus in the first revision") {
            window.firstResponder === reader && pane.focusedRevisionPanel?.revision.turnId == "target"
        }
        let gate = output.appendingPathComponent("gate")
        let heldCommit = gate.appendingPathComponent("hold-commit")
        try Data().write(to: heldCommit)
        defer { try? FileManager.default.removeItem(at: heldCommit) }
        try save(reader)
        try await until("the first turn has a commit in flight") {
            FileManager.default.fileExists(atPath: gate.appendingPathComponent("commit-awaiting-release").path)
                && reader.string.contains(secondDraft)
        }
        reader.mouseDown(with: try hit(secondDraft, code: .leftMouseDown, offset: 3))
        try await until("the second source can take focus while the first saves") { editor() === b }
        try FileManager.default.removeItem(at: heldCommit)
        try await until("the first turn finished while the second draft remained") {
            guard controller.isEditingAnswer, editor() === b,
                  let event = try? hit(firstDraft, code: .rightMouseDown, reveal: false) else { return false }
            return reader.menu(for: event)?.item(withTitle: "整理这一段") != nil
        }
        try save(b)
        try await until("both turns published their own drafts") { !controller.isEditingAnswer }

        let againA = try await open("target", expecting: firstDraft)
        suffix(againA, "弃")
        let againB = try await open("other", expecting: secondDraft)
        suffix(againB, "留")
        try await until("the first draft became visible") { reader.string.contains(firstDraft + "弃") }
        let context = try require("first turn's revision menu", reader.menu(for: try hit(firstDraft + "弃", code: .rightMouseDown)))
        let cancel = try require("cancel first revision", context.item(withTitle: "取消整理"))
        try check(NSApp.sendAction(try require("revision cancel action", cancel.action), to: cancel.target, from: cancel),
                  "The first turn's cancel command was not dispatched")
        try await until("the first draft disappeared while the second stayed editable") {
            editor() === againB && againB.string == secondDraft + "留" && !reader.string.contains(firstDraft + "弃")
        }
        controller.close()
        await controller.finishCleanup()
    }

    static func runMenus(project: String, output: URL, baseline: Bool) async throws {
        let window = RevisionMenuProbeWindow(contentRect: NSRect(x: -800, y: 78, width: 720, height: 780),
                                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        let controller = AIWorkspaceController(view: pane, window: window)
        window.contentView = pane
        window.orderBack(nil)
        controller.show(root: project, selecting: "main")
        let reader = try require("native transcript", walk(pane).compactMap { $0 as? AIReadingTextView }.first)
        try await until("conversation fixture") { reader.string.contains("起始段。") && reader.string.contains("表格后。") }
        pane.layoutSubtreeIfNeeded()
        let prose = (reader.string as NSString).range(of: "起始段。")
        reader.scrollRangeToVisible(prose)
        let proseBox = try textRect(NSRange(location: prose.location, length: 1), in: reader)
        func pointer(_ phase: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try require("native pointer", NSEvent.mouseEvent(with: phase, location: point, modifierFlags: [],
                timestamp: clock() / 1000, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let event = try pointer(.rightMouseDown, at: NSPoint(x: proseBox.midX, y: proseBox.midY))
        let command = try require("open revision", reader.menu(for: event)?.item(withTitle: "整理这一段"))
        try check(NSApp.sendAction(try require("revision action", command.action), to: command.target, from: command),
                  "could not open revision")
        func source() -> NSTextView? {
            walk(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        try await until("revision source focus") { source()?.string == "起始段。" && window.firstResponder === source() }
        let revision = try require("active revision controller", walk(pane).compactMap { $0 as? AIRevisionPanel }.first)
        func popup(child: Bool = false) -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == (child ? "TeXeed.AI.ReadingSubmenuPopup" : "TeXeed.AI.ReadingMenuPopup") }
        }
        func rows(_ popup: NSWindow) -> [NSView] {
            popup.contentView.map { walk($0).filter { $0.accessibilityRole() == .menuItem }.sorted { $0.frame.minY < $1.frame.minY } } ?? []
        }
        func shoot(_ point: NSPoint) throws {
            NSApp.sendEvent(try pointer(.rightMouseDown, at: point))
            if !baseline { try check(popup() == nil, "revision context opened on press") }
            NSApp.sendEvent(try pointer(.rightMouseUp, at: point))
        }
        func press(_ panel: NSWindow, _ code: UInt16, _ char: String) throws {
            NSApp.sendEvent(try key(panel, code: code, characters: char))
        }
        var stock: (timestamp: Double, count: Int)?
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                            object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                stock = (clock(), menu.items.count)
                let timer = Timer(timeInterval: 0.03, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        var readings: [[String: Double]] = []
        for _ in 0..<6 {
            let editor = try require("revision editor", source())
            let box = try textRect(NSRange(location: 0, length: 1), in: editor)
            let point = NSPoint(x: box.midX, y: box.midY)
            stock = nil
            let memory = heap()
            let started = clock()
            if baseline {
                // A generated secondary event cannot enter stock tracking in this
                // offscreen editor, so start the exact AppKit menu at the same hit.
                let menu = try require("old revision descriptor", editor.menu(for: pointer(.rightMouseDown, at: point)))
                menu.popUp(positioning: nil, at: editor.convert(point, from: nil), in: editor)
            } else {
                try shoot(point)
            }
            let time = clock()
            let count: Int, visibleViews: Int
            var width = 0.0
            var opened = 0.0
            if baseline {
                let sample = try require("legacy AppKit context", stock)
                count = sample.count
                opened = sample.timestamp - started
                visibleViews = 0 // AppKit's menu tracking window is not in the application view tree.
            } else {
                let parent = try require("revision parent menu", popup())
                count = rows(parent).count
                width = parent.frame.width
                opened = time - started
                visibleViews = parent.contentView.map { walk($0).count } ?? 0
                try check(abs(width - 137.06) < 1 && abs(parent.frame.height - 85.72) < 1, "wrong revision parent frame")
                try check(rows(parent).compactMap { $0.accessibilityLabel() } == ["段落类型", "选择段落", "取消整理"], "wrong revision parent commands")
                try press(parent, 53, "\u{1b}")
            }
            try await Task.sleep(for: .milliseconds(75))
            readings.append(["openMs": opened, "netHeapBytes": Double(heap() - memory), "rows": Double(count),
                             "popupViewsInProcess": Double(visibleViews), "width": width])
        }
        if !baseline {
            let source = try require("source before submenu", source())
            let sourceBox = try textRect(NSRange(location: 0, length: 1), in: source)
            try shoot(NSPoint(x: sourceBox.midX, y: sourceBox.midY))
            let parent = try require("revision parent menu", popup())
            try press(parent, 125, "\u{f701}")
            try press(parent, 124, "\u{f703}")
            let branch = try require("paragraph type submenu", popup(child: true))
            let types = rows(branch)
            try check(types.compactMap { $0.accessibilityLabel() } == ["正文"] + (1...6).map { "\($0) 级标题" },
                      "wrong heading level order")
            try check(types.filter { $0.isAccessibilitySelected() }.count == 1 && types[0].isAccessibilitySelected(),
                      "current level checkmark did not match the paragraph")
            try check(abs(branch.frame.width - 128.59) < 1 && abs(branch.frame.height - 184.68) < 1, "wrong submenu frame")
            try press(parent, 123, "\u{f702}")
            try check(popup(child: true) == nil && popup() === parent && parent.firstResponder === rows(parent)[0],
                      "Left should leave submenu and return to paragraph type")
            try press(parent, 125, "\u{f701}")
            try press(parent, 36, "\r")
            try await until("paragraph selection") { revision.selectingRows }
            let proseLine = try textRect((reader.string as NSString).range(of: "起始段。"), in: reader)
            try shoot(NSPoint(x: proseLine.midX, y: proseLine.midY))
            let selection = try require("revision selection menu", popup())
            try check(rows(selection).compactMap { $0.accessibilityLabel() } == ["取消选择", "删除所选 0 段", "取消整理"] &&
                      rows(selection).map { $0.isAccessibilityEnabled() } == [true, false, true], "wrong zero-selection commands")
            try press(selection, 125, "\u{f701}")
            try press(selection, 36, "\r")
            let storage = try require("reader content", reader.textStorage)
            var formula: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if (value as? AIFormulaGroup)?.specification.display == true { formula = range; stop.pointee = true }
            }
            let formulaRange = try require("display formula", formula)
            reader.scrollRangeToVisible(formulaRange)
            let formulaRect = try textRect(formulaRange, in: reader)
            try shoot(NSPoint(x: formulaRect.midX, y: formulaRect.midY))
            let locked = try require("locked formula menu", popup())
            try check(abs(locked.frame.width - 175.33) < 1 && abs(locked.frame.height - 77) < 1 &&
                      rows(locked).map { $0.isAccessibilityEnabled() } == [false, true, false], "wrong locked formula geometry or commands")
            try press(locked, 53, "\u{1b}")
            let afterTable = (reader.string as NSString).range(of: "表格后。")
            reader.scrollRangeToVisible(afterTable)
            func tableReader() -> AIReadingTextView? {
                walk(reader).compactMap { ($0 as? AIReadingTable)?.textView as? AIReadingTextView }.first
            }
            try await until("locked table mounted") { tableReader()?.string.contains("项目") == true }
            let table = try require("locked table reader", tableReader())
            let cell = try textRect((table.string as NSString).range(of: "项目"), in: table)
            try shoot(NSPoint(x: cell.midX, y: cell.midY))
            let tableMenu = try require("locked table menu", popup())
            try check(abs(tableMenu.frame.width - 175.33) < 1 && abs(tableMenu.frame.height - 95.375) < 1 &&
                      rows(tableMenu).map { $0.isAccessibilityEnabled() } == [false, true, false], "wrong locked table geometry or commands")
            try press(tableMenu, 53, "\u{1b}")
        }
        let data = try JSONSerialization.data(withJSONObject: readings, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: output.appendingPathComponent("menus.json"))
        print("PASS native revision menu samples (\(baseline ? "baseline" : "owned menus, heading submenu and locked formula"))")
        withExtendedLifetime(controller) {}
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
        if (reading.string as NSString).range(of: "🗨️").location != NSNotFound {
            try checkBubbleTypeface(in: reading, bubble: "🗨️")
        } else {
            // Cross-chat chips now draw the complete label from one TextKit
            // attachment, while the editable source still keeps literal atoms.
            var chips: [String] = []
            reading.enumerateAttribute(.link, in: NSRange(location: 0, length: reading.length)) { item, range, _ in
                guard let target = item as? String, target.hasPrefix("texeed-branch:"),
                      let attachment = reading.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                      let cell = attachment.attachmentCell else { return }
                let lines = Mirror(reflecting: cell).descendant("layout", "lines") as? [CTLine] ?? []
                guard let first = lines.first, let glyph = (CTLineGetGlyphRuns(first) as? [CTRun])?.first,
                      let font = (CTRunGetAttributes(glyph) as NSDictionary)[kCTFontAttributeName] as? NSFont,
                      font.fontName == "NotoColorEmoji",
                      CTFontCopyTable(font as CTFont, 0x73626978, []) == nil,
                      CTFontCopyTable(font as CTFont, 0x43424454, []) == nil else { return }
                chips.append(target)
            }
            try check(chips == ["texeed-branch:left-branch", "texeed-branch:right-branch"],
                      "missing ordered vector chat chips: \(chips)")
        }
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
        let marker = "🗨️"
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
        try check(face?.fontName == "NotoColorEmoji", "chat bubble used \(face?.fontName ?? "no explicit font")")
        if emoji.location > 0 {
            let neighbour = text.attribute(.font, at: emoji.location - 1, effectiveRange: nil) as? NSFont
            let before = raw.substring(with: raw.rangeOfComposedCharacterSequence(at: emoji.location - 1))
            if before != "💬" && before != "🗨️" {
                try check(neighbour?.fontName != "NotoColorEmoji", "the bubble font changed the neighbouring text")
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
