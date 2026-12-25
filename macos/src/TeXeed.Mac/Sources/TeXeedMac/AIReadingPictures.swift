import AppKit
import CoreText
import ImageIO

extension NSAttributedString.Key {
    static let texeedReadingPicture = Self("TeXeed.ReadingPicture")
    static let texeedPictureText = Self("TeXeed.PictureText")
    static let texeedPictureFlowBaseline = Self("TeXeed.PictureFlowBaseline")
}

@MainActor final class AIReadingPictureSurface: NSButton {
    var onOpen: (() -> Void)?
    var onContext: (() -> NSMenu?)?
    private var history = true
    private(set) var sourceOffset: Int?
    private var alternativeText: String?
    private var drawing = NSRect.zero
    private var source: NSImage?

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        target = self
        action = #selector(open)
        setAccessibilityIdentifier("TeXeed.AI.History.Picture")
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func updateSourceOffset(_ offset: Int) -> Bool {
        guard sourceOffset != offset else { return false }
        sourceOffset = offset
        return true
    }

    func releasePicture() {
        source = nil
        sourceOffset = nil
        alternativeText = nil
        onOpen = nil
        onContext = nil
    }

    func place(_ image: NSImage, full: NSRect, visible: NSRect, alternative: String, history: Bool) {
        if self.history != history {
            self.history = history
            setAccessibilityIdentifier(history ? "TeXeed.AI.History.Picture" : "TeXeed.AI.Answer.Picture")
        }
        let drawing = full.offsetBy(dx: -visible.minX, dy: -visible.minY)
        if source !== image || self.drawing != drawing {
            self.drawing = drawing
            source = image
            needsDisplay = true
        }
        if frame != visible { frame = visible }
        if alternative != alternativeText {
            alternativeText = alternative
            toolTip = alternative.isEmpty ? nil : alternative
            setAccessibilityLabel(alternative.isEmpty ? "查看图片" : "查看图片 · " + alternative)
        }
    }

    override func resetCursorRects() {
        if !history, (superview as? AIReadingTextView)?.annotationMarking == true { return }
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if !history, let reader = superview as? AIReadingTextView {
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.command, .control, .option, .shift]) ?? []
            if reader.annotationMarking || !modifiers.isEmpty { return nil }
        }
        return super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()
        source?.draw(in: drawing, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func menu(for event: NSEvent) -> NSMenu? { onContext?() }

    override func keyDown(with event: NSEvent) {
        let key = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if key.isEmpty && [36, 49, 76].contains(event.keyCode) {
            if !event.isARepeat { open() }
            return
        }
        super.keyDown(with: event)
    }

    @objc private func open() { onOpen?() }
}

// Each Windows answer segment has its own reading viewport. The Mac reader
// shares one text canvas across every turn, so keep the inner top edge separately.
@MainActor final class AIAnswerPictureViewport {
    var firstCharacter: Int
    init(firstCharacter: Int) { self.firstCharacter = firstCharacter }
}

@MainActor final class AIReadingPicture: NSObject {
    let url: URL
    let alternative: String
    let maximumWidth: CGFloat?
    let projectsFromBaseline: Bool
    let answerViewport: AIAnswerPictureViewport?
    var resolved = false

    var copyText: String { "[图片] " + alternative }

    init(url: URL, alternative: String, maximumWidth: CGFloat? = nil, projectsFromBaseline: Bool = false,
         answerViewport: AIAnswerPictureViewport? = nil) {
        self.url = url
        self.alternative = alternative
        self.maximumWidth = maximumWidth
        self.projectsFromBaseline = projectsFromBaseline || answerViewport != nil
        self.answerViewport = answerViewport
    }

    static func url(for destination: String?, in root: String?) -> URL? {
        guard let destination, !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let absolute = URL(string: destination), let scheme = absolute.scheme?.lowercased() {
            return ["file", "http", "https"].contains(scheme) ? absolute : nil
        }
        guard let root else { return nil }
        let path = destination.removingPercentEncoding ?? destination
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: root, isDirectory: true)).standardizedFileURL
    }
}

@MainActor final class AIReadingPictures {
    // Decode a bounded snapshot, without giving the SVG a base directory.
    nonisolated static let svgLimit = 8 * 1024 * 1024

    static func svgImage(_ data: Data) -> NSImage? {
        guard data.count <= svgLimit, let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0,
              image.size.width <= 1_000_000, image.size.height <= 1_000_000 else { return nil }
        return image
    }

