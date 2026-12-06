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
    static func preview(source: PDFPrintSource, face: PDFPrintFace, options: PDFPrintOptions) throws -> PDFPrintArtwork {
        let document = try PDFPrintSource.load(source.data)
        return PDFPrintArtwork(source: source, document: document, face: face, options: options)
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
                    var box = CGRect(origin: .zero, size: face.layout.paper)
                    let boxBytes = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                    let attributes = [kCGPDFContextMediaBox as String: boxBytes] as CFDictionary
                    output.beginPDFPage(attributes)
                    defer { output.endPDFPage() }
                    try draw(face: face, source: source, document: document, options: options, in: output)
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

    fileprivate static func draw(face: PDFPrintFace, source: PDFPrintSource, document: PDFDocument,
                             options: PDFPrintOptions, in context: CGContext) throws {
        let paper = face.layout.paper
        let box = CGRect(origin: .zero, size: paper)
        func placeContents() throws {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(box)
            context.saveGState()
            defer { context.restoreGState() }
            if face.rotate180 {
                context.translateBy(x: paper.width, y: paper.height)
                context.scaleBy(x: -1, y: -1)
            }
            try drawContents(face: face, source: source, document: document, options: options, in: context)
        }
        try placeContents()
        if options.color != .color {
            // A neutral Color blend keeps the paper's luminosity without flattening the PDF.
            blendPaper(box, gray: 0, mode: .color, in: context)
        }
        if options.color == .monochrome {
            // Burn the lower half to zero, then amplify the upper half.
            // Avoid white as the dodge operand: PDF renderers differ at 0/0.
            blendPaper(box, gray: 128.0 / 255, mode: .colorBurn, in: context)
            blendPaper(box, gray: 254.5 / 255, mode: .colorDodge, in: context)
        }
        // Poster guides are added after conversion and rotate with the imposition.
        if face.cutMarks {
            context.saveGState()
            defer { context.restoreGState() }
            if face.rotate180 {
                context.translateBy(x: paper.width, y: paper.height)
                context.scaleBy(x: -1, y: -1)
            }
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

    private static func blendPaper(_ paper: CGRect, gray: CGFloat, mode: CGBlendMode, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(mode)
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(paper)
    }

    private static func drawContents(face: PDFPrintFace, source: PDFPrintSource, document: PDFDocument,
                                     options: PDFPrintOptions, in context: CGContext) throws {
        let paper = face.layout.paper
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
    }
}

// The worker opens a read-only document, then transfers this face to the main
// actor. Preview views reuse it without recording and importing a second PDF.
final class PDFPrintArtwork: @unchecked Sendable {
    private let source: PDFPrintSource
    private let document: PDFDocument
    private let face: PDFPrintFace
    private let options: PDFPrintOptions

    fileprivate init(source: PDFPrintSource, document: PDFDocument, face: PDFPrintFace, options: PDFPrintOptions) {
        self.source = source
        self.document = document
        self.face = face
        self.options = options
    }

    var size: CGSize { face.layout.paper }

    func draw(in rect: CGRect, to context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        try? PDFPrintDocument.draw(face: face, source: source, document: document, options: options, in: context)
    }
}

private extension CGRect {
    func flipped(in height: CGFloat) -> CGRect {
        CGRect(x: minX, y: height - maxY, width: width, height: self.height)
    }
}
