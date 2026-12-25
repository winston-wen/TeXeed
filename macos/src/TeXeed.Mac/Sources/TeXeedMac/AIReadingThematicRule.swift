import AppKit

extension NSAttributedString.Key {
    static let texeedReadingThematicRule = Self("TeXeed.AIThematicRule")
    static let texeedReadingStructuralSeparator = Self("TeXeed.AIStructuralSeparator")
}

@MainActor enum AIReadingThematicRule {
    static let thickness: CGFloat = 1
    static let upperMargin: CGFloat = 12
    static let lowerMargin: CGFloat = 16
    static let rowHeight: CGFloat = AIReadingTypography.lineHeight + thickness

    static func draw(visible: NSRange, storage: NSTextStorage, layout: NSLayoutManager,
                     container: NSTextContainer, origin: NSPoint) {
        storage.enumerateAttribute(.texeedReadingThematicRule, in: visible) { raw, range, _ in
            guard let color = raw as? NSColor,
                  let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let left = origin.x + line.minX + style.firstLineHeadIndent
            let right = origin.x + container.containerSize.width + min(0, style.tailIndent)
            color.setFill()
            NSRect(x: left, y: origin.y + line.minY + style.paragraphSpacingBefore + rowHeight - thickness,
                   width: max(0, right - left), height: thickness).fill()
        }
    }
}
