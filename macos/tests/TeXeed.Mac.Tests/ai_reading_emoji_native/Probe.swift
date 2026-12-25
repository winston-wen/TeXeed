import AppKit
import CoreText

@main @MainActor enum ReadingEmojiProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        do { try run() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    static func run() throws {
        _ = NSApplication.shared
        let target = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fallbackOnly = CommandLine.arguments.contains("--twemoji")
        let expectedFace = fallbackOnly ? "TeXeedTwemojiVector" : "NotoColorEmoji"
        let body = AIReadingTypography.body
        let attributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.black]
        let text = "中文字 A 🗨️ 💬 🧪 👩🏽‍💻"
        let styled = AIReadingTypography.chatText(text, attributes: attributes)
        try check(styled.string == text, "the buffer no longer has the original Unicode")
        let letters = styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try check(letters?.fontName == body.fontName, "colour font escaped into Chinese text")
        let axis = 0.1875 * body.pointSize
        var rows: [[String: Any]] = []
        for token in ["🗨️", "💬", "🧪", "👩🏽‍💻"] {
            let range = (text as NSString).range(of: token)
            let run = styled.attributedSubstring(from: range)
            let face = try required(run.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, "colour font")
            let ct = face as CTFont
            let advance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(run), nil, nil, nil)
            let drawing = ink(run)
            try check(face.fontName == expectedFace && CTFontCopyTable(ct, 0x434f4c52, []) != nil
                      && CTFontCopyTable(ct, 0x73626978, []) == nil && CTFontCopyTable(ct, 0x43424454, []) == nil,
                      "\(token) used \(face.fontName), not \(expectedFace) without bitmap tables")
            try check(abs(advance - body.pointSize) < 0.1 && abs(drawing.midY - axis) < 0.2,
                      "\(token) has a different text advance or painted axis: \(advance), \(drawing), \(axis)")
            rows.append(["text": token, "font": face.fontName, "advance": advance,
                         "ink": [drawing.minX,drawing.minY,drawing.width,drawing.height], "axis": axis])
        }
        let unassignedInFont = AIReadingTypography.chatText("🫪", attributes: attributes)
        let missing = try required(unassignedInFont.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, "outline fallback")
        try check(missing.fontName == "LastResort" && unassignedInFont.string == "🫪", "missing glyph fell back to \(missing.fontName)")
        let link = AIReadingTypography.chatText("🗨️", attributes: attributes, emojiRole: .link)
        let linkAxis = ink(AIReadingTypography.chatText("中", attributes: attributes)).midY
        try check(abs(ink(link).midY - linkAxis) < 0.2, "link did not track the neighboring ink axis")
        let monoInk = NSColor(srgbRed: 0.75, green: 0.55, blue: 0.1, alpha: 1)
        let preview = AIReadingTypography.chatText("🗨️", attributes: [.font:body, .foregroundColor:monoInk], emojiRole: .preview)
        let previewFace = try required(preview.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, "preview font") as CTFont
        try check((CTFontCopyPostScriptName(previewFace) as String).hasPrefix("TeXeedEmojiPreview") &&
                  CTFontCopyTable(previewFace, 0x434f4c52, []) == nil &&
                  preview.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == monoInk &&
                  abs(ink(preview).height - 0.845*body.pointSize) < 0.2 &&
                  abs(ink(preview).midY - 0.352*body.pointSize) < 0.2,
                  "preview still uses color glyphs or is not aligned to the citation")
        rows.append(["role": "link", "axis": ink(link).midY, "targetAxis": linkAxis])
        rows.append(["role": "preview", "axis": ink(preview).midY, "inkWidth": ink(preview).width,
                     "inkHeight": ink(preview).height, "font": CTFontCopyPostScriptName(previewFace) as String])

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 110))
        view.backgroundColor = .white
        let sample = NSMutableAttributedString(attributedString: styled)
        sample.append(NSAttributedString(string: "\n引用 ", attributes: attributes))
        sample.append(preview)
        view.textStorage?.setAttributedString(sample)
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        let pdf = view.dataWithPDF(inside: view.bounds)
        let dictionary = String(decoding: pdf, as: UTF8.self)
        try check(dictionary.range(of: "/Subtype\\s*/Image", options: .regularExpression) == nil,
                  "rendered colour glyphs were emitted as PDF image XObjects")
        try pdf.write(to: target.appendingPathComponent(fallbackOnly ? "twemoji-reader.pdf" : "noto-reader.pdf"))
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            .write(to: target.appendingPathComponent(fallbackOnly ? "twemoji-ink.json" : "noto-ink.json"))
        print("PASS \(expectedFace) vector glyphs, Unicode, advance and ink axes")
    }

    static func ink(_ value: NSAttributedString) -> CGRect {
        CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(value), .useGlyphPathBounds)
    }

    static func required<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "missing \(label)") }
        return value
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
        if !condition() { throw Failure(errorDescription: message()) }
    }
}
