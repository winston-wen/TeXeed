import AppKit

@main @MainActor enum MarkdownThemeProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let sample = try await measure()
                let json = try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func measure() async throws -> [String: Any] {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let original = try Data(contentsOf: url)
        let authored = String(decoding: original, as: UTF8.self)
        let window = TeXeedWindow(contentRect: NSRect(x: 0, y: 0, width: 730, height: 500),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        window.appearance = NSAppearance(named: .darkAqua)
        editor.darkTheme = true
        editor.openDocument(path: url.path, text: authored)
        let view = try required(descendants(editor).compactMap { $0 as? NSTextView }.first, "Missing source text")
        let storage = try required(view.textStorage, "Missing Markdown storage")
        let manager = try required(view.layoutManager, "Missing Markdown layout")
        let container = try required(view.textContainer, "Missing Markdown container")
        let link = (authored as NSString).range(of: "示例链接")
        let code = (authored as NSString).range(of: "inline code")
        let outside = (authored as NSString).range(of: "末行作定位。")
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: outside.location, length: 0))
        for _ in 0..<150 {
            if storage.attribute(.underlineStyle, at: link.location, effectiveRange: nil) != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        try check(editor.isPresentingMarkdown, "Markdown did not open in-place")
        let monitor = NSWorkspace.shared.frontmostApplication?.processIdentifier

        func color(_ attribute: NSAttributedString.Key, at index: Int) -> String {
            var hex = ""
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                guard let value = storage.attribute(attribute, at: index, effectiveRange: nil) as? NSColor,
                      let rgb = value.usingColorSpace(.sRGB) else { return }
                hex = String(format: "%02X%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                             Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()),
                             Int((rgb.alphaComponent * 255).rounded()))
            }
            return hex
        }

        func theme() throws -> [String: Any] {
            manager.ensureLayout(for: container)
            let linkGlyphs = manager.glyphRange(forCharacterRange: link, actualCharacterRange: nil)
            let codeGlyphs = manager.glyphRange(forCharacterRange: code, actualCharacterRange: nil)
            let font = storage.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont
            let start = view.selectedRange().location
            try check(storage.string == authored && start == outside.location &&
                      !manager.boundingRect(forGlyphRange: linkGlyphs, in: container).isEmpty &&
                      !manager.boundingRect(forGlyphRange: codeGlyphs, in: container).isEmpty,
                      "The actual layout or source selection changed")
            try check(storage.attribute(.underlineStyle, at: link.location, effectiveRange: nil) as? Int == 1 &&
                      font?.isFixedPitch == true, "Link underline or fixed-pitch code was missing")
            return ["link": color(.foregroundColor, at: link.location), "code": color(.backgroundColor, at: code.location),
                    "body": color(.foregroundColor, at: outside.location), "visibleControls": descendants(editor).filter {
                        $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }.count]
        }

        let dark = try theme()
        if CommandLine.arguments.contains("--warm-themes") {
            window.appearance = NSAppearance(named: .aqua)
            editor.darkTheme = false
            _ = try theme()
            window.appearance = NSAppearance(named: .darkAqua)
            editor.darkTheme = true
            _ = try theme()
            try await Task.sleep(for: .milliseconds(120))
        }
        let before = liveHeap()
        let clock = ContinuousClock()
        let started = clock.now
        window.appearance = NSAppearance(named: .aqua)
        let afterAppearance = liveHeap()
        editor.darkTheme = false
        let afterAttributes = liveHeap()
        editor.layoutSubtreeIfNeeded()
        manager.ensureLayout(for: container)
        let afterGlyphs = liveHeap()
        let synchronous = started.duration(to: clock.now)
        try await Task.sleep(for: .milliseconds(70))
        editor.layoutSubtreeIfNeeded()
        manager.ensureLayout(for: container)
        let final = started.duration(to: clock.now) - .milliseconds(70)
        let memory = liveHeap() - before
        let light = try theme()
        let inspection = liveHeap() - before - memory
        let unchanged = try Data(contentsOf: url) == original
        try check(unchanged && monitor == NSWorkspace.shared.frontmostApplication?.processIdentifier && !NSApp.isActive,
                  "The probe changed the foreground or the fixture")
        return ["dark": dark, "light": light, "syncMs": milliseconds(synchronous),
                "settledMs": milliseconds(final), "netLiveHeap": memory, "inspectionHeap": inspection,
                "appearanceHeap": afterAppearance - before, "attributesHeap": afterAttributes - afterAppearance,
                "glyphHeap": afterGlyphs - afterAttributes,
                "selection": outside.location]
    }

    private static func liveHeap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }

    private static func required<T>(_ value: T?, _ problem: String) throws -> T {
        guard let value else { throw Failure(errorDescription: problem) }
        return value
    }

    private static func check(_ valid: Bool, _ problem: String) throws {
        if !valid { throw Failure(errorDescription: problem) }
    }
}
