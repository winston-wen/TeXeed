import AppKit
import CoreText

private enum ProbeIssue: Error { case failed(String) }

private func need<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw ProbeIssue.failed(message) }
    return value
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw ProbeIssue.failed(message) }
}

private func liveBytes() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

private struct Measurement: Codable {
    let milliseconds: Double
    let liveBytes: Int
}

private func measure<T>(_ body: () throws -> T) rethrows -> (T, Measurement) {
    let bytes = liveBytes()
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try autoreleasepool(invoking: body)
    let end = DispatchTime.now().uptimeNanoseconds
    return (value, Measurement(milliseconds: Double(end - start) / 1_000_000, liveBytes: liveBytes() - bytes))
}

private let size = CGSize(width: 480, height: 288)

private let coordinates = [
    [40, 30], [100, 30], [160, 30], [220, 30], [280, 30], [340, 30], [400, 30], [460, 30],
    [70, 95], [110, 95], [150, 95], [220, 95], [250, 95], [300, 95], [320, 95], [430, 95],
]

@main private enum Probe {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = directory.deletingLastPathComponent().appendingPathComponent("fixture.pdf")
        if CommandLine.arguments.contains("--fixture") {
            try makeFixture(to: fixture)
            return
        }
        let source = try PDFPrintSource(data: Data(contentsOf: fixture), title: "Vector print fixture", readingPage: 0,
                                        visiblePageRect: nil, originalURL: fixture)
        let box = CGRect(origin: .zero, size: size)
        let layout = PDFPrintLayout(paper: size, printable: box.insetBy(dx: 12, dy: 12))
        func placement(page: Int) -> PDFPrintPlacement {
            PDFPrintPlacement(page: page, source: box, target: box, clip: box, border: false)
        }
        let face = PDFPrintFace(layout: layout, items: [placement(page: 0)])
        let sourceImage = PDFPrintFace(layout: layout, items: [placement(page: 1)], rotate180: true)
        let cropPlacement = PDFPrintPlacement(page: 0, source: CGRect(x: 40, y: 23, width: 399, height: 220),
            target: box, clip: layout.printable, border: true)
        let crop = PDFPrintFace(layout: layout, items: [cropPlacement], cutMarks: true, rotate180: true)

        var report: [String: [String: Measurement]] = [:]
        for (label, color) in [("color", PDFPrintColor.color), ("gray", .gray), ("mono", .monochrome)] {
            var options = PDFPrintOptions()
            options.color = color
            let target = directory.appendingPathComponent("\(label)-export.pdf")
            let preview = directory.appendingPathComponent("\(label)-preview.pdf")
            let (artwork, previewGeneration) = try measure { try PDFPrintDocument.preview(source: source, face: face, options: options) }
            let (_, previewReplay) = try measure {
                #if VECTOR_PRINT_ARTWORK
                try check(artwork.size == size, "The preview must use PDF points")
                try writePreview(to: preview) { context, bounds in artwork.draw(in: bounds, to: context) }
                #else
                try writePreview(to: preview) { context, bounds in context.draw(artwork, in: bounds) }
                #endif
            }
            let (_, export) = try measure {
                try PDFPrintDocument.write(source: source, faces: [face, sourceImage, crop], options: options, to: target)
            }
            report[label] = ["previewGeneration": previewGeneration, "previewReplayPDF": previewReplay, "exportThreeFaces": export]
            if CommandLine.arguments.contains("--colors") {
                let samples = try nativeColors(pdf: target, page: 1)
                let previewSamples = try nativeColors(pdf: preview, page: 1)
                try JSONEncoder().encode(["preview": previewSamples, "export": samples])
                    .write(to: directory.appendingPathComponent("\(label)-samples.json"))
            }
        }
        print(String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
    }

    private static func writePreview(to url: URL, draw: (CGContext, CGRect) -> Void) throws {
        // Reuse the actual preview's drawing API in a recording at four times the paper size.
        var box = CGRect(origin: .zero, size: CGSize(width: size.width * 4, height: size.height * 4))
        let out = try need(CGContext(url as CFURL, mediaBox: &box, nil), "Could not record the print preview")
        out.beginPDFPage(nil)
        draw(out, box)
        out.endPDFPage(); out.closePDF()
    }

