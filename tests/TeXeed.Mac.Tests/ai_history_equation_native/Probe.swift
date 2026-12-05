import AppKit
import CoreText
import Darwin

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let activeTurn: String
        let historicalCaption: String
        let liveCaption: String
        let single: String
        let multi: String
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let report = try await run()
                let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1]
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let historical = args.contains("--before")
        let numberSize: CGFloat = args.contains("--baseline-number-font") ? 18 : 13
        func load(_ version: String? = nil) async throws -> AIRevisionHistoryPage {
            var request = BridgeRequest("aiRevisionHistory")
            request.root = root
            request.conversationId = "root"
            request.turnId = fixture.activeTurn
            request.revisionHistoryVersion = version
            return try await Bridge.required(request)
        }
        let latest = try await load()
        #if TEXEED_HISTORY_LEGACY_INIT
        let dialog = AIRevisionHistoryDialog(page: latest, dark: true, load: { try await load($0) })
        #else
        let dialog = AIRevisionHistoryDialog(page: latest, projectRoot: root, dark: true, load: { try await load($0) })
        #endif
        defer { dialog.close() }
        let window = try require(NSApp.windows.first { $0.title.hasSuffix("轮 · 编辑历史") }, "Missing native history window")
        let body = try require(window.contentView, "Missing native history content")
        let chooser = try require(views(body).compactMap { $0 as? NSPopUpButton }.first, "Missing chooser")
        let pane = try require(views(body).compactMap { $0 as? AIWorkspaceView }.first, "Missing native history pane")
        let reader = try require(views(body).compactMap { $0 as? AIReadingTextView }.first, "Missing native historical reader")
        let scroll = try require(reader.enclosingScrollView, "Missing history viewport")
        let popover = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPopover" }?.value as? NSPopover,
                                  "Missing product equation preview")
        func select(_ index: Int) throws {
            chooser.selectItem(at: index)
            let action = try require(chooser.action, "Missing version action")
            try expect(NSApp.sendAction(action, to: chooser.target, from: chooser), "Version selection was not dispatched")
        }
        func activate(_ caption: String) throws -> Bool {
            let range = (reader.string as NSString).range(of: caption)
            try expect(range.location != NSNotFound, "Missing saved caption " + caption)
            guard let link = reader.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) else { return false }
            return pane.textView(reader, clickedOnLink: link, at: range.location)
        }
        func doubleClick(_ caption: String) throws {
            let range = (reader.string as NSString).range(of: caption)
            let frame = try rectangle(range, in: reader)
            let point = reader.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 2, pressure: 1), "Could not form process-local double click")
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            reader.mouseDown(with: try event(.leftMouseDown))
        }
        func graphic() -> NSImageView? {
            popover.contentViewController.map { views($0.view).compactMap { $0 as? NSImageView }.first } ?? nil
        }
        func label(_ title: String) -> NSTextField? {
            popover.contentViewController.map { views($0.view).compactMap { $0 as? NSTextField }.first { $0.stringValue == title } } ?? nil
        }
        func numberMetrics(_ title: String) throws -> [String: Any] {
            let caption = try require(label(title), "Missing native historical formula number \(title)")
            let font = try require(caption.font, "Missing native historical formula number font")
            try expect(font.familyName == "Times New Roman" && font.pointSize == numberSize,
                       "Wrong historical formula number font: \(font)")
            let line = CTLineCreateWithAttributedString(caption.attributedStringValue)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return ["font": font.fontName, "size": font.pointSize, "inkWidth": ink.width, "inkHeight": ink.height]
        }
        let latestCaption = "(" + fixture.liveCaption + ")"
        let frozenCaption = "(" + fixture.historicalCaption + ")"
        try expect(chooser.indexOfSelectedItem == 0 && reader.string.contains(latestCaption), "Latest historical revision was not selected")
        try select(1)
        try await until("original revision displayed") { reader.string.contains(frozenCaption) && !reader.string.contains("已校对。") }
        body.layoutSubtreeIfNeeded()
        let offset = scroll.documentVisibleRect.minY
        let originalY = try rowY(frozenCaption, reader: reader, scroll: scroll)
        let started = ContinuousClock.now
        let initialHeap = heap()
        let handled = try activate(frozenCaption)
        let immediate = elapsed(started)
        let initialImage = graphic()?.image
        if historical {
            try expect(!handled, "Baseline unexpectedly previews the frozen cross-turn reference")
        } else {
            try expect(handled, "Native history reference did not dispatch")
            try await until("historical TeX asset") {
                guard let image = graphic()?.image else { return false }
                return image !== initialImage && image.size.height > 30
            }
        }
        let assetReady = elapsed(started)
        try await Task.sleep(for: .milliseconds(80))
        let settled = elapsed(started)
        let controls = popover.contentViewController.map { views($0.view).filter { $0 is NSControl }.count } ?? 0
        let bytes = heap() - initialHeap
        let finalY = try rowY(frozenCaption, reader: reader, scroll: scroll)
        try expect(offset == scroll.documentVisibleRect.minY && abs(finalY - originalY) < 0.5, "Preview moved the historical reference")
        let recordedImage = graphic()
        let assetSize = recordedImage?.image.map { [$0.size.width, $0.size.height] } ?? []
        let captionMetrics = historical ? [:] : try numberMetrics(frozenCaption)
        var latestMetrics: [String: Any] = [:]
        var verifiedMissing = false
        var verifiedSwitch = false
        var crossDoubleKeptPreview = false
        var localDoubleRevealedFormula = false
        var localTargetViewportFrame: [CGFloat] = []
        var localOffsets: [CGFloat] = []
        if !historical {
            try expect(recordedImage?.accessibilityLabel() == fixture.multi && label(frozenCaption) != nil,
                       "Wrong historic TeX or window caption")
            if !args.contains("--measure") {
                let body = popover.contentViewController
                try doubleClick(frozenCaption)
                try expect(popover.contentViewController === body && scroll.documentVisibleRect.minY == offset,
                           "Cross-turn double click replaced the historical preview or navigated away")
                crossDoubleKeptPreview = true
                let local = try activate("(1)")
                try expect(local && graphic()?.accessibilityLabel() == fixture.single && label("(1)") != nil,
                           "The historical local reference showed the wrong formula")
                _ = try numberMetrics("(1)")
                let before = scroll.documentVisibleRect.minY
                try doubleClick("(1)")
                let selection = reader.selectedRange()
                try expect(selection.length > 0 && selection.location < (reader.textStorage?.length ?? 0),
                           "Local double click did not select its historical formula")
                let group = reader.textStorage?.attribute(.texeedFormulaGroup, at: selection.location, effectiveRange: nil) as? AIFormulaGroup
                let zone = scroll.documentVisibleRect
                let frame = try rectangle(selection, in: reader)
                try expect(popover.contentViewController == nil && group?.specification.source == fixture.single &&
                           frame.minY >= zone.minY - 0.5 && frame.maxY <= zone.maxY + 0.5,
                           "Local double click failed to expose its exact historical formula")
                localTargetViewportFrame = [frame.minX - zone.minX, frame.minY - zone.minY, frame.width, frame.height]
                localOffsets = [before, zone.minY]
                localDoubleRevealedFormula = true
                let missing = try activate("(66:1 ?)")
                try expect(missing && label("未找到引用的公式") != nil && graphic() == nil,
                           "A historically missing equation acquired the current target")
                verifiedMissing = true
                try select(0)
                try await until("latest text after switching versions") { reader.string.contains("已校对。") }
                let newer = try activate(latestCaption)
                try expect(newer && graphic()?.accessibilityLabel() == fixture.single && label(latestCaption) != nil,
                           "The previous version's preview survived the version switch")
                latestMetrics = try numberMetrics(latestCaption)
                verifiedSwitch = true
            }
        }
        try expect(NSApp.activationPolicy() == .prohibited && NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive,
                   "Native preview exposed a desktop window")
        return ["handled": handled, "caption": frozenCaption, "oldTeX": recordedImage?.accessibilityLabel() ?? "",
                "assetSize": assetSize, "referenceViewportY": [originalY, finalY], "scrollOffset": offset,
                "dispatchMilliseconds": immediate, "assetMilliseconds": assetReady, "settledMilliseconds": settled,
                "netLiveHeapBytes": bytes, "previewControls": controls, "missingStayedMissing": verifiedMissing,
                "switchReloadedPreview": verifiedSwitch, "crossDoubleKeptPreview": crossDoubleKeptPreview,
                "localDoubleRevealedFormula": localDoubleRevealedFormula,
                "localTargetViewportFrame": localTargetViewportFrame, "localOffsets": localOffsets,
                "savedCaptionGlyphs": captionMetrics, "latestCaptionGlyphs": latestMetrics]
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func rowY(_ text: String, reader: AIReadingTextView, scroll: NSScrollView) throws -> CGFloat {
        let range = (reader.string as NSString).range(of: text)
        return try rectangle(range, in: reader).minY - scroll.documentVisibleRect.minY
    }

    static func rectangle(_ range: NSRange, in reader: AIReadingTextView) throws -> NSRect {
        try expect(range.location != NSNotFound, "Missing selected formula or link")
        let layout = try require(reader.layoutManager, "Missing TextKit history layout")
        let container = try require(reader.textContainer, "Missing TextKit history container")
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = reader.textContainerOrigin
        return box.offsetBy(dx: origin.x, dy: origin.y)
    }

    static func until(_ description: String, ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while !ready() {
            try expect(ContinuousClock.now < end, "Timed out before " + description)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func elapsed(_ started: ContinuousClock.Instant) -> Double {
        let duration = started.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
