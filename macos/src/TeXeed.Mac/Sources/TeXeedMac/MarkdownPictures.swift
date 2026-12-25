import AppKit

/// Locations refer to the original Markdown, including escaped and nested label brackets.
struct MarkdownPicture {
    let range: NSRange
    let label: NSRange
    let standalone: Bool
    let indent: CGFloat
    var end: Int { NSMaxRange(range) }

    init?(_ range: NSRange, in source: NSString, standalone: Bool, indent: CGFloat) {
        let end = NSMaxRange(range)
        var start = range.location
        if standalone {
            start = source.range(of: "![", options: .literal, range: range).location
            guard start != NSNotFound else { return nil }
        }
        guard start + 2 < end, source.character(at: start) == 33, source.character(at: start + 1) == 91 else { return nil }
        var depth = 1, i = start + 2
        while i < end {
            let c = source.character(at: i)
            if c == 92 { i += 2; continue }
            if c == 91 { depth += 1 }
            if c == 93 { depth -= 1 }
            if depth == 0 { break }
            i += 1
        }
        guard i < end else { return nil }
        self.range = range
        self.label = NSRange(location: start + 2, length: i - start - 2)
        self.standalone = standalone
        self.indent = indent
    }
}

@MainActor final class MarkdownPictureNavigation {
    enum Action {
        case select(Int, Int)
        case remove(NSRange)
        case refresh
    }
    private(set) var pictures: [Int: MarkdownPicture] = [:]
    private var ends: [Int: Int] = [:]
    private var sourceEdge: Int?
    private var backwardEdge: Int?
    private var exited: Int?
    private var oldCaret = -1
    var isEmpty: Bool { pictures.isEmpty }

    func rebuild(_ items: [MarkdownPicture]) {
        pictures.removeAll(keepingCapacity: true)
        ends.removeAll(keepingCapacity: true)
        for item in items {
            pictures[item.range.location] = item
            ends[item.end] = item.range.location
        }
    }

    func moved(_ caret: Int) {
        guard oldCaret != caret else { return }
        let editing = caret == oldCaret + 1 && ends[caret] != nil && oldCaret > (ends[caret] ?? 0)
        let returning = exited == caret && oldCaret == caret + 1
        exited = sourceEdge == oldCaret && caret == oldCaret + 1 ? oldCaret : nil
        sourceEdge = editing || returning ? caret : nil
        backwardEdge = nil
        oldCaret = caret
    }

    func showsSource(_ image: MarkdownPicture, at caret: Int) -> Bool {
        (caret > image.range.location && caret < image.end) || (caret == image.end && sourceEdge == caret)
    }

