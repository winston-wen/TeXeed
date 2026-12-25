import Foundation

/// Windows stores offsets in its FlowDocument and in its copied display text. Neither
/// offset identifies a range in the shared Markdown after columns or controls reflow.
struct AILegacyReadingAnchor {
    private struct Edit {
        let source: NSRange
        let text: String
    }

    private struct Span {
        let source: NSRange
        let projected: NSRange
        let atomic: Bool

        func raw(_ range: NSRange) -> NSRange {
            if atomic { return source }
            return NSRange(location: source.location + range.location - projected.location, length: range.length)
        }
    }

    private struct Projection {
        let text: NSString
        let spans: [Span]

        func sourceRange(for range: NSRange) -> NSRange? {
            guard let first = spans.first(where: { NSLocationInRange(range.location, $0.projected) }),
                  let last = spans.last(where: { NSLocationInRange(NSMaxRange(range) - 1, $0.projected) }) else { return nil }
            return NSUnionRange(first.raw(NSIntersectionRange(first.projected, range)),
                                last.raw(NSIntersectionRange(last.projected, range)))
        }
    }

    private let segment: AIAnswerSegment
    private let raw: NSString
    private var projection: Projection?

    init(_ segment: AIAnswerSegment) {
        self.segment = segment
        raw = segment.text as NSString
    }

    mutating func range(_ anchor: AIAnswerAnchor, context: (String?, String?)? = nil) -> NSRange? {
        let quote = anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = context?.0 ?? anchor.previewBefore
        let after = context?.1 ?? anchor.previewAfter
        guard !quote.isEmpty else { return nil }
        if anchor.previewKind == "formula" || quote.hasPrefix("$") || quote.hasPrefix("\\[") || quote.hasPrefix("\\(") {
            let candidates = (segment.presentation?.formulas ?? []).filter { formula in
                guard formula.reference == nil else { return false }
                let marker = formula.display ? "$$" : "$"
                let normalized = Self.normalizeFormula(quote)
                let formatted = [marker + formula.copyTex + marker, marker + formula.source + marker,
                                 (formula.display ? "\\[" : "\\(") + formula.copyTex + (formula.display ? "\\]" : "\\)")]
                if formatted.contains(where: { Self.normalizeFormula($0) == normalized }) { return true }
                if formula.display, let number = formula.number,
                   Self.normalizeFormula("$$" + formula.copyTex + "\\tag{" + number + "}$$") == normalized { return true }
                guard anchor.previewKind == "formula", let captured = anchor.previewSource else { return false }
                return (anchor.previewNumber == nil || anchor.previewNumber == formula.number) &&
                    [formula.source, formula.copyTex].contains { Self.normalizeFormula($0) == Self.normalizeFormula(captured) }
            }
            if candidates.count == 1 { return candidates[0].range }
            if anchor.previewKind == "formula" || candidates.count > 1 { return nil }
        }
        if let exact = AIBookmarkFlagGeometry.quoteRange(quote, in: raw, preferred: nil, before: before, after: after) {
            return exact
        }
        if projection == nil { projection = makeProjection() }
        guard let projection,
              let match = AIBookmarkFlagGeometry.quoteRange(quote, in: projection.text, preferred: nil, before: before, after: after)
        else { return nil }
        return projection.sourceRange(for: match)
    }

    private func makeProjection() -> Projection {
        let presentation = segment.presentation
        var edits: [Edit] = (presentation?.textHidden ?? []).map { Edit(source: $0.range, text: "") }
        edits += (presentation?.links ?? []).filter { $0.imageAlternative == nil && NSMaxRange($0.label) <= raw.length }
            .map { Edit(source: $0.range, text: raw.substring(with: $0.label)) }
        edits += (presentation?.formulas ?? []).compactMap { formula in
            guard formula.reference != nil, let number = formula.number else { return nil }
            return Edit(source: formula.range, text: formula.parenthesize == true ? "(" + number + ")" : number)
        }
        edits.sort { (left, right) in
            if left.source.location != right.source.location { return left.source.location < right.source.location }
            if left.text.isEmpty != right.text.isEmpty { return !left.text.isEmpty }
            return left.source.length > right.source.length
        }
        let result = NSMutableString()
        var cursor = 0
        var spans: [Span] = []
        func append(_ text: String, source: NSRange, atomic: Bool) {
            let length = text.utf16.count
            guard length > 0 else { return }
            spans.append(Span(source: source, projected: NSRange(location: result.length, length: length), atomic: atomic))
            result.append(text)
        }
        for edit in edits {
            let next = edit.source
            guard cursor <= next.location, next.length > 0, NSMaxRange(next) <= raw.length else { continue }
            if next.location > cursor {
                let intact = NSRange(location: cursor, length: next.location - cursor)
                append(raw.substring(with: intact), source: intact, atomic: false)
            }
            append(edit.text, source: next, atomic: true)
            cursor = NSMaxRange(next)
        }
        if cursor < raw.length {
            let tail = NSRange(location: cursor, length: raw.length - cursor)
            append(raw.substring(with: tail), source: tail, atomic: false)
        }
        return Projection(text: result, spans: spans)
    }

    private static func normalizeFormula(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }
}
