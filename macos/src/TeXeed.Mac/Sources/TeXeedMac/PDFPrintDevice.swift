import AppKit
import ApplicationServices
import CUPS
import PDFKit

@MainActor
enum PDFPrintDevice {
    struct Profile {
        let layout: PDFPrintLayout
        fileprivate let info: NSPrintInfo

        func copySettings() -> NSPrintInfo? { info.copy() as? NSPrintInfo }
    }

    static func queueID(for name: String) -> String? {
        guard let printer = NSPrinter(name: name) else { return nil }
        let info = NSPrintInfo(dictionary: [:])
        info.printer = printer
        var current: PMPrinter?
        guard PMSessionGetCurrentPrinter(OpaquePointer(info.pmPrintSession()), &current) == noErr, let current,
              let identifier = PMPrinterGetID(current) else { return nil }
        return identifier as String
    }

    nonisolated static func automaticDuplexModes(queueID: String) -> [PDFPrintDuplex] {
        guard let destination = cupsGetNamedDest(nil, queueID, nil) else { return [] }
        defer { cupsFreeDests(1, destination) }
        guard let capabilities = cupsCopyDestInfo(nil, destination) else { return [] }
        defer { cupsFreeDestInfo(capabilities) }
        let options: [(PDFPrintDuplex, String)] = [
            (.automaticLongEdge, "two-sided-long-edge"),
            (.automaticShortEdge, "two-sided-short-edge")
        ]
        return options.compactMap { mode, side in
            cupsCheckDestSupported(nil, destination, capabilities, "sides", side) != 0 ? mode : nil
        }
    }

    static func profile(for request: PDFPrintPaperRequest, printer name: String, template: NSPrintInfo?) throws -> Profile {
        guard let printer = NSPrinter(name: name) else { throw PDFPrintIssue(message: "所选打印机不可用。") }
        let info = ((template ?? NSPrintInfo.shared).copy() as? NSPrintInfo) ?? NSPrintInfo(dictionary: [:])
        info.printer = printer
        info.orientation = .portrait
        info.paperSize = CGSize(width: request.portraitWidth, height: request.portraitHeight)
        info.orientation = request.landscape ? .landscape : .portrait
        info.scalingFactor = 1
        var changed: DarwinBoolean = false
        try PDFPrintSpoolJob.check(PMSessionValidatePageFormat(OpaquePointer(info.pmPrintSession()), OpaquePointer(info.pmPageFormat()), &changed),
                                   "验证纸张和方向")
        info.updateFromPMPageFormat()
        let actual = info.paperSize
        let oriented = (request.landscape && actual.width < actual.height) || (!request.landscape && actual.width > actual.height)
            ? CGSize(width: actual.height, height: actual.width) : actual
        let imageable = info.imageablePageBounds.intersection(CGRect(origin: .zero, size: oriented))
        guard !imageable.isNull, imageable.width >= 1, imageable.height >= 1 else {
            throw PDFPrintIssue(message: "打印机未提供有效的可打印区域。")
        }
        let printable = CGRect(x: imageable.minX, y: oriented.height - imageable.maxY, width: imageable.width, height: imageable.height)
        return Profile(layout: PDFPrintLayout(paper: oriented, printable: printable), info: info)
    }

