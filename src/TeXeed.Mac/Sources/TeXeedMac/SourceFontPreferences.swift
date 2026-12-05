import AppKit

struct SourceFontPreferences: Codable, Equatable {
    static let defaultFamily = "Sarasa Mono SC, Cascadia Code, Consolas, Microsoft YaHei"
    static let defaults = SourceFontPreferences(family: defaultFamily, pointSize: 15)
    static let validSizes = 10.0...30.0
    private static let key = "sourceFontPreferences"

    var family: String
    var pointSize: Double

    init(family: String, pointSize: Double) {
        let name = family.trimmingCharacters(in: .whitespacesAndNewlines)
        self.family = name.isEmpty ? Self.defaultFamily : name
        self.pointSize = pointSize
    }

    static func load(from storage: UserDefaults) -> SourceFontPreferences {
        guard let data = storage.data(forKey: key),
              let saved = try? JSONDecoder().decode(SourceFontPreferences.self, from: data),
              validSizes.contains(saved.pointSize) else { return defaults }
        return SourceFontPreferences(family: saved.family, pointSize: saved.pointSize)
    }

    func save(to storage: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { storage.set(data, forKey: Self.key) }
    }

    @MainActor
    func font(dark: Bool) -> NSFont {
        for value in family.split(separator: ",") {
            let name = value.trimmingCharacters(in: .whitespaces)
            if name.caseInsensitiveCompare("Sarasa Mono SC") == .orderedSame {
                if dark, let light = NSFont(name: "Sarasa-Mono-SC-Light", size: pointSize) { return light }
                if let regular = NSFont(name: "Sarasa-Mono-SC-Regular", size: pointSize) { return regular }
            }
            if let face = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: pointSize)
                ?? NSFont(name: name, size: pointSize) { return face }
        }
        return .monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }
}

@MainActor
final class SourceFontControls: NSObject, NSTextFieldDelegate {
    let family: NSComboBox = SourceFontFamilyBox()
    let size = NSTextField()
    private let sizeHint = NSTextField(labelWithString: "字号须为 10–30。")
    private var pointSize: Double?
    var onValidationChanged: (() -> Void)?

    init(preferences: SourceFontPreferences) {
        pointSize = preferences.pointSize
        super.init()
        family.completes = true
        family.stringValue = preferences.family
        family.setAccessibilityLabel("编辑器字体")
        size.stringValue = preferences.pointSize.formatted(
            .number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...12)))
        size.setAccessibilityLabel("编辑器字号")
        size.delegate = self
        sizeHint.textColor = .systemRed
        sizeHint.isHidden = true
    }

    var sizeRow: NSView {
        size.widthAnchor.constraint(equalToConstant: 65).isActive = true
        return NSStackView(views: [size, sizeHint])
    }

    var hasValidSize: Bool { pointSize != nil }

    var preferences: SourceFontPreferences? {
        pointSize.map { SourceFontPreferences(family: text(in: family), pointSize: $0) }
    }

    private func text(in field: NSTextField) -> String {
        (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
    }

    func controlTextDidChange(_ notification: Notification) {
        let value = text(in: size).trimmingCharacters(in: .whitespacesAndNewlines)
        let isDecimal = value.range(of: #"^\+?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil
        pointSize = isDecimal ? Double(value).flatMap { SourceFontPreferences.validSizes.contains($0) ? $0 : nil } : nil
        sizeHint.isHidden = hasValidSize
        onValidationChanged?()
    }
}

@MainActor
private final class SourceFontFamilyBox: NSComboBox {
    private var hasLoadedFamilies = false

    override class var cellClass: AnyClass? {
        get { SourceFontFamilyCell.self }
        set {}
    }

    override func becomeFirstResponder() -> Bool {
        loadFamilies()
        return super.becomeFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        loadFamilies()
        super.mouseDown(with: event)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        loadFamilies()
        return super.accessibilityPerformShowMenu()
    }

    private func loadFamilies() {
        guard !hasLoadedFamilies else { return }
        hasLoadedFamilies = true
        let families = NSFontManager.shared.availableFontFamilies.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        addItems(withObjectValues: families)
    }
}

private final class SourceFontFamilyCell: NSComboBoxCell {
    override func completedString(_ string: String) -> String? {
        if objectValues.contains(where: { ($0 as? String)?.caseInsensitiveCompare(string) == .orderedSame }) {
            return string
        }
        return super.completedString(string)
    }
}
