import AppKit

extension NSAttributedString.Key {
    static let texeedAnswerQuotes = Self("TeXeed.AIAnswerQuotes")
    static let texeedQuoteBaseline = Self("TeXeed.AIQuoteBaseline")
    static let texeedQuoteBreak = Self("TeXeed.AIQuoteBreak")
    static let texeedQuoteExitGap = Self("TeXeed.AIQuoteExitGap")
}

@MainActor
final class AIReadingQuote: NSObject {
    static let ruleWidth: CGFloat = 3
    static let levelIndent: CGFloat = ruleWidth + 14
    static let topPadding: CGFloat = 2
    // The final Paragraph still owns its 10-DIP bottom margin inside the Section.
    static let bottomPadding: CGFloat = 2 + AIReadingTypography.paragraphGap
    nonisolated static let proseBaseline: CGFloat = 22.177

    let range: NSRange
    let level: Int
    let left: CGFloat
    let color: NSColor
    var enclosingTop: CGFloat = 0
    var enclosingBottom: CGFloat = 0

    private init(range: NSRange, level: Int, baseLeading: CGFloat, color: NSColor) {
        self.range = range
        self.level = level
        left = baseLeading + CGFloat(level - 1) * Self.levelIndent
        self.color = color
    }

    static func install(_ projected: [(range: NSRange, level: Int, listLeading: CGFloat)], into content: NSMutableAttributedString,
                        baseLeading: CGFloat, color: NSColor) -> Bool {
        guard !projected.isEmpty else { return false }
        let text = content.mutableString
        func line(_ position: Int) -> NSRange { text.lineRange(for: NSRange(location: position, length: 1)) }
        func blank(_ range: NSRange) -> Bool {
            text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: [], range: range).location == NSNotFound
        }
        let rules: [AIReadingQuote] = projected.compactMap { projection in
            guard projection.range.length > 0, NSMaxRange(projection.range) <= text.length else { return nil }
            var first = line(projection.range.location)
            var last = line(NSMaxRange(projection.range) - 1)
            while first.location < last.location && blank(first) { first = line(NSMaxRange(first)) }
            while last.location > first.location && blank(last) { last = line(last.location - 1) }
            guard !blank(first) else { return nil }
            return .init(range: NSUnionRange(first, last), level: projection.level, baseLeading: baseLeading + projection.listLeading, color: color)
        }
        guard !rules.isEmpty else { return false }
        for sharing in Dictionary(grouping: rules, by: { $0.range.location }).values {
            for (index, quote) in sharing.sorted(by: { $0.level < $1.level }).enumerated() {
                quote.enclosingTop = CGFloat(index) * Self.topPadding
            }
        }
        for sharing in Dictionary(grouping: rules, by: { NSMaxRange($0.range) }).values {
            for (index, quote) in sharing.sorted(by: { $0.level < $1.level }).enumerated() {
                quote.enclosingBottom = CGFloat(index) * Self.bottomPadding
            }
        }
        let edges = rules.flatMap { quote in
            [(offset: quote.range.location, opening: true, quote: quote),
             (offset: NSMaxRange(quote.range), opening: false, quote: quote)]
        }.sorted {
            if $0.offset != $1.offset { return $0.offset < $1.offset }
            if $0.opening != $1.opening { return !$0.opening }
            return $0.quote.level < $1.quote.level
        }
        var active: [AIReadingQuote] = []
        var cursor = edges[0].offset
        for edge in edges {
            if !active.isEmpty && edge.offset > cursor {
                content.addAttribute(.texeedAnswerQuotes, value: active, range: NSRange(location: cursor, length: edge.offset - cursor))
            }
            cursor = edge.offset
            if edge.opening { active.append(edge.quote) }
            else { active.removeAll { $0 === edge.quote } }
        }
        return true
    }

    static func draw(visible: NSRange, local: NSRect, storage: NSTextStorage,
                     layout: NSLayoutManager, origin: NSPoint) {
        var painted = Set<ObjectIdentifier>()
        storage.enumerateAttribute(.texeedAnswerQuotes, in: visible) { raw, _, _ in
            guard let stack = raw as? [AIReadingQuote] else { return }
            for quote in stack where painted.insert(ObjectIdentifier(quote)).inserted {
                let first = layout.glyphIndexForCharacter(at: quote.range.location)
                let top = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil, withoutAdditionalLayout: true)
                    .minY + quote.enclosingTop
                let lastCharacter = NSMaxRange(quote.range) - 1
                let bottom: CGFloat
                if lastCharacter < layout.firstUnlaidCharacterIndex() {
                    let last = layout.glyphIndexForCharacter(at: lastCharacter)
                    let frame = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil, withoutAdditionalLayout: true)
                    let exit = storage.attribute(.texeedQuoteExitGap, at: lastCharacter, effectiveRange: nil) as? CGFloat ?? 0
                    bottom = frame.maxY - quote.enclosingBottom - exit
                } else {
                    // Painting a visible slice must not force layout to the end of a long quote.
                    bottom = local.maxY
                }
                guard bottom > top else { continue }
                quote.color.setFill()
                NSRect(x: origin.x + quote.left, y: origin.y + top, width: ruleWidth, height: bottom - top).fill()
            }
        }
    }
}
