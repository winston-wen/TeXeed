import AppKit

private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@main @MainActor
struct Probe {
    static func main() {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited), !app.isActive else { exit(2) }
        Task {
            do {
                try await run()
                print("PASS native Markdown table")
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func check(_ expected: Bool, _ message: String) throws {
        guard expected else { throw Failure(message) }
    }

    static func key(_ code: UInt16, _ char: String, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                       windowNumber: window.windowNumber, context: nil, characters: char,
                       charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)!
    }

    static func run() async throws {
        let imageRow = "| 记事 | ![插图](sample.png) |"
        var document = "前文🧮\r\n\r\n| 项目 | 数量 |\r\n| --- | ---: |\r\n| 纸笔 | 空格 |\r\n\(imageRow)\r\n\r\n后文\r\n"
        let original = document
        var request = BridgeRequest("markdownLayout")
        request.text = document
        let layout: MarkdownEditorLayout = try await Bridge.required(request)
        guard let model = layout.tables?.first else { throw Failure("bridge did not return the fixture table") }
        let palette = Palette(dark: false)
        let font = NSFont.systemFont(ofSize: 15)
        let window = NSWindow(contentRect: NSRect(x: -2000, y: 100, width: 540, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let native = MarkdownNativeTable(frame: NSRect(x: 16, y: 20, width: 260, height: 400))
        window.contentView!.addSubview(native)
        let sample = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("sample.png")
        native.loadImage = { $0 == "sample.png" ? NSImage(contentsOf: sample) : nil }
        native.display(model, width: 260, palette: palette, font: font)
        let heightBefore = native.preferredHeight
        guard let table = native.subviews.first as? AIReadingTable,
              let manager = table.textView.layoutManager,
              let container = table.textView.textContainer else { throw Failure("native TextKit scroller missing") }
        guard let rendered = table.textView.textStorage else { throw Failure("native table text storage missing") }
        func imageWidth() -> CGFloat? {
            var width: CGFloat?
            rendered.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rendered.length)) { object, _, stop in
                guard let attachment = object as? NSTextAttachment, let image = attachment.image, image.size.width > 1 else { return }
                width = attachment.bounds.width
                stop.pointee = true
            }
            return width
        }
        try check(abs((imageWidth() ?? 0) - 112) < 0.5, "local Markdown image did not fit inside the 130-point column")
        var edits: [String] = []
        var returnedLocations: [Int] = []
        var errors: [String] = []
        native.onApplyEdit = { start, previous, patch, replacement, new, _ in
            let rawRange = NSRange(location: start, length: previous.utf16.count)
            let source = document as NSString
            guard source.length >= NSMaxRange(rawRange), source.substring(with: rawRange) == previous,
                  NSMaxRange(patch) <= rawRange.length else { return false }
            let applied = source.replacingCharacters(in: NSRange(location: start + patch.location, length: patch.length),
                                                      with: replacement)
            guard (applied as NSString).substring(with: NSRange(location: start, length: new.utf16.count)) == new else { return false }
            document = applied
            edits.append(replacement)
            return true
        }
        native.onReturn = { returnedLocations.append($0) }
        native.onError = { errors.append($0) }
        func clickCell(_ marker: String) throws {
            let surface = table.textView
            let range = (surface.string as NSString).range(of: marker)
            try check(range.location != NSNotFound, "missing TextKit cell \(marker)")
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
            let origin = surface.textContainerOrigin
            let point = surface.convert(NSPoint(x: origin.x + box.minX + 1, y: origin.y + box.midY), to: nil)
            surface.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                       timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        try clickCell("纸笔")
        guard let input = window.firstResponder as? NSTextView,
              input !== table.textView else { throw Failure("native body cell did not receive focus") }
        try check(input.string == "纸笔" && input.selectedRange() == NSRange(location: 0, length: 0),
                  "body cell caret did not land at the clicked leading character")
        let grown = String(repeating: "纸笔 文稿 ", count: 30) + "无空格"
        input.insertText(grown, replacementRange: NSRange(location: 0, length: 2))
        let heightAt260 = native.preferredHeight
        try check(heightAt260 > heightBefore + 50 && input.frame.height > 50,
                  "active row did not grow before any bridge write (table \(heightBefore)→\(heightAt260), cell \(input.frame.height))")
        native.frame.size.width = 510
        native.display(model, width: 510, palette: palette, font: font, verified: false)
        let heightAt510 = native.preferredHeight
        try check(heightAt510 < heightAt260 && input.string == grown && input.selectedRange().location == grown.utf16.count,
                  "resizing the active row lost the draft/caret or did not reflow (\(heightAt260)→\(heightAt510))")
        try check(abs((imageWidth() ?? 0) - 180) < 0.5, "wider column did not reveal the local image at full size")
        input.keyDown(with: key(48, "\t", in: window))
        try check(input.string == "空格" && input.alignment == .right && input.selectedRange() == NSRange(location: 0, length: 2),
                  "Tab did not immediately select the neighboring cell before any bridge write")
        input.insertText("**甲**|乙", replacementRange: input.selectedRange())
        input.keyDown(with: key(53, "\u{1b}", in: window))
        let originalTableEnd = NSMaxRange((original as NSString).range(of: imageRow))
        try check(!native.isEditing && native.hasPendingEdit && edits.isEmpty,
                  "Escape should return from the active cell but leave both edits queued")
        try check(returnedLocations == [originalTableEnd], "Escape did not return focus against the current document immediately")
        await native.flush()
        let expected = original.replacingOccurrences(of: "| 纸笔 | 空格 |", with: "| \(grown) | **甲**\\|乙 |")
        try check(errors.isEmpty && edits.count == 2 && document == expected,
                  "rapid adjacent edits did not preserve exact table, CRLF and neighboring source; errors=\(errors) patches=\(edits.count)")
        try check(table.textView.string.contains("甲|乙"), "rendering exposed the table's escaped pipe or Markdown emphasis markers")
        try check(returnedLocations == [originalTableEnd], "A pending cell write returned focus again")
        try check(!window.isVisible && !NSApp.isActive, "Native table fixture activated its host window")
        print("rows: initial \(heightBefore) pt, active at 260 \(heightAt260) pt, active at 510 \(heightAt510) pt")
        print("queued patches: \(edits.count); CRLF count: \(document.components(separatedBy: "\r\n").count - 1), immediate return UTF-16 offset: \(originalTableEnd)")
    }
}
