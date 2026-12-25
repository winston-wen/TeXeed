import AppKit
import Darwin
import PDFKit

@MainActor enum ClosedPreviewProbeCapture {
    static var controller: AdvancedPrintWindow?
}

@MainActor private final class ClosedPreviewProbeWindow: TeXeedWindow {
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
    struct PrintObservation {
        let source: PDFPrintSource
        let currentPageOption: String
        let regionOptionEnabled: Bool
        let visibleControls: Int
        let dispatchMilliseconds: Double

        var facts: [String: Any] {
            let region = source.visibleRegion.map { [$0.minX, $0.minY, $0.width, $0.height] }
            return ["page": source.readingPage + 1, "region": region as Any? ?? NSNull(),
                    "pageCount": source.sizes.count, "file": source.fileName, "currentPageOption": currentPageOption,
                    "regionOptionEnabled": regionOptionEnabled, "visibleControls": visibleControls]
        }
    }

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
                fputs("Closed preview print: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let tex = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let pdf = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let baseline = CommandLine.arguments.contains("--before")
        let owner = ClosedPreviewProbeWindow(contentRect: NSRect(x: -2500, y: 40, width: 1260, height: 740),
                                            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: owner)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let state = delegate.printProbeState
        state.livePreview = false
        state.followMode = 0
        delegate.application(app, open: [tex])
        try await wait("regular cached PDF open") {
            !state.opening && state.entry?.pdfPath == pdf.path && delegate.printProbePreview(tex.path)?.pageCount == 3
        }
        let workspace = try need(views(owner.contentView).compactMap { $0 as? WorkspaceView }.first, "Missing workspace")
        let preview = try need(delegate.printProbePreview(tex.path), "No active PDF preview")
        let fileMenu = try need(app.mainMenu?.item(withTitle: "文件")?.submenu, "Missing File menu")
        let printItem = try need(fileMenu.item(withTitle: "打印与预览…"), "Missing File menu print command")
        let viewer = try need(views(preview).compactMap { $0 as? PDFView }.first, "No PDFKit viewer")
        preview.applyAppearance(dark: false, invert: false, autoCrop: false)
        workspace.layoutSubtreeIfNeeded()
        preview.restoreReadingState(PDFReadingState(page: 2, zoom: 2.4, fitWidth: false, x: 396, y: 306))
        try await wait("the second PDF page at 180%") {
            preview.readingState()?.page == 2 && abs(preview.previewZoom - 1.8) < 0.001
        }
        let scroll = try need(viewer.documentView?.enclosingScrollView, "No PDFKit clip view")
        let clip = scroll.contentView
        let from = clip.bounds.origin
        let requested = NSPoint(x: from.x + 36, y: from.y + 52)
        clip.scroll(to: requested)
        scroll.reflectScrolledClipView(clip)
        let moved = clip.bounds.origin
        try expect(abs(moved.x - from.x) > 15 && abs(moved.y - from.y) > 15, "The native clip did not move on both axes")
        try expect(preview.readingState()?.page == 2, "The scroll moved to the wrong page")
        let before = try await source(fileMenu, printItem, delegate)
        try expect(before.source.readingPage == 1 && before.source.visibleRegion != nil &&
                   before.source.originalURL?.path == pdf.path && before.currentPageOption == "当前页 2" && before.regionOptionEnabled,
                   "Initial print did not pick up the second page and its viewport")
        let close = try need(fileMenu.item(withTitle: "关闭当前标签"), "Missing native Close Tab command")
        func closePDF(_ entry: URL) async throws {
            try expect(workspace.activateBaseTab(entry.path) != nil, "No owning PDF tab group")
            fileMenu.update()
            fileMenu.performActionForItem(at: fileMenu.index(of: close))
            try await wait("the preview tab closing through the real workspace command") {
                delegate.printProbePreview(entry.path) == nil && workspace.baseTabLayout.group(owning: entry.path) == nil
            }
        }
        let closeHeap = heap()
        let closeStart = DispatchTime.now().uptimeNanoseconds
        try await closePDF(tex)
        let closeMilliseconds = elapsed(closeStart)
        let closeHeapDelta = heap() - closeHeap
        let printHeap = heap()
        let printStart = DispatchTime.now().uptimeNanoseconds
        let after = try await source(fileMenu, printItem, delegate)
        let printMilliseconds = elapsed(printStart)
        let printHeapDelta = heap() - printHeap
        await delegate.printProbeWaitForPersistence()
        let settledMilliseconds = elapsed(closeStart)
        let settledHeapDelta = heap() - closeHeap
        try expect(before.source.data == after.source.data && before.source.originalURL == after.source.originalURL,
                   "Closing the preview changed its output source")
        if baseline {
            try expect(after.source.readingPage == 0 && after.source.visibleRegion == nil && !after.regionOptionEnabled,
                       "B70 did not reproduce the lost position")
        } else {
            try expect(after.source.readingPage == before.source.readingPage && after.source.visibleRegion == before.source.visibleRegion &&
                       after.currentPageOption == "当前页 2" && after.regionOptionEnabled,
                       "Closed preview print lost the live view's page or crop: \(before.facts) → \(after.facts)")
        }
        var extended: [String: Any] = [:]
        if CommandLine.arguments.contains("--extended") {
            let hiddenShortcut = fileMenu.items.first { $0.action == printItem.action && $0.keyEquivalentModifierMask == [.command, .shift] }
            try expect(hiddenShortcut?.isHidden == true && hiddenShortcut?.allowsKeyEquivalentWhenHidden == true,
                       "The released print menu lost its hidden alternate route")
            let alternate = try await source(fileMenu, printItem, delegate, shortcut: true)
            try expect(alternate.source.readingPage == after.source.readingPage &&
                       alternate.source.visibleRegion == after.source.visibleRegion, "Shift-Command-P selected a different closed print view")
            extended["alternateShortcut"] = alternate.facts
            let layout = try need(app.mainMenu?.item(withTitle: "排版")?.submenu, "Missing layout menu")
            let showPreview = try need(layout.item(withTitle: "显示项目主文件预览"), "Missing reopen preview command")
            layout.update()
            layout.performActionForItem(at: layout.index(of: showPreview))
            try await wait("the reopened native preview") { delegate.printProbePreview(tex.path)?.pageCount == 3 }
            let reopened = try need(delegate.printProbePreview(tex.path), "Missing reopened PDF")
            reopened.restoreReadingState(PDFReadingState(page: 2, zoom: 2.4, fitWidth: false, x: 485, y: 284))
            try await wait("a different viewport in the reopened PDF") { reopened.readingState()?.page == 2 }
            let reopenedPrint = try await source(fileMenu, printItem, delegate)
            try expect(reopenedPrint.source.readingPage == 1 && reopenedPrint.regionOptionEnabled &&
                       reopenedPrint.source.visibleRegion != after.source.visibleRegion, "Reopened preview used the old region")
            try await closePDF(tex)
            let closedAgain = try await source(fileMenu, printItem, delegate)
            try expect(closedAgain.source.visibleRegion == reopenedPrint.source.visibleRegion, "Closing again did not record the newer view")
            extended["reopened"] = reopenedPrint.facts
            extended["closedAgain"] = closedAgain.facts

            state.build()
            try await wait("a real compilation while the preview is closed") { !state.building }
            try expect(state.entry?.compilation?.success == true && state.entry?.pdfPath == pdf.path &&
                       delegate.printProbePreview(tex.path) == nil, "The closed preview compilation failed or replaced the output route")
            let recompiled = try await source(fileMenu, printItem, delegate)
            try expect(recompiled.source.data != after.source.data && recompiled.source.readingPage == 1 &&
                       !recompiled.regionOptionEnabled, "New PDF geometry used the old region or lost the last reading page")
            extended["recompiledAtSamePath"] = recompiled.facts

            let second = tex.deletingLastPathComponent().appendingPathComponent("B.tex")
            delegate.application(app, open: [second])
            try await wait("the companion TeX preview") {
                state.mainPath == second.path && !state.opening && delegate.printProbePreview(second.path)?.pageCount == 3
            }
            let other = try await source(fileMenu, printItem, delegate)
            try expect(other.source.fileName == "B.pdf" && other.source.readingPage == 0, "The second entry inherited A's print state")
            extended["secondEntry"] = other.facts
        }
        try expect(!owner.isVisible && !app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                   "The hidden comparison changed the foreground")
        return ["visible": before.facts, "closed": after.facts, "movement": [moved.x - from.x, moved.y - from.y],
                "zoomRatio": 1.8, "samePDF": true, "foregroundUnchanged": true, "extended": extended,
                "measurements": ["closeMilliseconds": closeMilliseconds, "closeHeapDelta": closeHeapDelta,
                                 "printDispatchMilliseconds": after.dispatchMilliseconds,
                                 "printMilliseconds": printMilliseconds, "printHeapDelta": printHeapDelta,
                                 "settledMilliseconds": settledMilliseconds, "settledHeapDelta": settledHeapDelta,
                                 "printControls": after.visibleControls]]
    }

