import AppKit
import PDFKit

struct PDFPrintViewport {
    let pageIndex: Int
    let visiblePageRect: CGRect?
}

struct PDFPrintSource: Sendable {
    let data: Data
    let title: String
    let sizes: [CGSize]
    let readingPage: Int
    let visibleRegion: CGRect?
    let originalURL: URL?
    var fileName: String { originalURL?.lastPathComponent ?? title }

    init(data: Data, title: String, readingPage: Int, visiblePageRect: CGRect?, originalURL: URL? = nil) throws {
        let document = try Self.load(data)
        let sizes = (0..<document.pageCount).map { index in
            document.page(at: index).flatMap(\.pageRef).map(Self.orientedSize) ?? .zero
        }
        guard sizes.allSatisfy({ $0.width.isFinite && $0.height.isFinite && $0.width >= 1 && $0.height >= 1 }) else {
            throw PDFPrintIssue(message: "PDF 中有无法读取尺寸的页面。")
        }
        self.data = data
        self.title = title
        self.originalURL = originalURL
        self.sizes = sizes
        self.readingPage = min(max(0, readingPage), sizes.count - 1)
        if let visiblePageRect, !visiblePageRect.isNull,
           let page = document.page(at: self.readingPage)?.pageRef {
            let size = sizes[self.readingPage]
            let pageBounds = CGRect(origin: .zero, size: size)
            let orient = page.getDrawingTransform(.cropBox, rect: pageBounds, rotate: 0, preserveAspectRatio: false)
            let region = visiblePageRect.applying(orient).intersection(pageBounds)
            self.visibleRegion = region.isNull || region.isEmpty ? nil : region.flipped(in: size.height)
        } else {
            self.visibleRegion = nil
        }
    }

    fileprivate static func load(_ data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            throw PDFPrintIssue(message: "无法打开用于打印的 PDF 快照。")
        }
        guard document.allowsPrinting else { throw PDFPrintIssue(message: "此 PDF 禁止打印。") }
        return document
    }

    private static func orientedSize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).standardized
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }
}

enum PDFPrintDocument {
    static func preview(source: PDFPrintSource, face: PDFPrintFace, options: PDFPrintOptions, dpi: Int = 110) throws -> CGImage {
        let document = try PDFPrintSource.load(source.data)
        return try render(face: face, source: source, document: document, options: options, dpi: dpi)
    }

    static func write(source: PDFPrintSource, faces: [PDFPrintFace], options: PDFPrintOptions, to destination: URL) throws {
        if let original = source.originalURL, sameFile(original, destination) {
            throw PDFPrintIssue(message: "请选择其他文件名，排版后的 PDF 不能覆盖原稿。")
        }
        guard let first = faces.first else { throw PDFPrintIssue(message: "没有可导出的打印面。") }
        let document = try PDFPrintSource.load(source.data)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".texeed-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var mediaBox = CGRect(origin: .zero, size: first.layout.paper)
        let metadata = [kCGPDFContextTitle as String: source.title] as CFDictionary
        guard let output = CGContext(temporary as CFURL, mediaBox: &mediaBox, metadata) else {
            throw PDFPrintIssue(message: "无法创建排版后的 PDF。")
        }
        func compose() throws {
            defer { output.closePDF() }
            for face in faces {
                try Task.checkCancellation()
                try autoreleasepool {
                    let image = try render(face: face, source: source, document: document, options: options, dpi: options.dpi)
                    var box = CGRect(origin: .zero, size: face.layout.paper)
                    let boxBytes = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                    let attributes = [kCGPDFContextMediaBox as String: boxBytes] as CFDictionary
                    output.beginPDFPage(attributes)
                    output.interpolationQuality = .high
                    output.draw(image, in: box)
                    output.endPDFPage()
                }
            }
        }
        try compose()
        try Task.checkCancellation()
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
    }

    private static func sameFile(_ original: URL, _ candidate: URL) -> Bool {
        if original.standardizedFileURL.resolvingSymlinksInPath() == candidate.standardizedFileURL.resolvingSymlinksInPath() { return true }
        if let originalID = (try? original.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier) as? NSObject,
           let otherID = (try? candidate.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier) as? NSObject {
            return originalID.isEqual(otherID)
        }
        return false
    }

