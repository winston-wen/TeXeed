import AppKit

@MainActor enum CurrencyInput {
    private static let key = "replaceCurrencySymbols"
    static var enabled = UserDefaults.standard.bool(forKey: key) {
        didSet { UserDefaults.standard.set(enabled, forKey: key) }
    }

    static func accepts(path: String) -> Bool {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "tex", "md", "markdown": true
        default: false
        }
    }

    static func converted(_ text: String) -> String? {
        guard enabled else { return nil }
        let scalars = text.unicodeScalars
        func currency(_ scalar: Unicode.Scalar) -> Bool {
            !scalar.isASCII && scalar.properties.generalCategory == .currencySymbol
        }
        guard let first = scalars.firstIndex(where: currency) else { return nil }
        var result = String(scalars[..<first])
        for scalar in scalars[first...] {
            result.unicodeScalars.append(currency(scalar) ? "$" : scalar)
        }
        return result
    }
}

/// Convert committed typing before the editor computes its edit range and undo record.
@MainActor class CurrencyTextView: NSTextView {
    var acceptsCurrencyInput = true
    private var handlingLiteral = false
    private var lastSpaceCount = 0
    private var previousEnd = -1
    private var deletingBackward: Bool?
    var markdownInput: Bool { false }
    var completesMath: Bool { false }
    var allowsMathPair: Bool { true }

    // Use the native undo manager. Split the typing run before a single leading
    // space and on either side of a longer run, without a time cutoff.
    private func prepareTyping(_ text: String) {
        let selection = selectedRange()
        let continuous = selection.length == 0 && previousEnd == selection.location
        let spaces = text == " " ? (continuous ? lastSpaceCount + 1 : 1) : 0
        if deletingBackward != nil || spaces == 1 || (spaces == 0 && lastSpaceCount > 1) ||
            text == "\\" || text.contains(where: { $0.isNewline || $0 == "\t" }) {
            breakUndoCoalescing()
        }
        deletingBackward = nil
        lastSpaceCount = spaces
    }

