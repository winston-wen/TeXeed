import AppKit

extension NSAttributedString.Key {
    static let texeedAnswerCodeBlock = Self("TeXeed.AIAnswerCodeBlock")
    static let texeedReadingCodeBaseline = Self("TeXeed.AIReadingCodeBaseline")
    static let texeedReadingJoinBaseline = Self("TeXeed.AIReadingJoinBaseline")
    static let texeedReadingNaturalSelectionHeight = Self("TeXeed.AIReadingNaturalSelectionHeight")
    static let texeedInlinePracticeParagraph = Self("TeXeed.AIInlinePracticeParagraph")
    static let texeedInlinePracticeControl = Self("TeXeed.AIInlinePracticeControl")
}

@MainActor enum AIReadingParagraphGaps {
    nonisolated static let codeLineHeight: CGFloat = 23
    nonisolated static let codeBaseline: CGFloat = 12.987
    static let codePadding: CGFloat = 14
    static let codeExitGap: CGFloat = 14

    nonisolated static func practiceLinePadding(_ style: NSParagraphStyle, text: NSString, characters: NSRange)
        -> (top: CGFloat, bottom: CGFloat) {
        guard style.paragraphSpacingBefore != 0 || style.paragraphSpacing != 0 else { return (0, 0) }
        let paragraph = text.paragraphRange(for: NSRange(location: characters.location, length: 1))
        return (characters.location == paragraph.location ? style.paragraphSpacingBefore : 0,
                characters.upperBound >= paragraph.upperBound ? style.paragraphSpacing : 0)
    }

