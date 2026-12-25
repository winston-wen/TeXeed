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
        if !handlingLiteral, acceptsCurrencyInput, isEditable, CurrencyInput.enabled,
           let text = (value as? String) ?? (value as? NSAttributedString)?.string,
           let replacement = CurrencyInput.converted(text) {
            insertLiteral(replacement, replacementRange: replacementRange)
        } else {
            insertLiteral(value, replacementRange: replacementRange)
        }
    }

    func insertCommitted(_ value: Any, replacementRange: NSRange) {
        super.insertText(value, replacementRange: replacementRange)
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        literal { super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        if !handlingLiteral, acceptsCurrencyInput, isEditable, CurrencyInput.enabled, hasMarkedText() {
            let range = markedRange()
            if range.location != NSNotFound,
               let result = CurrencyInput.converted((string as NSString).substring(with: range)) {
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
        literal { super.paste(sender) }
    }
}
