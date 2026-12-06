import Foundation

struct AIReadingClipboard {
    private(set) var text = ""
    private var followsInlineMath = false
    private var followsDisplayMath = false

    mutating func appendText(_ value: String) {
        guard !value.isEmpty else { return }
        var value = Self.lineBreaks(value)[...]
        if followsDisplayMath && value.first == "\n" { value = value.dropFirst() }
        followsDisplayMath = false
        if followsInlineMath { value = value.drop(while: Self.isHorizontalSpace) }
        guard !value.isEmpty else { return }
        text.append(contentsOf: value)
        followsInlineMath = false
    }

    mutating func appendMath(_ tex: String, display: Bool) {
        while text.last.map(Self.isHorizontalSpace) == true { text.removeLast() }
        let tex = Self.lineBreaks(tex).trimmingCharacters(in: .whitespacesAndNewlines)
        if display {
            if !text.isEmpty && text.last != "\n" { text += "\n" }
            text += "$$\n" + tex + "$$\n"
        } else {
            text += " $" + tex + "$ "
        }
        followsInlineMath = !display
        followsDisplayMath = display
    }

    mutating func endParagraph() {
        if !text.isEmpty && text.last != "\n" { text += "\n" }
        followsInlineMath = false
        followsDisplayMath = false
    }

    private static func lineBreaks(_ value: String) -> String {
        guard value.utf8.contains(13) else { return value }
        return value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func isHorizontalSpace(_ character: Character) -> Bool { character == " " || character == "\t" }
}
