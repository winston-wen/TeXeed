import AppKit
import Darwin
import PDFKit

@MainActor enum PrintExportProbe {
    static var destination: URL?
}

@MainActor @main
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(CommandLine.arguments.contains("--offscreen") ? .prohibited : .accessory)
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
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let tex = project.appendingPathComponent("main.tex")
        let pdf = project.appendingPathComponent("main.pdf")
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let reader = try unwrap(app.windows.first { $0.title == "TeXeed" }, "Missing application window")
        let fileMenu = try unwrap(app.mainMenu?.item(withTitle: "文件")?.submenu, "Missing File menu")
        let printItems = fileMenu.items.filter { $0.title == "打印与预览…" }
        try require(printItems.count == 2, "Missing File menu command or keyboard alias")
        let preferred = printItems[0]
        let alternate = printItems[1]
        try require(!preferred.isHiddenOrHasHiddenAncestor && preferred.keyEquivalent == "p" &&
                    preferred.keyEquivalentModifierMask == .command && alternate.keyEquivalent == "p" &&
                    alternate.keyEquivalentModifierMask == [.command, .shift] && preferred.action == alternate.action &&
                    (alternate.isAlternate || (alternate.isHidden && alternate.allowsKeyEquivalentWhenHidden)),
                    "Unexpected File menu shortcuts")
        let menuAudit = CommandLine.arguments.contains("--print-menu")
        let expectedVisible = CommandLine.arguments.contains("--before-print-menu") ? 2 : 1
        var menuSamples: [String: Any] = [:]
        if menuAudit {
            fileMenu.update()
            let disabled = printItems.allSatisfy { !$0.isEnabled && !delegate.validateMenuItem($0) }
            let foreignKeyHandled = try app.mainMenu?.performKeyEquivalent(with: keyboardEvent(35, [.maskCommand, .maskAlternate])) ?? false
            let commandHandled = try app.mainMenu?.performKeyEquivalent(with: keyboardEvent(35, .maskCommand)) ?? false
            let shiftHandled = try app.mainMenu?.performKeyEquivalent(with: keyboardEvent(35, [.maskCommand, .maskShift])) ?? false
            try require(disabled && !commandHandled && !shiftHandled && !foreignKeyHandled && reader.attachedSheet == nil,
                        "File menu allowed printing while the welcome window had no PDF")
            menuSamples["availableWithoutPDF"] = [commandHandled, shiftHandled]
        }
        delegate.application(app, open: [tex])
        try await wait("opening the isolated TeX project") { reader.representedURL?.standardizedFileURL.path == tex.path }
        let workspace = try unwrap(views(in: reader.contentView).compactMap { $0 as? WorkspaceView }.first,
                                   "Missing application workspace")
        workspace.onBuild?()
        #if WORKSPACE_TAB_LAYOUT
        try await wait("building the project and enabling print") {
            delegate.validateMenuItem(preferred) && workspace.baseTabLayout.group(owning: tex.path) != nil
        }
        let tab = try unwrap(views(in: workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == tex.path },
                             "Missing preview tab")
        guard let select = tab.action, app.sendAction(select, to: tab.target, from: tab) else {
            throw Failure("Could not activate the preview tab")
        }
        let group = try unwrap(workspace.baseTabLayout.group(owning: tex.path), "Missing the preview tab's actual grid")
        let preview = workspace.pdfPreview(in: group)
        #else
        let preview = workspace.preview
        #endif
        try await wait("displaying the compiled preview in its grid") {
            delegate.validateMenuItem(preferred) && preview.pageCount > 0
        }
        preview.applyAppearance(dark: false, invert: false, autoCrop: false)
        preview.display(pdf)
        try await wait("displaying the same mixed PDF as Windows") { preview.pageCount == 3 }
        if CommandLine.arguments.contains("--owner-sheet") {
            let closeTab = try unwrap(fileMenu.item(withTitle: "关闭当前标签"), "Missing workspace close command")
            return try await auditOwnerSheet(reader: reader, preview: preview, sourceURL: pdf,
                                             ownerCommandsEnabled: { delegate.validateMenuItem(closeTab) }) {
                fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            }
        }
        if menuAudit {
            let heap = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            fileMenu.update()
            let size = fileMenu.size
            menuSamples["layoutMilliseconds"] = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            menuSamples["layoutNetLiveMallocBytes"] = liveMallocBytes() - heap
            menuSamples["fileMenuSizePoints"] = [size.width, size.height]
            menuSamples["visibleMenuItems"] = fileMenu.items.filter { !$0.isHiddenOrHasHiddenAncestor }.count
            menuSamples["visiblePrintItems"] = printItems.filter { !$0.isHiddenOrHasHiddenAncestor }.count
            menuSamples["enabledWithPDF"] = printItems.map(\.isEnabled)
            try require(printItems.allSatisfy(\.isEnabled) &&
                        printItems.filter { !$0.isHiddenOrHasHiddenAncestor }.count == expectedVisible &&
                        (expectedVisible == 2 || !alternate.isAlternate), "Unexpected enabled or visible print rows")
            let foreign = try keyboardEvent(35, [.maskCommand, .maskAlternate])
            let control = try keyboardEvent(35, .maskControl)
            try require(app.mainMenu?.performKeyEquivalent(with: foreign) == false &&
                        app.mainMenu?.performKeyEquivalent(with: control) == false && reader.attachedSheet == nil,
                        "An unrelated modifier opened Advanced Print")
            let shiftedZ = try keyboardEvent(6, [.maskCommand, .maskShift])
            menuSamples["shiftedZ"] = [shiftedZ.characters ?? "", shiftedZ.charactersIgnoringModifiers ?? ""]
            try require(shiftedZ.modifierFlags.contains(.shift) &&
                        shiftedZ.charactersIgnoringModifiers == "Z", "Quartz did not produce actual Shift-Z")
        }
        let reference = PDFReadingState(page: 2, zoom: 1.8, fitWidth: false, x: 396, y: 306)
        preview.restoreReadingState(reference)
        try await wait("selecting page two at 180%") {
            guard let state = preview.readingState() else { return false }
            return state.page == 2 && abs(state.zoom - 1.8) < 0.01
        }

        if CommandLine.arguments.contains("--paper-hit") {
            let key = try keyboardEvent(35, .maskCommand)
            try require(app.mainMenu?.performKeyEquivalent(with: key) == true, "The native Command-P print route failed")
            let result = try await auditPaperHit(reader: reader)
            try require(!app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                        "The hidden print hit probe changed the foreground")
            return result
        }
        if CommandLine.arguments.contains("--scale-choices") {
            let key = try keyboardEvent(35, .maskCommand)
            try require(app.mainMenu?.performKeyEquivalent(with: key) == true, "The native Command-P print route failed")
            let window = try unwrap(reader.attachedSheet, "Missing modal print window")
            let result = try await auditScaleChoices(window)
            try await closePrint(window)
            try require(!app.isActive, "The hidden scale probe became the foreground application")
            return result
        }

        let viewer = try unwrap(views(in: preview).compactMap { $0 as? PDFView }.first, "Missing working PDF viewer")
        let expectedMainTitle = baseline ? "打印：main" : "打印：main.pdf"
        let expectedDetailTitle = baseline ? "打印预览" : "打印预览：main.pdf"
        var samples: [String: Any] = [:]
        var viewRegion = CGRect.zero
        var controlsAudit: [String: Any] = [:]

        for route in ["fileMenu", "commandP", "commandShiftP"] {
            let beforeBytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            if route == "fileMenu" {
                fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            } else {
                let shifted = route == "commandShiftP"
                let key = try keyboardEvent(35, shifted ? [.maskCommand, .maskShift] : .maskCommand)
                try require(key.modifierFlags.contains(.shift) == shifted, "Unexpected Shift state from Quartz")
                if menuAudit {
                    let visibleCount = printItems.filter { !$0.isHiddenOrHasHiddenAncestor }.count
                    try require(visibleCount == expectedVisible &&
                                key.charactersIgnoringModifiers == (shifted ? "P" : "p"),
                                "A modified key exposed another print row or was not actual Shift-P")
                    menuSamples[route + "Event"] = [key.characters ?? "", key.charactersIgnoringModifiers ?? ""]
                    menuSamples[route + "VisiblePrintItems"] = visibleCount
                }
                try require(app.mainMenu?.performKeyEquivalent(with: key) == true, "AppKit did not handle \(route)")
            }
            let dispatched = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let window = try unwrap(app.windows.first { $0.title == expectedMainTitle && $0.isVisible }, "Wrong title or missing print window after \(route)")
            if menuAudit { try require(reader.attachedSheet === window, "Print route opened a different window type") }
            let controller = try unwrap(window.windowController as? AdvancedPrintWindow, "Missing native print controller")
            let surface = try unwrap(views(in: window.contentView).first { $0.accessibilityLabel() == "打印纸张预览" },
                                     "Missing native sheet raster view")
            try await wait("raster after \(route)") { (value("image", on: surface) as PrintPreviewTestArtwork?) != nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let bytes = liveMallocBytes() - beforeBytes
            window.contentView?.layoutSubtreeIfNeeded()
            let controls = views(in: window.contentView).compactMap { $0 as? NSControl }
            let visible = controls.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let number = try unwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "输出面编号" },
                                    "Missing output face field")
            let rangeInput = try unwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "指定页码范围" },
                                        "Missing specified range")
            let titles = baseline ? ["全部页面", "阅读当前页", "指定范围", "当前视图区域"] : ["全部", "当前页 2", "指定页", "当前视图区域"]
            let scope = controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("当前视图区域") }
            let scopeButtons = controls.compactMap { $0 as? NSButton }.filter { titles.contains($0.title) }
            let selectedScope = scope?.titleOfSelectedItem ?? scopeButtons.first { $0.state == .on }?.title
            let snapshot: PDFPrintSource = try unwrap(value("source", on: controller), "Missing PDF snapshot")
            let planned: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing print plan")
            try verifyTaskDefaults(controller, pages: 3)
            try require(planned.count == 3 && number.integerValue == (baseline ? 1 : 2) && selectedScope == titles.first,
                        "Opening from \(route) changed range or face (actual \(number.integerValue))")
            try require((scope?.itemTitles ?? scopeButtons.map(\.title)) == titles, "Unexpected scope names")
            try require(rangeInput.stringValue == (baseline ? "" : "1-3"), "The default specified range should include all pages")
            try require(snapshot.readingPage == 1 && snapshot.sizes[1] == CGSize(width: 792, height: 612),
                        "The live second page snapshot is wrong")
            viewRegion = try unwrap(snapshot.visibleRegion, "The live second page crop did not reach print")
            try require(viewRegion.width < 792 && (viewRegion.height < 612 || viewRegion.width < 500),
                        "The reading viewport should capture a partial page")
            samples[route] = ["dispatchMilliseconds": dispatched, "rasterMilliseconds": elapsed,
                              "netLiveMallocBytes": bytes, "visibleNativeControls": visible,
                              "initialFace": number.integerValue, "title": window.title, "scope": selectedScope ?? ""]
            if route == "fileMenu", CommandLine.arguments.contains("--direct-choices") {
                samples["directChoices"] = try await auditDirectChoices(window, controller: controller, source: snapshot, surface: surface)
            }
            if route == "fileMenu", CommandLine.arguments.contains("--source-paper-controls") {
                samples["sourcePaper"] = try await auditSourcePaper(window, controller: controller, source: snapshot, surface: surface)
            }
            if route == "fileMenu", CommandLine.arguments.contains("--measure-settings") {
                let setup = try unwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "页面设置…" }, "Missing Page Setup")
                let setupBeforeBytes = liveMallocBytes()
                let setupStart = DispatchTime.now().uptimeNanoseconds
                setup.performClick(nil)
                let sheet = try unwrap(window.attachedSheet, "Missing Page Setup window")
                sheet.contentView?.layoutSubtreeIfNeeded()
                let setupElapsed = Double(DispatchTime.now().uptimeNanoseconds - setupStart) / 1_000_000
                let setupBytes = liveMallocBytes() - setupBeforeBytes
                let setupControls = views(in: sheet.contentView).compactMap { $0 as? NSControl }
                samples["pageSetup"] = ["openMilliseconds": setupElapsed, "netLiveMallocBytes": setupBytes,
                                        "visibleNativeControls": setupControls.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
                let cancel = try unwrap(setupControls.compactMap { $0 as? NSButton }.first { $0.title == "取消" }, "Missing Page Setup cancel")
                cancel.performClick(nil)
                try await wait("closing Page Setup without changing settings") { window.attachedSheet == nil }
            }

            if route == "commandShiftP" {
                let before: PrintPreviewTestArtwork? = value("image", on: surface)
                let point = surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
                let doubleClick = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 2, pressure: 1), "Missing detail click")
                surface.mouseDown(with: doubleClick)
                let sheet = try unwrap(window.attachedSheet, "The actual preview did not open its detail sheet")
                try require(sheet.title == expectedDetailTitle, "Unexpected print-detail title")
                if CommandLine.arguments.contains("--controls") {
                    controlsAudit = try await auditControls(parent: window, detail: sheet, controller: controller, face: number)
                } else { window.endSheet(sheet) }
                let beforeCrop: PrintPreviewTestArtwork? = value("image", on: surface) ?? before
                try choose("当前视图区域", in: window)
                try await wait("selected crop output") { (value("image", on: surface) as PrintPreviewTestArtwork?) !== beforeCrop && (value("image", on: surface) as PrintPreviewTestArtwork?) != nil }
                let cropped: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing crop plan")
                try require(cropped.count == 1 && cropped[0].items.first?.page == 1 && cropped[0].items.first?.source == viewRegion,
                            "Current viewport output is not the captured page-two rectangle")
            }
            try await closePrint(window)
            try require(viewer.currentPage === viewer.document?.page(at: 1), "Closing print changed the PDF reading page")
        }
        if menuAudit { samples["fileMenuAudit"] = menuSamples }
        if CommandLine.arguments.contains("--controls") {
            fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            let reopened = try unwrap(app.windows.first { $0.title == expectedMainTitle && $0.isVisible }, "Missing reopened print task")
            try verifyTaskDefaults(try unwrap(reopened.windowController as? AdvancedPrintWindow, "Missing reopened print controller"), pages: 3)
            try await closePrint(reopened)

            let arguments = CommandLine.arguments
            let other: URL
            if let flag = arguments.firstIndex(of: "--second-fixture"), arguments.indices.contains(flag + 1) {
                other = URL(fileURLWithPath: arguments[flag + 1])
            } else {
                other = project.appendingPathComponent("second-two-pages.pdf")
                let twoPages = try unwrap(PDFDocument(url: pdf), "Missing source PDF for the second task")
                twoPages.removePage(at: 2)
                try require(twoPages.write(to: other), "Could not write the separate two-page PDF fixture")
            }
            preview.display(other)
            try await wait("displaying the second print fixture") { preview.pageCount == 2 }
            preview.restoreReadingState(PDFReadingState(page: 1, zoom: 1.8, fitWidth: false, x: 250, y: 350))
            try await wait("choosing page one of the second fixture") { preview.readingState()?.page == 1 }
            fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            let title = "打印：\(other.lastPathComponent)"
            let changed = try unwrap(app.windows.first { $0.title == title && $0.isVisible }, "Missing print task for the second PDF")
            let second = try unwrap(changed.windowController as? AdvancedPrintWindow, "Missing controller for the second PDF")
            try verifyTaskDefaults(second, pages: 2)
            let source: PDFPrintSource = try unwrap(value("source", on: second), "Missing print source for the second PDF")
            let output: [PDFPrintFace] = try unwrap(value("faces", on: second), "Missing print plan for the second PDF")
            let face: Int = try unwrap(value("pageIndex", on: second), "Missing output face for the second PDF")
            try require(source.readingPage == 0 && source.fileName == other.lastPathComponent && output.count == 2 &&
                        face == 0 && output[face].items.first?.source.size == source.sizes.first,
                        "The second print task reused the first PDF snapshot or face")
            try await closePrint(changed)
            controlsAudit["newTaskRanges"] = ["1-3", "1-2"]
        }
        if menuAudit {
            try require(front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                        "The offscreen print-menu probe changed the foreground application")
        }
        return ["routes": samples, "viewCrop": [viewRegion.minX, viewRegion.minY, viewRegion.width, viewRegion.height],
                "zoom": reference.zoom, "detailTitle": expectedDetailTitle, "advancedControls": controlsAudit]
    }

    private static func keyboardEvent(_ key: CGKeyCode, _ flags: CGEventFlags) throws -> NSEvent {
        let physicalKey = try unwrap(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true), "Missing Quartz key event")
        physicalKey.flags = flags
        return try unwrap(NSEvent(cgEvent: physicalKey), "Missing AppKit key event")
    }

    private static func closePrint(_ window: NSWindow, usingEscape: Bool = false) async throws {
        guard let owner = window.sheetParent else { window.close(); return }
        if usingEscape {
            let event = try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53), "Missing Escape event")
            window.sendEvent(event)
        } else {
            let cancel = try unwrap(views(in: window.contentView).compactMap { $0 as? NSButton }.first { $0.title == "取消" },
                                    "Missing Cancel in print sheet")
            try requireVisibleChoice(cancel)
            cancel.performClick(nil)
        }
        try await wait("dismissing the print sheet") { owner.attachedSheet == nil && !window.isVisible }
    }

    private static func auditPaperHit(reader: NSWindow) async throws -> [String: Any] {
        let window = try unwrap(reader.attachedSheet, "Command-P did not open advanced print")
        let surface = try unwrap(views(in: window.contentView).first { $0.accessibilityLabel() == "打印纸张预览" },
                                 "Missing print paper surface")
        let scroll = try unwrap(surface.enclosingScrollView, "Missing print scroll view")
        let field = try unwrap(views(in: window.contentView).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityLabel() == "输出面编号" }, "Missing output face control")
        try await wait("the initial rendered print face") { (value("image", on: surface) as PrintPreviewTestArtwork?) != nil }
        try require(window.alphaValue == 0 && field.integerValue == 2, "Wrong starting print window or face")
        window.contentView?.layoutSubtreeIfNeeded()
        let beforeChange = CommandLine.arguments.contains("--before-paper-hit")
        let measuring = CommandLine.arguments.contains("--measure-paper-hit")

        func paper() throws -> CGRect {
            let layout: PDFPrintLayout = try unwrap(value("layout", on: surface), "Missing rendered paper layout")
            let scale: CGFloat = try unwrap(value("scale", on: surface), "Missing preview zoom")
            let width = layout.paper.width * scale
            let height = layout.paper.height * scale
            return CGRect(x: surface.bounds.midX - width / 2, y: surface.bounds.midY - height / 2, width: width, height: height)
        }

        func click(_ point: CGPoint, in window: NSWindow) throws -> [NSEvent] {
            let now = ProcessInfo.processInfo.systemUptime
            let location = surface.convert(point, to: nil)
            let content = try unwrap(window.contentView, "Missing print content view")
            let hitPoint = content.superview?.convert(location, from: nil) ?? location
            try require(content.hitTest(hitPoint) === surface && surface.visibleRect.contains(point), "Click did not hit the visible print surface")
            return try [1, 2].flatMap { count in
                try [NSEvent.EventType.leftMouseDown, .leftMouseUp].map { type in
                    try unwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: now + Double(count) * 0.08, windowNumber: window.windowNumber, context: nil,
                        eventNumber: count, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0),
                        "Missing local print pointer event")
                }
            }
        }

        func sample(_ label: String, point: CGPoint, onPaper: Bool, face: Int) async throws -> [String: Any] {
            let rectangle = try paper()
            try require(rectangle.contains(point) == onPaper, "Invalid test point for \(label)")
            let clicks = try click(point, in: window)
            let startHeap = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            // Transparent, prohibited windows have no WindowServer mouse target.
            // The hit test above verifies the receiving view before local dispatch.
            for event in clicks {
                if event.type == .leftMouseDown { surface.mouseDown(with: event) }
                else { surface.mouseUp(with: event) }
            }
            let dispatch = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let detail = window.attachedSheet
            try require((detail != nil) == (onPaper || beforeChange), "Unexpected detail-sheet result for \(label)")
            detail?.contentView?.layoutSubtreeIfNeeded()
            if let detail {
                let number = try unwrap(views(in: detail.contentView).compactMap { $0 as? NSTextField }
                    .first { $0.accessibilityLabel() == "指定输出面" }, "Missing detailed output face control")
                try require(detail.title == "打印预览：main.pdf" && number.integerValue == face,
                            "Double-click opened the wrong source or output face")
            } else {
                try require(window.firstResponder === surface, "The paper margin lost preview keyboard focus")
            }
            try await Task.sleep(for: .milliseconds(50))
            let controlRoot = detail?.contentView ?? window.contentView
            let settled = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let bytes = liveMallocBytes() - startHeap
            let controls = views(in: controlRoot).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
            if let detail {
                let close = try unwrap(views(in: detail.contentView).compactMap { $0 as? NSButton }
                    .first { $0.title == "关闭预览" }, "Missing native preview close button")
                close.performClick(nil)
                try await wait("dismissing the detailed preview") { window.attachedSheet == nil }
            }
            try require(field.integerValue == face, "Double-click changed the selected print face")
            return ["openedDetail": detail != nil, "previewFocused": window.firstResponder === surface,
                    "outputFace": face, "point": [point.x, point.y], "paperRect": rectComponents(rectangle),
                    "clipRect": rectComponents(surface.visibleRect), "dispatchMilliseconds": dispatch,
                    "settledMilliseconds": settled, "netLiveMallocBytes": bytes, "visibleNativeControls": controls]
        }

        func targets() throws -> (side: CGPoint, top: CGPoint, center: CGPoint) {
            let rectangle = try paper()
            let visible = surface.visibleRect
            let inner = rectangle.intersection(visible)
            try require(!inner.isEmpty && rectangle.minX - visible.minX >= 8 && visible.maxY - rectangle.maxY >= 8,
                        "The fixture must expose visible side and top paper margins")
            return (CGPoint(x: rectangle.minX - 8, y: inner.midY), CGPoint(x: inner.midX, y: rectangle.maxY + 8),
                    CGPoint(x: inner.midX, y: inner.midY))
        }
        let original = try targets()
        let paperSample = try await sample("fit paper", point: original.center, onPaper: true, face: 2)
        let sideSample = try await sample("fit side", point: original.side, onPaper: false, face: 2)
        var results = ["paper": paperSample, "side": sideSample] as [String: Any]
        if !measuring {
            results["top"] = try await sample("fit top", point: original.top, onPaper: false, face: 2)
            results["repeatSide"] = try await sample("fit side again", point: original.side, onPaper: false, face: 2)
            let zoom = try unwrap(views(in: window.contentView).compactMap { $0 as? NSButton }
                .first { $0.title == "放大" }, "Missing native print zoom button")
            for _ in 0..<4 { zoom.performClick(nil) }
            let clip = scroll.contentView
            let top = NSPoint(x: 4, y: surface.bounds.height - clip.bounds.height)
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: top, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
            try require(clip.bounds.origin.y > 0, "The fixture did not scroll the enlarged paper")
            let enlarged = try targets()
            results["zoomedSide"] = try await sample("zoomed left margin", point: enlarged.side, onPaper: false, face: 2)
            results["zoomedTop"] = try await sample("zoomed top margin", point: enlarged.top, onPaper: false, face: 2)
            results["zoomedPaper"] = try await sample("zoomed paper", point: enlarged.center, onPaper: true, face: 2)
            let beforeScroll = clip.bounds.origin.y
            let wheel = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                           wheel1: -1, wheel2: 0, wheel3: 0), "Missing native preview wheel event")
            scroll.scrollWheel(with: try unwrap(NSEvent(cgEvent: wheel), "Could not construct the preview scroll event"))
            try require(clip.bounds.origin.y < beforeScroll, "Leaving the detail preview changed wheel behavior")
            results["wheelPoints"] = beforeScroll - clip.bounds.origin.y
        }
        try await closePrint(window, usingEscape: true)
        return results
    }

    private static func auditOwnerSheet(reader: NSWindow, preview: PDFPreview, sourceURL: URL, ownerCommandsEnabled: () -> Bool,
                                        openPrint: () -> Void) async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--before-owner-sheet")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var samples: [String: Any] = [:]
        let sibling = TeXeedWindow(contentRect: NSRect(x: -3500, y: 60, width: 340, height: 320),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        sibling.orderFront(nil)
        defer { sibling.close() }

        func move(_ page: Int, zoom: Double, x: Double, y: Double) async throws {
            preview.restoreReadingState(PDFReadingState(page: page, zoom: zoom, fitWidth: false, x: x, y: y))
            try await wait("reading page \(page) at \(zoom)") {
                guard let state = preview.readingState() else { return false }
                return state.page == page && abs(state.zoom - zoom) < 0.01
            }
        }

        func open(_ phase: String, title: String, page: Int, color: String) async throws
            -> (window: NSWindow, controller: AdvancedPrintWindow, surface: NSView, source: PDFPrintSource) {
            let bytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            openPrint()
            let dispatch = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let window = try unwrap(NSApp.windows.first { $0.title == "打印：\(title)" && $0.isVisible },
                                    "Print task did not open from \(phase)")
            let controller = try unwrap(window.windowController as? AdvancedPrintWindow, "Missing native print controller")
            let surface = try unwrap(views(in: window.contentView).first { $0.accessibilityLabel() == "打印纸张预览" },
                                     "Missing native print raster")
            try await wait("rendering \(phase)") { (value("image", on: surface) as PrintPreviewTestArtwork?) != nil }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let allocations = liveMallocBytes() - bytes
            window.contentView?.layoutSubtreeIfNeeded()
            let visible = views(in: window.contentView).compactMap { $0 as? NSControl }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let snapshot: PDFPrintSource = try unwrap(value("source", on: controller), "Missing reader snapshot")
            try require(snapshot.readingPage == page - 1 && snapshot.fileName == title, "Wrong source for \(phase)")
            try require((reader.attachedSheet === window && window.sheetParent === reader) == !before,
                        "Print must block its own reader only")
            if !before {
                let heading = try unwrap(views(in: window.contentView).compactMap { $0 as? NSTextField }
                    .first { $0.stringValue == window.title }, "The print sheet must display the source filename")
                try requireVisibleChoice(heading)
            }
            try require(sibling.attachedSheet == nil && sibling.isVisible, "An unrelated native window was blocked")
            let raster: PrintPreviewTestArtwork = try unwrap(value("image", on: surface), "Missing initial print raster")
            let pixels = try colors(in: raster)
            try require(pixels[color, default: 0] > 100, "Preview did not contain the PDF page's \(color) marker")
            samples[phase] = ["dispatchMilliseconds": dispatch, "rasterMilliseconds": elapsed,
                              "netLiveMallocBytes": allocations, "visibleNativeControls": visible,
                              "pdfPage": page, "colorPixels": pixels]
            return (window, controller, surface, snapshot)
        }

        try await move(1, zoom: 1.8, x: 306, y: 396)
        let first = try await open("initial", title: sourceURL.lastPathComponent, page: 1, color: "red")
        try choose("当前页 1", in: first.window)
        try await wait("selecting the current first page") {
            (value("options", on: first.controller) as PDFPrintOptions?)?.scope == .currentPage
        }
        try require(before || !ownerCommandsEnabled(), "A File menu command could change the reader beneath the print sheet")
        // A programmatic reader update must leave the active print task's snapshot intact.
        try await move(3, zoom: 2.1, x: 144, y: 216)
        openPrint()
        try require(NSApp.windows.filter { $0.title == first.window.title && $0.isVisible }.count == 1,
                    "Another print task opened while one was active")
        try require((value("source", on: first.controller) as PDFPrintSource?)?.readingPage == 0,
                    "The active print task changed its snapshot")
        try await closePrint(first.window, usingEscape: true)

        let third = try await open("reopenPage", title: sourceURL.lastPathComponent, page: 3, color: "green")
        try verifyTaskDefaults(third.controller, pages: 3)
        try choose("当前页 3", in: third.window)
        try await wait("selecting the third page after reopening") {
            let output: [PDFPrintFace] = value("faces", on: third.controller) ?? []
            return output.count == 1 && output.first?.items.first?.page == 2
        }
        try await closePrint(third.window)

        try await move(3, zoom: 3.6, x: 155, y: 230)
        let crop = try await open("reopenCrop", title: sourceURL.lastPathComponent, page: 3, color: "green")
        let prior = try unwrap(third.source.visibleRegion, "The first page-three snapshot has no visible crop")
        let region = try unwrap(crop.source.visibleRegion, "The second page-three snapshot has no visible crop")
        try require(region != prior && region.width <= prior.width && region.height < prior.height,
                    "Reopening did not capture the new visible area")
        let previous: PrintPreviewTestArtwork? = value("image", on: crop.surface)
        try choose("当前视图区域", in: crop.window)
        try await wait("rendering the new visible crop") {
            let faces: [PDFPrintFace] = value("faces", on: crop.controller) ?? []
            let image: PrintPreviewTestArtwork? = value("image", on: crop.surface)
            return faces.count == 1 && faces[0].items.first?.source == region && image != nil && image !== previous
        }
        let point = crop.surface.convert(CGPoint(x: crop.surface.bounds.midX, y: crop.surface.bounds.midY), to: nil)
        let doubleClick = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: crop.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 2, pressure: 1), "Missing detail click")
        crop.surface.mouseDown(with: doubleClick)
        let detailSheet = try unwrap(crop.window.attachedSheet, "The detail sheet did not attach to advanced print")
        try require(detailSheet.sheetParent === crop.window && (reader.attachedSheet === crop.window) == !before,
                    "Opening the large preview dismissed advanced print")
        if !before {
            let heading = try unwrap(views(in: detailSheet.contentView).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == detailSheet.title }, "The large preview must display the source filename")
            try requireVisibleChoice(heading)
        }
        crop.window.endSheet(detailSheet)
        try await wait("dismissing the detail sheet") { crop.window.attachedSheet == nil && !detailSheet.isVisible }
        let destination = sourceURL.deletingLastPathComponent().appendingPathComponent("reopened-crop.pdf")
        let export = try unwrap(views(in: crop.window.contentView).compactMap { $0 as? NSButton }.first { $0.title == "保存排版 PDF…" },
                                 "Missing PDF export action")
        PrintExportProbe.destination = destination
        defer { PrintExportProbe.destination = nil }
        export.performClick(nil)
        try require((value("busy", on: crop.controller) as Bool?) == true, "The export did not start")
        openPrint()
        try require((value("source", on: crop.controller) as PDFPrintSource?)?.visibleRegion == region,
                    "A print command interrupted the current export")
        try await wait("writing the cropped PDF") {
            (value("busy", on: crop.controller) as Bool?) == false && FileManager.default.fileExists(atPath: destination.path)
        }
        let output = try unwrap(CGDataProvider(url: destination as CFURL).flatMap { CGPDFDocument($0) }, "Could not open exported PDF")
        let page = try unwrap(output.page(at: 1), "Missing exported PDF page")
        let pixels = try colors(in: page)
        try require(output.numberOfPages == 1 && pixels["green", default: 0] > 100 && pixels["red", default: 0] == 0,
                    "The exported PDF does not contain the new green page-three crop")
        try await closePrint(crop.window)

        let other = sourceURL.deletingLastPathComponent().appendingPathComponent("another-document.pdf")
        let onePage = try unwrap(PDFDocument(url: sourceURL), "Could not copy the second page to a separate PDF")
        onePage.removePage(at: 2)
        onePage.removePage(at: 0)
        try require(onePage.write(to: other), "Could not create the separate PDF")
        preview.display(other)
        try await wait("reading the separate blue PDF") { preview.pageCount == 1 }
        try await move(1, zoom: 1.8, x: 396, y: 306)
        let separate = try await open("reopenDocument", title: other.lastPathComponent, page: 1, color: "blue")
        try verifyTaskDefaults(separate.controller, pages: 1)
        try await closePrint(separate.window)
        try require(front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    "The isolated test changed the foreground app")
        return ["reopenings": samples, "initialCrop": rectComponents(prior), "updatedCrop": rectComponents(region),
                "exportedFaces": output.numberOfPages, "exportedColorPixels": pixels, "ownerModal": !before, "physicalJobs": 0]
    }

    private static func rectComponents(_ rect: CGRect) -> [CGFloat] {
        [rect.minX, rect.minY, rect.width, rect.height]
    }

    private static func colors(in image: PrintPreviewTestArtwork) throws -> [String: Int] {
        try sampleColors { context, bounds in drawPrintPreviewForPixelTest(image, in: bounds, to: context) }
    }

    private static func colors(in page: CGPDFPage) throws -> [String: Int] {
        try sampleColors { context, bounds in
            context.concatenate(page.getDrawingTransform(.mediaBox, rect: bounds, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
        }
    }

    private static func sampleColors(_ draw: (CGContext, CGRect) -> Void) throws -> [String: Int] {
        let width = 128
        let height = 128
        let context = try unwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "Missing pixel buffer")
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(bounds)
        draw(context, bounds)
        let bytes = try unwrap(context.data, "Missing print pixels").assumingMemoryBound(to: UInt8.self)
        var result = ["red": 0, "green": 0, "blue": 0]
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            let red = bytes[offset], green = bytes[offset + 1], blue = bytes[offset + 2]
            if red > 170 && green < 80 && blue < 80 { result["red", default: 0] += 1 }
            if green > 120 && red < 80 && blue < 80 { result["green", default: 0] += 1 }
            if blue > 170 && red < 80 && green < 80 { result["blue", default: 0] += 1 }
        }
        return result
    }

    private static func verifyTaskDefaults(_ controller: AdvancedPrintWindow, pages: Int) throws {
        let settings: PDFPrintOptions = try unwrap(value("options", on: controller), "Missing initial print settings")
        try require(settings.mode == .single && settings.scaleMode == .fit && settings.scope == .all && settings.range == "1-\(pages)" &&
                    settings.paper == .a4 && settings.margins == nil && settings.orientation == .automatic &&
                    settings.dpi == 300 && settings.color == .color && settings.copies == 1 && settings.duplex == .single,
                    "Print task inherited paper, range, mode or advanced output from a prior task")
    }

    private static func choose(_ title: String, in window: NSWindow) throws {
        let controls = views(in: window.contentView)
        let radio = controls.compactMap { $0 as? NSButton }.first { !($0 is NSPopUpButton) && $0.title == title }
        if let radio {
            try requireVisibleChoice(radio)
            radio.performClick(nil)
        } else if let segments = controls.compactMap({ $0 as? NSSegmentedControl }).first,
                  let index = (0..<segments.segmentCount).first(where: { segments.label(forSegment: $0) == title }) {
            try requireVisibleChoice(segments)
            let children = segments.cell?.accessibilityChildren() ?? []
            try require(children.indices.contains(index), "Missing native accessibility segment for \(title)")
            let element = children[index] as AnyObject
            let press = try unwrap(element.accessibilityPerformPress, "Segment lacks a native press action: \(title)")
            _ = press()
            try require(segments.selectedSegment == index, "Could not activate layout \(title)")
        } else {
            let oldTitle = title == "海报" ? "海报拼接" : title
            let popup = try unwrap(controls.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains(oldTitle) },
                                   "Missing \(title) choice")
            popup.selectItem(withTitle: oldTitle)
            try require(popup.sendAction(popup.action, to: popup.target), "Could not select \(title)")
        }
    }

    private static func requireVisibleChoice(_ control: NSControl) throws {
        let window = try unwrap(control.window, "Choice not mounted in a native window")
        window.contentView?.layoutSubtreeIfNeeded()
        try require(!control.isHiddenOrHasHiddenAncestor && control.isEnabled &&
                    !control.visibleRect.isEmpty, "Choice is hidden, clipped or disabled")
    }

    private static func edit(_ field: NSTextField, to text: String, in window: NSWindow) throws {
        try require(window.makeFirstResponder(field), "Could not focus \(field.accessibilityLabel() ?? "")")
        let editor = try unwrap(field.currentEditor() as? NSTextView, "Missing native field editor")
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try require(window.makeFirstResponder(nil), "Could not leave field")
    }

    private static func auditScaleChoices(_ window: NSWindow) async throws -> [String: Any] {
        let controller = try unwrap(window.windowController as? AdvancedPrintWindow, "Missing print controller")
        let controls = views(in: window.contentView)
        let surface = try unwrap(controls.first { $0.accessibilityLabel() == "打印纸张预览" }, "Missing preview raster")
        let scale = try unwrap(controls.compactMap { $0 as? NSTextField }.first {
            $0.accessibilityLabel() == "自定义打印倍率"
        }, "Missing scale field")
        let choices: [(String, PDFPrintScale)] = [
            ("适合可打印区域", .fit), ("实际大小", .actual), ("仅缩小大页", .shrink), ("自定义倍率", .custom)
        ]
        let radio = choices.compactMap { title, _ in
            controls.compactMap { $0 as? NSButton }.first { !($0 is NSPopUpButton) && $0.title == title }
        }
        let baseline = CommandLine.arguments.contains("--before-scale-choices")
        let measuring = CommandLine.arguments.contains("--measure-scale-choices")
        try require(radio.count == (baseline ? 0 : choices.count), "Incorrect number of direct scale choices")
        for button in radio { try requireVisibleChoice(button) }
        if !baseline {
            let frames = radio.map { $0.convert($0.bounds, to: nil) }
            try require(abs(frames[0].minX - frames[2].minX) < 0.5 && abs(frames[1].minX - frames[3].minX) < 0.5 &&
                        frames[0].maxX <= frames[1].minX && frames[2].maxX <= frames[3].minX &&
                        frames[0].minY > frames[2].maxY, "The two rows of scale choices do not align")
        }
        try await wait("initial fit raster") { (value("image", on: surface) as PrintPreviewTestArtwork?) != nil }
        func validate(_ mode: PDFPrintScale) throws -> [CGFloat] {
            let plan: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing print scale plan")
            try require(plan.count == 3, "A scale choice changed the number of output faces")
            let ratios = try plan.map { face in
                let item = try unwrap(face.items.first, "Missing single-page placement")
                let fit = min(item.clip.width / item.source.width, item.clip.height / item.source.height)
                let expected: CGFloat
                switch mode {
                case .fit: expected = fit
                case .actual: expected = 1
                case .shrink: expected = min(fit, 1)
                case .custom: expected = 1.5
                }
                let actual = item.target.width / item.source.width
                try require(abs(expected - actual) < 0.0001, "Scale choice produced incorrect paper geometry")
                return actual
            }
            return ratios
        }
        try edit(scale, to: "150.00", in: window)
        try await wait("editing selects custom scale") {
            let options: PDFPrintOptions? = value("options", on: controller)
            return options?.scaleMode == .custom && options?.scale == 150 && (value("image", on: surface) as PrintPreviewTestArtwork?) != nil
        }
        _ = try validate(.custom)
        var samples: [String: Any] = [:]
        for (title, mode) in choices {
            var before: PrintPreviewTestArtwork? = value("image", on: surface)
            let heap = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            if measuring, let button = radio.first(where: { $0.title == title }) {
                try require(button.sendAction(button.action, to: button.target), "Could not dispatch \(title)")
            } else {
                try choose(title, in: window)
            }
            let dispatched = DispatchTime.now().uptimeNanoseconds
            try await wait("rendering \(title)") {
                let options: PDFPrintOptions? = value("options", on: controller)
                let image: PrintPreviewTestArtwork? = value("image", on: surface)
                return options?.scaleMode == mode && image != nil && image !== before
            }
            let ready = DispatchTime.now().uptimeNanoseconds
            before = nil
            try await Task.sleep(for: .milliseconds(70))
            window.contentView?.layoutSubtreeIfNeeded()
            let nativeControls = controls.filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            try require(scale.stringValue == "150.00" && (baseline || radio.filter({ $0.state == .on }).map(\.title) == [title]),
                        "Switching scale lost the custom input or selected multiple choices")
            samples[title] = ["actionMilliseconds": Double(dispatched - start) / 1e6,
                              "rasterMilliseconds": Double(ready - start) / 1e6,
                              "netLiveMallocBytes": liveMallocBytes() - heap, "visibleNativeControls": nativeControls.count,
                              "placementRatios": try validate(mode)]
        }
        try choose("每张多页", in: window)
        try await wait("switching away from single-page layout") {
            let options: PDFPrintOptions? = value("options", on: controller)
            return options?.mode == .multiple && scale.isHiddenOrHasHiddenAncestor
        }
        try choose("单页", in: window)
        try await wait("restoring the custom single-page choice") {
            let options: PDFPrintOptions? = value("options", on: controller)
            return options?.mode == .single && options?.scaleMode == .custom && options?.scale == 150 &&
                (value("image", on: surface) as PrintPreviewTestArtwork?) != nil
        }
        _ = try validate(.custom)
        return ["directChoices": radio.map(\.title), "actions": samples, "physicalJobs": 0]
    }

    private static func auditDirectChoices(_ window: NSWindow, controller: AdvancedPrintWindow,
                                           source: PDFPrintSource, surface: NSView) async throws -> [String: Any] {
        let scope = ["全部", "当前页 2", "指定页", "当前视图区域"]
        let parity = ["不分奇偶", "奇数页", "偶数页"]
        let layouts = ["单页", "每张多页", "小册子", "海报"]
        let beforeChange = CommandLine.arguments.contains("--before-direct")
        let controls = views(in: window.contentView)
        let choices = controls.compactMap { $0 as? NSButton }.filter {
            !($0 is NSPopUpButton) && (scope.contains($0.title) || parity.contains($0.title))
        }
        let modes = controls.compactMap { $0 as? NSSegmentedControl }.first
        let range = try unwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "指定页码范围" },
                               "Missing range field")
        try require((scope + parity) == choices.map(\.title) || (beforeChange && choices.isEmpty),
                    "The scope and parity choices are not directly ordered and named")
        try require(beforeChange ? modes == nil : modes.map { control in
            (0..<control.segmentCount).compactMap { control.label(forSegment: $0) }
        } == layouts, "Unexpected choices in the layout selector")

        let frame = window.frame
        var directVisibility: [String: Int] = [:]
        for size in ["default", "minimum"] {
            if size == "minimum" {
                let minimum = window.minSize
                window.setContentSize(window.contentRect(forFrameRect: CGRect(origin: .zero, size: minimum)).size)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            let direct: [NSControl] = choices + (modes.map { [$0 as NSControl] } ?? [])
            let visible = direct.filter { !$0.isHiddenOrHasHiddenAncestor &&
                $0.visibleRect.width >= $0.bounds.width - 1 && $0.visibleRect.height >= $0.bounds.height - 1 }
            try require(visible.count == direct.count && range.visibleRect.width >= range.bounds.width - 1 &&
                        range.visibleRect.height >= range.bounds.height - 1,
                        "An immediate print choice was clipped at the \(size) window size")
            directVisibility[size] = choices.count + (modes?.segmentCount ?? 0)
        }
        window.setFrame(frame, display: false)
        window.contentView?.layoutSubtreeIfNeeded()

        let mixed = "3, 1-3，2"
        try edit(range, to: mixed, in: window)
        func options() -> PDFPrintOptions? { value("options", on: controller) }
        func faces() -> [PDFPrintFace] { value("faces", on: controller) ?? [] }
        func pages() -> [[Int]] { faces().map { $0.items.map { $0.page + 1 } } }
        try await wait("activating custom range by typing") { options()?.scope == .range && pages() == [[3], [1], [2]] }
        if !beforeChange {
            try require(choices.first(where: { $0.title == "指定页" })?.state == .on, "Typing did not directly select custom range")
        }

        var samples: [String: Any] = [:]
        func select(_ title: String, until planned: () -> Bool) async throws {
            let before: PrintPreviewTestArtwork? = value("image", on: surface)
            let bytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            try choose(title, in: window)
            let actionMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await wait("planning and rasterizing \(title)") {
                guard planned(), let raster: PrintPreviewTestArtwork = value("image", on: surface) else { return false }
                return raster !== before
            }
            let rasterMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(70))
            window.contentView?.layoutSubtreeIfNeeded()
            let settled = liveMallocBytes() - bytes
            let visible = views(in: window.contentView).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            samples[title] = ["actionMilliseconds": actionMilliseconds, "rasterMilliseconds": rasterMilliseconds,
                              "netLiveMallocBytes": settled, "visibleNativeControls": visible, "faces": pages()]
        }
        try await select("奇数页") { options()?.parity == .odd && pages() == [[3], [1]] }
        try await select("偶数页") { options()?.parity == .even && pages() == [[2]] }
        try await select("不分奇偶") { options()?.parity == .all && pages() == [[3], [1], [2]] }
        let expectations: [(String, PDFPrintMode, Int)] = [("每张多页", .multiple, 1), ("小册子", .booklet, 2),
            ("海报", .poster, 9), ("单页", .single, 3)]
        for (title, layout, count) in expectations {
            try await select(title) {
                guard let selected = options() else { return false }
                return selected.mode == layout && selected.scope == .range && selected.range == mixed &&
                    selected.parity == .all && faces().count == count
            }
            if layout == .booklet { try require(pages() == [[3], [1, 2]], "The booklet lost page order or blank padding") }
        }
        try await select("当前页 2") {
            options()?.scope == .currentPage && pages() == [[2]] &&
                faces().first?.items.first?.source.size == source.sizes[1]
        }
        try choose("奇数页", in: window)
        let status: NSTextField = try unwrap(value("status", on: controller), "Missing print status")
        try await wait("filtering out the current even-numbered page") {
            faces().isEmpty && status.stringValue == "当前筛选没有可打印页面。"
        }
        try choose("不分奇偶", in: window)
        try await wait("restoring the current page") { options()?.parity == .all && pages() == [[2]] }
        try await select("当前视图区域") {
            options()?.scope == .visibleRegion && pages() == [[2]] && faces().first?.items.first?.source == source.visibleRegion
        }
        let exportOptions = try unwrap(options(), "Missing preview options for the PDF export")
        let export = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent("native-print-crop.pdf")
        let expectedPaper = faces()[0].layout.paper
        try PDFPrintDocument.write(source: source, faces: faces(), options: exportOptions, to: export)
        let output = try unwrap(PDFDocument(url: export), "Could not open the isolated printable crop")
        let exportedPaper = try unwrap(output.page(at: 0), "The printable crop has no output page").bounds(for: .mediaBox).size
        try require(output.pageCount == 1 && abs(exportedPaper.width - expectedPaper.width) < 0.01 &&
                    abs(exportedPaper.height - expectedPaper.height) < 0.01, "The exported PDF did not match the visible crop plan")
        try await select("指定页") { options()?.scope == .range && options()?.range == mixed && pages() == [[3], [1], [2]] }
        try await select("全部") { options()?.scope == .all && pages() == [[1], [2], [3]] }
        try require(range.stringValue == mixed, "Switching scope lost the typed range")
        return ["exposedChoices": directVisibility, "actions": samples, "exportedFaces": output.pageCount, "physicalJobs": 0]
    }

    private static func auditSourcePaper(_ window: NSWindow, controller: AdvancedPrintWindow,
                                         source: PDFPrintSource, surface: NSView) async throws -> [String: Any] {
        let checkbox = try unwrap(views(in: window.contentView).compactMap { $0 as? NSButton }
            .first(where: { $0.title == "按 PDF 页面尺寸选择纸张" }), "Missing the PDF paper-size checkbox")
        let beforeChange = CommandLine.arguments.contains("--before-source-paper")
        let a4 = PDFPrintPaper.a4Dimensions
        let standard = CGSize(width: a4.width * 72 / 25.4, height: a4.height * 72 / 25.4)
        func near(_ first: CGSize, _ second: CGSize) -> Bool {
            abs(first.width - second.width) < 0.05 && abs(first.height - second.height) < 0.05
        }
        var observations: [String: Any] = [:]
        func measure(_ phase: String, mode: PDFPrintMode, usingSourcePaper: Bool,
                     action: () throws -> Void) async throws {
            let beforeImage: PrintPreviewTestArtwork? = value("image", on: surface)
            let beforeBytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            let actionEnd = DispatchTime.now().uptimeNanoseconds
            try await wait("rendering \(phase)") {
                guard let options: PDFPrintOptions = value("options", on: controller),
                      let image: PrintPreviewTestArtwork = value("image", on: surface) else { return false }
                return image !== beforeImage && options.mode == mode
            }
            window.contentView?.layoutSubtreeIfNeeded()
            let settled = DispatchTime.now().uptimeNanoseconds
            let bytes = liveMallocBytes() - beforeBytes
            let visible = views(in: window.contentView).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            let faces: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing paper layout for \(phase)")
            let options: PDFPrintOptions = try unwrap(value("options", on: controller), "Missing paper option for \(phase)")
            let paperSizes = faces.map(\.layout.paper)
            if usingSourcePaper {
                try require(paperSizes.count == source.sizes.count && zip(paperSizes, source.sizes).allSatisfy { near($0.0, $0.1) },
                            "Source PDF paper sizes changed in \(phase): \(paperSizes)")
            } else {
                try require(!paperSizes.isEmpty && paperSizes.allSatisfy {
                    near($0, standard) || near($0, CGSize(width: standard.height, height: standard.width))
                }, "A different layout unexpectedly used the source PDF paper: \(paperSizes)")
            }
            let single = mode == .single
            try require(checkbox.state == .on && checkbox.isHiddenOrHasHiddenAncestor == (!single && beforeChange) &&
                        checkbox.isEnabled == (single || beforeChange),
                        "Paper-size control did not preserve the checked state and availability for \(phase)")
            if !beforeChange { try require(options.sourcePaper == usingSourcePaper, "Effective source-paper option differs for \(phase)") }
            observations[phase] = ["actionMilliseconds": Double(actionEnd - start) / 1e6,
                                   "rasterMilliseconds": Double(settled - actionEnd) / 1e6,
                                   "netLiveMallocBytes": bytes, "visibleNativeControls": visible,
                                   "checkboxVisible": !checkbox.isHiddenOrHasHiddenAncestor, "checkboxEnabled": checkbox.isEnabled,
                                   "checked": checkbox.state == .on, "usesSourcePaper": options.sourcePaper,
                                   "paperSizes": paperSizes.map { [Double($0.width), Double($0.height)] }]
        }
        try require(checkbox.state == .off && checkbox.isEnabled, "New print task should start with PDF paper sizing available but off")
        try await measure("sourcePaper", mode: .single, usingSourcePaper: true) { checkbox.performClick(nil) }
        try await measure("fourUp", mode: .multiple, usingSourcePaper: false) { try choose("每张多页", in: window) }
        if !beforeChange {
            try require(!checkbox.visibleRect.isEmpty && !checkbox.isAccessibilityEnabled(),
                        "Disabled paper option was clipped or reported enabled to AppKit")
            checkbox.performClick(nil)
            try require(checkbox.state == .on, "Native activation of a disabled checkbox changed its value")
        }
        try await measure("booklet", mode: .booklet, usingSourcePaper: false) { try choose("小册子", in: window) }
        try await measure("poster", mode: .poster, usingSourcePaper: false) { try choose("海报", in: window) }
        try await measure("backToSingle", mode: .single, usingSourcePaper: true) { try choose("单页", in: window) }
        return observations
    }

    private static func auditControls(parent: NSWindow, detail: NSWindow, controller: AdvancedPrintWindow,
                                      face: NSTextField) async throws -> [String: Any] {
        func button(_ label: String, in window: NSWindow) throws -> NSButton {
            try unwrap(views(in: window.contentView).compactMap { $0 as? NSButton }.first { $0.title == label }, "Missing \(label)")
        }
        func field(_ label: String, in window: NSWindow) throws -> NSTextField {
            try unwrap(views(in: window.contentView).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == label }, "Missing \(label)")
        }
        func popup(_ label: String, in window: NSWindow) throws -> NSPopUpButton {
            try unwrap(views(in: window.contentView).compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains(label) }, "Missing \(label) option")
        }
        func select(_ label: String, in popup: NSPopUpButton) throws {
            popup.selectItem(withTitle: label)
            try require(popup.titleOfSelectedItem == label, "Could not select \(label)")
            if let action = popup.action { try require(popup.sendAction(action, to: popup.target), "Could not activate \(label)") }
        }
        func settings() throws -> PDFPrintOptions {
            try unwrap(value("options", on: controller), "Missing validated print settings")
        }

        let sheetInfo: NSTextField = try unwrap(value("sheetInfo", on: controller), "Missing print scale summary")
        try require(sheetInfo.stringValue.contains("91.38%"), "Automatic fit of the landscape fixture changed physical scale")
        let detailFace = try field("指定输出面", in: detail)
        try button("下一面", in: detail).performClick(nil)
        try require(detailFace.integerValue == 3 && face.integerValue == 2, "The modal child changed its parent before dismissal")
        let scroll = try unwrap(views(in: detail.contentView).compactMap { $0 as? NSScrollView }.first, "Missing independent preview viewport")
        let sheetSurface = try unwrap(scroll.documentView, "Missing independent preview sheet")
        let zoomIn = try button("放大", in: detail)
        for _ in 0..<6 { zoomIn.performClick(nil) }
        let clip = scroll.contentView
        var top = clip.bounds
        top.origin.y = clip.isFlipped ? clip.documentRect.minY : clip.documentRect.maxY - top.height
        top = clip.constrainBoundsRect(top)
        clip.scroll(to: top.origin)
        scroll.reflectScrolledClipView(clip)
        let startingPoint = clip.bounds.origin
        func sendPageKey(_ key: UInt16) throws {
            let event = try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: detail.windowNumber, context: nil, characters: "",
                                                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: key),
                                   "Missing page-scroll key")
            sheetSurface.keyDown(with: event)
        }
        try sendPageKey(121)
        let pageDown = clip.bounds.origin
        try require(pageDown.y != startingPoint.y && pageDown.x == startingPoint.x && detailFace.integerValue == 3,
                    "Page Down changed the wrong axis or output face")
        try sendPageKey(116)
        try require(abs(clip.bounds.minY - startingPoint.y) < 0.5, "Page Up did not restore the scroll position")
        let wheel = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0),
                               "Missing detail wheel event")
        var wheelPoints: [Double] = []
        for flags in [CGEventFlags(), .maskShift] {
            clip.scroll(to: startingPoint)
            scroll.reflectScrolledClipView(clip)
            wheel.flags = flags
            scroll.scrollWheel(with: try unwrap(NSEvent(cgEvent: wheel), "Missing detail wheel event"))
            let point = clip.bounds.origin
            try require(abs(abs(point.y - startingPoint.y) - 36) < 0.5 && point.x == startingPoint.x && detailFace.integerValue == 3,
                        "Wheel did not scroll the current paper by the Windows-equivalent distance")
            wheelPoints.append(abs(point.y - startingPoint.y))
        }
        let right = try unwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: detail.windowNumber, context: nil, eventNumber: 0,
                                                clickCount: 1, pressure: 1), "Missing preview secondary click")
        try require(sheetSurface.menu(for: right) == nil, "The printed paper exposes an unexpected context menu")
        let escape = try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: detail.windowNumber, context: nil, characters: "\u{1b}",
                                                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "Missing Escape event")
        try require(detail.performKeyEquivalent(with: escape), "Large print preview did not handle Escape")
        try await wait("child face committed on dismissal") { parent.attachedSheet == nil && face.integerValue == 3 }
        try edit(face, to: "abc", in: parent)
        try await wait("invalid face restored on blur") { face.stringValue == "3" }
        try edit(face, to: "1", in: parent)
        try await wait("valid face applied on blur") { face.integerValue == 1 }

        let fieldScale = try field("自定义打印倍率", in: parent)
        try edit(fieldScale, to: "150.00", in: parent)
        try await wait("stored custom scale") { (try? settings().scale) == 150 }
        try choose("适合可打印区域", in: parent)
        try await wait("fit mode") { (try? settings().scaleMode) == .fit }
        try require(parent.makeFirstResponder(fieldScale), "Could not focus the scale field")
        try await wait("custom scale activated by focus") { (try? settings().scaleMode) == .custom && (try? settings().scale) == 150 }
        for (flags, expected) in [(CGEventFlags(), "151.00"), (.maskShift, "151.10")] {
            let hardware = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                              wheel1: 1, wheel2: 0, wheel3: 0), "Missing scale wheel event")
            hardware.flags = flags
            let wheel = try unwrap(NSEvent(cgEvent: hardware), "Missing native scale wheel event")
            fieldScale.scrollWheel(with: wheel)
            let actual = (fieldScale.currentEditor() as? NSTextView)?.string ?? fieldScale.stringValue
            try require(actual == expected, "Unexpected scale wheel step: \(actual), expected \(expected)")
        }
        _ = parent.makeFirstResponder(nil)

        try button("页面设置…", in: parent).performClick(nil)
        let setup = try unwrap(parent.attachedSheet, "Page setup did not open as a modal sheet")
        let preset = try popup("自定义", in: setup)
        let width = try field("纸张宽度 mm", in: setup)
        let height = try field("纸张高度 mm", in: setup)
        let left = try field("左边距", in: setup)
        let hardware = try button("使用打印机最小页边距", in: setup)
        try require(hardware.state == .on && !left.isEnabled && !width.isEnabled, "Default Page Setup controls do not match Windows")
        try select("自定义", in: preset)
        try edit(width, to: "20", in: setup)
        try button("确定", in: setup).performClick(nil)
        let error = try field("打印设置错误", in: setup)
        try require(parent.attachedSheet === setup && error.stringValue == "纸张宽度应为 25–2000 mm。", "Invalid paper width did not stay in Page Setup")
        try edit(width, to: "1200", in: setup)
        try edit(height, to: "900", in: setup)
        hardware.performClick(nil)
        try require(left.isEnabled, "Turning off hardware minima did not enable margins")
        let topMargin = try field("上边距", in: setup)
        try edit(topMargin, to: "501", in: setup)
        try button("确定", in: setup).performClick(nil)
        try require(parent.attachedSheet === setup && error.stringValue == "上边距应为 0–500 mm。", "Invalid margin did not stay in Page Setup")
        try button("取消", in: setup).performClick(nil)
        try await wait("cancelling Page Setup") { parent.attachedSheet == nil }
        let unchanged = try settings()
        try require(unchanged.paper == .a4 && unchanged.margins == nil, "Cancelling Page Setup changed the print plan")

        try button("页面设置…", in: parent).performClick(nil)
        let acceptedSetup = try unwrap(parent.attachedSheet, "Could not reopen Page Setup")
        try select("自定义", in: popup("自定义", in: acceptedSetup))
        try select("纵向", in: popup("纵向", in: acceptedSetup))
        try edit(field("纸张宽度 mm", in: acceptedSetup), to: "25", in: acceptedSetup)
        try edit(field("纸张高度 mm", in: acceptedSetup), to: "540", in: acceptedSetup)
        try button("使用打印机最小页边距", in: acceptedSetup).performClick(nil)
        try edit(field("上边距", in: acceptedSetup), to: "500", in: acceptedSetup)
        try button("确定", in: acceptedSetup).performClick(nil)
        try await wait("custom paper and margins applied") { parent.attachedSheet == nil }
        let acceptedOptions = try settings()
        try require(acceptedOptions.customPaper == CGSize(width: 25, height: 540) && acceptedOptions.orientation == .portrait &&
                    acceptedOptions.margins?.top == PDFPrintPlan.points(500), "Page Setup did not retain the accepted values")
        let faces: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing custom paper plan")
        let rectangle = try unwrap(faces.first?.layout, "Missing custom printable rectangle")
        try require(abs(rectangle.paper.width - 70.86614) < 0.01 && abs(rectangle.paper.height - 1530.70866) < 0.01 &&
                    abs(rectangle.printable.minX - 18) < 0.01 && abs(rectangle.printable.minY - 1417.32283) < 0.01 &&
                    abs(rectangle.printable.width - 34.86614) < 0.01 && abs(rectangle.printable.height - 95.38583) < 0.01,
                    "Custom printable geometry differs from the Windows physical units")

        try button("高级打印设置…", in: parent).performClick(nil)
        let advanced = try unwrap(parent.attachedSheet, "Advanced options did not open as a modal sheet")
        try select("600 dpi", in: popup("600 dpi", in: advanced))
        try select("黑白", in: popup("黑白", in: advanced))
        try button("确定", in: advanced).performClick(nil)
        try await wait("applying advanced output settings") { parent.attachedSheet == nil }
        let applied = try settings()
        try require(applied.dpi == 600 && applied.color == .monochrome, "Advanced settings did not reach print")
        let range = try field("指定页码范围", in: parent)
        func selectedPages() -> [Int] {
            let faces: [PDFPrintFace] = value("faces", on: controller) ?? []
            return faces.compactMap { $0.items.first.map { $0.page + 1 } }
        }
        func setupPaper() throws -> (NSWindow, NSPopUpButton, NSTextField, NSTextField) {
            try button("页面设置…", in: parent).performClick(nil)
            let sheet = try unwrap(parent.attachedSheet, "Could not reopen Page Setup")
            return (sheet, try popup("自定义", in: sheet), try field("纸张宽度 mm", in: sheet), try field("纸张高度 mm", in: sheet))
        }
        try edit(face, to: "2", in: parent)
        try await wait("viewing face two for the landscape paper check") { face.integerValue == 2 }
        let (paperDraft, _, firstWidth, firstHeight) = try setupPaper()
        try button("使用打印机最小页边距", in: paperDraft).performClick(nil)
        try select("自动", in: popup("自动", in: paperDraft))
        try edit(firstWidth, to: "420", in: paperDraft)
        try edit(firstHeight, to: "297", in: paperDraft)
        try button("确定", in: paperDraft).performClick(nil)
        try await wait("transposed A3 I/O dimensions applied") { parent.attachedSheet == nil }
        let (standard, standardPreset, standardWidth, standardHeight) = try setupPaper()
        try require(standardPreset.titleOfSelectedItem?.hasPrefix("A3") == true && standardWidth.doubleValue == 297 &&
                    standardHeight.doubleValue == 420 && !standardWidth.isEnabled && !standardHeight.isEnabled,
                    "Reopening transposed A3 should infer A3 and restore physical portrait dimensions")
        let a3Plan: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing A3 print faces")
        try require(a3Plan.indices.contains(1) && a3Plan[1].layout.paper == CGSize(width: PDFPrintPlan.points(420), height: PDFPrintPlan.points(297)),
                    "Automatic A3 orientation did not keep the landscape second face")
        try select("自定义", in: standardPreset)
        try edit(standardWidth, to: "210.50", in: standard)
        try edit(standardHeight, to: "297.40", in: standard)
        try button("确定", in: standard).performClick(nil)
        try await wait("near-standard size applied") { parent.attachedSheet == nil }
        try edit(range, to: "3, 1-2", in: parent)
        try await wait("selecting the same ordered source pages") { selectedPages() == [3, 1, 2] }
        let (near, nearPreset, nearWidth, nearHeight) = try setupPaper()
        try require(nearPreset.titleOfSelectedItem?.hasPrefix("A4") == true && nearWidth.doubleValue == 210.5 &&
                    nearHeight.doubleValue == 297.4 && !nearWidth.isEnabled && !nearHeight.isEnabled,
                    "Reopening near-A4 should select its name while retaining the accepted physical dimensions")
        try button("确定", in: near).performClick(nil)
        try await wait("near-standard size confirmed without editing") { parent.attachedSheet == nil }
        let nearPlan: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing near-A4 print plan")
        let nearPaper = try unwrap(nearPlan.dropFirst().first?.layout.paper, "Missing second near-A4 output face")
        try require(abs(nearPaper.width - PDFPrintPlan.points(210.5)) < 0.01 && abs(nearPaper.height - PDFPrintPlan.points(297.4)) < 0.01,
                    "The output plan replaced the actual dimensions with standard A4")

        let (custom, customPreset, customWidth, customHeight) = try setupPaper()
        try select("自定义", in: customPreset)
        try edit(customWidth, to: "300", in: custom)
        try edit(customHeight, to: "420", in: custom)
        try button("确定", in: custom).performClick(nil)
        try await wait("nonstandard size applied") { parent.attachedSheet == nil }

        let pagesPerSheet = try popup("2 页", in: parent)
        let scenarios: [(String, PDFPrintMode, Int?, Int, Int)] = [
            ("单页", .single, nil, 3, 1), ("每张多页", .multiple, 4, 1, 0), ("每张多页", .multiple, 2, 2, 2),
            ("海报", .poster, nil, 9, 4), ("单页", .single, nil, 3, 1)
        ]
        var modeFaces: [[Int]] = []
        for (title, style, nUp, count, landscapes) in scenarios {
            try choose(title, in: parent)
            if let nUp { try select("\(nUp) 页", in: pagesPerSheet) }
            try await wait("restoring all settings in \(title)") {
                guard let restored = try? settings() else { return false }
                return restored.mode == style && (nUp == nil || restored.nUp == nUp) && restored.paper == .custom &&
                    restored.customPaper == CGSize(width: 300, height: 420) && restored.range == "3, 1-2" &&
                    restored.dpi == 600 && restored.color == .monochrome && restored.orientation == .automatic
            }
            let current: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing \(title) output faces")
            let actualLandscapes = current.filter { $0.layout.paper.width > $0.layout.paper.height }.count
            try require(current.count == count && actualLandscapes == landscapes, "Unexpected \(title) number or orientation of output faces")
            modeFaces.append([current.count, actualLandscapes])
        }
        try button("高级打印设置…", in: parent).performClick(nil)
        let reopened = try unwrap(parent.attachedSheet, "Missing reopened Advanced Print Settings")
        let reopenedDPI = try popup("600 dpi", in: reopened)
        let reopenedColor = try popup("黑白", in: reopened)
        try require(reopenedDPI.titleOfSelectedItem == "600 dpi" && reopenedColor.titleOfSelectedItem == "黑白",
                    "Changing layout modes lost the accepted output settings")
        try button("取消", in: reopened).performClick(nil)
        try await wait("closing reused advanced settings") { parent.attachedSheet == nil }
        try edit(range, to: "3, 1-3，2", in: parent)
        try await wait("ordered mixed range") { selectedPages() == [3, 1, 2] }
        try edit(range, to: "3-1", in: parent)
        try await wait("descending range") { selectedPages() == [3, 2, 1] }
        let selected: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing descending print plan")
        let collated = try PDFPrintPlan.copies(of: selected, count: 2, collate: true, duplex: false)
        let uncollated = try PDFPrintPlan.copies(of: selected, count: 2, collate: false, duplex: false)
        func pages(_ faces: [PDFPrintFace]) -> [Int] { faces.compactMap { $0.items.first.map { $0.page + 1 } } }
        try require(pages(collated) == [3, 2, 1, 3, 2, 1] && pages(uncollated) == [3, 3, 2, 2, 1, 1],
                    "Print copies did not preserve the selected face order")
        var driverPaper = PDFPrintPageSettings()
        driverPaper.useDriverPaper(CGSize(width: 792, height: 612))
        try require(driverPaper.paper == .letter, "Accepted driver paper dimensions did not update the app")
        return ["childFace": 3, "invalidPageReset": 3, "validBlurFace": 1, "customScale": 150,
                "wheel": [151, 151.1], "paperMinimum": 25, "marginMaximum": 500,
                "advancedDPI": 600, "advancedColor": "monochrome", "physicalJobs": 0,
                "paperPresetA3": [297, 420], "nearA4": [210.5, 297.4], "nearA4PaperPoints": [nearPaper.width, nearPaper.height],
                "retainedModeCounts": modeFaces,
                "mixedRange": [3, 1, 2], "descendingRange": selectedPages(), "collated": pages(collated), "uncollated": pages(uncollated),
                "pageDownPoints": abs(pageDown.y - startingPoint.y), "wheelPoints": wheelPoints]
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