    static func localImage(_ url: URL) -> NSImage? {
        guard url.pathExtension.lowercased() == "svg" else { return NSImage(contentsOf: url) }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: svgLimit + 1) else { return nil }
        return svgImage(data)
    }

    private struct Decoded {
        let bitmap: CGImage
        let naturalSize: NSSize
    }

    final class Asset {
        let image: NSImage?
        let naturalSize: NSSize?

        fileprivate init(image: NSImage?, naturalSize: NSSize?) {
            self.image = image
            self.naturalSize = naturalSize
        }
    }

    private let cache = NSCache<NSURL, Asset>()
    private var loads: [URL: Task<Void, Never>] = [:]
    var onReady: ((URL, Asset) -> Void)?

    init() {
        cache.countLimit = 64
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func request(_ url: URL) {
        if let asset = cache.object(forKey: url as NSURL) {
            onReady?(url, asset)
            return
        }
        guard loads[url] == nil else { return }
        loads[url] = Task { [weak self] in
            if url.pathExtension.lowercased() == "svg" {
                let data = await Self.svgData(url)
                guard !Task.isCancelled, let self else { return }
                let image = data.flatMap(Self.svgImage)
                let asset = Asset(image: image, naturalSize: image?.size)
                cache.setObject(asset, forKey: url as NSURL, cost: data?.count ?? 0)
                loads.removeValue(forKey: url)
                onReady?(url, asset)
                return
            }
            let decoded = await Self.read(url)
            guard !Task.isCancelled, let self else { return }
            let cost = decoded.map { $0.bitmap.bytesPerRow * $0.bitmap.height } ?? 0
            let asset = Asset(image: decoded.map { NSImage(cgImage: $0.bitmap, size: .zero) }, naturalSize: decoded?.naturalSize)
            cache.setObject(asset, forKey: url as NSURL, cost: cost)
            loads.removeValue(forKey: url)
            onReady?(url, asset)
        }
    }

    private nonisolated static func svgData(_ url: URL) async -> Data? {
        do {
            if url.isFileURL {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try handle.read(upToCount: svgLimit + 1)
            }
            let (bytes, response) = try await URLSession.shared.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  response.expectedContentLength <= svgLimit else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < svgLimit else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }

    private nonisolated static func read(_ url: URL) async -> Decoded? {
        let data: Data
        do {
            if url.isFileURL {
                data = try await Task.detached(priority: .utility) { try Data(contentsOf: url, options: .mappedIfSafe) }.value
            } else {
                let (responseData, response) = try await URLSession.shared.data(from: url)
                guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { return nil }
                data = responseData
            }
        } catch { return nil }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let bitmap = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            func dpi(_ key: CFString) -> CGFloat {
                let value = (props?[key] as? NSNumber)?.doubleValue ?? 96
                return value > 0 && value.isFinite ? value : 96
            }
            // WPF measures the embedded image in device-independent points. The
            // separately opened preview still renders the full pixel asset.
            let natural = NSSize(width: CGFloat(bitmap.width) * 96 / dpi(kCGImagePropertyDPIWidth),
                                 height: CGFloat(bitmap.height) * 96 / dpi(kCGImagePropertyDPIHeight))
            return Decoded(bitmap: bitmap, naturalSize: natural)
        }.value
    }

    func attachment(for picture: AIReadingPicture, attributes: [NSAttributedString.Key: Any],
                    resolved: Asset? = nil) -> NSTextAttachment {
        let asset = resolved ?? cache.object(forKey: picture.url as NSURL)
        picture.resolved = asset != nil
        if let image = asset?.image {
            return AIReadingPictureAttachment(image, maximumWidth: picture.maximumWidth,
                                             projectsFromBaseline: picture.projectsFromBaseline, naturalSize: asset?.naturalSize)
        }
        let status = asset == nil ? "正在读取图片" : "无法读取此图片格式或地址"
        // The label has its own line box. Copy the font and ink without
        // retaining the surrounding paragraph or the previous attachment.
        let typography = attributes.filter { key, _ in
            key == .font || key == .foregroundColor
        }
        let label = AIReadingTypography.chatText(picture.copyText + " · " + status, attributes: typography)
        let attachment = NSTextAttachment()
        attachment.attachmentCell = AIReadingPictureStatusCell(label, maximumWidth: picture.maximumWidth,
                                                               projectsFromBaseline: picture.projectsFromBaseline)
        return attachment
    }
}

final class AIReadingPictureStatusCell: NSTextAttachmentCell {
    private let label: NSAttributedString
    private let typesetter: CTTypesetter
    private let maximumWidth: CGFloat?
    let projectsFromBaseline: Bool
    private var lines: [CTLine] = []
    private var size = NSSize.zero
    var projectedSize: NSSize { size }
    private var measuredWidth: CGFloat = 0
    private var lineHeight = AIReadingTypography.lineHeight
    private var baseline = AIReadingPictureAttachment.proseBaseline

    init(_ label: NSAttributedString, maximumWidth: CGFloat?, projectsFromBaseline: Bool) {
        self.label = label
        typesetter = CTTypesetterCreateWithAttributedString(label)
        self.maximumWidth = maximumWidth
        self.projectsFromBaseline = projectsFromBaseline
        super.init()
    }

    required init(coder: NSCoder) { fatalError("UI-only picture status") }

    override func cellSize() -> NSSize {
        projectsFromBaseline ? NSSize(width: size.width, height: 1) : size
    }

