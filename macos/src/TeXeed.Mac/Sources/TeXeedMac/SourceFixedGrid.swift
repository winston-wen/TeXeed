import AppKit
import CoreText

@MainActor
final class SourceFixedGridLayout: NSLayoutManager, @preconcurrency NSLayoutManagerDelegate {
    private static let glyphCell = NSAttributedString.Key("TeXeedSourceGridCell")
    private static let tabAdvance = NSAttributedString.Key("TeXeedSourceGridTabAdvance")
    private static let attributes: [NSAttributedString.Key] = [.ligature, .kern, glyphCell, tabAdvance]
    private struct Advance {
        let width: CGFloat
        let drawsOneGlyph: Bool
    }

    private struct GlyphKey: Hashable {
        let font: NSFont
        let glyph: CGGlyph
        let cell: CGFloat
    }

    private struct GlyphPlacement {
        let horizontalOffset: CGFloat
        let verticalOffset: CGFloat
        let horizontalScale: CGFloat
        let verticalScale: CGFloat
    }

    var onSourceLayoutComplete: (() -> Void)?

    private var measuredFont: NSFont?
    private var advances: [String: Advance] = [:]
    private var placements: [GlyphKey: GlyphPlacement] = [:]

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    private func clipCode(_ draw: () -> Void) {
        guard let code = (delegate as? MarkdownTextPresentation)?.code, !code.frames.isEmpty,
              let view = firstTextView else { draw(); return }
        NSGraphicsContext.saveGraphicsState()
        code.clip(view.visibleRect)
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        clipCode { super.drawBackground(forGlyphRange: glyphsToShow, at: origin) }
    }

