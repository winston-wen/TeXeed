import AppKit

@main private enum SourceCost {
    static func main() throws {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let rectangle = CGRect(x: 325.021, y: 120.458, width: 213.958, height: 267.083)
        let variants = ["page", "pageAndCrop"]
        var retained = 0.0
        var samples: [[String: Any]] = []
        for round in 0..<44 {
            for variant in (round % 2 == 0 ? variants : variants.reversed()) {
                let region = variant == "pageAndCrop" ? rectangle : nil
                let start = DispatchTime.now().uptimeNanoseconds
                let source = try PDFPrintSource(data: bytes, title: "test", readingPage: 1, visiblePageRect: region)
                let duration = DispatchTime.now().uptimeNanoseconds - start
                precondition(source.readingPage == 1 && (source.visibleRegion != nil) == (region != nil))
                retained += Double(source.visibleRegion?.width ?? CGFloat(source.sizes.count))
                samples.append(["round": round, "variant": variant, "warmup": round < 4, "nanoseconds": duration])
            }
        }
        let output = try JSONSerialization.data(withJSONObject: ["observedWidths": retained, "samples": samples], options: [.sortedKeys])
        print(String(decoding: output, as: UTF8.self))
    }
}
