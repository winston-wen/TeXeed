import AppKit

@main @MainActor
private struct Probe {
    final class VectorFixture: NSView {
        let image: NSImage
        init(_ image: NSImage) {
            self.image = image
            super.init(frame: NSRect(origin: .zero, size: image.size))
        }
        required init?(coder: NSCoder) { nil }
        override func draw(_ rect: NSRect) { image.draw(in: bounds) }
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let width = CGFloat(Int(CommandLine.arguments[2]) ?? 876)
        let window = NSWindow(contentRect: NSRect(x: -1800, y: -1200, width: width, height: 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.applyTheme(dark: ProcessInfo.processInfo.environment["TEXEED_TEST_LIGHT"] != "1")
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reader")
        let scroll = try need(reader.enclosingScrollView, "viewport")
        let layout = try need(reader.layoutManager, "layout")
        let container = try need(reader.textContainer, "text container")
        let storage = try need(reader.textStorage, "text storage")
        struct Sample: Codable {
            let pending: Bool
            let figure: [Double]
            let figureBaseline: Double
            let row: [Double]
            let number: [Double]
            let numberPaint: [Double]
            let before: Double
            let after: Double
            let formulaInRow: [Double]
            let viewportY: Double
            let anchorOnScreen: Double
            let elapsedMs: Double
            let heap: Int
            let controls: Int
        }
        func formula() -> (AIFormulaGroup, NSRange)? {
            var match: (AIFormulaGroup, NSRange)?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard let group = value as? AIFormulaGroup, group.specification.source == "z=a+b", group.specification.display else { return }
                match = (group, range)
                stop.pointee = true
            }
            return match
        }
        func range(_ value: String) throws -> NSRange {
            let value = (storage.string as NSString).range(of: value)
            guard value.location != NSNotFound else { throw Failure("expected text missing") }
            return value
        }
        func glyph(_ range: NSRange) -> (line: NSRect, point: NSPoint, ink: NSRect) {
            layout.ensureLayout(forCharacterRange: range)
            let index = layout.glyphIndexForCharacter(at: range.location)
            let row = layout.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
            let point = layout.location(forGlyphAt: index)
            let box = layout.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: container)
            return (row, point, box)
        }
        let beforeHeap = heap()
        let start = ContinuousClock.now
        func sample() throws -> Sample {
            let (group, source) = try need(formula(), "numbered display math")
            let attachment = try need(storage.attribute(.attachment, at: source.location, effectiveRange: nil) as? NSTextAttachment, "formula container")
            let before = try glyph(range("子段回源点")), after = try glyph(range("子节合成长段"))
            let formulaGlyph = glyph(source)
            let tagRange = try range("(1)")
            let tag = glyph(tagRange)
            let expectedWrapper = abs(formulaGlyph.line.height - attachment.bounds.height - 12) < 0.55
            let actualY = formulaGlyph.line.minY + formulaGlyph.point.y + attachment.bounds.minY - (expectedWrapper ? 6 : 0)
            let rowStart = formulaGlyph.line.minY
            let appearance = (storage.attribute(.foregroundColor, at: tagRange.location, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
            return .init(pending: !group.isResolved,
                         figure: [Double(attachment.bounds.width), Double(attachment.bounds.height)],
                         figureBaseline: Double(attachment.bounds.height + attachment.bounds.minY),
                         row: [Double(formulaGlyph.line.width), Double(formulaGlyph.line.height)],
                         number: [Double(tag.line.minX + tag.point.x), Double(tag.line.minY + tag.point.y - rowStart)],
                         numberPaint: appearance.map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] } ?? [],
                         before: Double(before.line.minY + before.point.y - rowStart),
                         after: Double(after.line.minY + after.point.y - rowStart),
                         formulaInRow: [Double(reader.convert(NSPoint(x: reader.textContainerOrigin.x + formulaGlyph.line.minX + formulaGlyph.point.x, y: 0), to: pane).x), Double(actualY - rowStart)],
                         viewportY: Double(scroll.documentVisibleRect.minY),
                         anchorOnScreen: Double(after.line.minY + reader.textContainerOrigin.y - scroll.documentVisibleRect.minY),
                         elapsedMs: milliseconds(start),
                         heap: heap() - beforeHeap, controls: views(pane).filter { $0 is NSControl && !$0.visibleRect.isEmpty }.count)
        }
        func captureVector(_ state: String) throws {
            guard let path = ProcessInfo.processInfo.environment["TEXEED_PRINT_FORMULA_ROW"] else { return }
            let (_, source) = try need(formula(), "fixture formula")
            let attachment = try need(storage.attribute(.attachment, at: source.location, effectiveRange: nil) as? NSTextAttachment, "fixture attachment")
            let view = VectorFixture(try need(attachment.image, "attached image"))
            try view.dataWithPDF(inside: view.bounds).write(to: URL(fileURLWithPath: path).appendingPathComponent(state + ".pdf"))
        }
        controller.show(root: CommandLine.arguments[1], selecting: "root")
        try await until("provisional math") { formula()?.0.isResolved == false }
        pane.layoutSubtreeIfNeeded()
        try await until("turn-relative viewport restored before typesetting") { scroll.documentVisibleRect.minY > 18 }
        let provisional = try sample()
        try captureVector("pending")
        try await until("resolved original LaTeX geometry") { formula()?.0.isResolved == true }
        let final = try sample()
        try captureVector("resolved")
        let output = try JSONEncoder().encode([provisional, final])
        print(String(decoding: output, as: UTF8.self))
        controller.close()
        await controller.finishCleanup()
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func milliseconds(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(name) }
        return value
    }
    private static func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Failure(what)
    }
}
