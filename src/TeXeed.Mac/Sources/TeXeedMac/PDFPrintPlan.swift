import Foundation
import CoreGraphics

enum PDFPrintMode: Int, Sendable { case single, multiple, booklet, poster }
enum PDFPrintScale: Int, Sendable { case fit, actual, shrink, custom }
enum PDFPrintOrientation: Int, Sendable { case automatic, portrait, landscape }
enum PDFPrintPaper: Int, Sendable {
    case a4, a3, letter, custom

    static let a4Dimensions = CGSize(width: 210, height: 297)

    var presetDimensions: CGSize? {
        switch self {
        case .a4: Self.a4Dimensions
        case .a3: CGSize(width: 297, height: 420)
        case .letter: CGSize(width: 215.9, height: 279.4)
        case .custom: nil
        }
    }
}
enum PDFPrintBookletSide: Int, Sendable { case both, front, back }
enum PDFPrintContent: Int, Sendable { case documentAndAnnotations, document, annotations }
enum PDFPrintColor: Int, Sendable { case color, gray, monochrome }
enum PDFPrintScope: Int, Sendable { case all, currentPage, range, visibleRegion }
enum PDFPrintParity: Int, Sendable { case all, odd, even }
enum PDFPrintDuplex: Int, Sendable {
    case single, automaticLongEdge, automaticShortEdge, manualLongEdge, manualShortEdge
    var isManual: Bool { self == .manualLongEdge || self == .manualShortEdge }
    var isAutomatic: Bool { self == .automaticLongEdge || self == .automaticShortEdge }
}

struct PDFPrintMargins: Equatable, Sendable {
    var left: CGFloat
    var top: CGFloat
    var right: CGFloat
    var bottom: CGFloat
}

struct PDFPrintOptions: Sendable {
    var mode = PDFPrintMode.single
    var scaleMode = PDFPrintScale.fit
    var scale = 100.0
    var orientation = PDFPrintOrientation.automatic
    var paper = PDFPrintPaper.a4
    var customPaper = PDFPrintPaper.a4Dimensions // millimeters
    var margins: PDFPrintMargins? // points
    var sourcePaper = false
    var nUp = 4
    var columnOrder = false
    var pageBorder = true
    var rightBinding = false
    var bookletSide = PDFPrintBookletSide.both
    var posterScale = 180.0
    var overlapMm = 5.0
    var cutMarks = true
    var scope = PDFPrintScope.all
    var range = ""
    var parity = PDFPrintParity.all
    var reverse = false
    var color = PDFPrintColor.color
    var content = PDFPrintContent.documentAndAnnotations
    var dpi = 300
    var copies = 1
    var collate = true
    var duplex = PDFPrintDuplex.single
    var reverseBacks = false
    var rotateBacks = false
}

// Page geometry uses physical PDF points. Rectangles within a face and its source
// page use the same top-left origin as the Windows print planner.
struct PDFPrintPaperRequest: Equatable, Sendable {
    let portraitWidth: CGFloat
    let portraitHeight: CGFloat
    let landscape: Bool

    var size: CGSize {
        landscape ? CGSize(width: portraitHeight, height: portraitWidth) : CGSize(width: portraitWidth, height: portraitHeight)
    }
}

struct PDFPrintLayout: Equatable, Sendable {
    let paper: CGSize
    let printable: CGRect

    static func fallback(_ request: PDFPrintPaperRequest) -> Self {
        let paper = request.size
        return Self(paper: paper, printable: CGRect(origin: .zero, size: paper).insetBy(dx: 18, dy: 18))
    }
}

struct PDFPrintPlacement: Equatable, Sendable {
    let page: Int
    let source: CGRect
    let target: CGRect
    let clip: CGRect
    let border: Bool
}

struct PDFPrintFace: Equatable, Sendable {
    let layout: PDFPrintLayout
    let items: [PDFPrintPlacement]
    var cutMarks = false
    var rotate180 = false
}

