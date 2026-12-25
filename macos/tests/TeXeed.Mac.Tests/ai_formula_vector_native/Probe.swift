import AppKit
import CoreGraphics
import Darwin

@main @MainActor
enum FormulaVectorProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await capture(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func need<T>(_ type: T?, _ reason: String) throws -> T {
        guard let type else { throw Failure(errorDescription: reason) }
        return type
    }

    static func capture() async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = dir.appendingPathComponent(CommandLine.arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let input = try JSONDecoder().decode(Bridge.Payload<[AIMathResult]>.self, from: Data(contentsOf: dir.appendingPathComponent("assets.json"))).result
        let spec = input[0].specification
        let math = AIReadingMath()
        let decoded = await withCheckedContinuation { continuation in
            math.preview(spec) { continuation.resume(returning: $0) }
        }
        _ = try need(decoded, "Could not decode published TeX vector")
        let ink = NSColor(srgbRed: 0.31, green: 0.11, blue: 0.54, alpha: 1)
        let fullScale: CGFloat = 1.8 * 72.27 / 72
        let native = math.attachment(spec, color: ink)
        let glyph = try need(native.image, "Missing native attachment")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 60))
        text.layoutManager?.usesFontLeading = false
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 10, height: 9)
        text.textStorage?.append(NSAttributedString(string: "Same baseline  ", attributes: [.font: AIReadingTypography.body]))
        let group = AIFormulaGroup(spec, source: "$" + spec.source + "$", wraps: true)
        let inline = math.attributedFormula(group, color: ink, attributes: [.font: AIReadingTypography.body])
        text.textStorage?.append(inline)
        text.textStorage?.append(NSAttributedString(string: "  After", attributes: [.font: AIReadingTypography.body]))
        let count = inline.attribute(.texeedFormulaGroup, at: 0, effectiveRange: nil) != nil ? inline.length : 0
        guard group.isResolved && count > 1 else { throw Failure(errorDescription: "The actual inline formula did not generate break slices") }

        let displaySpec = input[1].specification
        let resolvedDisplay = await withCheckedContinuation { continuation in
            math.preview(displaySpec) { continuation.resume(returning: $0) }
        }
        _ = try need(resolvedDisplay, "Could not load display formula")
        #if LEGACY_FORMULA_LINK
        let row = AIFormulaGroup.DisplayRow(numberWidth: 22, linkWidth: 0)
        #else
        let row = AIFormulaGroup.DisplayRow(numberWidth: 22)
        #endif
        let displayGroup = AIFormulaGroup(displaySpec, source: "$$" + displaySpec.source + "$$",
                                          wraps: false, displayRow: row)
        let fullDisplay = math.attributedFormula(displayGroup, color: ink, attributes: [.font: AIReadingTypography.body])
        let display = try need(fullDisplay.attribute(.attachment, at: 0, effectiveRange: nil) as? AIReadingDisplayFormulaAttachment,
                               "No native display attachment")
        let scroll = AIReadingFormulaScrollView(display)
        scroll.place(in: NSRect(x: 0, y: 75, width: 320, height: display.bounds.height + AIReadingDisplayFormulaAttachment.scrollBarHeight))
        let imageView = NSImageView(frame: NSRect(x: 0, y: 150, width: 300, height: 50))
        imageView.image = glyph
        imageView.imageScaling = .scaleProportionallyDown

        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 230))
        host.addSubview(text)
        host.addSubview(scroll)
        host.addSubview(imageView)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: (NSScreen.screens.map { $0.frame.minX }.min() ?? 0) - 5000, y: 40))
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(25))

        func pdf(_ name: String, image: NSImage, zoom: CGFloat = 4) throws {
            var media = NSRect(origin: .zero, size: NSSize(width: image.size.width * zoom, height: image.size.height * zoom))
            let c = try need(CGContext(output.appendingPathComponent(name + ".pdf") as CFURL, mediaBox: &media, nil),
                             "PDF draw context")
            c.beginPDFPage(nil)
            c.scaleBy(x: zoom, y: zoom)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            c.endPDFPage()
            c.closePDF()
        }
        func paint(_ view: NSView, _ name: String, in rect: NSRect? = nil) throws {
            let region = rect ?? view.bounds
            // Populate any native screen-size caches before recording the PDF drawing commands.
            if let low = view.bitmapImageRepForCachingDisplay(in: region) {
                view.cacheDisplay(in: region, to: low)
                try low.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + "-native.png"))
            }
            try view.dataWithPDF(inside: region).write(to: output.appendingPathComponent(name + ".pdf"))
        }
        if CommandLine.arguments.contains("--retention") {
            func heap() -> Int {
                var usage = malloc_statistics_t()
                malloc_zone_statistics(nil, &usage)
                return Int(usage.size_in_use)
            }
            let buffer = try need(text.bitmapImageRepForCachingDisplay(in: text.bounds), "Missing framebuffer")
            for _ in 0..<4 { text.cacheDisplay(in: text.bounds, to: buffer) }
            try await Task.sleep(for: .milliseconds(120))
            let base = heap()
            var samples: [[String: Int]] = []
            samples.reserveCapacity(61)
            for i in 0..<60 {
                let start = heap()
                autoreleasepool { text.cacheDisplay(in: text.bounds, to: buffer) }
                let drawing = heap()
                try await Task.sleep(for: .milliseconds(5))
                let idle = heap()
                samples.append(["sample": i, "before": start - base, "drawn": drawing - base, "idle": idle - base])
            }
            try await Task.sleep(for: .milliseconds(250))
            let raw = try JSONSerialization.data(withJSONObject: ["samples": samples, "idle250ms": heap() - base],
                                                 options: [.sortedKeys])
            print(String(decoding: raw, as: UTF8.self))
            return
        }
        if CommandLine.arguments.contains("--measure") {
            let visibleControls: Int = {
                @MainActor func count(_ view: NSView) -> Int {
                    guard !view.isHiddenOrHasHiddenAncestor, !view.bounds.isEmpty else { return 0 }
                    return 1 + view.subviews.reduce(0) { $0 + count($1) }
                }
                return count(host)
            }()
            func heap() -> Int {
                var usage = malloc_statistics_t()
                malloc_zone_statistics(nil, &usage)
                return Int(usage.size_in_use)
            }
            var statistics: [String: [[String: Any]]] = [:]
            for (key, view) in [("inline", text as NSView), ("displayScroll", scroll as NSView), ("reference", imageView as NSView)] {
                let outputRep = try need(view.bitmapImageRepForCachingDisplay(in: view.bounds), "Missing 2x framebuffer")
                let warm = CommandLine.arguments.contains("--full-warmup") ? 24 : 1
                for _ in 0..<warm { autoreleasepool { view.cacheDisplay(in: view.bounds, to: outputRep) } }
                if warm > 1 { try await Task.sleep(for: .milliseconds(35)) }
                var rows: [[String: Any]] = []
                for i in 0..<7 {
                    let initial = heap()
                    let start = DispatchTime.now().uptimeNanoseconds
                    autoreleasepool {
                        if key == "displayScroll" {
                            scroll.contentView.scroll(to: NSPoint(x: i.isMultiple(of: 2) ? 75.25 : 130.5, y: 0))
                            scroll.reflectScrolledClipView(scroll.contentView)
                        }
                        view.layoutSubtreeIfNeeded()
                        view.cacheDisplay(in: view.bounds, to: outputRep)
                    }
                    let dispatch = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    for _ in 0..<2 {
                        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                        view.layoutSubtreeIfNeeded()
                    }
                    let layout = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    let after = heap()
                    rows.append(["dispatchMs": dispatch, "settledMs": layout, "liveBytes": after - initial,
                                 "visibleControls": visibleControls, "bufferScale": outputRep.pixelsWide / Int(view.bounds.width)])
                }
                statistics[key] = rows
            }
            let raw = try JSONSerialization.data(withJSONObject: statistics, options: [.sortedKeys])
            print(String(decoding: raw, as: UTF8.self))
            return
        }
        try paint(text, "inline-textkit")
        try paint(imageView, "equation-image-view")
        scroll.contentView.scroll(to: NSPoint(x: 75.25, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        let inner = try need(scroll.documentView, "The horizontal display document was not mounted")
        let scrolledInk = NSRect(x: scroll.contentView.bounds.minX, y: 0, width: scroll.contentSize.width, height: inner.bounds.height)
        try paint(inner, "display-scrolled", in: scrolledInk)
        try pdf("inline-zoom4", image: glyph)
        try pdf("inline-zoom8", image: glyph, zoom: 8)
        let otherInk = NSColor(srgbRed: 0.86, green: 0.94, blue: 0.98, alpha: 1)
        try pdf("inline-alternate-theme", image: try need(math.attachment(spec, color: otherInk).image, "Missing alternate ink"))
        try pdf("inline-theme-restored", image: try need(math.attachment(spec, color: ink).image, "Missing restored theme"))
        let displayImage = try need((inner as? NSImageView)?.image ?? display.image, "Missing display artwork")
        try pdf("display-zoom4", image: displayImage)
        let result: [String: Any] = [
            "inlineSVGWidth": input[0].width, "expectedScale": fullScale,
            "inline": [glyph.size.width, glyph.size.height], "inlineBreakUnits": count,
            "display": [display.bounds.width, display.bounds.height],
            "scroll": [scroll.contentView.bounds.minX, scroll.contentSize.width],
            "cacheMode": glyph.cacheMode.rawValue,
            "backingScale": window.backingScaleFactor,
            "sameForeground": before == NSWorkspace.shared.frontmostApplication?.processIdentifier
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("geometry.json"))
    }
}
