import CoreGraphics
import CryptoKit
import Foundation
import PDFKit

struct PDFPageLayout: Decodable, Sendable {
    let paperWidth: Double
    let paperHeight: Double
    let left: Double
    let width: Double

    static func read(for url: URL) async -> [Self] {
        var request = BridgeRequest("pageLayouts")
        request.pdfPath = url.path
        return (try? await Bridge.required(request)) ?? []
    }

    func horizontalRange(media: CGRect, original: CGRect) -> ClosedRange<CGFloat>? {
        let hasRecordedPaper = paperWidth > 0 || paperHeight > 0
        if hasRecordedPaper && (abs(media.width - paperWidth) > 2 || abs(media.height - paperHeight) > 2
                                || abs(original.width - paperWidth) > 2 || abs(original.height - paperHeight) > 2) { return nil }
        let first = media.minX + left
        let last = first + width
        guard first.isFinite, last.isFinite, width > 0,
              first >= original.minX - 1, last <= original.maxX + 1 else { return nil }
        return max(original.minX, first - 6)...min(original.maxX, last + 6)
    }
}

struct PDFVerticalCrop: Sendable {
    struct Band: Decodable, Sendable {
        let top: CGFloat
        let bottom: CGFloat
    }

    fileprivate struct Shape: Decodable, Sendable {
        let width: CGFloat
        let height: CGFloat
        let bands: [Band]
    }

    private struct Analysis: Decodable, Sendable {
        let pages: [Shape?]
        let layouts: [PDFPageLayout]
    }

    struct Page: Sendable {
        private struct Slice: Sendable {
            let from: CGRect
            let to: CGRect
        }

        let displayBounds: CGRect
        let edgeBounds: CGRect
        let sourceMedia: CGRect
        private let fromSource: CGAffineTransform
        private let toSource: CGAffineTransform
        private let slices: [Slice]

        fileprivate init?(page: CGPDFPage, shape: Shape, layout: PDFPageLayout?) {
            let original = page.getBoxRect(.cropBox)
            let media = page.getBoxRect(.mediaBox)
            let rotated = page.rotationAngle % 180 != 0
            guard let first = shape.bands.first, let last = shape.bands.last,
                  abs(shape.width - (rotated ? original.height : original.width)) < 0.05,
                  abs(shape.height - (rotated ? original.width : original.height)) < 0.05 else { return nil }
            let oriented = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
            let transform = page.getDrawingTransform(.cropBox, rect: oriented, rotate: 0, preserveAspectRatio: true)
            let inverse = transform.inverted()
            let horizontal = !rotated ? layout?.horizontalRange(media: media, original: original) : nil
            let horizontalBox = horizontal.map { range in
                CGRect(x: range.lowerBound, y: original.minY, width: range.upperBound - range.lowerBound,
                       height: original.height).applying(transform)
            }
            let left = horizontalBox?.minX ?? 0
            let width = horizontalBox?.width ?? oriented.width
            let totalHeight = shape.bands.reduce(CGFloat.zero) { $0 + $1.bottom - $1.top }
            guard width > 0, totalHeight > 0, totalHeight <= shape.height else { return nil }

            var previous = CGFloat.zero
            var remaining = totalHeight
            var slices: [Slice] = []
            for band in shape.bands {
                guard band.top >= previous, band.bottom > band.top, band.bottom <= shape.height else { return nil }
                let height = band.bottom - band.top
                remaining -= height
                let source = CGRect(x: left, y: shape.height - band.bottom, width: width, height: height)
                slices.append(.init(from: source, to: CGRect(x: 0, y: remaining, width: width, height: height)))
                previous = band.bottom
            }
            self.slices = slices
            displayBounds = CGRect(x: 0, y: 0, width: width, height: totalHeight)
            edgeBounds = CGRect(x: left, y: shape.height - last.bottom, width: width,
                                height: last.bottom - first.top).applying(inverse).intersection(original)
            sourceMedia = media
            fromSource = transform
            toSource = inverse
        }

        var removesGaps: Bool { slices.count > 1 }

        func displayPoint(for source: CGPoint) -> CGPoint {
            let point = source.applying(fromSource)
            let slice = slices.first { point.y >= $0.from.minY } ?? slices[slices.count - 1]
            return CGPoint(x: min(displayBounds.width, max(0, point.x - slice.from.minX)),
                           y: slice.to.minY + min(slice.from.height, max(0, point.y - slice.from.minY)))
        }

        func sourcePoint(for display: CGPoint) -> CGPoint {
            let slice = slices.first { display.y > $0.to.minY } ?? slices[slices.count - 1]
            return CGPoint(x: slice.from.minX + min(displayBounds.width, max(0, display.x)),
                           y: slice.from.minY + min(slice.to.height, max(0, display.y - slice.to.minY))).applying(toSource)
        }

        func sourceRegions(for display: CGRect) -> [CGRect] {
            slices.compactMap { slice in
                let piece = slice.to.intersection(display)
                guard !piece.isNull, !piece.isEmpty else { return nil }
                return piece.offsetBy(dx: slice.from.minX - slice.to.minX, dy: slice.from.minY - slice.to.minY).applying(toSource)
            }
        }

