import AppKit

extension NSAttributedString.Key {
    static let texeedFormulaSource = Self("TeXeed.FormulaSource")
    static let texeedFormulaGroup = Self("TeXeed.FormulaGroup")
    static let texeedCapturedDisplay = Self("TeXeed.CapturedDisplay")
}

@MainActor final class AIFormulaGroup: NSObject {
    struct DisplayRow {
        struct PositionKey: Hashable {
            let turn: String
            let segment: String
            let offset: Int
            let source: String
        }

        let numberWidth: CGFloat?
        var horizontalRailHeight: CGFloat? = nil
        var positionKey: PositionKey? = nil
    }

    let specification: AIMathSpec
    let source: String
    let clipboardTeX: String?
    let wraps: Bool
    let inTable: Bool
    let displayRow: DisplayRow?
    fileprivate(set) var isResolved = false

    init(_ specification: AIMathSpec, source: String, clipboardTeX: String? = nil, wraps: Bool,
         inTable: Bool = false, displayRow: DisplayRow? = nil) {
        self.specification = specification
        self.source = source
        self.clipboardTeX = clipboardTeX
        self.wraps = wraps && !specification.display
        self.inTable = inTable
        self.displayRow = displayRow
    }
}

@MainActor final class AIReadingMath {
    private final class Asset {
        private let markup: String?
        private var tinted: (ink: UInt32, image: NSImage)?
        lazy var svg: NSImage? = markup.flatMap(Self.vectorImage)
        let size: NSSize
        let baseline: CGFloat
        let slices: [AIMathSlice]

        init(_ result: AIMathResult) {
            markup = result.asset
            size = NSSize(width: result.width, height: result.height)
            baseline = result.baseline
            let proposed = result.slices ?? []
            var end: Double = 0
            var contiguous = true
            for slice in proposed {
                contiguous = contiguous && slice.left.isFinite && slice.width.isFinite && slice.width > 0 &&
                    abs(slice.left - end) < 0.001 && slice.left + slice.width <= result.width + 0.001
                end = slice.left + slice.width
            }
            slices = contiguous && proposed.count > 1 && abs(end - result.width) < 0.001 ? proposed : []
        }

        func image(ink color: NSColor) -> NSImage? {
            guard let markup, markup.hasPrefix("<svg "),
                  let color = color.usingColorSpace(.sRGB) else { return svg }
            func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            let opacity = byte(color.alphaComponent)
            let rgb = (byte(color.redComponent) << 16) | (byte(color.greenComponent) << 8) | byte(color.blueComponent)
            if rgb == 0 && opacity == 255 { return svg }
            let ink = (rgb << 8) | opacity
            if let tinted, tinted.ink == ink { return tinted.image }
            // The bridge returns normalized monochrome geometry with no explicit fill.
            // Color the paths themselves; a source-atop rectangle does not replay in vector PDF.
            let fill = String(format: "#%06x", rgb)
            let image = Self.vectorImage("<svg fill=\"\(fill)\" fill-opacity=\"\(Double(opacity) / 255)\"" + markup.dropFirst(4))
            if let image { tinted = (ink, image) }
            return image
        }

        private static func vectorImage(_ svg: String) -> NSImage? {
            let image = NSImage(data: Data(svg.utf8))
            image?.cacheMode = .never
            return image
        }
    }

    private let cache = NSCache<NSString, Asset>()
    private var pending = Set<AIMathSpec>()
    private var render: Task<Void, Never>?
    private var queue: [AIMathSpec] = []
    private var previews: [AIMathSpec: [(NSImage?) -> Void]] = [:]
    var onReady: ((Set<AIMathSpec>) -> Void)?

    init() { cache.countLimit = 512 }

    private func key(_ spec: AIMathSpec) -> NSString { ((spec.display ? "D:" : "I:") + spec.source) as NSString }

    func hasResolved(_ spec: AIMathSpec) -> Bool { cache.object(forKey: key(spec)) != nil }

    static func supports(_ spec: AIMathSpec) -> Bool { !spec.source.isEmpty && spec.source.utf16.count <= 16_384 }

