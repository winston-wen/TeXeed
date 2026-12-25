import AppKit
import Darwin
import PDFKit

@MainActor enum PreviewProbeCapture {
    static var menuTitles: [String] = []
    static var menu: NSMenu?
    static var menuPoint: NSPoint?
    static var exportURL: URL?
    static var exportName: String?
    static var printSource: PDFPrintSource?
    static var holdCompile = false
    static var compileGate: CheckedContinuation<Void, Never>?

    static func capture(menu: NSMenu, at point: NSPoint) {
        menuTitles = menu.items.map(\.title)
        self.menu = menu
        menuPoint = point
    }

    static func waitIfHoldingCompile() async {
        guard holdCompile else { return }
        await withCheckedContinuation { compileGate = $0 }
    }

    static func releaseCompile() {
        holdCompile = false
        compileGate?.resume()
        compileGate = nil
    }
}

@MainActor private final class PreviewProbeWindow: TeXeedWindow {
    // A local Quartz scroll event has no window number. Test the key-window routing
    // without ever ordering the real test window or acquiring desktop focus.
    override var isKeyWindow: Bool { true }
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
        let wheelOnly = CommandLine.arguments.contains("--wheel-only")
        let inverseOnly = CommandLine.arguments.contains("--inverse-only")
        let busyInverse = CommandLine.arguments.contains("--busy-inverse")
        let busyContextSelection = CommandLine.arguments.contains("--busy-context-selection")
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window: TeXeedWindow = wheelOnly
            ? PreviewProbeWindow(contentRect: initial, styleMask: style, backing: .buffered, defer: false)
            : TeXeedWindow(contentRect: initial, styleMask: style, backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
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
            let visible = pdf.bounds.intersection(pdf.visibleRect)
            try check(!visible.isEmpty, "The PDF has no visible click target")
            let point = pdf.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
            try check(preview.probeWheelHit(point), "PDF hit landed in a neighboring pane")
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
        if wheelOnly {
            let result = try await checkWheel(window: window, delegate: delegate, root: root, a: a.path, b: b.path,
                                             previewA: previewA, previewB: previewB, measuring: measuring,
                                             baseline: allowBaseline, chooseTab: chooseTab, runMenu: runMenu,
                                             closePreview: { workspace.onCloseWorkspaceTabs?([$0]) })
            try check(!window.isVisible && !app.isActive, "Wheel test activated a foreground window")
            return result
        }
        let pdfB = try viewer(previewB)
        let documentB = try require(pdfB.document, "The alternate PDF has no document")
        let selectionB = try require(documentB.findString("Bravo second page.", withOptions: []).first, "B page text missing")
        if busyInverse || busyContextSelection {
            return try await checkBusyInverse(app: app, window: window, delegate: delegate, root: root,
                                               workspace: workspace, a: a.path, b: b.path, previewA: previewA,
                                               previewB: previewB, pdfB: pdfB, documentB: documentB, selectionB: selectionB,
                                               measuring: measuring, baseline: allowBaseline, contextSelection: busyContextSelection,
                                               chooseTab: chooseTab, runMenu: runMenu)
        }
        if inverseOnly {
            let page = try require(documentB.page(at: 1), "Missing second page in B")
            let textBox = selectionB.bounds(for: page)
            for method in ["commandClick", "contextCommand"] {
                try chooseTab(a.path)
                try check(delegate.probeEntry == a.path, "A must be active before using B's inverse shortcut")
                let previousSource = workspace.editor.documentPath
                let previousLocation = workspace.editor.location
                previewB.restoreReadingState(.init(page: 2, zoom: 1.18, fitWidth: false, x: textBox.midX, y: textBox.midY))
                pdfB.go(to: textBox.insetBy(dx: -12, dy: -12), on: page)
                pdfB.setCurrentSelection(selectionB, animate: false)
                try await Task.sleep(for: .milliseconds(80))
                await delegate.probeSettleDeferredWork()
                root.layoutSubtreeIfNeeded()
                let textPoint = pdfB.convert(NSPoint(x: textBox.midX, y: textBox.midY), from: page)
                let windowPoint = pdfB.convert(textPoint, to: nil)
                try check(previewB.probeWheelHit(windowPoint),
                          "B's second page text is not visible: page text \(textBox), window point \(windowPoint), view \(pdfB.convert(pdfB.bounds, to: nil)), reading \(String(describing: previewB.readingState()))")
                let reading = previewB.readingState()
                let before = heap()
                let started = DispatchTime.now().uptimeNanoseconds
                if method == "commandClick" {
                    let click = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint,
                                                               modifierFlags: .command, timestamp: 0,
                                                               windowNumber: window.windowNumber, context: nil,
                                                               eventNumber: 41, clickCount: 1, pressure: 1),
                                            "Cannot build local inverse PDF event")
                    try check(previewB.handlePreviewEvent(click), "PDF preview ignored Command-click on a real page")
                } else {
                    let menu = previewB.contextMenu(at: windowPoint)
                    let item = try require(menu.item(withTitle: "跳转到源码"), "Missing inverse menu command")
                    try check(item.isEnabled && item.action.map { app.sendAction($0, to: item.target, from: item) } == true,
                              "Inverse menu command was unavailable on the same PDF point")
                }
                try await wait("Inverse SyncTeX did not move to B's second page source") {
                    workspace.editor.documentPath == b.path && workspace.editor.location.line == 8
                }
                try check(previousSource != b.path || previousLocation.line != 8, "The inverse target was already selected before the input")
                try check(pdfB.document === documentB && pdfB.currentSelection?.string == selectionB.string
                          && matchesReading(previewB.readingState(), reading),
                          "Inverse SyncTeX reloaded or moved B's PDF")
                PreviewProbeCapture.printSource = nil
                try runMenu("文件", "打印与预览…")
                let printSource = try require(PreviewProbeCapture.printSource, "Print lost the active source after inverse search")
                let name = printSource.originalURL?.lastPathComponent ?? ""
                if !allowBaseline || method == "contextCommand" {
                    try check(delegate.probeEntry == b.path && name == "B.pdf" && printSource.readingPage == 1,
                              "Reverse navigation selected B.tex:8 but printing still used \(name)")
                }
                await record(method, from: started, heapBefore: before,
                             extra: ["source": b.lastPathComponent, "line": workspace.editor.location.line,
                                     "printURL": name, "printPage": printSource.readingPage + 1,
                                     "printPages": printSource.sizes.count])
                try chooseTab(WorkspaceView.sourceTabKey(a.path))
                try await wait("Could not reset the source before the next method") { workspace.editor.documentPath == a.path }
            }
            try check(!window.isVisible && !app.isActive, "Inverse test activated a foreground window")
            return samples
        }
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
        try check(PreviewProbeCapture.menuTitles == (allowBaseline ? ["跳转到源码", "AI 圈点"] : ["跳转到源码", "AI 圈点", "导出 PDF…"]), "The PDF context menu changed")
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
        if let menu = app.mainMenu?.item(withTitle: "文件")?.submenu?.item(withTitle: "导出 PDF")?.submenu {
            delegate.menuNeedsUpdate(menu)
            let entries = menu.items.filter { $0.title.hasSuffix(".tex…") }
            try check(entries.count == 2, "Expected two main files with PDFs")
            // Measure a single export on both builds. Functional runs also exercise inactive A.
            for url in (measuring ? [b] : [a, b]) {
                let item = try require(entries.first { $0.title == url.lastPathComponent + "…" }, "Missing export entry")
                try check(item.isEnabled && item.action.map { app.sendAction($0, to: item.target, from: item) } == true,
                          "Failed to dispatch the entry export")
                try check(PreviewProbeCapture.exportURL?.lastPathComponent == url.deletingPathExtension().lastPathComponent + ".pdf",
                          "The export action used another entry’s file")
                try check(PreviewProbeCapture.exportName == url.deletingPathExtension().lastPathComponent + ".pdf",
                          "Wrong suggested filename for a multi-entry project")
                try check(delegate.probeEntry == b.path, "Export switched the active main file")
            }
        } else {
            try runMenu("文件", "导出 PDF…")
        }
        let selected = try require(PreviewProbeCapture.printSource, "Printing selected no source")
        let printURL = try require(selected.originalURL?.lastPathComponent, "The printed source has no filename")
        let exportURL = try require(PreviewProbeCapture.exportURL?.lastPathComponent, "Export selected no source")
        let exportName = try require(PreviewProbeCapture.exportName, "Export did not suggest a name")
        let printPages = PDFDocument(data: selected.data)?.pageCount ?? 0
        if !allowBaseline {
            try check(printPages == 3 && exportURL == printURL, "Canceling B's menu selected the wrong print or export source")
            try check(delegate.probeEntry == b.path, "The activated context preview did not become the current entry")
            try check(exportName == "B.pdf", "Export did not use B’s filename")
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
        if !CommandLine.arguments.contains("--legacy-live") {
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

    private static func checkBusyInverse(app: NSApplication, window: TeXeedWindow, delegate: AppDelegate,
                                         root: NSView, workspace: WorkspaceView, a: String, b: String,
                                         previewA: PDFPreview, previewB: PDFPreview, pdfB: PDFView, documentB: PDFDocument,
                                         selectionB: PDFSelection, measuring: Bool, baseline: Bool, contextSelection: Bool,
                                         chooseTab: (String) throws -> Void, runMenu: (String, String) throws -> Void) async throws -> [String: Any] {
        let pdfA = try require(views(previewA).compactMap { $0 as? PDFView }.first, "A viewer missing")

        func wait(_ message: String, _ ready: () -> Bool) async throws {
            let deadline = Date(timeIntervalSinceNow: 12)
            while !ready() {
                try check(Date() < deadline, "\(message) · \(delegate.probeStatus)")
                try await Task.sleep(for: .milliseconds(8))
            }
        }

        func point(_ viewer: PDFView, _ page: PDFPage, _ rect: CGRect) -> NSPoint {
            viewer.convert(viewer.convert(NSPoint(x: rect.midX, y: rect.midY), from: page), to: nil)
        }

        func prepare() async throws -> NSPoint {
            try chooseTab(WorkspaceView.sourceTabKey(a))
            try chooseTab(a)
            try check(delegate.probeEntry == a && workspace.editor.documentPath == a, "Could not make A the active source and preview")
            let current = try require(pdfB.document, "B document missing")
            let page = try require(current.page(at: 1), "B second page missing")
            let selection = try require(current.findString("Bravo second page.", withOptions: []).first, "B page text missing")
            let box = selection.bounds(for: page)
            previewB.restoreReadingState(.init(page: 2, zoom: 1.18, fitWidth: false, x: box.midX, y: box.midY))
            pdfB.go(to: box.insetBy(dx: -12, dy: -12), on: page)
            pdfB.setCurrentSelection(selection, animate: false)
            try await Task.sleep(for: .milliseconds(80))
            await delegate.probeSettleDeferredWork()
            root.layoutSubtreeIfNeeded()
            let target = point(pdfB, page, box)
            try check(previewB.probeWheelHit(target), "Could not hit B's actual second-page text: \(target), reading \(String(describing: previewB.readingState()))")
            PreviewProbeCapture.menu = nil
            PreviewProbeCapture.menuPoint = nil
            PreviewProbeCapture.menuTitles = []
            PreviewProbeCapture.holdCompile = true
            try runMenu("排版", "编译文档")
            try await wait("A did not start a real build") { PreviewProbeCapture.compileGate != nil }
            return target
        }

        func mouse(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 41, clickCount: 1, pressure: 1), "Could not create local \(type) input")
        }

        func activate(_ method: String, _ preview: PDFPreview, _ point: NSPoint) throws {
            switch method {
            case "commandClick":
                try check(preview.handlePreviewEvent(try mouse(.leftMouseDown, at: point, flags: .command)), "Command-click missed the preview")
            case "rightClick", "controlClick":
                let left = method == "controlClick"
                let flags: NSEvent.ModifierFlags = left ? .control : []
                for type: NSEvent.EventType in [left ? .leftMouseDown : .rightMouseDown, left ? .leftMouseUp : .rightMouseUp] {
                    try check(preview.handlePreviewEvent(try mouse(type, at: point, flags: flags)), "Secondary gesture missed the PDF: \(type)")
                }
            default: throw Failure(errorDescription: "Unexpected native method \(method)")
            }
        }

        func chooseCapturedMenu(_ expected: NSPoint) throws {
            let menu = try require(PreviewProbeCapture.menu, "The PDF menu did not reach its real AppKit presentation boundary")
            try check(PreviewProbeCapture.menuPoint == expected && menu.items.map(\.title) == (baseline ? ["跳转到源码", "AI 圈点"] : ["跳转到源码", "AI 圈点", "导出 PDF…"]),
                      "The deferred menu lost the original point or changed commands")
            let item = try require(menu.item(withTitle: "跳转到源码"), "Missing inverse menu item")
            try check(item.isEnabled && item.action.map { app.sendAction($0, to: item.target, from: item) } == true,
                      "The captured ordinary inverse menu item did not dispatch")
        }

        func printSource() throws -> PDFPrintSource {
            PreviewProbeCapture.printSource = nil
            try runMenu("文件", "打印与预览…")
            return try require(PreviewProbeCapture.printSource, "Missing production print source")
        }

        func finish() async throws {
            PreviewProbeCapture.releaseCompile()
            try await wait("A did not leave its build") { delegate.probeIdle }
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }

        func returnedToB() -> Bool { workspace.editor.documentPath == b && workspace.editor.location.line == 8 }
        defer { PreviewProbeCapture.releaseCompile() }
        var result: [String: Any] = [:]

        if contextSelection {
            for method in ["rightClick", "controlClick"] {
                let target = try await prepare()
                let start = CGPoint(x: target.x - 20, y: target.y - 15)
                let end = CGPoint(x: target.x + 20, y: target.y + 15)
                let outside = CGPoint(x: target.x + 58, y: target.y)
                try check(previewB.probeWheelHit(outside), "The outside press would miss the PDF viewer")
                for (kind, location) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
                    try check(previewB.handlePreviewEvent(try mouse(kind, at: location)), "Could not drag a pending PDF rectangle")
                }
                let region = try require(previewB.probeWheelRegion, "The PDF drag did not leave a rectangle")
                try activate(method, previewB, target)
                try check(previewB.probeWheelRegion == region && PreviewProbeCapture.menu == nil,
                          "Pressing inside the rectangle changed the current selection")
                try chooseTab(WorkspaceView.sourceTabKey(a))
                try check(delegate.probeQueuedPreview == nil && previewB.probeWheelRegion == region,
                          "Cancelling an inside menu request disturbed its rectangle")

                let beforeHeap = heap()
                let began = DispatchTime.now().uptimeNanoseconds
                let control = method == "controlClick"
                let flags: NSEvent.ModifierFlags = control ? .control : []
                try check(previewB.handlePreviewEvent(try mouse(control ? .leftMouseDown : .rightMouseDown, at: outside, flags: flags)),
                          "Outside press missed the PDF")
                let dispatched = DispatchTime.now().uptimeNanoseconds
                let clearedOnPress = previewB.probeWheelRegion == nil
                try check(clearedOnPress != baseline && PreviewProbeCapture.menu == nil,
                          "The outside press had an unexpected effect on the pending rectangle: \(clearedOnPress)")
                try check(previewB.handlePreviewEvent(try mouse(control ? .leftMouseUp : .rightMouseUp, at: outside, flags: flags)),
                          "Outside release missed the preview")
                try check(delegate.probeQueuedPreview == b && PreviewProbeCapture.menu == nil,
                          "The outside click did not wait for the build")
                try chooseTab(WorkspaceView.sourceTabKey(a))
                try await finish()
                let elapsed = DispatchTime.now().uptimeNanoseconds
                try check(PreviewProbeCapture.menu == nil && delegate.probeEntry == a && pdfB.document === documentB,
                          "The superseded menu changed the preview or appeared after compilation")
                try check((previewB.probeWheelRegion == nil) == clearedOnPress,
                          "Cancelling the queued menu changed the result of the earlier press")
                await delegate.probeSettleDeferredWork()
                result[method] = ["elapsedMS": Double(elapsed - began) / 1e6,
                                  "settledMS": Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6,
                                  "dispatchMS": Double(dispatched - began) / 1e6,
                                  "liveBytesChanged": heap() - beforeHeap,
                                  "visibleControls": views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                                  "preservedInside": true, "clearedOnPress": clearedOnPress,
                                  "clearedAfterCancellation": previewB.probeWheelRegion == nil, "cancelledMenu": true]
            }
            try check(!window.isVisible && !app.isActive, "The PDF selection test activated the desktop")
            return result
        }

        for method in measuring ? ["commandClick", "rightClick"] : ["commandClick", "rightClick", "controlClick"] {
            let target = try await prepare()
            let beforeReading = previewB.readingState()
            let heapStart = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            try activate(method, previewB, target)
            let dispatched = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(100))
            let menuEarly = PreviewProbeCapture.menu != nil
            let sourceEarly = returnedToB()
            let whileHeld = try printSource()
            try check(!delegate.probeIdle && delegate.probeEntry == a && whileHeld.originalURL?.lastPathComponent == "A.pdf",
                      "A lost its print target while compiling")
            if !baseline {
                try check(!menuEarly && !sourceEarly, "B navigated or opened its menu before activation")
                try check(delegate.probeQueuedPreview == b, "\(method) did not leave B queued while A was busy")
                if method == "commandClick" {
                    let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                        isARepeat: false, keyCode: 53), "Could not construct native Escape")
                    window.sendEvent(escape)
                    try check(!delegate.probeIdle && delegate.probeQueuedPreview == b, "Escape stopped the build or cleared B's queued action")
                }
            }
            let release = DispatchTime.now().uptimeNanoseconds
            try await finish()
            if !baseline {
                if method != "commandClick" {
                    try await wait("B's deferred menu did not open") { PreviewProbeCapture.menu != nil }
                    try check(!returnedToB(), "Opening the context menu itself jumped to source")
                    try chooseCapturedMenu(target)
                }
                try await wait("\(method) did not reach B.tex:8 (current preview after release \(delegate.probeEntry ?? "none"))") { returnedToB() }
            } else {
                try await Task.sleep(for: .milliseconds(80))
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds
            let after = try printSource()
            if !baseline {
                try check(delegate.probeEntry == b && after.originalURL?.lastPathComponent == "B.pdf" && after.readingPage == 1 && after.sizes.count == 3,
                          "B lost its document, print target or visible page after the deferred action")
                try check(pdfB.document === documentB && pdfB.currentSelection?.string == selectionB.string && matchesReading(previewB.readingState(), beforeReading),
                          "Deferred inverse moved or reloaded B's visible page")
            }
            if measuring { await delegate.probeSettleDeferredWork() }
            result[method] = ["elapsedMS": Double(elapsed - start) / 1e6,
                              "settledMS": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                              "dispatchMS": Double(dispatched - start) / 1e6, "afterReleaseMS": Double(elapsed - release) / 1e6,
                              "liveBytesChanged": heap() - heapStart, "visibleControls": views(root).filter {
                                  $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !root.bounds.intersection($0.convert($0.bounds, to: root)).isEmpty
                              }.count, "menuEarly": menuEarly, "sourceEarly": sourceEarly,
                              "printDuring": whileHeld.originalURL?.lastPathComponent ?? "", "printAfter": after.originalURL?.lastPathComponent ?? "",
                              "pageAfter": after.readingPage + 1, "sourceAfter": returnedToB() ? "B.tex:8" : "A.tex"]
        }
        guard !measuring, !baseline else { return result }

        _ = try await prepare()
        let documentA = try require(pdfA.document, "A document missing")
        let firstPage = try require(documentA.page(at: 0), "A first page missing")
        let labelA = try require(documentA.findString("Alpha control reading.", withOptions: []).first, "A page text missing")
        let activePoint = point(pdfA, firstPage, labelA.bounds(for: firstPage))
        try check(previewA.probeWheelHit(activePoint), "Could not hit active A's page")
        let oldLocation = workspace.editor.location
        try activate("commandClick", previewA, activePoint)
        try await finish()
        try check(delegate.probeEntry == a && workspace.editor.location == oldLocation, "An inverse click on active A escaped the busy guard")

        var target = try await prepare()
        try activate("rightClick", previewB, target)
        try activate("commandClick", previewB, target)
        try await finish()
        try await wait("The later Command-click did not replace the queued menu") { returnedToB() }
        try check(PreviewProbeCapture.menu == nil, "A newer B click allowed its previous menu to appear")

        target = try await prepare()
        try activate("rightClick", previewB, target)
        try runMenu("排版", "停止编译")
        try await finish()
        try await wait("Stopping a build did not release the eligible preview menu") { PreviewProbeCapture.menu != nil }
        try check(delegate.probeEntry == b, "Stop Compile resolved the wrong preview")
        try chooseCapturedMenu(target)
        try await wait("B source did not resolve after Stop Compile") { returnedToB() }

        target = try await prepare()
        try activate("rightClick", previewB, target)
        try chooseTab(WorkspaceView.sourceTabKey(a))
        try await finish()
        try check(delegate.probeEntry == a && !returnedToB() && PreviewProbeCapture.menu == nil, "Selecting a newer source tab did not cancel B")

        target = try await prepare()
        try activate("rightClick", previewB, target)
        let firstPDF = try require(delegate.probePDF, "Missing different PDF for replacement control")
        previewB.display(firstPDF)
        try await finish()
        try check(PreviewProbeCapture.menu == nil && !returnedToB(), "A replacement PDF inherited an obsolete context menu")
        previewB.display(try require(delegate.probePDF, "Missing B PDF for restoring its document"))

        target = try await prepare()
        try activate("rightClick", previewB, target)
        workspace.onCloseWorkspaceTabs?([b])
        try await finish()
        try check(delegate.probeEntry == a && PreviewProbeCapture.menu == nil && !returnedToB(), "A closed B remained queued")
        result["negativeControls"] = ["activeBusy": true, "newerSamePreview": true, "stopCompile": true,
                                      "sourceTab": true, "documentReplacement": true, "closedPreview": true]
        try check(!window.isVisible && !app.isActive, "Busy PDF probe stole desktop focus")
        return result
    }

    private static func checkWheel(window: TeXeedWindow, delegate: AppDelegate, root: NSView, a: String, b: String,
                                   previewA: PDFPreview, previewB: PDFPreview, measuring: Bool, baseline: Bool,
                                   chooseTab: (String) throws -> Void, runMenu: (String, String) throws -> Void,
                                   closePreview: (String) -> Void) async throws -> [String: Any] {
        let viewerA = try require(views(previewA).compactMap { $0 as? PDFView }.first, "Missing PDFKit viewer A")
        let viewerB = try require(views(previewB).compactMap { $0 as? PDFView }.first, "Missing PDFKit viewer B")
        let scrollA = try require(viewerA.documentView?.enclosingScrollView, "Missing PDF scroll view A")
        let scrollB = try require(viewerB.documentView?.enclosingScrollView, "Missing PDF scroll view B")
        let documentB = try require(viewerB.document, "Missing document B")
        let screenTop = try require(NSScreen.screens.first, "Missing primary display geometry").frame.maxY
        typealias Reading = PDFReadingState
        let middle = Reading(page: 2, zoom: 1.18, fitWidth: false, x: 240, y: 400)

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(60))
            root.layoutSubtreeIfNeeded()
        }

        func resetB() async throws {
            previewB.restoreReadingState(middle)
            try await settle()
        }

        func bodyPoint(in viewer: PDFView, over preview: PDFPreview) throws -> NSPoint {
            for column in [0.5, 0.35, 0.65, 0.15, 0.85] {
                for row in [0.5, 0.42, 0.58, 0.34, 0.66] {
                    let point = NSPoint(x: viewer.bounds.minX + viewer.bounds.width * column,
                                        y: viewer.bounds.minY + viewer.bounds.height * row)
                    if preview.probeWheelHit(viewer.convert(point, to: nil)) { return point }
                }
            }
            let frame = viewer.convert(viewer.bounds, to: nil)
            throw Failure(errorDescription: "No PDF body hit for \(viewer === viewerA ? "A" : "B") at \(frame), visible \(!viewer.isHiddenOrHasHiddenAncestor)")
        }

        // Quartz phase values for begin/change/end are 1/2/4, momentum continuation is 2.
        func wheel(over preview: PDFPreview, viewer: PDFView, into scroll: NSScrollView, delta: Int32,
                   phase: Int64, momentum: Int64 = 0, flags: CGEventFlags = [], at pointer: NSPoint? = nil) throws -> Bool {
            let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                             wheel1: delta, wheel2: 0, wheel3: 0), "Cannot make a trackpad scroll event")
            let windowPoint = viewer.convert(try pointer ?? bodyPoint(in: viewer, over: preview), to: nil)
            let screenPoint = window.convertPoint(toScreen: windowPoint)
            event.location = CGPoint(x: screenPoint.x, y: screenTop - screenPoint.y)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            event.flags = flags
            let native = try require(NSEvent(cgEvent: event), "Cannot make an AppKit scroll event")
            try check(native.hasPreciseScrollingDeltas, "The fixture stopped modeling precise scrolling")
            if phase == 1 {
                try check(native.phase.contains(.began), "The fixture stopped modeling a gesture start")
                let actualPoint = native.window === window ? native.locationInWindow : window.convertPoint(fromScreen: native.locationInWindow)
                let content = window.contentView!
                let hitPoint = content.superview?.convert(actualPoint, from: nil) ?? actualPoint
                let hit = content.hitTest(hitPoint).map { String(describing: type(of: $0)) + " \($0.frame)" }
                try check(preview.probeWheelHit(actualPoint), "Local wheel missed: provided \(windowPoint), received \(actualPoint), hit \(hit ?? "nil"), content \(content.frame), PDF \(viewer.frame), scale \(viewer.scaleFactor), clip \(scroll.contentView.bounds)")
            }
            if phase == 2 { try check(native.phase.contains(.changed), "The fixture stopped modeling a gesture change") }
            if phase == 4 { try check(native.phase.contains(.ended), "The fixture stopped modeling a gesture end") }
            if momentum != 0 { try check(!native.momentumPhase.isEmpty, "The fixture stopped modeling momentum") }
            let handled = preview.handlePreviewEvent(native)
            if !handled { scroll.scrollWheel(with: native) }
            return handled
        }

        func gesture(over preview: PDFPreview, viewer: PDFView, into scroll: NSScrollView, delta: Int32,
                     flags: CGEventFlags = []) throws -> Bool {
            let pointer = try bodyPoint(in: viewer, over: preview)
            let begin = try wheel(over: preview, viewer: viewer, into: scroll, delta: delta / 3, phase: 1, flags: flags, at: pointer)
            let change = try wheel(over: preview, viewer: viewer, into: scroll, delta: delta * 2 / 3, phase: 2, flags: flags, at: pointer)
            let end = try wheel(over: preview, viewer: viewer, into: scroll, delta: 0, phase: 4, flags: flags, at: pointer)
            try check(begin == change && !end, "The preview intercepted only part of a scroll gesture or intercepted its end")
            return begin
        }

        func samePosition(_ actual: NSPoint, _ previous: NSPoint) -> Bool {
            hypot(actual.x - previous.x, actual.y - previous.y) < 0.1
        }

        func printedFile() throws -> (String, Int) {
            PreviewProbeCapture.printSource = nil
            try runMenu("文件", "打印与预览…")
            let source = try require(PreviewProbeCapture.printSource, "The print command selected no PDF")
            return (source.originalURL?.lastPathComponent ?? "", source.sizes.count)
        }

        try await resetB()
        previewA.beginAnnotation()
        try check(previewA.probeMarking, "Cannot enter A's annotation mode")
        let selection = try require(documentB.findString("Bravo second page.", withOptions: []).first, "Missing B text selection")
        viewerB.setCurrentSelection(selection, animate: false)
        await delegate.probeSettleDeferredWork()
        let positionA = scrollA.contentView.bounds.origin
        let positionB = scrollB.contentView.bounds.origin
        let beforeHeap = heap()
        let begin = DispatchTime.now().uptimeNanoseconds
        let consumed = try gesture(over: previewB, viewer: viewerB, into: scrollB, delta: -126)
        let dispatchTime = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
        try check(!consumed, "Ordinary wheel events were consumed before AppKit could scroll B")
        try await settle()
        let scrolledB = scrollB.contentView.bounds.origin
        try check(abs(scrolledB.y - positionB.y) > 20, "B did not scroll through its own AppKit clip view: \(positionB) → \(scrolledB)")
        try check(samePosition(scrollA.contentView.bounds.origin, positionA), "Scrolling B moved A")
        try check(viewerB.document === documentB && viewerB.currentSelection?.string == selection.string,
                  "Scrolling B reloaded its document or changed its text selection")
        try check(!previewA.probeMarking, "Scrolling B did not end annotation mode in A")
        let (file, pages) = try printedFile()
        if !baseline {
            try check(delegate.probeEntry == b && file == "B.pdf" && pages == 3, "Print still used A after scrolling B")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
        await delegate.probeSettleDeferredWork()
        root.layoutSubtreeIfNeeded()
        let settled = Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
        let controls = views(root).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !root.bounds.intersection($0.convert($0.bounds, to: root)).isEmpty
        }.count
        var results: [String: Any] = ["wheelThenOutput": ["elapsedMS": elapsed, "settledMS": settled,
            "dispatchMS": dispatchTime,
            "liveBytesChanged": heap() - beforeHeap, "visibleControls": controls, "printURL": file, "printPages": pages,
            "A": [positionA.x, positionA.y], "BBefore": [positionB.x, positionB.y], "BAfter": [scrolledB.x, scrolledB.y]]]
        if measuring { return results }

        // A move of the pointer during momentum still sends the wheel to its initial native scroll view.
        previewB.beginAnnotation()
        let routeBeforeMomentum = delegate.probeEntry
        let beforeMomentum = scrollB.contentView.bounds.origin
        for phase: Int64 in [1, 2, 3] {
            let intercepted = try wheel(over: previewA, viewer: viewerA, into: scrollB, delta: phase == 3 ? 0 : -24,
                                        phase: 0, momentum: phase)
            try check(!intercepted, "The preview consumed AppKit's momentum event")
        }
        try await settle()
        let afterMomentum = scrollB.contentView.bounds.origin
        try check(delegate.probeEntry == routeBeforeMomentum && samePosition(scrollA.contentView.bounds.origin, positionA) && previewB.probeMarking,
                  "Momentum over A changed the current output, moved A or left B's annotation mode")
        results["momentum"] = ["B": [beforeMomentum.y, afterMomentum.y], "retainedAnnotation": true,
                               "printURL": try printedFile().0]
        let clipB = scrollB.contentView
        var edges: [[String: Any]] = []
        for (label, sign) in [("top", CGFloat(-1)), ("bottom", CGFloat(1))] {
            try chooseTab(a)
            previewB.beginAnnotation()
            try await settle()
            let shift = sign * (clipB.isFlipped ? 1e8 : -1e8)
            let edge = clipB.constrainBoundsRect(clipB.bounds.offsetBy(dx: 0, dy: shift)).origin
            clipB.scroll(to: edge)
            scrollB.reflectScrolledClipView(clipB)
            try await settle()
            try check(previewB.probeMarking && delegate.probeEntry == a, "Cannot prepare the edge from active A")
            let pointer = try bodyPoint(in: viewerB, over: previewB)
            let region = try require(previewB.probeSeedWheelRegion(at: viewerB.convert(pointer, to: nil)), "Cannot prepare B's pending annotation rectangle")
            let beforeAAtEdge = scrollA.contentView.bounds.origin
            _ = try wheel(over: previewB, viewer: viewerB, into: scrollB, delta: Int32(-100 * sign), phase: 0, at: pointer)
            try await settle()
            let afterEdge = clipB.bounds.origin
            try check(abs(afterEdge.y - edge.y) < 0.5 && samePosition(scrollA.contentView.bounds.origin, beforeAAtEdge) && previewB.probeMarking,
                      "At the \(label) edge AppKit did not preserve the viewport or annotation mode: \(edge) → \(afterEdge), A \(beforeAAtEdge) → \(scrollA.contentView.bounds.origin), marking \(previewB.probeMarking)")
            try check(previewB.probeWheelRegion == region, "A wheel at the \(label) edge changed B's pending annotation rectangle")
            let (printed, pages) = try printedFile()
            let printedPage = (PreviewProbeCapture.printSource?.readingPage ?? -1) + 1
            let expectedPage = label == "top" ? 1 : 3
            if !baseline {
                try check(delegate.probeEntry == b && printed == "B.pdf" && pages == 3 && printedPage == expectedPage,
                          "A deliberate wheel at B's \(label) edge selected \(printed), page \(printedPage)")
            }
            edges.append(["edge": label, "B": [edge.y, afterEdge.y], "retainedAnnotation": true,
                          "retainedRegion": true, "printURL": printed, "printPages": pages, "readingPage": printedPage])
        }
        results["edges"] = edges

        try chooseTab(a)
        try await resetB()
        let beforeZoomA = scrollA.contentView.bounds.origin
        let pointer = try bodyPoint(in: viewerB, over: previewB)
        let page = try require(viewerB.page(for: pointer, nearest: false), "The zoom pointer is not on a PDF page")
        let source = viewerB.convert(pointer, to: page)
        let originalPointer = viewerB.convert(pointer, to: nil)
        let previousZoom = viewerB.scaleFactor
        let zoomed = try wheel(over: previewB, viewer: viewerB, into: scrollB, delta: 40, phase: 0, flags: .maskControl, at: pointer)
        try await settle()
        let zoomPointer = viewerB.convert(viewerB.convert(source, from: page), to: nil)
        let drift = hypot(zoomPointer.x - originalPointer.x, zoomPointer.y - originalPointer.y)
        try check(zoomed && abs(viewerB.scaleFactor - previousZoom * 1.1) < 0.005 && drift < 1.1,
                  "Control-scroll did not keep the cursor anchor: drift \(drift)")
        try check(samePosition(scrollA.contentView.bounds.origin, beforeZoomA), "Zooming B moved A")
        let (zoomFile, zoomPages) = try printedFile()
        try check(delegate.probeEntry == a && zoomFile == "A.pdf" && zoomPages == 1, "Zooming B changed the active print source")
        results["modifierZoom"] = ["factor": viewerB.scaleFactor / previousZoom, "anchorDrift": drift, "printURL": zoomFile, "printPages": zoomPages]

        func scrollDuringCompile() async throws -> Double {
            try chooseTab(a)
            try await resetB()
            PreviewProbeCapture.holdCompile = true
            try runMenu("排版", "编译文档")
            let deadline = Date(timeIntervalSinceNow: 5)
            while PreviewProbeCapture.compileGate == nil {
                try check(Date() < deadline, "No A compilation reached the gate: \(delegate.probeStatus)")
                try await Task.sleep(for: .milliseconds(10))
            }
            try await settle()
            let duringBefore = clipB.bounds.origin
            _ = try wheel(over: previewB, viewer: viewerB, into: scrollB, delta: -168, phase: 0)
            let afterDispatch = clipB.bounds.origin
            try await settle()
            try check(!delegate.probeIdle && delegate.probeEntry == a, "Scrolling B changed A's still-running build target")
            let delta = clipB.bounds.origin.y - duringBefore.y
            try check(abs(delta) > 20, "A's compilation stopped B from scrolling: \(duringBefore) → \(afterDispatch) → \(clipB.bounds.origin)")
            return delta
        }

        func waitForBuild() async throws {
            PreviewProbeCapture.releaseCompile()
            let deadline = Date(timeIntervalSinceNow: 12)
            while !delegate.probeIdle {
                try check(Date() < deadline, "A compilation did not finish: \(delegate.probeStatus)")
                try await Task.sleep(for: .milliseconds(10))
            }
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }

        let deltaDuringCompile = try await scrollDuringCompile()
        try await waitForBuild()
        let (buildFile, buildPages) = try printedFile()
        if !baseline {
            try check(delegate.probeEntry == b && buildFile == "B.pdf" && buildPages == 3, "B's pending activation was lost after A's build")
        }
        let afterBuild = URL(fileURLWithPath: delegate.probeEntry ?? "").lastPathComponent

        _ = try await scrollDuringCompile()
        try chooseTab(a)
        try await waitForBuild()
        try check(delegate.probeEntry == a, "A's newer selection did not cancel an older pending wheel activation")

        _ = try await scrollDuringCompile()
        closePreview(b)
        try await waitForBuild()
        try check(delegate.probeEntry == a, "A closed preview still became active after the build")
        results["pendingCompile"] = ["during": "A.tex", "bDeltaPoints": deltaDuringCompile, "after": afterBuild,
                                     "printURL": buildFile, "printPages": buildPages,
                                     "newerSelectionPreserved": true, "closedPreviewIgnored": true]
        return results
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