    // A picture or its editing preview may make one line much taller than
    // its text. Keep inline code shading on the baseline, leaving selection
    // and search highlights at their normal TextKit dimensions.
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        guard let markdown = delegate as? MarkdownTextPresentation, count > 0,
              let storage = textStorage, range.location < storage.length,
              storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor == color,
              let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
              let view = firstTextView, let container = view.textContainer else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
            return
        }
        let origin = view.textContainerOrigin
        let edges = markdown.codeEdges(range)
        color.setFill()
        func shade(_ rect: NSRect, center: CGFloat, left: Bool, right: Bool) {
            let height = min(rect.height - 2, font.pointSize * 4 / 3)
            guard height > 0, rect.width > 0 else { return }
            let inset = MarkdownTextPresentation.codeInset
            let x = left ? max(origin.x, rect.minX - inset) : rect.minX
            let y = min(rect.maxY - height, max(rect.minY, center - height / 2))
            let box = NSRect(x: x, y: y, width: rect.maxX - x + (right ? inset : 0), height: height)
            guard left || right else { box.fill(); return }
            let radius = min(4.5, box.width / 2)
            guard let context = NSGraphicsContext.current?.cgContext else { box.fill(); return }
            context.beginPath()
            context.move(to: CGPoint(x: box.midX, y: box.minY))
            func side(_ x: CGFloat, _ y: CGFloat, _ next: CGFloat, rounded: Bool) {
                let corner = CGPoint(x: x, y: y)
                let end = CGPoint(x: x, y: next)
                if rounded {
                    context.addArc(tangent1End: corner, tangent2End: end, radius: radius)
                    context.addArc(tangent1End: end, tangent2End: CGPoint(x: box.midX, y: next), radius: radius)
                } else {
                    context.addLine(to: corner)
                    context.addLine(to: end)
                }
            }
            side(box.maxX, box.minY, box.maxY, rounded: right)
            side(box.minX, box.maxY, box.minY, rounded: left)
            context.closePath()
            context.fillPath()
        }
        for (index, rect) in UnsafeBufferPointer(start: rects, count: count).enumerated() {
            let left = index == 0 && edges.left
            let right = index == count - 1 && edges.right
            if rect.height <= 27 {
                shade(rect, center: rect.midY, left: left, right: right)
                continue
            }
            // TextKit can coalesce several full-width wrapped rows into one
            // background rectangle. Keep each row on its own text baseline.
            let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = glyphRange(forBoundingRect: local.insetBy(dx: 0, dy: 0.5), in: container)
            enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, span, _ in
                guard line.maxY > local.minY + 0.5, line.minY < local.maxY - 0.5 else { return }
                let row = NSRect(x: rect.minX, y: line.minY + origin.y, width: rect.width, height: line.height)
                let baseline = row.minY + self.location(forGlyphAt: span.location).y
                let center = line.height <= 27 ? row.midY : baseline - (font.ascender + font.descender) / 2
                shade(row, center: center, left: left && line.minY <= local.minY + 0.5,
                      right: right && line.maxY >= local.maxY - 0.5)
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        clipCode { super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin) }
    }

    func clear(in storage: NSTextStorage) {
        let range = NSRange(location: 0, length: storage.length)
        guard range.length > 0 else { return }
        storage.beginEditing()
        for key in Self.attributes { storage.removeAttribute(key, range: range) }
        storage.endEditing()
    }

    func apply(to range: NSRange, in storage: NSTextStorage, font: NSFont) {
        if delegate !== self { delegate = self }
        guard range.length > 0 else { return }
        let raw = storage.string as NSString
        let lines = raw.lineRange(for: range)
        let containsTab = raw.range(of: "\t", options: .literal, range: lines).location != NSNotFound
        let spans = raw.rangeOfComposedCharacterSequences(for: containsTab ? lines : range)
        let natural = font.fontName.hasPrefix("Sarasa-Mono-SC-")

        if measuredFont != font {
            measuredFont = font
            advances.removeAll(keepingCapacity: true)
            placements.removeAll(keepingCapacity: true)
        }
        let content = raw.substring(with: spans)
        if natural, !containsTab, content.canBeConverted(to: .ascii), !hasGridAttributes(in: spans, storage: storage) { return }

        let half = font.pointSize / 2
        var column = 0
        var offset = spans.location
        storage.beginEditing()
        for key in Self.attributes { storage.removeAttribute(key, range: spans) }
        if !natural { storage.addAttribute(.ligature, value: 0, range: spans) }
        for character in content {
            if natural, let ascii = character.asciiValue, ascii != 9, ascii != 10, ascii != 13 {
                column += 1
                offset += 1
                continue
            }
            let cluster = String(character)
            let count = cluster.utf16.count
            let characterRange = NSRange(location: offset, length: count)
            offset += count
            if character.isNewline {
                column = 0
            } else if character == "\t" {
                let cells = SourceGridUnicode.tabWidth(after: column)
                storage.addAttribute(Self.tabAdvance, value: CGFloat(cells) * half, range: characterRange)
                column += cells
            } else {
                let cells = SourceGridUnicode.width(of: cluster)
                let cell = CGFloat(cells) * half
                column += cells
                let emoji = character.unicodeScalars.first?.properties.isEmoji == true && !character.isASCII
                    ? AIReadingEmoji.editorFont(cluster, base: font) : nil
                if let emoji { storage.addAttribute(.font, value: emoji, range: characterRange) }
                let measured = advance(of: cluster, font: emoji ?? font)
                let adjustment = cell - measured.width
                if natural && abs(adjustment) < 0.005 { continue }
                var attributes: [NSAttributedString.Key: Any] = [.kern: adjustment]
                if measured.drawsOneGlyph { attributes[Self.glyphCell] = cell }
                storage.addAttributes(attributes, range: characterRange)
            }
        }
        storage.endEditing()
    }

    private func hasGridAttributes(in range: NSRange, storage: NSTextStorage) -> Bool {
        Self.attributes.contains { key in
            var found = false
            storage.enumerateAttribute(key, in: range) { value, _, stop in
                if value != nil {
                    found = true
                    stop.pointee = true
                }
            }
            return found
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?,
                       atEnd layoutFinishedFlag: Bool) {
        if layoutFinishedFlag { onSourceLayoutComplete?() }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: ControlCharacterAction,
                       forControlCharacterAt index: Int) -> ControlCharacterAction {
        guard textStorage?.attribute(Self.tabAdvance, at: index, effectiveRange: nil) != nil else { return action }
        return .whitespace
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment rect: NSRect,
                       glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        let width = textStorage?.attribute(Self.tabAdvance, at: characterIndex, effectiveRange: nil) as? CGFloat ?? 0
        return NSRect(x: glyphPosition.x, y: glyphPosition.y, width: width, height: 0)
    }

    private func advance(of value: String, font: NSFont) -> Advance {
        if let measured = advances[value] { return measured }
        let content = NSAttributedString(string: value, attributes: [.font: font, .ligature: 0])
        let line = CTLineCreateWithAttributedString(content)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let measured = Advance(width: CTLineGetTypographicBounds(line, nil, nil, nil),
                               drawsOneGlyph: runs.reduce(0) { $0 + CTRunGetGlyphCount($1) } == 1)
        if advances.count >= 4096 { advances.removeAll(keepingCapacity: true) }
        advances[value] = measured
        return measured
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count glyphCount: Int,
                               font: NSFont, textMatrix: CGAffineTransform,
                               attributes: [NSAttributedString.Key: Any], in context: CGContext) {
        guard glyphCount > 0, let cell = attributes[Self.glyphCell] as? CGFloat else {
            super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font,
                               textMatrix: textMatrix, attributes: attributes, in: context)
            return
        }

        for index in 0..<glyphCount {
            let placement = placement(for: glyphs[index], font: font, cell: cell)
            let point = positions[index]
            context.saveGState()
            context.translateBy(x: point.x + placement.horizontalOffset,
                                y: point.y + placement.verticalOffset * textMatrix.d)
            context.scaleBy(x: placement.horizontalScale, y: placement.verticalScale)
            var origin = CGPoint.zero
            super.showCGGlyphs(glyphs.advanced(by: index), positions: &origin, count: 1, font: font,
                               textMatrix: textMatrix, attributes: attributes, in: context)
            context.restoreGState()
        }
    }

    private func placement(for glyph: CGGlyph, font: NSFont, cell: CGFloat) -> GlyphPlacement {
        let key = GlyphKey(font: font, glyph: glyph, cell: cell)
        if let cached = placements[key] { return cached }
        var rawGlyph = glyph
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &rawGlyph, nil, 1)
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &rawGlyph, nil, 1)
        let left = bounds.isEmpty ? 0 : min(0, bounds.minX)
        let right = bounds.isEmpty ? advance : max(advance, bounds.maxX)
        let natural = max(0.001, right - left)
        let scale = min(1, cell / natural)
        let verticalScale = font.fontName == "AppleColorEmoji" ? scale : 1
        let result = GlyphPlacement(horizontalOffset: (cell - natural * scale) / 2 - left * scale,
                                       verticalOffset: bounds.isEmpty ? 0 : bounds.midY * (1 - verticalScale),
                                       horizontalScale: scale, verticalScale: verticalScale)
        if placements.count >= 4096 { placements.removeAll(keepingCapacity: true) }
        placements[key] = result
        return result
    }
}

