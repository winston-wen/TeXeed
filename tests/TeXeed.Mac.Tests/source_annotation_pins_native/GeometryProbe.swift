import AppKit

@MainActor private final class ProbeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func order(_ place: OrderingMode, relativeTo otherWin: Int) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs((error.localizedDescription + "\n"), stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -30_000, y: 20, width: 700, height: 450),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let editor = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = editor
        let main = "/fixture/main.tex"
        let other = "/fixture/parts/other.tex"
        let quote = "First sentence."
        let source = """
        \\documentclass{article}
        \\begin{document}
        甲😀 First sentence.
        \\input{parts/other}
        \\end{document}

        """
        let expected = "5AD799FBF6B876AD8C1496C8709323822CE6DD644309BE2FBDEC8B570B1F2312"
        let range = (source as NSString).range(of: quote)
        try check(range == NSRange(location: 45, length: 15) && sourceAnnotationRevision(source) == expected,
                  "Fixture differed from Windows's UTF-16 range or revision")
        let target = SourceAnnotationTarget(id: "legacy-source", number: 1, path: main,
            quote: AISourceQuote(file: "main.tex", startLine: 3, endLine: 3, offset: range.location, text: quote, revision: expected))
        let tag = "TeXeed.SourceAnnotation." + target.id
        func button(in editor: SourceEditor) -> NSButton? {
            views(editor).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == tag && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }
        }
        func textView(in editor: SourceEditor) throws -> NSTextView {
            try need(views(editor).compactMap { $0 as? NSTextView }.first, "Missing actual source text view")
        }
        func pin(in editor: SourceEditor) async throws -> NSButton {
            try await until("the in-place source annotation") {
                editor.layoutSubtreeIfNeeded()
                return button(in: editor)
            }
        }
        func location(of button: NSButton, in editor: SourceEditor) throws -> NSRect {
            let view = try textView(in: editor)
            let clip = try need(view.enclosingScrollView?.contentView, "Missing source viewport")
            let viewport = window.convertToScreen(clip.convert(clip.bounds, to: nil))
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            let glyph = view.firstRect(forCharacterRange: (view.string as NSString).range(of: quote), actualRange: nil)
            try check(abs(viewport.maxX - frame.maxX - 2) < 0.1 && abs(frame.maxY - glyph.maxY) < 8,
                      "Pin did not align with the visible glyph and right edge: \(frame), \(glyph), \(viewport)")
            return frame.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
        }
        editor.openDocument(path: main, text: source)
        editor.showAnnotationPins([target])
        let first = try await pin(in: editor)
        try check(first.title == "1", "Wrong persisted source number")
        let initial = try location(of: first, in: editor)
        editor.openDocument(path: other, text: "% First sentence.\nOther body.\n")
        try await Task.sleep(for: .milliseconds(60))
        try check(button(in: editor) == nil, "The other source received an annotation for an identical string")
        editor.openDocument(path: main, text: source)
        let returned = try await pin(in: editor)
        try check(try location(of: returned, in: editor) == initial, "Returning to the source changed its pin position")
        let center = returned.convert(NSPoint(x: returned.bounds.midX, y: returned.bounds.midY), to: editor)
        try check(editor.hitTest(editor.convert(center, to: editor.superview)) === returned, "Source pin cannot be clicked at its visible location")
        var selected: String?
        var popupClosed = false
        editor.onEditAnnotation = { id, _ in selected = id }
        editor.onAnnotationViewportChanged = { popupClosed = true }
        returned.performClick(nil)
        try check(selected == target.id, "Click did not retain the original annotation ID")
        let native = try textView(in: editor)
        native.insertText("% preceding\n", replacementRange: NSRange(location: 0, length: 0))
        let shifted: NSRect = try await until("the live source anchor after inserting one line") {
            editor.layoutSubtreeIfNeeded()
            guard let button = button(in: editor) else { return nil }
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            let clip = try need(native.enclosingScrollView?.contentView, "No viewport during edit")
            let viewport = window.convertToScreen(clip.convert(clip.bounds, to: nil))
            let moved = frame.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
            return moved.minY < initial.minY - 10 ? moved : nil
        }
        try check(try location(of: try await pin(in: editor), in: editor) == shifted, "The moved pin lost its text alignment")
        editor.openDocument(path: other, text: "% First sentence.\nOther body.\n")
        try check(popupClosed, "Source tab change did not invalidate the original anchor")
        let reopened = SourceEditor(frame: window.contentLayoutRect)
        window.contentView = reopened
        reopened.openDocument(path: main, text: "% preceding\n" + source)
        reopened.showAnnotationPins([target])
        let cold = try await pin(in: reopened)
        try check(try location(of: cold, in: reopened) == shifted, "A legacy revision did not recover at its unique source text")
        reopened.openDocument(path: main, text: "% First sentence.\n" + source)
        try await Task.sleep(for: .milliseconds(60))
        try check(button(in: reopened) == nil, "Ambiguous legacy anchor appeared on a guessed line")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && !window.isVisible,
                  "The geometry probe changed the foreground")
        return ["fixtureUTF16": [range.location, range.length], "initial": rect(initial), "afterInsertion": rect(shifted),
                "hiddenInOtherFile": true, "legacyRelocatesUniquely": true, "ambiguousLegacyHidden": true,
                "targetRetained": selected ?? "", "foregroundChanged": false]
    }

    private static func until<T>(_ reason: String, _ read: () throws -> T?) async throws -> T {
        for _ in 0..<150 {
            if let found = try read() { return found }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "Timed out waiting for " + reason)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func rect(_ value: NSRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(errorDescription: message) }
    }
}
