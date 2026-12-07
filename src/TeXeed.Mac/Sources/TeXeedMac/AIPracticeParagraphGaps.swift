import AppKit

@MainActor enum AIPracticeParagraphGaps {
    // TextKit's join next to a centered field has 2 points below the
    // preceding baseline. The WPF reading line has 28.125 - 22.175.
    // Redistribute the two adjacent gaps without changing their total.
    private static let joinCorrection = AIReadingTypography.lineHeight - 22.175 - 2

    static func apply(to content: NSMutableAttributedString, contentStart: Int, fields: [Int]) {
        guard !fields.isEmpty else { return }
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
        var resolved = Set<Int>()
        for start in standalone {
            guard let field = line(at: start) else { continue }
            for edge in [field.location - 1, NSMaxRange(field)] {
                guard let gap = line(at: edge), blank(gap) else { continue }
                var first = gap
                while let earlier = line(at: first.location - 1), blank(earlier) { first = earlier }
                guard resolved.insert(first.location).inserted, let preceding = line(at: first.location - 1) else { continue }
                var lines = [first]
                var end = NSMaxRange(first)
                while let next = line(at: end), blank(next) {
                    lines.append(next)
                    end = NSMaxRange(next)
                }
                guard let following = line(at: end) else { continue }
                let padding = AIReadingTypography.paragraphGap
                    + (standalone.contains(following.location) ? joinCorrection : 0)
                    - (standalone.contains(preceding.location) ? joinCorrection : 0)
                for (index, line) in lines.enumerated() {
                    let style = (content.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?
                        .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                    // The source's separators still exist for selection and
                    // source mapping, but make one visual paragraph gap.
                    let height = index == 0 ? max(0.01, padding - 0.01 * CGFloat(lines.count - 1)) : 0.01
                    style.minimumLineHeight = height
                    style.maximumLineHeight = height
                    style.paragraphSpacingBefore = 0
                    style.paragraphSpacing = 0
                    style.lineSpacing = 0
                    content.addAttribute(.paragraphStyle, value: style, range: line)
                }
            }
        }
    }
}
