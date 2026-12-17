import Foundation

extension MarkdownCodeLayout.Frame {
    /// The newline separating the final code line from the closing marker belongs to the fence.
    func content(in source: NSString) -> NSRange {
        guard count > 2 else {
            var end = 0
            source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: row(0), length: 0))
            return NSRange(location: end, length: 0)
        }
        var end = 0
        source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: row(count - 2), length: 0))
        return NSRange(location: row(1), length: end - row(1))
    }

    var supportsCodeIndentation: Bool {
        guard let language else { return false }
        return ["c", "cpp", "c++", "cs", "c#", "csharp", "java", "js", "javascript", "ts", "typescript"].contains(language)
    }

    func safeToIndent(_ source: NSString, body: NSRange) -> Bool {
        guard supportsCodeIndentation, body.length > 0 else { return false }
        // Whitespace inside multiline literals and continued lines can be significant.
        return !["\u{60}", "\"\"\"", "@\"", "@$\"", "R\"", "\\\n", "\\\r"].contains {
            source.range(of: $0, options: .literal, range: body).location != NSNotFound
        }
    }

    struct CodeEdit {
        let range: NSRange
        let text: String
        let selection: NSRange
    }

    /// Walk preceding scopes for context but replace only leading whitespace on the requested lines.
    func indent(_ source: NSString, selection: NSRange, selectedOnly: Bool) -> CodeEdit? {
        let body = content(in: source)
        let target = selectedOnly ? NSIntersectionRange(body, selection) : body
        guard target.length > 0, let syntax, safeToIndent(source, body: body) else { return nil }
        let start = source.lineRange(for: NSRange(location: target.location, length: 0)).location
        var end = 0
        source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: NSMaxRange(target) - 1, length: 0))
        let opening = source.lineRange(for: NSRange(location: range.location, length: 0))
        let lead = source.substring(with: NSRange(location: opening.location, length: range.location - opening.location))
        let prefix = String(lead.map { $0 == ">" || $0 == "\t" ? $0 : " " }) as NSString
        let tokens = syntax.scan(source.substring(with: NSRange(location: body.location, length: end - body.location)))
        var token = 0
        var depth = 0, continuation = 0
        var cases = Set<Int>()
        var left = selection.location, right = NSMaxRange(selection)
        var replacement = ""
        var copied = start
        var changed = false
        for line in 1..<(count - 1) {
            let offset = row(line)
            if offset >= end { break }
            var limit = 0
            source.getLineStart(nil, end: nil, contentsEnd: &limit, for: NSRange(location: offset, length: 0))
            var base = offset
            if prefix.length > 0 {
                // Do not consume quotation markers or the indentation required by an enclosing list.
                if source.range(of: prefix as String, options: [.anchored, .literal],
                                range: NSRange(location: offset, length: limit - offset)).location == offset {
                    base += prefix.length
                } else if lead.contains(">") && limit > offset { return nil }
            }
            var first = base
            while first < limit && [9, 32].contains(source.character(at: first)) { first += 1 }
            if first >= limit { continue }
            let leading = source.character(at: first)
            let label = ["case ", "case\t", "default:"].contains {
                source.range(of: $0, options: [.anchored, .literal], range: NSRange(location: first, length: limit - first)).location == first
            }
            if leading == 125 || label { cases.remove(depth) }
            let extra = continuation > 0 && leading != 41 && leading != 93 ? 1 : 0
            let levels = max(0, depth - (leading == 125 ? 1 : 0)) + cases.count + extra
            if offset >= start {
                let indent = String(repeating: " ", count: levels * 4)
                let old = NSRange(location: base, length: first - base)
                if source.substring(with: old) != indent {
                    replacement += source.substring(with: NSRange(location: copied, length: base - copied)) + indent
                    copied = first
                    changed = true
                    func shift(_ position: Int, leftEdge: Bool) -> Int {
                        guard position >= base, !(leftEdge && position == base) else { return 0 }
                        return indent.utf16.count - min(old.length, position - base)
                    }
                    left += shift(selection.location, leftEdge: selection.length > 0)
                    right += shift(NSMaxRange(selection), leftEdge: false)
                }
            }
            if label { cases.insert(depth) }
            while token < tokens.count {
                let run = tokens[token]
                let index = run.range.location + body.location
                if index >= limit { break }
                token += 1
                guard run.kind == .brace, index >= first else { continue }
                switch source.character(at: index) {
                case 123: depth += 1
                case 125: cases.remove(depth); depth = max(0, depth - 1)
                case 40, 91: continuation += 1
                case 41, 93: continuation = max(0, continuation - 1)
                default: break
                }
            }
        }
        guard changed else { return nil }
        replacement += source.substring(with: NSRange(location: copied, length: end - copied))
        return CodeEdit(range: NSRange(location: start, length: end - start), text: replacement,
                        selection: NSRange(location: left, length: max(0, right - left)))
    }
}
