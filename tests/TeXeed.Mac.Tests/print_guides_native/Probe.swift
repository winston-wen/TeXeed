import AppKit
import CryptoKit
import Darwin

private struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Timing: Encodable {
    let milliseconds: Double
    let netLiveMallocBytes: Int
}

private struct Snapshot {
    let on: [UInt8]
    let off: [UInt8]

    var marksOnWhite: Int {
        zip(on, off).lazy.filter { $0 < 255 && $1 == 255 }.count
    }

    var withoutGuidesSHA256: String {
        SHA256.hash(data: Data(off)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct ColorCase {
    let preview: Snapshot
    let export: Snapshot
    let timings: [String: Timing]
}

private struct Comparison: Encodable {
    let grayGuidePixelsOnCommonWhite: Int
    let monochromeGuidePixelsOnCommonWhite: Int
    let monochromePixelsAtGrayGuide: Int
}

@main struct Probe {
    static func main() throws {
        let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let before = CommandLine.arguments.contains("--before")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try PDFPrintSource(data: Data(contentsOf: sourceURL), title: "Three color pages",
                                        readingPage: 0, visiblePageRect: nil, originalURL: sourceURL)
        var settings = PDFPrintOptions()
        settings.mode = .poster
        settings.posterScale = 180
        settings.overlapMm = 5
        settings.cutMarks = true
        settings.dpi = 150
        let plans = try PDFPrintPlan.build(sizes: source.sizes, pages: [0], options: settings, visibleRegion: nil)
        guard plans.count == 4 else { throw Failure("Expected four poster faces for page 1") }
        let open = plans[0]
        var closed = open
        closed.cutMarks = false
        var cases: [String: ColorCase] = [:]
        for (color, label) in [(PDFPrintColor.color, "color"), (.gray, "gray"), (.monochrome, "monochrome")] {
            settings.color = color
            let (previewOn, previewTime) = try measure { try PDFPrintDocument.preview(source: source, face: open, options: settings) }
            let previewOff = try PDFPrintDocument.preview(source: source, face: closed, options: settings)
            let onPath = folder.appendingPathComponent(label + "-on.pdf")
            let offPath = folder.appendingPathComponent(label + "-off.pdf")
            let (_, exportTime) = try measure { try PDFPrintDocument.write(source: source, faces: [open], options: settings, to: onPath) }
            try PDFPrintDocument.write(source: source, faces: [closed], options: settings, to: offPath)
            cases[label] = ColorCase(
                preview: Snapshot(on: try pixels(previewOn), off: try pixels(previewOff)),
                export: Snapshot(on: try exportedPixels(onPath), off: try exportedPixels(offPath)),
                timings: ["preview": previewTime, "export": exportTime]
            )
        }
        guard let color = cases["color"], let gray = cases["gray"], let mono = cases["monochrome"] else {
            throw Failure("Missing poster color cases")
        }
        guard color.preview.marksOnWhite > 0, color.export.marksOnWhite > 0,
              gray.preview.marksOnWhite > 0, gray.export.marksOnWhite > 0,
              mono.preview.off.allSatisfy({ $0 == 0 || $0 == 255 }) else {
            throw Failure("The control modes did not keep the expected guides and black-and-white source")
        }
        let preview = compare(gray: gray.preview, mono: mono.preview)
        let export = compare(gray: gray.export, mono: mono.export)
        if before {
            guard mono.preview.on == mono.preview.off, mono.export.on == mono.export.off else {
                throw Failure("The baseline did not reproduce its missing guides")
            }
        } else {
            guard preview.grayGuidePixelsOnCommonWhite > 0,
                  preview.grayGuidePixelsOnCommonWhite == preview.monochromeGuidePixelsOnCommonWhite,
                  preview.monochromeGuidePixelsOnCommonWhite == preview.monochromePixelsAtGrayGuide,
                  export.grayGuidePixelsOnCommonWhite > 0,
                  export.monochromePixelsAtGrayGuide * 100 >= export.grayGuidePixelsOnCommonWhite * 95,
                  export.monochromePixelsAtGrayGuide * 100 >= export.monochromeGuidePixelsOnCommonWhite * 95 else {
                throw Failure("The black-and-white guides do not match the grayscale coordinates")
            }
        }
        struct Result: Encodable {
            let previewsOnWhite: [String: Int]
            let exportsOnWhite: [String: Int]
            let previewsWithoutGuidesSHA256: [String: String]
            let exportsWithoutGuidesSHA256: [String: String]
            let previewCoordinates: Comparison
            let exportCoordinates: Comparison
            let timings: [String: [String: Timing]]
        }
        let result = Result(
            previewsOnWhite: cases.mapValues { $0.preview.marksOnWhite },
            exportsOnWhite: cases.mapValues { $0.export.marksOnWhite },
            previewsWithoutGuidesSHA256: cases.mapValues { $0.preview.withoutGuidesSHA256 },
            exportsWithoutGuidesSHA256: cases.mapValues { $0.export.withoutGuidesSHA256 },
            previewCoordinates: preview,
            exportCoordinates: export,
            timings: cases.mapValues(\.timings)
        )
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    }

    private static func compare(gray: Snapshot, mono: Snapshot) -> Comparison {
        var grayCount = 0
        var monoCount = 0
        var overlap = 0
        for index in gray.on.indices where gray.off[index] == 255 && mono.off[index] == 255 {
            let isGrayGuide = gray.on[index] < 255
            let isMonoGuide = mono.on[index] < 255
            if isGrayGuide { grayCount += 1 }
            if isMonoGuide { monoCount += 1 }
            if isGrayGuide && isMonoGuide { overlap += 1 }
        }
        return Comparison(grayGuidePixelsOnCommonWhite: grayCount, monochromeGuidePixelsOnCommonWhite: monoCount,
                          monochromePixelsAtGrayGuide: overlap)
    }

    private static func exportedPixels(_ url: URL) throws -> [UInt8] {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages == 1,
              let page = document.page(at: 1) else { throw Failure("Could not open the exported poster face") }
        let size = page.getBoxRect(.mediaBox)
        guard abs(size.width - 595.28) < 0.1, abs(size.height - 841.89) < 0.1 else {
            throw Failure("The export changed the A4 page box")
        }
        return try pixels(width: 992, height: 1403) { context, box in
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: box, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
        }
    }

    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        try pixels(width: image.width, height: image.height) { $0.draw(image, in: $1) }
    }

    private static func pixels(width: Int, height: Int, draw: (CGContext, CGRect) -> Void) throws -> [UInt8] {
        guard let buffer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = buffer.data else { throw Failure("Could not allocate a grayscale sample") }
        let box = CGRect(x: 0, y: 0, width: width, height: height)
        buffer.setFillColor(gray: 1, alpha: 1)
        buffer.fill(box)
        draw(buffer, box)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    private static func measure<T>(_ operation: () throws -> T) rethrows -> (T, Timing) {
        func bytesInUse() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return stats.size_in_use
        }
        let bytes = bytesInUse()
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try operation()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return (value, Timing(milliseconds: elapsed, netLiveMallocBytes: bytesInUse() - bytes))
    }
}
