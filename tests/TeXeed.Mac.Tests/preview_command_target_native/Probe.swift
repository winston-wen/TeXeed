import AppKit
import Darwin
import PDFKit

@MainActor enum PreviewProbeCapture {
    static var menuTitles: [String] = []
    static var exportURL: URL?
    static var exportName: String?
    static var printSource: PDFPrintSource?
}

@main @MainActor private enum PreviewCommandProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let environment = ProcessInfo.processInfo.environment
        let project = URL(fileURLWithPath: try require(environment["TEXEED_MENU_FIXTURE"], "Fixture missing")).standardizedFileURL
        let identifier = try require(environment["TEXEED_MENU_DEFAULTS"], "Test preferences domain missing")
        let defaults = try require(UserDefaults(suiteName: identifier), "Test preferences unavailable")
        defaults.setVolatileDomain(["live": false, "crop": false], forName: UserDefaults.argumentDomain)
        let initial = NSRect(x: 0, y: 0, width: 1270, height: 810)
        let window = TeXeedWindow(contentRect: initial, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        try check(!window.isVisible && !app.isActive, "Test window must remain hidden")
        let root = try require(window.contentView, "Missing workspace content")
        let workspace = try require(views(root).compactMap { $0 as? WorkspaceView }.first, "Missing native workspace")
        let a = project.appendingPathComponent("A.tex")
        let b = project.appendingPathComponent("B.tex")
        let allowBaseline = CommandLine.arguments.contains("--baseline")
        let measuring = CommandLine.arguments.contains("--measure")
        var samples: [String: Any] = [:]

        func runMenu(_ heading: String, _ title: String) throws {
            let menu = try require(app.mainMenu?.items.first { $0.title == heading }?.submenu, "Missing \(heading) menu")
            let command = try require(menu.items.first { $0.title == title }, "Missing \(title) command")
            try check(delegate.validateMenuItem(command), "\(title) unexpectedly disabled")
            try check(command.action.map { app.sendAction($0, to: command.target, from: command) } == true, "Failed to send \(title)")
        }

        func wait(_ message: String, until ready: () -> Bool) async throws {
            let deadline = Date(timeIntervalSinceNow: 12)
            while !ready() {
                try check(Date() < deadline, message + "; " + delegate.probeStatus)
                try await Task.sleep(for: .milliseconds(8))
            }
            root.layoutSubtreeIfNeeded()
        }

        func viewer(_ preview: PDFPreview) throws -> PDFView {
            try require(views(preview).compactMap { $0 as? PDFView }.first, "PDFKit view missing")
        }

        func chooseTab(_ key: String) throws {
            let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first {
                $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor
            }, "Missing workspace tab \(key)")
            tab.performClick(nil)
        }

        func compile(_ url: URL, pages: Int) async throws {
            try await wait("Unable to open \(url.lastPathComponent)") { delegate.probeEntry == url.path && delegate.probeIdle }
            try chooseTab(url.path)
            try runMenu("排版", "编译文档")
            try await wait("Unable to compile \(url.lastPathComponent)") { workspace.preview.pageCount == pages && delegate.probeIdle }
        }

        func pressPDF(_ preview: PDFPreview, secondary: Bool = true, control: Bool = false) throws {
            let pdf = try viewer(preview)
            let point = pdf.convert(NSPoint(x: pdf.bounds.midX, y: pdf.bounds.midY), to: nil)
            let usesLeftButton = !secondary || control
            let down: NSEvent.EventType = usesLeftButton ? .leftMouseDown : .rightMouseDown
            let up: NSEvent.EventType = usesLeftButton ? .leftMouseUp : .rightMouseUp
            PreviewProbeCapture.menuTitles = []
            for (index, type) in [down, up].enumerated() {
                let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? .control : [],
                                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                           eventNumber: 40 + index, clickCount: 1, pressure: 1), "Cannot build local PDF event")
                let handled = preview.handlePreviewEvent(event)
                if secondary {
                    try check(handled, "Preview did not handle \(type) at \(point)")
                } else if !handled {
                    window.sendEvent(event)
                }
            }
        }

        func record(_ name: String, from start: UInt64, heapBefore: Int, extra: [String: Any] = [:]) async {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            if measuring {
                await delegate.probeSettleDeferredWork()
                root.layoutSubtreeIfNeeded()
            }
            let settled = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let allocated = heap() - heapBefore
            let controls = views(root).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !root.bounds.intersection($0.convert($0.bounds, to: root)).isEmpty
            }.count
            var row = extra
            row["elapsedMS"] = elapsed
            row["settledMS"] = settled
            row["liveBytesChanged"] = allocated
            row["visibleControls"] = controls
            samples[name] = row
        }

        delegate.application(app, open: [a])
        try await compile(a, pages: 1)
        workspace.onOpenAsEntry?(b.path)
        try await compile(b, pages: 3)
        try check(workspace.onPreviewDock?(b.path, .edge(.right)) == true, "Unable to create independent PDF pane")
        try chooseTab(a.path)
        root.layoutSubtreeIfNeeded()
        let previewA = workspace.preview
        let previewB = try require(workspace.additionalDocks.preview(for: b.path), "The alternate PDF is not mounted")
        let pdfB = try viewer(previewB)
        let documentB = try require(pdfB.document, "The alternate PDF has no document")
        let selectionB = try require(documentB.findString("Bravo second page.", withOptions: []).first, "B page text missing")
        pdfB.setCurrentSelection(selectionB, animate: false)
        previewB.restoreReadingState(PDFReadingState(page: 2, zoom: 1.18, fitWidth: false, x: 120, y: 360))
        root.layoutSubtreeIfNeeded()
        previewA.beginAnnotation()
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        let readingBefore = previewB.readingState()
        let previewFrame = previewB.frame
        let beforeSelection = pdfB.currentSelection?.string
        if measuring { await delegate.probeSettleDeferredWork() }
        let initialHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try pressPDF(previewB)
        try await wait("The PDF context menu never opened") { !PreviewProbeCapture.menuTitles.isEmpty }
        try check(PreviewProbeCapture.menuTitles == ["跳转到源码", "AI 圈点"], "The PDF context menu changed")
        try check(!previewA.probeMarking, "Right-clicking B stopped canceling the other pane's annotation mode")
        try check(pdfB.document === documentB && pdfB.currentSelection?.string == beforeSelection,
                  "Right-clicking B reloaded its PDF or changed its text selection")
        let readingAfter = previewB.readingState()
        try check(matchesReading(readingAfter, readingBefore) && previewB.frame == previewFrame,
                  "Right-clicking B changed reading \(String(describing: readingBefore)) / \(String(describing: readingAfter)) or frame \(previewFrame) / \(previewB.frame)")
        PreviewProbeCapture.printSource = nil
        PreviewProbeCapture.exportURL = nil
        PreviewProbeCapture.exportName = nil
        try runMenu("文件", "打印与预览…")
        try runMenu("文件", "导出 PDF…")
        let selected = try require(PreviewProbeCapture.printSource, "Printing selected no source")
        let printURL = try require(selected.originalURL?.lastPathComponent, "The printed source has no filename")
        let exportURL = try require(PreviewProbeCapture.exportURL?.lastPathComponent, "Export selected no source")
        let exportName = try require(PreviewProbeCapture.exportName, "Export did not suggest a name")
        let printPages = PDFDocument(data: selected.data)?.pageCount ?? 0
        if !allowBaseline {
            try check(printPages == 3 && exportURL == printURL, "Canceling B's menu selected the wrong print or export source")
            try check(delegate.probeEntry == b.path, "The activated context preview did not become the current entry")
            let projectName = environment["TEXEED_MENU_PROJECT_NAME"] ?? project.lastPathComponent
            try check(exportName == projectName + ".pdf", "Export did not use the project's display name plus .pdf")
            try check(selected.readingPage + 1 == readingBefore?.page, "Printing lost B's current reading page")
        }
        await record("rightContextThenOutput", from: start, heapBefore: initialHeap,
               extra: ["entry": URL(fileURLWithPath: delegate.probeEntry ?? "").lastPathComponent,
                       "printURL": printURL, "printPages": printPages, "printPage": selected.readingPage + 1,
                       "exportURL": exportURL, "exportName": exportName, "controls": PreviewProbeCapture.menuTitles])

        if !measuring {
            try pressPDF(previewA, secondary: false)
            try runMenu("文件", "打印与预览…")
            let pdfA = try viewer(previewA)
            try check(PreviewProbeCapture.printSource?.sizes.count == 1,
                      "Clicking A's PDF body kept B as the print target, active \(String(describing: delegate.probeEntry)), A visible \(!previewA.isHiddenOrHasHiddenAncestor), A pages \(pdfA.document?.pageCount ?? 0), A frame \(pdfA.frame)")
            try pressPDF(previewB, control: true)
            try await wait("Control-click did not open the equivalent PDF context menu") { !PreviewProbeCapture.menuTitles.isEmpty }
            if !allowBaseline { try check(delegate.probeEntry == b.path, "Control-click activated a different entry") }
        }

        try chooseTab(WorkspaceView.sourceTabKey(a.path))
        try chooseTab(b.path)
        workspace.onCloseWorkspaceTabs?([a.path])
        try check(workspace.baseTabLayout.group(owning: a.path) == nil, "A's PDF tab was not closed before the command")
        let heapBeforePrimary = heap()
        let primaryStart = DispatchTime.now().uptimeNanoseconds
        try runMenu("排版", "显示项目主文件预览")
        root.layoutSubtreeIfNeeded()
        let openedMain = workspace.baseTabLayout.group(owning: a.path) != nil
        if !allowBaseline {
            try check(openedMain && delegate.probeEntry == a.path && workspace.preview.pageCount == 1,
                      "The main-file preview command did not restore A")
            try check(pdfB.document === documentB && pdfB.currentSelection?.string == beforeSelection,
                      "Restoring the main preview reset the independent alternate PDF")
            try check(workspace.activeBaseTab(in: .left) == WorkspaceView.sourceTabKey(a.path),
                      "Restoring the main preview displaced the source in the other pane")
        }
        await record("showProjectMainPreview", from: primaryStart, heapBefore: heapBeforePrimary,
               extra: ["mainTabReopened": openedMain, "entry": URL(fileURLWithPath: delegate.probeEntry ?? "").lastPathComponent])

        if !measuring, !allowBaseline {
            let sourceA = workspace.sourceEditor(in: .left)
            let point = sourceA.convert(NSPoint(x: sourceA.bounds.midX, y: sourceA.bounds.midY), to: nil)
            window.onPrimaryPointer?(point)
            try check(workspace.baseTabLayout.focused == .left, "Regular source-pane focus was intercepted as a PDF activation")
        }

        try chooseTab(b.path)
        try chooseTab(WorkspaceView.sourceTabKey(b.path))
        try await wait("Cannot select B's source") { delegate.probeIdle && delegate.probeEntry == b.path && workspace.editor.documentPath == b.path }
        let untouchedA = try Data(contentsOf: a)
        let old = try String(contentsOf: b, encoding: .utf8)
        let expected = try require(environment["TEXEED_MENU_EXPECTED_B"], "Expected Windows draft is missing")
        let new = try String(contentsOfFile: expected, encoding: .utf8)
        try check(new != old, "B's edit fixture has no replacement")
        let debounce = measuring ? 400 : 1000
        delegate.probeSetDebounce(debounce)
        workspace.editor.replaceText(new)
        try await Task.sleep(for: .milliseconds(debounce + 70))
        try check((try String(contentsOf: b, encoding: .utf8)) == old, "Editing with live preview off saved B")
        let liveHeap = heap()
        let liveStart = DispatchTime.now().uptimeNanoseconds
        try runMenu("排版", "实时预览")
        try await Task.sleep(for: .milliseconds(debounce + 140))
        if !allowBaseline {
            try await wait("Re-enabling preview never saved and compiled B") {
                guard delegate.probeIdle, let pdfURL = delegate.probePDF, let result = PDFDocument(url: pdfURL) else { return false }
                return (try? String(contentsOf: b, encoding: .utf8)) == new && result.string?.contains("LIVE-BEFORE-AFTER-REENABLE") == true
            }
        }
        let afterSave = (try String(contentsOf: b, encoding: .utf8)) == new
        let afterPDF = delegate.probePDF.flatMap(PDFDocument.init(url:))?.string?.contains("LIVE-BEFORE-AFTER-REENABLE") == true
        let unchangedA = try Data(contentsOf: a) == untouchedA
        try check(unchangedA, "Re-enabling B's compilation also modified A's file")
        await record("reenableLivePreview", from: liveStart, heapBefore: liveHeap,
               extra: ["wroteSource": afterSave, "updatedPDF": afterPDF, "otherSourceUnchanged": unchangedA, "debounceMS": debounce])
        try check(!window.isVisible && !app.isActive, "The test activated a foreground window")
        return samples
    }

    private static func matchesReading(_ actual: PDFReadingState?, _ expected: PDFReadingState?) -> Bool {
        guard let actual, let expected else { return false }
        return actual.page == expected.page && actual.fitWidth == expected.fitWidth && abs(actual.zoom - expected.zoom) < 0.001
            && abs((actual.x ?? 0) - (expected.x ?? 0)) <= 0.1 && abs((actual.y ?? 0) - (expected.y ?? 0)) <= 0.1
    }

    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ error: String) throws {
        if !condition { throw Failure(errorDescription: error) }
    }

    private static func require<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(errorDescription: error) }
        return value
    }
}
