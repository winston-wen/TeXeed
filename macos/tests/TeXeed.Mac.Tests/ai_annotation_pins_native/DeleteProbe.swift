import AppKit
import Darwin

@main @MainActor private enum AnnotationDeleteProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private static let hint = "再点一下删除"

    @MainActor private final class Fixture {
        let controller: AIAnnotationEditor
        let window: NSWindow
        let button: NSButton
        let comment: NSTextView
        let done: NSButton
        var removed = 0
        var drafts: [String] = []
        var saved: [String] = []

        init(kind: String, text: String, protected: Bool = false) throws {
            var reference: [String: Any] = ["id": kind, "title": "圈点", "text": text, "selected": true,
                "protected": protected, "selectionLocked": false, "sources": [[String: Any]](),
                "pdfBlocks": [[String: Any]](), "imageCount": 0]
            switch kind {
            case "answer":
                reference["answerAnchor"] = ["turnId": "a1", "segmentId": "text", "offset": 0,
                    "length": 4, "quote": "原始选区", "revision": "original"]
            case "source":
                reference["sources"] = [["file": "main.tex", "startLine": 1, "endLine": 1,
                    "offset": 0, "text": "原始选区", "revision": "original"]]
            default:
                reference["pdfPath"] = "main.pdf"
                reference["pdfBlocks"] = [["page": 1, "x": 1.0, "y": 1.0, "width": 30.0, "height": 15.0]]
            }
            let data = try JSONSerialization.data(withJSONObject: ["reference": reference, "images": [[String: Any]]()])
            let detail = try JSONDecoder().decode(AIAnnotationDetail.self, from: data)
            controller = AIAnnotationEditor(detail: detail)
            window = NSWindow(contentRect: controller.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentViewController = controller
            controller.view.layoutSubtreeIfNeeded()
            let views = AnnotationDeleteProbe.views(in: controller.view)
            guard let button = views.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationDelete" }),
                  let comment = views.compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "批注文本" }),
                  let done = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == "✓ 完成" }) else {
                throw Failure(errorDescription: "Missing annotation controls in \(kind)")
            }
            guard let trash = button as? AIAnnotationButton, let check = done as? AIAnnotationButton,
                  trash.image == nil, check.image == nil,
                  trash.iconPath.boundingBoxOfPath == CGRect(x: 0.75, y: 0.75, width: 12.6875, height: 14.5),
                  check.iconPath.boundingBoxOfPath == CGRect(x: 0.75, y: 0.75, width: 12.5, height: 9.375),
                  trash.iconOrigin == CGPoint(x: 6.90625, y: 6), check.iconOrigin == CGPoint(x: 5, y: 8.5625) else {
                throw Failure(errorDescription: "Unexpected vector button geometry in \(kind)")
            }
            self.button = button
            self.comment = comment
            self.done = done
            controller.onRemove = { [weak self] in self?.removed += 1 }
            controller.onDraft = { [weak self] text, _ in self?.drafts.append(text) }
            controller.onDone = { [weak self] text, _ in self?.saved.append(text) }
        }

        var showsHint: Bool {
            AnnotationDeleteProbe.views(in: controller.view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == hint }
        }

        func key(code: UInt16 = 36, at time: TimeInterval, repeating: Bool = false, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            let characters = code == 49 ? " " : "\r"
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: repeating, keyCode: code)!
        }

        func edit() {
            let end = (comment.string as NSString).length
            window.makeFirstResponder(comment)
            comment.insertText("乙", replacementRange: NSRange(location: end, length: 0))
        }

        func doubleClick() {
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 2, pressure: 1)!
            button.mouseDown(with: event)
        }

        func leave() {
            let event = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                timestamp: 10, windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!
            controller.view.mouseExited(with: event)
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--before")
        let measure = CommandLine.arguments.contains("--measure")
        let answer = try Fixture(kind: "answer", text: "甲")
        let heapBefore = heap()
        let start = ProcessInfo.processInfo.systemUptime
        answer.button.performClick(nil)
        answer.controller.view.layoutSubtreeIfNeeded()
        let firstHint = answer.showsHint
        let firstHelp = answer.button.accessibilityHelp() ?? ""
        answer.edit()
        answer.controller.view.layoutSubtreeIfNeeded()
        let dispatch = (ProcessInfo.processInfo.systemUptime - start) * 1000
        try await Task.sleep(for: .milliseconds(40))
        let settled = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let heapChange = heap() - heapBefore
        let hintAfterEdit = answer.showsHint
        answer.button.performClick(nil)
        let removedAfterEdit = answer.removed
        if !before {
            try require(firstHint && firstHelp == hint && !hintAfterEdit && removedAfterEdit == 0 && answer.drafts.last == "甲乙",
                        "Typing in the answer did not cancel delete confirmation or preserve the draft")
        }
        var result: [String: Any] = ["firstHint": firstHint, "deleteHelp": firstHelp, "hintAfterEdit": hintAfterEdit,
            "deletedAfterEdit": removedAfterEdit, "dispatchMS": dispatch, "settledMS": settled, "liveBytesChanged": heapChange,
            "visibleControls": views(in: answer.controller.view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count]
        if measure { return result }

        let source = try Fixture(kind: "source", text: "现有批注")
        let pdf = try Fixture(kind: "pdf", text: "")
        source.button.performClick(nil)
        pdf.button.performClick(nil)
        let documentHints = [source.showsHint, pdf.showsHint]
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.15))
        source.button.performClick(nil)
        pdf.button.performClick(nil)
        result["documentHintsAfterOne"] = documentHints
        result["slowClicksDeleted"] = [source.removed, pdf.removed]
        result["doneTooltip"] = answer.done.toolTip
        guard !before else { return result }

        try require(documentHints == [false, false] && source.removed == 0 && pdf.removed == 0,
                    "Two separated activations deleted a source or PDF annotation")
        source.doubleClick()
        pdf.doubleClick()
        try require(source.removed == 1 && pdf.removed == 1, "Double-click failed in a document annotation")
        let blank = try Fixture(kind: "answer", text: "")
        blank.button.keyDown(with: blank.key(code: 49, at: 10))
        blank.button.keyDown(with: blank.key(code: 49, at: 10.02, repeating: true))
        try require(blank.showsHint && blank.removed == 0, "Blank annotation or key repeat bypassed confirmation")
        blank.leave()
        try require(!blank.showsHint, "Leaving the popup did not cancel confirmation")
        blank.button.keyDown(with: blank.key(at: 12))
        blank.button.keyDown(with: blank.key(at: 18))
        try require(blank.removed == 1, "Two deliberate answer activations did not delete")
        let focused = try Fixture(kind: "answer", text: "待确认")
        focused.window.makeFirstResponder(focused.button)
        focused.button.performClick(nil)
        try require(focused.button.performKeyEquivalent(with: focused.key(at: 19, repeating: true, modifiers: .control)) &&
                    focused.showsHint && focused.removed == 0, "Held Ctrl+Enter confirmed a deletion")
        try require(focused.button.performKeyEquivalent(with: focused.key(at: 19.5, modifiers: .control)) &&
                    focused.removed == 1 && focused.saved.isEmpty, "Focused trash did not receive Ctrl+Enter")
        let keyboard = try Fixture(kind: "pdf", text: "保留")
        let interval = NSEvent.doubleClickInterval
        keyboard.button.keyDown(with: keyboard.key(at: 20))
        keyboard.button.keyDown(with: keyboard.key(at: 20 + interval * 0.5, repeating: true))
        try require(keyboard.removed == 0, "Holding the key deleted a PDF annotation")
        keyboard.button.keyDown(with: keyboard.key(at: 20 + interval * 0.75))
        try require(keyboard.removed == 1, "Two document keyboard activations did not delete")
        let protected = try Fixture(kind: "answer", text: "旧引文", protected: true)
        protected.button.performClick(nil)
        try require(!protected.button.isHidden && !protected.button.isEnabled && protected.removed == 0,
                    "The protected source showed an active delete control")
        answer.window.makeFirstResponder(answer.comment)
        try require(answer.done.toolTip == "保存并关闭浮窗\nCtrl+Enter" &&
                    answer.comment.performKeyEquivalent(with: answer.key(at: 25, modifiers: .control)) && answer.saved == ["甲乙"],
                    "Ctrl+Enter failed to save the current comment independently")
        try require(!NSApp.isActive, "The probe activated a foreground window")
        result["documentDoubleClickRemovedOnce"] = true
        result["keyboardRepeatIgnored"] = true
        result["pointerExitDisarmsAnswer"] = true
        result["protectedSourceDisabled"] = true
        result["savedText"] = answer.saved
        return result
    }

    private static func require(_ test: Bool, _ message: String) throws {
        if !test { throw Failure(errorDescription: message) }
    }

    private static func views(in root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views(in:)) }

    private static func heap() -> Int64 {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int64(statistics.size_in_use)
    }
}
