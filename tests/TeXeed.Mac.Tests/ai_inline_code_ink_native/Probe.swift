import AppKit
import CoreText
import Darwin

@MainActor final class InlineWindow: NSWindow {
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
}

@main @MainActor
enum InlineProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: " + error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func require<T>(_ value: T?, _ explanation: String) throws -> T {
        guard let value else { throw Failure(errorDescription: explanation) }
        return value
    }

    static func descendants(_ view: NSView) -> [NSView] { [view]+view.subviews.flatMap(descendants) }
    static func rect(_ r: CGRect) -> [CGFloat] { [r.minX,r.minY,r.width,r.height] }
    static func rgb(_ input: Any?) -> [Int]? {
        (input as? NSColor)?.usingColorSpace(.sRGB).map {
            [$0.redComponent,$0.greenComponent,$0.blueComponent].map { Int(($0*255).rounded()) }
        }
    }

    static func heap() -> Int {
        var usage = malloc_statistics_t()
        malloc_zone_statistics(nil, &usage)
        return Int(usage.size_in_use)
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let project = try require(env["TEXEED_PROBE_PROJECT"], "missing project")
        let path = try require(env["TEXEED_INLINE_CAPTURE"], "missing capture path")
        let dark = CommandLine.arguments.contains("--dark")
        let measure = CommandLine.arguments.contains("--measure")
        let width = CommandLine.arguments.contains("--narrow") ? 480.0 : 870.0
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pane = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: width, height: 620))
        let window = InlineWindow(contentRect: NSRect(x: -2600, y: -1700, width: width, height: 620),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = pane
        window.setFrameOrigin(NSPoint(x: -2900,y: -1700))
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        pane.applyTheme(dark: dark)
        var clicked: [String] = []
        pane.onOpenSourceReference = { clicked.append($0.label) }
        var request = BridgeRequest("aiNotebook")
        request.root = project
        let book: AINotebook = try await Bridge.required(request)
        let beforeHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        pane.show(book)
        pane.layoutSubtreeIfNeeded()
        let placed = DispatchTime.now().uptimeNanoseconds
        try await Task.sleep(for: .milliseconds(720))
        pane.layoutSubtreeIfNeeded()
        let settled = DispatchTime.now().uptimeNanoseconds
        let reader = try require(descendants(pane).compactMap { $0 as? AIReadingTextView }.first(where: { $0.string.contains("就在 S6") }),
                                 "native answer reader")
        let manager = try require(reader.layoutManager, "missing layout manager")
        let storage = try require(reader.textStorage, "missing storage")
        let container = try require(reader.textContainer, "missing container")
        let origin = reader.textContainerOrigin
        manager.ensureLayout(for: container)
        let answer = storage.string as NSString
        let bodyStart = answer.range(of: "就在 S6").location
        let formulaIndex = answer.range(of: "\u{FFFC}", options: .literal,
                                        range: NSRange(location: bodyStart, length: answer.length-bodyStart)).location
        guard formulaIndex != NSNotFound,
              let group = storage.attribute(.texeedFormulaGroup, at: formulaIndex, effectiveRange: nil) as? AIFormulaGroup,
              group.isResolved,
              let formula = storage.attribute(.attachment, at: formulaIndex, effectiveRange: nil) as? NSTextAttachment,
              formula.image != nil, formula.bounds.width > 0 else {
            throw Failure(errorDescription: "the native formula did not resolve before capture")
        }
        var rows: [String: Any] = [:]
        var bounding = CGRect.null
        let terms = ["main.tex:29—31", "readme.rs", "main.tex", "加粗强调", "（", "），", "\u{FFFC}",
                     "links/nested/wide_name_for_split.tex:29—31", "没有剪切的句号"]
        for term in terms {
            let search: NSRange
            if term=="main.tex" {
                let beginning = NSMaxRange(answer.range(of: "main.tex:29—31"))
                search = NSRange(location: beginning, length: answer.length-beginning)
            } else if term=="\u{FFFC}" {
                let beginning = answer.range(of: "就在 S6").location
                search = NSRange(location: beginning, length: answer.length-beginning)
            } else {
                search = NSRange(location: 0, length: answer.length)
            }
            let chars = answer.range(of: term, options: .literal, range: search)
            guard chars.location != NSNotFound else { throw Failure(errorDescription: "missing: "+term) }
            let glyphs = manager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            let location = manager.location(forGlyphAt: glyphs.location)
            let line = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).offsetBy(dx: origin.x,dy: origin.y)
            let glyphBounds = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x,dy: origin.y)
            let font = try require(storage.attribute(.font, at: chars.location, effectiveRange: nil) as? NSFont, "missing font")
            let styled = storage.attributedSubstring(from: chars)
            let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(styled), .useGlyphPathBounds)
            let baseline = line.minY + location.y
            var fragments = [[CGFloat]]()
            var fragmentHits: [Bool] = []
            manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, lineGlyphs, _ in
                let selected = NSIntersectionRange(lineGlyphs,glyphs)
                if selected.length>0 {
                    let fragmentGlyphs = manager.boundingRect(forGlyphRange: selected, in: container).offsetBy(dx: origin.x,dy: origin.y)
                    fragments.append(rect(fragmentGlyphs))
                    fragmentHits.append(reader.hasLink(at: NSPoint(x: fragmentGlyphs.midX,
                                                                    y: fragmentGlyphs.midY)))
                }
            }
            let isLink = storage.attribute(.link, at: chars.location, effectiveRange: nil) != nil
            if isLink, let link = storage.attribute(.link, at: chars.location, effectiveRange: nil) {
                guard pane.textView(reader, clickedOnLink: link, at: chars.location) else { throw Failure(errorDescription: "missing source link action") }
            }
            let metrics: [String: Any] = [
                "line":rect(line), "glyphs":rect(glyphBounds), "baseline":baseline,
                "font":font.fontName, "pointSize":font.pointSize, "fixedPitch":font.isFixedPitch,
                "ascent":font.ascender,"descent":font.descender,"leading":font.leading,
                "foreground":rgb(storage.attribute(.foregroundColor, at: chars.location, effectiveRange: nil)) ?? [],
                "attributeBackground":rgb(storage.attribute(.backgroundColor, at: chars.location, effectiveRange: nil)) ?? [],
                "underline":storage.attribute(.underlineStyle, at: chars.location, effectiveRange: nil) as? Int ?? 0,
                "inkY": [baseline-ink.maxY,baseline-ink.minY], "hit":reader.hasLink(at: NSPoint(x: glyphBounds.midX,y: line.midY)),
                "fragments":fragments, "fragmentHits":fragmentHits, "isLink":isLink
            ]
            rows[term] = metrics
            bounding = bounding.union(glyphBounds)
        }
        let pathTerm = "links/nested/wide_name_for_split.tex:29—31"
        let longPathHits = (rows[pathTerm] as? [String: Any])?["fragmentHits"] as? [Bool]
        guard longPathHits?.allSatisfy({ $0 }) == true,
              width > 500 || (longPathHits?.count ?? 0) >= 2 else {
            throw Failure(errorDescription: "wrapped source link did not hit in every fragment: \(String(describing:longPathHits))")
        }
        for term in ["（","），","没有剪切的句号"] {
            guard let item = rows[term] as? [String:Any], item["hit"] as? Bool == false,
                  item["underline"] as? Int == 0 else {
                throw Failure(errorDescription: "punctuation inherited styling from a nearby source link: " + term)
            }
        }
        #if !TEXEED_INLINE_BASELINE
        if Bundle.main.url(forResource: "CascadiaMono", withExtension: "ttf", subdirectory: "Assets/Fonts") != nil {
            let term = "main.tex:29—31"
            let chars = answer.range(of: term)
            let code = rows[term] as? [String: Any]
            guard code?["font"] as? String == "CascadiaMono-Regular",
                  AIReadingTypography.activityCode.fontName == "CascadiaMono-Regular_Light",
                  chars.location > 0, NSMaxRange(chars) < answer.length else {
                throw Failure(errorDescription: "The packaged regular and light font faces did not load.")
            }
            let before = NSRange(location: chars.location - 1, length: 1)
            let after = NSRange(location: NSMaxRange(chars), length: 1)
            for edge in [before, after] {
                let character = answer.substring(with: edge)
                let glyph = manager.glyphRange(forCharacterRange: edge, actualCharacterRange: nil)
                let box = manager.boundingRect(forGlyphRange: glyph, in: container)
                let point = NSPoint(x: box.midX + origin.x, y: box.midY + origin.y)
                guard character == "\u{2002}", abs(box.width - 4.365) < 0.04, !reader.hasLink(at: point) else {
                    throw Failure(errorDescription: "Code padding should be visible spacing, never a link: width=\(box.width).")
                }
            }
            let selection = NSUnionRange(before, after)
            reader.setSelectedRange(selection)
            guard reader.formattedSelectionForClipboard() == term else {
                throw Failure(errorDescription: "Copy changed the file link or included decorative padding.")
            }
            reader.setSelectedRange(NSRange(location: 0, length: 0))
        }
        #endif
        guard clicked.count == 3, frontmost == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw Failure(errorDescription:"links or inactive window changed: "+clicked.joined(separator:","))
        }
        let capture = NSRect(x: 0, y: max(0,floor(bounding.minY)-8), width: reader.bounds.width,
                             height: ceil(bounding.maxY - bounding.minY)+16)
        let scale = 2
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(capture.width))*scale,
                                       pixelsHigh: Int(ceil(capture.height))*scale, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 32), "native bitmap probe")
        bitmap.size = capture.size

        func milliseconds(_ start: UInt64, _ finish: UInt64) -> Double {
            Double(finish - start) / 1e6
        }
        let drawBefore = heap()
        var draws: [Double] = []
        for _ in 0..<(measure ? 9 : 1) {
            let t = DispatchTime.now().uptimeNanoseconds
            reader.cacheDisplay(in: capture, to: bitmap)
            draws.append(milliseconds(t, DispatchTime.now().uptimeNanoseconds))
        }
        let drawAfter = heap()
        if !measure {
            let png = try require(bitmap.representation(using: .png, properties: [:]),"PNG probe")
            try png.write(to: URL(fileURLWithPath: path+".png"))
        }
        let controls = descendants(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let results: [String: Any] = ["rows":rows,"clicked":clicked,"capture":rect(capture),"bitmap":[bitmap.pixelsWide,bitmap.pixelsHigh],"dark":dark,
                                    "formulaResolved":group.isResolved,"formulaBox":rect(formula.bounds), "active":NSApp.isActive,
                                    "synchronousMs":milliseconds(start,placed),"settledMs":milliseconds(start,settled),
                                    "heapBytes":drawAfter-beforeHeap,"drawHeapBytes":drawAfter-drawBefore, "visibleControls":controls,
                                    "drawSamplesMs":draws]
        let data = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted,.sortedKeys])
        try data.write(to: URL(fileURLWithPath: path+".json"))
    }
}
