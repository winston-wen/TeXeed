import AppKit
import CoreText

@main @MainActor
private struct ProcessProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        if CommandLine.arguments.contains("--activity-layout"), let scenario = CommandLine.arguments.last {
            try await activityLayout(project: project, scenario: scenario)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1000, width: 840, height: 740),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.alphaValue = 0
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "native transcript")
        let scroll = try require(reader.enclosingScrollView, "outer scroll view")
        let manager = try require(reader.layoutManager, "TextKit layout")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "native composer")
        controller.show(root: project, selecting: "root")
        try await until("saved transcript") { reader.string.contains("过程记录之后的原文 29。") }
        let original = reader.string as NSString
        let previousTypography = ProcessInfo.processInfo.environment["TEXEED_PROCESS_PREVIOUS_TYPOGRAPHY"] == "1"
        let question = "检查公式排版"
        let sent = "2026-12-05 (+8) 23:59:55 发送"
        let read = "已读取源码 · main.tex"
        let compile = "编译成功，PDF 预览已更新。"
        let same = "保存成功"
        let notes = "正文之前的处理说明。"
        let long = "已读取完整诊断"
        let answer = "第一行正文。"
        let bodyEnd = "正文末行：系数直接相乘。"
        let math = "公式排版检查通过 · 2 个不同公式"
        let reply = "2026-12-06 (+8) 00:00:18 答复"
        let steps = [question, read, compile, same, notes, long, answer, bodyEnd, math, "不同区时记录", reply]
        var previous = -1
        for item in steps {
            let from = previous + 1
            let position = original.range(of: item, options: [], range: NSRange(location: from, length: original.length - from)).location
            try check(position != NSNotFound && position > previous, "wrong persisted order at " + item)
            previous = position
        }
        let questionRange = original.range(of: question)
        let sentRange = original.range(of: sent, options: [], range: NSRange(location: NSMaxRange(questionRange),
                                                                             length: original.length - NSMaxRange(questionRange)))
        try check(sentRange.location < original.range(of: read).location, "send time must precede process records")
        try check(!reader.string.contains("过程里不应出现的连接记录") && !reader.string.contains("documentclass"),
                  "transient status or archived detail leaked into collapsed reading")
        try check(views(reader).compactMap { $0 as? AIActivityDetailView }.isEmpty,
                  "collapsed activity eagerly allocated an editor")

        func position(_ text: String) throws -> NSRange {
            let content = reader.string as NSString
            let from = text == sent ? NSMaxRange(content.range(of: question)) : 0
            let current = content.range(of: text, options: [], range: NSRange(location: from, length: content.length - from))
            guard current.location != NSNotFound else { throw Failure("native reader does not contain " + text) }
            return current
        }
        func line(_ text: String) throws -> NSRect {
            let range = try position(text)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            manager.ensureLayout(forGlyphRange: glyphs)
            return manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func baseline(_ text: String) throws -> CGFloat {
            let range = try position(text)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            manager.ensureLayout(forCharacterRange: range)
            return manager.location(forGlyphAt: glyph).y + (try line(text)).minY
        }
        func center(_ text: String) async throws { try await center(rect: line(text)) }
        func center(rect beginning: NSRect) async throws {
            let clip = scroll.contentView
            var bounds = clip.bounds
            bounds.origin.y = beginning.midY - bounds.height / 2
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(140))
        }
        func y(_ text: String) throws -> CGFloat { try line(text).minY - scroll.documentVisibleRect.minY }
        func toggle(_ text: String) throws {
            let offset = try position(text).location
            let target = try require(reader.textStorage?.attribute(.link, at: offset, effectiveRange: nil), "selectable process caption")
            try check(pane.textView(reader, clickedOnLink: target, at: offset), "the caption did not handle activation")
        }
        func panels() -> [AIActivityDetailView] { views(reader).compactMap { $0 as? AIActivityDetailView } }
        func stamp(_ value: String) -> Bool {
            panels().flatMap(views).contains {
                $0.accessibilityLabel() == "过程记录时间" && $0.accessibilityValue() as? String == value
            }
        }
        func codeEditor(_ matcher: (String) -> Bool) -> NSTextView? {
            panels().flatMap(views).compactMap { $0 as? NSTextView }.first { matcher($0.string) }
        }


        var proof: [String: Any] = [:]
        let storage = try require(reader.textStorage, "native text storage")
        func anchor(_ range: NSRange) -> NSRect {
            manager.ensureLayout(forCharacterRange: range)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func inkLeft(_ phrase: String) throws -> CGFloat {
            let range = try position(phrase)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let row = anchor(range)
            let actual = (reader.string as NSString).rangeOfComposedCharacterSequence(at: range.location)
            let text = storage.attributedSubstring(from: actual)
            let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(text), .useGlyphPathBounds)
            try check(!ink.isEmpty && ink.width.isFinite, "missing actual glyph outline " + phrase)
            return row.minX + manager.location(forGlyphAt: glyph).x + ink.minX
        }
        func drawingAttributes(_ caption: String) throws -> [NSAttributedString.Key: Any] {
            let index = try position(caption).location
            var range = NSRange(location: index, length: 1)
            let typography = storage.attributes(at: index, effectiveRange: nil)
            let temporary = (reader.linkTextAttributes ?? [:]).merging(manager.temporaryAttributes(atCharacterIndex: index,
                                                 effectiveRange: nil)) { _, supplied in supplied }
            let onScreen = manager.delegate?.layoutManager?(manager, shouldUseTemporaryAttributes: temporary, forDrawingToScreen: true,
                                                             atCharacterIndex: index, effectiveRange: &range) ?? temporary
            return typography.merging(onScreen) { _, supplied in supplied }
        }
        func font(_ attrs: [NSAttributedString.Key: Any], caption: String) throws -> NSFont {
            try require(attrs[.font] as? NSFont, "font for " + caption)
        }
        func rgb(_ color: Any?) -> [CGFloat] {
            guard let converted = (color as? NSColor)?.usingColorSpace(.sRGB) else { return [] }
            return [converted.redComponent, converted.greenComponent, converted.blueComponent]
        }
        func sameColor(_ lhs: Any?, _ rhs: Any?) -> Bool {
            let a = rgb(lhs), b = rgb(rhs)
            return a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { abs($0.0 - $0.1) <= 0.013 }
        }
        let compileAttributes = try drawingAttributes(compile)
        let compileColor = compileAttributes[.foregroundColor]
        let ruleMarkerKey = NSAttributedString.Key("TeXeed.AIBranchMarker")
        func ruleRange(between from: String, and to: String) throws -> NSRange {
            let first = NSMaxRange(try position(from))
            let last = try position(to).location
            var match: NSRange?
            if last > first {
                storage.enumerateAttribute(.attachment, in: NSRange(location: first, length: last - first)) { candidate, range, stop in
                    guard let attachment = candidate as? NSTextAttachment, [17.0, 19.0].contains(attachment.bounds.height),
                          storage.attribute(ruleMarkerKey, at: range.location, effectiveRange: nil) != nil else { return }
                    match = range
                    stop.pointee = true
                }
            }
            return try require(match, "rendered upper answer rule anchor")
        }
        let overlay = try require(views(pane).compactMap { $0 as? AITurnFoldOverlay }.first, "native divider drawing overlay")
        let rasterScale = 2
        func raster(_ rect: CGRect, paint: () -> Void) throws -> NSBitmapImageRep {
            let width = Int(ceil(rect.width)) * rasterScale
            let height = Int(ceil(rect.height)) * rasterScale
            let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
                                      "transparent native raster")
            let context = try require(NSGraphicsContext(bitmapImageRep: bitmap), "native graphics context")
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            context.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.cgContext.translateBy(x: -rect.minX * CGFloat(rasterScale),
                                          y: CGFloat(height) + rect.minY * CGFloat(rasterScale))
            context.cgContext.scaleBy(x: CGFloat(rasterScale), y: -CGFloat(rasterScale))
            paint()
            return bitmap
        }
        func visibleRule(_ range: NSRange, footer: Bool) async throws -> CGFloat {
            for _ in 0..<3 {
                pane.layoutSubtreeIfNeeded()
                try await center(rect: anchor(range))
                if scroll.documentVisibleRect.contains(anchor(range).origin) { break }
            }
            let row = anchor(range)
            let bitmap = try raster(overlay.bounds) { overlay.draw(overlay.bounds) }
            let width = bitmap.pixelsWide, height = bitmap.pixelsHigh, scale = rasterScale
            let bytes = try require(bitmap.bitmapData, "divider pixels")
            let expected = Int(((footer ? row.maxY - 1 : row.minY + 8) - scroll.documentVisibleRect.minY) * CGFloat(scale))
            for y in [expected, height - expected - 1].flatMap({ middle in (-2...2).map { middle + $0 } }) where y >= 0 && y < height {
                var start: Int?
                for x in 0..<width {
                    let covered = bytes[y * bitmap.bytesPerRow + x * 4 + 3] > 128
                    if covered && start == nil { start = x }
                    if let first = start, !covered || x == width - 1 {
                        if x - first >= 100 * scale {
                            return CGFloat(first) / CGFloat(scale) + scroll.documentVisibleRect.minX
                        }
                        start = nil
                    }
                }
            }
            throw Failure("did not draw a divider at visible row \(expected) height \(height)")
        }
        let compileX = try inkLeft(compile)
        let bodyX = try inkLeft(answer)
        let top = try await visibleRule(ruleRange(between: long, and: answer), footer: false)
        // Answer footer is immediately after its timestamp; select the specific reference turn's stamp.
        let timeSearch = original.range(of: reply, options: [], range: NSRange(location: previous, length: original.length - previous))
        let timeEnd = NSMaxRange(timeSearch)
        let footer = try require((timeEnd..<min(timeEnd + 10, storage.length)).first {
            (storage.attribute(.attachment, at: $0, effectiveRange: nil) as? NSTextAttachment)?.bounds.height == 17
        }, "rendered lower answer rule anchor")
        let bottom = try await visibleRule(NSRange(location: footer, length: 1), footer: true)
        let expectedGray = Palette(dark: true).muted
        let compileUnderline = compileAttributes[.underlineStyle] as? Int ?? 0
        proof["x"] = ["compile": compileX, "body": bodyX, "upperRule": top, "lowerRule": bottom]
        proof["metadata"] = ["compileColor": rgb(compileColor), "plainMuted": sameColor(compileColor, expectedGray),
                             "underline": compileUnderline, "fontPt": try font(compileAttributes, caption: compile).pointSize]
        if !previousTypography {
            try check(abs(top - bottom) <= 0.55 && abs(compileX - top) <= 1.5 && abs(bodyX - top) <= 1.5,
                      "process/body actual left ink does not line up with rendered dividers: \(proof["x"]!)")
            try check(sameColor(compileColor, expectedGray) && compileUnderline == 0 &&
                      (try font(compileAttributes, caption: compile).pointSize) == 13,
                      "metadata caption drew as a blue or underlined hyperlink instead of 13 pt muted text")
        }

        let emphasis = "强调同栏", normal = "普通文字", codeName = "inline_probe_23"
        let fenceFirst = "fence_first_23 = **照录** | 原样", fenceLast = "fence_last_23 = $fenced_literal_23$"
        let fenceShortRange = storage.string.range(of: "\nx\n", range: storage.string.range(of: fenceFirst).map { $0.lowerBound..<storage.string.endIndex })
        let afterCode = "围栏之后还是普通正文。"
        let titleStyle = try storage.attributes(at: position(emphasis).location, effectiveRange: nil)
        let normalStyle = try storage.attributes(at: position(normal).location, effectiveRange: nil)
        let inlineStyle = try storage.attributes(at: position(codeName).location, effectiveRange: nil)
        let firstStyle = try storage.attributes(at: position(fenceFirst).location, effectiveRange: nil)
        let lastStyle = try storage.attributes(at: position(fenceLast).location, effectiveRange: nil)
        let shortStyle: [NSAttributedString.Key: Any] = fenceShortRange.map {
            let short = NSRange($0, in: storage.string)
            return storage.attributes(at: short.location + 1, effectiveRange: nil)
        } ?? [:]
        let visibleOrdinary = try position(afterCode)
        let ordinaryAfter = storage.attributes(at: visibleOrdinary.location, effectiveRange: nil)
        let ordinaryLink = try drawingAttributes("普通链接")
        let codeBlockMarker = NSAttributedString.Key("TeXeed.AIAnswerCodeBlock")
        func paperSample(at character: NSRange) async throws -> NSColor? {
            try await center(rect: anchor(character))
            let y = anchor(character).midY
            // Sample well past the one-character line; a background applied only to glyphs won't reach here.
            let rect = CGRect(x: min(360, reader.bounds.width * 0.6), y: y - 4, width: 8, height: 8)
            let image = try raster(rect) { reader.drawBackground(in: rect) }
            return image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)
        }
        let shortPaper: NSColor?
        if let fenceShortRange {
            let short = NSRange(fenceShortRange, in: storage.string)
            shortPaper = try await paperSample(at: NSRange(location: short.location + 1, length: 1))
        } else { shortPaper = nil }
        let ordinaryPaper = try await paperSample(at: visibleOrdinary)
        let shortLead = try inkLeft("编第二短行。")
        let plainLead = try inkLeft("编译校对正文")
        let fenced = try [font(firstStyle, caption: fenceFirst), font(lastStyle, caption: fenceLast)]
        try await center("编译校对正文")
        try await until("embedded table with real TextKit cell layout") {
            views(reader).compactMap { $0 as? AIReadingTable }.contains { $0.textView.string.contains("表内强调") }
        }
        let table = try require(views(reader).compactMap { $0 as? AIReadingTable }.first {
            $0.textView.string.contains("表内强调")
        }, "native table")
        let tableStorage = try require(table.textView.textStorage, "table backing attributed text")
        let tableBold = (table.textView.string as NSString).range(of: "表内强调")
        let tableCode = (table.textView.string as NSString).range(of: "table_literal_23")
        try check(tableCode.location != NSNotFound, "table lost inline literal text")
        let tableEmphasisStyle = tableStorage.attributes(at: tableBold.location, effectiveRange: nil)
        let tableCodeStyle = tableStorage.attributes(at: tableCode.location, effectiveRange: nil)
        let styledProof: [String: Any] = [
            "shortAndBodyX": [shortLead, plainLead], "emphasisColor": rgb(titleStyle[.foregroundColor]),
            "ordinaryColor": rgb(normalStyle[.foregroundColor]), "inlineFont": try font(inlineStyle, caption: codeName).fontName,
            "fenceFonts": fenced.map(\.fontName),
            "shortFencePaper": rgb(shortPaper), "ordinaryPaper": rgb(ordinaryPaper),
            "tableColor": rgb(tableEmphasisStyle[.foregroundColor]), "tableCodeFont": try font(tableCodeStyle, caption: "table code").fontName,
            "visibleFenceMarkers": reader.string.contains("```"), "tableText": table.textView.string,
        ]
        proof["markup"] = styledProof
        if !previousTypography {
            let accent = titleStyle[.foregroundColor]
            try check(!sameColor(accent, normalStyle[.foregroundColor]) && sameColor(accent, tableEmphasisStyle[.foregroundColor]) &&
                      (titleStyle[.underlineStyle] as? Int ?? 0) == 0, "body/table emphasis lost its shared non-underlined color")
            try check(abs(shortLead - plainLead) <= 0.6 && !reader.string.contains("**强调同栏**") &&
                      !reader.string.contains("`inline_probe_23`") && !reader.string.contains("```") &&
                      !table.textView.string.contains("**表内强调**") && !table.textView.string.contains("`table_literal_23`"),
                      "short line or native rich text kept Markdown wrappers")
            try check(fenced.allSatisfy { $0.isFixedPitch } &&
                      (try font(inlineStyle, caption: codeName)).isFixedPitch &&
                      (try font(tableCodeStyle, caption: "table code")).isFixedPitch &&
                      ordinaryAfter[.backgroundColor] == nil, "inline/fenced code paint leaked or lost its fixed-width font")
            try check(fenceShortRange != nil && (try font(shortStyle, caption: "one-character fenced line")).isFixedPitch &&
                      sameColor(shortPaper, shortStyle[codeBlockMarker]) && !sameColor(shortPaper, ordinaryPaper),
                      "short line lost the full-width painted code-block background")
            try check(ordinaryLink[.link] != nil && !sameColor(ordinaryLink[.foregroundColor], expectedGray),
                      "suppressing the process-link tint also erased normal Markdown link styling")
        }
        let url = URL(fileURLWithPath: project).deletingLastPathComponent().appendingPathComponent("typography.json")
        try JSONSerialization.data(withJSONObject: proof, options: [.prettyPrinted, .sortedKeys]).write(to: url)
        print("PASS measured process ink, rendered answer rules, effective metadata and mixed markup")

        try await center(read)
        let pitch = try baseline(compile) - baseline(read)
        try check(abs(pitch - 26.5) < 0.5, "settled 13 pt summaries have a \(pitch) pt pitch")
        let gaps = try [
            "question_to_sent": baseline(sent) - baseline(question),
            "activity_to_activity": pitch,
            "activity_to_body": baseline(answer) - baseline(long),
            "body_to_check": baseline(math) - baseline(bodyEnd),
        ]
        print("Gray intervals \(gaps)")
        let headerY = try y(read)
        try toggle(read)
        try await until("actual saved details load") { codeEditor { $0.contains("documentclass") } != nil }
        let editor = try require(codeEditor { $0.contains("documentclass") }, "read-only detail editor")
        let code = try require(editor.enclosingScrollView, "detail viewport")
        let gutter = try require(code.verticalRulerView as? AIComposerLineNumbers, "detail line numbers")
        let detailLayout = try require(editor.layoutManager, "detail line layout")
        let nextLine = (editor.string as NSString).range(of: "\\documentclass")
        try await until("both visible detail line numbers") { gutter.visibleLabels().map(\.number) == [1, 2] }
        let nextGlyph = detailLayout.glyphIndexForCharacter(at: nextLine.location)
        let detailPitch = detailLayout.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minY
            - detailLayout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
        try check(!editor.isEditable && editor.font?.pointSize == 13 && gutter.visibleLabels().map(\.number) == [1, 2],
                  "expanded code does not provide numbered read-only 13-point detail")
        try check(abs(detailPitch - 20) < 0.5 && abs(code.bounds.height - 56) < 1 && stamp("23:59:55"),
                  "detail metrics pitch \(detailPitch) and height \(code.bounds.height)")
        try check(abs((try y(read)) - headerY) <= 2, "asynchronous detail changed the caption's reading position")
        try toggle(read)
        try await until("detail collapse") { codeEditor { $0.contains("documentclass") } == nil }
        try check(abs((try y(read)) - headerY) <= 2, "collapsing details moved the reader")

        for (title, time) in [(compile, "23:59:59"), (same, "+1d 00:00:01"), (math, "+1d 00:00:12")] {
            try await center(title)
            try toggle(title)
            try await until("time-only \(title)") { stamp(time) }
            try check(codeEditor { _ in true } == nil, "same-line or empty detail constructed a code surface")
            try toggle(title)
        }
        let load = try require(pane.onActivityDetails, "archived activity request")
        pane.onActivityDetails = { turn, id in
            try await Task.sleep(for: .milliseconds(450))
            return try await load(turn, id)
        }
        try await center(long)
        try toggle(long)
        let later = "过程记录之后的原文 10。"
        try await center(later)
        let readingY = try y(later)
        try await Task.sleep(for: .milliseconds(650))
        try check(abs((try y(later)) - readingY) <= 2, "delayed detail reclaimed a reader now looking at later prose")
        try await center(long)
        try await until("scrolled back to expanded long output") { codeEditor { $0.contains("诊断第 39 行") } != nil }
        let overflowing = try require(codeEditor { $0.contains("诊断第 39 行") }?.enclosingScrollView, "long detail scroll")
        try check(overflowing.hasHorizontalScroller && overflowing.hasVerticalScroller && overflowing.bounds.height <= 320,
                  "long tool output neither stays capped nor scrolls locally")
        try toggle(long)
        pane.onActivityDetails = load
        print("PASS saved activity placement, timestamp-only duplicates, 26.5/20/56 pt metrics and no reading jump")

        try check(composer.string == "保留原草稿", "reading disclosures changed the existing draft")
        controller.onProjectTool = { request in
            switch request.name {
            case .list: return .success("[源码] fixture.tex")
            case .read:
                let file = URL(fileURLWithPath: project).appendingPathComponent("fixture.tex")
                guard request.path == file.path else { return .failure("测试仅允许读取夹具。") }
                return .success(try String(contentsOf: file, encoding: .utf8))
            default: return .failure("测试仅允许读取夹具。")
            }
        }
        window.makeFirstResponder(composer)
        composer.insertText("读取真实测试文件。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        let send = try require(views(pane).compactMap { $0 as? NSButton }.first {
            ($0.accessibilityLabel() == "发送" || $0.toolTip?.contains("发送") == true) &&
                !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled
        }, "send action")
        try check(NSApp.sendAction(try require(send.action, "send selector"), to: send.target, from: send),
                  "send did not dispatch")
        let liveCaption = "已读取源码 · fixture.tex"
        try await until("actual live tool record before final delta") {
            reader.string.contains(liveCaption) && !reader.string.contains("这轮已经完成。")
        }
        try await center(liveCaption)
        try toggle(liveCaption)
        try await until("live tool detail surface") { codeEditor { $0.contains("行内可见的测试工具数据") } != nil }
        let live = try require(codeEditor { $0.contains("行内可见的测试工具数据") }, "live tool detail")
        try check(!live.string.contains("magpie-texeed") && live.string.contains("[已隐藏凭据]"), "raw bearer escaped into process detail")
        try await until("actual saved final response with process record") {
            reader.string.contains("这轮已经完成。") && reader.string.contains(liveCaption)
        }
        try await center(liveCaption)
        try await until("expanded live detail survives final persistence") {
            codeEditor { $0.contains("行内可见的测试工具数据") } != nil
        }
        if ProcessInfo.processInfo.environment["TEXEED_PROCESS_REAL_MATH"] == "1" {
            try await until("actual proofread detail follows the final answer") {
                let text = reader.string as NSString
                let answer = text.range(of: "这轮已经完成。")
                let check = text.range(of: "公式排版检查通过 · 1 个不同公式")
                return answer.location != NSNotFound && check.location != NSNotFound && answer.location < check.location
            }
        }
        print("PASS actual live and saved bridge process records, bearer redaction, and retained final text")
        await controller.finishCleanup()
    }

    static func activityLayout(project: String, scenario: String) async throws {
        let width: CGFloat = scenario.hasPrefix("430") ? 430 : 780
        let window = NSWindow(contentRect: NSRect(x: -2100, y: -1000, width: width, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.applyTheme(dark: scenario.hasSuffix("dark"))
        window.contentView = pane
        window.alphaValue = 0
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "native transcript")
        let outer = try require(reader.enclosingScrollView, "conversation viewport")
        let layout = try require(reader.layoutManager, "activity text layout")
        let storage = try require(reader.textStorage, "conversation text")
        let titles = ["正在检查项目", "正在读取文件", "正在核对输出"]
        let started = ContinuousClock.now
        controller.show(root: project, selecting: "root")
        try await until("saved activity captions") { titles.allSatisfy(reader.string.contains) }
        let openedMilliseconds = milliseconds(since: started)
        try await Task.sleep(for: .milliseconds(150))
        pane.showNotice("")
        pane.layoutSubtreeIfNeeded()

        func rect(_ box: NSRect, in view: NSView) -> [CGFloat] {
            let frame = pane.convert(box, from: view)
            return [frame.minX, pane.isFlipped ? frame.minY : pane.bounds.maxY - frame.maxY, frame.width, frame.height]
        }
        func frame(_ view: NSView) -> [CGFloat] { rect(view.bounds, in: view) }
        func range(_ title: String) -> NSRange { (reader.string as NSString).range(of: title) }
        func toggle(_ index: Int) throws {
            let start = range(titles[index]).location
            let url = try require(storage.attribute(.link, at: start, effectiveRange: nil), "activity hyperlink")
            try check(pane.textView(reader, clickedOnLink: url, at: start), "summary did not toggle")
        }
        func panels() -> [AIActivityDetailView] {
            views(reader).compactMap { $0 as? AIActivityDetailView }.filter { !$0.isHiddenOrHasHiddenAncestor }
        }
        func editor(_ marker: String) -> NSTextView? {
            panels().flatMap(views).compactMap { $0 as? NSTextView }.first { $0.string.contains(marker) }
        }
        if CommandLine.arguments.contains("--activity-keyboard") {
            let report = try await activityKeyboard(window: window, pane: pane, reader: reader, outer: outer,
                title: titles, toggle: toggle, panels: panels, editor: editor)
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            await controller.finishCleanup()
            return
        }
        func resetReader(to y: CGFloat = 0) {
            let clip = outer.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
            outer.reflectScrolledClipView(clip)
        }
        func panelMetrics(_ panel: AIActivityDetailView) throws -> [String: Any] {
            panel.layoutSubtreeIfNeeded()
            let children = views(panel)
            let surface = try require(children.first { $0.layer?.cornerRadius == 8 }, "activity surface")
            let time = try require(children.first { $0.accessibilityLabel() == "过程记录时间" }, "activity time")
            let tint = surface.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
            var info: [String: Any] = ["surface": frame(surface), "corner": surface.layer!.cornerRadius, "time": frame(time),
                                       "background": tint.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? []]
            if let code = children.compactMap({ $0 as? NSScrollView }).first, let text = code.documentView as? NSTextView,
               let manager = text.layoutManager, let container = text.textContainer, let codeStorage = text.textStorage {
                manager.ensureLayout(for: container)
                let line = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                let offset = manager.location(forGlyphAt: 0)
                let glyphStart = NSPoint(x: line.minX + offset.x + text.textContainerOrigin.x,
                                         y: line.minY + offset.y + text.textContainerOrigin.y)
                let marker = CTLineCreateWithAttributedString(codeStorage.attributedSubstring(from: NSRange(location: 0, length: 1)))
                let runs = CTLineGetGlyphRuns(marker) as? [CTRun] ?? []
                let face = runs.first.flatMap { (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as? NSFont }
                info["code"] = frame(code)
                info["viewport"] = frame(code.contentView)
                info["clipBounds"] = [code.contentView.bounds.minX, code.contentView.bounds.minY,
                                      code.contentView.bounds.width, code.contentView.bounds.height]
                info["extent"] = [text.frame.width, text.frame.height]
                info["glyphStart"] = rect(NSRect(origin: glyphStart, size: .zero), in: text)
                info["glyphFont"] = face?.fontName
                info["gutter"] = code.verticalRulerView.map(frame)
                if let ruler = code.verticalRulerView as? AIComposerLineNumbers {
                    info["numbers"] = ruler.visibleLabels().prefix(2).map {
                        rect(NSRect(origin: $0.baseline, size: .zero), in: ruler)
                    }
                }
                info["horizontal"] = code.hasHorizontalScroller ? code.horizontalScroller.map(frame) : nil
                info["vertical"] = code.hasVerticalScroller ? code.verticalScroller.map(frame) : nil
            }
            return info
        }
        let summaries: [[String: Any]] = titles.map { title in
            let span = range(title)
            layout.ensureLayout(forCharacterRange: span)
            let glyph = layout.glyphIndexForCharacter(at: span.location)
            let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            let position = layout.location(forGlyphAt: glyph)
            return ["line": rect(row, in: reader), "baseline": position.y, "x": row.minX + position.x + frame(reader)[0]]
        }
        var measurements: [[String: Double]] = []
        var states: [[String: Any]] = []
        for (index, content) in [nil, "第一行 detail 01", "记录 24"].enumerated() {
            let beforeHeap = liveHeap(), began = ContinuousClock.now
            try toggle(index)
            try await until("expanded activity \(index)") {
                pane.layoutSubtreeIfNeeded()
                return panels().count == 1 && (content.map {
                    (editor($0)?.enclosingScrollView?.bounds.height ?? 0) > 0
                } ?? true)
            }
            pane.layoutSubtreeIfNeeded()
            let panel = try require(panels().first, "expanded activity \(index)")
            states.append(try panelMetrics(panel))
            measurements.append(["settledMs": milliseconds(since: began), "liveBytes": Double(liveHeap() - beforeHeap),
                                 "visibleViews": Double(views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)])
            if index != 2 { try toggle(index) }
        }
        let nested = try require(editor("记录 24")?.enclosingScrollView, "long detail viewport")
        func wheel(_ direction: Int32, x: Int32 = 0, in code: NSScrollView) throws {
            let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                            wheel1: direction, wheel2: x, wheel3: 0), "wheel event")
            code.scrollWheel(with: try require(NSEvent(cgEvent: event), "native wheel event"))
        }
        try wheel(0, x: -1, in: nested)
        let horizontalOffset = nested.contentView.bounds.minX
        var wheels: [[String: Any]] = []
        for direction: Int32 in [-1, -1, -1, -1, -1, 1] {
            try wheel(direction, in: nested)
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            wheels.append(["inner": nested.contentView.bounds.minY, "outer": outer.contentView.bounds.minY,
                           "horizontal": nested.hasHorizontalScroller, "horizontalOffset": nested.contentView.bounds.minX,
                           "height": nested.contentView.bounds.height, "extentHeight": nested.documentView!.frame.height])
        }
        resetReader()
        try toggle(1)
        try await until("adjacent disclosures coexist") { panels().count == 2 && editor("第一行 detail 01") != nil }
        let short = try require(editor("第一行 detail 01")?.enclosingScrollView, "short detail viewport")
        try wheel(-1, in: short)
        let shortWheel = ["outer": outer.contentView.bounds.minY, "inner": short.contentView.bounds.minY]
        try await Task.sleep(for: .milliseconds(40))
        resetReader(to: 21)
        let innerClip = nested.contentView
        innerClip.scroll(to: innerClip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: 64),
                                                                  size: innerClip.bounds.size)).origin)
        nested.reflectScrolledClipView(innerClip)
        pane.layoutSubtreeIfNeeded()
        let originalPanels = Set(panels().map(ObjectIdentifier.init))
        let beforeSwitch = nested.contentView.bounds.origin
        let outerBeforeSwitch = outer.contentView.bounds.origin
        window.contentView = NSView(frame: pane.bounds)
        window.contentView = pane
        try await Task.sleep(for: .milliseconds(30))
        let afterSwitch = nested.contentView.bounds.origin
        let currentPanels = Set(panels().map(ObjectIdentifier.init))
        let outerAfterSwitch = outer.contentView.bounds.origin
        let retained = originalPanels == currentPanels
            && abs(beforeSwitch.x - afterSwitch.x) <= 0.25 && abs(beforeSwitch.y - afterSwitch.y) <= 0.25
            && abs(outerBeforeSwitch.y - outerAfterSwitch.y) <= 0.25
        try toggle(1)
        try await until("collapse affects only the selected disclosure") { panels().count == 1 }
        let report: [String: Any] = ["scenario": scenario, "summaries": summaries, "disclosures": states, "wheels": wheels,
                                     "horizontalOffset": horizontalOffset, "shortWheel": shortWheel,
                                     "returnPositions": [[outerBeforeSwitch.y, beforeSwitch.x, beforeSwitch.y],
                                                         [outerAfterSwitch.y, afterSwitch.x, afterSwitch.y]],
                                     "retainedOnReturn": retained, "initialLoadMs": openedMilliseconds, "measurements": measurements]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        await controller.finishCleanup()
    }

    static func activityKeyboard(window: NSWindow, pane: AIWorkspaceView, reader: NSTextView, outer: NSScrollView,
                                 title: [String], toggle: (Int) throws -> Void, panels: () -> [AIActivityDetailView],
                                 editor: (String) -> NSTextView?) async throws -> [String: Any] {
        let question = (reader.string as NSString).range(of: "检查过程")
        let sent = "2026-12-08 (+8) 10:00:00 发送"
        let reply = "2026-12-08 (+8) 10:00:04 答复"
        try check(question.location != NSNotFound, "question missing")
        func start() throws {
            try check(window.makeFirstResponder(reader), "could not focus the question")
            reader.setSelectedRange(NSRange(location: question.location, length: 0))
            outer.contentView.scroll(to: .zero)
        }
        func focus() -> String {
            guard let view = window.firstResponder as? NSView else { return "" }
            if view === reader { return reader.selectedRange().location == question.location ? "question" : "answer" }
            return view.accessibilityLabel() ?? view.accessibilityIdentifier()
        }
        func key(_ code: UInt16 = 48, _ value: String = "\t", direction: NSEvent.EventType = .keyDown, shift: Bool = false) throws {
            let event = try require(NSEvent.keyEvent(with: direction, location: .zero, modifierFlags: shift ? .shift : [],
                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                    characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code), "keyboard event")
            window.sendEvent(event)
            pane.layoutSubtreeIfNeeded()
        }
        try start()
        if CommandLine.arguments.contains("--record-keyboard") {
            let heap = liveHeap()
            let start = ContinuousClock.now
            var stops: [String] = []
            for _ in 0..<6 {
                try key()
                stops.append(focus())
            }
            let dispatch = milliseconds(since: start)
            try await Task.sleep(for: .milliseconds(80))
            pane.layoutSubtreeIfNeeded()
            let settled = milliseconds(since: start)
            let liveBytes = liveHeap() - heap
            let visibleViews = views(pane).count { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            return ["dispatchMs": dispatch, "settledMs": settled, "liveBytes": liveBytes, "visibleViews": visibleViews, "stops": stops]
        }
        var forward = [focus()]
        var outlines: [[CGFloat]] = []
        for target in [sent] + title + ["answer", reply] {
            try key()
            forward.append(focus())
            try check(focus() == target, "Tab expected \(target), got \(focus())")
            try check(abs(outer.contentView.bounds.minY) <= 0.5, "collapsed traversal moved the reader")
            if let index = title.firstIndex(of: target), let view = window.firstResponder as? NSView {
                let box = pane.convert(view.bounds, from: view)
                let y = pane.isFlipped ? box.minY : pane.bounds.maxY - box.maxY
                let coordinates = [box.minX, y, box.width, box.height]
                outlines.append(coordinates)
                let expected: [CGFloat] = [56, 97 + CGFloat(index) * 26.5, 78, 26.5]
                try check(zip(coordinates, expected).allSatisfy { abs($0.0 - $0.1) <= 0.5 },
                          "title focus rectangle differs from KUMA: \(coordinates)")
            }
        }
        var reverse: [String] = []
        for target in forward.dropLast().reversed() {
            try key(shift: true)
            reverse.append(focus())
            try check(focus() == target, "Shift+Tab expected \(target), got \(focus())")
        }
        try key()
        try key()
        try key(49, " ")
        try key(49, " ", direction: .keyUp)
        try check(panels().isEmpty && focus() == title[0], "Space opened the time-only entry or changed its focus")
        try key(36, "\r")
        try await until("time-only detail from Enter down") { panels().count == 1 }
        try key(36, "\r", direction: .keyUp)
        try key(53, "\u{1b}")
        try check(panels().count == 1 && focus() == title[0], "Escape closed the time-only detail or changed its focus")
        try key()
        try check(focus() == title[1], "time-only detail introduced an extra Tab stop")
        try key(36, "\r")
        try key()
        try await until("Tab from freshly opened detail") {
            guard let code = editor("第一行 detail 01") else { return false }
            return window.firstResponder === code
        }
        let short = try require(editor("第一行 detail 01"), "two-line editor")
        try check(window.firstResponder === short, "Tab did not enter the two-line detail")
        for shift in [false, false, true, true] { try key(shift: shift) }
        try key(53, "\u{1b}")
        try check(window.firstResponder === short && !short.isEditable, "keys left the read-only detail")
        let shortX = short.enclosingScrollView?.contentView.bounds.minX ?? -1
        try check(abs(shortX) <= 0.5, "two-line detail scrolled horizontally on focus")
        try toggle(1)
        try start()
        for _ in 0..<4 { try key() }
        try check(focus() == title[2], "could not return to the third title")
        try key(36, "\r")
        try await until("long code mounted") { editor("记录 24")?.enclosingScrollView?.bounds.height ?? 0 > 0 }
        let long = try require(editor("记录 24"), "long editor")
        try key()
        let rail = try require(long.enclosingScrollView, "long detail viewport")
        try check(window.firstResponder === long && abs(rail.contentView.bounds.minX - 8) <= 0.5,
                  "focus did not reveal the first long line at the expected horizontal offset")
        try check(rail.horizontalScroller?.acceptsFirstResponder == false && rail.verticalScroller?.acceptsFirstResponder == false,
                  "a detail rail accepted keyboard focus")
        return ["forward": forward, "reverse": reverse, "outlines": outlines, "shortX": shortX, "longX": rail.contentView.bounds.minX,
                "longY": rail.contentView.bounds.minY, "outerY": outer.contentView.bounds.minY]
    }

    static func liveHeap() -> Int {
        var values = malloc_statistics_t()
        malloc_zone_statistics(nil, &values)
        return Int(values.size_in_use)
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let delta = start.duration(to: .now).components
        return Double(delta.seconds) * 1_000 + Double(delta.attoseconds) / 1e15
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("missing " + name) }
        return value
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(7))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(16)) }
        try check(condition(), "timed out: " + label)
    }
}
