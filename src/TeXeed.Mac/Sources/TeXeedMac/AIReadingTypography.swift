import AppKit
import CoreText

@MainActor
enum AIReadingTypography {
    static let bodySize: CGFloat = 18
    static let chatBubble = "💬"
    static let lineHeight: CGFloat = 28.125
    private static let chineseFontName = "HiraginoSansGB-W3"
    private static let chatBubbles = try? NSRegularExpression(pattern: "[💬🗨]\\uFE0F?")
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

    static func chatText(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let ordinary = NSAttributedString(string: text, attributes: attributes)
        guard text.utf8.contains(0xf0), let chatBubbles else { return ordinary }
        let range = NSRange(location: 0, length: ordinary.length)
        let matches = chatBubbles.matches(in: text, range: range)
        let pointSize = (attributes[.font] as? NSFont)?.pointSize ?? bodySize
        guard !matches.isEmpty, let font = NSFont(name: "AppleColorEmoji", size: pointSize) else { return ordinary }
        let styled = NSMutableAttributedString(attributedString: ordinary)
        for match in matches { styled.addAttribute(.font, value: font, range: match.range) }
        return styled
    }

}