    private static func nativeColors(pdf url: URL, page: Int) throws -> [[UInt8]] {
        let document = try need(CGPDFDocument(url as CFURL), "Could not open native samples")
        let page = try need(document.page(at: page), "Missing sample page")
        let w = Int(size.width)
        let h = Int(size.height)
        let sRGB = try need(CGColorSpace(name: CGColorSpace.sRGB), "Missing sRGB")
        let context = try need(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "No sample context")
        context.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: false))
        context.drawPDFPage(page)
        let p = try need(context.data, "Missing sample bytes").assumingMemoryBound(to: UInt8.self)
        return coordinates.map { point in
            let offset = (h - 1 - point[1]) * context.bytesPerRow + point[0] * 4
            return [p[offset], p[offset + 1], p[offset + 2]]
        }
    }

    private static func makeFixture(to url: URL) throws {
        var box = CGRect(origin: .zero, size: size)
        let out = try need(CGContext(url as CFURL, mediaBox: &box, nil), "Could not create PDF fixture")
        for second in [false, true] {
            out.beginPDFPage(nil)
            out.setFillColor(gray: 1, alpha: 1)
            out.fill(box)
            for (i, gray) in [0.0, 0.25, 126.0 / 255, 127.0 / 255, 128.0 / 255, 129.0 / 255, 0.75, 1.0].enumerated() {
                out.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
                out.fill(CGRect(x: 20 + i * 60, y: 15, width: 40, height: 35))
            }
            for (x, rgb) in [(50, [1.0, 0, 0]), (90, [0, 1, 0]), (130, [0, 0, 1]), (200, [0.3, 0.5, 0.7])] {
                out.setFillColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
                out.fill(CGRect(x: x, y: 75, width: 38, height: 38))
            }
            out.setFillColor(red: 0.10, green: 0.35, blue: 0.50, alpha: 0.4)
            out.fill(CGRect(x: 224, y: 82, width: 46, height: 26))
            out.setFillColor(red: 0.10, green: 0.35, blue: 0.50, alpha: 0.8)
            out.fill(CGRect(x: 286, y: 82, width: 25, height: 26))
            out.setFillColor(red: 0.10, green: 0.35, blue: 0.50, alpha: 0.2)
            out.fill(CGRect(x: 314, y: 82, width: 23, height: 26))
            out.setStrokeColor(red: 0.05, green: 0.25, blue: 0.65, alpha: 1)
            out.setLineWidth(1.5)
            out.move(to: CGPoint(x: 26, y: 242))
            out.addCurve(to: CGPoint(x: 451, y: 244), control1: CGPoint(x: 150, y: 281), control2: CGPoint(x: 308, y: 186))
            out.strokePath()
            let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
            let attrs = [kCTFontAttributeName as String: font, kCTForegroundColorAttributeName as String: CGColor(gray: 0.1, alpha: 1)] as [String: Any]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: second ? "SOURCE IMAGE" : "SELECTABLE VECTOR TEXT",
                                                                            attributes: attrs.mapKeys))
            out.textPosition = CGPoint(x: 55, y: 158)
            CTLineDraw(line, out)
            if second {
                let bytes = Data([255, 192, 0, 255, 64, 0, 192, 255, 70, 180, 220, 255, 245, 80, 120, 255])
                let provider = try need(CGDataProvider(data: bytes as CFData), "Source image provider")
                let image = try need(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent), "Source image")
                out.draw(image, in: CGRect(x: 380, y: 155, width: 65, height: 49))
            }
            out.endPDFPage()
        }
        out.closePDF()
    }
}

private extension Dictionary where Key == String, Value == Any {
    var mapKeys: [NSAttributedString.Key: Any] {
        Dictionary<NSAttributedString.Key, Any>(uniqueKeysWithValues: map { (NSAttributedString.Key($0.key), $0.value) })
    }
}
