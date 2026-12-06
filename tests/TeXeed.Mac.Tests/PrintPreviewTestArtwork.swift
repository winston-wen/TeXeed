import CoreGraphics
import Foundation

#if TEXEED_VECTOR_PRINT_PROBE
typealias PrintPreviewTestArtwork = PDFPrintArtwork
#else
typealias PrintPreviewTestArtwork = CGImage
#endif

func drawPrintPreviewForPixelTest(_ artwork: PrintPreviewTestArtwork, in bounds: CGRect, to context: CGContext) {
    #if TEXEED_VECTOR_PRINT_PROBE
    artwork.draw(in: bounds, to: context)
    #else
    context.draw(artwork, in: bounds)
    #endif
}

// Match the historical preview sampling grid. These pixels never feed the production view.
func printPreviewPixelTestSize(_ artwork: PrintPreviewTestArtwork, dpi: CGFloat) -> (width: Int, height: Int) {
    #if TEXEED_VECTOR_PRINT_PROBE
    let paper = artwork.size
    let pixels = dpi <= 120 ? 4.0 * 1024 * 1024 : 32.0 * 1024 * 1024
    let scale = min(dpi / 72, sqrt(pixels / (paper.width * paper.height)), 10_000 / max(paper.width, paper.height))
    return (max(1, Int(floor(paper.width * scale))), max(1, Int(floor(paper.height * scale))))
    #else
    return (artwork.width, artwork.height)
    #endif
}

func printPreviewColorPixelTestBytes(_ artwork: PrintPreviewTestArtwork) -> Data? {
    #if TEXEED_VECTOR_PRINT_PROBE
    let (width, height) = printPreviewPixelTestSize(artwork, dpi: 120)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)
                                    ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let bytes = context.data else { return nil }
    drawPrintPreviewForPixelTest(artwork, in: CGRect(x: 0, y: 0, width: width, height: height), to: context)
    return Data(bytes: bytes, count: context.bytesPerRow * height)
    #else
    guard let bytes = artwork.dataProvider?.data else { return nil }
    return bytes as Data
    #endif
}
