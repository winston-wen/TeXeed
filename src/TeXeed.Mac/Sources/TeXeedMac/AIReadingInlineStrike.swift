import AppKit

extension NSAttributedString.Key {
    static let texeedReadingStrike = Self("TeXeed.AIReadingStrike")
}

@MainActor enum AIReadingInlineStrike {
    static let thickness: CGFloat = 1.080
    static let aboveBaseline: CGFloat = 5.563

    static func draw(visible: NSRange, storage: NSTextStorage, layout: NSLayoutManager,
                     container: NSTextContainer, origin: NSPoint) {
        let text = storage.mutableString
        storage.enumerateAttribute(.texeedReadingStrike, in: visible) { raw, range, _ in
            guard let color = raw as? NSColor else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            color.setFill()
            layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, row, _ in
                var part = NSIntersectionRange(glyphs, row)
                if NSMaxRange(part) == NSMaxRange(row) {
                    // WPF suppresses the breaking space at the end of a
                    // wrapped row, but retains spaces inside the decoration.
                    while part.length > 0 {
                        let index = layout.characterIndexForGlyph(at: NSMaxRange(part) - 1)
                        guard index < text.length, [0x20, 0x09, 0x0a, 0x0d].contains(text.character(at: index)) else { break }
                        part.length -= 1
                    }
                }
                guard part.length > 0 else { return }
                let baseline = origin.y + line.minY + layout.location(forGlyphAt: part.location).y
                layout.enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                               in: container) { rect, _ in
                    guard rect.width > 0 else { return }
                    NSRect(x: origin.x + rect.minX, y: baseline - aboveBaseline - thickness / 2,
                           width: rect.width, height: thickness).fill()
                }
            }
        }
    }
}
