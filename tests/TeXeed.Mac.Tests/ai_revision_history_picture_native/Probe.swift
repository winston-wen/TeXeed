import AppKit
import Darwin

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        struct Version: Decodable {
            let id: String
            let marker: String
            let alt: String
            let file: String
            let width: Int
            let height: Int
            let color: String
        }
        let versions: [Version]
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
        let project = args[1]
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let old: Bool
        #if AI_HISTORY_PICTURES_BASELINE
        old = true
        #else
        old = false
        #endif
        func load(_ version: String? = nil) async throws -> AIRevisionHistoryPage {
            var request = BridgeRequest("aiRevisionHistory")
            request.root = project
            request.conversationId = "root"
            request.turnId = "exercise"
            request.revisionHistoryVersion = version
            return try await Bridge.required(request)
        }
        let initialHeap = heap()
        let started = ContinuousClock.now
        let page = try await load()
        #if AI_HISTORY_PICTURES_BASELINE
        let dialog = AIRevisionHistoryDialog(page: page, dark: true, load: { try await load($0) })
        #else
        let dialog = AIRevisionHistoryDialog(page: page, projectRoot: project, dark: true, load: { try await load($0) })
        #endif
        defer { dialog.close() }
        let panel = try require(NSApp.windows.first { $0.title == "第 1 轮 · 编辑历史" }, "Missing native history window")
        let body = try require(panel.contentView, "Missing history content")
        let chooser = try require(views(body).compactMap { $0 as? NSPopUpButton }.first, "Missing version chooser")
        let reader = try require(views(body).compactMap { $0 as? AIReadingTextView }.first, "Missing history reader")
        let scroller = try require(reader.enclosingScrollView, "History is not scrollable")
        body.layoutSubtreeIfNeeded()
        let opened = elapsed(started)
        var results: [[String: Any]] = []
        var renderedImages: [(version: Fixture.Version, image: NSImage)] = []

        func select(_ index: Int) throws {
            chooser.selectItem(at: index)
            let action = try require(chooser.action, "Missing native version selection action")
            try expect(NSApp.sendAction(action, to: chooser.target, from: chooser), "Version chooser did not dispatch")
        }
        func image(_ alt: String, in reader: AIReadingTextView) -> (picture: AIReadingPicture, range: NSRange, bitmap: NSImage)? {
            guard let storage = reader.textStorage else { return nil }
            var result: (AIReadingPicture, NSRange, NSImage)?
            storage.enumerateAttribute(.texeedReadingPicture, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard let picture = value as? AIReadingPicture, picture.alternative == alt, picture.resolved,
                      let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? AIReadingPictureAttachment,
                      let bitmap = attachment.image else { return }
                result = (picture, range, bitmap)
                stop.pointee = true
            }
            return result
        }
        func record(_ version: Fixture.Version) async throws {
            let selected = ContinuousClock.now
            let marker = version.marker + "。"
            try await until("rendered \(version.id)") { reader.string.contains(marker) }
            let textReady = elapsed(selected)
            if !old { try await until("decoded \(version.file)") { image(version.alt, in: reader) != nil } }
            try await Task.sleep(for: .milliseconds(80))
            body.layoutSubtreeIfNeeded()
            let box = scroller.documentVisibleRect
            let before = (reader.string as NSString).range(of: marker)
            let after = (reader.string as NSString).range(of: "图后标记。")
            let yBefore = try rectangle(before, in: reader).minY - box.minY
            let yAfter = try rectangle(after, in: reader).minY - box.minY
            try expect(yAfter > yBefore && abs(box.minY) < 0.5, "Version selection did not reset to the head")
            var stage: [String: Any] = ["version": version.id, "selectedIndex": chooser.indexOfSelectedItem,
                                        "views": views(body).filter { !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count,
                                        "controls": views(body).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count,
                                        "scrollTop": box.minY, "viewportHeight": box.height, "markerY": [yBefore, yAfter],
                                        "textMilliseconds": textReady, "settledMilliseconds": elapsed(selected)]
            if old {
                try expect(reader.string.contains("[图片] " + version.alt), "Historical relative-path fallback differed")
                stage["decodedPixels"] = [Int]()
            } else {
                let found = try require(image(version.alt, in: reader), "Wrong image in \(version.id)")
                let asset = URL(fileURLWithPath: project, isDirectory: true).appendingPathComponent(version.file).standardizedFileURL
                try expect(found.picture.url == asset, "Wrong projected image URL for \(version.id)")
                let frame = try rectangle(found.range, in: reader)
                try expect(box.contains(NSPoint(x: frame.midX, y: frame.midY)) && frame.height >= CGFloat(version.height),
                           "Decoded bitmap is outside the history viewport: \(frame)")
                stage["imageFrame"] = [frame.minX - box.minX, frame.minY - box.minY, frame.width, frame.height]
                renderedImages.append((version, found.bitmap))
            }
            results.append(stage)
        }

        let versions = Array(fixture.versions.reversed())
        try expect(page.versionId == "ai" && page.versions.map(\.id) == versions.map(\.id) && chooser.indexOfSelectedItem == 0,
                   "History did not initially select the latest AI revision")
        try expect(chooser.itemTitles[0].hasSuffix("AI") && chooser.itemTitles[1].hasSuffix("用户") &&
                   chooser.itemTitles[2].hasSuffix("原答 · AI"), "Author labels differ")
        let sequence = [0, 1, 2, 0]
        for (step, index) in sequence.enumerated() {
            if step > 0 { try select(index) }
            try await record(versions[index])
        }
        let finished = elapsed(started)
        let liveBytes = heap() - initialHeap
        for (index, rendered) in renderedImages.enumerated() {
            let data = try require(rendered.image.tiffRepresentation, "Missing rendered bitmap data")
            let bitmap = try require(NSBitmapImageRep(data: data), "Missing rendered pixels")
            let size = [bitmap.pixelsWide, bitmap.pixelsHigh]
            let version = rendered.version
            try expect(size == [version.width, version.height], "Wrong decoded size for \(version.id): \(size)")
            try expect(bitmap.samplesPerPixel >= 3 && bitmap.bitsPerSample == 8, "Unexpected decoded bitmap format")
            var channels = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            bitmap.getPixel(&channels, atX: version.width / 2, y: version.height / 2)
            let expected = try require(Int(version.color, radix: 16), "Invalid fixture color")
            let expectedChannels = [16, 8, 0].map { (expected >> $0) & 255 }
            try expect(zip(channels.prefix(3), expectedChannels).allSatisfy { abs($0.0 - $0.1) <= 2 },
                       "Wrong decoded pixels for \(version.id): \(channels)")
            results[index]["decodedPixels"] = size
            results[index]["decodedColor"] = channels.prefix(3).map { String(format: "%02X", $0) }.joined()
        }
        var rapid = false
        var capturedQuote = false
        if args.contains("--delayed") {
            let gate = URL(fileURLWithPath: args[3], isDirectory: true)
            try select(2)
            try await until("old-version image download is held") {
                FileManager.default.fileExists(atPath: gate.appendingPathComponent("requested").path)
            }
            try select(1)
            try select(0)
            try await until("rapid selection shows and decodes the latest revision") {
                reader.string.contains("AI稿。") && image(versions[0].alt, in: reader) != nil
            }
            try Data().write(to: gate.appendingPathComponent("release"))
            try await until("delayed old asset returned") {
                FileManager.default.fileExists(atPath: gate.appendingPathComponent("returned").path)
            }
            try await Task.sleep(for: .milliseconds(160))
            try expect(!reader.string.contains("原答。") && chooser.indexOfSelectedItem == 0 && image(versions[0].alt, in: reader) != nil &&
                       image("延迟旧图", in: reader) == nil && scroller.documentVisibleRect.minY < 0.5,
                       "Late image from the previous selection changed the newer version")
            rapid = true
            #if !AI_HISTORY_PICTURES_BASELINE
            let original = versions[2]
            let anchor = AIAnswerAnchor(turnId: "exercise", segmentId: "body", offset: 0, length: 1, quote: original.alt,
                                        revision: "original", textOffset: nil, capturedRevisionId: nil, previewBefore: nil,
                                        previewAfter: nil, previewKind: "image", previewSource: original.alt, previewNumber: nil,
                                        previewTableMarkdown: nil, previewImageUri: original.file, previewParts: nil)
            let quote = AIRevisionHistoryDialog(quote: anchor, turnNumber: 1, dark: true)
            defer { quote.close() }
            let captured = try require(NSApp.windows.first { $0.title == "第 1 轮 · 批注时的原文" }?.contentView,
                                       "Missing hidden historical-quote window")
            let quoteReader = try require(views(captured).compactMap { $0 as? AIReadingTextView }.first, "Missing historical-quote reader")
            captured.layoutSubtreeIfNeeded()
            try expect(quoteReader.string == original.alt && image(original.alt, in: quoteReader) == nil,
                       "The ambiguous capture should show only its saved literal alternate text")
            capturedQuote = true
            #endif
        }
        try expect(NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive &&
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == front, "Hidden history moved to the foreground")
        return ["openedMilliseconds": opened, "settledMilliseconds": finished, "netLiveHeapBytes": liveBytes,
                "stages": results, "rapidSelectionVerified": rapid, "capturedQuoteAlternateTextVerified": capturedQuote, "foregroundChanged": false]
    }

    static func elapsed(_ started: ContinuousClock.Instant) -> Double {
        let duration = started.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func rectangle(_ range: NSRange, in reader: NSTextView) throws -> NSRect {
        try expect(range.location != NSNotFound, "Missing paragraph marker or picture")
        let layout = try require(reader.layoutManager, "Missing native text layout")
        let container = try require(reader.textContainer, "Missing native text container")
        layout.ensureLayout(forCharacterRange: range)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = reader.textContainerOrigin
        return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
    }

    static func until(_ description: String, ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(7)
        while !ready() {
            try expect(ContinuousClock.now < deadline, "Timed out before \(description)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }
}