    func request(_ specs: [AIMathSpec]) {
        let additions = specs.filter {
            Self.supports($0) && !hasResolved($0) && pending.insert($0).inserted
        }
        queue.append(contentsOf: additions)
        guard render == nil, !queue.isEmpty else { return }
        render = Task { [weak self] in
            guard let self else { return }
            while !queue.isEmpty {
                var batch: [AIMathSpec] = []
                var size = 0
                for spec in queue.prefix(24) {
                    let length = spec.source.utf16.count
                    if size + length > 65_536 { break }
                    size += length
                    batch.append(spec)
                }
                queue.removeFirst(batch.count)
                var request = BridgeRequest("aiMathAssets")
                request.mathSpecs = batch
                let assets: [AIMathResult]? = try? await Bridge.required(request)
                if let assets {
                    for value in assets { cache.setObject(Asset(value), forKey: key(value.specification)) }
                } else {
                    for spec in batch {
                        let failure = AIMathResult(source: spec.source, display: spec.display, asset: nil, width: 0, height: 0, baseline: 0, error: nil)
                        cache.setObject(Asset(failure), forKey: key(spec))
                    }
                }
                pending.subtract(batch)
                onReady?(Set(batch))
                for spec in batch {
                    let callbacks = previews.removeValue(forKey: spec) ?? []
                    let image = cache.object(forKey: key(spec))?.svg
                    for callback in callbacks { callback(image) }
                }
            }
            render = nil
        }
    }

    func previewWhenResolved(_ spec: AIMathSpec, ready: @escaping (NSImage?) -> Void) {
        guard cache.object(forKey: key(spec)) == nil else { return }
        preview(spec, ready: ready)
    }

    func preview(_ spec: AIMathSpec, ready: @escaping (NSImage?) -> Void) {
        if let asset = cache.object(forKey: key(spec)) { ready(asset.svg) }
        else if Self.supports(spec) {
            previews[spec, default: []].append(ready)
            request([spec])
        } else { ready(nil) }
    }

    func attributedFormula(_ group: AIFormulaGroup, color: NSColor,
                           attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let spec = group.specification
        let asset = cache.object(forKey: key(spec))
        group.isResolved = asset != nil
        let slices = group.wraps ? asset?.slices ?? [] : []
        let result = NSMutableAttributedString()
        for index in 0..<max(1, slices.count) {
            if index > 0 {
                var boundary = attributes
                boundary[.texeedFormulaGroup] = group
                // An ordinary Unicode break opportunity lets TextKit use the
                // remaining space on the prose line before moving a whole piece.
                result.append(NSAttributedString(string: "\u{200B}", attributes: boundary))
            }
            let isDisplayRow = group.displayRow != nil
            let natural = attachment(spec, color: color, maximumWidth: isDisplayRow || group.inTable ? .greatestFiniteMagnitude : 2_000,
                                     slice: slices.isEmpty ? nil : index,
                                     verticalDrawingPadding: isDisplayRow ? AIReadingDisplayFormulaAttachment.verticalPadding : 0)
            let piece: NSTextAttachment
            if isDisplayRow, let row = group.displayRow, let image = natural.image {
                piece = AIReadingDisplayFormulaAttachment(image: image, bounds: natural.bounds, row: row)
            } else {
                piece = natural
            }
            let atom = NSMutableAttributedString(attributedString: NSAttributedString(attachment: piece))
            let range = NSRange(location: 0, length: atom.length)
            atom.addAttributes(attributes, range: range)
            atom.addAttribute(.texeedFormulaGroup, value: group, range: range)
            atom.addAttribute(.texeedFormulaSource, value: group.source, range: range)
            result.append(atom)
        }
        return result
    }

    func markdownSlices(_ spec: AIMathSpec, exceeding width: CGFloat, fontSize: CGFloat) -> Int {
        guard let asset = cache.object(forKey: key(spec)),
              asset.size.width * fontSize / (10 * 72 / 72.27) + 2 > width else { return 0 }
        return asset.slices.count
    }

    // Document editing uses the cached TeX breakpoints at the preview's own size.
    func markdownPreviewPieces(_ spec: AIMathSpec, color: NSColor) -> [NSImage] {
        guard let asset = cache.object(forKey: key(spec)), asset.svg != nil else { return [] }
        return (0..<max(1, asset.slices.count)).compactMap { index in
            attachment(spec, color: color, maximumWidth: .greatestFiniteMagnitude,
                       slice: asset.slices.isEmpty ? nil : index, fontSize: 20).image
        }
    }

