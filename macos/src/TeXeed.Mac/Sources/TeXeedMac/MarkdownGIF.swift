import AppKit
import ImageIO

/// ImageIO composites GIF patches and applies disposal before returning each canvas.
/// Keep a single image identity across Markdown reflow, caption edits and zoom.
@MainActor final class MarkdownGIF {
    let image: NSImage
    private final class Decoder: @unchecked Sendable {
        let source: CGImageSource
        let count: Int
        let repeats: Int
        init?(_ url: URL) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == "com.compuserve.gif",
                  CGImageSourceGetCount(source) > 1,
                  let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any],
                  let gif = properties[kCGImagePropertyGIFDictionary as String] as? [String: Any],
                  let w = gif[kCGImagePropertyGIFCanvasPixelWidth as String] as? Int,
                  let h = gif[kCGImagePropertyGIFCanvasPixelHeight as String] as? Int,
                  w > 0, h > 0, w <= 16_777_216 / h else { return nil }
            self.source = source
            count = CGImageSourceGetCount(source)
            if let loops = gif[kCGImagePropertyGIFLoopCount as String] as? Int {
                // ImageIO reports total plays, including the initial pass.
                repeats = loops == 0 ? -1 : loops - 1
            } else { repeats = 0 }
        }

        func frame(_ index: Int) -> (CGImage, TimeInterval)? {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let image = CGImageSourceCreateImageAtIndex(source, index, options),
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? 0.1
            CGImageSourceRemoveCacheAtIndex(source, index)
            return (image, delay <= 0.01 ? 0.1 : delay)
        }
    }

    private let decoder: Decoder
    private var repeats: Int
    private var delay: TimeInterval
    private var finished = false
    private var decoding = false
    private var timer: Timer?
    private weak var reader: NSView?
    private var regions = [NSRect]()
    weak var zoom: NSImageView?
    private(set) var index = 0
    var scheduled: Bool { timer != nil || decoding }

    init?(url: URL) {
        guard let decoder = Decoder(url), let (first, delay) = decoder.frame(0) else { return nil }
        self.decoder = decoder
        repeats = decoder.repeats
        self.delay = delay
        image = NSImage(size: NSSize(width: first.width, height: first.height))
        image.cacheMode = .never
        image.addRepresentation(NSBitmapImageRep(cgImage: first))
    }

    // Drawing renews the rectangles for one frame only. No display link or
    // polling survives removal of an image or switching to another document.
    func display(in view: NSView, rect: NSRect) {
        guard !finished else { return }
        reader = view
        if !regions.contains(rect) { regions.append(rect) }
        schedule()
    }

    func schedule() {
        guard !finished, !scheduled else { return }
        if index + 1 == decoder.count && repeats == 0 { finished = true; return }
        let tick = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
        RunLoop.main.add(tick, forMode: .modalPanel)
    }

    private func visible(_ view: NSView?) -> Bool {
        guard let view, let window = view.window, window.isVisible, !window.isMiniaturized,
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return false }
        return true
    }

    private func advance() {
        timer = nil
        if let reader, visible(reader) {
            regions = regions.filter { reader.visibleRect.intersects($0) }
        } else { regions.removeAll() }
        guard regions.count > 0 || visible(zoom) else { return }
        let next = (index + 1) % decoder.count
        decoding = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self, decoder] in
            let frame = decoder.frame(next)
            // AppKit's nested modal loop can defer the main dispatch queue.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) { [weak self] in
                MainActor.assumeIsolated { self?.commit(frame, at: next) }
            }
        }
    }

    private func commit(_ frame: (CGImage, TimeInterval)?, at next: Int) {
        decoding = false
        guard let (image, duration) = frame else { finished = true; return }
        if next == 0 && repeats > 0 { repeats -= 1 }
        index = next
        delay = duration
        for rep in self.image.representations { self.image.removeRepresentation(rep) }
        self.image.addRepresentation(NSBitmapImageRep(cgImage: image))
        for rect in regions { reader?.setNeedsDisplay(rect) }
        regions.removeAll(keepingCapacity: true)
        if visible(zoom) {
            zoom?.needsDisplay = true
            schedule()
        }
    }
}