    static func source(_ menu: NSMenu, _ item: NSMenuItem, _ delegate: AppDelegate, shortcut: Bool = false) async throws -> PrintObservation {
        ClosedPreviewProbeCapture.controller = nil
        menu.update()
        try expect(item.isEnabled && delegate.validateMenuItem(item), "The native print menu became disabled")
        let start = DispatchTime.now().uptimeNanoseconds
        if shortcut {
            let key = try need(CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true), "Missing native P key")
            key.flags = [.maskCommand, .maskShift]
            let event = try need(NSEvent(cgEvent: key), "Could not translate the native P key")
            try expect(NSApp.mainMenu?.performKeyEquivalent(with: event) == true, "Shift-Command-P did not dispatch")
        } else {
            menu.performActionForItem(at: menu.index(of: item))
        }
        let dispatch = elapsed(start)
        let controller = try need(ClosedPreviewProbeCapture.controller, "The native File menu supplied no Advanced Print controller")
        let window = try need(controller.window, "The Advanced Print controller did not create its window")
        try expect(!window.isVisible, "The print probe ordered an actual window")
        window.contentView?.layoutSubtreeIfNeeded()
        await controller.probeWaitForRendering()
        try expect(controller.probeRasterReady, "Advanced Print produced no first raster")
        let controls = views(window.contentView).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let observation = PrintObservation(source: controller.probeSource, currentPageOption: controller.probeCurrentPage,
                                           regionOptionEnabled: controller.probeRegionAvailable, visibleControls: controls,
                                           dispatchMilliseconds: dispatch)
        window.close()
        ClosedPreviewProbeCapture.controller = nil
        return observation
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
        let deadline = ContinuousClock.now + .seconds(9)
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
    static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}
