import AppKit
import CoreGraphics
import Foundation

private struct Formula: Decodable {
    struct Slice: Decodable {
        let left: Double
        let width: Double
    }

    let source: String
    let asset: String
    let width: Double
    let height: Double
    let slices: [Slice]
}

private enum Failure: Error {
    case blank(String)
    case clipped(String, Int)
    case invalid(String)
}

@main struct AIInlineMathPixels {
    @MainActor static func main() throws {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let formulas = try JSONDecoder().decode([Formula].self, from: data)
        let scale = 4.0
        for formula in formulas where !formula.slices.isEmpty {
            let size = NSSize(width: formula.width, height: formula.height)
            guard let image = NSImage(data: Data(formula.asset.utf8)) else { throw Failure.invalid(formula.source) }
            let bounds = NSRect(origin: .zero, size: size)
            func paint(_ pieces: [Formula.Slice]) throws -> [UInt8] {
                let width = Int(ceil(size.width * scale))
                let height = Int(ceil(size.height * scale))
                guard let raw = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let bytes = raw.data else { throw Failure.invalid(formula.source) }
                raw.clear(CGRect(x: 0, y: 0, width: width, height: height))
                raw.scaleBy(x: scale, y: scale)
                let saved = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: raw, flipped: false)
                defer { NSGraphicsContext.current = saved }
                if pieces.isEmpty {
                    raw.clip(to: bounds)
                    image.draw(in: bounds)
                }
                for slice in pieces {
                    raw.saveGState()
                    raw.translateBy(x: slice.left, y: 0)
                    raw.clip(to: CGRect(x: 0, y: 0, width: slice.width, height: size.height))
                    // Keep the AppKit destination fixed so fractional origins do not snap.
                    raw.translateBy(x: -slice.left, y: 0)
                    image.draw(in: bounds)
                    raw.restoreGState()
                }
                let storage = bytes.assumingMemoryBound(to: UInt8.self)
                return stride(from: 3, to: width * height * 4, by: 4).map { storage[$0] }
            }
            let original = try paint([])
            let clipped = try paint(formula.slices)
            guard original.contains(where: { $0 > 100 }) else { throw Failure.blank(formula.source) }
            let substantial = zip(original, clipped).reduce(into: 0) { total, pair in
                if abs(Int(pair.0) - Int(pair.1)) > 4 { total += 1 }
            }
            guard substantial == 0 else { throw Failure.clipped(formula.source, substantial) }
        }
        print("PASS: native SVG raster alpha matches clipped formula pieces")
    }
}
