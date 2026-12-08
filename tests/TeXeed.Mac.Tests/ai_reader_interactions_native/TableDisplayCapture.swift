import AppKit
import CoreMedia
import ScreenCaptureKit

/// Samples the table header and horizontal rail from the fixture window's composited output.
final class TableDisplayCapture: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Sample {
        let displayTime: Double
        let fingerprint: UInt64
    }

    private let strips: [CGRect]
    private let lock = NSLock()
    private var samples: [Sample] = []
    private var stream: SCStream?

    private init(strips: [CGRect]) {
        self.strips = strips
    }

    static var hostTime: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    @MainActor static func start(window: NSWindow, table: NSView, rail: NSView) async throws -> TableDisplayCapture {
        guard CGPreflightScreenCaptureAccess(), let screen = window.screen,
              window.occlusionState.contains(.visible) else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "The isolated fixture window needs a visible display and existing screen capture access."])
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let source = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }),
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == screenNumber.uint32Value }) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "The capture server could not find the fixture window or its display."])
        }
        let scale = screen.backingScaleFactor
        func strip(in view: NSView, top: CGFloat, height: CGFloat) -> CGRect {
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            return CGRect(x: frame.minX - screen.frame.minX + 6,
                          y: screen.frame.maxY - frame.maxY + top,
                          width: frame.width - 12, height: height)
        }
        let strips = [strip(in: table, top: 5, height: 37), strip(in: rail, top: 3, height: 6)]
        let crop = strips[0].union(strips[1]).integral
        let output = TableDisplayCapture(strips: strips.map {
            $0.offsetBy(dx: -crop.minX, dy: -crop.minY).applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        })
        let filter = SCContentFilter(display: display, including: [source])
        let options = SCStreamConfiguration()
        options.sourceRect = crop
        options.width = Int(crop.width * scale)
        options.height = Int(crop.height * scale)
        options.minimumFrameInterval = CMTime(value: 1, timescale: Int32(screen.maximumFramesPerSecond))
        options.queueDepth = 4
        options.pixelFormat = kCVPixelFormatType_32BGRA
        options.ignoreShadowsSingleWindow = true
        options.showsCursor = false
        let stream = SCStream(filter: filter, configuration: options, delegate: nil)
        output.stream = stream
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "TeXeed.ReaderProbe.TableDisplay"))
        try await stream.startCapture()
        return output
    }

    @MainActor func stop() async throws {
        guard let stream else { return }
        self.stream = nil
        try await stream.stopCapture()
        try stream.removeStreamOutput(self, type: .screen)
    }

    func frames(from start: Double, until end: Double) -> [Sample] {
        lock.withLock { samples.filter { $0.displayTime >= start && $0.displayTime < end } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = sample.imageBuffer,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = metadata.first?[.status] as? Int,
              let displayTime = metadata.first?[.displayTime] as? NSNumber,
              status == SCFrameStatus.complete.rawValue || status == SCFrameStatus.started.rawValue,
              strips.allSatisfy({ $0.maxX <= CGFloat(CVPixelBufferGetWidth(buffer)) && $0.maxY <= CGFloat(CVPixelBufferGetHeight(buffer)) }),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var fingerprint: UInt64 = 14695981039346656037
        for region in strips {
            for y in stride(from: Int(region.minY), to: Int(region.maxY), by: 3) {
                let row = base.advanced(by: y * rowBytes)
                for x in stride(from: Int(region.minX), to: Int(region.maxX), by: 3) {
                    fingerprint = (fingerprint ^ UInt64(row[x * 4 + 1])) &* 1099511628211
                }
            }
        }
        let captured = Sample(displayTime: CMClockMakeHostTimeFromSystemUnits(displayTime.uint64Value).seconds,
                              fingerprint: fingerprint)
        lock.withLock { samples.append(captured) }
    }
}
