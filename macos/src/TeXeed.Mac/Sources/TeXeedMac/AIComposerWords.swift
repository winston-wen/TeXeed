import Foundation

/// The Windows composer stops at the start of each run, after its predecessor's spaces.
/// Walk only the neighbouring run. Keep TextKit offsets in UTF-16 and never split a grapheme.
enum AIComposerWords {
    private enum Kind { case space, newline, tab, han, hiragana, katakana, punctuation, text }

    static func destination(in text: NSString, from offset: Int, backward: Bool, includeCurrent: Bool) -> Int {
        var position = offset
        if includeCurrent && boundary(in: text, at: position) { return position }
        repeat {
            if backward {
                guard position > 0 else { return 0 }
                position = text.rangeOfComposedCharacterSequence(at: position - 1).location
            } else {
                guard position < text.length else { return text.length }
                position = NSMaxRange(text.rangeOfComposedCharacterSequence(at: position))
            }
        } while !boundary(in: text, at: position)
        return position
    }

    private static func boundary(in text: NSString, at position: Int) -> Bool {
        guard position > 0, position < text.length else { return true }
        let right = kind(in: text, at: position)
        if right == .space { return false }
        if right == .newline || right == .han { return true }
        let left = text.rangeOfComposedCharacterSequence(at: position - 1).location
        return kind(in: text, at: left) != right
    }

    private static func kind(in text: NSString, at index: Int) -> Kind {
        let code = text.character(at: index)
        switch code {
        case 9: return .tab
        case 10, 13, 0x2028, 0x2029: return .newline
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF: return .han
        case 0x3041...0x309F: return .hiragana
        case 0x30A0...0x30FF, 0xFF66...0xFF9F: return .katakana
        case 0x27, 0x2019:
            if index > 0, index + 1 < text.length,
               let before = UnicodeScalar(text.character(at: index - 1)),
               let after = UnicodeScalar(text.character(at: index + 1)),
               CharacterSet.alphanumerics.contains(before), CharacterSet.alphanumerics.contains(after) {
                return .text
            }
            return .punctuation
        default:
            guard let scalar = UnicodeScalar(code) else { return .text }
            if CharacterSet.whitespaces.contains(scalar) { return .space }
            if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
                return .punctuation
            }
            return .text
        }
    }
}
