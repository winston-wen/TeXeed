import AppKit
import CoreGraphics

@MainActor @main struct PrintShortcutProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Job {
        let url: URL
        let faces: [PDFPrintFace]
    }
    static var destination: URL!
    static var jobs: [Job] = []
    static var checksPixels = true

    static func record(source: PDFPrintSource, faces: [PDFPrintFace], settings: PDFPrintOptions) async throws {
        let url = destination.appendingPathComponent("job-\(jobs.count+1).pdf")
        try await Task.detached { try PDFPrintDocument.write(source: source, faces: faces, options: settings, to: url) }.value
        jobs.append(Job(url: url, faces: faces))
        if jobs.count == 2 && checksPixels {
            let unrotated = faces.map { face in
                var copy = face
                copy.rotate180 = false
                return copy
            }
            let reference = destination.appendingPathComponent("unrotated-reference.pdf")
            try await Task.detached { try PDFPrintDocument.write(source: source, faces: unrotated, options: settings, to: reference) }.value
        }
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
                checksPixels = !CommandLine.arguments.contains("--measure")
                let evidence = try await run(URL(fileURLWithPath: CommandLine.arguments[1]), action: CommandLine.arguments[3],
                                             baseline: CommandLine.arguments.contains("--baseline"))
                print(String(decoding: try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ fixture: URL, action: String, baseline: Bool) async throws -> [String: Any] {
        let app = NSApplication.shared
        try check(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited), "Cannot prohibit activation")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        func checkForeground() throws {
            try check(app.activationPolicy() == .prohibited && !app.isActive &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                "External foreground changed or the probe activated")
        }
        let source = try PDFPrintSource(data: Data(contentsOf: fixture), title: "MixedColors", readingPage: 0,
                                        visiblePageRect: nil, originalURL: fixture)
        let owner = TeXeedWindow(contentRect: NSRect(x: -4000, y: 0, width: 890, height: 680),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        owner.isReleasedWhenClosed = false
        owner.orderBack(nil)
        defer { owner.close() }
        AdvancedPrintWindow.open(source: source, owner: owner)
        let window = try need(owner.attachedSheet, "No native Advanced Print")
        let controller = try need(window.windowController as? AdvancedPrintWindow, "No print controller")
        defer {
            if let child = window.attachedSheet { window.endSheet(child, returnCode: .cancel) }
            if owner.attachedSheet === window { owner.endSheet(window) }
            controller.close()
        }
        let controls = views(window.contentView).compactMap { $0 as? NSControl }
        func button(_ title: String) throws -> NSButton {
            try need(controls.compactMap { $0 as? NSButton }.first { $0.title == title }, title)
        }
        let printButton = try button("打印")
        try await wait("Print ready") { printButton.isEnabled }
        try checkForeground()
        let range = try need(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "指定页码范围" }, "range")
        let copies = try need(property("copies", on: controller) as NSTextField?, "copies")
        func enter(_ text: String, in field: NSTextField) throws {
            try check(window.makeFirstResponder(field), "Could not focus print field")
            let editor = try need(field.currentEditor() as? NSTextView, "field editor")
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            window.makeFirstResponder(nil)
        }
        try enter("3,1,2", in: range)
        try enter("2", in: copies)
        let collate = try button("逐份打印")
        collate.state = .off
        _ = collate.sendAction(collate.action, to: collate.target)
        let duplex = try need(controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("手动 · 短边") }, "manual short edge")
        duplex.selectItem(withTitle: "手动 · 短边")
        _ = duplex.sendAction(duplex.action, to: duplex.target)
        try await wait("Manual settings") {
            guard let opts: PDFPrintOptions = property("options", on: controller) else { return false }
            return opts.duplex == .manualShortEdge && opts.copies == 2 && !opts.collate && opts.range == "3,1,2" && printButton.isEnabled
        }
        let printAction = try need(printButton.action, "print action")
        let refeedStart = ProcessInfo.processInfo.systemUptime
        try check(app.sendAction(printAction, to: printButton.target, from: printButton), "Print action did not dispatch")
        try await wait("Paper refeed sheet") { window.attachedSheet != nil && jobs.count == 1 }
        let refeedMs = (ProcessInfo.processInfo.systemUptime - refeedStart) * 1_000
        let child = try need(window.attachedSheet, "no refeed sheet")
        child.alphaValue = 0
        try checkForeground()
        let fields = views(child.contentView).compactMap { $0 as? NSButton }
        let reverse = try need(fields.first { $0.title == "背面逆序" }, "reverse backs")
        let rotate = try need(fields.first { $0.title == "背面旋转 180°" }, "rotate backs")
        let approve = try need(fields.first { $0.title == "打印背面" }, "approve backs")
        let cancel = try need(fields.first { $0.title == "取消背面" }, "cancel backs")
        try check(reverse.state == .on && rotate.state == .on, "Short edge did not offer reverse and rotation by default")
        let texts = views(child.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        try check(texts.contains { $0.contains("4 张纸") && $0.contains("短边") }, "Wrong paper count or edge in the prompt")
        try check(pages(jobs[0]) == [3,3,2,2] && jobs[0].faces.allSatisfy { !$0.rotate180 }, "Wrong front grouping")
        child.contentView?.layoutSubtreeIfNeeded()
        let controlsBefore = views(child.contentView).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
        var keyEquivalentHandled: Bool?
        var escapeClosed: Bool?
        let heapBefore = heapBytes()
        let actionStart = ProcessInfo.processInfo.systemUptime
        if action == "confirm" {
            approve.performClick(nil)
        } else if action == "cancel" {
            cancel.performClick(nil)
        } else {
            let escape = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: child.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53), "Escape")
            let handled = child.performKeyEquivalent(with: escape)
            keyEquivalentHandled = handled
            if !handled { child.sendEvent(escape) }
            try await Task.sleep(for: .milliseconds(200))
            escapeClosed = window.attachedSheet == nil
            try check(escapeClosed == !baseline && handled == !baseline, "Unexpected Escape handling")
            if escapeClosed != true { cancel.performClick(nil) }
        }
        let dispatchMs = (ProcessInfo.processInfo.systemUptime - actionStart) * 1_000
        try await wait("Closed sheet and finished job") { window.attachedSheet == nil && printButton.isEnabled }
        let finishedMs = (ProcessInfo.processInfo.systemUptime - actionStart) * 1_000
        try await Task.sleep(for: .milliseconds(40))
        let settledMs = (ProcessInfo.processInfo.systemUptime - actionStart) * 1_000
        let liveBytes = heapBytes() - heapBefore
        if action == "confirm" {
            try check(jobs.count == 2 && pages(jobs[1]) == [0,0,1,1] && jobs[1].faces.allSatisfy(\.rotate180), "Wrong back grouping")
        } else { try check(jobs.count == 1, "Cancelled backs still staged a job") }
        try checkForeground()
        let status: NSTextField? = property("status", on: controller)
        try check(status?.stringValue.contains(action == "confirm" ? "已提交" : "已取消后续操作") == true,
                  "Print status did not match the chosen action")
        var result: [String: Any] = ["action":action,"papers":4,"prompt":texts,"pages":jobs.map(pages),
            "rotate180":jobs.map { $0.faces.map(\.rotate180) },"cancelKey":cancel.keyEquivalent,
            "escapeHandled":keyEquivalentHandled.map { $0 as Any } ?? NSNull(),
            "escapeClosed":escapeClosed.map { $0 as Any } ?? NSNull(),"status":status?.stringValue ?? "",
            "refeedMs":refeedMs,"dispatchMs":dispatchMs,"finishedMs":finishedMs,"settledMs":settledMs,
            "liveBytes":liveBytes,"visibleControls":controlsBefore,"foregroundChanged":false]
        if checksPixels { try checkLocalPDFs(&result) }
        return result
    }

    static func checkLocalPDFs(_ result: inout [String: Any]) throws {
        let colors = try jobs.map { try pixels($0.url).map(classify) }
        try check(colors[0] == ["green","green","blue","blue"], "Front PDF page colors changed")
        result["colors"] = colors
        guard jobs.count == 2 else { return }
        try check(colors[1] == ["white","white","red","red"], "Back PDF page colors or padding changed")
        let unrotated = try pixels(destination.appendingPathComponent("unrotated-reference.pdf"))
        let back = try pixels(jobs[1].url)
        let original = unrotated[2]
        let actual = back[2]
        var flipped = [UInt8]()
        for pixel in (0..<(96 * 96)).reversed() {
            let start = pixel * 4
            flipped.append(contentsOf: original[start..<(start + 4)])
        }
        let normalDifference = zip(original, actual).filter { abs(Int($0.0) - Int($0.1)) > 8 }.count
        let rotatedDifference = zip(flipped, actual).filter { abs(Int($0.0) - Int($0.1)) > 8 }.count
        try check(normalDifference > 20 && rotatedDifference < normalDifference, "Output pixels did not rotate for the back")
        result["rotationPixelDifferences"] = ["againstUnrotated":normalDifference,"againstRotated":rotatedDifference]
    }

    static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func pages(_ job: Job) -> [Int] { job.faces.map { $0.items.first.map { $0.page + 1 } ?? 0 } }
    static func views(_ root: NSView?) -> [NSView] { root.map { [$0]+$0.subviews.flatMap(views) } ?? [] }
    static func property<T>(_ name: String, on target: Any) -> T? {
        Mirror(reflecting: target).children.first { $0.label == name }?.value as? T
    }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func check(_ passed: Bool, _ message: String) throws {
        if !passed { throw Failure(errorDescription: message) }
    }
    static func wait(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<600 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw Failure(errorDescription: "Timed out: " + message)
    }
    static func pixels(_ url: URL) throws -> [[UInt8]] {
        let document = try need(CGPDFDocument(url as CFURL), "no local PDF")
        return try (1...document.numberOfPages).map { index in
            let page = try need(document.page(at: index), "missing output page")
            let frame = CGRect(x: 0, y: 0, width: 96, height: 96)
            let context = try need(CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 384,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "no local context")
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(frame)
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: frame, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
            let data = try need(context.data, "no local pixels").assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: data, count: 96*96*4))
        }
    }
    static func classify(_ pixels: [UInt8]) -> String {
        var counts = [0,0,0]
        for index in stride(from: 0, to: pixels.count, by: 4) {
            for channel in counts.indices where Int(pixels[index + channel]) > 2 * Int(pixels[index + (channel + 1)%3]) &&
                Int(pixels[index + channel]) > 2 * Int(pixels[index + (channel + 2)%3]) { counts[channel] += 1 }
        }
        let strongest = counts.indices.max { counts[$0] < counts[$1] } ?? 0
        return counts[strongest] < 100 ? "white" : ["red","green","blue"][strongest]
    }
}
