import AppKit

// Run from an isolated app bundle containing the release Assets directory.
@main @MainActor private enum EditorEmojiProbe {
    static func main() {
        _ = NSApplication.shared
        let source = "文A👩‍💻👍🏽👩‍👩‍👧‍👦1️⃣文B"
        let plain = NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)
        let text = NSMutableAttributedString(string: source, attributes: [.font: plain])
        AIReadingEmoji.styleEditor(text)
        let first = NSAttributedString(attributedString: text)
        AIReadingEmoji.styleEditor(text)
        precondition(text.isEqual(to: first) && text.string.utf16.elementsEqual(source.utf16))
        var offset = 0
        for character in source {
            var span = NSRange()
            let face = text.attribute(.font, at: offset, effectiveRange: &span) as? NSFont
            precondition(NSMaxRange(span) >= offset + character.utf16.count)
            if character.utf16.count > 1 {
                precondition(face?.fontName.contains("Emoji") == true || face?.fontName.contains("Twemoji") == true)
            } else { precondition(face == plain) }
            offset += character.utf16.count
        }
        let image = NSImage(size: NSSize(width: 320, height: 60))
        image.lockFocus()
        text.draw(at: NSPoint(x: 4, y: 14))
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        var colored = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   color.alphaComponent > 0.7 && color.saturationComponent > 0.3 { colored += 1 }
            }
        }
        precondition(colored > 30)
        print("PASS editor emoji graphemes, text preservation and repeated layout, colored pixels", colored)
    }
}
