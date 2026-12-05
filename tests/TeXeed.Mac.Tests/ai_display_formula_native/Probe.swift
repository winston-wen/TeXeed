import AppKit
import CoreText
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let shortTeX: String
        let longTeX: String
        let widths: [Int]
        let draft: String
    }
    struct Formula {
        let range: NSRange
        let glyph: NSRect
        let line: NSRect
        let attachment: NSTextAttachment
        let group: AIFormulaGroup
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let config = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
                let result = try await run(root: CommandLine.arguments[1], fixture: config)
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]), as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(root: String, fixture: Fixture) async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--baseline")
        let measuring = CommandLine.arguments.contains("--measure")
        let pid = ProcessInfo.processInfo.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4100, y: 42, width: CGFloat(fixture.widths[0]), height: 740),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: try require(window.contentView, "Missing host").bounds)
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "formula-width")
        defer { controller.close(); window.close() }
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "Missing composer")
        let scroll = try require(reader.enclosingScrollView, "Missing reading scroll view")
        let storage = try require(reader.textStorage, "Missing reading storage")
        let layout = try require(reader.layoutManager, "Missing layout manager")
        let container = try require(reader.textContainer, "Missing text container")

        func glyphs(_ range: NSRange) -> NSRange {
            layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        }
        func bounds(_ range: NSRange) -> NSRect {
            let origin = reader.textContainerOrigin
            return layout.boundingRect(forGlyphRange: glyphs(range), in: container).offsetBy(dx: origin.x, dy: origin.y)
        }
        func line(_ range: NSRange) -> NSRect {
            layout.lineFragmentRect(forGlyphAt: glyphs(range).location, effectiveRange: nil)
        }
        func formula(_ label: String) -> Formula? {
            var formula: Formula?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let group = value as? AIFormulaGroup, group.source.contains("\\label{\(label)}"),
                   let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment {
                    formula = .init(range: range, glyph: bounds(range), line: line(range), attachment: attachment, group: group)
                    stop.pointee = true
                }
            }
            return formula
        }
        func number(_ group: AIFormulaGroup) throws -> NSRange {
            var number: NSRange?
            storage.enumerateAttribute(NSAttributedString.Key("TeXeed.AIDisplayFormulaNumber"), in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if value as? AIFormulaGroup === group {
                    number = range
                    stop.pointee = true
                }
            }
            return try require(number, "Missing formula number")
        }
        func formulaContext(_ label: NSRange) throws -> [String] {
            let rect = bounds(label)
            let point = reader.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing relative pointer event")
            return reader.menu(for: event)?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        }
        func scrollNear(_ range: NSRange) {
            let clip = scroll.contentView
            var rect = clip.bounds
            rect.origin.y = max(0, bounds(range).minY - 24)
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            scroll.reflectScrolledClipView(clip)
        }

        try await until("saved answer and draft") {
            composer.string == fixture.draft && reader.string.contains("回到公式")
        }
        let short = try require(formula("energy"), "Missing short formula")
        let shortNumber = try number(short.group)
        scrollNear(short.range)
        try await until("short math artwork") {
            guard let formula = formula("energy") else { return false }
            return formula.group.isResolved && formula.attachment.bounds.height != 19
        }
        let original = try require(formula("energy"), "Missing installed short formula")
        try check(window.makeFirstResponder(reader), "Could not focus the reading selection")
        let labels = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落",
                      "整理这一段", "请 AI 改这一轮", "编辑历史"]
        var readings: [[String: Any]] = []
        let viewportAnchor = (reader.string as NSString).range(of: "后述。")
        let reference = (reader.string as NSString).range(of: "回到公式")
        try check(viewportAnchor.location != NSNotFound && reference.location != NSNotFound, "Missing fixture prose")
        var liveReference: (String, Int)?
        let refExtent = (reader.string as NSString).paragraphRange(for: reference)
        storage.enumerateAttribute(.link, in: refExtent) { value, range, _ in
            if let value = value as? String { liveReference = (value, range.location) }
        }
        let link = try require(liveReference, "Missing numbered formula reference")
        var frontOwnApp = false
        for (index, width) in fixture.widths.enumerated() {
            var resize: [String: Any] = [:]
            if index > 0 {
                let selected = reader.selectedRange()
                let beforeHeap = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                window.setContentSize(NSSize(width: CGFloat(width), height: pane.bounds.height))
                pane.frame.size = window.contentLayoutRect.size
                pane.layoutSubtreeIfNeeded()
                layout.ensureLayout(for: container)
                let dispatch = DispatchTime.now().uptimeNanoseconds
                if measuring {
                    var previous: [CGFloat]?
                    try await until("settled formula and viewport", interval: .milliseconds(4)) {
                        let label = bounds(shortNumber)
                        let state = [reader.visibleRect.width, reader.visibleRect.minY, label.minY, label.maxX]
                        defer { previous = state }
                        return previous == state && state[0] == CGFloat(width) &&
                            (before || abs(state[0] - state[3] - 24) < 1)
                    }
                } else {
                    try await Task.sleep(for: .milliseconds(130))
                }
                resize = ["dispatchMs": Double(dispatch - start) / 1e6,
                          "settledMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                          "netLiveBytes": heap() - beforeHeap,
                          "visibleControls": views(pane).filter {
                    ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count]
                if !before {
                    try check(reader.selectedRange() == selected && window.firstResponder === reader,
                              "Resize changed the actual reading selection or focus")
                }
            }
            frontOwnApp = frontOwnApp || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            let rendered = try require(formula("energy"), "Missing formula after resize")
            let numberBounds = bounds(shortNumber)
            let numberFont = try require(storage.attribute(.font, at: shortNumber.location, effectiveRange: nil) as? NSFont,
                                         "No visible formula number font")
            let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(storage.attributedSubstring(from: shortNumber)), .useGlyphPathBounds)
            let sameLine = abs(line(shortNumber).minY - rendered.line.minY) < 0.25
            let rightGap = reader.visibleRect.maxX - numberBounds.maxX
            let screenAnchor = bounds(viewportAnchor).minY - reader.visibleRect.minY
            let menu = try formulaContext(shortNumber)
            try check(menu == labels && reader.selectedRange() == rendered.range &&
                      reader.formattedSelectionForClipboard()?.contains(fixture.shortTeX) == true,
                      "Number context did not select the original formula")
            try check(composer.string == fixture.draft, "Resizing replaced the saved draft")
            if !before {
                try check(rendered.attachment === original.attachment && rendered.group === original.group,
                          "Resizing rebuilt the reader's formula")
                try check(sameLine && (18..<32).contains(rightGap), "Visible number did not stay on the right of its original formula")
            }
            readings.append(["width": width, "readerWidth": reader.visibleRect.width,
                             "formulaX": rendered.glyph.minX, "formulaLineY": rendered.line.minY,
                             "numberX": numberBounds.minX, "numberRightGap": rightGap, "numberLineY": line(shortNumber).minY,
                             "sameLine": sameLine, "fontName": numberFont.fontName, "fontSize": numberFont.pointSize,
                             "inkWidth": ink.width, "inkHeight": ink.height, "anchorScreenY": screenAnchor,
                             "clipTop": reader.visibleRect.minY, "anchorGlyphY": bounds(viewportAnchor).minY,
                             "selectedTeX": reader.formattedSelectionForClipboard() ?? "", "link": link.0,
                             "resize": resize])
        }
        guard !frontOwnApp else { throw Failure(errorDescription: "The probe became frontmost") }
        if before {
            try check(readings[1]["sameLine"] as? Bool == false, "The historical shrinking problem did not reproduce")
        } else {
            let ys = readings.compactMap { $0["anchorScreenY"] as? CGFloat }
            try check(ys.count == fixture.widths.count && ys.allSatisfy { abs($0 - ys[0]) <= 1 },
                      "Short number resize shifted visible following prose: \(ys)")
        }

        if measuring { return ["short": readings] }

        scrollNear(reference)
        try check(pane.textView(reader, clickedOnLink: link.0, at: link.1), "Formula reference did not dispatch")
        let popup = try require(Mirror(reflecting: pane).descendant("equationPopover") as? NSPopover, "Missing formula preview")
        let surface = try require(popup.contentViewController?.view, "Missing live preview content")
        let caption = try require(views(surface).compactMap { $0 as? NSTextField }.first { $0.stringValue == "(6)" },
                                  "Reference preview lacked the original formula caption")
        let previewFont = try require(caption.font, "Missing preview font")
        let previewInk = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(caption.attributedStringValue), .useGlyphPathBounds)
        popup.close()

        let initialLong = try require(formula("wide-display"), "Missing long formula")
        scrollNear(initialLong.range)
        try await until("long math artwork") {
            guard let formula = formula("wide-display") else { return false }
            return formula.group.isResolved && formula.attachment.bounds.height != 19
        }
        let long = try require(formula("wide-display"), "Missing rendered long formula")
        let longNumber = try number(long.group)
        let formulaScrolls = views(pane).compactMap { $0 as? NSScrollView }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.hasHorizontalScroller && $0.documentView != nil && !$0.visibleRect.isEmpty
        }
        try check(long.attachment.bounds.width > reader.visibleRect.width, "Long formula did not genuinely overflow")
        return ["short": readings, "preview": ["font": previewFont.fontName, "size": previewFont.pointSize,
                    "inkWidth": previewInk.width, "inkHeight": previewInk.height],
                "longBaseline": ["visibleWidth": reader.visibleRect.width,
                    "artworkWidth": long.attachment.bounds.width, "artworkHeight": long.attachment.bounds.height,
                    "sameLine": abs(long.line.minY - line(longNumber).minY) < 0.25,
                    "nestedHorizontalScrollers": formulaScrolls.count]]
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func until(_ label: String, interval: Duration = .milliseconds(25), _ ready: () -> Bool) async throws {
        for _ in 0..<190 {
            if ready() { return }
            try await Task.sleep(for: interval)
        }
        throw Failure(errorDescription: "Timed out: " + label)
    }
}