    private func prepareDeletion(backward: Bool) {
        if deletingBackward != backward { breakUndoCoalescing() }
        deletingBackward = backward
        previousEnd = -1
        lastSpaceCount = 0
    }

    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText() { prepareDeletion(backward: true) }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if !hasMarkedText() { prepareDeletion(backward: false) }
        super.deleteForward(sender)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
            needsDisplay = true
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            hideCaret()
            breakUndoCoalescing()
            previousEnd = -1
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
        return ok
    }

    // TextKit supplies the actual insertion rectangle. Only the focused editor
    // owns a blinking layer. IME marked text keeps AppKit's composition caret.
    private final class Caret: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private var caret: Caret?

    private func hideCaret() {
        caret?.removeFromSuperview()
        caret = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideCaret()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResigned),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func windowResigned() { hideCaret() }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if caret != nil && (ranges.count != 1 || ranges.first?.rangeValue != selectedRange()) { hideCaret() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if hasMarkedText() {
            hideCaret()
            super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
            return
        }
        guard window?.isKeyWindow == true, window?.firstResponder === self, isEditable, selectedRange().length == 0,
              rect.height > 0 else { hideCaret(); return }
        let box = NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height)
        if let caret, caret.frame == box {
            caret.layer?.backgroundColor = insertionPointColor.cgColor
            return
        }
        if !flag { hideCaret(); return }
        let bar = caret ?? Caret(frame: box)
        if caret == nil {
            bar.wantsLayer = true
            bar.setAccessibilityElement(false)
            addSubview(bar)
            caret = bar
        }
        bar.frame = box
        bar.layer?.backgroundColor = insertionPointColor.cgColor
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.calculationMode = .discrete
        blink.values = [1, 0]
        blink.keyTimes = [0, 0.5]
        blink.duration = 0.5
        blink.repeatCount = .infinity
        bar.layer?.add(blink, forKey: "caret")
    }

    func inMarkdownMath(_ range: NSRange) -> Bool {
        MarkdownMathTyping.contains(string as NSString, range)
    }

    private func converted(_ text: String, range: NSRange) -> String? {
        if markdownInput, let mapped = MarkdownMathTyping.convert(text), inMarkdownMath(range) { return mapped }
        return acceptsCurrencyInput ? CurrencyInput.converted(text) : nil
    }

    // AppKit redoes an insertion with its caret at the end of the string.
    // At redo completion the entire native typing group has been restored.
    private final class PairCaret {
        var position: Int?
    }
    private var pendingPair: PairCaret?

    private var redoCaret: Int?

    @objc private func finishPairRedo(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: .NSUndoManagerDidRedoChange, object: notification.object)
        defer { redoCaret = nil }
        if let at = redoCaret, at <= string.utf16.count { setSelectedRange(NSRange(location: at, length: 0)) }
    }

    private func trackPair(_ pair: PairCaret) {
        undoManager?.registerUndo(withTarget: self) { editor in
            editor.undoManager?.registerUndo(withTarget: editor) { editor in
                editor.trackPair(pair)
                if let position = pair.position {
                    editor.redoCaret = position
                    NotificationCenter.default.addObserver(editor, selector: #selector(CurrencyTextView.finishPairRedo(_:)),
                        name: .NSUndoManagerDidRedoChange, object: editor.undoManager)
                }
            }
        }
    }

    private func insertMathPair(_ text: String, at range: NSRange) -> Bool {
        guard completesMath, range.length == 0, range == selectedRange(), !hasMarkedText(),
              text == "(" || text == "[" || text == "\\(" || text == "\\[",
              allowsMathPair else { return false }
        let source = string as NSString
        let at = range.location
        var start = at
        while start > 0 && source.character(at: start - 1) == 92 { start -= 1 }
        guard (at - start) % 2 == (text.count == 1 ? 1 : 0) else { return false }
        let closing = text.last == "(" ? "\\)" : "\\]"
        let exists = at + 2 <= source.length && source.substring(with: NSRange(location: at, length: 2)) == closing
        if text.count == 2 || previousEnd != at || pendingPair == nil {
            breakUndoCoalescing()
            let pair = PairCaret()
            pendingPair = pair
            trackPair(pair)
        }
        pendingPair?.position = at + text.utf16.count
        // Bypass ordinary bracket pairing. AppKit coalesces the immediately
        // preceding slash, retaining both delimiters in the same undo step.
        literal { super.insertText(exists ? text : text + closing, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        setSelectedRange(NSRange(location: at + text.utf16.count, length: 0))
        breakUndoCoalescing()
        return true
    }

    private func literal<T>(_ body: () -> T) -> T {
        let previous = handlingLiteral
        handlingLiteral = true
        defer { handlingLiteral = previous }
        return body()
    }

    final func insertLiteral(_ value: Any, replacementRange: NSRange) {
        literal { insertCommitted(value, replacementRange: replacementRange) }
    }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        guard !handlingLiteral, isEditable,
              let text = (value as? String) ?? (value as? NSAttributedString)?.string else {
            insertLiteral(value, replacementRange: replacementRange)
            return
        }
        let range = replacementRange.location != NSNotFound ? replacementRange : (hasMarkedText() ? markedRange() : selectedRange())
        guard range.location <= string.utf16.count, range.length <= string.utf16.count - range.location else { return }
        let mapped = converted(text, range: range)
        prepareTyping(mapped ?? text)
        defer { previousEnd = selectedRange().location }
        if insertMathPair(mapped ?? text, at: range) { pendingPair = nil; return }
        pendingPair = nil
        if completesMath, (mapped ?? text) == "\\", !hasMarkedText(), range.length == 0 {
            let pair = PairCaret()
            pendingPair = pair
            trackPair(pair)
        }
        insertLiteral(mapped ?? value, replacementRange: replacementRange)
    }

    func insertCommitted(_ value: Any, replacementRange: NSRange) {
        super.insertText(value, replacementRange: replacementRange)
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        hideCaret()
        literal { super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        if !handlingLiteral, isEditable, hasMarkedText() {
            let range = markedRange()
            if range.location != NSNotFound,
               let result = converted((string as NSString).substring(with: range), range: range) {
                literal { super.insertText(result, replacementRange: range) }
                return
            }
        }
        super.unmarkText()
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        literal { super.readSelection(from: board, type: type) }
    }

    override func paste(_ sender: Any?) {
        breakUndoCoalescing()
        literal { super.paste(sender) }
        breakUndoCoalescing()
    }
}

enum MarkdownMathTyping {
    private static let mapping: [Character: Character] = [
        "·":"\u{60}", "｀":"\u{60}", "￥":"$", "¥":"$", "…":"^", "—":"_",
        "【":"[", "「":"[", "】":"]", "」":"]", "『":"{", "』":"}", "、":"\\",
        "。":".", "《":"<", "》":">", "“":"\"", "”":"\"", "‘":"'", "’":"'", "　":" "
    ]

    static func convert(_ text: String) -> String? {
        guard text.utf8.contains(where: { $0 >= 128 }) else { return nil }
        var result = ""
        var skip: Character?
        for character in text {
            if character == skip { skip = nil; continue }
            skip = character == "…" || character == "—" ? character : nil
            if let replacement = mapping[character] { result.append(replacement) }
            else if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
                    (0xff01...0xff0f).contains(scalar.value) || (0xff1a...0xff20).contains(scalar.value) ||
                    (0xff3b...0xff3f).contains(scalar.value) || (0xff5b...0xff5e).contains(scalar.value) {
                result.unicodeScalars.append(UnicodeScalar(scalar.value - 0xfee0)!)
            } else { result.append(character) }
        }
        return result == text ? nil : result
    }

    // Empty and unfinished formulas do not yet have a layout node.
    static func contains(_ source: NSString, _ range: NSRange) -> Bool {
        let line = source.lineRange(for: NSRange(location: range.location, length: 0))
        guard NSMaxRange(range) <= NSMaxRange(line) else { return false }
        var i = line.location, dollars = 0, ticks = 0
        var closing: unichar = 0
        while i < range.location {
            let c = source.character(at: i)
            i += 1
            if c == 96 && closing == 0 && dollars == 0 {
                let start = i - 1
                while i < range.location && source.character(at: i) == c { i += 1 }
                if ticks == 0 { ticks = i - start } else if ticks == i - start { ticks = 0 }
            } else if ticks == 0 && c == 92 && i < range.location {
                let next = source.character(at: i)
                i += 1
                if next == closing { closing = 0 }
                else if closing == 0 && (next == 40 || next == 91) { closing = next + 1 }
            } else if ticks == 0 && closing == 0 && c == 36 {
                let count = i < range.location && source.character(at: i) == 36 ? 2 : 1
                i += count - 1
                if dollars == count { dollars = 0 }
                else if dollars == 0 { dollars = count }
            }
        }
        guard dollars == 1 else { return closing != 0 || dollars == 2 }
        let prefix = source.substring(with: NSRange(location: line.location, length: range.location - line.location))
        let tail = prefix.split(separator: "$", omittingEmptySubsequences: false).last ?? ""
        if tail.isEmpty { return true }
        let rest = NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range))
        if source.range(of: "$", range: rest).location != NSNotFound { return true }
        return tail.first?.isWhitespace == false && !tail.allSatisfy { $0.isNumber || $0 == "." || $0 == "," }
    }
}
