import AppKit

@main @MainActor
private struct ComposerProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.contains("--numeric-wrap") { try await numericWrap() }
                else if CommandLine.arguments.contains("--alignment") { try await alignment() }
                else if CommandLine.arguments.contains("--measure") { try await measure() }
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
    private final class NumericWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private static func numericWrap() async throws {
        let window = NumericWindow(contentRect: NSRect(x: -3000, y: 60, width: 390, height: 510),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderBack(nil)
        guard let editor = all(view).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "AI 对话输入" }),
              let ruler = all(view).compactMap({ $0 as? AIComposerLineNumbers }).first,
              let scroll = editor.enclosingScrollView, let container = editor.textContainer, let layout = editor.layoutManager else {
            throw Failure(errorDescription: "Missing native numeric editor")
        }
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: CommandLine.arguments[1])
        try await wait { editor.isEditable }
        let recordOnly = CommandLine.arguments.contains("--record-numeric")
        let captureViewport = CommandLine.arguments.contains("--capture-viewport")
        let railCheck = CommandLine.arguments.contains("--rail")
        let draft = String(repeating: "123 ", count: 38)

        func arrange() {
            view.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)
        }
        func resize(to width: CGFloat) {
            // The panel margins, line ruler and steering column are outside the measured text viewport.
            window.setContentSize(NSSize(width: width + ruler.ruleThickness + 21 + 15 + 35, height: 510))
            arrange()
        }
        func replace(_ text: String) {
            view.focusComposer()
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            arrange()
        }
        func scrollTo(_ position: CGFloat) {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = editor.frame.minY + position
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func viewportInsets() -> [CGFloat] {
            guard let area = scroll.superview else { return [] }
            let viewport = area.convert(scroll.contentView.bounds, from: scroll.contentView)
            let top = area.isFlipped ? viewport.minY - area.bounds.minY : area.bounds.maxY - viewport.maxY
            let bottom = area.bounds.height - top - viewport.height
            return [top, scroll.contentView.bounds.height, bottom]
        }
        func snapshot() -> [String: Any] {
            scrollTo(0)
            arrange()
            let glyphRange = layout.glyphRange(for: container)
            var starts: [Int] = []
            var height: [CGFloat] = []
            var firstX: [CGFloat] = []
            layout.enumerateLineFragments(forGlyphRange: glyphRange) { fragment, _, _, glyphs, _ in
                starts.append(layout.characterIndexForGlyph(at: glyphs.location))
                height.append(fragment.minY + layout.location(forGlyphAt: glyphs.location).y)
                if firstX.isEmpty {
                    firstX = (glyphs.location..<min(NSMaxRange(glyphs), glyphs.location + 3)).map {
                        layout.location(forGlyphAt: $0).x
                    }
                }
            }
            let rulerBaseline = ruler.visibleLabels().map { editor.convert($0.baseline, from: ruler).y - editor.textContainerOrigin.y }
            return ["outerWidth": scroll.bounds.width - ruler.ruleThickness, "viewport": container.containerSize.width - container.lineFragmentPadding,
                    "lineStarts": starts, "firstX": firstX, "bodyBaselines": height, "rulerBaselines": rulerBaseline,
                    "labels": ruler.visibleLabels().map(\.number)]
        }
        func width() -> CGFloat { container.containerSize.width - container.lineFragmentPadding }

        func findRail() throws -> NSScroller {
            let children = scroll.superview.map { all($0) } ?? []
            let rail = children.compactMap { $0 as? NSScroller }
                .first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerScrollRail" }
            guard let result = rail ?? scroll.verticalScroller else { throw Failure(errorDescription: "Missing vertical rail") }
            return result
        }

        func railState() throws -> [String: Any] {
            let rail = try findRail()
            let knob = rail.rect(for: .knob)
            let slot = rail.rect(for: .knobSlot)
            let visible = !rail.isHiddenOrHasHiddenAncestor && rail.isEnabled
            let sample = NSPoint(x: knob.midX, y: knob.midY)
            var ink: [CGFloat] = []
            if visible, !knob.isEmpty, let bitmap = rail.bitmapImageRepForCachingDisplay(in: rail.bounds) {
                rail.cacheDisplay(in: rail.bounds, to: bitmap)
                let x = Int(sample.x * CGFloat(bitmap.pixelsWide) / rail.bounds.width)
                let y = Int((rail.isFlipped ? sample.y : rail.bounds.height - sample.y) * CGFloat(bitmap.pixelsHigh) / rail.bounds.height)
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    ink = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
                }
            }
            return ["visible": visible, "frame": [rail.frame.minX, rail.frame.minY, rail.frame.width, rail.frame.height],
                    "slot": [slot.minX, slot.minY, slot.width, slot.height],
                    "knob": [knob.minX, knob.minY, knob.width, knob.height],
                    "ink": ink, "part": Int(rail.testPart(rail.convert(sample, to: nil)).rawValue)]
        }

        func dragRail() throws -> [CGFloat] {
            let rail = try findRail()
            let thumb = rail.rect(for: .knob)
            let position = NSPoint(x: thumb.minX + 2, y: thumb.midY)
            let dragged = NSPoint(x: position.x, y: position.y + (rail.isFlipped ? 12 : -12))
            func mouse(_ type: NSEvent.EventType, point: NSPoint) throws -> NSEvent {
                guard let event = NSEvent.mouseEvent(with: type, location: rail.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                else { throw Failure(errorDescription: "Cannot create the rail interaction event") }
                return event
            }
            let start = scroll.contentView.documentVisibleRect.minY
            let down = try mouse(.leftMouseDown, point: position)
            NSApp.postEvent(try mouse(.leftMouseDragged, point: dragged), atStart: false)
            NSApp.postEvent(try mouse(.leftMouseUp, point: dragged), atStart: false)
            rail.mouseDown(with: down)
            arrange()
            return [start, scroll.contentView.documentVisibleRect.minY]
        }

        func holdRailTrack() throws -> CGFloat {
            let rail = try findRail()
            scrollTo(0)
            let page = rail.rect(for: .incrementPage)
            guard !page.isEmpty else { throw Failure(errorDescription: "Missing page-down target") }
            let position = rail.convert(NSPoint(x: page.minX + 2, y: page.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                guard let value = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 1)
                else { throw Failure(errorDescription: "Cannot create the track interaction event") }
                return value
            }
            let windowNumber = window.windowNumber
            let duration = max(0.1, NSEvent.keyRepeatDelay) + 2 * max(0.015, NSEvent.keyRepeatInterval) + 0.08
            let release = Timer(timeInterval: duration, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: position, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                        context: nil, eventNumber: 2, clickCount: 1, pressure: 0) {
                        NSApp.postEvent(up, atStart: false)
                    }
                }
            }
            RunLoop.main.add(release, forMode: .eventTracking)
            defer { release.invalidate() }
            rail.mouseDown(with: try event(.leftMouseDown))
            return scroll.contentView.documentVisibleRect.minY
        }

        var evidence: [String: Any] = [:]
        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            view.applyTheme(dark: dark)
            resize(to: 320)
            replace("")
            let empty = snapshot()
            let emptyRail = railCheck ? try railState() : [:]
            replace("123\n123\n123")
            let filled = snapshot()
            replace("123\n123\n")
            let threeWithTrailingNewline = width()
            replace("123\n123\n123\n")
            let fourWithTrailingNewline = width()
            replace(draft)
            let selected = NSRange(location: 4, length: 21)
            editor.setSelectedRange(selected)
            let narrow = snapshot()
            var railEvidence: [String: Any] = [:]
            if railCheck {
                try await Task.sleep(for: .milliseconds(550))
                let idle = try railState()
                scrollTo(25)
                let moving = try railState()
                try await Task.sleep(for: .milliseconds(550))
                let rested = try railState()
                railEvidence = ["empty": emptyRail, "idle": idle, "moving": moving, "rested": rested]
                let drag = try dragRail()
                railEvidence["drag"] = drag
                if !recordOnly {
                    try check(emptyRail["visible"] as? Bool == false && idle["visible"] as? Bool == true &&
                              moving["visible"] as? Bool == true && rested["visible"] as? Bool == true,
                              "A rail is visible only with content overflow and stays visible after rest")
                    let slot = (rested["slot"] as? [CGFloat]) ?? []
                    try check(slot == [0,0,14,81] && (rested["part"] as? Int) == Int(NSScroller.Part.knob.rawValue),
                              "The full 14 × 81 point rail is an actual mouse target")
                    try check(drag[0] == 25 && drag[1] > drag[0], "Grabbing the thumb at its left edge did not scroll down: \(drag)")
                    guard let restingInk = idle["ink"] as? [CGFloat], let movingInk = moving["ink"] as? [CGFloat],
                          let settledInk = rested["ink"] as? [CGFloat], restingInk.count == 4, movingInk.count == 4,
                          restingInk != movingInk && restingInk == settledInk else {
                        throw Failure(errorDescription: "The actual thumb pixels did not return to their idle theme.")
                    }
                }
            }
            scrollTo(25)
            let scrolled = scroll.contentView.documentVisibleRect.minY
            let scrollLabels = ruler.visibleLabels().map(\.number)
            if captureViewport, let area = scroll.superview { capture(area, "numeric-\(theme)-scroll25") }
            scrollTo(1000)
            let bottom = scroll.contentView.documentVisibleRect.minY
            let bottomLabels = ruler.visibleLabels().map(\.number)
            if captureViewport, let area = scroll.superview { capture(area, "numeric-\(theme)-bottom") }
            let insets = viewportInsets()
            resize(to: 650)
            let wide = snapshot()
            if captureViewport, let area = scroll.superview { capture(area, "numeric-\(theme)-wide") }
            try check(editor.string == draft && editor.selectedRange() == selected,
                      "Resizing or scrolling changed the numeric draft or its selection: \(editor.string.utf16.count) UTF-16, \(editor.selectedRange())")
            replace("")
            let cleared = snapshot()
            if railCheck {
                resize(to: 320)
                replace((1...12).map { String(format: "%02d", $0) + " Ag0 用来检查滚动" }.joined(separator: "\n"))
                scrollTo(0)
                let kumaTop = try railState()
                scrollTo(999)
                let kumaBottom = try railState()
                let kumaOffset = scroll.contentView.documentVisibleRect.minY
                railEvidence["kumaTop"] = kumaTop
                railEvidence["kumaBottom"] = kumaBottom
                railEvidence["kumaBottomOffset"] = kumaOffset
                replace("")
                if !recordOnly {
                    let topThumb = (kumaTop["knob"] as? [CGFloat]) ?? []
                    let bottomThumb = (kumaBottom["knob"] as? [CGFloat]) ?? []
                    try check(topThumb == [0,0,14,24] && bottomThumb == [0,57,14,24] && kumaOffset == 180,
                              "The 12-line KUMA reference did not have a 24-point thumb travelling 57 points: \(topThumb), \(bottomThumb), \(kumaOffset)")
                }
            }
            evidence[theme] = ["empty": empty, "filled": filled, "narrow": narrow, "wide": wide,
                               "font": editor.font?.fontName ?? "",
                               "cleared": cleared, "scroll": scrolled,
                               "bottom": bottom, "scrollLabels": scrollLabels, "bottomLabels": bottomLabels, "verticalViewport": insets,
                               "viewportWithTrailingNewline": [threeWithTrailingNewline, fourWithTrailingNewline],
                               "rail": railEvidence]
            guard !recordOnly else { continue }
            let expectedFace = dark ? "Sarasa-Mono-SC-Light" : "Sarasa-Mono-SC-Regular"
            try check(editor.font?.fontName == expectedFace && ruler.labelFont?.fontName == expectedFace,
                      "This Windows comparison requires the same Sarasa Mono SC face for the text and gutter")
            try check(empty["viewport"] as? CGFloat == 308 && filled["viewport"] as? CGFloat == 308 &&
                      threeWithTrailingNewline == 308 && fourWithTrailingNewline == 294,
                      "Overflow did not use only the rows needed, including a trailing insertion row")
            // Converting the full-height ruler back through the 12-point inset can round by one ULP.
            let body = filled["bodyBaselines"] as? [CGFloat] ?? []
            let gutter = filled["rulerBaselines"] as? [CGFloat] ?? []
            try check(filled["firstX"] as? [CGFloat] == [2, 9.5, 17] && body.count == 3 && gutter.count == 3 &&
                      zip(body, gutter).allSatisfy { abs($0 - $1) <= max($0.ulp, $1.ulp) },
                      "Numeric glyph leading or the shared text and gutter baseline changed")
            let expectedBaselines = [15.44, 35.44, 55.44]
            for measured in [empty["rulerBaselines"], filled["bodyBaselines"], cleared["rulerBaselines"]] {
                let actual = (measured as? [CGFloat]) ?? []
                try check(actual.count == 3 && zip(actual, expectedBaselines).allSatisfy { abs($0 - $1) <= 0.01 },
                          "Text or reserved line numbers do not match the native Windows baseline")
            }
            try check(narrow["viewport"] as? CGFloat == 294 && narrow["lineStarts"] as? [Int] == [0, 36, 72, 108, 144] &&
                      narrow["labels"] as? [Int] == [1] && scrolled == 25,
                      "Narrow numeric wrap, logical numbering or scrolling differs")
            try check(insets == [12, 60, 9] && bottom == 40 && scrollLabels.isEmpty && bottomLabels.isEmpty,
                      "The actual vertical viewport, scroll range or clipped line numbers differ")
            try check(wide["viewport"] as? CGFloat == 638 && wide["lineStarts"] as? [Int] == [0, 84] &&
                      wide["labels"] as? [Int] == [1, 2] &&
                      cleared["viewport"] as? CGFloat == 638 && cleared["labels"] as? [Int] == [1, 2, 3],
                      "Widening or clearing the composer left the overflow gutter active")
        }

        if captureViewport {
            let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("viewport-mention.txt")
            try Data("Composer mention fixture".utf8).write(to: file)
            replace("@viewport-mention")
            guard let picker = all(view).compactMap({ $0 as? AIMentionPicker }).first, let area = scroll.superview else {
                throw Failure(errorDescription: "Missing the composer mention picker")
            }
            try await wait { !picker.isHidden }
            arrange()
            let editorFrame = area.convert(area.bounds, to: view)
            let gap = abs(picker.frame.minY - editorFrame.maxY)
            try check(abs(gap - 3) < 0.5 && picker.frame.midY > editorFrame.maxY, "The picker shifted against the padded editor")
            guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36) else { throw Failure(errorDescription: "Missing Return event") }
            editor.keyDown(with: enter)
            try await wait { editor.string == "@viewport-mention.txt " && picker.isHidden }
            replace("")
        }

        view.applyTheme(dark: true)
        resize(to: 320)
        let longDraft = String(repeating: "同一长行 123 abc ", count: 3_200)
        let insert = try await sample(view) { replace(longDraft) }
        let edit = try await sample(view) {
            editor.insertText("超", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            arrange()
        }
        let expand = try await sample(view) { resize(to: 650) }
        let collapse = try await sample(view) { resize(to: 320) }
        try check(editor.string == longDraft + "超", "Long draft changed after wrapping in both widths")
        // Compare active scrolling and the deferred return to the idle rail
        // without charging the 500 ms idle interval as synchronous work.
        let scrollSample = try await sample(view, idle: .milliseconds(520)) {
            for offset in [0.0, 7, 24, 39, 20, 3, 0, 15, 32, 40] { scrollTo(offset) }
        }
        if railCheck {
            let distance = try holdRailTrack()
            evidence["heldTrackScroll"] = distance
            if !recordOnly { try check(distance > 60, "Holding the track did not repeat paging: \(distance)") }
        }
        let clear = try await sample(view) { replace("") }
        evidence["longDraft"] = ["characters": longDraft.utf16.count, "insert": insert, "edit": edit,
                                 "expand": expand, "collapse": collapse, "scroll": scrollSample, "clear": clear]
        let json = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
        controller.close()
        await controller.finishCleanup()
        window.close()
    }

    private struct AlignmentSample: Encodable {
        let rulerFont: String
        let typingFont: String
        let storageFont: String
        let labelNumbers: [Int]
        let labelMidY: [CGFloat]
        let textBaselines: [CGFloat]
        let gutterInk: [[CGFloat]]
        let textInk: [[CGFloat]]
    }

    private static func alignment() async throws {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 90, width: 600, height: 510),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFrontRegardless()
        guard let composer = all(view).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "AI 对话输入" }),
              let ruler = all(view).compactMap({ $0 as? AIComposerLineNumbers }).first, let scroll = composer.enclosingScrollView,
              let manager = composer.layoutManager, let container = composer.textContainer else {
            throw Failure(errorDescription: "Missing native input, layout or ruler")
        }
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: CommandLine.arguments[1])
        try await wait { composer.isEditable }
        view.focusComposer()

        func replace(_ text: String) {
            view.focusComposer()
            composer.insertText(text, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            view.layoutSubtreeIfNeeded()
            manager.ensureLayout(for: container)
        }

        func sample(_ name: String) throws -> AlignmentSample {
            window.makeFirstResponder(nil)
            let bounds = scroll.bounds
            guard let image = scroll.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw Failure(errorDescription: "Could not read native editor pixels")
            }
            scroll.cacheDisplay(in: bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / bounds.width
            let rulerRight = scroll.convert(ruler.bounds, from: ruler).maxX
            let textLeft = scroll.convert(composer.textContainerOrigin, from: composer).x
            if let folder = CommandLine.arguments.dropFirst(2).first {
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            }
            let labels = ruler.visibleLabels()
            let count = composer.textStorage?.length ?? 0
            let offsets = EditorLineIndex.starts(in: composer.string as NSString)
            let baselines = offsets.filter { $0 < count }.map { offset -> CGFloat in
                let glyph = manager.glyphIndexForCharacter(at: offset)
                let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return fragment.minY + manager.location(forGlyphAt: glyph).y
            }
            let font = composer.font?.fontName ?? "nil"
            let typing = (composer.typingAttributes[.font] as? NSFont)?.fontName ?? "nil"
            let storage = count > 0 ? (composer.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName : nil
            return AlignmentSample(rulerFont: font, typingFont: typing, storageFont: storage ?? "",
                                   labelNumbers: labels.map(\.number), labelMidY: labels.map { $0.frame.midY }, textBaselines: baselines,
                                   gutterInk: inkRanges(image, scale: scale, x: (rulerRight - 19)...(rulerRight - 5)),
                                   textInk: inkRanges(image, scale: scale, x: (textLeft + 0.5)...(textLeft + 8)))
        }

        var results: [String: AlignmentSample] = [:]
        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            view.applyTheme(dark: dark)
            view.layoutSubtreeIfNeeded()
            let empty = try sample("\(theme)-empty")
            results["\(theme)-empty"] = empty
            try check(composer.string.isEmpty, "Reserved labels added content to the editor")
            for (name, draft, filled) in [("one", "1", 1), ("three", "1\n2\n3", 3),
                                          ("trailing", "1\n2\n", 2), ("cleared", "", 0)] {
                replace(draft)
                let rendered = try sample("\(theme)-\(name)")
                results["\(theme)-\(name)"] = rendered
                guard !CommandLine.arguments.contains("--record-alignment") else { continue }
                try check(rendered.labelNumbers == [1, 2, 3] && rendered.gutterInk.count == 3,
                          "The \(theme) gutter did not paint three logical numbers after \(name)")
                try check(rendered.gutterInk == empty.gutterInk && rendered.typingFont == rendered.rulerFont,
                          "The \(theme) gutter changed its painted position or face after \(name)")
                try check(rendered.textInk.count == filled, "The \(theme) composer painted an unexpected number of digits after \(name)")
                if filled > 0 {
                    try check(rendered.storageFont == rendered.rulerFont, "The source and gutter fonts differ")
                }
                for (gutter, text) in zip(rendered.gutterInk, rendered.textInk) {
                    try check(zip(gutter, text).allSatisfy { abs($0.0 - $0.1) <= 0.5 },
                              "Painted \(theme) line number differs from text after \(name): \(gutter) vs \(text)")
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(results)
        FileHandle.standardOutput.write(data + Data([10]))
        controller.close()
        await controller.finishCleanup()
    }

    private static func inkRanges(_ image: NSBitmapImageRep, scale: CGFloat, x: ClosedRange<CGFloat>) -> [[CGFloat]] {
        let first = max(0, Int(ceil(x.lowerBound * scale)))
        let last = min(image.pixelsWide - 1, Int(floor(x.upperBound * scale)))
        guard first <= last else { return [] }
        let background = image.colorAt(x: first, y: min(5, image.pixelsHigh - 1))?.usingColorSpace(.sRGB)?.redComponent ?? 0
        var runs: [[CGFloat]] = []
        var start: Int?
        for y in 0...image.pixelsHigh {
            let painted = y < image.pixelsHigh && (first...last).contains { x in
                guard let ink = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(ink.redComponent - background) > 0.10
            }
            if painted { if start == nil { start = y } }
            else if let begin = start {
                if y - begin >= 2 { runs.append([CGFloat(begin) / scale, CGFloat(y) / scale]) }
                start = nil
            }
        }
        return runs
    }
    #else
    private static func numericWrap() async throws {
        throw Failure(errorDescription: "The legacy composer fixture has no native ruler")
    }

    private static func alignment() async throws {
        throw Failure(errorDescription: "The legacy composer fixture has no native ruler")
    }
    #endif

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
        try check(abs(scroll.contentView.bounds.height - 60) < 0.5 && abs(scroll.bounds.height - 81) < 0.5 &&
                  abs(ruler.bounds.height - 81) < 0.5 &&
                  abs(ruler.ruleThickness - 33) < 0.5, "Input or gutter dimensions differ from Windows")
        guard let intro = all(view).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.EmptyConversation" }) else {
            throw Failure(errorDescription: "Empty conversation help is missing")
        }
        try check(!intro.isHiddenOrHasHiddenAncestor, "Empty conversation help was hidden before the first send")
        capture(view, "empty")
        view.setActivity("", sending: true, pending: "首次发送")
        try check(intro.isHiddenOrHasHiddenAncestor, "Empty conversation help covered the first sent question")
        view.setActivity("", sending: false)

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
        guard let handle = all(view).compactMap({ $0 as? AIComposerResizeHandle }).first else {
            throw Failure(errorDescription: "Missing native input height handle")
        }
        try drag(handle, by: 80, in: window)
        view.layoutSubtreeIfNeeded()
        try check(abs(scroll.contentView.bounds.height - 140) < 0.5, "Dragging 80 points did not grow the editor and ruler")
        try drag(handle, by: 1000, in: window)
        view.layoutSubtreeIfNeeded()
        try check(abs(scroll.bounds.height - view.bounds.height * 0.65) < 0.5, "The native input could grow beyond 65% of the pane")
        try drag(handle, by: -1000, in: window)
        view.layoutSubtreeIfNeeded()
        try check(abs(scroll.contentView.bounds.height - 20) < 0.5, "The native input could shrink below one row")
        try check(composer.string == wrapped + "\n" + remainder + "\n", "Resizing altered the draft")
        controller.close()
        await controller.finishCleanup()
        let reopened = AIWorkspaceView(frame: view.bounds)
        window.contentView = reopened
        let reloaded = AIWorkspaceController(view: reopened, window: window)
        reloaded.show(root: CommandLine.arguments[1])
        guard let restoredComposer = all(reopened).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "AI 对话输入" }) else {
            throw Failure(errorDescription: "Reopened conversation had no editor")
        }
        try await wait { restoredComposer.isEditable }
        reopened.layoutSubtreeIfNeeded()
        try check(restoredComposer.string == wrapped + "\n" + remainder + "\n", "Reopening lost the long draft or trailing newline")
        try check(abs((restoredComposer.enclosingScrollView?.contentView.bounds.height ?? 0) - 60) < 0.5, "Reopening did not reset the editor height")
        reloaded.close()
        await reloaded.finishCleanup()
        print("PASS native empty conversation, three-row editor, aligned wrap and scroll, resize limits and retained draft after reopen")
    }

    #endif

    private static func drag(_ handle: NSView, by delta: CGFloat, in window: NSWindow) throws {
        let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            guard let value = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                  clickCount: 1, pressure: 1) else {
                throw Failure(errorDescription: "Could not produce native drag event")
            }
            return value
        }
        let end = NSPoint(x: start.x, y: start.y + delta)
        handle.mouseDown(with: try event(.leftMouseDown, at: start))
        handle.mouseDragged(with: try event(.leftMouseDragged, at: end))
        handle.mouseUp(with: try event(.leftMouseUp, at: end))
    }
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
        var results: [String: Any] = ["empty": before, "edit": edit, "scroll": scroll, "resize": NSNull()]
        if let handle = all(view).first(where: { $0.accessibilityIdentifier() == "TeXeed.AIComposerResizeHandle" }) {
            results["resize"] = try await sample(view) { try drag(handle, by: 80, in: window) }
        }
        try check(composer.string == wrapped + "\n" + remainder + "\n", "Measurement lost the input")
        let data = try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
        controller.close()
        await controller.finishCleanup()
    }

    private static func sample(_ view: NSView, idle: Duration? = nil, action: () throws -> Void) async throws -> [String: Any] {
        let initial = heap()
        let start = ContinuousClock.now
        try action()
        view.layoutSubtreeIfNeeded()
        let synchronous = elapsed(start)
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            view.layoutSubtreeIfNeeded()
        }
        if let idle {
            try await Task.sleep(for: idle)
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
