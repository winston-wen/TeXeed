import Foundation
import ImageIO

struct AIAttachmentThumbnailScope: Equatable {
    let root: String
    let conversationId: String
    var directoryIdentity: String? = nil
}

struct AIAttachmentThumbnailSource: Decodable, Sendable {
    let id: String
    let path: String?
    let base64: String?

    static func decode(_ sources: [Self]) async -> [String: CGImage] {
        let worker = Task.detached(priority: .utility) {
            var images: [String: CGImage] = [:]
            let inputOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            let thumbnailOptions = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: 72,
                                    kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            for item in sources {
                if Task.isCancelled { break }
                let imageSource: CGImageSource?
                if let path = item.path {
                    imageSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, inputOptions)
                } else if let base64 = item.base64, let bytes = Data(base64Encoded: base64) {
                    imageSource = CGImageSourceCreateWithData(bytes as CFData, inputOptions)
                } else { continue }
                if let imageSource, let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions) {
                    images[item.id] = image
                }
            }
            return images
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }
}
