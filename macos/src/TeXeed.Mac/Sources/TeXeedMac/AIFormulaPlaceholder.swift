import AppKit
import CoreText

@MainActor enum AIFormulaPlaceholder {
    private static let symbolFace: CTFontDescriptor? = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TeXeed/Fonts/WindowsUI/seguisym.ttf")
        guard let url else { return NSFont(name: "SegoeUISymbol", size: 18)?.fontDescriptor as CTFontDescriptor? }
        return (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
            ?? (NSFont(name: "SegoeUISymbol", size: 18)?.fontDescriptor as CTFontDescriptor?)
    }()

    private struct ImageKey: Hashable {
        let fontSize: CGFloat
        let width: CGFloat
        let padding: CGFloat
        let color: NSColor
    }
    private static var images: [ImageKey: NSImage] = [:]

    static func attachment(fontSize: CGFloat, color: NSColor, maximumWidth: CGFloat,
                           verticalDrawingPadding: CGFloat) -> NSTextAttachment {
        // Line metrics come from the WPF FormattedText run, including its
        // fallback face's line box; the ChatFormula itself adds 1 DIP on each side.
        let scale = fontSize / AIReadingTypography.bodySize
        let textHeight = 21.07666666666667 * scale
        let baseline = 1 + 16.56 * scale
        let advance = 17.0595703125 * scale
        let size = NSSize(width: min(2 + advance, maximumWidth), height: textHeight + 2)
        let key = ImageKey(fontSize: fontSize, width: size.width, padding: verticalDrawingPadding, color: color)
        let image: NSImage
        if let reused = images[key] {
            image = reused
        } else {
            let canvas = NSSize(width: size.width, height: size.height + 2 * verticalDrawingPadding)
            image = makeImage(size: canvas, fontSize: fontSize, color: color,
                              baseline: baseline + verticalDrawingPadding, scale: scale)
            if images.count == 8 { images.removeAll(keepingCapacity: true) }
            images[key] = image
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: baseline - size.height, width: size.width, height: size.height)
        return attachment
    }

    private static func makeImage(size: NSSize, fontSize: CGFloat, color: NSColor, baseline: CGFloat, scale: CGFloat) -> NSImage {
        let symbol = symbolFace.map { CTFontCreateWithFontDescriptor($0, fontSize, nil) }
        var code: UniChar = 0x22ef
        var glyph: CGGlyph = 0
        let canDrawSymbol = symbol.map { CTFontGetGlyphsForCharacters($0, &code, &glyph, 1) } == true
        let glyphPath = canDrawSymbol ? symbol.flatMap { CTFontCreatePathForGlyph($0, glyph, nil) } : nil
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.clip(to: rect)
            context.setFillColor(color.cgColor)
            context.translateBy(x: rect.minX + 1, y: rect.maxY - baseline)
            if let glyphPath {
                context.addPath(glyphPath)
                context.fillPath()
            } else {
                // Preserve the ellipsis layout if no matching local face was supplied.
                let dot: CGFloat = 1.96875 * scale
                let step = (13.0166015625 * scale - dot) / 2
                for index in 0..<3 {
                    context.fillEllipse(in: CGRect(x: 2.021484375 * scale + CGFloat(index) * step,
                                                   y: 4.2802734375 * scale, width: dot, height: dot))
                }
            }
            context.restoreGState()
            return true
        }
        image.cacheMode = .never
        return image
    }
}