enum SourceGridUnicode {
    static func tabWidth(after column: Int) -> Int { 2 - column % 2 }

    static func column(in prefix: String) -> Int {
        var result = 0
        for character in prefix {
            result += character == "\t" ? tabWidth(after: result) : width(of: String(character))
        }
        return result
    }

    static func width(of cluster: String) -> Int {
        var width = 1
        for scalar in cluster.unicodeScalars {
            let value = scalar.value
            if value == 0xFE0F || value == 0x20E3 || (0x1F1E6...0x1F1FF).contains(value) { return 2 }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark, .format:
                continue
            default:
                if isWide(value) { width = 2 }
            }
        }
        return width
    }

    private static func isWide(_ value: UInt32) -> Bool {
        var lower = 0
        var upper = ranges.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let (first, last) = ranges[middle]
            if value < first { upper = middle }
            else if value > last { lower = middle + 1 }
            else { return true }
        }
        return false
    }

    // Unicode 17.0 W/F ranges, matching FixedGridUnicode in the Windows editor.
    private static let ranges: [(UInt32, UInt32)] = [
        (0x1100, 0x115F), (0x231A, 0x231B), (0x2329, 0x232A), (0x23E9, 0x23EC),
        (0x23F0, 0x23F0), (0x23F3, 0x23F3), (0x25FD, 0x25FE), (0x2614, 0x2615),
        (0x2630, 0x2637), (0x2648, 0x2653), (0x267F, 0x267F), (0x268A, 0x268F),
        (0x2693, 0x2693), (0x26A1, 0x26A1), (0x26AA, 0x26AB), (0x26BD, 0x26BE),
        (0x26C4, 0x26C5), (0x26CE, 0x26CE), (0x26D4, 0x26D4), (0x26EA, 0x26EA),
        (0x26F2, 0x26F3), (0x26F5, 0x26F5), (0x26FA, 0x26FA), (0x26FD, 0x26FD),
        (0x2705, 0x2705), (0x270A, 0x270B), (0x2728, 0x2728), (0x274C, 0x274C),
        (0x274E, 0x274E), (0x2753, 0x2755), (0x2757, 0x2757), (0x2795, 0x2797),
        (0x27B0, 0x27B0), (0x27BF, 0x27BF), (0x2B1B, 0x2B1C), (0x2B50, 0x2B50),
        (0x2B55, 0x2B55), (0x2E80, 0x2E99), (0x2E9B, 0x2EF3), (0x2F00, 0x2FD5),
        (0x2FF0, 0x303E), (0x3041, 0x3096), (0x3099, 0x30FF), (0x3105, 0x312F),
        (0x3131, 0x318E), (0x3190, 0x31E5), (0x31EF, 0x321E), (0x3220, 0x3247),
        (0x3250, 0xA48C), (0xA490, 0xA4C6), (0xA960, 0xA97C), (0xAC00, 0xD7A3),
        (0xF900, 0xFAFF), (0xFE10, 0xFE19), (0xFE30, 0xFE52), (0xFE54, 0xFE66),
        (0xFE68, 0xFE6B), (0xFF01, 0xFF60), (0xFFE0, 0xFFE6), (0x16FE0, 0x16FE4),
        (0x16FF0, 0x16FF6), (0x17000, 0x18CD5), (0x18CFF, 0x18D1E), (0x18D80, 0x18DF2),
        (0x1AFF0, 0x1AFF3), (0x1AFF5, 0x1AFFB), (0x1AFFD, 0x1AFFE), (0x1B000, 0x1B122),
        (0x1B132, 0x1B132), (0x1B150, 0x1B152), (0x1B155, 0x1B155), (0x1B164, 0x1B167),
        (0x1B170, 0x1B2FB), (0x1D300, 0x1D356), (0x1D360, 0x1D376), (0x1F004, 0x1F004),
        (0x1F0CF, 0x1F0CF), (0x1F18E, 0x1F18E), (0x1F191, 0x1F19A), (0x1F200, 0x1F202),
        (0x1F210, 0x1F23B), (0x1F240, 0x1F248), (0x1F250, 0x1F251), (0x1F260, 0x1F265),
        (0x1F300, 0x1F320), (0x1F32D, 0x1F335), (0x1F337, 0x1F37C), (0x1F37E, 0x1F393),
        (0x1F3A0, 0x1F3CA), (0x1F3CF, 0x1F3D3), (0x1F3E0, 0x1F3F0), (0x1F3F4, 0x1F3F4),
        (0x1F3F8, 0x1F43E), (0x1F440, 0x1F440), (0x1F442, 0x1F4FC), (0x1F4FF, 0x1F53D),
        (0x1F54B, 0x1F54E), (0x1F550, 0x1F567), (0x1F57A, 0x1F57A), (0x1F595, 0x1F596),
        (0x1F5A4, 0x1F5A4), (0x1F5FB, 0x1F64F), (0x1F680, 0x1F6C5), (0x1F6CC, 0x1F6CC),
        (0x1F6D0, 0x1F6D2), (0x1F6D5, 0x1F6D8), (0x1F6DC, 0x1F6DF), (0x1F6EB, 0x1F6EC),
        (0x1F6F4, 0x1F6FC), (0x1F7E0, 0x1F7EB), (0x1F7F0, 0x1F7F0), (0x1F90C, 0x1F93A),
        (0x1F93C, 0x1F945), (0x1F947, 0x1F9FF), (0x1FA70, 0x1FA7C), (0x1FA80, 0x1FA8A),
        (0x1FA8E, 0x1FAC6), (0x1FAC8, 0x1FAC8), (0x1FACD, 0x1FADC), (0x1FADF, 0x1FAEA),
        (0x1FAEF, 0x1FAF8), (0x20000, 0x2FFFD), (0x30000, 0x3FFFD)
    ]
}