    override func cellBaselineOffset() -> NSPoint {
        projectsFromBaseline ? .zero : NSPoint(x: 0, y: -size.height)
    }

    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect,
                            glyphPosition position: NSPoint, characterIndex index: Int) -> NSRect {
        let style = container.layoutManager?.textStorage?.attribute(.paragraphStyle, at: index,
                                                                    effectiveRange: nil) as? NSParagraphStyle
        let width: CGFloat
        let available: CGFloat
        let height: CGFloat
        if let block = style?.textBlocks.last {
            width = block.value(for: .width)
            // The table's inner Markdown reader uses its full document width
            // for wrapping. The cell still clips the visible picture status.
            available = container.containerSize.width
            height = 25
            baseline = AIReadingTypography.bodyCharacterBaseline
        } else {
            let inner = container.containerSize.width - 2 * container.lineFragmentPadding
            let leading = max(style?.headIndent ?? 0, style?.firstLineHeadIndent ?? 0)
            let tail = style?.tailIndent ?? 0
            width = (tail > 0 ? min(tail, inner) : inner + tail) - leading
            available = width
            height = AIReadingTypography.lineHeight
            baseline = AIReadingPictureAttachment.proseBaseline
        }
        let wrapWidth = max(1, min(maximumWidth ?? available, available))
        measure(width: wrapWidth, lineHeight: height)
        size.width = max(1, min(wrapWidth, width))
        return NSRect(origin: cellBaselineOffset(), size: cellSize())
    }

    private func measure(width: CGFloat, lineHeight: CGFloat) {
        guard width != measuredWidth || lineHeight != self.lineHeight else { return }
        measuredWidth = width
        self.lineHeight = lineHeight
        lines.removeAll(keepingCapacity: true)
        let characters = label.string as NSString
        var offset = 0
        while offset < label.length {
            let suggested = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
            let count = suggested > 0 ? suggested : characters.rangeOfComposedCharacterSequence(at: offset).length
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count)))
            offset += count
        }
        size = NSSize(width: width, height: CGFloat(lines.count) * lineHeight)
    }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        guard !projectsFromBaseline else { return }
        drawLabel(in: frame, flipped: controlView?.isFlipped ?? true)
    }

    func drawLabel(in frame: NSRect, flipped: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: frame)
        context.translateBy(x: frame.minX, y: flipped ? frame.minY : frame.maxY)
        if flipped { context.scaleBy(x: 1, y: -1) }
        context.textMatrix = .identity
        for (row, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 0, y: -baseline - CGFloat(row) * lineHeight)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}

final class AIReadingPictureAttachment: NSTextAttachment {
    let projectsFromBaseline: Bool
    static let proseBaseline: CGFloat = 22.175

    init(_ image: NSImage, maximumWidth: CGFloat? = nil, projectsFromBaseline: Bool = false, naturalSize: NSSize? = nil) {
        self.projectsFromBaseline = projectsFromBaseline
        super.init(data: nil, ofType: nil)
        self.image = image
        let size = projectsFromBaseline ? naturalSize ?? image.size : image.size
        let width = size.width
        let factor = width > 0 ? min(1, (maximumWidth ?? width) / width) : 1
        bounds = NSRect(x: 0, y: 0, width: width * factor, height: size.height * factor)
        if projectsFromBaseline { attachmentCell = PictureAnchorCell() }
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        if projectsFromBaseline, let textContainer {
            return NSRect(x: 0, y: 0, width: projectedWidth(in: textContainer, at: characterIndex), height: 1)
        }
        var width = line.width
        if let storage = textContainer?.layoutManager?.textStorage,
           characterIndex >= 0, characterIndex < storage.length,
           let paragraph = storage.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle {
            // TextKit's proposed fragment precedes the paragraph's indents.
            let trailing = paragraph.tailIndent > 0 ? min(line.width, paragraph.tailIndent) : line.width + paragraph.tailIndent
            width = trailing - max(paragraph.firstLineHeadIndent, paragraph.headIndent)
        }
        let factor = min(1, max(1, width) / bounds.width)
        return NSRect(x: 0, y: 0, width: bounds.width * factor, height: bounds.height * factor)
    }

    func projectedFrame(in textContainer: NSTextContainer, at character: Int, line: NSRect, glyph: NSPoint, baseline: CGFloat) -> NSRect {
        let width = max(1, max(80, projectedWidth(in: textContainer, at: character)))
        let factor = bounds.width > 0 ? min(1, width / bounds.width) : 1
        let height = bounds.height * factor
        return NSRect(x: line.minX + glyph.x, y: line.minY + baseline - height,
                      width: bounds.width * factor, height: height)
    }

    private func projectedWidth(in container: NSTextContainer, at character: Int) -> CGFloat {
        let storage = container.layoutManager?.textStorage
        let paragraph = storage.flatMap {
            character < $0.length ? $0.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle : nil
        }
        let inner = container.containerSize.width - 2 * container.lineFragmentPadding
        let leading = max(paragraph?.headIndent ?? 0, paragraph?.firstLineHeadIndent ?? 0)
        let tail = paragraph?.tailIndent ?? 0
        return max(1, (tail > 0 ? min(inner, tail) : inner + tail) - leading)
    }

    // The reader paints the actual image on the document canvas. The TextKit
    // attachment keeps its source/selection identity and only occupies a line.
    private final class PictureAnchorCell: NSTextAttachmentCell {
        override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
    }
}
