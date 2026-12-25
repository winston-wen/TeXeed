import AppKit

enum AIBookmarkFlagGeometry {
    private static let icon: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 1))
        for point in [CGPoint(x: 9, y: 1), CGPoint(x: 9, y: 13),
                      CGPoint(x: 5, y: 10), CGPoint(x: 1, y: 13)] {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }()

    static func origin(textLeading: CGFloat, glyphTop: CGFloat, besideOrdinal: Bool) -> CGPoint {
        CGPoint(x: max(0, textLeading - (besideOrdinal ? 37 : 21)), y: glyphTop + (besideOrdinal ? 16 : 2))
    }

    static func draw(_ origins: [CGPoint], color: NSColor, in dirty: CGRect, context: CGContext) {
        guard !origins.isEmpty else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.25)
        context.setLineJoin(.round)
        let stroke = icon.boundingBoxOfPath.insetBy(dx: -0.625, dy: -0.625)
        for origin in origins where dirty.intersects(stroke.offsetBy(dx: origin.x, dy: origin.y)) {
            let transform = CGAffineTransform(translationX: origin.x, y: origin.y)
            context.concatenate(transform)
            context.addPath(icon)
            context.strokePath()
            context.concatenate(transform.inverted())
        }
        context.restoreGState()
    }

    static func unique(_ origins: [CGPoint]) -> [CGPoint] {
        let ordered = origins.sorted { $0.y < $1.y }
        return ordered.enumerated().compactMap { index, origin in
            index == 0 || origin.y - ordered[index - 1].y >= 8 ? origin : nil
        }
    }

    static func quoteRange(_ quote: String, in source: NSString, preferred: Int?,
                           before: String?, after: String?) -> NSRange? {
        guard !quote.isEmpty else { return nil }
        let length = quote.utf16.count
        if let preferred, preferred >= 0, length <= source.length - preferred {
            let saved = NSRange(location: preferred, length: length)
            if source.compare(quote, options: .literal, range: saved) == .orderedSame { return saved }
        }
        let first = source.range(of: quote, options: .literal)
        guard first.location != NSNotFound else { return nil }
        let last = source.range(of: quote, options: [.literal, .backwards])
        if first == last { return first }

        let left = before ?? ""
        let right = after ?? ""
        guard !left.isEmpty || !right.isEmpty else { return nil }
        var match: NSRange?
        var candidate = first
        while candidate.location != NSNotFound {
            let leftStart = candidate.location - left.utf16.count
            let rightStart = NSMaxRange(candidate)
            let rightLength = right.utf16.count
            let leftMatches = left.isEmpty || (leftStart >= 0 &&
                source.compare(left, options: .literal, range: NSRange(location: leftStart, length: left.utf16.count)) == .orderedSame)
            let rightMatches = right.isEmpty || (rightLength <= source.length - rightStart &&
                source.compare(right, options: .literal, range: NSRange(location: rightStart, length: rightLength)) == .orderedSame)
            if leftMatches, rightMatches {
                guard match == nil else { return nil }
                match = candidate
            }
            let next = candidate.location + 1
            candidate = source.range(of: quote, options: .literal,
                                     range: NSRange(location: next, length: source.length - next))
        }
        return match
    }
}
