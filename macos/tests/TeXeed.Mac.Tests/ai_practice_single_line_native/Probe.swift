import AppKit
import Darwin

@MainActor private final class PracticeSampleWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum PracticeSingleLineProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let original = "ordinary 43"
    static let edited = "answer 27"
    static let question = "合成单行练习"
    static let draft = "保留主编辑草稿"
    static let answer = "行内单行框：{{text:w-short}} 到此。\n\n单独一行的单行框\n\n{{text:w-wide}}\n\n后文定位。"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let values = try await run()
                let data = try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func model(value: String = "ordinary 43", grade: String? = nil, locked: Bool = false) throws -> AINotebook {
        let fields: [[String: Any]] = ["w-short", "w-wide"].map { id in
            let token = "{{text:\(id)}}"
            var field: [String: Any] = ["type": "text", "id": id, "token": token,
                                        "start": (answer as NSString).range(of: token).location,
                                        "value": id == "w-short" ? value : original, "locked": locked, "attachments": []]
            if id == "w-short" { field["grade"] = grade }
            return field
        }
        let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": locked, "canSubmit": !locked,
                                   "blocks": [["segmentId": "exercise-answer", "fields": fields]]]
        let segment = ["id": "exercise-answer", "kind": "final", "revision": "original", "text": answer]
        let turn: [String: Any] = ["id": "exercise", "question": question, "answer": answer, "incomplete": false,
                                   "sentTime": "", "answerTime": "", "segments": [segment], "form": form, "references": [],
                                   "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
        let conversation: [String: Any] = ["id": "root", "title": "单行练习对照", "draft": draft, "turns": [turn],
                                           "permission": "readOnly", "references": [], "attachments": [], "children": []]
        let root: [String: Any] = ["activeConversationId": "root", "conversations": [conversation]]
        return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject: root))
    }

    private static func run() async throws -> [String: Any] {
        let historical = CommandLine.arguments.contains("--historical")
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let capture = CommandLine.arguments.contains("--capture")
        let frame = NSRect(x: -2600, y: 90, width: 876, height: 727)
        let window = PracticeSampleWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = pane
        window.orderBack(nil)
        defer { window.close() }
        let initial = try model()
        let assessed = try model(value: edited, grade: "correct", locked: true)
        pane.applyTheme(dark: true)
        pane.show(initial)
        try await settle(pane)
        let candidates = views(pane).compactMap { $0 as? NSTextField }
        let small = try require(candidates.first { $0.accessibilityLabel() == "w-short" }, "missing inline field")
        let large = try require(candidates.first { $0.accessibilityLabel() == "w-wide" }, "missing full-width field")
        let host = try require(ancestor(small) { $0 as? AIPracticeControl }, "missing feedback host")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "missing main draft")
        var values: [String: Any] = ["initialInline": rectInFlipped(small, pane), "initialFull": rectInFlipped(large, pane)]
        var painted: [String: [CGFloat]] = [:]
        if capture { painted["darkDisplay"] = try snapshot(small, to: output.appendingPathComponent("dark-display.png")) }

        var notifications: [String] = []
        host.onChange = { notifications.append($0) }
        let heapBefore = heap()
        let start = ProcessInfo.processInfo.systemUptime
        try check(window.makeFirstResponder(small), "inline text box did not accept focus")
        let active = try require(small.currentEditor() as? NSTextView, "inline field editor missing")
        try check(active === window.firstResponder && active.string == original, "inline editor didn't inherit draft")
        active.setSelectedRange(NSRange(location: original.count - 2, length: 2))
        let axis = try glyphPosition(active, in: small)
        if capture {
            active.insertionPointColor = .clear
            let originalSelection = active.selectedRange()
            active.setSelectedRange(NSRange(location: NSMaxRange(originalSelection), length: 0))
            painted["darkFocus"] = try snapshot(small, to: output.appendingPathComponent("dark-focus.png"))
            active.setSelectedRange(originalSelection)
        }
        active.insertText(edited, replacementRange: NSRange(location: 0, length: original.utf16.count))
        try check(active.string == edited && notifications.last == edited, "text editing did not update the exercise draft")
        _ = window.makeFirstResponder(pane)
        pane.show(assessed)
        window.setContentSize(NSSize(width: 620, height: frame.height))
        pane.layoutSubtreeIfNeeded()
        let dispatchMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        try await settle(pane)
        let settledMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let liveBytesChanged = heap() - heapBefore
        let visibleControls = views(pane).filter { ($0 is NSControl || $0 is NSTextView) &&
            !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        values["metrics"] = ["dispatchMS": dispatchMS, "settledMS": settledMS,
                             "liveBytesChanged": liveBytesChanged, "visibleControls": visibleControls]
        let mark = try require(views(host).compactMap { $0 as? NSTextField }.first { $0.stringValue == "✓" }, "missing feedback mark")
        values["narrowInline"] = rectInFlipped(small, pane)
        values["narrowFull"] = rectInFlipped(large, pane)
        values["marked"] = rectInFlipped(mark, pane)
        values["darkEditor"] = axis
        values["darkFont"] = small.font?.fontName
        let gradeBox = mark.convert(mark.bounds, to: host)
        let fieldBox = small.convert(small.bounds, to: host)
        try check(small.stringValue == edited && composer.string == draft && reader.string.contains(question),
                  "editing the field or resizing changed the main draft or turn")
        try check(window.makeFirstResponder(small), "locked field did not accept focus")
        let locked = try require(small.currentEditor() as? NSTextView, "locked field editor was not created")
        locked.setSelectedRange(NSRange(location: 0, length: 6))
        try check(!locked.isEditable && locked.isSelectable && locked.selectedRange().length == 6,
                  "locked field lost selection or became editable")
        _ = window.makeFirstResponder(pane)
        pane.applyTheme(dark: false)
        try await settle(pane)
        if capture { painted["lightDisplay"] = try snapshot(small, to: output.appendingPathComponent("light-display.png")) }
        try check(window.makeFirstResponder(large), "full-row field cannot focus")
        let light = try require(large.currentEditor() as? NSTextView, "full-row editor not created")
        let lightAxis = try glyphPosition(light, in: large)
        let narrowAperture = editingAperture(light, in: large)
        window.setContentSize(frame.size)
        try await settle(pane)
        let grownAperture = editingAperture(light, in: large)
        let afterGrowthAxis = try glyphPosition(light, in: large)
        values["lightEditor"] = lightAxis
        values["lightFont"] = large.font?.fontName
        values["resizedEditorApertures"] = [narrowAperture, grownAperture]
        values["afterGrowthEditor"] = afterGrowthAxis
        if capture { values["paintedInk"] = painted }
        if !historical {
            let inline = values["initialInline"] as! [CGFloat]
            let full = values["initialFull"] as! [CGFloat]
            let narrow = values["narrowFull"] as! [CGFloat]
            try check(near(inline[2], 120) && near(inline[3], 36.5) &&
                      near(full[0], 56) && near(full[2], 763) && near(full[3], 36.5) &&
                      near(narrow[2], 507) && near(narrow[3], 36.5),
                      "single-line container frames differ: \(inline), \(full), \(narrow)")
            try check(near(fieldBox.width, 120) && near(gradeBox.minX - fieldBox.maxX, 5) &&
                      abs(gradeBox.midY - fieldBox.midY) <= 0.25,
                      "assessment moved the input or wrong feedback column: \(fieldBox), \(gradeBox)")
            try check(small.font?.pointSize == 18 && large.font?.pointSize == 18,
                      "the controls did not use the 18-DIP editor font")
            try check([axis, lightAxis, afterGrowthAxis].allSatisfy { near($0[0], 10) && near($0[1], 24.37) },
                      "native editor first glyph origin differs: \(axis), \(lightAxis), \(afterGrowthAxis)")
            try check(window.firstResponder === light && light.string == original &&
                      near(narrowAperture[0], 9) && near(grownAperture[0], 9) &&
                      near(narrowAperture[2], narrow[2] - 18) && near(grownAperture[2], full[2] - 18),
                      "resizing the current grid left a stale editing aperture: \(narrowAperture) → \(grownAperture)")
            if let first = painted["darkDisplay"], let focused = painted["darkFocus"] {
                for geometry in [first, focused] {
                    try check(zip(geometry, [11.044, 10.996, 97.056, 17.244]).allSatisfy { abs($0 - $1) <= 0.5 },
                              "visible dark text is not positioned like WPF: \(geometry)")
                }
            }
        }
        return values
    }

    private static func glyphPosition(_ editor: NSTextView, in field: NSTextField) throws -> [CGFloat] {
        let layout = try require(editor.layoutManager, "missing TextKit layout")
        let container = try require(editor.textContainer, "missing TextKit container")
        layout.ensureLayout(for: container)
        try check(layout.numberOfGlyphs > 0, "editor didn't shape initial letters")
        let glyph = layout.location(forGlyphAt: 0)
        let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let point = editor.convert(NSPoint(x: glyph.x + line.minX + editor.textContainerOrigin.x,
                                           y: glyph.y + line.minY + editor.textContainerOrigin.y), to: field)
        return [point.x, field.isFlipped ? point.y : field.bounds.height - point.y]
    }

    private static func rectInFlipped(_ view: NSView, _ root: NSView) -> [CGFloat] {
        let box = view.convert(view.bounds, to: root)
        return [box.minX, root.isFlipped ? box.minY : root.bounds.height - box.maxY, box.width, box.height]
    }
    private static func editingAperture(_ editor: NSTextView, in field: NSTextField) -> [CGFloat] {
        let aperture = (editor.superview as? NSClipView) ?? editor
        let frame = aperture.convert(aperture.bounds, to: field)
        return [frame.minX, field.isFlipped ? frame.minY : field.bounds.height - frame.maxY, frame.width, frame.height]
    }
    private static func snapshot(_ view: NSView, to file: URL) throws -> [CGFloat] {
        let size = view.bounds.size
        let image = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4), pixelsHigh: Int(size.height * 4),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "cannot capture the vector surface")
        image.size = size
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: file)
        let reference = image.colorAt(x: 12, y: 12)?.usingColorSpace(.deviceRGB)?.redComponent ?? 0
        var left = image.pixelsWide, right = 0, top = image.pixelsHigh, bottom = 0
        for y in 28 ..< image.pixelsHigh - 28 {
            for x in 36 ..< image.pixelsWide - 36 {
                guard let red = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.redComponent,
                      abs(red - reference) >= 0.21 else { continue }
                left = min(left, x); right = max(right, x + 1)
                top = min(top, y); bottom = max(bottom, y + 1)
            }
        }
        return [left, top, max(right - left, 0), max(bottom - top, 0)].map { CGFloat($0) / 4 }
    }
    private static func settle(_ pane: AIWorkspaceView) async throws {
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
    }
    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    private static func ancestor<T>(_ view: NSView, _ transform: (NSView) -> T?) -> T? {
        var node = view.superview
        while let current = node {
            if let value = transform(current) { return value }
            node = current.superview
        }
        return nil
    }
    private static func near(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { abs(lhs - rhs) < 0.2 }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    private static func check(_ test: Bool, _ message: String) throws {
        guard test else { throw Failure(errorDescription: message) }
    }
    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
