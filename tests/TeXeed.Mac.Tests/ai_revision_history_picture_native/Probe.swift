import AppKit
import Darwin

@MainActor private final class AnswerProbeWindow: TeXeedWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
}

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
        #if !AI_HISTORY_PICTURES_BASELINE && !AI_HISTORY_PICTURE_ANCHOR_BASELINE
        if args.contains("--ordinary") {
            return try await ordinary(project, version: require(fixture.versions.last, "Missing ordinary fixture"))
        }
        #endif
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
        let capturesGeometry = args.contains("--geometry")
        let opensPreview = args.contains("--preview-action")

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
                #if !AI_HISTORY_PICTURE_ANCHOR_BASELINE
                if found.picture.projectsFromBaseline {
                    try await until("visible projected picture") {
                        views(body).contains { $0 is AIReadingPictureSurface && $0.frame.height > 0 }
                    }
                } else {
                    try expect(box.contains(NSPoint(x: frame.midX, y: frame.midY)) && frame.height >= CGFloat(version.height),
                               "Decoded bitmap is outside the history viewport: \(frame)")
                }
                #else
                try expect(box.contains(NSPoint(x: frame.midX, y: frame.midY)) && frame.height >= CGFloat(version.height),
                           "Decoded bitmap is outside the history viewport: \(frame)")
                #endif
                stage["imageFrame"] = [frame.minX - box.minX, frame.minY - box.minY, frame.width, frame.height]
                renderedImages.append((version, found.bitmap))
                if capturesGeometry {
                    var shapes: [[String: Any]] = []
                    let outer = panel.frame
                    for (width, height): (CGFloat, CGFloat) in [(720, 560), (420, 235), (720, 170)] {
                        panel.setFrame(NSRect(x: outer.minX, y: outer.maxY - height, width: width, height: height),
                                       display: true)
                        body.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(35))
                        let place = try rectangle(found.range, in: reader)
                        let viewport = scroller.documentVisibleRect
                        let expected = try require(Int(version.color, radix: 16), "Invalid fixture color")
                        let color = [16, 8, 0].map { (expected >> $0) & 255 }
                        let media = try picturePixels(in: scroller.contentView, document: reader,
                                                     sampleX: place.minX + 2, color: color)
                        let projected = views(reader).filter { $0.accessibilityIdentifier() == "TeXeed.AI.History.Picture" }
                        shapes.append(["width": width, "height": height, "clip": rect(viewport),
                                       "rawAttachment": rect(place), "visibleInkBands": media,
                                       "visiblePictureControls": projected.map { rect($0.frame) },
                                       "textLines": try lines(for: [before, found.range, after], in: reader)])
                    }
                    panel.setFrame(outer, display: true)
                    body.layoutSubtreeIfNeeded()
                    stage["geometry"] = shapes
                }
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
        var openedFullImage = false
        var historyPreviewState: [String: Any] = [:]
        weak var exercisedPreview: NSWindow?
        #if !AI_HISTORY_PICTURE_ANCHOR_BASELINE
        if opensPreview, !old {
            try expect(!panel.isVisible && !NSApp.isActive, "Opening history changed focus before requesting a preview")
            try await until("visible history image action") { views(reader).contains { $0 is AIReadingPictureSurface } }
            let imageControl = try require(views(reader).compactMap { $0 as? AIReadingPictureSurface }.first,
                                           "No projected native history image control")
            _ = panel.makeFirstResponder(imageControl)
            let close = Timer(timeInterval: 0.12, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let preview = NSApp.modalWindow, preview.title == versions[0].alt, preview.parent === panel,
                       let canvas = preview.contentView,
                       let viewport = views(canvas).compactMap({ $0 as? NSScrollView }).first,
                       let picture = viewport.documentView?.subviews.compactMap({ $0 as? NSImageView }).first,
                       let original = picture.image {
                        exercisedPreview = preview
                        let native = NSSize(width: versions[0].width, height: versions[0].height)
                        openedFullImage = original.size == native && picture.frame.size == native &&
                            !viewport.hasHorizontalScroller && !viewport.hasVerticalScroller &&
                            (preview.firstResponder as? NSButton)?.title == "关闭"
                        let fitted = picture.frame
                        if let plus = views(canvas).compactMap({ $0 as? NSButton }).first(where: { $0.title == "+" }) {
                            plus.performClick(nil)
                        }
                        let enlarged = picture.frame
                        openedFullImage = openedFullImage && enlarged.width == native.width * 1.25 &&
                            enlarged.height == native.height * 1.25 && !viewport.hasHorizontalScroller && !viewport.hasVerticalScroller
                        historyPreviewState = ["initialImage": rect(fitted), "oneStepLarger": rect(enlarged),
                                               "verticalRail": viewport.hasVerticalScroller, "horizontalRail": viewport.hasHorizontalScroller]
                        if let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: preview.windowNumber,
                                                         context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                         isARepeat: false, keyCode: 53) {
                            preview.sendEvent(escape)
                            return
                        }
                    }
                    NSApp.stopModal()
                }
            }
            RunLoop.main.add(close, forMode: .modalPanel)
            imageControl.performClick(nil)
            close.invalidate()
            try expect(openedFullImage && NSApp.modalWindow == nil && panel.firstResponder === imageControl,
                       "History image preview did not preserve its original size, focus or Escape closure")
        }
        #endif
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
        let foregroundChanged = NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier != front
        if opensPreview {
            // The act of previewing may order its owner. The preview must not
            // retain a modal session or remain attached after the close action.
            try await until("preview closes and detaches") {
                guard let preview = exercisedPreview else { return true }
                return !preview.isVisible && preview.parent !== panel && NSApp.modalWindow !== preview
            }
        } else {
            try expect(NSApp.windows.allSatisfy { !$0.isVisible } && !foregroundChanged, "Hidden history moved to the foreground")
        }
        return ["openedMilliseconds": opened, "settledMilliseconds": finished, "netLiveHeapBytes": liveBytes,
                "stages": results, "rapidSelectionVerified": rapid, "capturedQuoteAlternateTextVerified": capturedQuote,
                "openedFullImage": openedFullImage, "imagePreview": historyPreviewState, "foregroundChanged": foregroundChanged]
    }

    #if !AI_HISTORY_PICTURES_BASELINE && !AI_HISTORY_PICTURE_ANCHOR_BASELINE
    static func ordinary(_ project: String, version: Fixture.Version) async throws -> [String: Any] {
        let window = AnswerProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "Missing ordinary window content")
        let workspace = AIWorkspaceView(frame: content.bounds)
        workspace.autoresizingMask = [.width, .height]
        content.addSubview(workspace)
        let controller = AIWorkspaceController(view: workspace, window: window)
        defer { withExtendedLifetime(controller) {} }
        controller.show(root: project, selecting: "root")
        let reader = try require(views(workspace).compactMap { $0 as? AIReadingTextView }.first, "Missing ordinary reader")
        let clip = try require(reader.enclosingScrollView?.contentView, "Missing reader viewport")
        var picture: AIReadingPictureSurface? {
            reader.subviews.compactMap { $0 as? AIReadingPictureSurface }.first
        }
        try await until("image in ordinary answer") {
            workspace.layoutSubtreeIfNeeded()
            return picture?.accessibilityIdentifier() == "TeXeed.AI.Answer.Picture"
        }
        let surface = try require(picture, "Missing projected ordinary picture")
        let offset = try require(surface.sourceOffset, "Missing source offset")
        let string = reader.string as NSString
        let preceding = string.range(of: "另一答复段标记。")
        let extra = string.range(of: "第一段额外标记。")
        let marker = string.range(of: version.marker + "。")
        let after = string.range(of: "图后标记。")
        let imageRange = NSRange(location: offset, length: 1)
        let opening = extra.length > 0 ? extra : (marker.length > 0 ? marker : imageRange)
        let sequence = try lines(for: [preceding, opening, imageRange, after], in: reader)
        let openingRect = try require(sequence[1]["rect"] as? [CGFloat], "Missing answer top")
        let anchors = try sequence.map { try require($0["glyph"] as? [CGFloat], "Missing baseline")[1] - openingRect[1] }
        let frame = surface.frame.offsetBy(dx: 0, dy: -openingRect[1])
        let expectedBaseline: CGFloat = extra.length > 0 ? 136.55 : marker.length > 0 ? 60.3 : 22.175
        let expectedTop = max(0, expectedBaseline - CGFloat(version.height))
        // The older turn, question and process are on the same AppKit canvas,
        // but the Windows reader can only paint inside its own answer segment.
        try expect(abs(frame.minY - expectedTop) < 0.14 && abs(frame.maxY - expectedBaseline) < 0.14 &&
                   abs(frame.width - CGFloat(version.width)) < 0.08,
                   "Ordinary picture projection does not match Windows: \(frame), baselines \(anchors)")
        try expect(abs(anchors[3] - expectedBaseline - 38.125) < 0.14, "Picture pushed its answer's following text")
        let expected = try require(Int(version.color, radix: 16), "Missing fixture ink")
        let ink = try picturePixels(in: clip, document: reader, sampleX: surface.frame.minX + 2,
                                    color: [16, 8, 0].map { (expected >> $0) & 255 })
        let viewportTop = reader.visibleRect.minY
        let bands = ink.map { $0.map { $0 + viewportTop - openingRect[1] } }
        try expect(bands.count == 1 && abs(bands[0][0] - frame.minY) < 1.1 && abs(bands[0][1] - frame.maxY) < 1.1,
                   "Picture color crossed the segment's actual clip, or did not paint: \(bands), \(frame)")
        let target = NSPoint(x: surface.frame.midX, y: surface.frame.minY + 2)
        try expect(reader.pictureIndex(at: target) == offset && reader.pictureIndex(at:
            NSPoint(x: target.x, y: openingRect[1] - 1)) == nil, "Image hit target crosses its clipped opening")
        return ["relativeFrame": rect(frame), "pixelBands": bands, "baselines": anchors,
                "leading": extra.length > 0, "startsWithImage": marker.length == 0,
                "width": content.frame.width, "surface": surface.accessibilityIdentifier()]
    }
    #endif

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

    static func rect(_ box: NSRect) -> [CGFloat] { [box.minX, box.minY, box.width, box.height] }

    static func lines(for ranges: [NSRange], in reader: NSTextView) throws -> [[String: Any]] {
        let layout = try require(reader.layoutManager, "Missing line layout")
        return try ranges.map { range in
            try expect(range.length > 0 && range.location != NSNotFound, "Missing requested line")
            layout.ensureLayout(forCharacterRange: range)
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = layout.location(forGlyphAt: glyph)
            let origin = reader.textContainerOrigin
            return ["rect": rect(line.offsetBy(dx: origin.x, dy: origin.y)),
                    "glyph": [line.minX + origin.x + location.x, line.minY + origin.y + location.y]]
        }
    }

    static func picturePixels(in clip: NSClipView, document: NSView, sampleX: CGFloat, color: [Int]) throws -> [[CGFloat]] {
        let area = clip.bounds
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(area.width.rounded(.up)),
            pixelsHigh: Int(area.height.rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "Missing rendered viewport")
        bitmap.size = area.size
        let context = try require(NSGraphicsContext(bitmapImageRep: bitmap), "Missing viewport drawing context")
        clip.displayIgnoringOpacity(area, in: context)
        context.flushGraphics()
        let sample = clip.convert(NSPoint(x: sampleX, y: 0), from: document)
        let x = Int((sample.x - area.minX) * CGFloat(bitmap.pixelsWide) / area.width)
        try expect((0..<bitmap.pixelsWide).contains(x), "Picture sample is outside the viewport")
        var height: [[CGFloat]] = []
        var beginning: Int?
        let factor = area.height / CGFloat(bitmap.pixelsHigh)
        for y in 0...bitmap.pixelsHigh {
            let matches: Bool
            if y < bitmap.pixelsHigh, let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                matches = zip([pixel.redComponent, pixel.greenComponent, pixel.blueComponent], color)
                    .allSatisfy { abs($0.0 * 255 - CGFloat($0.1)) < 4 }
            } else { matches = false }
            if matches, beginning == nil { beginning = y }
            if !matches, let start = beginning {
                height.append([CGFloat(start) * factor, CGFloat(y) * factor])
                beginning = nil
            }
        }
        return height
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
