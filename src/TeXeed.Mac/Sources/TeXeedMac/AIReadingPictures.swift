import AppKit
import ImageIO

extension NSAttributedString.Key {
    static let texeedReadingPicture = Self("TeXeed.ReadingPicture")
    static let texeedPictureText = Self("TeXeed.PictureText")
    static let texeedHistoryPictureFlowBaseline = Self("TeXeed.HistoryPictureFlowBaseline")
}

@MainActor final class AIHistoryPictureSurface: NSButton {
    var onOpen: (() -> Void)?
    var onContext: (() -> NSMenu?)?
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

    func place(_ image: NSImage, full: NSRect, visible: NSRect, alternative: String) {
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
        addCursorRect(bounds, cursor: .pointingHand)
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

@MainActor final class AIReadingPicture: NSObject {
    let url: URL
    let alternative: String
    let maximumWidth: CGFloat?
    let anchoredHistory: Bool
    var resolved = false

    var copyText: String { "[图片] " + alternative }

    init(url: URL, alternative: String, maximumWidth: CGFloat? = nil, anchoredHistory: Bool = false) {
        self.url = url
        self.alternative = alternative
        self.maximumWidth = maximumWidth
        self.anchoredHistory = anchoredHistory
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
    private struct Decoded {
        let bitmap: CGImage
        let historySize: NSSize
    }

    final class Asset {
        let image: NSImage?
        let historySize: NSSize?

        fileprivate init(image: NSImage?, historySize: NSSize?) {
            self.image = image
            self.historySize = historySize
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
            let decoded = await Self.read(url)
            guard !Task.isCancelled, let self else { return }
            let cost = decoded.map { $0.bitmap.bytesPerRow * $0.bitmap.height } ?? 0
            let asset = Asset(image: decoded.map { NSImage(cgImage: $0.bitmap, size: .zero) }, historySize: decoded?.historySize)
            cache.setObject(asset, forKey: url as NSURL, cost: cost)
            loads.removeValue(forKey: url)
            onReady?(url, asset)
        }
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
            return Decoded(bitmap: bitmap, historySize: natural)
        }.value
    }

    func attachment(for picture: AIReadingPicture, attributes: [NSAttributedString.Key: Any],
                    resolved: Asset? = nil) -> NSTextAttachment {
        let asset = resolved ?? cache.object(forKey: picture.url as NSURL)
        picture.resolved = asset != nil
        if let image = asset?.image {
            return AIReadingPictureAttachment(image, maximumWidth: picture.maximumWidth,
                                             anchoredHistory: picture.anchoredHistory, historySize: asset?.historySize)
        }
        let status = asset == nil ? "正在读取图片" : "无法读取此图片格式或地址"
        let label = NSAttributedString(string: picture.copyText.trimmingCharacters(in: .whitespacesAndNewlines) + " · " + status, attributes: attributes)
        let size = NSSize(width: ceil(label.size().width), height: ceil(label.size().height))
        let image = NSImage(size: size, flipped: true) { rect in
            label.draw(in: rect)
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        return attachment
    }
}

final class AIReadingPictureAttachment: NSTextAttachment {
    let anchoredHistory: Bool
    static let historyBottomFromLineTop: CGFloat = 22.175

    init(_ image: NSImage, maximumWidth: CGFloat? = nil, anchoredHistory: Bool = false, historySize: NSSize? = nil) {
        self.anchoredHistory = anchoredHistory
        super.init(data: nil, ofType: nil)
        self.image = image
        let size = anchoredHistory ? historySize ?? image.size : image.size
        let width = size.width
        let factor = width > 0 ? min(1, (maximumWidth ?? width) / width) : 1
        bounds = NSRect(x: 0, y: 0, width: width * factor, height: size.height * factor)
        if anchoredHistory { attachmentCell = HistoryAnchorCell() }
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
        if anchoredHistory, let textContainer {
            return NSRect(x: 0, y: 0, width: historyWidth(in: textContainer, at: characterIndex), height: 1)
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

    func historyFrame(in textContainer: NSTextContainer, at character: Int, line: NSRect, glyph: NSPoint) -> NSRect {
        let width = max(1, max(80, historyWidth(in: textContainer, at: character)))
        let factor = bounds.width > 0 ? min(1, width / bounds.width) : 1
        let height = bounds.height * factor
        return NSRect(x: line.minX + glyph.x, y: line.minY + Self.historyBottomFromLineTop - height,
                      width: bounds.width * factor, height: height)
    }

    private func historyWidth(in container: NSTextContainer, at character: Int) -> CGFloat {
        let storage = container.layoutManager?.textStorage
        let paragraph = storage.flatMap {
            character < $0.length ? $0.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle : nil
        }
        let inner = container.containerSize.width - 2 * container.lineFragmentPadding
        let leading = max(paragraph?.headIndent ?? 0, paragraph?.firstLineHeadIndent ?? 0)
        let tail = paragraph?.tailIndent ?? 0
        return max(1, (tail > 0 ? min(inner, tail) : inner + tail) - leading)
    }

    // History paints the actual image on the document canvas. The TextKit
    // attachment keeps its source/selection identity and only occupies a line.
    private final class HistoryAnchorCell: NSTextAttachmentCell {
        override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
    }
}
