import AppKit
import CoreGraphics
import Darwin

@MainActor
@main struct PrintShortcutProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Job {
        let pages: [Int]
        let path: URL
        let started: UInt64
    }

    private static var jobs: [Job] = []
    private static var directory: URL!

    // The harness replaces only the printer lookup and spool transport.
    static func record(source: PDFPrintSource, faces: [PDFPrintFace], settings: PDFPrintOptions) async throws {
        let path = directory.appendingPathComponent("job-\(jobs.count + 1).pdf")
        jobs.append(Job(pages: faces.flatMap { $0.items.map { $0.page + 1 } }, path: path, started: time()))
        try await Task.detached {
            try PDFPrintDocument.write(source: source, faces: faces, options: settings, to: path)
        }.value
    }

    static func main() async {
        do {
            let arguments = CommandLine.arguments
            directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
            let data = try await run(fixture: URL(fileURLWithPath: arguments[1]),
                                     baseline: arguments.contains("--baseline"), formal: arguments.contains("--formal"))
            let json = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
            print(String(decoding: json, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run(fixture: URL, baseline: Bool, formal: Bool) async throws -> [String: Any] {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let source = try PDFPrintSource(data: Data(contentsOf: fixture), title: "MixedColors", readingPage: 0,
                                        visiblePageRect: nil, originalURL: fixture)
        let owner = TeXeedWindow(contentRect: NSRect(x: -4000, y: 0, width: 800, height: 600),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        owner.isReleasedWhenClosed = false
        owner.orderBack(nil)
        defer { owner.close() }
        AdvancedPrintWindow.open(source: source, owner: owner)
        let window = try get(owner.attachedSheet, "Missing Advanced Print owner sheet")
        let controller = try get(window.windowController as? AdvancedPrintWindow, "Missing product controller")
        defer {
            if owner.attachedSheet === window { owner.endSheet(window) }
            controller.close()
        }

        let controls = views(window.contentView).compactMap { $0 as? NSControl }
        let range = try get(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "指定页码范围" },
                            "Missing native range field")
        let printButton = try get(controls.compactMap { $0 as? NSButton }.first { $0.title == "打印" }, "Missing native Print")
        let labels = controls.compactMap { $0 as? NSTextField }
        let preview = try get(views(window.contentView).first { $0.accessibilityLabel() == "打印纸张预览" },
                              "Missing native preview")

        func ready() -> Bool {
            printButton.isEnabled && value("image", on: preview) as PrintPreviewTestArtwork? != nil
        }
        func hasLabel(_ prefix: String) -> Bool {
            labels.contains { $0.stringValue.hasPrefix(prefix) }
        }
        func edit(_ draft: String) throws -> NSTextView {
            try check(window.makeFirstResponder(range), "Range field did not take focus")
            let editor = try get(range.currentEditor() as? NSTextView, "Missing native field editor")
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            try check(editor.string == draft && window.firstResponder === editor, "Native field editor failed to retain draft")
            return editor
        }
        func key(_ flag: NSEvent.ModifierFlags, repeatKey: Bool = false) throws -> NSEvent {
            try get(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flag, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: flag == .control ? "\u{10}" : "p", charactersIgnoringModifiers: "p",
                                     isARepeat: repeatKey, keyCode: 35), "Could not create a native print key event")
        }
        func delivered(_ index: Int) -> Bool {
            jobs.count == index && hasLabel("已提交到系统打印队列") && ready()
        }

        try await wait("initial preview", until: ready)
        try check(hasLabel("实际页码：1-3"), "Wrong initial range")
        var editor = try edit("3,1")
        try check(hasLabel("实际页码：1-3"), "Range preview already refreshed before the shortcut")
        if baseline && !formal {
            let handled = window.performKeyEquivalent(with: try key(.command))
            window.sendEvent(try key(.control))
            try await Task.sleep(for: .milliseconds(160))
            try check(!handled && jobs.isEmpty, "The baseline unexpectedly submits from inside Advanced Print")
        }
        let fieldValue = range.stringValue
        let activeAtDispatch = window.firstResponder === editor
        let command = try key(.command)
        let beforeControls = visibleControls(window)
        let beforeBytes = mallocBytes()
        let start = time()
        if baseline {
            let printAction = try get(printButton.action, "Missing Print target action")
            try check(app.sendAction(printAction, to: printButton.target, from: printButton), "Print action declined a valid range")
        } else {
            try check(window.performKeyEquivalent(with: command), "Command-P was not consumed as an AppKit key equivalent")
            try check(window.firstResponder === editor, "Command-P displaced the active range field editor")
        }
        let dispatch = elapsed(since: start)
        try await wait("scheduled print job and visible preview") { delivered(1) }
        let staged = elapsed(since: start)
        let settledBytes = mallocBytes() - beforeBytes
        let afterControls = visibleControls(window)
        let first = jobs[0]
        try check(first.pages == [3, 1] && hasLabel("实际页码：3、1"), "Submit kept the old printed range")
        let colors = try outputColors(first.path, matching: first.pages)
        var results: [String: Any] = [
            "route": baseline ? "Print button target/action" : "Command-P AppKit key equivalent",
            "editorActiveAtDispatch": activeAtDispatch,
            "fieldValueAtDispatch": fieldValue,
            "dispatchMilliseconds": dispatch,
            "startedMilliseconds": Double(first.started - start) / 1_000_000,
            "stagedAndPreviewMilliseconds": staged,
            "netLiveMallocBytes": settledBytes,
            "visibleControls": [beforeControls, afterControls],
            "pages": first.pages,
            "stagedColors": colors
        ]

        if !baseline && !formal {
            let repeatingCommand = try key(.command, repeatKey: true)
            let repeatingControl = try key(.control, repeatKey: true)
            try check(window.performKeyEquivalent(with: repeatingCommand), "Repeated Command-P was not consumed")
            window.sendEvent(repeatingControl)
            let modified = try key([.command, .shift])
            try check(!window.performKeyEquivalent(with: modified), "A modified opening shortcut was intercepted")
            try await Task.sleep(for: .milliseconds(160))
            try check(jobs.count == 1, "A repeated key sent another job after printing settled")
            try check(window.firstResponder === editor, "Repeated key displaced the active editor")

            let pageSetup = try get(controls.compactMap { $0 as? NSButton }.first { $0.title == "页面设置…" },
                                    "Missing Page Setup button")
            pageSetup.performClick(nil)
            let child = try get(window.attachedSheet, "Missing owned Page Setup sheet")
            try check(!window.performKeyEquivalent(with: command), "Print subscribed through higher modal settings")
            window.sendEvent(try key(.control))
            window.endSheet(child, returnCode: .cancel)
            try await wait("closing Page Setup") { window.attachedSheet == nil }
            try check(jobs.count == 1, "A parent print job escaped the nested settings sheet")

            editor = try edit("1")
            try await wait("settling old one-page range") { hasLabel("实际页码：1") && ready() }
            editor = try edit("3,1")
            window.sendEvent(try key(.control))
            try check(window.firstResponder === editor, "Control-P displaced the active range editor")
            window.sendEvent(repeatingControl)
            try await wait("native Control-P print job") { delivered(2) }
            try check(jobs[1].pages == [3, 1], "Control-P did not print the active two-page range")
            _ = try outputColors(jobs[1].path, matching: jobs[1].pages)

            _ = try edit("4")
            try check(window.performKeyEquivalent(with: command), "Invalid input escaped the Advanced Print window")
            try check(hasLabel("请输入 1–3 内的页码") && !printButton.isEnabled,
                      "Invalid current range did not disable stale print output")
            try await Task.sleep(for: .milliseconds(160))
            try check(jobs.count == 2, "Invalid page range printed stale output")
            results["additionalChecks"] = ["Ctrl-P with active input", "repeat consumed before and after completion",
                                           "nested Page Setup", "Shift-Command-P not intercepted",
                                           "invalid current range rejected"]
            results["additionalChecksJobs"] = jobs.map(\.pages)
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "The offscreen probe changed the frontmost application")
        return results
    }

    private static func outputColors(_ path: URL, matching pages: [Int]) throws -> [String] {
        let pdf = try get(CGPDFDocument(path as CFURL), "Missing staged output PDF")
        try check(pdf.numberOfPages == pages.count, "Output PDF had the wrong page count")
        let colors = try (1...pdf.numberOfPages).map { index -> String in
            let page = try get(pdf.page(at: index), "Missing expected output page")
            let media = page.getBoxRect(.mediaBox)
            try check(abs(media.width - 595.28) < 0.02 && abs(media.height - 841.89) < 0.02, "Stage changed A4 paper")
            let side = 96
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            let context = try get(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "No image buffer")
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
            let pixels = try get(context.data, "No stage pixels").assumingMemoryBound(to: UInt8.self)
            var channels = [0, 0, 0]
            for offset in stride(from: 0, to: side * side * 4, by: 4) {
                for channel in 0...2 where Int(pixels[offset + channel]) > 2 * Int(pixels[offset + (channel + 1) % 3]) &&
                    Int(pixels[offset + channel]) > 2 * Int(pixels[offset + (channel + 2) % 3]) {
                    channels[channel] += 1
                }
            }
            let strongest = channels.indices.max { channels[$0] < channels[$1] } ?? 0
            try check(channels[strongest] > 100, "No printed color block on this page")
            return ["red", "green", "blue"][strongest]
        }
        try check(colors == pages.map { ["red", "blue", "green"][$0 - 1] }, "Rendered output lost source page color or order")
        return colors
    }

    private static func time() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(since start: UInt64) -> Double { Double(time() - start) / 1_000_000 }

    private static func mallocBytes() -> Int {
        var result = malloc_statistics_t()
        malloc_zone_statistics(nil, &result)
        return result.size_in_use
    }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(views)
    }

    private static func visibleControls(_ window: NSWindow) -> Int {
        window.contentView?.layoutSubtreeIfNeeded()
        return views(window.contentView).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
    }

    private static func value<T>(_ label: String, on instance: Any) -> T? {
        Mirror(reflecting: instance).children.first { $0.label == label }?.value as? T
    }

    private static func wait(_ reason: String, until predicate: () -> Bool) async throws {
        let start = time()
        while !predicate() {
            try check(elapsed(since: start) < 8_000, "Timed out waiting for \(reason)")
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private static func check(_ passed: @autoclosure () -> Bool, _ message: String) throws {
        if !passed() { throw Failure(message) }
    }

    private static func get<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
