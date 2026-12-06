import AppKit
import CoreGraphics
import Darwin

@MainActor
@main struct PageSetupFocusProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static var exportDestination: URL?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
                let baseline = CommandLine.arguments.contains("--baseline")
                if let index = CommandLine.arguments.firstIndex(of: "--geometry") {
                    exportDestination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
                }
                let result = try await run(fixture: fixture, baseline: baseline, formal: CommandLine.arguments.contains("--formal"))
                let output = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: output, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    private static func run(fixture: URL, baseline: Bool, formal: Bool) async throws -> [String: Any] {
        let app = NSApplication.shared
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let source = try PDFPrintSource(data: Data(contentsOf: fixture), title: "MixedColors", readingPage: 0,
                                        visiblePageRect: nil, originalURL: fixture)
        let owner = TeXeedWindow(contentRect: NSRect(x: -4000, y: 0, width: 800, height: 600),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        owner.isReleasedWhenClosed = false
        owner.orderBack(nil)
        defer { owner.close() }
        AdvancedPrintWindow.open(source: source, owner: owner)
        let parent = try get(owner.attachedSheet, "Missing native Advanced Print sheet")
        let controller = try get(parent.windowController, "Missing print controller")
        defer {
            if owner.attachedSheet === parent { owner.endSheet(parent) }
            controller.close()
        }
        let setup = try get(views(parent.contentView).compactMap { $0 as? NSButton }.first { $0.title == "页面设置…" },
                            "Missing native Page Setup action")
        let setupAction = try get(setup.action, "Missing Page Setup selector")

        func openSetup() throws -> (sheet: NSWindow, paper: NSPopUpButton, width: NSTextField) {
            try check(app.sendAction(setupAction, to: setup.target, from: setup), "Page Setup action did not dispatch")
            let sheet = try get(parent.attachedSheet, "Missing installed Page Setup sheet")
            let children = views(sheet.contentView)
            let paper = try get(children.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.last == "自定义" },
                                "Missing paper size choice")
            let width = try get(children.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "纸张宽度 mm" },
                                "Missing paper width field")
            return (sheet, paper, width)
        }
        func activateWidth(_ setup: (sheet: NSWindow, paper: NSPopUpButton, width: NSTextField)) throws -> NSTextView {
            setup.paper.selectItem(withTitle: "自定义")
            let action = try get(setup.paper.action, "Missing custom paper size selector")
            try check(app.sendAction(action, to: setup.paper.target, from: setup.paper), "Custom paper action did not dispatch")
            try check(setup.width.isEnabled && setup.sheet.makeFirstResponder(setup.width), "Could not focus the width input")
            return try get(setup.width.currentEditor() as? NSTextView, "Missing native width field editor")
        }
        func key(_ characters: String, code: UInt16, window: NSWindow) throws -> NSEvent {
            try get(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                    "Could not create a native key event")
        }
        func type(_ string: String, to editor: NSTextView) {
            editor.insertText(string, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        }
        func dispatchKey(_ event: NSEvent, in sheet: NSWindow) -> Bool {
            if sheet.performKeyEquivalent(with: event) { return true }
            let item = views(sheet.contentView).compactMap { $0 as? NSButton }.first { $0.keyEquivalent == event.characters }
            return item?.performKeyEquivalent(with: event) == true
        }

        func previewSize() async throws -> [String: Any] {
            let children = views(parent.contentView)
            let label = try get(children.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("纸张 ·") },
                                "Missing native paper size summary")
            let preview = try get(children.first { $0.accessibilityLabel() == "打印纸张预览" }, "Missing native paper preview")
            func image() -> PrintPreviewTestArtwork? { read("image", on: preview) }
            try await wait("paper preview raster") { image() != nil }
            let raster = try get(image(), "Missing rendered preview")
            let layout: PDFPrintLayout = try get(read("layout", on: preview), "Missing native paper layout")
            var summary: [String: Any] = ["label": label.stringValue,
                "paperPoints": [Double(layout.paper.width), Double(layout.paper.height)]]
            #if TEXEED_VECTOR_PRINT_PROBE
            try check(abs(raster.size.width - layout.paper.width) < 0.01 &&
                      abs(raster.size.height - layout.paper.height) < 0.01, "Artwork and preview layout disagree")
            summary["artworkPoints"] = [Double(raster.size.width), Double(raster.size.height)]
            #else
            summary["previewPixels"] = [raster.width, raster.height]
            #endif
            return summary
        }

        var geometry: [String: Any] = [:]
        if exportDestination != nil { geometry["initialPaper"] = try await previewSize() }
        let initial = try openSetup()
        let initialFocus = initial.sheet.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
        let widthEditor = try activateWidth(initial)
        let enter = try key("\r", code: 36, window: initial.sheet)
        let digit = try key("5", code: 23, window: initial.sheet)
        type("24", to: widthEditor)
        widthEditor.setSelectedRange(NSRange(location: 1, length: 1))
        initial.sheet.contentView?.layoutSubtreeIfNeeded()
        let initialControls = visibleControls(initial.sheet)
        let bytes = mallocBytes()
        let start = now()
        let handled = dispatchKey(enter, in: initial.sheet)
        let duration = elapsed(since: start)
        try check(handled, "The Page Setup window did not handle native Return")
        let issue = try get(views(initial.sheet.contentView).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityLabel() == "打印设置错误" }, "Missing validation message")
        try check(parent.attachedSheet === initial.sheet && !issue.isHidden && issue.stringValue.contains("25–2000"),
                  "Invalid width accepted or validation message missing")
        if exportDestination != nil {
            let rejected = try await previewSize()
            let original = geometry["initialPaper"] as? [String: Any]
            try check(rejected["paperPoints"] as? [Double] == original?["paperPoints"] as? [Double],
                      "Rejected width changed the previous paper preview")
            geometry["afterRejectedWidth"] = rejected
        }
        let retained = initial.sheet.firstResponder === widthEditor && initial.width.currentEditor() === widthEditor
        let selection = retained ? widthEditor.selectedRange() : NSRange(location: NSNotFound, length: 0)
        try check(retained != baseline, "Unexpected active width editor after validation")

        try await Task.sleep(for: .milliseconds(115))
        let net = mallocBytes() - bytes
        let afterControls = visibleControls(initial.sheet)
        let focusBeforeRepair = initial.sheet.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
        if retained {
            try check(selection == NSRange(location: 1, length: 1), "Validation changed the native selection")
            initial.sheet.firstResponder?.keyDown(with: digit)
            try check(widthEditor.string == "25", "A direct correction did not reach the focused text field")
            try check(dispatchKey(enter, in: initial.sheet), "Return did not accept corrected paper width")
            try await wait("accepted width") { parent.attachedSheet == nil }
        } else {
            // Avoid the AppKit alert sound for an unhandled key while verifying the native input target.
            _ = initial.sheet.firstResponder?.tryToPerform(#selector(NSText.insertText(_:)), with: "5")
            try check(initial.width.stringValue == "24" && parent.attachedSheet === initial.sheet,
                      "A detached field unexpectedly received the next input")
            let esc = try key("\u{1b}", code: 53, window: initial.sheet)
            try check(dispatchKey(esc, in: initial.sheet), "Escape did not cancel the invalid entry")
            try await wait("canceled width") { parent.attachedSheet == nil }
        }

        if let destination = exportDestination {
            let preview = try await previewSize()
            let paper = try get(preview["paperPoints"] as? [Double], "Missing effective paper points")
            try check(paper.count == 2 && abs(paper[0] - PDFPrintPlan.points(25)) < 0.01 &&
                      abs(paper[1] - PDFPrintPlan.points(297)) < 0.01, "No-device preview did not use the accepted size")
            geometry["afterCorrectedWidth"] = preview
            let save = try get(views(parent.contentView).compactMap { $0 as? NSButton }
                .first { $0.title == "保存排版 PDF…" }, "Missing native Save PDF action")
            let selector = try get(save.action, "Missing save selector")
            try check(app.sendAction(selector, to: save.target, from: save), "Native PDF export did not dispatch")
            try await wait("rendered output PDF") { save.isEnabled && FileManager.default.fileExists(atPath: destination.path) }
            let pdf = try get(CGPDFDocument(destination as CFURL), "Could not open the actual export")
            try check(pdf.numberOfPages == 3, "Wrong exported page count")
            let boxes = try (1...pdf.numberOfPages).map { index in
                try get(pdf.page(at: index), "Missing exported page").getBoxRect(.mediaBox)
            }
            try check(abs(boxes[0].width - paper[0]) < 0.01 && abs(boxes[0].height - paper[1]) < 0.01,
                      "Exported MediaBox and preview paper diverged")
            geometry["exportMediaBoxesPoints"] = boxes.map { [Double($0.width), Double($0.height)] }
        }

        if !formal {
            let restored = try openSetup()
            let expected = baseline ? 210.0 : 25.0
            try check(restored.width.doubleValue == expected, "Paper Setup reopened with a different accepted width")
            let draft = try activateWidth(restored)
            type("24", to: draft)
            let escape = try key("\u{1b}", code: 53, window: restored.sheet)
            try check(dispatchKey(escape, in: restored.sheet), "Escape did not cancel the active width editor")
            try await wait("closing editor via Escape") { parent.attachedSheet == nil }
            let final = try openSetup()
            try check(final.width.doubleValue == expected, "Cancel wrote back invalid paper width")
            parent.endSheet(final.sheet)
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "Probe changed the foreground")
        var results: [String: Any] = [
            "validationError": issue.stringValue,
            "focusedResponderOnOpen": initialFocus,
            "focusedResponderAfterValidation": focusBeforeRepair,
            "editorRetained": retained,
            "retainedSelection": retained ? [selection.location, selection.length] as Any : NSNull(),
            "widthAcceptedAfterKeyWithoutRefocus": retained ? 25 as Any : NSNull(),
            "dispatchMilliseconds": duration,
            "netLiveMallocBytes": net,
            "visibleControls": [initialControls, afterControls]
        ]
        if exportDestination != nil { results["paperGeometry"] = geometry }
        return results
    }

    private static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap(views)
    }

    private static func visibleControls(_ window: NSWindow) -> Int {
        window.contentView?.layoutSubtreeIfNeeded()
        return views(window.contentView).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
    }

    private static func read<T>(_ name: String, on object: Any) -> T? {
        Mirror(reflecting: object).children.first { $0.label == name }?.value as? T
    }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(since start: UInt64) -> Double { Double(now() - start) / 1_000_000 }

    private static func mallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func wait(_ description: String, until predicate: () -> Bool) async throws {
        let start = now()
        while !predicate() {
            try check(elapsed(since: start) < 6_000, "Timed out waiting for " + description)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func get<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
