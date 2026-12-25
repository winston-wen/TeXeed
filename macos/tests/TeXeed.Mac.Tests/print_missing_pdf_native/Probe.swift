import AppKit
import Darwin

@MainActor enum MissingPrintCapture {
    static var source: PDFPrintSource?
    static var error: NSError?
    static var controller: AdvancedPrintWindow?
    static var makeController = false
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func orderFront(_ sender: Any?) {}
    override func orderFrontRegardless() {}
    override func center() {}
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    enum Route: String, CaseIterable { case menu, commandP, shiftCommandP }
    enum Outcome: String, Equatable { case inactive, message, printed, error }
    private static let missing = "请先编译生成 PDF，再打印或查看打印预览。"

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: encoded, as: UTF8.self))
                exit(0)
            } catch {
                fputs("Missing-output print: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--before")
        let measurementsOnly = CommandLine.arguments.contains("--measure")
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let owner = ProbeWindow(contentRect: NSRect(x: -2500, y: 40, width: 1260, height: 740),
                                styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: owner, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let state = delegate.missingPrintState
        state.livePreview = false
        state.followMode = 0
        let workspace = try need(views(owner.contentView).compactMap { $0 as? WorkspaceView }.first, "Workspace missing")
        let status = try need(Mirror(reflecting: workspace).children.first { $0.label == "status" }?.value as? NSTextField,
                              "Missing original application status field")
        let menu = try need(app.mainMenu?.item(withTitle: "文件")?.submenu, "File menu missing")
        let printMenu = menu.items.filter { $0.title == "打印与预览…" }
        let item = try need(printMenu.first, "Print menu missing")
        let export = try need(menu.item(withTitle: "导出 PDF") ?? menu.item(withTitle: "导出 PDF…"), "Export menu missing")
        func canExport() -> Bool {
            guard let choices = export.submenu else { return delegate.validateMenuItem(export) }
            delegate.menuNeedsUpdate(choices)
            return choices.items.contains { $0.isEnabled }
        }
        try expect(printMenu.count == 2 && printMenu.filter { !$0.isHidden }.count == 1 &&
                   printMenu.last?.allowsKeyEquivalentWhenHidden == true, "Print has lost the single visible command")
        var timings: [String: Double] = [:]

        func trigger(_ route: Route, expected: Outcome, label: String, document: Bool = true) throws -> [String: Any] {
            MissingPrintCapture.source = nil
            MissingPrintCapture.error = nil
            MissingPrintCapture.controller = nil
            if document { state.updateStatus("打印入口探针") }
            menu.update()
            let responder = owner.firstResponder
            let heapBefore = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let handled: Bool
            if route == .menu {
                handled = item.isEnabled
                if handled { menu.performActionForItem(at: menu.index(of: item)) }
            } else {
                let key = try need(CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true), "Missing P key")
                key.flags = route == .commandP ? .maskCommand : [.maskCommand, .maskShift]
                let native = try need(NSEvent(cgEvent: key), "Missing valid AppKit shortcut")
                handled = app.mainMenu?.performKeyEquivalent(with: native) ?? false
            }
            if route == .menu {
                timings[label + "Milliseconds"] = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                timings[label + "LiveHeap"] = Double(heap() - heapBefore)
                timings[label + "VisibleControls"] = Double(views(workspace).filter {
                    $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count)
            }
            let outcome: Outcome
            if MissingPrintCapture.source != nil { outcome = .printed }
            else if MissingPrintCapture.error != nil { outcome = .error }
            else if state.status == missing && !status.isHiddenOrHasHiddenAncestor && status.stringValue == missing {
                outcome = .message
            } else { outcome = .inactive }
            try expect(outcome == expected && handled == (expected != .inactive),
                       "\(label) \(route.rawValue) produced \(outcome.rawValue), handled \(handled), status \(state.status)")
            try expect(owner.attachedSheet == nil, "The hidden probe unexpectedly presented a window")
            try expect(owner.firstResponder === responder, "Printing changed the workspace focus")
            return ["outcome": outcome.rawValue, "handled": handled, "menuEnabled": item.isEnabled,
                    "exportEnabled": canExport(), "status": status.stringValue,
                    "statusVisible": !status.isHiddenOrHasHiddenAncestor,
                    "errorCode": MissingPrintCapture.error?.code as Any? ?? NSNull()]
        }
        func exercise(_ label: String, expected: Outcome, document: Bool = true) throws -> [String: Any] {
            var facts: [String: Any] = [:]
            for route in Route.allCases { facts[route.rawValue] = try trigger(route, expected: expected, label: label, document: document) }
            return facts
        }

        let welcome = try exercise("welcome", expected: .inactive, document: false)
        try expect(state.entry == nil && status.isHiddenOrHasHiddenAncestor && !canExport(),
                   "Welcome output controls no longer match the empty workspace")
        let tex = fixture.appendingPathComponent("empty/main.tex")
        let md = fixture.appendingPathComponent("markdown/note.md")
        func open(_ path: URL) async throws {
            delegate.application(app, open: [path])
            try await wait("the main document") { state.projectPath == path.path && !state.opening }
        }
        try await open(tex)
        let unfurnished = before ? Outcome.inactive : .message
        let emptyTeX = try exercise("tex", expected: unfurnished)
        try expect(state.mainPath == tex.path && state.entry?.pdfPath == nil && state.tabs == [tex.path] &&
                   !canExport(), "Printing altered the uncompiled TeX workspace")
        try await open(md)
        let markdown = try exercise("markdown", expected: unfurnished)
        try expect(state.mainPath == md.path && state.entry?.project.isMarkdown == true &&
                   state.tabs == [md.path] && !canExport(),
                   "Printing altered the standalone Markdown workspace")

        let loaded = fixture.appendingPathComponent("loaded/main.tex")
        try await open(loaded)
        let preview = try need(delegate.missingPrintPreview(loaded.path), "The cached project preview did not load")
        let pdf = URL(fileURLWithPath: try need(state.entry?.pdfPath, "No published PDF path"))
        let backup = pdf.appendingPathExtension("held")
        let fileManager = FileManager.default
        defer {
            if fileManager.fileExists(atPath: backup.path) { try? fileManager.moveItem(at: backup, to: pdf) }
        }
        let bytes = try Data(contentsOf: pdf)
        preview.applyAppearance(dark: false, invert: false, autoCrop: false)
        workspace.layoutSubtreeIfNeeded()
        preview.restoreReadingState(.init(page: 2, zoom: 2.4, fitWidth: false, x: 396, y: 306))
        try await wait("the cached second page") { preview.readingState()?.page == 2 }
        let reading = try need(preview.readingState(), "Missing pre-rename reading state")
        _ = try trigger(.menu, expected: .printed, label: "initial")
        let original = try need(MissingPrintCapture.source, "Missing initial printable source")
        try expect(original.data == bytes && original.readingPage == 1 && original.visibleRegion != nil,
                   "Original PDF and live view did not reach printing")

        try fileManager.moveItem(at: pdf, to: backup)
        let deletedVisible = try exercise("missingVisible", expected: before ? .printed : .message)
        try expect(!fileManager.fileExists(atPath: pdf.path) && preview.pageCount == 3 &&
                   preview.readingState() == reading && canExport() == before,
                   "Removing the output changed the reader or export availability")
        try fileManager.moveItem(at: backup, to: pdf)
        let restoredVisible = try await restoredSource(.commandP)

        try expect(workspace.activateBaseTab(loaded.path) != nil, "No active PDF tab")
        let close = try need(menu.item(withTitle: "关闭当前标签"), "Close tab command missing")
        menu.performActionForItem(at: menu.index(of: close))
        try await wait("the preview tab closing") { delegate.missingPrintPreview(loaded.path) == nil }
        try fileManager.moveItem(at: pdf, to: backup)
        let deletedClosed = try exercise("missingClosed", expected: before ? .error : .message)
        try expect(canExport() == before && state.mainPath == loaded.path &&
                   state.activePath == loaded.path && state.tabs == [loaded.path],
                   "Printing changed the background TeX workspace or the export command")
        try fileManager.moveItem(at: backup, to: pdf)
        let restoredClosed = try await restoredSource(.shiftCommandP)
        await delegate.missingPrintWaitForPersistence()
        try expect(!owner.isVisible && !app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                   "Print verification changed the foreground")
        return ["welcome": welcome, "uncompiledTeX": emptyTeX, "markdown": markdown, "missingVisible": deletedVisible,
                "restoredVisible": restoredVisible, "missingClosed": deletedClosed, "restoredClosed": restoredClosed,
                "foregroundUnchanged": true, "measurements": timings]

        func restoredSource(_ route: Route) async throws -> [String: Any] {
            MissingPrintCapture.makeController = !measurementsOnly
            defer { MissingPrintCapture.makeController = false }
            _ = try trigger(route, expected: .printed, label: "restored")
            try expect(canExport(), "Restoring the PDF did not enable export")
            let restored = try need(MissingPrintCapture.source, "Missing restored print source")
            try expect(restored.data == bytes && restored.readingPage == original.readingPage &&
                       restored.visibleRegion == original.visibleRegion,
                       "Restoring the same file did not restore the print source and region")
            if !measurementsOnly {
                let controller = try need(MissingPrintCapture.controller, "Restored file did not produce an Advanced Print controller")
                let window = try need(controller.window, "Restored file did not create the Advanced Print window")
                await controller.missingPrintAwaitRaster()
                try expect(!window.isVisible && controller.missingPrintRasterReady &&
                           controller.missingPrintPageLabel == "当前页 2" && controller.missingPrintRegionEnabled,
                           "The restored print window did not reproduce the original second-page crop")
                window.close()
                MissingPrintCapture.controller = nil
            }
            return ["page": restored.readingPage + 1, "region": restored.visibleRegion.map {
                [$0.minX, $0.minY, $0.width, $0.height]
            } as Any? ?? NSNull(), "sameBytes": true, "rasterRendered": !measurementsOnly]
        }
    }

    static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
    static func wait(_ stage: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            try expect(ContinuousClock.now < deadline, "Timed out waiting for \(stage)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
