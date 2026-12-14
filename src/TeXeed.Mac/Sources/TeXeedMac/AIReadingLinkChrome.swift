import AppKit

/// Draws the inline button as one vector group without moving or rerendering its paragraph.
final class AIReadingLinkChrome: NSLayoutManager {
    struct Surface {
        let glyphs: NSRange
        let box: NSRect
        let hover: NSColor?
        let pressed: Bool
        let focus: NSColor?
    }

    static let height: CGFloat = 23.4
    static let baseline: CGFloat = 18.45
    static let selectionMarker = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.01)
    var linkSurfaces: [Surface] = []
    var suppressInactiveSelection = false
    var paintsSelection = false
    var selectionTint = NSColor.clear
    private var selectionRects: [NSRect] = []

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        if color == Self.selectionMarker || color == .unemphasizedSelectedContentBackgroundColor {
            if paintsSelection, rectCount > 0 {
                selectionRects.append(contentsOf: UnsafeBufferPointer(start: rectArray, count: rectCount))
            }
            return
        }
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: range, color: color)
    }

    // RichTextBox tints both the paper and the original glyphs in its selection adorner.
    @MainActor func drawSelection(in view: NSTextView) {
        guard !selectionRects.isEmpty else { return }
        defer { selectionRects.removeAll(keepingCapacity: true) }
        guard let context = NSGraphicsContext.current?.cgContext,
              let container = view.textContainer, let storage = textStorage else { return }
        let range = view.selectedRange()
        let origin = view.textContainerOrigin
        let path = CGMutablePath()
        func appendLine(_ rect: NSRect, glyph: Int, line: NSRect, lineGlyphs: NSRange) {
            let characters = characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            guard characters.length > 0, NSMaxRange(characters) <= storage.length else { return }
            let first = characters.location
            guard NSIntersectionRange(characters, range).length > 0,
                  storage.attribute(.texeedReadingStructuralSeparator, at: first, effectiveRange: nil) == nil else { return }
            if NSLocationInRange(first, range),
               let row = displaySelectionRect(at: first, in: view) {
                path.addRect(row)
                return
            }
            if storage.attribute(.texeedAnswerCodeBlock, at: first, effectiveRange: nil) != nil {
                // WPF uses the natural code box at the selection endpoints.
                // Full interior rows and blank line breaks own the line advance.
                let end = NSMaxRange(characters)
                let hardBreak = [10, 13, 0x2028].contains(storage.mutableString.character(at: end - 1))
                let stop = min(NSMaxRange(range), hardBreak ? end - 1 : end)
                func x(_ index: Int) -> CGFloat {
                    origin.x + line.minX + location(forGlyphAt: glyphIndexForCharacter(at: index)).x
                }
                let left = x(max(first, range.location))
                var right = stop < end ? x(stop) :
                    origin.x + lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true).maxX
                if hardBreak && NSMaxRange(range) >= end { right += AIReadingTypography.code.pointSize / 2 }
                let y = origin.y + line.minY + location(forGlyphAt: lineGlyphs.location).y - AIReadingParagraphGaps.codeBaseline
                let leading = first > range.location && storage.attribute(.texeedReadingStructuralSeparator, at: first - 1, effectiveRange: nil) != nil
                    ? AIReadingTypography.paragraphGap : 0
                let interior = first > range.location && NSMaxRange(range) > end &&
                    storage.attribute(.texeedAnswerCodeBlock, at: end, effectiveRange: nil) != nil
                let full = interior || (hardBreak && end == first + 1)
                let height = full ? AIReadingParagraphGaps.codeLineHeight : AIReadingParagraphGaps.codeSelectionHeight
                if right > left {
                    path.addRect(NSRect(x: left, y: y - leading, width: right - left, height: height + leading))
                }
                return
            }
            let startsWithCode = storage.attribute(.texeedAnswerInlineCode, at: first, effectiveRange: nil) != nil
            guard let font = storage.attribute(.font, at: first, effectiveRange: nil) as? NSFont,
                  startsWithCode || font.pointSize == AIReadingTypography.bodySize else {
                path.addRect(rect)
                return
            }
            var baseline = origin.y + line.minY + location(forGlyphAt: lineGlyphs.location).y
            // TextKit positions an attachment at its bottom edge. A leading
            // formula still shares the text baseline with the rest of the row.
            if storage.attribute(.texeedFormulaGroup, at: first, effectiveRange: nil) != nil,
               let formula = storage.attribute(.attachment, at: first, effectiveRange: nil) as? NSTextAttachment {
                baseline += formula.bounds.minY
            }
            var selectionLeft = rect.minX
            var selectionRight = rect.maxX
            let sample = max(first, min(range.location, NSMaxRange(characters) - 1))
            let naturalHeight = storage.attribute(.texeedReadingNaturalSelectionHeight, at: sample, effectiveRange: nil) != nil
            // WPF uses the block line for ordinary prose and the natural line box
            // for questions, sent references and paragraphs with inline objects.
            var top = baseline - (naturalHeight ? AIReadingTypography.bodyCharacterBaseline : AIReadingQuote.proseBaseline)
            var bottom = top + (naturalHeight ? AIReadingTypography.naturalLineHeight : AIReadingTypography.lineHeight)
            if naturalHeight {
                storage.enumerateAttribute(.attachment, in: characters) { item, span, _ in
                    guard let box = item as? NSTextAttachment else { return }
                    top = min(top, baseline - box.bounds.maxY)
                    bottom = max(bottom, baseline - box.bounds.minY)
                    // AppKit rounds selection edges outward. Keep adjacent
                    // formula and text selections on the same fractional edge.
                    guard NSMaxRange(span) == range.location || NSMaxRange(span) == NSMaxRange(range),
                          storage.attribute(.texeedFormulaGroup, at: span.location, effectiveRange: nil) != nil else { return }
                    let index = self.glyphIndexForCharacter(at: span.location)
                    let edge = origin.x + line.minX + self.location(forGlyphAt: index).x + box.bounds.width
                    if NSMaxRange(span) == range.location && abs(selectionLeft - edge) < 1 { selectionLeft = edge }
                    if NSMaxRange(span) == NSMaxRange(range) && abs(selectionRight - edge) < 1 { selectionRight = edge }
                }
            }
            // WPF includes the paragraph's leading space when the selection
            // continues into it, but not for a selection starting on this line.
            if first > range.location, storage.attribute(.texeedReadingStructuralSeparator, at: first-1, effectiveRange: nil) != nil {
                var separator = first - 1
                while separator > range.location && storage.attribute(.texeedReadingStructuralSeparator, at: separator - 1, effectiveRange: nil) != nil {
                    separator -= 1
                }
                let gap = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: separator), effectiveRange: nil,
                                           withoutAdditionalLayout: true)
                top = origin.y + gap.minY
                // Only a soft wrap connects the natural line to the next row.
                if !naturalHeight || ![10, 13, 0x2028].contains(storage.mutableString.character(at: NSMaxRange(characters)-1)) {
                    bottom = origin.y + line.maxY
                }
            }
            if startsWithCode, NSLocationInRange(range.location, characters) {
                let edge = origin.x + line.minX + location(forGlyphAt: glyphIndexForCharacter(at: range.location)).x
                if abs(selectionLeft - edge) < 1 { selectionLeft = edge }
            }
            if naturalHeight || startsWithCode, NSLocationInRange(NSMaxRange(range), characters) {
                let limit = glyphIndexForCharacter(at: NSMaxRange(range))
                let edge = origin.x + line.minX + location(forGlyphAt: limit).x
                if abs(selectionRight - edge) < 1 { selectionRight = edge }
            }
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            var left = origin.x + used.minX
            var right = origin.x + used.maxX
            let end = NSMaxRange(characters) - 1
            // TextKit fills the rest of the fragment for a selected line break.
            // WPF places a half-em selection box just after the final glyph.
            if NSLocationInRange(end, range), [10, 13, 0x2028].contains(storage.mutableString.character(at: end)) {
                let terminal = origin.x + line.minX + location(forGlyphAt: glyphIndexForCharacter(at: end)).x
                if terminal < left + AIReadingTypography.bodySize / 2 {
                    left = min(left, terminal - AIReadingTypography.bodySize / 2)
                } else {
                    right = terminal + AIReadingTypography.bodySize / 2
                }
            }
            let startX = max(selectionLeft, left)
            let endX = min(selectionRight, right)
            if startX < endX {
                path.addRect(NSRect(x: startX, y: top, width: endX - startX, height: bottom - top))
            }
        }
        // TextKit coalesces consecutive fully selected lines into one
        // rectangle. Intersect each visible line with that rectangle separately.
        let visible = view.visibleRect
        for rect in selectionRects {
            let clip = rect.intersection(visible)
            guard !clip.isEmpty else { continue }
            var y = clip.minY
            while y < clip.maxY {
                let point = NSPoint(x: rect.midX - origin.x, y: min(y + 1, (y + clip.maxY)/2) - origin.y)
                let glyph = glyphIndex(for: point, in: container)
                var glyphs = NSRange()
                let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs, withoutAdditionalLayout: true)
                let end = origin.y + line.maxY
                guard end > y, glyphs.length > 0 else { break }
                if min(end, clip.maxY) - max(origin.y + line.minY, y) > 1 {
                    let segment = rect.intersection(NSRect(x:rect.minX, y:origin.y + line.minY,
                                                           width:rect.width, height:line.height))
                    appendLine(segment, glyph:glyph, line:line, lineGlyphs:glyphs)
                }
                y = end
            }
        }
        context.saveGState()
        context.setFillColor(selectionTint.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    @MainActor func displaySelectionRect(at index: Int, in view: NSTextView) -> NSRect? {
        guard let storage = textStorage, index < storage.length,
              storage.attribute(.attachment, at: index, effectiveRange: nil) is AIReadingDisplayFormulaAttachment,
              let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              let tab = style.tabStops.first(where: { $0.alignment == .right }) else { return nil }
        let left = style.firstLineHeadIndent - 4 * AIReadingTypography.bodySize
        let row = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: index), effectiveRange: nil, withoutAdditionalLayout: true)
        let origin = view.textContainerOrigin
        return NSRect(x: origin.x + left, y: origin.y + row.minY, width: max(0, tab.location - left), height: row.height)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard !linkSurfaces.isEmpty, let graphics = NSGraphicsContext.current?.cgContext else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        var cursor = glyphsToShow.location
        for surface in linkSurfaces {
            let glyphs = NSIntersectionRange(glyphsToShow, surface.glyphs)
            guard glyphs.length > 0 else { continue }
            if glyphs.location > cursor {
                super.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: glyphs.location - cursor), at: origin)
            }
            let box = surface.box.offsetBy(dx: origin.x, dy: origin.y)
            if surface.pressed {
                graphics.saveGState()
                graphics.setAlpha(0.7)
                graphics.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            if let hover = surface.hover {
                hover.setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            }
            super.drawGlyphs(forGlyphRange: glyphs, at: origin)
            if surface.pressed {
                graphics.endTransparencyLayer()
                graphics.restoreGState()
            }
            if let focus = surface.focus {
                let mark = NSBezierPath(rect: box.insetBy(dx: 2.5, dy: 2.5))
                let dash: [CGFloat] = [1, 2]
                mark.setLineDash(dash, count: dash.count, phase: 0)
                mark.lineWidth = 1
                focus.setStroke()
                mark.stroke()
            }
            cursor = NSMaxRange(glyphs)
        }
        let end = NSMaxRange(glyphsToShow)
        if cursor < end {
            super.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: end - cursor), at: origin)
        }
    }
}
