import AppKit
import CoreText

/// Lay out emoji as real graphemes. Only outline and layered-color faces are
/// allowed here; the system's Apple Color Emoji face has bitmap glyphs.
@MainActor enum AIReadingEmoji {
    enum Role {
        case body, link, preview, itemLabel
    }

    private struct Glyph {
        let face: CTFont
        let advance: CGFloat
        let inkCenter: CGFloat
        let inkHeight: CGFloat
    }

    private struct FaceSize: Hashable {
        let face: String
        let points: CGFloat
    }

    private static let probeSize: CGFloat = 18
    private static let colorTag: CTFontTableTag = 0x434f4c52 // COLR
    private static let bitmapTags: [CTFontTableTag] = [0x73626978, 0x43424454, 0x45424454, 0x62646174] // sbix, CBDT, EBDT, bdat
    private static let primary = colorFace("Noto-COLRv1")
    private static let secondary = colorFace("TeXeedTwemojiVector")

    private static func colorFace(_ name: String) -> CTFont? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Assets/Fonts"),
              let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [NSFontDescriptor])?.first
        else { return nil }
        let font = CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, probeSize, nil)
        guard CTFontCopyTable(font, colorTag, []) != nil,
              bitmapTags.allSatisfy({ CTFontCopyTable(font, $0, []) == nil }) else { return nil }
        return font
    }
    private static let monochrome: CTFont? = {
        guard let url = Bundle.main.url(forResource: "TeXeedEmojiPreview", withExtension: "ttf", subdirectory: "Assets/Fonts"),
              let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [NSFontDescriptor])?.first
        else { return nil }
        let font = CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, probeSize, nil)
        return CTFontCopyTable(font, colorTag, []) == nil && bitmapTags.allSatisfy({ CTFontCopyTable(font, $0, []) == nil })
            ? font : nil
    }()
    private static let fallback = NSFont(name: "LastResort", size: probeSize).flatMap { face -> CTFont? in
        let font = face as CTFont
        return bitmapTags.allSatisfy({ CTFontCopyTable(font, $0, []) == nil }) ? font : nil
    }

    private static let aliases: Set<String> = {
        guard let index = Bundle.main.url(forResource: "index", withExtension: "json", subdirectory: "Assets/Emoji"),
              let data = try? Data(contentsOf: index),
              let sequences = try? JSONDecoder().decode([String:[Int]].self, from: data)
        else { return ["🗨"] }
        return Set(sequences.keys)
    }()

    private static var metrics: [String: Glyph] = [:]
    private static var unsupported: Set<String> = []
    private static var sizes: [FaceSize: NSFont] = [:]
    private static var axes: [String: CGFloat] = [:]

    static func style(_ text: String, attributes: [NSAttributedString.Key: Any], role: Role = .body) -> NSAttributedString {
        guard mightContainEmoji(text) else {
            return NSAttributedString(string: text, attributes: attributes)
        }
        var modified: NSMutableAttributedString?
        var start = 0
        let body = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: probeSize)
        for character in text {
            let range = NSRange(location: start, length: character.utf16.count)
            start = NSMaxRange(range)
            guard let scalar = character.unicodeScalars.first, scalar.properties.isEmoji else { continue }
            if scalar.value < 0x80 && range.length == 1 { continue }
            let spelling = String(character)
            let glyph: Glyph?
            if character.unicodeScalars.contains("\u{FE0E}") {
                let plain = CTLineCreateWithAttributedString(NSAttributedString(string: spelling, attributes: [.font: body]))
                guard let runs = CTLineGetGlyphRuns(plain) as? [CTRun],
                      runs.contains(where: { run in
                          guard let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont else { return false }
                          return bitmapTags.contains { CTFontCopyTable(face as CTFont, $0, []) != nil }
                      }) else { continue }
                glyph = fallback.flatMap { shape(spelling, in: $0) }
            } else {
                guard scalar.properties.isEmojiPresentation || character.unicodeScalars.contains("\u{FE0F}") ||
                      character.unicodeScalars.contains("\u{20E3}") || aliases.contains(spelling) else { continue }
                glyph = resolve(spelling, monochrome: role == .preview)
            }
            guard let glyph else { continue }
            if modified == nil { modified = NSMutableAttributedString(string: text, attributes: attributes) }
            let pointSize: CGFloat
            let inkAxis: CGFloat
            switch role {
            case .body:
                pointSize = probeSize * body.pointSize / glyph.advance
                inkAxis = 0.1875 * body.pointSize
            case .link:
                pointSize = probeSize * body.pointSize / glyph.advance
                inkAxis = axis(for: body)
            case .itemLabel:
                // Segoe UI Emoji advances 17.849 DIP at the popup label’s 13 DIP.
                pointSize = probeSize * body.pointSize * 1.373 / glyph.advance
                inkAxis = axis(for: body)
            case .preview:
                pointSize = probeSize * 0.845 * body.pointSize / glyph.inkHeight
                inkAxis = 0.352 * body.pointSize
            }
            let face = CTFontCopyPostScriptName(glyph.face) as String
            let size = FaceSize(face: face, points: pointSize)
            let font: NSFont
            if let cached = sizes[size] { font = cached }
            else {
                font = CTFontCreateCopyWithAttributes(glyph.face, pointSize, nil, nil) as NSFont
                if sizes.count >= 64 { sizes.removeAll(keepingCapacity: true) }
                sizes[size] = font
            }
            let base = (attributes[.baselineOffset] as? NSNumber)?.doubleValue ?? 0
            let offset = base + inkAxis - glyph.inkCenter * pointSize / probeSize
            modified?.addAttributes([.font: font, .baselineOffset: offset], range: range)
        }
        return modified ?? NSAttributedString(string: text, attributes: attributes)
    }

    private static func resolve(_ spelling: String, monochrome preview: Bool) -> Glyph? {
        let key = preview ? "\0" + spelling : spelling
        if let cached = metrics[key] { return cached }
        if unsupported.contains(key) { return nil }
        if metrics.count >= 256 || unsupported.count >= 256 {
            metrics.removeAll(keepingCapacity: true)
            unsupported.removeAll(keepingCapacity: true)
        }
        let found: Glyph?
        if preview {
            found = monochrome.flatMap { shape(spelling, in: $0) }
        } else if spelling.unicodeScalars.count == 2 && spelling.unicodeScalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
            // Quartz flattens the Noto regional flags into images when drawing a PDF.
            found = secondary.flatMap { shape(spelling, in: $0) } ?? monochrome.flatMap { shape(spelling, in: $0) }
        } else {
            found = primary.flatMap { shape(spelling, in: $0) } ?? secondary.flatMap { shape(spelling, in: $0) }
        }
        if let found {
            metrics[key] = found
            return found
        }
        if let fallback, let glyph = shape(spelling, in: fallback) {
            metrics[key] = glyph
            return glyph
        }
        unsupported.insert(key)
        return nil
    }

    // Preserve all existing attributes, TextKit ranges and the original Unicode.
    // Restrict interactive updates to the edited paragraph.
    static func styleEditor(_ text: NSMutableAttributedString, in requested: NSRange? = nil) {
        let source = text.string as NSString
        let range = requested.map { source.rangeOfComposedCharacterSequences(for: $0) }
            ?? NSRange(location: 0, length: source.length)
        guard range.length > 0 else { return }
        let value = source.substring(with: range)
        guard mightContainEmoji(value) else { return }
        var index = range.location
        for cluster in value {
            let extent = NSRange(location: index, length: cluster.utf16.count)
            index += extent.length
            guard cluster.unicodeScalars.first?.properties.isEmoji == true,
                  !cluster.isASCII, let base = text.attribute(.font, at: extent.location, effectiveRange: nil) as? NSFont,
                  let font = editorFont(String(cluster), base: base) else { continue }
            text.addAttribute(.font, value: font, range: extent)
        }
    }

    static func editorFont(_ cluster: String, base: NSFont) -> NSFont? {
        guard mightContainEmoji(cluster), !base.fontName.contains("NotoColorEmoji"),
              !base.fontName.contains("Twemoji") else { return nil }
        let styled = style(cluster, attributes: [.font: base])
        guard let font = styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font != base else { return nil }
        return font
    }

    static func refreshEditor(_ editor: NSTextView) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage, storage.length > 0 else { return }
        let range = (storage.string as NSString).lineRange(for: editor.selectedRange())
        styleEditor(storage, in: range)
    }

    private static func mightContainEmoji(_ text: String) -> Bool {
        var previous: UInt8 = 0
        for byte in text.utf8 {
            // Astral emoji, the BMP emoji blocks, keycap and presentation
            // selectors. Ordinary CJK and ASCII need no grapheme walk.
            if byte == 0xf0 || previous == 0xef && byte == 0xb8 ||
                previous == 0xe2 && (byte == 0x83 || (0x8c...0xaf).contains(byte)) { return true }
            previous = byte
        }
        return false
    }

    private static func shape(_ spelling: String, in face: CTFont) -> Glyph? {
        let name = CTFontCopyPostScriptName(face) as String
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: spelling, attributes: [.font: face as NSFont]))
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty,
              runs.allSatisfy({ run in
                  (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName].flatMap { $0 as? NSFont }?.fontName == name
                      && CTRunGetGlyphCount(run) > 0
              })
        else { return nil }
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard advance > 0, !ink.isEmpty else { return nil }
        return Glyph(face: face, advance: advance, inkCenter: ink.midY, inkHeight: ink.height)
    }

    private static func axis(for font: NSFont) -> CGFloat {
        let key = "\(font.fontName)/\(font.pointSize)"
        if let axis = axes[key] { return axis }
        let sample = NSAttributedString(string: "中", attributes: [.font:font])
        let box = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(sample), .useGlyphPathBounds)
        let value = box.isEmpty ? font.pointSize * 0.36 : box.midY
        if axes.count >= 32 { axes.removeAll(keepingCapacity: true) }
        axes[key] = value
        return value
    }
}
