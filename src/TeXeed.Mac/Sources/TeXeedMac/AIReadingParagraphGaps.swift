import AppKit

extension NSAttributedString.Key {
    static let texeedAnswerCodeBlock = Self("TeXeed.AIAnswerCodeBlock")
}

@MainActor enum AIReadingParagraphGaps {
    // TextKit's join next to a centered field has 2 points below the
    // preceding baseline. The WPF reading line has 28.125 - 22.175.
    // Redistribute the two adjacent gaps without changing their total.
    private static let joinCorrection = AIReadingTypography.lineHeight - 22.175 - 2

    static func apply(to content: NSMutableAttributedString, contentStart: Int, fields: [Int], headings: [Int]) {
        guard !fields.isEmpty || !headings.isEmpty else { return }
        let text = content.mutableString
        let standalone: Set<Int> = Set(fields.compactMap { offset in
            let line = text.lineRange(for: NSRange(location: offset, length: 1))
            return text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{fffc}"
                ? line.location : nil
        })
        func line(at character: Int) -> NSRange? {
            guard character >= contentStart, character < text.length else { return nil }
            let range = text.lineRange(for: NSRange(location: character, length: 1))
            return range.location >= contentStart ? range : nil
        }
        func blank(_ line: NSRange) -> Bool {
            text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: line).location == NSNotFound
        }
        func spacingStyle(at location: Int) -> NSMutableParagraphStyle {
            (content.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        }
        func isProse(_ line: NSRange) -> Bool {
            guard content.attribute(.texeedAnswerCodeBlock, at: line.location, effectiveRange: nil) == nil else { return false }
            return text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) != "\u{fffc}"
        }
        var resolved = Set<Int>()
        func sizeSeparator(_ gap: NSRange) -> Bool {
            guard blank(gap) else { return false }
            var first = gap
            while let earlier = line(at: first.location - 1), blank(earlier) { first = earlier }
            if resolved.contains(first.location) { return true }
            var lines = [first]
            var end = NSMaxRange(first)
            while let next = line(at: end), blank(next) {
                lines.append(next)
                end = NSMaxRange(next)
            }
            guard let preceding = line(at: first.location - 1), let following = line(at: end),
                  lineGap(preceding, following) else { return true }
            resolved.insert(first.location)
            let padding = AIReadingTypography.paragraphGap
                + (standalone.contains(following.location) ? joinCorrection : 0)
                - (standalone.contains(preceding.location) ? joinCorrection : 0)
            for (index, line) in lines.enumerated() {
                let style = spacingStyle(at: line.location)
                // Keep all raw separators available to the source mapper
                // while allocating just one visual paragraph gap.
                let height = index == 0 ? max(0.01, padding - 0.01 * CGFloat(lines.count - 1)) : 0.01
                style.minimumLineHeight = height
                style.maximumLineHeight = height
                style.paragraphSpacingBefore = 0
                style.paragraphSpacing = 0
                style.lineSpacing = 0
                content.addAttribute(.paragraphStyle, value: style, range: line)
            }
            return true
        }
        func lineGap(_ left: NSRange, _ right: NSRange) -> Bool {
            standalone.contains(left.location) || standalone.contains(right.location)
                || (isProse(left) && isProse(right))
        }
        for start in standalone {
            guard let field = line(at: start) else { continue }
            for edge in [field.location - 1, NSMaxRange(field)] {
                if let neighbor = line(at: edge) { _ = sizeSeparator(neighbor) }
            }
        }
        for start in headings {
            guard let section = line(at: start) else { continue }
            for (edge, after) in [(section.location - 1, false), (NSMaxRange(section), true)] {
                guard let neighbor = line(at: edge), !sizeSeparator(neighbor) else { continue }
                let preceding = after ? section : neighbor
                let following = after ? neighbor : section
                guard isProse(preceding), isProse(following) else { continue }
                let style = spacingStyle(at: preceding.location)
                if style.paragraphSpacing < AIReadingTypography.paragraphGap {
                    style.paragraphSpacing = AIReadingTypography.paragraphGap
                    content.addAttribute(.paragraphStyle, value: style, range: preceding)
                }
            }
        }
    }
}
