import AppKit
import Darwin

@MainActor private final class PracticeTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

#if PRACTICE_AXIS_WORKSPACE
@MainActor private final class PracticeWorkspaceWindow: TeXeedWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

#endif

@main @MainActor private enum PracticeProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let capture = CommandLine.arguments.contains("--capture")
        let window = PracticeTestWindow(contentRect: NSRect(x: -2600, y: 90, width: 741, height: 460),
                                        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sampleField = try JSONDecoder().decode(AIPracticeField.self, from: Data("""
            {"type":"textarea","id":"field","token":"{{textarea:field}}","value":"","locked":false,"attachments":[]}
            """.utf8))
        let surface = NSView(frame: window.contentView!.bounds)
        let control = AIPracticeControl(field: sampleField)
        control.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            control.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            control.topAnchor.constraint(equalTo: surface.topAnchor)
        ])
        window.contentView?.addSubview(surface)
        window.orderBack(nil)
        surface.layoutSubtreeIfNeeded()

        guard let scroll = descendants(control).compactMap({ $0 as? NSScrollView }).first,
              let text = scroll.documentView as? NSTextView,
              let layout = text.layoutManager, let container = text.textContainer else {
            throw Failure(errorDescription: "Missing native multiline field")
        }
        var callbackValue: String?
        control.onChange = { callbackValue = $0 }
        var resizeCount = 0
        control.onResize = { resizeCount += 1 }
        let stages = [("0", ""), ("1", "123")] + [3, 4, 5, 6, 7, 8, 10].map { count in
            ("\(count)", Array(repeating: "123", count: count).joined(separator: "\r\n"))
        } + [("soft", String(repeating: "123 ", count: 95)), ("mixed", String(repeating: "123 ", count: 30) + "\r\n456")]
        #if PRACTICE_AXIS_KUMA
        let widths: [CGFloat] = [650, 320, 741]
        let kumaStages = [("0", "")] + zip([3, 5, 8, 11], [195, 351, 585, 819]).map {
            ("wrap-\($0.0)", String(repeating: "m", count: $0.1))
        } + [("4", "硬换行核对一\n硬换行核对2\n硬换行核对3\n硬换行核对4"), ("1", "已确认的合成多行答案")]
        #else
        let widths: [CGFloat] = [650, 320]
        let kumaStages: [(String, String)] = []
        #endif
        var samples: [[String: Any]] = []
        for dark in [true, false] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            #if PRACTICE_AXIS_CANDIDATE || PRACTICE_AXIS_MODERN_BASELINE
            control.applyTheme(Palette(dark: dark))
            #endif
            for width in widths {
                surface.setFrameSize(NSSize(width: width, height: 460))
                surface.layoutSubtreeIfNeeded()
                guard window.makeFirstResponder(text) else { throw Failure(errorDescription: "Cannot focus the field") }
                for (stage, value) in width == 741 ? kumaStages : stages {
                    let before = heap()
                    let start = ProcessInfo.processInfo.systemUptime
                    if text.string != value {
                        text.insertText(value, replacementRange: NSRange(location: 0, length: (text.string as NSString).length))
                        guard callbackValue == text.string else { throw Failure(errorDescription: "Edit callbacks lost the field draft") }
                    }
                    surface.layoutSubtreeIfNeeded()
                    let milliseconds = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    try await Task.sleep(for: .milliseconds(32))
                    surface.layoutSubtreeIfNeeded()
                    let settled = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    let bytes = heap() - before
                    var rows: [[Double]] = []
                    layout.ensureLayout(for: container)
                    layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { fragment, _, _, glyphs, _ in
                        let from = layout.characterIndexForGlyph(at: glyphs.location)
                        let baseline = fragment.minY + layout.location(forGlyphAt: glyphs.location).y + text.textContainerOrigin.y
                        rows.append([Double(from), baseline, fragment.height])
                    }
                    let viewport = scroll.contentView
                    let paintedArea = scroll.superview?.accessibilityIdentifier() == "TeXeed.AIPracticeMultiline" ? scroll.superview! : scroll
                    let gutter = paintedArea.subviews.first { $0.accessibilityIdentifier() == "TeXeed.AIPracticeMultilineRuler" }
                    let caretColor = text.insertionPointColor
                    if capture { text.insertionPointColor = .clear }
                    viewport.scroll(to: .zero)
                    scroll.reflectScrolledClipView(viewport)
                    if capture {
                        let phase = "\(dark ? "dark" : "light")-\(Int(width))-\(stage)"
                        let bitmap = try snapshot(paintedArea, to: output.appendingPathComponent(phase + ".png"))
                        #if PRACTICE_AXIS_CANDIDATE
                        if let gutter, width != 741 { try verifyRaster(bitmap, stage: stage, width: width, gutter: gutter.bounds.width, bottom: false) }
                        #endif
                    }
                    viewport.scroll(to: viewport.constrainBoundsRect(NSRect(x: 0, y: 20000,
                                                                          width: viewport.bounds.width, height: viewport.bounds.height)).origin)
                    scroll.reflectScrolledClipView(viewport)
                    let maxScroll = viewport.bounds.origin.y
                    if capture && maxScroll > 0 {
                        let phase = "\(dark ? "dark" : "light")-\(Int(width))-\(stage)-bottom"
                        let bitmap = try snapshot(paintedArea, to: output.appendingPathComponent(phase + ".png"))
                        #if PRACTICE_AXIS_CANDIDATE
                        if let gutter, width != 741 { try verifyRaster(bitmap, stage: stage, width: width, gutter: gutter.bounds.width, bottom: true) }
                        #endif
                    }
                    if capture { text.insertionPointColor = caretColor }
                    #if PRACTICE_AXIS_CANDIDATE
                    let visualCount = Int(stage) ?? Int(stage.split(separator: "-").last ?? "")
                        ?? (stage == "soft" ? (width == 650 ? 6 : 14) : (width == 650 ? 3 : 5))
                    let expectedHeight = max(83, Double(min(8, visualCount) * 25 + 4))
                    let expectedScroll = Double(max(0, visualCount - 8) * 25)
                    let gutterWidth: CGFloat = stage == "10" ? 26 : 17
                    let expectedWidth = width - 2 - gutterWidth - 8 - (expectedScroll > 0 ? 14 : 0)
                    try check(abs(paintedArea.bounds.height - expectedHeight) < 0.25 &&
                              abs(viewport.bounds.height - expectedHeight + 4) < 0.25 &&
                              abs(maxScroll - expectedScroll) < 0.25 &&
                              viewport.bounds.width == expectedWidth && gutter?.bounds.width == gutterWidth,
                              "Practice aperture or overflow differs at \(stage), \(width): \(paintedArea.bounds), \(viewport.bounds), max \(maxScroll)")
                    try check(rows.count == visualCount && rows.enumerated().allSatisfy {
                        abs($0.element[1] - (19.3 + Double($0.offset) * 25)) < 0.01 && $0.element[2] == 25
                    }, "Visual row baseline or line pitch differs at \(stage): \(rows)")
                    if stage == "mixed" {
                        let expected = width == 650 ? [0, 68, 122] : [0, 32, 64, 96, 122]
                        try check(rows.map { Int($0[0]) } == expected, "The next logical row moved within the wrapped line")
                    } else if stage == "soft" {
                        let advance = width == 650 ? 68 : 28
                        try check(rows.map { Int($0[0]) } == (0..<visualCount).map { $0 * advance }, "The pure soft line wraps differently")
                    }
                    #endif
                    #if PRACTICE_AXIS_VECTOR
                    if maxScroll > 0 {
                        guard let rail = scroll.verticalScroller as? AIReadingScrollbar else {
                            throw Failure(errorDescription: "An overflowing exercise must use the vector rail.")
                        }
                        try check(rail.frame.width == 14 && rail.frame.minX == viewport.frame.maxX + 4 &&
                                  rail.frame.minY == 0 && rail.frame.height == viewport.frame.height + 2 && rail.hasScrollHighlight &&
                                  !rail.rect(for: .knob).isEmpty,
                                  "Vector rail geometry or moving state differs: \(rail.frame), \(viewport.frame)")
                    } else {
                        try check(!scroll.hasVerticalScroller, "An exercise without overflow kept the rail")
                    }
                    #endif
                    samples.append(["theme": dark ? "dark" : "light", "width": width, "stage": stage,
                                    "font": text.font?.fontName ?? "", "fontSize": text.font?.pointSize ?? 0,
                                    "ruler": gutter?.bounds.width ?? scroll.verticalRulerView?.ruleThickness ?? 0,
                                    "height": paintedArea.bounds.height, "fieldWidth": paintedArea.bounds.width,
                                    "clip": [viewport.frame.minX, viewport.frame.minY, viewport.frame.width, viewport.frame.height],
                                    "scroller": scroll.verticalScroller.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] } ?? [],
                                    "textWidth": text.bounds.width, "viewport": [viewport.bounds.width, viewport.bounds.height],
                                    "inset": [text.textContainerOrigin.x, text.textContainerOrigin.y],
                                    "horizontalPadding": container.lineFragmentPadding, "rows": rows,
                                    "maxScroll": maxScroll, "layoutMs": milliseconds, "settledMs": settled, "liveHeap": bytes,
                                    "rail": scroll.hasVerticalScroller ? (scroll.verticalScroller?.accessibilityIdentifier() == "TeXeed.AI.Scrollbar.Vertical" ? "vector" : "native") : "none",
                                    "controls": descendants(control).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                                    "resizeCalls": resizeCount])
                }
            }
        }
        let payload = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
        FileHandle.standardOutput.write(payload + Data([10]))
        window.close()
        #if PRACTICE_AXIS_WORKSPACE
        if CommandLine.arguments.contains("--workspace") { try await verifyWorkspace() }
        #endif
    }

    #if PRACTICE_AXIS_WORKSPACE
    private static func verifyWorkspace() async throws {
        let window = PracticeWorkspaceWindow(contentRect: NSRect(x: -2600, y: 90, width: 690, height: 575),
                                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let workspace = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(workspace)
        window.orderBack(nil)
        let left = (1...18).map { String(format: "定位前 %02d", $0) }
        let right = (1...18).map { String(format: "定位后 %02d", $0) }
        let answer = (left + ["练习前文", "{{textarea:field}}", "练习后文"] + right).joined(separator: "\n\n")
        let anchor = (answer as NSString).range(of: "{{textarea:field}}").location
        func notebook(value: String, locked: Bool) throws -> AINotebook {
            let field: [String: Any] = ["type": "textarea", "id": "field", "token": "{{textarea:field}}",
                                        "start": anchor, "value": value, "locked": locked, "attachments": []]
            let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": locked, "canSubmit": !locked,
                                       "blocks": [["segmentId": "paragraph", "fields": [field]]]]
            let text: [String: Any] = ["id": "paragraph", "text": answer, "revision": "original"]
            let turn: [String: Any] = ["id": "turn", "question": "独占多行练习", "answer": answer,
                                       "sentTime": "", "answerTime": "", "incomplete": false, "segments": [text],
                                       "form": form, "attachmentNames": [], "references": [], "hasRevisions": false,
                                       "hasRevisionDraft": false]
            let conversation: [String: Any] = ["id": "session", "title": "行号", "draft": "保留主编辑草稿", "turns": [turn],
                                               "permission": "askBeforeShell", "attachments": [], "references": [], "children": []]
            let data = try JSONSerialization.data(withJSONObject: ["activeConversationId": "session", "conversations": [conversation]])
            return try JSONDecoder().decode(AINotebook.self, from: data)
        }
        workspace.show(try notebook(value: "", locked: false))
        workspace.layoutSubtreeIfNeeded()
        guard let reader = descendants(workspace).compactMap({ $0 as? AIReadingTextView }).first,
              let outer = reader.enclosingScrollView,
              let layout = reader.layoutManager, let container = reader.textContainer else {
            throw Failure(errorDescription: "Missing the normal answer reader")
        }
        func line(_ string: String) -> CGFloat {
            let range = (reader.string as NSString).range(of: string)
            return layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                       in: container).minY + reader.textContainerOrigin.y
        }
        func scrollAnswer(to offset: CGFloat) {
            let clip = outer.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(x: 0, y: offset,
                                                          width: clip.bounds.width, height: clip.bounds.height)).origin)
            outer.reflectScrolledClipView(clip)
        }
        func settle() async throws {
            workspace.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(75))
            workspace.layoutSubtreeIfNeeded()
        }
        scrollAnswer(to: line("练习前文") - 92)
        try await settle()
        guard let field = descendants(workspace).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "field" }),
              let inner = field.enclosingScrollView else { throw Failure(errorDescription: "Missing mounted practice field") }
        let surface = try unwrap(inner.superview, "Missing practice surface")
        func width(_ target: CGFloat) async throws {
            workspace.setFrameSize(NSSize(width: workspace.bounds.width + target - surface.bounds.width, height: 575))
            try await settle()
            try check(abs(surface.bounds.width - target) < 0.25, "Mounted practice width did not update: \(surface.bounds)")
        }
        let initialWidth = surface.bounds.width
        if initialWidth != 650 { try await width(650) }
        scrollAnswer(to: line("练习前文") - 92)
        try await settle()
        let screenMarkY = line("练习前文") - outer.documentVisibleRect.minY
        let originalOuterY = outer.documentVisibleRect.minY
        let initialBottomY = line("练习后文") - outer.documentVisibleRect.minY
        try check(window.makeFirstResponder(field), "Normal form field cannot take focus")
        var payload: (String, AIPracticeEdit)?
        workspace.onPracticeEdit = { payload = ($0, $1) }
        let ten = Array(repeating: "123", count: 10).joined(separator: "\r\n")
        func insert(_ value: String) {
            field.insertText(value, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
        }
        func checkAnchor(_ stage: String) throws {
            let shift = line("练习前文") - outer.documentVisibleRect.minY - screenMarkY
            let offset = outer.documentVisibleRect.minY - originalOuterY
            let focused = window.firstResponder === field
            try check(abs(shift) <= 0.5 && abs(offset) <= 0.5 && focused,
                      "\(stage) moved the practice answer or dropped focus: shift=\(shift), offset=\(offset), focused=\(focused)")
        }
        insert(ten)
        try await settle()
        try checkAnchor("Growing explicit lines")
        try check(payload?.0 == "turn" && payload?.1.id == "field" && payload?.1.type == "textarea" && payload?.1.value == ten,
                  "The real workspace did not dispatch the continued field value")
        let bottomGrowth = line("练习后文") - outer.documentVisibleRect.minY - initialBottomY
        try check(abs(bottomGrowth - 121) <= 0.25, "Text under the practice did not move with its 121 points of growth: \(bottomGrowth)")
        let clip = inner.contentView
        clip.scroll(to: .zero)
        inner.reflectScrolledClipView(clip)
        func wheel(_ delta: Int32) async throws {
            let native = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
            let event = try unwrap(native.flatMap { NSEvent(cgEvent: $0) }, "Cannot create native scroll event")
            inner.scrollWheel(with: event)
            try await settle()
        }
        try await wheel(-48)
        try checkAnchor("Wheel down inside")
        try check(abs(clip.bounds.minY - 48) <= 0.25, "Overflow wheel did not stay in the field: \(clip.bounds.minY)")
        try await wheel(48)
        try checkAnchor("Wheel back to the top")
        try check(clip.bounds.minY == 0, "Field did not return to its first row")
        try await wheel(48)
        try check(abs(clip.bounds.minY) <= 0.5 && abs(outer.documentVisibleRect.minY - originalOuterY + 48) <= 0.25,
                  "Wheel at the field boundary did not pass to the answer: field=\(clip.bounds.minY), reader=\(outer.documentVisibleRect.minY), expected=\(originalOuterY - 48)")
        scrollAnswer(to: originalOuterY)
        let mixed = String(repeating: "123 ", count: 30) + "\r\n456"
        insert(mixed)
        try await settle()
        let caret = field.selectedRange()
        try checkAnchor("Shrinking to the mixed draft")
        try await width(320)
        try checkAnchor("Narrowing the mixed draft")
        try check(field.string == mixed && caret == field.selectedRange() && surface.bounds.height == 129,
                  "Narrowing lost the mixed-wrap draft, caret or five-row growth")
        try await width(650)
        try checkAnchor("Widening the mixed draft")
        try check(field.string == mixed && caret == field.selectedRange() && surface.bounds.height == 83,
                  "Widening did not restore the mixed-wrap geometry")
        try verifyEditingMenu(for: field)
        workspace.show(try notebook(value: mixed, locked: true), replaceDraft: false)
        try await settle()
        let composer = descendants(workspace).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }
        try check(!field.isEditable && field.string == mixed && composer?.string == "保留主编辑草稿",
                  "Applying a submitted answer did not retain the locked value and independent draft")
        window.close()
        fputs("PASS mounted practice focus, anchor, growth, nested wheel, mixed resize, edit commands, draft and lock\n", stderr)
    }

    private static func verifyEditingMenu(for field: NSTextView) throws {
        let selection = NSRange(location: 0, length: 2)
        field.scrollRangeToVisible(selection)
        field.setSelectedRange(selection)
        // Offscreen windows do not reliably enter native menu tracking. Validate
        // the actual field's edit commands without bringing a menu onto the user's desktop.
        let commands = TeXeedTextContextMenu.editing(field).items
        try check(commands.map(\.title) == ["剪切", "复制", "粘贴"] && commands.allSatisfy { $0.target === field } &&
                  commands[0].isEnabled && commands[1].isEnabled && field.selectedRange() == selection,
                  "The mounted practice field did not preserve its edit commands or selection")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    #endif

    private static func snapshot(_ view: NSView, to file: URL) throws -> NSBitmapImageRep {
        let scale = 4
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
                                            pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw Failure(errorDescription: "Could not render the AppKit field")
        }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: file)
        return bitmap
    }

    #if PRACTICE_AXIS_CANDIDATE
    private static func verifyRaster(_ image: NSBitmapImageRep, stage: String, width: CGFloat, gutter: CGFloat, bottom: Bool) throws {
        let bands = stage == "mixed" ? (width == 650 ? [0, 2] : [0, 4]) :
            stage == "soft" ? bottom ? [] : [0] : Array(0..<min(8, max(3, Int(stage) ?? 0)))
        let expectedBands = Set(bands)
        for slot in 0..<8 where Double(slot * 25 + 13) < image.size.height {
            let top = CGFloat(slot * 25 + 4)
            let gutterInk = inkBand(image, in: CGRect(x: 3, y: top, width: gutter - 5, height: 20))
            try check((gutterInk != nil) == expectedBands.contains(slot),
                      "Rendered gutter has the wrong labels at \(stage), width \(width), row \(slot + 1), bottom \(bottom)")
            // Compare the same printed digit to exclude shape differences between numerals.
            if stage == "3", let gutterInk {
                let bodyInk = inkBand(image, in: CGRect(x: 1 + gutter + 6 + CGFloat(slot * 9), y: top, width: 9, height: 20))
                try check(bodyInk == gutterInk, "AppKit digit ink differs between body and gutter: \(String(describing: bodyInk)) versus \(gutterInk)")
            }
            if stage == "0" {
                let bodyInk = inkBand(image, in: CGRect(x: 1 + gutter + 7, y: top, width: 35, height: 20))
                try check(bodyInk == nil, "Reserved numbers must not write text to the field")
            }
        }
    }

    private static func inkBand(_ image: NSBitmapImageRep, in rect: CGRect) -> ClosedRange<Int>? {
        let background = image.colorAt(x: image.pixelsWide - 16, y: 8)?.usingColorSpace(.deviceRGB)
        guard let background else { return nil }
        var first = image.pixelsHigh
        var last = -1
        for y in Int(rect.minY * 4)..<min(Int(rect.maxY * 4), image.pixelsHigh - 4) {
            for x in Int(rect.minX * 4)..<Int(rect.maxX * 4) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let delta = max(abs(color.redComponent - background.redComponent), abs(color.greenComponent - background.greenComponent),
                                abs(color.blueComponent - background.blueComponent))
                if delta > 0.13 {
                    first = min(first, y)
                    last = max(last, y)
                }
            }
        }
        return first <= last ? first...last : nil
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }
    #endif

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