struct PDFPrintIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum PDFPrintPlan {
    static func points(_ millimeters: Double) -> CGFloat { millimeters * 72 / 25.4 }

    static func configuredPaper(for source: CGSize, options: PDFPrintOptions) -> PDFPrintPaperRequest {
        let paper: CGSize
        if options.mode == .single, options.sourcePaper {
            paper = source
        } else {
            let dimensions = options.paper.presetDimensions ?? options.customPaper
            paper = CGSize(width: points(dimensions.width), height: points(dimensions.height))
        }
        let automaticLandscape = options.mode == .booklet ||
            (options.mode == .multiple && [2, 6].contains(options.nUp)) || source.width > source.height
        return PDFPrintPaperRequest(portraitWidth: min(paper.width, paper.height), portraitHeight: max(paper.width, paper.height),
                                    landscape: options.orientation == .landscape || (options.orientation == .automatic && automaticLandscape))
    }

    static func pages(count: Int, readingPage: Int, options: PDFPrintOptions) throws -> [Int] {
        guard count > 0 else { throw PDFPrintIssue(message: "PDF 中没有可以打印的页面。") }
        let source: [Int]
        switch options.scope {
        case .all: source = Array(0..<count)
        case .currentPage, .visibleRegion: source = [min(max(readingPage, 0), count - 1)]
        case .range: source = try parseRange(options.range, pageCount: count)
        }
        var result = source.filter { page in
            options.parity == .all || (page + 1) % 2 == (options.parity == .odd ? 1 : 0)
        }
        if options.reverse { result.reverse() }
        return result
    }

    static func parseRange(_ input: String, pageCount: Int) throws -> [Int] {
        let draft = input.replacingOccurrences(of: "，", with: ",").replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        var result: [Int] = []
        var seen = Set<Int>()
        for unit in draft.components(separatedBy: ",") {
            let ends = unit.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard (1...2).contains(ends.count), let first = Int(ends[0]), let last = Int(ends[ends.count - 1]),
                  (1...max(1, pageCount)).contains(first), (1...max(1, pageCount)).contains(last), pageCount > 0 else {
                throw PDFPrintIssue(message: "请输入 1–\(pageCount) 内的页码，例如 1, 3, 5-8。")
            }
            let step = first <= last ? 1 : -1
            for page in stride(from: first, through: last, by: step) where seen.insert(page).inserted { result.append(page - 1) }
        }
        return result
    }

    static func describe(_ pages: [Int], parity: PDFPrintParity) -> String {
        let prefix = parity == .odd ? "（仅奇数）" : parity == .even ? "（仅偶数）" : ""
        guard !pages.isEmpty else { return prefix + "无可打印页面" }
        var parts: [String] = []
        var index = 0
        while index < pages.count {
            let step = index + 1 < pages.count ? pages[index + 1] - pages[index] : 0
            var end = index
            if abs(step) == 1 || abs(step) == 2 {
                while end + 1 < pages.count, pages[end + 1] - pages[end] == step { end += 1 }
            }
            if end - index >= 2 {
                var item = "\(pages[index] + 1)-\(pages[end] + 1)"
                if abs(step) == 2, parity == .all { item += pages[index] % 2 == 0 ? "（奇数）" : "（偶数）" }
                parts.append(item)
                index = end + 1
            } else {
                parts.append(String(pages[index] + 1))
                index += 1
            }
        }
        return prefix + parts.joined(separator: "、")
    }

