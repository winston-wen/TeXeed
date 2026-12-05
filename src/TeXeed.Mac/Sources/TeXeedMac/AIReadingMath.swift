import AppKit

extension NSAttributedString.Key {
    static let texeedFormulaSource = Self("TeXeed.FormulaSource")
    static let texeedFormulaSpec = Self("TeXeed.FormulaSpec")
}

@MainActor final class AIReadingMath {
    private final class Asset {
        let svg: NSImage?
        let size: NSSize
        let baseline: CGFloat

        init(_ result: AIMathResult) {
            svg = result.asset.flatMap { NSImage(data: Data($0.utf8)) }
            size = NSSize(width: result.width, height: result.height)
            baseline = result.baseline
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

    func request(_ specs: [AIMathSpec]) {
        let additions = specs.filter {
            !$0.source.isEmpty && $0.source.utf16.count <= 16_384 &&
                cache.object(forKey: key($0)) == nil && pending.insert($0).inserted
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

    func preview(_ spec: AIMathSpec, ready: @escaping (NSImage?) -> Void) {
        if let asset = cache.object(forKey: key(spec)) { ready(asset.svg) }
        else if !spec.source.isEmpty, spec.source.utf16.count <= 16_384 {
            previews[spec, default: []].append(ready)
            request([spec])
        } else { ready(nil) }
    }

    func attachment(_ spec: AIMathSpec, color: NSColor, maximumWidth: CGFloat = 2_000) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        if let asset = cache.object(forKey: key(spec)), let svg = asset.svg, asset.size.width > 0, asset.size.height > 0 {
            let factor = min(1.8, maximumWidth / asset.size.width)
            let size = NSSize(width: asset.size.width * factor, height: asset.size.height * factor)
            let image = NSImage(size: size, flipped: false) { rect in
                svg.draw(in: rect)
                if let context = NSGraphicsContext.current?.cgContext {
                    context.saveGState()
                    context.setBlendMode(.sourceAtop)
                    context.setFillColor(color.cgColor)
                    context.fill(rect)
                    context.restoreGState()
                }
                return true
            }
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: (asset.baseline - asset.size.height) * factor,
                                       width: size.width, height: size.height)
        } else {
            let source = String(spec.source.prefix(140))
            let label = NSAttributedString(string: source, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular),
                .foregroundColor: color
            ])
            let size = NSSize(width: max(8, min(maximumWidth, ceil(label.size().width + 3))), height: 19)
            attachment.image = NSImage(size: size, flipped: false) { rect in
                label.draw(in: rect.insetBy(dx: 1, dy: 0))
                return true
            }
            attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        }
        return attachment
    }
}
