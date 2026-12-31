import AppKit

@MainActor private final class MarkdownInput: CurrencyTextView {
    override var markdownInput: Bool { true }
    override var completesMath: Bool { true }
    let history = UndoManager()
    override var undoManager: UndoManager? { history }
}

@main @MainActor enum Typing {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let view = MarkdownInput(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        view.isRichText = false
        view.allowsUndo = true
        func input(_ text: String) {
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        func check(_ text: String, _ caret: Int? = nil) {
            guard view.string == text, caret == nil || view.selectedRange().location == caret else {
                fputs("Expected \(text) at \(String(describing: caret)), got \(view.string) \(view.selectedRange())\n", stderr)
                exit(1)
            }
        }
        for (open, close) in [("(", ")"), ("[", "]")] {
            view.string = ""
            view.history.removeAllActions()
            input("\\")
            input(open)
            check("\\" + open + "\\" + close, 2)
            view.history.undo()
            check("", 0)
            view.history.redo()
            check("\\" + open + "\\" + close, 2)
            input("（甲，乙）……——")
            check("\\" + open + "(甲,乙)^_\\" + close)
        }
        for (source, caret, expected) in [("$x$", 2, "$x,$"), ("$$", 1, "$,$"), ("正文", 2, "正文，"),
            ("\u{60}$x$\u{60}", 3, "\u{60}$x，$\u{60}"), ("\\$5", 3, "\\$5，"), ("$100", 4, "$100,"), ("$ 100", 5, "$ 100，")] {
            view.string = source
            view.setSelectedRange(NSRange(location: caret, length: 0))
            input("，")
            check(expected)
        }
        view.string = ""
        view.history.removeAllActions()
        for key in ["甲", "乙", " ", "丙", "丁", " ", " ", "戊"] { input(key) }
        for expected in ["甲乙 丙丁  ", "甲乙 丙丁", "甲乙", ""] {
            view.history.undo()
            check(expected)
        }
        print("PASS native typing, paired math, undo/redo, space groups and punctuation")
    }
}
