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

private struct SourcePixels: Encodable {
    let bounds: [Int]
    let interiorGray: UInt8
    let darkPixels: Int
}

private struct Snapshot {
    let on: [UInt8]
    let off: [UInt8]

    func sourcePixels(width: Int, maximumGray: UInt8) -> SourcePixels {
        let height = off.count / width
        var minX = width, minY = height, maxX = -1, maxY = -1, count = 0
        for (index, gray) in off.enumerated() where gray <= maximumGray {
            let x = index % width, y = index / width
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
            count += 1
        }
        guard count > 0 else { return SourcePixels(bounds: [], interiorGray: 255, darkPixels: 0) }
        let center = ((minY + maxY) / 2) * width + (minX + maxX) / 2
        return SourcePixels(bounds: [minX, minY, maxX, maxY], interiorGray: off[center], darkPixels: count)
    }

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
        var previewContent: [String: SourcePixels] = [:]
        var exportContent: [String: SourcePixels] = [:]
        for (color, label) in [(PDFPrintColor.color, "color"), (.gray, "gray"), (.monochrome, "monochrome")] {
            settings.color = color
            let (previewOn, previewTime) = try measure { try PDFPrintDocument.preview(source: source, face: open, options: settings) }
            let previewOff = try PDFPrintDocument.preview(source: source, face: closed, options: settings)
            let onPath = folder.appendingPathComponent(label + "-on.pdf")
            let offPath = folder.appendingPathComponent(label + "-off.pdf")
            let (_, exportTime) = try measure { try PDFPrintDocument.write(source: source, faces: [open], options: settings, to: onPath) }
            try PDFPrintDocument.write(source: source, faces: [closed], options: settings, to: offPath)
            let preview = Snapshot(on: try pixels(previewOn), off: try pixels(previewOff))
            let export = Snapshot(on: try exportedPixels(onPath), off: try exportedPixels(offPath))
            cases[label] = ColorCase(preview: preview, export: export,
                                    timings: ["preview": previewTime, "export": exportTime])
            // A half-tone edge may be a solid pixel in vector output and covered fractionally
            // in the historical raster. Measure black-and-white ink at the binary midpoint.
            let ink: UInt8 = color == .monochrome ? 127 : 224
            previewContent[label] = preview.sourcePixels(width: printPreviewPixelTestSize(previewOff, dpi: 110).width,
                                                         maximumGray: ink)
            exportContent[label] = export.sourcePixels(width: exportPixelWidth, maximumGray: ink)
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
            let artworkBackend: String
            let previewContent: [String: SourcePixels]
            let exportContent: [String: SourcePixels]
            let previewsOnWhite: [String: Int]
            let exportsOnWhite: [String: Int]
            let previewsWithoutGuidesSHA256: [String: String]
            let exportsWithoutGuidesSHA256: [String: String]
            let previewCoordinates: Comparison
            let exportCoordinates: Comparison
            let timings: [String: [String: Timing]]
        }
        #if TEXEED_VECTOR_PRINT_PROBE
        let artworkBackend = "vector"
        #else
        let artworkBackend = "raster"
        #endif
        let result = Result(
            artworkBackend: artworkBackend,
            previewContent: previewContent,
            exportContent: exportContent,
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

    private static let exportPixelWidth = 992

    private static func exportedPixels(_ url: URL) throws -> [UInt8] {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages == 1,
              let page = document.page(at: 1) else { throw Failure("Could not open the exported poster face") }
        let paper = page.getBoxRect(.mediaBox)
        guard paper.origin == .zero, page.rotationAngle == 0,
              abs(paper.width - 595.28) < 0.1, abs(paper.height - 841.89) < 0.1 else {
            throw Failure("The export changed the unrotated A4 page box")
        }
        return try pixels(width: exportPixelWidth, height: 1403) { context, box in
            // Sample the whole zero-origin A4 face. getDrawingTransform may
            // center the unscaled page in a larger rectangle instead.
            context.scaleBy(x: box.width / paper.width, y: box.height / paper.height)
            context.drawPDFPage(page)
        }
    }

    private static func pixels(_ image: PrintPreviewTestArtwork) throws -> [UInt8] {
        let (width, height) = printPreviewPixelTestSize(image, dpi: 110)
        return try pixels(width: width, height: height) { drawPrintPreviewForPixelTest(image, in: $1, to: $0) }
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
