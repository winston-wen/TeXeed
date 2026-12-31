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
            breakUndoCoalescing()
            previousEnd = -1
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
        return ok
    }

    // Route just this printable key directly. Leaving the formula, moving focus
    // or switching tabs needs no global input source or conversion-state change.
    override func keyDown(with event: NSEvent) {
        if markdownInput, isEditable, window?.firstResponder === self, !hasMarkedText(),
           event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]),
           let text = event.characters, text.utf8.count == 1, let byte = text.utf8.first,
           (32...126).contains(byte), inMarkdownMath(selectedRange()) {
            insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        super.keyDown(with: event)
    }

    func inMarkdownMath(_ range: NSRange) -> Bool {
        MarkdownMathTyping.contains(textStorage?.mutableString ?? (string as NSString), range)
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
        guard range.location > 0, range.location <= source.length, range.length <= source.length - range.location else { return false }
        let line = source.lineRange(for: NSRange(location: range.location, length: 0))
        let limit = NSMaxRange(line)
        guard NSMaxRange(range) <= limit else { return false }
        var i = line.location
        while i < range.location {
            let c = source.character(at: i)
            if c == 96 {
                let start = i
                repeat { i += 1 } while i < limit && source.character(at: i) == 96
                let width = i - start
                while i < limit {
                    if source.character(at: i) != 96 { i += 1; continue }
                    let close = i
                    repeat { i += 1 } while i < limit && source.character(at: i) == 96
                    if i - close == width { break }
                }
                continue
            }
            let next = i + 1 < limit ? source.character(at: i + 1) : 0
            let width: Int
            let last: unichar
            if c == 36 {
                width = next == 36 ? 2 : 1
                last = c
            } else if c == 92 && (next == 40 || next == 91) {
                width = 2
                last = next + 1
            } else {
                i += c == 92 ? 2 : 1
                continue
            }
            let body = i + width
            var j = body
            while j < limit {
                let ch = source.character(at: j)
                if ch == c && (width == 1 || (j + 1 < limit && source.character(at: j + 1) == last)) { break }
                j += ch == 92 && j + 1 < limit ? 2 : 1
            }
            if range.location < body { return c == 36 && range.length == 0 && j == limit }
            if range.location <= j {
                if NSMaxRange(range) > j { return false }
                if width == 1 && j == limit && body < limit,
                   let first = UnicodeScalar(source.character(at: body)), CharacterSet.whitespaces.contains(first) { return false }
                return true
            }
            i = j + width
        }
        return false
    }
}
