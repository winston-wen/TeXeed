import AppKit
import CoreText

@MainActor enum AIComposerTypography {
    static let size: CGFloat = 15
    private static let regularName = "Sarasa-Mono-SC-Regular"
    private static let lightName = "Sarasa-Mono-SC-Light"

    private static let collection = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Fonts/Sarasa-SuperTTC.ttc")

    private static func sarasa(_ name: String) -> NSFont? {
        if let installed = NSFont(name: name, size: size) { return installed }
        // Open the named face directly when AppKit hasn't indexed the local collection.
        // No font registration or change to the user's collection is needed.
        guard FileManager.default.isReadableFile(atPath: collection.path) else { return nil }
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontNameAttribute: name, kCTFontURLAttribute: collection
        ] as CFDictionary)
        let face = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
        return face.fontName == name ? face : nil
    }

    private static let regular = sarasa(regularName)
    private static let light = sarasa(lightName)

    static func sarasaFont(dark: Bool, pointSize: CGFloat) -> NSFont? {
        guard let face = (dark ? light : nil) ?? regular else { return nil }
        return pointSize == size ? face : CTFontCreateCopyWithAttributes(face, pointSize, nil, nil) as NSFont
    }

    static func baseline(for font: NSFont?) -> CGFloat? {
        guard let name = font?.fontName, name == regularName || name == lightName else { return nil }
        // Windows lays out the same 15-DIP faces on a 20-DIP row at this baseline.
        return 15.44
    }

    static func font(dark: Bool) -> NSFont {
        sarasaFont(dark: dark, pointSize: size) ?? NSFont(name: "CascadiaCode", size: size)
            ?? NSFont(name: "Consolas", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
