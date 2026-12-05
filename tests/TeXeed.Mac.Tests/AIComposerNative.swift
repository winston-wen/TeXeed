import AppKit

@main @MainActor
private struct ComposerProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.contains("--measure") { try await measure() }
                else {
                    #if TEXEED_COMPOSER_BASELINE
                    throw Failure(errorDescription: "Pass --measure when exercising the preceding build")
                    #else
                    try await run()
                    #endif
                }
                exit(0)
            }
            catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static let wrapped = String(repeating: "同一长行 abc ", count: 56)
    private static let remainder = (2...15).map { "第 \($0) 个逻辑行" }.joined(separator: "\n")

    #if !TEXEED_COMPOSER_BASELINE
    private static func run() async throws {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 90, width: 710, height: 510),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFrontRegardless()
        guard let composer = all(view).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "AI 对话输入" }),
              let ruler = all(view).compactMap({ $0 as? AIComposerLineNumbers }).first,
              let scroll = composer.enclosingScrollView else { throw Failure(errorDescription: "Missing native input or line-number ruler") }
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: CommandLine.arguments[1])
        try await wait { composer.isEditable }
        view.layoutSubtreeIfNeeded()
        let empty = ruler.visibleLabels()
        try check(empty.map(\.number) == [1, 2, 3] && composer.string.isEmpty, "Default labels did not reserve three blank rows")
        try check(zip(empty, empty.dropFirst()).allSatisfy { abs(abs($0.0.frame.midY - $0.1.frame.midY) - 20) < 0.5 },
                  "Blank labels did not align with the 20-point composition line grid")
        try check(abs(scroll.bounds.height - 81) < 0.5 && abs(ruler.ruleThickness - 33) < 0.5, "Input or gutter dimensions differ from Windows")
        capture(view, "empty")

        view.focusComposer()
        composer.insertText("首行\n第二行", replacementRange: NSRange(location: 0, length: 0))
        view.layoutSubtreeIfNeeded()
        let two = ruler.visibleLabels()
        try check(two.map(\.number) == [1, 2, 3], "Typing changed the reserved labels incorrectly: \(two)")
        try check(zip(two, two.dropFirst()).allSatisfy { abs(abs($0.0.frame.midY - $0.1.frame.midY) - 20) < 0.75 },
                  "Painted line numbers do not align with actual edited lines: \(two)")
        capture(view, "two-lines")

        composer.insertText(wrapped + "\n" + remainder + "\n", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        window.setContentSize(NSSize(width: 420, height: 450))
        view.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try check(ruler.visibleLabels().map(\.number) == [1], "Wrapped visual rows received extra logical numbers")

        let end = composer.string.utf16.count
        composer.scrollRangeToVisible(NSRange(location: end, length: 0))
        view.layoutSubtreeIfNeeded()
        let bottom = ruler.visibleLabels().map(\.number)
        try check(bottom.last == 16 && bottom.first != 1, "Scrolled trailing newline is misaligned: \(bottom)")
        try check(composer.string == wrapped + "\n" + remainder + "\n", "Scrolling altered the draft")
        capture(view, "scrolled")
        controller.close()
        await controller.finishCleanup()
        print("PASS native 3-row empty composer, actual glyph-aligned line numbers, wrapping, scrolling and unchanged draft")
    }
    #endif

    private static func measure() async throws {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 90, width: 420, height: 450),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFrontRegardless()
        guard let composer = all(view).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "AI 对话输入" })
        else { throw Failure(errorDescription: "Missing native input") }
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: CommandLine.arguments[1])
        try await wait { composer.isEditable }
        view.focusComposer()
        let before = try await sample(view) {}
        let edit = try await sample(view) { composer.insertText(wrapped + "\n" + remainder + "\n", replacementRange: .init(location: 0, length: 0)) }
        let scroll = try await sample(view) { composer.scrollRangeToVisible(NSRange(location: composer.string.utf16.count, length: 0)) }
        try check(composer.string == wrapped + "\n" + remainder + "\n", "Measurement lost the input")
        let data = try JSONSerialization.data(withJSONObject: ["empty": before, "edit": edit, "scroll": scroll], options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
        controller.close()
        await controller.finishCleanup()
    }

    private static func sample(_ view: NSView, action: () -> Void) async throws -> [String: Any] {
        let initial = heap()
        let start = ContinuousClock.now
        action()
        view.layoutSubtreeIfNeeded()
        let synchronous = elapsed(start)
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            view.layoutSubtreeIfNeeded()
        }
        let settled = elapsed(start)
        let net = heap() - initial
        let visible = all(view).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return ["synchronousMs": synchronous, "settledMs": settled, "netHeapBytes": net,
                "views": visible.count, "controls": visible.filter { $0 is NSControl }.count]
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let value = (ContinuousClock.now - start).components
        return Double(value.seconds) * 1000 + Double(value.attoseconds) / 1e15
    }

    private static func capture(_ view: NSView, _ name: String) {
        guard CommandLine.arguments.count > 2, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    private static func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !ready() {
            if ContinuousClock.now > deadline { throw Failure(errorDescription: "Timed out waiting for the editable composer") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ detail: String) throws {
        if !condition() { throw Failure(errorDescription: detail) }
    }
}