    static func build(sizes: [CGSize], pages: [Int], options: PDFPrintOptions, visibleRegion: CGRect?,
                      layoutFor: (PDFPrintPaperRequest) throws -> PDFPrintLayout = PDFPrintLayout.fallback) throws -> [PDFPrintFace] {
        guard let first = pages.first else { return [] }
        guard pages.allSatisfy(sizes.indices.contains), pages.allSatisfy({ valid(sizes[$0]) }),
              (1...1000).contains(options.scale), (10...1000).contains(options.posterScale),
              (0...30).contains(options.overlapMm), [2, 4, 6, 9, 16].contains(options.nUp) else {
            throw PDFPrintIssue(message: "页码、纸张或倍率无效。打印倍率为 1–1000%，海报为 10–1000%，重叠边为 0–30 mm。")
        }
        if options.scope == .visibleRegion, visibleRegion == nil {
            throw PDFPrintIssue(message: "无法读取 PDF 当前可见区域。")
        }
        var layouts: [(PDFPrintPaperRequest, PDFPrintLayout)] = []
        let perPagePaper = options.mode == .single || options.mode == .poster
        func layout(_ page: Int) throws -> PDFPrintLayout {
            let request = configuredPaper(for: sizes[perPagePaper ? page : first], options: options)
            guard valid(request.size) else { throw PDFPrintIssue(message: "请填写有效的纸张尺寸。") }
            if let found = layouts.first(where: { $0.0 == request }) { return found.1 }
            guard layouts.count < 64 else { throw PDFPrintIssue(message: "一次最多处理 64 种纸张，请分批选择页码。") }
            let base = try layoutFor(request)
            guard valid(base.paper) else { throw PDFPrintIssue(message: "打印机未提供有效的纸张尺寸。") }
            let paper = CGRect(origin: .zero, size: base.paper)
            var printable = base.printable.intersection(paper)
            if let margins = options.margins {
                let marginsValues = [margins.left, margins.top, margins.right, margins.bottom]
                guard marginsValues.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw PDFPrintIssue(message: "页边距不能为负数。") }
                let requested = CGRect(x: margins.left, y: margins.top, width: max(0, paper.width - margins.left - margins.right),
                                       height: max(0, paper.height - margins.top - margins.bottom))
                printable = printable.intersection(requested)
            }
            guard !printable.isNull, printable.width >= 1, printable.height >= 1 else { throw PDFPrintIssue(message: "页边距超出可打印区域。") }
            let result = PDFPrintLayout(paper: base.paper, printable: printable)
            layouts.append((request, result))
            return result
        }
        func source(_ page: Int) throws -> CGRect {
            let whole = CGRect(origin: .zero, size: sizes[page])
            let area = options.scope == .visibleRegion ? whole.intersection(visibleRegion ?? .null) : whole
            guard !area.isNull, area.width >= 0.01, area.height >= 0.01 else { throw PDFPrintIssue(message: "当前视图区域为空。") }
            return area
        }
        func place(_ page: Int, in cell: CGRect, fit: Bool = false, border: Bool = false) throws -> PDFPrintPlacement {
            let area = try source(page)
            let fitScale = min(cell.width / area.width, cell.height / area.height)
            let ratio: CGFloat
            if fit { ratio = fitScale }
            else {
                switch options.scaleMode {
                case .fit: ratio = fitScale
                case .actual: ratio = 1
                case .shrink: ratio = min(1, fitScale)
                case .custom: ratio = options.scale / 100
                }
            }
            let width = area.width * ratio
            let height = area.height * ratio
            let target = CGRect(x: cell.midX - width / 2, y: cell.midY - height / 2, width: width, height: height)
            return PDFPrintPlacement(page: page, source: area, target: target, clip: cell, border: border)
        }

