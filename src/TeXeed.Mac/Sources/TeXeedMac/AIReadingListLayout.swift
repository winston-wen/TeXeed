import AppKit
import CoreText

extension NSAttributedString.Key {
    static let texeedAnswerList = Self("TeXeed.AIAnswerList")
    static let texeedAnswerListMarker = Self("TeXeed.AIAnswerListMarker")
    static let texeedAnswerListBaseline = Self("TeXeed.AIAnswerListBaseline")
    static let texeedAnswerListBreak = Self("TeXeed.AIAnswerListBreak")
}

@MainActor
final class AIReadingListItem: NSObject {
    static let bulletSize: CGFloat = 5.203
    static let bulletLeft: CGFloat = -20.779
    static let bulletCenterLift: CGFloat = 6.5045
    static let periodRightGap: CGFloat = 15.414

    let range: NSRange
    let group: Int
    let level: Int
    let leading: CGFloat
    let number: Int?
    let color: NSColor
    private lazy var label: CTLine? = number.map {
        CTLineCreateWithAttributedString(NSAttributedString(string: "\($0).", attributes: [
            .font: AIReadingTypography.body,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
        ]))
    }

    private init(range: NSRange, item: AIAnswerListItem, color: NSColor) {
        self.range = range
        group = item.group
        level = item.level
        leading = CGFloat(item.leading)
        number = item.number
        self.color = color
    }

    static func install(_ projected: [(NSRange, AIAnswerListItem)], into content: NSMutableAttributedString,
                        color: NSColor) -> Bool {
        let text = content.mutableString
        let items = projected.compactMap { range, projected -> AIReadingListItem? in
            guard range.length > 0, NSMaxRange(range) <= text.length else { return nil }
            return .init(range: text.lineRange(for: range), item: projected, color: color)
        }
        guard !items.isEmpty else { return false }
        let edges = items.flatMap { item in
            [(offset: item.range.location, opening: true, item: item),
             (offset: NSMaxRange(item.range), opening: false, item: item)]
        }.sorted {
            if $0.offset != $1.offset { return $0.offset < $1.offset }
            if $0.opening != $1.opening { return !$0.opening }
            return $0.item.level < $1.item.level
        }
        var active: [AIReadingListItem] = []
        var cursor = edges[0].offset
        for edge in edges {
            if !active.isEmpty && edge.offset > cursor {
                content.addAttribute(.texeedAnswerList, value: active, range: .init(location: cursor, length: edge.offset - cursor))
            }
            cursor = edge.offset
            if edge.opening { active.append(edge.item) }
            else { active.removeAll { $0 === edge.item } }
        }
        for item in items {
            content.addAttribute(.texeedAnswerListMarker, value: item,
                                 range: NSRange(location: item.range.location, length: 1))
        }
        return true
    }

    static func draw(visible: NSRange, storage: NSTextStorage, layout: NSLayoutManager, origin: NSPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        storage.enumerateAttribute(.texeedAnswerListMarker, in: visible) { raw, range, _ in
            guard let item = raw as? AIReadingListItem else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let position = layout.location(forGlyphAt: glyph)
            let x = origin.x + line.minX + position.x
            let baseline = origin.y + line.minY + position.y
            if let label = item.label {
                let ink = CTLineGetBoundsWithOptions(label, .useGlyphPathBounds)
                context.saveGState()
                context.translateBy(x: x - periodRightGap - ink.maxX, y: baseline)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity
                context.textPosition = .zero
                CTLineDraw(label, context)
                context.restoreGState()
            } else {
                item.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: x + bulletLeft, y: baseline - bulletCenterLift - bulletSize / 2,
                                            width: bulletSize, height: bulletSize)).fill()
            }
        }
    }
}
