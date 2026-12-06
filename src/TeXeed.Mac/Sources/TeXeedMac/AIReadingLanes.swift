import AppKit

struct AIReadingLanes {
    enum Track { case answer, question, footer }
    static let ordinalGap: CGFloat = 10

    struct Insets: Equatable {
        let leading: CGFloat
        let answerTrailing: CGFloat
        let questionTrailing: CGFloat
        let footerTrailing: CGFloat
    }

    private let lineWidth: CGFloat
    private let textInset: CGFloat
    let foldedLeading: CGFloat
    let foldedTrailing: CGFloat
    let insets: Insets

    init(panelWidth: CGFloat, viewportWidth: CGFloat, viewportLeft: CGFloat = 0, textInset: CGFloat, turnCount: Int) {
        let ordinalGutter = CGFloat(max(0, String(turnCount).count - 2)) * 11
        self.textInset = textInset
        foldedLeading = min(max(0, 8 + ordinalGutter - viewportLeft), viewportWidth)
        foldedTrailing = min(viewportWidth, max(foldedLeading, panelWidth - 40 + ordinalGutter - viewportLeft))
        let left = max(0, 56 + ordinalGutter - textInset - viewportLeft)
        let rightOutsideViewport = max(0, panelWidth - viewportWidth - viewportLeft)
        lineWidth = max(1, viewportWidth - 2 * textInset)

        // Preserve a shared first character and usable line widths in narrow splits.
        let leading = min(left, max(0, lineWidth - 80))
        let availableTrailing = max(0, lineWidth - leading - 80)
        insets = .init(leading: leading,
                       answerTrailing: min(availableTrailing, max(0, 79 - textInset - rightOutsideViewport)),
                       questionTrailing: min(availableTrailing, max(0, 53 - textInset - rightOutsideViewport)),
                       footerTrailing: min(availableTrailing, max(0, 40 - textInset - rightOutsideViewport)))
    }

    var answerWidth: CGFloat { lineWidth - insets.leading - insets.answerTrailing }

    var textLeading: CGFloat { textInset + insets.leading }
    var footerWidth: CGFloat { lineWidth - insets.leading - insets.footerTrailing }
    var footerTrailing: CGFloat { textLeading + footerWidth }

    // The WPF preview caps its width to MarkdownView, inside History's 8-point trailing margin.
    var equationPreviewWidth: CGFloat { max(1, footerWidth - 8) }

    func paragraph(lineHeight: CGFloat, track: Track = .answer) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.firstLineHeadIndent = insets.leading
        style.headIndent = insets.leading
        switch track {
        case .answer: style.tailIndent = -insets.answerTrailing
        case .question: style.tailIndent = -insets.questionTrailing
        case .footer: style.tailIndent = -insets.footerTrailing
        }
        return style
    }
}