    func attachment(_ spec: AIMathSpec, color: NSColor, maximumWidth: CGFloat = 2_000,
                    slice index: Int? = nil, fontSize: CGFloat? = nil, verticalDrawingPadding: CGFloat = 0) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        if let asset = cache.object(forKey: key(spec)), let svg = asset.image(ink: color), asset.size.width > 0, asset.size.height > 0 {
            let slice = index.flatMap { asset.slices.indices.contains($0) ? asset.slices[$0] : nil }
            let nativeScale = (fontSize ?? AIReadingTypography.bodySize) / (10 * 72.0 / 72.27) * (spec.display ? 1.15 : 1)
            let advance = slice?.width ?? asset.size.width
            let leftInset: CGFloat = index == nil || index == 0 ? 1 : 0
            let rightInset: CGFloat = index == nil || index == asset.slices.count - 1 ? 1 : 0
            let factor = min(nativeScale, index == nil ? max(1, maximumWidth - leftInset - rightInset) / advance : nativeScale)
            let size = NSSize(width: max(1, advance * factor) + leftInset + rightInset, height: asset.size.height * factor + 2)
            let drawWidth = max(1, advance * factor)
            let canvas = NSSize(width: size.width, height: size.height + 2 * verticalDrawingPadding)
            let image = NSImage(size: canvas, flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                let inkRect = NSRect(x: rect.minX + leftInset, y: rect.minY + 1 + verticalDrawingPadding,
                                     width: drawWidth, height: size.height - 2)
                context.clip(to: inkRect)
                // Keep the full SVG in one coordinate system across fractional seams.
                context.translateBy(x: inkRect.minX - (slice?.left ?? 0) * factor, y: inkRect.minY)
                svg.draw(in: NSRect(x: 0, y: 0, width: asset.size.width * factor, height: inkRect.height))
                context.restoreGState()
                return true
            }
            image.cacheMode = .never
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: (asset.baseline - asset.size.height) * factor - 1,
                                       width: size.width, height: size.height)
        } else if cache.object(forKey: key(spec)) == nil, Self.supports(spec) {
            return AIFormulaPlaceholder.attachment(fontSize: fontSize ?? AIReadingTypography.bodySize,
                                                    color: color, maximumWidth: maximumWidth,
                                                    verticalDrawingPadding: verticalDrawingPadding)
        } else {
            let source = String(spec.source.prefix(140))
            let label = NSAttributedString(string: source, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular),
                .foregroundColor: color
            ])
            let size = NSSize(width: max(8, min(maximumWidth, ceil(label.size().width + 3))), height: 19)
            let canvas = NSSize(width: size.width, height: size.height + 2 * verticalDrawingPadding)
            let image = NSImage(size: canvas, flipped: false) { rect in
                label.draw(in: rect.insetBy(dx: 1, dy: verticalDrawingPadding))
                return true
            }
            image.cacheMode = .never
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        }
        return attachment
    }
}

// Replacing a placeholder with fragments changes display indices only. Source
// ranges and identities never need to be recreated from the painted layout.
struct AIReadingRangeMap {
    struct Change {
        let range: NSRange
        let length: Int
    }

    private let changes: [Change]
    private let deltas: [Int]

    init(_ changes: [Change]) {
        self.changes = changes
        var offsets = [0]
        for change in changes {
            offsets.append(offsets[offsets.count - 1] + change.length - change.range.length)
        }
        deltas = offsets
    }

    func offset(_ offset: Int) -> Int {
        var lower = 0
        var upper = changes.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(changes[middle].range) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        if lower < changes.count, changes[lower].range.location < offset {
            let change = changes[lower]
            return change.range.location + deltas[lower] + min(offset - change.range.location, change.length)
        }
        return offset + deltas[lower]
    }

    func range(_ range: NSRange) -> NSRange {
        let start = offset(range.location)
        return NSRange(location: start, length: offset(NSMaxRange(range)) - start)
    }
}
