import AppKit
import ImageIO

extension NSAttributedString.Key {
    static let texeedReadingPicture = Self("TeXeed.ReadingPicture")
    static let texeedPictureText = Self("TeXeed.PictureText")
}

@MainActor final class AIReadingPicture: NSObject {
    let url: URL
    let alternative: String
    let maximumWidth: CGFloat?
    var resolved = false

    var copyText: String { "[图片] " + alternative }

    init(url: URL, alternative: String, maximumWidth: CGFloat? = nil) {
        self.url = url
        self.alternative = alternative
        self.maximumWidth = maximumWidth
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
    final class Asset {
        let image: NSImage?

        init(_ bitmap: CGImage?) { image = bitmap.map { NSImage(cgImage: $0, size: .zero) } }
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
            let bitmap = await Self.read(url)
            guard !Task.isCancelled, let self else { return }
            let cost = bitmap.map { $0.bytesPerRow * $0.height } ?? 0
            let asset = Asset(bitmap)
            cache.setObject(asset, forKey: url as NSURL, cost: cost)
            loads.removeValue(forKey: url)
            onReady?(url, asset)
        }
    }

    private nonisolated static func read(_ url: URL) async -> CGImage? {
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
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }.value
    }

    func attachment(for picture: AIReadingPicture, attributes: [NSAttributedString.Key: Any],
                    resolved: Asset? = nil) -> NSTextAttachment {
        let asset = resolved ?? cache.object(forKey: picture.url as NSURL)
        picture.resolved = asset != nil
        if let image = asset?.image { return AIReadingPictureAttachment(image, maximumWidth: picture.maximumWidth) }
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
    init(_ image: NSImage, maximumWidth: CGFloat? = nil) {
        super.init(data: nil, ofType: nil)
        self.image = image
        let width = image.size.width
        let factor = width > 0 ? min(1, (maximumWidth ?? width) / width) : 1
        bounds = NSRect(x: 0, y: 0, width: width * factor, height: image.size.height * factor)
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: NSRect,
                                   glyphPosition position: NSPoint, characterIndex: Int) -> NSRect {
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
}
