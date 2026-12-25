import AppKit
import CoreText

@MainActor
enum AIReadingTypography {
    static let bodySize: CGFloat = 18
    nonisolated static let bodyCharacterBaseline: CGFloat = 18.45
    nonisolated static let naturalLineHeight: CGFloat = 23.4
    static let chatBubble = "🗨️"
    nonisolated static let lineHeight: CGFloat = 28.125
    // WPF formats block line heights in integral text units (300 per DIP).
    // Retain the nominal height for controls, which do not accumulate text-line advances.
    nonisolated static let answerLineHeight = (lineHeight * 300).rounded() / 300
    nonisolated static let inlineMathLineHeight = (lineHeight * 300).rounded(.down) / 300
    static let paragraphGap: CGFloat = 10
    static let code = codeFont(size: 14)
    static let activityCode = AIBranchNavigationTypography.withChineseFallback(codeFont(size: 13, light: true), light: true)
    static let approvalCode: NSFont = {
        let path = Bundle.main.url(forResource: "CascadiaCode", withExtension: "ttf", subdirectory: "Assets/Fonts")
        let descriptors = path.flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [NSFontDescriptor] }
        let face = descriptors?.first {
            ($0.object(forKey: .name) as? String) == "CascadiaCode-Regular"
        }
        let regular = face.map { CTFontCreateWithFontDescriptor($0 as CTFontDescriptor, 13, nil) as NSFont }
            ?? NSFont(name: "CascadiaCode-Regular", size: 13) ?? NSFont(name: "Consolas", size: 13)
            ?? codeFont(size: 13)
        return AIBranchNavigationTypography.withChineseFallback(regular)
    }()
    static let inlineCodeSidePadding: CGFloat = 4.365
    static let inlineCodePaddingFont = NSFont(name: "ArialMT", size: 2 * inlineCodeSidePadding)
        ?? .systemFont(ofSize: 2 * inlineCodeSidePadding)

    private static let codeFaces: [NSFontDescriptor] = {
        guard let file = Bundle.main.url(forResource: "CascadiaMono", withExtension: "ttf", subdirectory: "Assets/Fonts")
        else { return [] }
        return CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [NSFontDescriptor] ?? []
    }()

    private static func codeFont(size: CGFloat, light: Bool = false) -> NSFont {
        let name = light ? "CascadiaMono-Regular_Light" : "CascadiaMono-Regular"
        if let descriptor = codeFaces.first(where: { $0.object(forKey: .name) as? String == name }) {
            let font = CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, size, nil) as NSFont
            if font.fontName == name { return font }
        }
        return NSFont(name: light ? "CascadiaMono-Light" : name, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: light ? .light : .regular)
    }
    static func emphasisColor(dark: Bool) -> NSColor {
        let rgb = dark ? (85.0, 199.0, 238.0) : (0.0, 107.0, 102.0)
        return NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
    }
    static let displayEquationNumber = NSFont(name: "Times New Roman", size: 13)
        ?? NSFont(name: "Times-Roman", size: 13) ?? .systemFont(ofSize: 13)
    private static let chineseFontName = "HiraginoSansGB-W3"
    static let foldHint = NSFont(name: chineseFontName, size: 12.8) ?? .systemFont(ofSize: 12.8)

    static let body: NSFont = {
        if let url = Bundle.main.url(forResource: "IBMPlexSans-Regular", withExtension: "otf", subdirectory: "Assets/Fonts") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        let latin = NSFont(name: "IBMPlexSans", size: bodySize) ?? .systemFont(ofSize: bodySize)
        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: Int(kStylisticAlternativesType),
                                NSFontDescriptor.FeatureKey.selectorIdentifier: Int(kStylisticAltFourOnSelector)]]
        ]
        if let chinese = NSFont(name: chineseFontName, size: bodySize) {
            attributes[.cascadeList] = [chinese.fontDescriptor]
        }
        return NSFont(descriptor: latin.fontDescriptor.addingAttributes(attributes), size: bodySize) ?? latin
    }()

    static let timestamp = NSFont(descriptor: body.fontDescriptor, size: 13) ?? .systemFont(ofSize: 13)

    static func timestampText(_ text: String, color: NSColor) -> NSAttributedString {
        chatText(text, attributes: [.font: timestamp, .foregroundColor: color])
    }

    static let obliqueBody: NSFont = {
        // The reading font supplies only a regular face. Shear its vector
        // outlines, including Core Text's cascaded Chinese glyphs.
        var matrix = CGAffineTransform(a: 1, b: 0, c: 87.0 / 256.0, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(body as CTFont, bodySize, &matrix, nil) as NSFont
    }()

    static func chatText(_ text: String, attributes: [NSAttributedString.Key: Any], emojiRole: AIReadingEmoji.Role = .body) -> NSAttributedString {
        AIReadingEmoji.style(text, attributes: attributes, role: emojiRole)
    }

    static func inkBounds(for text: NSAttributedString) -> CGRect {
        CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(text), .useGlyphPathBounds)
    }

    static func headingNumberOffset(_ number: String, before title: String,
                                    attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        let letters = title.drop(while: { !$0.isLetter })
        guard let first = letters.first else { return 0 }
        func isHan(_ character: Character) -> Bool {
            character.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) ||
                (0xF900...0xFAFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }
        }
        let han = isHan(first)
        let word = String(letters.prefix(while: { $0.isLetter && isHan($0) == han }))
        let text = inkBounds(for: chatText(word, attributes: attributes))
        let marker = inkBounds(for: chatText(number, attributes: attributes))
        guard !text.isEmpty, !marker.isEmpty else { return 0 }
        return text.midY - marker.midY - bodySize * 0.035
    }
}