    nonisolated static func layoutInlineLine(_ layout: NSLayoutManager, storage: NSTextStorage, start: Int, math: Bool = false,
                                              glyphs: NSRange, fragment: UnsafeMutablePointer<NSRect>,
                                              used: UnsafeMutablePointer<NSRect>, baseline: UnsafeMutablePointer<CGFloat>) -> Bool {
        guard math || storage.attribute(.texeedInlinePracticeParagraph, at: start, effectiveRange: nil) != nil,
              let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle else { return false }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let (top, bottom) = practiceLinePadding(style, text: storage.mutableString, characters: characters)
        // WPF MaxHeight centers the inline controls and the natural text box
        // within the same row. TeX boxes participate in the text baseline.
        var ascent = AIReadingTypography.bodyCharacterBaseline
        var descent = AIReadingTypography.naturalLineHeight - ascent
        var controlHeight: CGFloat = 0
        storage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            if storage.attribute(.texeedInlinePracticeControl, at: range.location, effectiveRange: nil) != nil {
                controlHeight = max(controlHeight, attachment.bounds.height)
            } else {
                ascent = max(ascent, attachment.bounds.maxY)
                descent = max(descent, -attachment.bounds.minY)
            }
        }
        let naturalHeight = ascent + descent
        // Formula paragraphs have a minimum advance. TeX can extend on either
        // side, so keep the body ascent and descent even for a one-sided box.
        if math {
            let height = max(AIReadingTypography.inlineMathLineHeight, (naturalHeight * 300).rounded() / 300)
            fragment.pointee.size.height = top + height + bottom
            used.pointee.size.height = fragment.pointee.height
            baseline.pointee = top + (ascent * 300).rounded() / 300
            return true
        }
        let height = max(naturalHeight, controlHeight)
        fragment.pointee.size.height = top + height + bottom
        used.pointee.size.height = fragment.pointee.height
        baseline.pointee = top + ascent + (height - naturalHeight) / 2
        return true
    }

    static func apply(to content: NSMutableAttributedString, contentStart: Int, fields: [(offset: Int, singleLine: Bool)],
                      inlinePracticeOffsets: [Int], headings: [Int],
                      formulas: [Int], formulaLinkStarts: Set<Int>,
                      listJoins: [Int: Bool], codeInlines: [Int], listMath: [Int],
                      hasCodeBlocks: Bool, hasQuotes: Bool, hasLists: Bool, hasThematicRules: Bool, hasInlineStyling: Bool,
                      alignMixedLines: Bool, hasLexicalProjection: Bool, revisionSourceOffset: Int?, proseGap: CGFloat) {
        let blocks = headings + formulas
        let text = content.mutableString
        guard contentStart < text.length else { return }
        let revisionSourceLine = revisionSourceOffset.flatMap { line(at: $0)?.location }
        var standalone = Set<Int>()
        var centered = Set<Int>()
        for field in fields {
            let line = text.lineRange(for: NSRange(location: field.offset, length: 1))
            guard text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) == "\u{fffc}" else { continue }
            standalone.insert(line.location)
            if field.singleLine { centered.insert(line.location) }
        }
        let headingLines = Set(headings.compactMap { line(at: $0)?.location })
        let inlinePracticeLines = Set(inlinePracticeOffsets.compactMap { line(at: $0)?.location })
        // Fields and display formulas both own a row instead of using the prose baseline.
        centered.formUnion(formulas.map {
            text.lineRange(for: NSRange(location: $0, length: 1)).location
        })
        var listLines: [Int: Bool] = [:]
        for (position, sibling) in listJoins {
            if let row = line(at: position) { listLines[row.location] = sibling }
        }
        // The visible text uses a common line baseline. The list marker and
        // inline code have different ascenders but do not own the body row.
        let formulaLines = Set(listMath.compactMap { line(at: $0)?.location })
        if alignMixedLines && !hasLists {
            let joinedLines = Set(listLines.keys).union(codeInlines.compactMap { line(at: $0)?.location })
            let ordinaryBaseline: CGFloat = AIReadingTypography.lineHeight - 2
            let mathLift: CGFloat = 22.175 - 18.45
            for start in joinedLines {
                guard let row = line(at: start) else { continue }
                let baseline = ordinaryBaseline - (listLines[start] != nil && formulaLines.contains(start) ? mathLift : 0)
                content.addAttribute(.texeedReadingJoinBaseline, value: baseline, range: row)
            }
        }
        func quotesAt(_ line: NSRange) -> [AIReadingQuote] {
            guard hasQuotes else { return [] }
            return content.attribute(.texeedAnswerQuotes, at: line.location, effectiveRange: nil) as? [AIReadingQuote] ?? []
        }
        func itemsAt(_ line: NSRange) -> [AIReadingListItem] {
            guard hasLists else { return [] }
            return content.attribute(.texeedAnswerList, at: line.location, effectiveRange: nil) as? [AIReadingListItem] ?? []
        }
        // Sibling ListItems own no extra space, including when the preceding
        // visible paragraph is in a child list. Entering a child is a block gap.
        func sharesSiblingBoundary(_ left: [AIReadingListItem], _ right: [AIReadingListItem]) -> Bool {
            for (old, new) in zip(left, right) where old !== new {
                return old.group == new.group
            }
            return false
        }
        func changedQuote(_ preceding: NSRange, _ following: NSRange) -> Bool {
            quotesAt(preceding).last !== quotesAt(following).last
        }
        func endsQuote(_ line: NSRange) -> CGFloat {
            CGFloat(quotesAt(line).filter { NSMaxRange($0.range) == NSMaxRange(line) }.count) * AIReadingQuote.bottomPadding
        }
        func desiredGap(_ preceding: NSRange, _ following: NSRange) -> CGFloat {
            if formulaLinkStarts.contains(following.location) { return 0 }
            let old = quotesAt(preceding), new = quotesAt(following)
            let left = itemsAt(preceding), right = itemsAt(following)
            let listSibling = sharesSiblingBoundary(left, right)
            if old.count > zip(old,new).prefix(while: { $0.0 === $0.1 }).count { return listSibling ? 0 : codeExitGap }
            if isRule(preceding) { return listSibling ? 0 : AIReadingThematicRule.lowerMargin }
            if isRule(following) { return AIReadingThematicRule.upperMargin }
            if isCode(preceding) { return codeExitGap }
            if isCode(following) || old.count < new.count { return AIReadingTypography.paragraphGap }
            let sibling = listSibling || (left.isEmpty && right.isEmpty && listLines[following.location] == true)
            return sibling ? 0 : proseGap
        }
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
        func isCode(_ line: NSRange) -> Bool {
            hasCodeBlocks && content.attribute(.texeedAnswerCodeBlock, at: line.location, effectiveRange: nil) != nil
        }
        func isRule(_ line: NSRange) -> Bool {
            hasThematicRules && content.attribute(.texeedReadingThematicRule, at: line.location, effectiveRange: nil) != nil
        }
        func isProse(_ line: NSRange) -> Bool {
            guard !isCode(line), !isRule(line) else { return false }
            if inlinePracticeLines.contains(line.location) || formulaLines.contains(line.location) { return true }
            if formulaLinkStarts.contains(line.location) { return true }
            if let picture = content.attribute(.texeedReadingPicture, at: line.location, effectiveRange: nil) as? AIReadingPicture,
               picture.projectsFromBaseline { return true }
            if let formula = content.attribute(.texeedFormulaGroup, at: line.location, effectiveRange: nil) as? AIFormulaGroup,
               formula.displayRow != nil { return true }
            return text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) != "\u{fffc}"
        }
        func lineGap(_ left: NSRange, _ right: NSRange) -> Bool {
            standalone.contains(left.location) || standalone.contains(right.location)
                || isCode(left) || isCode(right) || isRule(left) || isRule(right)
                || ((left.location == revisionSourceLine || isProse(left)) && (right.location == revisionSourceLine || isProse(right)))
        }
        struct SeparatorStyle: Hashable {
            let base: ObjectIdentifier?
            let height: CGFloat
        }
        var styles: [SeparatorStyle: NSParagraphStyle] = [:]
        func setSeparator(_ range: NSRange, height: CGFloat) {
            let base = content.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let key = SeparatorStyle(base: base.map(ObjectIdentifier.init), height: height)
            if let cached = styles[key] {
                content.addAttribute(.paragraphStyle, value: cached, range: range)
            } else {
                let style = spacingStyle(at: range.location)
                style.minimumLineHeight = height
                style.maximumLineHeight = height
                style.paragraphSpacingBefore = 0
                style.paragraphSpacing = 0
                style.lineSpacing = 0
                styles[key] = style
                content.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        var previous: NSRange?
        var cursor = contentStart
        while let current = line(at: cursor) {
            cursor = NSMaxRange(current)
            let code = isCode(current), rule = isRule(current)
            if code || rule || !blank(current) {
                let neighboringCode = previous.map { isCode($0) && NSMaxRange($0) == current.location } ?? false
                let followingCode = line(at: cursor).map(isCode) ?? false
                let stack = quotesAt(current)
                let item = itemsAt(current).last
                let formulaLinks = formulaLinkStarts.contains(current.location)
                let hasInlinePractice = inlinePracticeLines.contains(current.location)
                if formulaLines.contains(current.location) || hasInlinePractice || formulaLinks {
                    content.addAttribute(.texeedReadingNaturalSelectionHeight, value: true, range: current)
                }
                let usesStructuredBaseline = hasLists || hasThematicRules || hasInlineStyling || hasLexicalProjection
                let usesPlainBaseline = alignMixedLines && (formulaLines.contains(current.location) ||
                    content.attribute(.texeedReadingJoinBaseline, at: current.location, effectiveRange: nil) == nil)
                if (usesStructuredBaseline || usesPlainBaseline) && !hasInlinePractice && isProse(current) && !centered.contains(current.location) {
                    // A TeX attachment keeps the mixed line's higher baseline;
                    // its marker, when present, follows that same baseline.
                    let baseline = formulaLines.contains(current.location)
                        ? AIReadingTypography.bodyCharacterBaseline : AIReadingQuote.proseBaseline
                    content.addAttribute(.texeedAnswerListBaseline, value: baseline, range: current)
                }
                if hasInlinePractice || formulaLinks || rule || item != nil || !stack.isEmpty || code && (!neighboringCode || !followingCode) {
                    let style = spacingStyle(at: current.location)
                    if hasInlinePractice {
                        style.minimumLineHeight = 0
                        content.addAttribute(.texeedInlinePracticeParagraph, value: true, range: current)
                    }
                    if formulaLinks {
                        style.minimumLineHeight = AIReadingBranchLabel.lineHeight
                        style.maximumLineHeight = 0
                    }
                    if rule {
                        style.minimumLineHeight = AIReadingThematicRule.rowHeight
                        style.maximumLineHeight = AIReadingThematicRule.rowHeight
                        content.addAttribute(.texeedReadingStructuralSeparator, value: true, range: current)
                    }
                    if code {
                        if !neighboringCode { style.paragraphSpacingBefore += codePadding }
                        if !followingCode { style.paragraphSpacing += codePadding }
                    }
                    if let item {
                        style.firstLineHeadIndent += item.leading
                        style.headIndent += item.leading
                    }
                    if !stack.isEmpty {
                        let indent = CGFloat(stack.count) * AIReadingQuote.levelIndent
                        style.firstLineHeadIndent += indent
                        style.headIndent += indent
                        style.paragraphSpacingBefore += CGFloat(stack.filter { $0.range.location == current.location }.count)
                            * AIReadingQuote.topPadding
                        style.paragraphSpacing += endsQuote(current)
                        if !code && isProse(current) && !centered.contains(current.location) {
                            content.addAttribute(.texeedQuoteBaseline, value: true, range: current)
                        }
                    }
                    content.addAttribute(.paragraphStyle, value: style, range: current)
                }
                if let previous, NSMaxRange(previous) == current.location,
                   (itemsAt(previous).last !== item || listLines[current.location] == false ||
                    isCode(previous) != code || isRule(previous) != rule || changedQuote(previous,current)),
                   lineGap(previous, current) {
                    addEndGap(after: previous, before: current)
                }
                if let previous, NSMaxRange(previous) == current.location,
                   content.attribute(.texeedEmbeddedTable, at: current.location, effectiveRange: nil) != nil {
                    let sharesFlow = standalone.contains(previous.location) ||
                        isProse(previous) && !centered.contains(previous.location) &&
                        itemsAt(previous).isEmpty && quotesAt(previous).isEmpty
                    if sharesFlow {
                        let style = spacingStyle(at: current.location)
                        style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, AIReadingTypography.paragraphGap)
                        content.addAttribute(.paragraphStyle, value: style, range: current)
                    }
                }
                previous = current
                continue
            }
            var last = cursor
            var count = 1
            while let next = line(at: last), !isCode(next), !isRule(next), blank(next) {
                last = NSMaxRange(next)
                count += 1
            }
            // A Markdown separator owns one gap, however many source lines
            // it occupies. Keep their ranges for copying, anchors and editing.
            if let previous, let following = line(at: last), lineGap(previous, following) {
                let emptyLine: CGFloat = 0.001
                setSeparator(current, height: max(emptyLine, desiredGap(previous, following) - emptyLine * CGFloat(count - 1)))
                if last > cursor { setSeparator(NSRange(location: cursor, length: last - cursor), height: emptyLine) }
                if isRule(previous) || isRule(following) || (isProse(previous) && isProse(following))
                    || headingLines.contains(previous.location) || headingLines.contains(following.location) {
                    content.addAttribute(.texeedReadingStructuralSeparator, value: true,
                                         range: NSRange(location: current.location, length: last - current.location))
                }
                if let left = itemsAt(previous).first, let right = itemsAt(following).first, left.group == right.group {
                    content.addAttribute(.texeedAnswerListBreak, value: true,
                                         range: NSRange(location: current.location, length: last - current.location))
                }
                if !quotesAt(current).isEmpty && !quotesAt(previous).isEmpty && !quotesAt(following).isEmpty {
                    content.addAttribute(.texeedQuoteBreak, value: true,
                                         range: NSRange(location: current.location, length: last - current.location))
                }
            }
            cursor = last
        }
        for start in blocks {
            guard let section = line(at: start) else { continue }
            for (edge, after) in [(section.location - 1, false), (NSMaxRange(section), true)] {
                guard let neighbor = line(at: edge), !blank(neighbor) else { continue }
                let preceding = after ? section : neighbor
                let following = after ? neighbor : section
                guard isProse(preceding), isProse(following) else { continue }
                addEndGap(after: preceding, before: following)
            }
        }
        func addEndGap(after preceding: NSRange, before following: NSRange) {
            let quotePadding = endsQuote(preceding)
            let gap = desiredGap(preceding, following)
            let padding = gap + quotePadding + (isCode(preceding) ? codePadding : 0)
            let style = spacingStyle(at: preceding.location)
            if style.paragraphSpacing < padding {
                style.paragraphSpacing = padding
                content.addAttribute(.paragraphStyle, value: style, range: preceding)
                if quotePadding > 0 {
                    content.addAttribute(.texeedQuoteExitGap, value: gap, range: preceding)
                }
            }
        }
    }
}
