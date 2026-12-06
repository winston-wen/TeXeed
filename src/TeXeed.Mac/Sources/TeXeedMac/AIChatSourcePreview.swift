import AppKit

struct AIChatSourceReference {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^([\w./\\ -]+\.(?:tex|md))(?::(\d+)(?:[–—-]\d+)?)?$"#
    )

    let label: String
    let relativePath: String
    let line: Int?

    init?(_ label: String) {
        let text = label as NSString
        guard let match = Self.pattern.firstMatch(in: label, options: [.anchored],
                                                range: NSRange(location: 0, length: text.length)),
              match.range.length == text.length else { return nil }
        self.label = label
        relativePath = text.substring(with: match.range(at: 1)).replacingOccurrences(of: "\\", with: "/")
        let lineRange = match.range(at: 2)
        line = lineRange.location == NSNotFound ? nil : Int32(text.substring(with: lineRange)).map(Int.init)
    }

    func matches(_ file: ProjectFile) -> Bool {
        guard file.isEditable else { return false }
        let path = file.relativePath.replacingOccurrences(of: "\\", with: "/")
        return path == relativePath || String(path.split(separator: "/").last ?? "") == relativePath
    }
}

@MainActor
final class AIChatSourcePreview: NSWindow {
    private let editor = SourceEditor(frame: .zero)
    private let sourceLine: Int?

    init(reference: AIChatSourceReference, file: ProjectFile, text: String, dark: Bool) {
        sourceLine = reference.line
        super.init(contentRect: NSRect(x: 0, y: 0, width: 760, height: 568),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "当前项目源码 · " + reference.label
        isReleasedWhenClosed = false
        collectionBehavior.insert(.fullScreenAuxiliary)
        minSize = NSSize(width: 320, height: 250)
        editor.darkTheme = dark
        editor.isEditable = false
        editor.applySourceFont(.init(family: SourceFontPreferences.defaultFamily, pointSize: 14))
        contentView = editor
        editor.openDocument(path: file.path, text: text, presentMarkdown: false)
    }

    func revealSource() {
        if let sourceLine { editor.selectPreviewLine(sourceLine) }
        else { editor.focus() }
    }

    override func close() {
        parent?.removeChildWindow(self)
        super.close()
    }
}
