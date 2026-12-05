import AppKit
import Darwin
import PDFKit

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main
private enum Probe {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        #if PRINT_DUPLEX_CANDIDATE
        if args.first == "--capabilities" {
            let capabilities = Dictionary(uniqueKeysWithValues: args.dropFirst().map { name in
                (name, PDFPrintDevice.automaticDuplexModes(queueID: name).map(\.rawValue))
            })
            do { print(String(decoding: try JSONEncoder().encode(capabilities), as: UTF8.self)) }
            catch { fputs("\(error)\n", stderr); exit(1) }
            return
        }
        #endif
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                if args.first == "--fixture" {
                    try writeFixture(to: URL(fileURLWithPath: args[1]))
                } else {
                    try await run(sourceURL: URL(fileURLWithPath: args[0]), outputURL: URL(fileURLWithPath: args[1]),
                                  baseline: args.contains("--baseline"))
                }
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func writeFixture(to url: URL) throws {
        let sizes = [CGSize(width: 612, height: 792), CGSize(width: 792, height: 612), CGSize(width: 288, height: 432)]
        var first = CGRect(origin: .zero, size: sizes[0])
        let output = try unwrap(CGContext(url as CFURL, mediaBox: &first, nil), "Could not create PDF fixture")
        for (index, size) in sizes.enumerated() {
            var box = CGRect(origin: .zero, size: size)
            let bytes = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            output.beginPDFPage([kCGPDFContextMediaBox as String: bytes] as CFDictionary)
            let fill: [CGFloat] = [0.15, 0.4, 0.7]
            output.setFillColor(red: fill[index], green: fill[(index + 1) % 3], blue: fill[(index + 2) % 3], alpha: 1)
            output.fill(box.insetBy(dx: 48, dy: 48))
            output.endPDFPage()
        }
        output.closePDF()
    }

    @MainActor private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views(in:))
    }

    @MainActor private static func value<T>(_ property: String, on object: Any) -> T? {
        Mirror(reflecting: object).children.first { $0.label == property }?.value as? T
    }

    private static func allocatedBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    @MainActor private static func waitForImage(in preview: NSView, replacing old: CGImage?) async throws {
        for _ in 0..<600 {
            if let image: CGImage = value("image", on: preview), image !== old { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        throw Failure("Timed out waiting for a new raster in the native preview")
    }

    @MainActor private static func run(sourceURL: URL, outputURL: URL, baseline: Bool) async throws {
        try require(NSPrinter.printerNames.isEmpty, "The printer-free fixture requires no configured printers")
        let source = try PDFPrintSource(data: Data(contentsOf: sourceURL), title: "三页打印", readingPage: 1,
                                        visiblePageRect: CGRect(x: 100, y: 100, width: 200, height: 120),
                                        originalURL: sourceURL)
        let openBytes = allocatedBytes()
        let openTime = DispatchTime.now().uptimeNanoseconds
        let controller = AdvancedPrintWindow(source: source)
        let window = try unwrap(controller.window, "No print window")
        let content = try unwrap(window.contentView, "No print controls")
        window.orderBack(nil)
        defer { window.close() }
        content.layoutSubtreeIfNeeded()
        let view = try unwrap(views(in: content).first { $0.accessibilityLabel() == "打印纸张预览" }, "No preview")
        try await waitForImage(in: view, replacing: nil)
        let openMS = elapsed(openTime)
        let openLiveBytes = allocatedBytes() - openBytes
        let controls = views(in: content).compactMap { $0 as? NSControl }
        let popup = try unwrap(controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("单面") },
                               "No duplex options")
        func button(_ title: String) throws -> NSButton {
            try unwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == title }, "Missing \(title)")
        }
        let reverse = try button("背面逆序")
        let rotate = try button("背面旋转 180°")
        let printButton = try button("打印")
        let export = try button("保存排版 PDF…")
        let longs = baseline ? "手动双面 · 长边" : "手动 · 长边"
        let shorts = baseline ? "手动双面 · 短边" : "手动 · 短边"
        let expectedModes = baseline ? ["单面", "自动双面 · 长边", "自动双面 · 短边", longs, shorts]
            : ["单面", longs, shorts]
        try require(popup.itemTitles == expectedModes, "Unexpected duplex choices: \(popup.itemTitles)")
        try require(!printButton.isEnabled && export.isEnabled, "Offline preview must permit PDF export only")
        try require(reverse.isHiddenOrHasHiddenAncestor && rotate.isHiddenOrHasHiddenAncestor,
                    "Manual switches should start hidden")

        func visibleControls() -> Int {
            content.layoutSubtreeIfNeeded()
            return controls.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        let openCount = visibleControls()

        func change(_ control: NSControl, choosing title: String? = nil) async throws -> [String: Double] {
            let beforeImage: CGImage? = value("image", on: view)
            let beforeBytes = allocatedBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            if let title { popup.selectItem(withTitle: title) }
            try require(control.sendAction(control.action, to: control.target), "Action did not reach the print window")
            try await waitForImage(in: view, replacing: beforeImage)
            let ms = elapsed(start)
            let bytes = allocatedBytes() - beforeBytes
            return ["rasterMilliseconds": ms, "netLiveMallocBytes": Double(bytes),
                    "visibleNativeControls": Double(visibleControls())]
        }

        let long = try await change(popup, choosing: longs)
        try require(!reverse.isHiddenOrHasHiddenAncestor && !rotate.isHiddenOrHasHiddenAncestor,
                    "The manual switches should be visible")
        try require((reverse.state == .on) == !baseline && rotate.state == .off, "Wrong long-edge defaults")
        let short = try await change(popup, choosing: shorts)
        try require((reverse.state == .on) == !baseline && (rotate.state == .on) == !baseline, "Wrong short-edge defaults")
        reverse.state = .off
        rotate.state = .off
        _ = try await change(reverse)
        try require(reverse.state == .off && rotate.state == .off, "Regular refresh replaced the overrides")
        _ = try await change(try button("刷新"))
        try require(reverse.state == .off && rotate.state == .off, "Explicit refresh replaced the overrides")
        let single = try await change(popup, choosing: "单面")
        try require(reverse.isHiddenOrHasHiddenAncestor && rotate.isHiddenOrHasHiddenAncestor,
                    "Single-sided return must hide manual switches")
        _ = try await change(popup, choosing: shorts)
        try require((reverse.state == .on) == !baseline && (rotate.state == .on) == !baseline, "Re-entering manual lost defaults")
        try require(export.isEnabled && !printButton.isEnabled, "Manual mode stopped offline export")
        let selectedOptions: PDFPrintOptions = try unwrap(value("options", on: controller), "No calculated options")
        let planned: [PDFPrintFace] = try unwrap(value("faces", on: controller), "No calculated print faces")
        try require(selectedOptions.duplex == .manualShortEdge, "Popup index changed the selected mode")
        let padded = try PDFPrintPlan.copies(of: planned, count: selectedOptions.copies, collate: selectedOptions.collate,
                                             duplex: selectedOptions.duplex != .single)
        try PDFPrintDocument.write(source: source, faces: padded, options: selectedOptions, to: outputURL)
        let document = try unwrap(PDFDocument(url: outputURL), "Could not reopen exported PDF")
        try require(planned.count == 3 && document.pageCount == 4, "Export lost native duplex padding")

        let payload: [String: Any] = [
            "open": ["rasterMilliseconds": openMS, "netLiveMallocBytes": openLiveBytes, "visibleNativeControls": openCount],
            "manualLong": long, "manualShort": short, "single": single,
            "choices": popup.itemTitles, "exportFaces": document.pageCount
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys), as: UTF8.self))
    }
}
