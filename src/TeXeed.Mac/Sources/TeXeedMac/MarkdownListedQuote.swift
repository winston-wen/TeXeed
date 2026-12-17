import Foundation

/// Source columns and visible columns differ for numbered items and lazy continuations.
struct MarkdownListedQuote {
    let start: Int
    let prefix: String
    let continuation: String
    let depth: Int
    let listed: Int
    let lists: Int
    let marker: String?
    var range: NSRange { NSRange(location: start, length: prefix.utf16.count) }
    var outer: Int { depth - listed }
    var listEdge: CGFloat { CGFloat(lists) * 36 + (outer > 0 ? 67.5 + CGFloat(outer - 1) * 17.1 : 0) }
    var indent: CGFloat { listEdge + CGFloat(listed) * 21.24 }

    // Consume list markers only through the last enclosing quote. A child
    // list following it retains its own marker and keyboard operations.
    static func read(_ text: String, start: Int, depth: Int = 0, listed: Int = 0,
                     lists: Int = 0, inherited: String? = nil) -> Self? {
        let bytes = text.utf8
        var i = bytes.startIndex, end = i
        var count = 0, inList = 0, items = 0
        var follow = "", marker: String?
        func take(_ matches: (UInt8) -> Bool) -> Bool {
            guard i < bytes.endIndex, matches(bytes[i]) else { return false }
            bytes.formIndex(after: &i)
            return true
        }
        func space() -> Bool { take { $0 == 32 || $0 == 9 } }
        while i < bytes.endIndex, depth == 0 || count < depth {
            let origin = i
            while space() {}
            if take({ $0 == 62 }) {
                _ = space()
                count += 1
                if items > 0 { inList += 1 }
                end = i
                follow += String(decoding: bytes[origin..<i], as: UTF8.self)
            } else {
                let number = i
                let label: String
                if take({ $0 == 45 || $0 == 43 || $0 == 42 }) {
                    label = "•"
                } else {
                    for _ in 0..<9 { if !take({ (48...57).contains($0) }) { break } }
                    let limit = i
                    guard number != limit, take({ $0 == 46 || $0 == 41 }) else { break }
                    label = String(decoding: bytes[number..<limit], as: UTF8.self) + "."
                }
                guard space() else { break }
                items += 1
                marker = label
                follow += String(repeating: " ", count: bytes.distance(from: origin, to: i))
            }
        }
        guard listed > 0 || inList > 0 else { return nil }
        if count < depth {
            if end == bytes.startIndex { end = bytes.drop(while: { $0 == 32 || $0 == 9 }).startIndex }
            follow = inherited ?? (follow + String(repeating: "> ", count: depth - count))
        }
        if follow.hasSuffix(">") { follow += " " }
        return Self(start: start, prefix: String(decoding: bytes[..<end], as: UTF8.self), continuation: follow, depth: max(count, depth),
                    listed: max(inList, listed), lists: max(items, lists), marker: marker)
    }

    static func rows(_ blocks: [MarkdownEditorLayout.Block], source: NSString) -> [Int: Self] {
        guard blocks.contains(where: { $0.kind == .quote && $0.level > 0 }) else { return [:] }
        var result = [Int: Self]()
        // Walk each covered line once, using the innermost active quote.
        let quotes = blocks.filter { $0.kind == .quote }
        var stack = [MarkdownEditorLayout.Block]()
        var cursor = 0, position = 0
        var inherited: String?
        while cursor < quotes.count || !stack.isEmpty {
            while let last = stack.last, NSMaxRange(last.range) <= position {
                stack.removeLast()
                inherited = nil
            }
            if stack.last?.level ?? 0 == 0 {
                guard cursor < quotes.count else { break }
                position = quotes[cursor].start
                while let last = stack.last, NSMaxRange(last.range) <= position { stack.removeLast() }
            }
            guard position < source.length else { break }
            var start = 0, end = 0, next = 0
            source.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: position, length: 0))
            while cursor < quotes.count, quotes[cursor].start < next {
                stack.append(quotes[cursor])
                inherited = nil
                cursor += 1
            }
            position = next
            guard let current = stack.last, current.level > 0 else { continue }
            let listed = stack.reversed().prefix { $0.level > 0 }.count
            let text = source.substring(with: NSRange(location: start, length: end - start))
            if let quote = read(text, start: start, depth: stack.count, listed: listed, lists: current.level, inherited: inherited) {
                result[start] = quote
                inherited = quote.continuation
            }
        }
        return result
    }
}
