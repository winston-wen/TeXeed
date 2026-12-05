import AppKit
import CoreText

@MainActor
enum AIReadingTypography {
    static let bodySize: CGFloat = 18
    static let lineHeight: CGFloat = 28.125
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
}