        var faces: [PDFPrintFace] = []
        switch options.mode {
        case .single:
            for page in pages {
                let sheet = try layout(page)
                faces.append(PDFPrintFace(layout: sheet, items: [try place(page, in: sheet.printable)]))
            }
        case .multiple:
            let columns = options.nUp <= 4 ? 2 : options.nUp <= 9 ? 3 : 4
            let rows = options.nUp / columns
            for offset in stride(from: 0, to: pages.count, by: options.nUp) {
                let sheet = try layout(pages[offset])
                let area = sheet.printable
                let items = try pages[offset..<min(offset + options.nUp, pages.count)].enumerated().map { index, page in
                    let column = options.columnOrder ? index / rows : index % columns
                    let row = options.columnOrder ? index % rows : index / columns
                    let cell = CGRect(x: area.minX + CGFloat(column) * area.width / CGFloat(columns),
                                      y: area.minY + CGFloat(row) * area.height / CGFloat(rows),
                                      width: area.width / CGFloat(columns), height: area.height / CGFloat(rows))
                    return try place(page, in: cell, fit: true, border: options.pageBorder)
                }
                faces.append(PDFPrintFace(layout: sheet, items: items))
            }
        case .booklet:
            let rounded = (pages.count + 3) / 4 * 4
            let sheet = try layout(first)
            let area = sheet.printable
            for index in 0..<(rounded / 4) {
                for side in 0...1 {
                    if (options.bookletSide == .front && side == 1) || (options.bookletSide == .back && side == 0) { continue }
                    var order = side == 0 ? [rounded - 1 - index * 2, index * 2] : [index * 2 + 1, rounded - 2 - index * 2]
                    if options.rightBinding { order.reverse() }
                    let items = try order.enumerated().compactMap { column, page -> PDFPrintPlacement? in
                        guard pages.indices.contains(page) else { return nil }
                        let cell = CGRect(x: area.minX + CGFloat(column) * area.width / 2, y: area.minY, width: area.width / 2, height: area.height)
                        return try place(pages[page], in: cell, fit: true)
                    }
                    faces.append(PDFPrintFace(layout: sheet, items: items))
                }
            }
        case .poster:
            for page in pages {
                let sheet = try layout(page)
                let area = sheet.printable
                let cropped = try source(page)
                let scale = options.posterScale / 100
                let overlap = points(options.overlapMm)
                let advanceX = area.width - overlap
                let advanceY = area.height - overlap
                guard advanceX > 0, advanceY > 0 else { throw PDFPrintIssue(message: "重叠边必须小于可打印区域。") }
                let columns = max(1, ceil((cropped.width * scale - overlap) / advanceX))
                let rows = max(1, ceil((cropped.height * scale - overlap) / advanceY))
                guard columns * rows + Double(faces.count) <= 10_000 else { throw PDFPrintIssue(message: "海报拼接超过 10,000 面，请降低倍率。") }
                for y in 0..<Int(rows) {
                    for x in 0..<Int(columns) {
                        let target = CGRect(x: area.minX - CGFloat(x) * advanceX, y: area.minY - CGFloat(y) * advanceY,
                                            width: cropped.width * scale, height: cropped.height * scale)
                        let item = PDFPrintPlacement(page: page, source: cropped, target: target, clip: area, border: false)
                        faces.append(PDFPrintFace(layout: sheet, items: [item], cutMarks: options.cutMarks))
                    }
                }
            }
        }
        return faces
    }

    static func copies(of faces: [PDFPrintFace], count: Int, collate: Bool, duplex: Bool) throws -> [PDFPrintFace] {
        guard let last = faces.last, (1...999).contains(count) else { throw PDFPrintIssue(message: "输出面数或打印份数无效。") }
        let padded = duplex && faces.count % 2 == 1 ? faces + [PDFPrintFace(layout: last.layout, items: [])] : faces
        guard padded.count * count <= 100_000 else { throw PDFPrintIssue(message: "本次超过 100,000 个输出面，请分批打印。") }
        if collate { return (0..<count).flatMap { _ in padded } }
        if duplex {
            return stride(from: 0, to: padded.count, by: 2).flatMap { face in
                (0..<count).flatMap { _ in padded[face...face + 1] }
            }
        }
        return padded.flatMap { Array(repeating: $0, count: count) }
    }

    static func manualFaces(_ faces: [PDFPrintFace], reverseBacks: Bool, rotateBacks: Bool) -> (fronts: [PDFPrintFace], backs: [PDFPrintFace]) {
        let fronts = faces.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        var backs = faces.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
        if reverseBacks { backs.reverse() }
        if rotateBacks {
            for index in backs.indices { backs[index].rotate180 = true }
        }
        return (fronts, backs)
    }

    private static func valid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width >= 1 && size.height >= 1
    }
}