    static func job(title: String, profiles: [Profile], faces: [PDFPrintFace], duplex: PDFPrintDuplex,
                    resolution: Int? = nil) throws -> PDFPrintSpoolJob {
        guard let first = faces.first, let firstProfile = profiles.first(where: { $0.layout.paper == first.layout.paper }) else {
            throw PDFPrintIssue(message: "没有可用的打印机纸张配置。")
        }
        let info = firstProfile.info.copy() as! NSPrintInfo
        info.jobDisposition = .spool
        let session = OpaquePointer(info.pmPrintSession())
        let settings = OpaquePointer(info.pmPrintSettings())
        let formats = try faces.map { face -> OpaquePointer in
            guard let profile = profiles.first(where: { $0.layout.paper == face.layout.paper }) else {
                throw PDFPrintIssue(message: "未验证这一面的纸张尺寸。")
            }
            return OpaquePointer(profile.info.pmPageFormat())
        }
        try PDFPrintSpoolJob.check(PMSessionSetDestination(session, settings, PMDestinationType(kPMDestinationPrinter), nil, nil), "选择打印输出")
        try PDFPrintSpoolJob.check(PMPrintSettingsSetJobName(settings, title as CFString), "设置任务标题")
        try PDFPrintSpoolJob.check(PMSetCopies(settings, 1, false), "设置打印份数")
        try PDFPrintSpoolJob.check(PMSetCollate(settings, false), "设置逐份打印")
        // Each face has already been imposed by TeXeed. Keep the driver's preset on the original print info.
        let one = NSNumber(value: 1)
        try PDFPrintSpoolJob.check(PMPrintSettingsSetValue(settings, kPMLayoutNUpStr as CFString, kCFBooleanFalse, false), "关闭驱动拼版")
        try PDFPrintSpoolJob.check(PMPrintSettingsSetValue(settings, kPMLayoutRowsStr as CFString, one, false), "设置每张纸为一行")
        try PDFPrintSpoolJob.check(PMPrintSettingsSetValue(settings, kPMLayoutColumnsStr as CFString, one, false), "设置每张纸为一列")
        let desired = PMDuplexMode(duplex == .automaticLongEdge ? kPMDuplexNoTumble : duplex == .automaticShortEdge ? kPMDuplexTumble : kPMDuplexNone)
        try PDFPrintSpoolJob.check(PMSetDuplex(settings, desired), "设置双面打印")
        if let resolution {
            var printer: PMPrinter?
            if PMSessionGetCurrentPrinter(session, &printer) == noErr, let printer {
                // Resolution is a device preference. Drivers without this capability keep their default.
                var requested = PMResolution(hRes: Double(resolution), vRes: Double(resolution))
                _ = PMPrinterSetOutputResolution(printer, settings, &requested)
            }
        }
        var changed: DarwinBoolean = false
        try PDFPrintSpoolJob.check(PMSessionValidatePrintSettings(session, settings, &changed), "验证打印设置")
        var nUp: Unmanaged<CFTypeRef>?
        if PMPrintSettingsGetValue(settings, kPMLayoutNUpStr as CFString, &nUp) == noErr,
           (nUp?.takeUnretainedValue() as? NSNumber)?.boolValue == true {
            throw PDFPrintIssue(message: "打印机保留了驱动拼版。请在打印机属性中将每张纸设为一页。")
        }
        var actual = PMDuplexMode(kPMDuplexNone)
        try PDFPrintSpoolJob.check(PMGetDuplex(settings, &actual), "读取实际双面设置")
        guard actual == desired else {
            throw PDFPrintIssue(message: duplex.isAutomatic ? "打印机拒绝了所选自动双面，请改用手动双面。" : "打印机未接受单面设置。")
        }
        try PDFPrintSpoolJob.check(PMSetPageRange(settings, 1, UInt32(faces.count)), "设置输出页数")
        try PDFPrintSpoolJob.check(PMSetFirstPage(settings, 1, false), "设置起始面")
        try PDFPrintSpoolJob.check(PMSetLastPage(settings, UInt32(faces.count), false), "设置结束面")
        return PDFPrintSpoolJob(info: info, profiles: profiles, session: session, settings: settings, formats: formats,
                                papers: faces.map(\.layout.paper))
    }
}

// Created on the main actor and handed to one worker. Retained NSPrintInfo objects
// keep the borrowed Core Printing handles alive until the job is fully submitted.
final class PDFPrintSpoolJob: @unchecked Sendable {
    private let info: NSPrintInfo
    private let profiles: [PDFPrintDevice.Profile]
    private let session: OpaquePointer
    private let settings: OpaquePointer
    private let formats: [OpaquePointer]
    private let papers: [CGSize]

    fileprivate init(info: NSPrintInfo, profiles: [PDFPrintDevice.Profile], session: OpaquePointer, settings: OpaquePointer,
                     formats: [OpaquePointer], papers: [CGSize]) {
        self.info = info
        self.profiles = profiles
        self.session = session
        self.settings = settings
        self.formats = formats
        self.papers = papers
    }

    func submit(pdf url: URL) throws {
        guard let document = CGPDFDocument(url as CFURL), let first = formats.first, document.numberOfPages == formats.count else {
            throw PDFPrintIssue(message: "已排版 PDF 与打印配置不符。")
        }
        try Task.checkCancellation()
        try Self.check(PMSessionBeginCGDocumentNoDialog(session, settings, first), "打开系统打印任务")
        do {
            for (index, format) in formats.enumerated() {
                try Task.checkCancellation()
                guard let page = document.page(at: index + 1) else { throw PDFPrintIssue(message: "无法读取第 \(index + 1) 个输出面。") }
                try Self.check(PMSessionBeginPageNoDialog(session, format, nil), "开始第 \(index + 1) 面")
                do {
                    var handle: Unmanaged<CGContext>?
                    try Self.check(PMSessionGetCGGraphicsContext(session, &handle), "获取打印绘图环境")
                    guard let context = handle?.takeUnretainedValue() else { throw PDFPrintIssue(message: "打印机未返回绘图环境。") }
                    let paper = CGRect(origin: .zero, size: papers[index])
                    context.saveGState()
                    context.clip(to: paper)
                    context.concatenate(page.getDrawingTransform(.mediaBox, rect: paper, rotate: 0, preserveAspectRatio: false))
                    context.drawPDFPage(page)
                    context.restoreGState()
                } catch {
                    _ = PMSessionSetError(session, OSStatus(kPMCancel))
                    _ = PMSessionEndPageNoDialog(session)
                    throw error
                }
                try Self.check(PMSessionEndPageNoDialog(session), "提交第 \(index + 1) 面")
            }
        } catch {
            _ = PMSessionSetError(session, OSStatus(kPMCancel))
            _ = PMSessionEndDocumentNoDialog(session)
            throw error
        }
        try Self.check(PMSessionEndDocumentNoDialog(session), "提交系统打印任务")
    }

    fileprivate static func check(_ status: OSStatus, _ action: String) throws {
        if status == OSStatus(kPMCancel) { throw CancellationError() }
        if status != 0 { throw PDFPrintIssue(message: "\(action)失败（系统打印错误 \(status)）。") }
    }
}