    private func separator(_ c: unichar) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.whitespaces.contains(scalar) ||
            (CharacterSet.punctuationCharacters.contains(scalar) && !"[]()*_\\".utf16.contains(c))
    }

    private static let prefix = try! NSRegularExpression(pattern: #"^(?: {0,3}#{1,6}\s+|\s*(?:[-+*]|\d{1,9}[.)])\s+(?:\[[ xX]\]\s+)?|(?:\s*>\s*)+)"#)

    func action(key: UInt16, shift: Bool, word: Bool, anchor: Int, offset: Int, source: NSString,
                layout: MarkdownEditorLayout, view: NSTextView) -> Action? {
        let back = key == 123 || key == 126 || key == 51
        let vertical = key == 125 || key == 126
        let delete = key == 51 || key == 117
        if delete && (shift || anchor != offset) { return nil }
        func move(_ to: Int) -> Action { .select(shift ? anchor : to, to) }
        func remove(_ a: Int, _ b: Int) -> Action { .remove(NSRange(location: a, length: b - a)) }
        func row(_ i: Int) -> NSRange {
            var a = 0, b = 0
            source.getLineStart(&a, end: nil, contentsEnd: &b, for: NSRange(location: i, length: 0))
            return NSRange(location: a, length: b - a)
        }
        func adjacent(_ line: NSRange, _ before: Bool) -> NSRange? {
            var other = line
            for _ in 0..<2 {
                let index = before ? other.location - 1 : NSMaxRange(source.lineRange(for: other))
                guard index >= 0, index < source.length else { return nil }
                other = row(index)
                if other.length > 0 { return other }
            }
            return nil
        }
        func prose(_ line: NSRange) -> Bool {
            line.length > 0 && !layout.blocks.contains { NSIntersectionRange($0.range, line).length > 0 }
        }
        let line = row(offset)
        if vertical || offset == (back ? line.location : NSMaxRange(line)) {
            if let other = adjacent(line, back) {
                if shift && !vertical && pictures[line.location]?.standalone == true && anchor != offset &&
                    anchor >= other.location && anchor <= NSMaxRange(other) { return move(anchor) }
                if let picture = pictures[other.location], picture.standalone, prose(line) {
                    let edge = back ? picture.end : picture.range.location
                    if delete {
                        if word && !back {
                            var end = picture.end
                            if let tail = adjacent(other, false) {
                                if pictures[tail.location]?.standalone == true { end = tail.location }
                                else if !layout.blocks.contains(where: { [.code, .table, .math].contains($0.kind) && NSIntersectionRange($0.range, tail).length > 0 }) {
                                    let match = Self.prefix.firstMatch(in: source as String, options: [.withTransparentBounds], range: tail)
                                    end = tail.location + (match?.range.length ?? 0)
                                }
                            }
                            return remove(offset, end)
                        }
                        return remove(min(edge, offset), max(edge, offset))
                    }
                    if vertical {
                        guard let manager = view.layoutManager, let container = view.textContainer else { return nil }
                        let glyph = manager.glyphIndexForCharacter(at: min(offset, source.length - 1))
                        var fragment = NSRange()
                        let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragment)
                        let chars = manager.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
                        guard back ? chars.location <= line.location : NSMaxRange(chars) >= NSMaxRange(line) else { return nil }
                        if shift {
                            guard let tail = adjacent(other, back), prose(tail) else { return nil }
                            if anchor >= tail.location && anchor <= NSMaxRange(tail) { return move(anchor) }
                            let target = manager.glyphIndexForCharacter(at: back ? NSMaxRange(tail) - 1 : tail.location)
                            let y = manager.lineFragmentRect(forGlyphAt: target, effectiveRange: nil).midY
                            let x = offset == source.length ? manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX
                                : rect.minX + manager.location(forGlyphAt: glyph).x
                            let pos = manager.characterIndex(for: NSPoint(x: x, y: y), in: container, fractionOfDistanceBetweenInsertionPoints: nil)
                            return move(max(tail.location, min(pos, NSMaxRange(tail))))
                        }
                    }
                    if shift { return move(edge) }
                    return .select(picture.label.location, NSMaxRange(picture.label))
                }
                if word && !back && !shift && !delete && anchor < offset && pictures.values.contains(where: {
                    $0.range.location >= anchor && $0.end <= offset
                }) { return move(other.location) }
            }
        }
        guard !vertical else { return nil }
        if anchor != offset && !shift {
            if !word && pictures.values.contains(where: { $0.range.location >= min(offset, anchor) && $0.end <= max(offset, anchor) }) {
                return move(back ? min(anchor, offset) : max(anchor, offset))
            }
            return nil
        }
        if sourceEdge == offset && !back && !delete && !shift {
            sourceEdge = nil
            return .refresh
        }
        if backwardEdge == offset && offset == anchor && !delete {
            if !shift { backwardEdge = nil }
            return .refresh
        }
        if back {
            var edge = offset
            if word && shift && anchor < offset {
                while edge > anchor && ends[edge] == nil && separator(source.character(at: edge - 1)) { edge -= 1 }
            }
            guard let start = ends[edge], pictures[start]?.standalone == false else { return nil }
            if delete && !word { return remove(offset - 1, offset) }
            if shift && anchor < offset {
                var target = start
                if word {
                    var i = start
                    while i > anchor {
                        if let prior = ends[i], prior >= anchor { target = prior; i = prior }
                        else if separator(source.character(at: i - 1)) { i -= 1 }
                        else { break }
                    }
                }
                return move(max(anchor, target))
            }
            guard offset == anchor else { return nil }
            if word && !delete && !shift { return move(offset - 1) }
            if sourceEdge == offset { return nil }
            if shift { backwardEdge = offset } else { sourceEdge = offset }
            return .refresh
        }
        guard let picture = pictures[offset], !picture.standalone else { return nil }
        if delete && !word { return remove(offset, offset + 1) }
        var end = picture.end
        if word {
            while end < NSMaxRange(line) {
                if let next = pictures[end] { end = next.end }
                else if separator(source.character(at: end)) && !layout.inlines.contains(where: { $0.start == end }) { end += 1 }
                else { break }
            }
        }
        if delete { return remove(offset, end) }
        return move(anchor > offset ? min(anchor, end) : end)
    }
}
