import AppKit
import ObjectiveC

@MainActor enum SourceClipboardProbePasteboard {
    static let board = NSPasteboard.withUniqueName()
}

private final class UnorderedEditorWindow: TeXeedWindow {
    var keepOffscreenFrame = false
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        keepOffscreenFrame ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private static let marker = NSPasteboard.PasteboardType("org.texeed.source-line")
    private static let original = "甲😀一\r\n乙\t二\r\n\r\n丙三"
    private static let gutterDocument = ["\\documentclass{article}", "\\begin{document}",
                                         "First source line.", "Second source line.", "\\end{document}"].joined(separator: "\n")

    static func main() {
        let app = NSApplication.shared
        let hidden = CommandLine.arguments.contains("--hidden-menu")
        let policy: NSApplication.ActivationPolicy = hidden ? .prohibited : .accessory
        precondition(app.activationPolicy() == policy || app.setActivationPolicy(policy))
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                try await run(app, hidden: hidden)
                if hidden {
                    let after = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    let recordsForeground = CommandLine.arguments.contains { $0.hasPrefix("--gutter-context") || $0.hasPrefix("--typing-pairs") || $0.hasPrefix("--keyboard-context") }
                    try check(!app.isActive && after != ProcessInfo.processInfo.processIdentifier && (recordsForeground || after == foreground),
                              "The AppKit probe observed unexpected activation")
                }
                exit(0)
            }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication, hidden: Bool) async throws {
        let board = SourceClipboardProbePasteboard.board
        // Native selected Copy/Cut in NSTextView also uses the process's general pasteboard.
        let getter = try require(class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard")),
                                 "Could not isolate the native pasteboard getter")
        let isolated = imp_implementationWithBlock({ _ in board } as @convention(block) (AnyObject) -> NSPasteboard)
        let originalGetter = method_setImplementation(getter, isolated)
        defer {
            method_setImplementation(getter, originalGetter)
            imp_removeBlock(isolated)
            board.releaseGlobally()
        }
        try check(NSPasteboard.general.name == board.name, "Native actions would use the user's pasteboard")
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let saved = try Data(contentsOf: file)
        func decoded(_ bytes: Data) throws -> String {
            try require(String(data: bytes, encoding: .utf16), "Could not read the Windows UTF-16 fixture")
        }
        let gutterBefore = CommandLine.arguments.contains("--gutter-context-before")
        let gutterContext = gutterBefore || CommandLine.arguments.contains("--gutter-context")
        let keyboardBefore = CommandLine.arguments.contains("--keyboard-context-before")
        let keyboardContext = keyboardBefore || CommandLine.arguments.contains("--keyboard-context")
        let openingText = try (gutterContext || keyboardContext) ? require(String(data: saved, encoding: .utf8), "Missing UTF-8 TeX fixture") : decoded(saved)
        try check(openingText == ((gutterContext || keyboardContext) ? gutterDocument : original), "Windows source fixture differs")
        let contextBefore = CommandLine.arguments.contains("--context-caret-before")
        let measureContextMouse = CommandLine.arguments.contains("--measure-context-caret-mouse")
        let measureContext = measureContextMouse || CommandLine.arguments.contains("--measure-context-caret")
        let measureMulticaret = CommandLine.arguments.contains("--measure-multicaret")
        let measure = measureContext || measureMulticaret || CommandLine.arguments.contains("--measure")
        let frame = NSRect(x: -2120, y: -1570, width: 850, height: 650)
        let host = hidden ? UnorderedEditorWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            : TeXeedWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: .zero)
        host.contentView = editor
        editor.openDocument(path: file.path, text: openingText)
        editor.focus()
        if (gutterContext || keyboardContext), let offscreen = host as? UnorderedEditorWindow {
            offscreen.alphaValue = 0
            offscreen.keepOffscreenFrame = true
            offscreen.setFrameOrigin(NSPoint(x: -4000, y: 50))
            offscreen.orderBack(nil)
            editor.focus()
            try check(NSScreen.screens.allSatisfy { !$0.frame.intersects(offscreen.frame) }, "The gutter window intersects a display")
        } else if !hidden { host.orderBack(nil) }
        func nativeSource() throws -> NSTextView {
            try require(views(editor).compactMap { $0 as? NSTextView }.first, "Missing document text view")
        }
        var source = try nativeSource()
        func reset(_ text: String? = nil, at location: Int, selectionLength: Int = 0) {
            editor.text = text ?? original
            source.undoManager?.removeAllActions()
            editor.focus()
            source.setSelectedRange(NSRange(location: location, length: selectionLength))
            board.clearContents()
            board.setString("上一次", forType: .string)
        }

        if keyboardContext {
            try await checkKeyboardContext(in: host, editor: editor, source: source, file: file, saved: saved,
                                           before: keyboardBefore, board: board)
            return
        }

        var enabled: [String: Bool] = [:]
        var requestedAction: String?
        var openedAt: UInt64?
        var buttons: [String] = []
        var currentPhase = ""
        var openingPhase = ""
        var selectionAtOpening: [Int]?
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                enabled = Dictionary(uniqueKeysWithValues: menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isEnabled) })
                openedAt = DispatchTime.now().uptimeNanoseconds
                buttons = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
                openingPhase = currentPhase
                let selection = source.selectedRange()
                selectionAtOpening = [selection.location, selection.length]
                let request = requestedAction
                let dismiss = Timer(timeInterval: 0.022, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let request, let item = menu.item(withTitle: request), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(watch) }

        func menu(_ action: String, point: NSPoint) async throws {
            enabled.removeAll(keepingCapacity: true)
            openedAt = nil
            requestedAction = action
            if hidden {
                let event = try pointer(.rightMouseDown, point, in: host)
                let menu = try require(source.menu(for: event), "No document context menu for the AppKit secondary event")
                openedAt = DispatchTime.now().uptimeNanoseconds
                enabled = Dictionary(uniqueKeysWithValues: menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0.isEnabled) })
                let item = try require(menu.item(withTitle: action), "Missing source menu item: " + action)
                try check(item.isEnabled, "Source menu item is disabled: " + action)
                menu.performActionForItem(at: menu.index(of: item))
                return
            }
            app.sendEvent(try pointer(.rightMouseDown, point, in: host))
            app.sendEvent(try pointer(.rightMouseUp, point, in: host))
            try await Task.sleep(for: .milliseconds(28))
            try check(openedAt != nil, "No document context menu from the AppKit secondary gesture")
        }
        func key(_ letter: String, code: UInt16, modifiers: NSEvent.ModifierFlags) throws {
            let unmodified = modifiers == .control ? (["x": "\u{18}", "c": "\u{03}", "v": "\u{16}"][letter] ?? letter) : letter
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: unmodified, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code), "Missing keyboard event")
            if modifiers == .command {
                try check(source.performKeyEquivalent(with: event), "The document did not handle its Command shortcut")
            } else {
                source.keyDown(with: event)
            }
        }
        func verifyClipboard(_ expected: String, marked: Bool = true) throws {
            let payload = board.string(forType: .string)
            let flag = board.data(forType: marker)
            try check(payload == expected && flag == (marked ? Data([1]) : nil),
                      "Pasteboard differs: expected \(expected.debugDescription), got \(payload.debugDescription), flag=\(flag.debugDescription)")
        }
        func linePoint(_ offset: Int) throws -> NSPoint {
            try point(on: NSRange(location: offset, length: 1), in: source)
        }
        func addCaret(at point: NSPoint) throws {
            source.mouseDown(with: try pointer(.leftMouseDown, point, in: host, modifiers: .option))
            source.mouseUp(with: try pointer(.leftMouseUp, point, in: host, modifiers: .option))
        }
        func undoText(_ expected: String, selection: NSRange? = nil) async throws {
            try await Task.sleep(for: .milliseconds(8))
            try check(source.undoManager?.canUndo == true, "Document action did not enter undo history")
            source.undoManager?.undo()
            try check(editor.text == expected, "One Undo did not restore the complete document")
            if let selection {
                try check(source.selectedRange() == selection, "Undo returned caret/selection \(source.selectedRange()) instead of \(selection)")
            }
        }

        let typingBefore = CommandLine.arguments.contains("--typing-pairs-before")
        if typingBefore || CommandLine.arguments.contains("--typing-pairs") {
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var observations: [String: [String: Any]] = [:]
            func compare(_ name: String, original: String, selection: NSRange, text: String, after: NSRange,
                         action: () throws -> Void) async throws {
                reset(original, at: selection.location, selectionLength: selection.length)
                let memory = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                try action()
                let returned = DispatchTime.now().uptimeNanoseconds
                let written = editor.text
                let next = source.selectedRange()
                try await Task.sleep(for: .milliseconds(35))
                host.contentView?.layoutSubtreeIfNeeded()
                observations[name] = ["text": written, "selection": [next.location, next.length],
                    "inputMs": Double(returned - start) / 1e6,
                    "settledMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                    "netLiveMallocBytes": heap() - memory,
                    "visibleControls": views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                    "visibleViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
                if !typingBefore || name == "comment" || name == "escaped" || name == "paste" {
                    try check(written == text && next == after, "\(name): got \(written.debugDescription) at \(next)")
                }
                if !typingBefore && written != original {
                    try await undoText(original, selection: selection)
                } else if !typingBefore {
                    try check(source.undoManager?.canUndo == false, "\(name): a caret-only move unexpectedly created Undo")
                }
            }
            try await compare("openingCurly", original: "alpha beta", selection: NSRange(location: 6, length: 0),
                              text: "alpha {}beta", after: NSRange(location: 7, length: 0)) {
                try key("{", code: 33, modifiers: .shift)
            }
            try await compare("wrapUnicode", original: "a 😀中 z", selection: NSRange(location: 2, length: 3),
                              text: "a [😀中] z", after: NSRange(location: 3, length: 3)) {
                try key("[", code: 33, modifiers: [])
            }
            try await compare("closingCurly", original: "{}", selection: NSRange(location: 1, length: 0),
                              text: "{}", after: NSRange(location: 2, length: 0)) {
                try key("}", code: 30, modifiers: .shift)
            }
            try await compare("emptyBackspace", original: "a[]b", selection: NSRange(location: 2, length: 0),
                              text: "ab", after: NSRange(location: 1, length: 0)) {
                try key("\u{7f}", code: 51, modifiers: [])
            }
            try await compare("comment", original: "% a ", selection: NSRange(location: 4, length: 0),
                              text: "% a {", after: NSRange(location: 5, length: 0)) {
                try key("{", code: 33, modifiers: .shift)
            }
            try await compare("escaped", original: "x \\", selection: NSRange(location: 3, length: 0),
                              text: "x \\[", after: NSRange(location: 4, length: 0)) {
                try key("[", code: 33, modifiers: [])
            }
            try await compare("paste", original: "alpha", selection: NSRange(location: 2, length: 0),
                              text: "al{pha", after: NSRange(location: 3, length: 0)) {
                board.clearContents()
                board.setString("{", forType: .string)
                source.paste(nil)
            }
            try check(try Data(contentsOf: file) == saved, "Typing the fixture changed its original disk bytes")
            try log(["observations": observations,
                     "foregroundChanged": foreground != NSWorkspace.shared.frontmostApplication?.processIdentifier])
            return
        }

        if gutterContext {
            let first = (gutterDocument as NSString).range(of: "First source line.").location
            let second = (gutterDocument as NSString).range(of: "Second source line.").location
            let anchor = second + 8
            let active = first + 4
            let reversed = NSRange(location: active, length: anchor - active)
            let expectedLabels = ["批注到当前会话", "—", "撤销", "重做", "—", "剪切", "复制", "粘贴", "全选", "—",
                                  "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]
            editor.onAnnotateSelection = { _ in }
            host.contentView?.layoutSubtreeIfNeeded()
            let ruler = try require(source.enclosingScrollView?.verticalRulerView, "No real source line-number ruler")
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let positive = try linePoint(second + 13)
            var observations: [String: Any] = [:]

            func rulerPoint(at offset: Int) throws -> NSPoint {
                let line = try linePoint(offset)
                let row = ruler.convert(line, from: nil).y
                return ruler.convert(CGPoint(x: ruler.bounds.maxX - 10, y: row), to: nil)
            }

            func click(_ down: CGPoint, _ up: CGPoint, control: Bool) async throws -> [String: Any] {
                let initialControls = views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                let before = heap()
                buttons.removeAll(keepingCapacity: true)
                enabled.removeAll(keepingCapacity: true)
                openedAt = nil
                openingPhase = ""
                selectionAtOpening = nil
                requestedAction = "复制"
                let start = DispatchTime.now().uptimeNanoseconds
                let flags: NSEvent.ModifierFlags = control ? .control : []
                currentPhase = "press"
                app.sendEvent(try pointer(control ? .leftMouseDown : .rightMouseDown, down, in: host, modifiers: flags))
                let pressed = DispatchTime.now().uptimeNanoseconds
                let afterPress = source.selectedRange()
                currentPhase = "release"
                app.sendEvent(try pointer(control ? .leftMouseUp : .rightMouseUp, up, in: host, modifiers: flags))
                let released = DispatchTime.now().uptimeNanoseconds
                try await Task.sleep(for: .milliseconds(45))
                host.contentView?.layoutSubtreeIfNeeded()
                return ["items": buttons, "enabled": enabled, "menuPhase": openingPhase,
                        "menuStartMs": openedAt.map { Double($0 - start) / 1e6 } as Any? ?? NSNull(),
                        "pressReturnedMs": Double(pressed - start) / 1e6, "inputReturnedMs": Double(released - start) / 1e6,
                        "settledMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                        "netLiveMallocBytes": heap() - before, "controlsBefore": initialControls,
                        "visibleControls": views(editor).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                        "visibleEditorViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                        "selectionAfterPress": [afterPress.location, afterPress.length],
                        "selectionAtMenuOpening": selectionAtOpening as Any? ?? NSNull(), "selection": [source.selectedRange().location, source.selectedRange().length],
                        "copied": board.string(forType: .string) ?? ""]
            }

            func verifyMenu(_ result: [String: Any]) throws {
                try check((result["items"] as? [String]) == expectedLabels && enabled["批注到当前会话"] == true &&
                          enabled["复制"] == true && enabled["剪切"] == true && enabled["粘贴"] == true && enabled["全选"] == true &&
                          enabled["撤销"] == false && enabled["重做"] == false, "Unexpected source menu commands or enablement: \(result)")
            }

            func selectBackward() throws {
                source.setSelectedRange(NSRange(location: anchor, length: 0))
                for _ in active..<anchor { try key("\u{F702}", code: 123, modifiers: .shift) }
                try check(source.selectedRange() == reversed, "Shift+Left did not select backward from line 4 to line 3")
            }

            reset(gutterDocument, at: anchor)
            try selectBackward()
            let body = try await click(positive, positive, control: false)
            try verifyMenu(body)
            try verifyClipboard("First source line.\r\n")
            try check((body["selectionAtMenuOpening"] as? [Int]) == [active, 0] &&
                      (body["selectionAfterPress"] as? [Int]) == [active, 0] &&
                      (body["menuPhase"] as? String) == (gutterBefore ? "press" : "release"),
                      "Body selection did not resolve on press or the menu opened on the wrong phase")
            observations["bodyRight"] = body
            if !gutterBefore {
                reset(gutterDocument, at: anchor)
                try selectBackward()
                let controlBody = try await click(positive, positive, control: true)
                try verifyMenu(controlBody)
                try verifyClipboard("First source line.\r\n")
                try check((controlBody["selectionAfterPress"] as? [Int]) == [active, 0] &&
                          (controlBody["menuPhase"] as? String) == "release", "Control press in source had different phases")
                observations["bodyControl"] = controlBody
            }
            for control in [false, true] {
                for reverse in [true, false] {
                    reset(gutterDocument, at: reverse ? anchor : second + 5)
                    if reverse { try selectBackward() }
                    let start = try rulerPoint(at: reverse ? second : first)
                    let hit = host.contentView?.hitTest(host.contentView?.superview?.convert(start, from: nil) ?? start)
                    try check(hit === ruler || hit?.isDescendant(of: ruler) == true, "The secondary gesture missed the actual ruler")
                    let result = try await click(start, start, control: control)
                    if gutterBefore {
                        try check((result["items"] as? [String]) != expectedLabels && board.string(forType: .string) == "上一次" &&
                                  source.selectedRange() == (reverse ? reversed : NSRange(location: second + 5, length: 0)),
                                  "The historical gutter unexpectedly used the source menu")
                    } else {
                        try verifyMenu(result)
                        let expectedCaret = reverse ? active : second + 5
                        try check((result["selectionAfterPress"] as? [Int]) == [expectedCaret, 0] &&
                                  (result["menuPhase"] as? String) == "release", "The ruler did not resolve selection on press and open on release")
                        try verifyClipboard(reverse ? "First source line.\r\n" : "Second source line.\r\n")
                        try check(source.selectedRange() == NSRange(location: reverse ? active : second + 5, length: 0),
                                  "The gutter menu did not keep the active line of the selection or caret")
                    }
                    try check(editor.text == gutterDocument && Data(contentsOf: file) == saved, "The gutter operation edited the document or disk")
                    observations[(control ? "control" : "right") + (reverse ? "Reverse" : "Caret")] = result
                }
            }
            reset(gutterDocument, at: anchor)
            let extra = "\n% unsaved footer"
            source.insertText(extra, replacementRange: NSRange(location: gutterDocument.utf16.count, length: 0))
            source.undoManager?.removeAllActions()
            try selectBackward()
            let releaseInSource = try linePoint(first + 7)
            let crossing = try await click(rulerPoint(at: second), releaseInSource, control: true)
            if !gutterBefore {
                try verifyMenu(crossing)
                try check((crossing["selectionAfterPress"] as? [Int]) == [active, 0] &&
                          (crossing["menuPhase"] as? String) == "release", "The crossing gesture did not retain the secondary press phase")
                try verifyClipboard("First source line.\r\n")
                try check(source.selectedRange() == NSRange(location: active, length: 0), "Crossing into the selected text changed the press semantics")
            }
            try check(editor.text == gutterDocument + extra && Data(contentsOf: file) == saved, "A right click saved or changed the source draft")
            observations["crossingDraft"] = crossing
            observations["foregroundChanged"] = foreground != NSWorkspace.shared.frontmostApplication?.processIdentifier
            try log(observations)
            return
        }

        let contextDocument = "甲一文本\n乙二文本\n丙三文本"
        let contextRange = NSRange(location: 1, length: 6)
        func selectContextRange(forwards: Bool, mouse: Bool, beforeGesture: () -> Void = {}) throws {
            let start = forwards ? 1 : 7
            let end = forwards ? 7 : 1
            reset(contextDocument, at: mouse ? 0 : start)
            if mouse {
                func insertionPoint(_ offset: Int) throws -> NSPoint {
                    try point(on: NSRange(location: offset, length: 1), in: source, horizontalFraction: 0.10)
                }
                let finish = try insertionPoint(end)
                let across = try insertionPoint(forwards ? 6 : 2)
                let down = try pointer(.leftMouseDown, insertionPoint(start), in: host)
                app.postEvent(try pointer(.leftMouseUp, finish, in: host), atStart: true)
                app.postEvent(try pointer(.leftMouseDragged, finish, in: host), atStart: true)
                app.postEvent(try pointer(.leftMouseDragged, across, in: host), atStart: true)
                // NSTextView handles native drag tracking inside mouseDown even for an unordered view.
                beforeGesture()
                source.mouseDown(with: down)
            } else {
                beforeGesture()
                for _ in 0..<abs(end - start) {
                    try key(forwards ? "\u{F703}" : "\u{F702}", code: forwards ? 124 : 123, modifiers: .shift)
                }
            }
            try check(source.selectedRange() == contextRange,
                      "Unexpected \(mouse ? "mouse" : "key") selection (forwards=\(forwards)): \(source.selectedRange())")
        }

        if CommandLine.arguments.contains("--context-caret") || contextBefore {
            for mouse in [false, true] {
                for forwards in [true, false] {
                    let active = forwards && !contextBefore ? 7 : 1
                    let expected = active == 7 ? "乙二文本\r\n" : "甲一文本\r\n"
                    for action in ["复制", "剪切"] {
                        try selectContextRange(forwards: forwards, mouse: mouse)
                        let affinity = source.selectionAffinity == .upstream ? "upstream" : "downstream"
                        try await menu(action, point: linePoint(12))
                        try verifyClipboard(expected)
                        let caret = source.selectedRange()
                        if action == "复制" {
                            try check(caret == NSRange(location: active, length: 0) && editor.text == contextDocument,
                                      "Outside Copy changed the document or missed the active endpoint: \(caret)")
                        } else {
                            let expectedDraft = active == 7 ? "甲一文本\n丙三文本" : "乙二文本\n丙三文本"
                            try check(editor.text == expectedDraft && caret == NSRange(location: active == 7 ? 5 : 0, length: 0),
                                      "Outside Cut removed the wrong line or left the wrong caret: \(caret)")
                            try await undoText(contextDocument, selection: NSRange(location: active, length: 0))
                        }
                        try log(["gesture": mouse ? "mouse" : "key", "direction": forwards ? "forward" : "backward",
                                 "action": action, "affinity": affinity, "selection": [contextRange.location, contextRange.length],
                                 "caret": caret.location, "clipboard": expected, "undo": action == "剪切"])
                    }
                }
            }
            try selectContextRange(forwards: true, mouse: true)
            let selectedText = (contextDocument as NSString).substring(with: contextRange)
            try await menu("复制", point: linePoint(2))
            try verifyClipboard(selectedText, marked: false)
            try check(source.selectedRange() == contextRange && editor.text == contextDocument,
                      "Inside Copy collapsed the native selection")
            try await menu("剪切", point: linePoint(2))
            try verifyClipboard(selectedText, marked: false)
            try check(editor.text == (contextDocument as NSString).replacingCharacters(in: contextRange, with: ""),
                      "Inside Cut removed more than the selected source")
            try await undoText(contextDocument)
            try log(["case": "inside", "selection": [contextRange.location, contextRange.length],
                     "pasteboard": selectedText, "undo": true])

            reset(contextDocument, at: 0)
            let first = try point(on: NSRange(location: 0, length: 1), in: source, horizontalFraction: 0.10)
            let last = try point(on: NSRange(location: 6, length: 1), in: source, horizontalFraction: 0.90)
            source.mouseDown(with: try pointer(.leftMouseDown, first, in: host, modifiers: .option))
            source.mouseDragged(with: try pointer(.leftMouseDragged, last, in: host, modifiers: .option))
            source.mouseUp(with: try pointer(.leftMouseUp, last, in: host, modifiers: .option))
            try check(source.selectedRange().length > 0, "No nonempty primary range after native Option drag")
            let primaryBefore = source.selectedRange()
            try await menu("复制", point: linePoint(12))
            let multiCaret = contextBefore ? primaryBefore.location : NSMaxRange(primaryBefore)
            try check(source.selectedRange() == NSRange(location: multiCaret, length: 0),
                      "Outside multi-selection Copy missed original primary endpoint")
            try log(["case": "outside-option-selection", "primarySelection": [primaryBefore.location, primaryBefore.length],
                     "caret": multiCaret, "clipboard": board.string(forType: .string) ?? ""])
            if hidden {
                try check(!host.isVisible, "The unordered probe displayed its editor window")
                try log(["appActive": app.isActive, "hostVisible": host.isVisible])
            }
            return
        }

        reset(at: 7)
        let middlePoint = try linePoint(6)
        if measure {
            if measureContext {
                var before = 0
                var start: UInt64 = 0
                try selectContextRange(forwards: true, mouse: measureContextMouse) {
                    before = heap()
                    start = DispatchTime.now().uptimeNanoseconds
                }
                let selected = DispatchTime.now().uptimeNanoseconds
                let outside = try linePoint(12)
                let menuStart = DispatchTime.now().uptimeNanoseconds
                try await menu("复制", point: outside)
                let action = DispatchTime.now().uptimeNanoseconds
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
                editor.layoutSubtreeIfNeeded()
                let result: [String: Any] = [
                    "selectionMilliseconds": Double(selected - start) / 1e6,
                    "menuMilliseconds": Double((openedAt ?? menuStart) - menuStart) / 1e6,
                    "actionMilliseconds": Double(action - menuStart) / 1e6,
                    "settledMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                    "nativeNetHeapBytes": heap() - before,
                    "editorVisibleViews": views(editor).filter { !$0.isHiddenOrHasHiddenAncestor }.count,
                    "menuItems": enabled.count, "caret": source.selectedRange().location,
                    "clipboard": board.string(forType: .string) ?? "", "taggedLine": board.data(forType: marker) == Data([1])
                ]
                try log(result)
                return
            }
            if measureMulticaret {
                reset(at: 1)
                try addCaret(at: middlePoint)
            }
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try await menu("复制", point: middlePoint)
            let result: [String: Any] = [
                "menuMilliseconds": Double((openedAt ?? start) - start) / 1e6,
                "settledMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                "nativeNetHeapBytes": heap() - before, "menuItems": enabled.count,
                "canCopy": enabled["复制"] == true, "taggedLine": board.data(forType: marker) == Data([1]),
                "clipboardUTF16": board.string(forType: .string)?.utf16.count ?? 0,
                "caret": source.selectedRange().location
            ]
            try log(result)
            return
        }

        let scenarios: [(String, Int, NSRange)] = [
            ("first", 1, NSRange(location: 0, length: 6)),
            ("middle", 7, NSRange(location: 6, length: 5)),
            ("interior-empty", 11, NSRange(location: 11, length: 2)),
            ("last-unterminated", 14, NSRange(location: 13, length: 2))
        ]
        for (name, caret, line) in scenarios {
            reset(at: caret)
            let text = (original as NSString).substring(with: line)
            try key("c", code: 8, modifiers: .command)
            try verifyClipboard(text)
            try check(editor.text == original && source.selectedRange() == NSRange(location: caret, length: 0) &&
                      source.undoManager?.canUndo == false, "Copy moved the caret or edited the draft: " + name)
            reset(at: caret)
            try key("x", code: 7, modifiers: .control)
            try verifyClipboard(text)
            let cut = (original as NSString).replacingCharacters(in: line, with: "")
            try check(editor.text == cut && source.selectedRange() == NSRange(location: line.location, length: 0), "Cut removed the wrong bytes: " + name)
            try log(["case": name, "payload": text, "utf16": text.utf16.count, "cutCaret": source.selectedRange().location, "after": editor.text])
            try await undoText(original, selection: NSRange(location: caret, length: 0))
            source.undoManager?.redo()
            try check(editor.text == cut && source.selectedRange() == NSRange(location: line.location, length: 0),
                      "Redo did not restore the whole-line edit and its caret: " + name)
        }

        let finalFile = file.deletingLastPathComponent().appendingPathComponent("with-final-crlf.tex")
        let terminal = try decoded(Data(contentsOf: finalFile))
        try check(terminal == original + "\r\n", "Windows terminal-CRLF fixture differs")
        reset(terminal, at: 14)
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("丙三\r\n")
        try check(editor.text == "甲😀一\r\n乙\t二\r\n\r\n" && source.selectedRange().location == 13,
                  "Cut did not remove the terminated last line and its CRLF")
        try await undoText(terminal, selection: NSRange(location: 14, length: 0))
        reset(terminal, at: 17)
        try key("x", code: 7, modifiers: .command)
        try verifyClipboard("")
        try check(editor.text == terminal && source.selectedRange().location == 17 &&
                  source.undoManager?.canUndo == false, "Cut on the final empty line changed the document")
        try log(["case": "terminal-empty", "payload": "", "cutCaret": 17, "canUndo": false])

        reset(at: 7)
        try await menu("复制", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["复制"] == true && enabled["剪切"] == true && source.selectedRange().location == 7,
                  "Context copy was unavailable or moved the caret")
        try await menu("剪切", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == "甲😀一\r\n\r\n丙三" && source.selectedRange().location == 6,
                  "Context cut did not share the keyboard operation")
        try await undoText(original, selection: NSRange(location: 7, length: 0))

        reset(at: 7)
        editor.isEditable = false
        try await menu("剪切", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["剪切"] == true && enabled["复制"] == true && enabled["粘贴"] == false &&
            editor.text == original && source.selectedRange().location == 7 && source.undoManager?.canUndo == false,
            "Read-only source Cut either changed bytes or lost AvalonEdit's clipboard behavior")
        try log(["case": "read-only", "cutEnabled": true, "copyEnabled": true, "pasteEnabled": false,
                 "payload": "乙\t二\r\n", "keptCaret": 7, "changed": false])
        editor.isEditable = true

        for length in [0, 2] {
            reset(at: 1)
            try key("c", code: 8, modifiers: .control)
            source.setSelectedRange(NSRange(location: 7, length: length))
            try key("v", code: 9, modifiers: .command)
            try check(editor.text == "甲😀一\r\n甲😀一\r\n乙\t二\r\n\r\n丙三" &&
                source.selectedRange() == NSRange(location: 13, length: length), "Tagged Paste changed selection or replaced it: \(source.selectedRange())")
            try log(["case": "tagged-paste", "selectionStart": 13, "selectionLength": length, "after": editor.text])
            try await undoText(original, selection: NSRange(location: 7, length: length))
        }
        reset(at: 1)
        try key("c", code: 8, modifiers: .command)
        source.setSelectedRange(NSRange(location: 4, length: 2))
        try key("v", code: 9, modifiers: .command)
        try check(source.selectedRange() == NSRange(location: 4, length: 2),
                  "Tagged insertion at the end of a selection added the inserted line to that selection")
        reset("甲\n\t乙\n丙", at: 3)
        try key("c", code: 8, modifiers: .command)
        try verifyClipboard("\t乙\r\n")
        source.setSelectedRange(NSRange(location: 5, length: 0))
        try key("v", code: 9, modifiers: .control)
        try check(editor.text == "甲\n\t乙\n  乙\n丙", "Tagged Paste did not use the destination LF and expand the tab")

        reset(at: 7, selectionLength: 2)
        let plain = NSPasteboard.withUniqueName()
        defer { plain.releaseGlobally() }
        let types = source.writablePasteboardTypes
        try check(source.writeSelection(to: plain, types: types) && plain.readObjects(forClasses: [NSString.self])?.first as? String == "\t二",
                  "Existing selected copy no longer exports the actual selection")
        plain.clearContents()
        plain.setString("甲😀一\r\n", forType: .string)
        try check(source.readSelection(from: plain) && editor.text == "甲😀一\r\n乙甲😀一\r\n\r\n\r\n丙三" &&
                  source.selectedRange() == NSRange(location: 13, length: 0), "Untagged native paste no longer replaces selection")
        reset(at: 7)
        try check(source.readSelection(from: plain) && editor.text == "甲😀一\r\n乙甲😀一\r\n\t二\r\n\r\n丙三" &&
                  source.selectedRange() == NSRange(location: 13, length: 0), "Untagged native paste did not insert at the caret")
        reset(at: 1, selectionLength: 8)
        try check(source.writeSelection(to: plain, types: source.writablePasteboardTypes) &&
                  plain.readObjects(forClasses: [NSString.self])?.first as? String == "😀一\r\n乙\t二",
                  "Existing cross-line copy did not preserve its selected CRLF and tab")

        reset(at: 1)
        try addCaret(at: middlePoint)
        let primary = source.selectedRange()
        try key("c", code: 8, modifiers: .control)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == original && source.selectedRange() == primary, "Multicaret Copy moved the primary caret or edited source")
        try await menu("复制", point: middlePoint)
        try verifyClipboard("乙\t二\r\n")
        try check(enabled["复制"] == true && enabled["剪切"] == true && source.selectedRange() == primary,
                  "Multicaret document commands did not stay available at the primary caret")
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("甲😀一\r\n乙\t二\r\n", marked: false)
        try check(editor.text == "\r\n丙三" && source.selectedRange().location == 0,
                  "Multicaret Cut did not preserve the combined ranges and caret")
        try await undoText(original)
        try log(["case": "empty-multicaret", "copy": "乙\t二\r\n", "cut": "甲😀一\r\n乙\t二\r\n", "cutTagged": false])

        reset(at: 0)
        let left = try point(on: NSRange(location: 0, length: 1), in: source, horizontalFraction: 0.10)
        let right = try point(on: NSRange(location: 6, length: 1), in: source, horizontalFraction: 0.90)
        source.mouseDown(with: try pointer(.leftMouseDown, left, in: host, modifiers: .option))
        source.mouseDragged(with: try pointer(.leftMouseDragged, right, in: host, modifiers: .option))
        source.mouseUp(with: try pointer(.leftMouseUp, right, in: host, modifiers: .option))
        try check(sourceClipboardProbeRanges(source) == [NSRange(location: 0, length: 1), NSRange(location: 6, length: 1)],
                  "The probe did not select both source glyphs")
        _ = app.sendAction(#selector(NSText.copy(_:)), to: source, from: nil)
        try verifyClipboard("甲\n乙", marked: false)

        let markdown = original + "\r\n\r\n| 项目 | 数值 |\r\n| --- | --- |\r\n| 表格选择 | 四 |\r\n"
        let markdownFile = file.deletingPathExtension().appendingPathExtension("md")
        editor.openDocument(path: markdownFile.path, text: try decoded(Data(contentsOf: markdownFile)))
        source = try nativeSource()
        if editor.isPresentingMarkdown { editor.toggleMarkdownPresentation() }
        reset(at: 7)
        try key("x", code: 7, modifiers: .control)
        try verifyClipboard("乙\t二\r\n")
        try check(editor.text == "甲😀一\r\n\r\n丙三", "Markdown source Cut did not remove the same line as TeX")
        try await undoText(original, selection: NSRange(location: 7, length: 0))
        editor.toggleMarkdownPresentation()
        reset(markdown, at: 7)
        try key("c", code: 8, modifiers: .command)
        try verifyClipboard("乙\t二\r\n")
        try await until("native inline table") { views(editor).contains { $0 is MarkdownNativeTable } }
        let surface = try require(views(editor).compactMap { $0 as? AIReadingTable }.first?.textView, "Missing rendered table")
        let cell = (surface.string as NSString).range(of: "表格选择")
        let cellPoint = try point(on: cell, in: surface)
        surface.mouseDown(with: try pointer(.leftMouseDown, cellPoint, in: host))
        let field = try require(host.firstResponder as? NSTextView, "Missing local focused cell")
        try check(field !== source && field.string == "表格选择", "Did not focus local input")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        let local = try require(field.menu(for: pointer(.rightMouseDown, cellPoint, in: host)), "Local menu missing")
        try check(local.items.map(\.title) == ["剪切", "复制", "粘贴", "", "表格"] &&
                  local.items.prefix(3).allSatisfy { $0.target === field } &&
                  local.item(withTitle: "复制")?.isEnabled == false && local.item(withTitle: "剪切")?.isEnabled == false &&
                  local.item(withTitle: "表格")?.submenu?.item(withTitle: "删除列")?.target is MarkdownNativeTable,
                  "Document no-selection changes leaked into the empty local selection")
        try check(board.data(forType: marker) == Data([1]) && editor.text == markdown && (try Data(contentsOf: file)) == saved,
                  "Local actions or whole-line source commands wrote the fixture to disk")
        print("PASS AppKit source line menu, keyboard, read-only, CRLF, undo, tagged/ordinary paste, existing selections and Markdown cell isolation")
    }

    private static func checkKeyboardContext(in window: NSWindow, editor: SourceEditor, source: NSTextView,
                                             file: URL, saved: Data, before: Bool, board: NSPasteboard) async throws {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        await Task.yield()
        editor.focus()
        window.contentView?.layoutSubtreeIfNeeded()
        try check(window.firstResponder === source, "Source editor did not obtain the actual keyboard focus")
        let sourceString = gutterDocument as NSString
        let first = sourceString.range(of: "First source line.").location
        let second = sourceString.range(of: "Second source line.").location
        let leading = first + 4
        let trailing = second + 8
        let pair = NSRange(location: leading, length: trailing - leading)
        let caret = second + 5
        let expected = ["批注到当前会话", "撤销", "重做", "剪切", "复制", "粘贴", "全选",
                        "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]
        var quotes: [AISourceQuote] = []
        var marking = false
        editor.onAnnotateSelection = { quotes += $0 }
        editor.onAnnotationModeChanged = { marking = $0 }
        let originalBounds = try require(source.enclosingScrollView?.contentView.bounds, "No source viewport")

        // Observe the production popup point as well as the system menu-tracking notification.
        let popup = try require(class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))),
                                "Could not observe AppKit menu placement")
        typealias PopUp = @convention(c) (AnyObject, Selector, AnyObject?, NSPoint, AnyObject?) -> ObjCBool
        let original = method_getImplementation(popup)
        let invoke = unsafeBitCast(original, to: PopUp.self)
        let selector = method_getName(popup)
        var popupPoint: NSPoint?
        var popupInSource = false
        let hook = imp_implementationWithBlock({ menu, item, location, view in
            MainActor.assumeIsolated {
                popupPoint = location
                popupInSource = view === source
            }
            return invoke(menu, selector, item, location, view)
        } as @convention(block) (AnyObject, AnyObject?, NSPoint, AnyObject?) -> ObjCBool)
        method_setImplementation(popup, hook)
        defer { method_setImplementation(popup, original); imp_removeBlock(hook) }

        var opened: UInt64?
        var labels: [String] = []
        var enabled: [String: Bool] = [:]
        var selectionAtOpening: [Int]?
        var action: String?
        var phase = ""
        var openingPhase = ""
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                opened = DispatchTime.now().uptimeNanoseconds
                openingPhase = phase
                let items = menu.items.filter { !$0.isSeparatorItem }
                labels = items.map(\.title)
                enabled = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0.isEnabled) })
                let range = source.selectedRange()
                selectionAtOpening = [range.location, range.length]
                let request = action
                let timer = Timer(timeInterval: 0.022, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let request, let item = menu.item(withTitle: request), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        func sendKey(_ code: UInt16, _ symbol: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: symbol, charactersIgnoringModifiers: symbol, isARepeat: false, keyCode: code), "Missing source key")
            window.sendEvent(event)
        }
        func select(from: Int, to: Int) throws {
            source.setSelectedRange(NSRange(location: from, length: 0))
            for _ in 0..<abs(to - from) { try sendKey(to < from ? 123 : 124, to < from ? "\u{F702}" : "\u{F703}", .shift) }
            try check(source.selectedRange() == NSRange(location: min(from, to), length: abs(from - to)),
                      "Native arrows did not prepare the intended selection")
        }
        func rectangle(at offset: Int) -> NSRect {
            let screen = source.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            return source.convert(window.convertFromScreen(screen), from: nil)
        }
        func snapshot(_ operation: () throws -> Void) async throws -> [String: Any] {
            opened = nil; labels = []; enabled = [:]; popupPoint = nil; popupInSource = false
            selectionAtOpening = nil; openingPhase = ""
            let memory = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try operation()
            let dispatched = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(45))
            window.contentView?.layoutSubtreeIfNeeded()
            let settled = DispatchTime.now().uptimeNanoseconds
            let liveBytes = heap() - memory
            let visible = views(editor).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let range = source.selectedRange()
            return ["opened": opened != nil, "items": labels, "enabled": enabled, "phase": openingPhase,
                    "popupPointInSource": (popupInSource ? popupPoint.map { [$0.x, $0.y] } : nil) as Any? ?? NSNull(),
                    "menuStartMs": opened.map { Double($0 - start) / 1e6 } as Any? ?? NSNull(),
                    "inputReturnedMs": Double(dispatched - start) / 1e6, "settledMs": Double(settled - start) / 1e6,
                    "netLiveMallocBytes": liveBytes, "visibleControls": visible.filter { $0 is NSControl }.count,
                    "visibleEditorViews": visible.count, "menuItems": labels.count,
                    "selectionAtOpening": selectionAtOpening as Any? ?? NSNull(),
                    "selection": [range.location, range.length],
                    "copied": board.string(forType: .string) ?? "",
                    "sourceFocused": window.firstResponder === source]
        }
        func menuIsCorrect(clipboardAvailable: Bool = true, editable: Bool = true, cutAllowed: Bool = true) throws {
            try check(labels == expected && enabled["批注到当前会话"] == true && enabled["复制"] == true &&
                      enabled["全选"] == true && enabled["撤销"] == false && enabled["重做"] == false &&
                      enabled["剪切"] == cutAllowed && enabled["粘贴"] == (editable && clipboardAvailable),
                      "Wrong context actions: \(labels), \(enabled)")
        }
        let resetBoard = {
            board.clearContents()
            board.setString("上一次", forType: .string)
        }
        var evidence: [String: Any] = [:]
        let draft = "\n% unsaved footer"
        source.insertText(draft, replacementRange: NSRange(location: sourceString.length, length: 0))
        source.undoManager?.removeAllActions()
        for (name, from, to, command) in [
            ("reverseCopy", trailing, leading, "复制"),
            ("forwardCopy", leading, trailing, "复制"),
            ("caretLineCopy", caret, caret, "复制"),
            ("reverseAnnotate", trailing, leading, "批注到当前会话"),
            ("caretBeginAnnotate", caret, caret, "批注到当前会话"),
        ] {
            try select(from: from, to: to)
            resetBoard()
            action = command
            phase = "key"
            let result = try await snapshot { try sendKey(109, "\u{F70D}", .shift) }
            let currentSelection = command == "复制" && name == "caretLineCopy"
                ? NSRange(location: caret, length: 0) : NSRange(location: min(from, to), length: abs(from - to))
            try check((opened != nil) == !before && source.selectedRange() == currentSelection &&
                      window.firstResponder === source, "Keyboard menu altered the source selection or focus: \(result)")
            if before {
                try check(board.string(forType: .string) == "上一次" && quotes.isEmpty && !marking,
                          "In the baseline the missing menu ran an action")
            } else {
                try menuIsCorrect()
                try check(selectionAtOpening == [currentSelection.location, currentSelection.length] && openingPhase == "key",
                          "The menu did not retain the current range at opening")
                let expectedPosition = rectangle(at: to)
                let expectedY = source.isFlipped ? expectedPosition.maxY : expectedPosition.minY
                let point = try require(popupPoint, "No actual AppKit popup position")
                try check(popupInSource && abs(point.x - expectedPosition.minX) < 0.5 && abs(point.y - expectedY) < 0.5,
                          "Menu did not use the active selection end \(to): saw \(point), expected \(expectedPosition)")
                if name == "caretLineCopy" {
                    try check(board.string(forType: .string) == "Second source line.\r\n" &&
                              board.data(forType: marker) == Data([1]), "No caret-line copy")
                } else if command == "复制" {
                    try check(board.string(forType: .string) == sourceString.substring(with: pair) &&
                              board.data(forType: marker) == nil, "Selected Copy changed the selected source")
                } else if name == "reverseAnnotate" {
                    try check(quotes.count == 1 && quotes[0].text == sourceString.substring(with: pair) &&
                              quotes[0].offset == leading && quotes[0].startLine == 3 && quotes[0].endLine == 4,
                              "Annotation did not capture the actual reverse selection")
                    quotes.removeAll()
                } else {
                    try check(marking && quotes.isEmpty, "Caret annotation did not enter range selection")
                    editor.cancelAnnotation()
                }
            }
            evidence[name] = result
        }

        for control in [false, true] {
            try select(from: trailing, to: leading)
            resetBoard()
            action = "复制"
            let outside = try point(on: NSRange(location: second + 13, length: 1), in: source)
            let result = try await snapshot {
                let flags: NSEvent.ModifierFlags = control ? .control : []
                phase = "press"
                window.sendEvent(try pointer(control ? .leftMouseDown : .rightMouseDown, outside, in: window, modifiers: flags))
                try check(opened == nil && source.selectedRange() == NSRange(location: leading, length: 0),
                          "A secondary press did not retain the existing collapse rule")
                phase = "release"
                window.sendEvent(try pointer(control ? .leftMouseUp : .rightMouseUp, outside, in: window, modifiers: flags))
            }
            try menuIsCorrect()
            try check(openingPhase == "release" && board.string(forType: .string) == "First source line.\r\n" &&
                      board.data(forType: marker) == Data([1]), "Secondary gesture changed its existing menu route")
            evidence[control ? "control" : "right"] = result
        }

        source.setSelectedRange(NSRange(location: caret, length: 0))
        action = nil
        resetBoard()
        editor.isEditable = false
        let readOnly = try await snapshot { try sendKey(109, "\u{F70D}", .shift) }
        try check((opened != nil) == !before, "Read-only source did not follow the same context routing")
        if !before { try menuIsCorrect(editable: false) }
        evidence["readOnly"] = readOnly
        editor.isEditable = true

        try select(from: trailing, to: leading)
        editor.isEditable = false
        let readOnlySelection = try await snapshot { try sendKey(109, "\u{F70D}", .shift) }
        try check((opened != nil) == !before && source.selectedRange() == pair, "Read-only selection was not preserved")
        if !before { try menuIsCorrect(editable: false, cutAllowed: false) }
        evidence["readOnlySelection"] = readOnlySelection
        editor.isEditable = true
        board.clearContents()
        let emptyBoard = try await snapshot { try sendKey(109, "\u{F70D}", .shift) }
        if !before { try menuIsCorrect(clipboardAvailable: false) }
        evidence["emptyBoard"] = emptyBoard

        let field = NSTextField(string: "Unrelated field")
        field.frame = NSRect(x: 135, y: 34, width: 200, height: 24)
        editor.addSubview(field)
        try check(window.makeFirstResponder(field), "Could not focus the independent native field")
        let outside = try await snapshot { try sendKey(109, "\u{F70D}", .shift) }
        try check(opened == nil && (window.firstResponder as? NSTextView) === field.currentEditor(),
                  "Shift+F10 in a different native responder triggered the source menu")
        evidence["otherFocus"] = outside
        field.removeFromSuperview()
        editor.focus()

        try check(editor.text == gutterDocument + draft && (try Data(contentsOf: file)) == saved &&
                  source.enclosingScrollView?.contentView.bounds == originalBounds && !NSApp.isActive,
                  "Keyboard context changed the document, disk, viewport or foreground")
        evidence["foregroundChanged"] = front != NSWorkspace.shared.frontmostApplication?.processIdentifier
        try log(evidence)
    }

    private static func pointer(_ type: NSEvent.EventType, _ location: NSPoint, in window: NSWindow,
                                modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing AppKit mouse event")
    }

    private static func point(on range: NSRange, in view: NSTextView, horizontalFraction: CGFloat = 0.5) throws -> NSPoint {
        let manager = try require(view.layoutManager, "Missing native layout")
        let container = try require(view.textContainer, "Missing TextKit container")
        try check(range.location != NSNotFound, "Missing source character")
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
        return view.convert(NSPoint(x: box.minX + box.width * horizontalFraction + view.textContainerOrigin.x,
                                    y: box.midY + view.textContainerOrigin.y), to: nil)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func until(_ description: String, _ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("Timed out: " + description)
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }

    private static func log(_ values: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self))
    }
}
