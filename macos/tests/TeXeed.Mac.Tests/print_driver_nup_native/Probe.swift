import AppKit
import ApplicationServices
import CoreGraphics

@main @MainActor enum DriverNUpProbe {
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    private static var destination: URL?
    private static var appliedTicket: String?
    private static var driverQuadruple = true
    private static let markerKey = "org.texeed.test.DriverOption" as CFString

    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let arguments = CommandLine.arguments
        let sourceURL = URL(fileURLWithPath: arguments[1])
        let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let baseline = arguments.contains("--baseline")
        driverQuadruple = !arguments.contains("--default-driver")
        let source = try PDFPrintSource(data: Data(contentsOf: sourceURL), title: "同一份三页彩色 PDF", readingPage: 0,
                                        visiblePageRect: nil, originalURL: sourceURL)
        var settings = PDFPrintOptions()
        settings.mode = .multiple
        settings.nUp = 2
        settings.dpi = 150
        let sizes = source.sizes
        let pages = try PDFPrintPlan.pages(count: sizes.count, readingPage: source.readingPage, options: settings)
        let request = PDFPrintPlan.configuredPaper(for: sizes[pages[0]], options: settings)
        let info = try profileInfo(request)
        let initial = try layoutValues(OpaquePointer(info.pmPrintSettings()))
        let profile = PDFPrintDevice.fixtureProfile(info: info, request: request)
        let planned = try PDFPrintPlan.build(sizes: sizes, pages: pages, options: settings, visibleRegion: nil) { _ in profile.layout }
        try check(planned.map { $0.items.map(\.page) } == [[0, 1], [2]], "Expected two real TeXeed imposition faces")
        let prepared = folder.appendingPathComponent("texeed-layout.pdf")
        let output = folder.appendingPathComponent("system-output.pdf")
        destination = output
        try PDFPrintDocument.write(source: source, faces: planned, options: settings, to: prepared)
        let before = try summarize(prepared)
        try check(before.count == 2 && before[0].red > 0 && before[0].blue > 0 && before[1].green > 0,
                  "The actual workflow lost a source face before the system job")
        let heapAtStart = heap()
        let clock = ContinuousClock()
        let start = clock.now
        let job = try PDFPrintDevice.job(title: source.title, profiles: [profile], faces: planned, duplex: .single)
        try job.submit(pdf: prepared)
        let time = start.duration(to: clock.now).components
        let elapsed = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        let delta = heap() - heapAtStart
        let ticket = try require(appliedTicket, "Missing effective destination ticket")
        let printed = try summarize(output)
        let configured = try layoutValues(OpaquePointer(info.pmPrintSettings()))
        try check(configured == initial, "TeXeed changed the source print preset")
        try check(ticket.contains("sides=one-sided") && ticket.contains("copies=1") && ticket.contains("collate=False") &&
                  ticket.contains("org.texeed.test.DriverOption"), "An unrelated job setting was lost")
        if baseline && driverQuadruple {
            try check(ticket.contains("number-up=4") && printed.count == 1 && printed[0].red > 0 && printed[0].blue > 0 && printed[0].green > 0,
                      "Baseline did not combine two TeXeed faces onto one sheet")
        } else {
            try check(!ticket.contains("number-up=4") && printed.count == 2, "The driver combined prepared faces")
            // The first source page also has a small printable green annotation.
            try check(printed[0].red > 200 && printed[0].blue > 200 && printed[0].green < 32 && printed[1].green > 200 &&
                      printed[1].red == 0 && printed[1].blue == 0, "Color samples did not preserve physical face order")
            try check(abs(printed[0].width - before[0].width) < 1 && abs(printed[0].height - before[0].height) < 1,
                      "Printing changed the verified paper dimensions")
        }
        let result = Sample(driverPreset: initial, driverPresetAfter: configured, outputOptions: ticket.split(separator: " ").map(String.init)
                            .filter { ["number-up", "PMLayout", "sides=", "copies=", "collate=", "DriverOption"].contains(where: $0.contains) },
                            prepared: before, system: printed, submissionMS: elapsed, netLiveHeap: delta, visibleControls: 0)
        let data = try JSONEncoder().encode(result)
        print(String(decoding: data, as: UTF8.self))
    }

    private struct Sheet: Codable {
        let width: CGFloat
        let height: CGFloat
        let red: Int
        let blue: Int
        let green: Int
    }

    private struct Sample: Codable {
        let driverPreset: [Int]
        let driverPresetAfter: [Int]
        let outputOptions: [String]
        let prepared: [Sheet]
        let system: [Sheet]
        let submissionMS: Double
        let netLiveHeap: Int
        let visibleControls: Int
    }

    private static func summarize(_ file: URL) throws -> [Sheet] {
        let pdf = try require(CGPDFDocument(file as CFURL), "Missing locally printed PDF")
        let dimension = 96
        return try (1...pdf.numberOfPages).map { number in
            let page = try require(pdf.page(at: number), "Missing emitted PDF face")
            let box = page.getBoxRect(.mediaBox)
            let context = try require(CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8, bytesPerRow: dimension * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "Missing raster context")
            let target = CGRect(x: 0, y: 0, width: dimension, height: dimension)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(target)
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: target, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
            let pixels = try require(context.data?.assumingMemoryBound(to: UInt8.self), "Missing raster bytes")
            var red = 0, green = 0, blue = 0
            for index in 0..<(dimension * dimension) {
                let r = pixels[index * 4], g = pixels[index * 4 + 1], b = pixels[index * 4 + 2]
                if r > 180 && g < 64 && b < 64 { red += 1 }
                if b > 180 && g < 64 && r < 64 { blue += 1 }
                if g > 110 && g > r && g > b && r < 64 && b < 64 { green += 1 }
            }
            return Sheet(width: box.width, height: box.height, red: red, blue: blue, green: green)
        }
    }

    private static func profileInfo(_ request: PDFPrintPaperRequest) throws -> NSPrintInfo {
        let info = NSPrintInfo(dictionary: [:])
        let session = OpaquePointer(info.pmPrintSession())
        let settings = OpaquePointer(info.pmPrintSettings())
        let printer = try generic(in: session)
        defer { PMRelease(UnsafeRawPointer(printer)) }
        try system(PMSessionDefaultPrintSettings(session, settings), "initialize fixture settings")
        try system(PMSessionDefaultPageFormat(session, OpaquePointer(info.pmPageFormat())), "initialize fixture format")
        info.updateFromPMPageFormat()
        info.orientation = .portrait
        info.paperSize = CGSize(width: request.portraitWidth, height: request.portraitHeight)
        info.orientation = request.landscape ? .landscape : .portrait
        info.scalingFactor = 1
        if driverQuadruple {
            try system(PMPrintSettingsSetValue(settings, kPMLayoutNUpStr as CFString, kCFBooleanTrue, false), "fixture N-up switch")
            let two = NSNumber(value: 2)
            try system(PMPrintSettingsSetValue(settings, kPMLayoutRowsStr as CFString, two, false), "fixture layout rows")
            try system(PMPrintSettingsSetValue(settings, kPMLayoutColumnsStr as CFString, two, false), "fixture layout columns")
        }
        try system(PMPrintSettingsSetValue(settings, markerKey, "preserve" as CFString, false), "fixture unrelated option")
        return info
    }

    static func redirect(session: PMPrintSession, settings: PMPrintSettings) throws {
        let printer = try generic(in: session)
        defer { PMRelease(UnsafeRawPointer(printer)) }
        let destination = try require(destination, "Missing fixture file destination")
        try system(PMSessionSetDestination(session, settings, PMDestinationType(kPMDestinationFile), "application/pdf" as CFString,
                                           destination as CFURL), "redirect to local fixture PDF")
        try checkDestination(session, settings)
    }

    static func record(session: PMPrintSession, settings: PMPrintSettings, format: PMPageFormat) throws {
        try checkDestination(session, settings)
        var current: PMPrinter?
        try system(PMSessionGetCurrentPrinter(session, &current), "read local fixture printer")
        let printer = try require(current, "Missing generic printer")
        var options: UnsafeMutablePointer<CChar>?
        try system(PMPrintSettingsToOptionsWithPrinterAndPageFormat(settings, printer, format, &options), "convert validated spool settings")
        let result = try require(options, "Missing effective CUPS options")
        defer { free(result) }
        appliedTicket = String(cString: result)
    }

    private static func generic(in session: PMPrintSession) throws -> PMPrinter {
        var value: PMPrinter?
        try system(PMCreateGenericPrinter(&value), "create an unregistered generic printer")
        let printer = try require(value, "Missing generic printer")
        try system(PMSessionSetCurrentPMPrinter(session, printer), "select the unregistered generic printer")
        return printer
    }

    private static func checkDestination(_ session: PMPrintSession, _ settings: PMPrintSettings) throws {
        var type = PMDestinationType(kPMDestinationInvalid)
        try system(PMSessionGetDestinationType(session, settings, &type), "read actual destination")
        try check(type == PMDestinationType(kPMDestinationFile), "Fixture must never submit to a queue")
    }

    private static func layoutValues(_ settings: PMPrintSettings) throws -> [Int] {
        try check(value(settings, markerKey) as? String == "preserve", "Missing unrelated fixture option")
        return [kPMLayoutNUpStr, kPMLayoutRowsStr, kPMLayoutColumnsStr].map {
            (value(settings, $0 as CFString) as? NSNumber)?.intValue ?? -1
        }
    }

    private static func value(_ settings: PMPrintSettings, _ key: CFString) -> CFTypeRef? {
        var value: Unmanaged<CFTypeRef>?
        guard PMPrintSettingsGetValue(settings, key, &value) == noErr else { return nil }
        return value?.takeUnretainedValue()
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func system(_ status: OSStatus, _ phase: String) throws {
        if status != noErr { throw Failure("\(phase): \(status)") }
    }

    private static func require<T>(_ object: T?, _ message: String) throws -> T {
        guard let object else { throw Failure(message) }
        return object
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
