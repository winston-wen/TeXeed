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
    var linkSurfaces: [Surface] = []
    var suppressInactiveSelection = false

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        if suppressInactiveSelection && color == .unemphasizedSelectedContentBackgroundColor { return }
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: range, color: color)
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
