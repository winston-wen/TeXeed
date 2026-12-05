import AppKit

struct AIReadingLanes {
    struct Insets: Equatable {
        let leading: CGFloat
        let answerTrailing: CGFloat
        let citationTrailing: CGFloat
    }

    private let lineWidth: CGFloat
    let insets: Insets

    init(panelWidth: CGFloat, viewportWidth: CGFloat, textInset: CGFloat, turnCount: Int) {
        let ordinalGutter = CGFloat(max(0, String(turnCount).count - 2)) * 11
        let left = max(0, 56 + ordinalGutter - textInset)
        let occupiedByScroller = max(0, panelWidth - viewportWidth)
        lineWidth = max(1, viewportWidth - 2 * textInset)

        // Keep usable text under extreme splits without letting the two lanes diverge at the left.
        let leading = min(left, max(0, lineWidth - 80))
        let availableTrailing = max(0, lineWidth - leading - 80)
        insets = .init(leading: leading,
                       answerTrailing: min(availableTrailing, max(0, 79 - textInset - occupiedByScroller)),
                       citationTrailing: min(availableTrailing, max(0, 53 - textInset - occupiedByScroller)))
    }

    var answerWidth: CGFloat { lineWidth - insets.leading - insets.answerTrailing }

    func paragraph(lineHeight: CGFloat, citation: Bool = false) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.firstLineHeadIndent = insets.leading
        style.headIndent = insets.leading
        style.tailIndent = -(citation ? insets.citationTrailing : insets.answerTrailing)
        return style
    }
}
