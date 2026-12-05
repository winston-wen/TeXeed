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
        let project = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let tex = project.appendingPathComponent("main.tex")
        let pdf = project.appendingPathComponent("main.pdf")
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let reader = try unwrap(app.windows.first { $0.title == "TeXeed" }, "Missing application window")
        delegate.application(app, open: [tex])
        try await wait("opening the isolated TeX project") { reader.representedURL?.standardizedFileURL.path == tex.path }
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
        var controlsAudit: [String: Any] = [:]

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
            samples[route] = ["rasterMilliseconds": elapsed, "netLiveMallocBytes": bytes, "visibleNativeControls": visible,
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
                let before: CGImage? = value("image", on: surface)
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
                let beforeCrop: CGImage? = value("image", on: surface) ?? before
                try choose("当前视图区域", in: window)
                try await wait("selected crop output") { (value("image", on: surface) as CGImage?) !== beforeCrop && (value("image", on: surface) as CGImage?) != nil }
                let cropped: [PDFPrintFace] = try unwrap(value("faces", on: controller), "Missing crop plan")
                try require(cropped.count == 1 && cropped[0].items.first?.page == 1 && cropped[0].items.first?.source == viewRegion,
                            "Current viewport output is not the captured page-two rectangle")
            }
            window.close()
            try require(viewer.currentPage === viewer.document?.page(at: 1), "Closing print changed the PDF reading page")
        }
        if CommandLine.arguments.contains("--controls") {
            fileMenu.performActionForItem(at: fileMenu.index(of: preferred))
            let reopened = try unwrap(app.windows.first { $0.title == expectedMainTitle && $0.isVisible }, "Missing reopened print task")
            try verifyTaskDefaults(try unwrap(reopened.windowController as? AdvancedPrintWindow, "Missing reopened print controller"), pages: 3)
            reopened.close()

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
            workspace.preview.display(other)
            try await wait("displaying the second print fixture") { workspace.preview.pageCount == 2 }
            workspace.preview.restoreReadingState(PDFReadingState(page: 1, zoom: 1.8, fitWidth: false, x: 250, y: 350))
            try await wait("choosing page one of the second fixture") { workspace.preview.readingState()?.page == 1 }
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
            changed.close()
            controlsAudit["newTaskRanges"] = ["1-3", "1-2"]
        }
        return ["routes": samples, "viewCrop": [viewRegion.minX, viewRegion.minY, viewRegion.width, viewRegion.height],
                "zoom": reference.zoom, "detailTitle": expectedDetailTitle, "advancedControls": controlsAudit]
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
            let before: CGImage? = value("image", on: surface)
            let bytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            try choose(title, in: window)
            let actionMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await wait("planning and rasterizing \(title)") {
                guard planned(), let raster: CGImage = value("image", on: surface) else { return false }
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
            let beforeImage: CGImage? = value("image", on: surface)
            let beforeBytes = liveMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            let actionEnd = DispatchTime.now().uptimeNanoseconds
            try await wait("rendering \(phase)") {
                guard let options: PDFPrintOptions = value("options", on: controller),
                      let image: CGImage = value("image", on: surface) else { return false }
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
        let scale = try popup("自定义倍率", in: parent)
        try edit(fieldScale, to: "150.00", in: parent)
        try await wait("stored custom scale") { (try? settings().scale) == 150 }
        try select("适合可打印区域", in: scale)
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