    private static func render(face: PDFPrintFace, source: PDFPrintSource, document: PDFDocument,
                               options: PDFPrintOptions, dpi: Int) throws -> CGImage {
        let paper = face.layout.paper
        let pixels = dpi <= 120 ? 4.0 * 1024 * 1024 : 32.0 * 1024 * 1024
        let scale = min(Double(dpi) / 72, sqrt(pixels / (paper.width * paper.height)), 10_000 / max(paper.width, paper.height))
        let width = max(1, Int(floor(paper.width * scale)))
        let height = max(1, Int(floor(paper.height * scale)))
        let gray = options.color != .color
        let colorSpace = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let alpha = gray ? CGImageAlphaInfo.none : CGImageAlphaInfo.noneSkipLast
        guard let image = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha.rawValue) else {
            throw PDFPrintIssue(message: "无法为这一打印面分配图像空间。")
        }
        image.scaleBy(x: CGFloat(width) / paper.width, y: CGFloat(height) / paper.height)
        try draw(face: face, source: source, document: document, options: options, in: image)
        guard let rendered = image.makeImage() else { throw PDFPrintIssue(message: "无法生成这一打印面的图像。") }
        return rendered
    }

    private static func draw(face: PDFPrintFace, source: PDFPrintSource, document: PDFDocument,
                             options: PDFPrintOptions, in context: CGContext) throws {
        let paper = face.layout.paper
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: paper))
        context.saveGState()
        defer { context.restoreGState() }
        if face.rotate180 {
            context.translateBy(x: paper.width, y: paper.height)
            context.scaleBy(x: -1, y: -1)
        }
        for item in face.items {
            try Task.checkCancellation()
            guard let page = document.page(at: item.page), let reference = page.pageRef else {
                throw PDFPrintIssue(message: "无法读取第 \(item.page + 1) 页。")
            }
            let bounds = item.target.intersection(item.clip)
            guard !bounds.isNull, !bounds.isEmpty else { continue }
            let target = item.target.flipped(in: paper.height)
            let pageSize = source.sizes[item.page]
            let sourceRegion = item.source.flipped(in: pageSize.height)
            context.saveGState()
            context.clip(to: bounds.flipped(in: paper.height))
            context.saveGState()
            context.translateBy(x: target.minX, y: target.minY)
            context.scaleBy(x: target.width / sourceRegion.width, y: target.height / sourceRegion.height)
            context.translateBy(x: -sourceRegion.minX, y: -sourceRegion.minY)
            let orient = reference.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pageSize), rotate: 0, preserveAspectRatio: false)
            context.concatenate(orient)
            if options.content != .annotations { context.drawPDFPage(reference) }
            if options.content != .document {
                for annotation in page.annotations where annotation.shouldPrint {
                    annotation.draw(with: .cropBox, in: context)
                }
            }
            context.restoreGState()
            if item.border {
                context.setStrokeColor(gray: 0, alpha: 1)
                context.setLineWidth(0.375)
                context.stroke(target.insetBy(dx: 0.1875, dy: 0.1875))
            }
            context.restoreGState()
        }
        // Poster guides are added to the sheet after converting its contents to black and white.
        if options.color == .monochrome, let bytes = context.data?.assumingMemoryBound(to: UInt8.self) {
            let width = context.width
            let stride = context.bytesPerRow
            for row in 0..<context.height {
                if row % 128 == 0 { try Task.checkCancellation() }
                let start = bytes.advanced(by: row * stride)
                for index in 0..<width { start[index] = start[index] >= 128 ? 255 : 0 }
            }
        }
        if face.cutMarks {
            let guide = face.layout.printable.flipped(in: paper.height)
            let overlap = PDFPrintPlan.points(options.overlapMm)
            context.setStrokeColor(gray: 0.5, alpha: 1)
            context.setLineWidth(0.375)
            context.setLineDash(phase: 0, lengths: [3, 2])
            context.stroke(guide)
            context.move(to: CGPoint(x: guide.maxX - overlap, y: guide.minY))
            context.addLine(to: CGPoint(x: guide.maxX - overlap, y: guide.maxY))
            context.move(to: CGPoint(x: guide.minX, y: guide.minY + overlap))
            context.addLine(to: CGPoint(x: guide.maxX, y: guide.minY + overlap))
            context.strokePath()
        }
    }
}

private extension CGRect {
    func flipped(in height: CGFloat) -> CGRect {
        CGRect(x: minX, y: height - maxY, width: width, height: self.height)
    }
}
