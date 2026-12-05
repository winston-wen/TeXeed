import AppKit
import Darwin
import PDFKit

@MainActor @main
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let payload = try await run(app: app, baseline: CommandLine.arguments.contains("--baseline"))
                print(String(decoding: try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys), as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(app: NSApplication, baseline: Bool) async throws -> [String: Any] {
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let tex = project.appendingPathComponent("main.tex")
        let pdf = project.appendingPathComponent("main.pdf")
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let reader = try unwrap(app.windows.first { $0.title == "TeXeed" }, "Missing application window")
        delegate.application(app, open: [tex])
        try await wait("opening the isolated TeX project") { reader.representedURL?.path == tex.path }
        let workspace = try unwrap(views(in: reader.contentView).compactMap { $0 as? WorkspaceView }.first,
                                   "Missing application workspace")
        workspace.onBuild?()
        let fileMenu = try unwrap(app.mainMenu?.item(withTitle: "文件")?.submenu, "Missing File menu")
        let printItems = fileMenu.items.filter { $0.title == "打印与预览…" }
        try require(printItems.count == 2, "The File menu should forward both shortcuts to the same entry")
        let preferred = printItems[0]
        let alternate = printItems[1]
        try require(preferred.keyEquivalent == "p" && preferred.keyEquivalentModifierMask == .command &&
                    alternate.keyEquivalent == "p" && alternate.keyEquivalentModifierMask == [.command, .shift] &&
                    alternate.isAlternate && preferred.action == alternate.action,
                    "Unexpected File menu shortcuts")
        try await wait("building the project and enabling print") { delegate.validateMenuItem(preferred) && workspace.preview.pageCount > 0 }
        workspace.preview.applyAppearance(dark: false, invert: false, autoCrop: false)
        workspace.preview.display(pdf)
        try await wait("displaying the same mixed PDF as Windows") { workspace.preview.pageCount == 3 }
        let reference = PDFReadingState(page: 2, zoom: 1.8, fitWidth: false, x: 396, y: 306)
        workspace.preview.restoreReadingState(reference)
        try await wait("selecting page two at 180%") {
            guard let state = workspace.preview.readingState() else { return false }
            return state.page == 2 && abs(state.zoom - 1.8) < 0.01
        }

        let viewer = try unwrap(views(in: workspace.preview).compactMap { $0 as? PDFView }.first, "Missing working PDF viewer")
        let expectedMainTitle = baseline ? "打印：main" : "打印：main.pdf"
        let expectedDetailTitle = baseline ? "打印预览" : "打印预览：main.pdf"
        var samples: [String: Any] = [:]
        var viewRegion = CGRect.zero

        for route in ["fileMenu", "commandP", "commandShiftP"] {
            let beforeBytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            if route == "fileMenu" {
                fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            } else {
                let shifted = route == "commandShiftP"
                let physicalKey = try unwrap(CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true), "Missing Quartz key event")
                physicalKey.flags = shifted ? [.maskCommand, .maskShift] : .maskCommand
                let key = try unwrap(NSEvent(cgEvent: physicalKey), "Missing AppKit key event")
                try require(app.mainMenu?.performKeyEquivalent(with: key) == true, "AppKit did not handle \(route)")
            }
            let window = try unwrap(app.windows.first { $0.title == expectedMainTitle && $0.isVisible }, "Wrong title or missing print window after \(route)")
            let controller = try unwrap(window.windowController as? AdvancedPrintWindow, "Missing native print controller")
            let surface = try unwrap(views(in: window.contentView).first { $0.accessibilityLabel() == "打印纸张预览" },
                                     "Missing native sheet raster view")
            try await wait("raster after \(route)") { (value("image", on: surface) as CGImage?) != nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let bytes = liveMallocBytes() - beforeBytes
            window.contentView?.layoutSubtreeIfNeeded()
            let controls = views(in: window.contentView).compactMap { $0 as? NSControl }
            let visible = controls.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let number = try unwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "输出面编号" },
                                    "Missing output face field")
            let rangeInput = try unwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "指定页码范围" },
                                        "Missing specified range")
            let scope = try unwrap(controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("当前视图区域") },
                                   "Missing scope options")
            let snapshot: PDFPrintSource = try unwrap(value("source", on: controller), "Missing PDF snapshot")
            let planned: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing print plan")
            try require(planned.count == 3 && number.integerValue == (baseline ? 1 : 2) && scope.indexOfSelectedItem == 0,
                        "Opening from \(route) changed range or face (actual \(number.integerValue))")
            try require(scope.itemTitles == (baseline ? ["全部页面", "阅读当前页", "指定范围", "当前视图区域"]
                         : ["全部", "当前页 2", "指定页", "当前视图区域"]), "Unexpected scope names")
            try require(rangeInput.stringValue == (baseline ? "" : "1-3"), "The default specified range should include all pages")
            try require(snapshot.readingPage == 1 && snapshot.sizes[1] == CGSize(width: 792, height: 612),
                        "The live second page snapshot is wrong")
            viewRegion = try unwrap(snapshot.visibleRegion, "The live second page crop did not reach print")
            try require(viewRegion.width < 792 && (viewRegion.height < 612 || viewRegion.width < 500),
                        "The reading viewport should capture a partial page")
            samples[route] = ["rasterMilliseconds": elapsed, "netLiveMallocBytes": bytes, "visibleNativeControls": visible,
                              "initialFace": number.integerValue, "title": window.title, "scope": scope.titleOfSelectedItem ?? ""]

            if route == "commandShiftP" {
                let before: CGImage? = value("image", on: surface)
                let point = surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
                let doubleClick = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 2, pressure: 1), "Missing detail click")
                surface.mouseDown(with: doubleClick)
                let sheet = try unwrap(window.attachedSheet, "The actual preview did not open its detail sheet")
                try require(sheet.title == expectedDetailTitle, "Unexpected print-detail title")
                window.endSheet(sheet)
                scope.selectItem(withTitle: "当前视图区域")
                try require(scope.sendAction(scope.action, to: scope.target), "Could not select the live viewport")
                try await wait("selected crop output") { (value("image", on: surface) as CGImage?) !== before }
                let cropped: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing crop plan")
                try require(cropped.count == 1 && cropped[0].items.first?.page == 1 && cropped[0].items.first?.source == viewRegion,
                            "Current viewport output is not the captured page-two rectangle")
            }
            window.close()
            try require(viewer.currentPage === viewer.document?.page(at: 1), "Closing print changed the PDF reading page")
        }
        return ["routes": samples, "viewCrop": [viewRegion.minX, viewRegion.minY, viewRegion.width, viewRegion.height],
                "zoom": reference.zoom, "detailTitle": expectedDetailTitle]
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static func value<T>(_ name: String, on object: Any) -> T? {
        Mirror(reflecting: object).children.first { $0.label == name }?.value as? T
    }

    private static func liveMallocBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func wait(_ description: String, _ condition: () -> Bool) async throws {
        let started = ContinuousClock.now
        while !condition() {
            if ContinuousClock.now - started > .seconds(40) { throw Failure("Timed out \(description)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func unwrap<T>(_ object: T?, _ message: String) throws -> T {
        guard let object else { throw Failure(message) }
        return object
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