        func displayRegions(for source: CGRect) -> [CGRect] {
            let oriented = source.applying(fromSource)
            return slices.compactMap { slice in
                let piece = slice.from.intersection(oriented)
                guard !piece.isNull, !piece.isEmpty else { return nil }
                return piece.offsetBy(dx: slice.to.minX - slice.from.minX, dy: slice.to.minY - slice.from.minY)
            }
        }

        fileprivate func draw(_ page: CGPDFPage, in context: CGContext) {
            for slice in slices {
                context.saveGState()
                context.clip(to: slice.to)
                context.translateBy(x: slice.to.minX - slice.from.minX, y: slice.to.minY - slice.from.minY)
                context.concatenate(fromSource)
                context.drawPDFPage(page)
                context.restoreGState()
            }
        }
    }

    let pages: [Page?]
    let compactPDF: Data?
    let compactIndices: [Int]

    static func prepare(data: Data, url: URL) async -> Self? {
        var request = BridgeRequest("pdfCropBands")
        request.pdfPath = url.path
        request.text = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        guard let analysis: Analysis = try? await Bridge.required(request), !Task.isCancelled,
              let provider = CGDataProvider(data: data as CFData), let original = CGPDFDocument(provider),
              !analysis.pages.isEmpty, analysis.pages.count == original.numberOfPages else { return nil }

        var pages: [Page?] = []
        var compactIndices: [Int] = []
        for (index, shape) in analysis.pages.enumerated() {
            if Task.isCancelled { return nil }
            let layout = analysis.layouts.count == analysis.pages.count ? analysis.layouts[index] : nil
            let map = shape.flatMap { shape in
                original.page(at: index + 1).flatMap { Page(page: $0, shape: shape, layout: layout) }
            }
            pages.append(map)
            if map?.removesGaps == true { compactIndices.append(index) }
        }
        if compactIndices.isEmpty { return .init(pages: pages, compactPDF: nil, compactIndices: []) }

        // Clip and translate vector content so PDFKit still sees each retained line as selectable text.
        let pdf = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdf), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            return .init(pages: pages, compactPDF: nil, compactIndices: [])
        }
        for index in compactIndices {
            if Task.isCancelled { return nil }
            guard let map = pages[index], let page = original.page(at: index + 1) else { return nil }
            var box = map.displayBounds
            let bytes = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox: bytes] as CFDictionary)
            map.draw(page, in: context)
            context.endPDFPage()
        }
        context.closePDF()
        return .init(pages: pages, compactPDF: pdf as Data, compactIndices: compactIndices)
    }
}

@MainActor enum PDFCompactDocument {
    static func make(originalData: Data, crop: PDFVerticalCrop) -> PDFDocument? {
        guard let bytes = crop.compactPDF, let replacement = PDFDocument(data: bytes),
              let document = PDFDocument(data: originalData), replacement.pageCount == crop.compactIndices.count,
              document.pageCount == crop.pages.count else { return nil }

        let changed = Set(crop.compactIndices)
        var destinations: [(PDFAnnotation, Int, CGPoint)] = []
        var outlines: [(PDFOutline, Int, CGPoint)] = []
        var pending = document.outlineRoot.map { [$0] } ?? []
        while let outline = pending.popLast() {
            if let destination = outline.destination, let target = destination.page {
                let index = document.index(for: target)
                if changed.contains(index) { outlines.append((outline, index, destination.point)) }
            }
            pending.append(contentsOf: (0..<outline.numberOfChildren).compactMap { outline.child(at: $0) })
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { return nil }
            for annotation in page.annotations {
                guard let destination = annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination,
                      let target = destination.page else { continue }
                let targetIndex = document.index(for: target)
                if changed.contains(index) || changed.contains(targetIndex) {
                    destinations.append((annotation, targetIndex, destination.point))
                }
            }
        }

        var annotationCopies: [ObjectIdentifier: [PDFAnnotation]] = [:]
        for (offset, index) in crop.compactIndices.enumerated() {
            guard let original = document.page(at: index), let page = replacement.page(at: offset),
                  let map = crop.pages[index] else { return nil }
            for annotation in original.annotations {
                let pieces = map.displayRegions(for: annotation.bounds)
                for bounds in pieces {
                    guard let copy = annotation.copy() as? PDFAnnotation else { return nil }
                    copy.bounds = bounds
                    page.addAnnotation(copy)
                    annotationCopies[ObjectIdentifier(annotation), default: []].append(copy)
                }
            }
        }
        for index in crop.compactIndices.reversed() {
            let offset = replacement.pageCount - 1
            guard let page = replacement.page(at: offset) else { return nil }
            replacement.removePage(at: offset)
            document.removePage(at: index)
            document.insert(page, at: index)
        }
        func destination(on index: Int, at point: CGPoint) -> PDFDestination? {
            guard index < document.pageCount, let target = document.page(at: index) else { return nil }
            let mapped = changed.contains(index) ? crop.pages[index]?.displayPoint(for: point) ?? point : point
            return PDFDestination(page: target, at: mapped)
        }
        for (annotation, index, point) in destinations {
            guard let target = destination(on: index, at: point) else { continue }
            let copies = annotationCopies[ObjectIdentifier(annotation)] ?? [annotation]
            for copy in copies { copy.destination = target }
        }
        for (outline, index, point) in outlines {
            if let target = destination(on: index, at: point) { outline.destination = target }
        }
        return document
    }
}
