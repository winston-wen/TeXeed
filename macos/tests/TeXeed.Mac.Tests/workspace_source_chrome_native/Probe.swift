import AppKit
import PDFKit

@MainActor final class GeometryWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func makeKeyAndOrderFront(_ sender: Any?) {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum Probe {
    static func main() {
        let app = NSApplication.shared
        precondition(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do { try await run(front); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ front: pid_t?) async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL.resolvingSymlinksInPath()
        if CommandLine.arguments.contains("--compile-errors") {
            let result = try await compileErrorOutput(project: directory, front: front)
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
            return
        }
        if CommandLine.arguments.contains("--cold-ai") {
            let routes = try await coldConversationFocus(project: directory)
            let frontUnchanged = !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front
            let result: [String: Any] = ["frontUnchanged": frontUnchanged, "coldConversationFocus": routes]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
            return
        }
        let main = directory.appendingPathComponent("main.tex")
        let method = directory.appendingPathComponent("sections/method.tex")
        let mainText = try String(contentsOf: main, encoding: .utf8)
        let methodText = try String(contentsOf: method, encoding: .utf8)
        let pdfURL = directory.appendingPathComponent("fixture.pdf")
        let baseline = CommandLine.arguments.contains("--baseline")
        var results: [[String: Any]] = []
        for size in [NSSize(width: 1280, height: 720), NSSize(width: 980, height: 410)] {
            let frame = NSRect(origin: NSPoint(x: -4200, y: 50), size: size)
            let window = GeometryWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.alphaValue = 0
            window.appearance = NSAppearance(named: .aqua)
            let workspace = WorkspaceView(frame: NSRect(origin: .zero, size: size))
            workspace.applyTheme(dark: false)
            window.contentView = workspace
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
            func layout() { workspace.layoutSubtreeIfNeeded() }
            workspace.setTabs([.init(path: main.path, title: "main.tex", selected: true),
                               .init(path: method.path, title: "method.tex")], selection: { _ in }, close: { _ in }, show: { _ in })
            workspace.setPreviewTabs([.init(path: main.path, title: "预览 · main.tex", selected: true)],
                                     selection: { _ in }, close: { _ in })
            workspace.updateBaseVisibility()
            workspace.showSourceTab(in: .left, path: main.path, text: mainText, wrap: true, editable: true)
            let pdf = workspace.pdfPreview(in: .right)
            workspace.showBaseTab(in: .right, view: pdf)
            pdf.display(pdfURL)
            workspace.restoreSidebar(visible: true, width: 294)
            let initialStatus = "编译成功 · main.tex · xelatex · 4.2s"
            workspace.setStatus(initialStatus, building: false, available: true)
            workspace.setLogs(Compilation(success: true, pdfPath: pdfURL.path, log: "ResearchNote fixture log – retained between panes\n",
                                          diagnostics: [.init(message: "ResearchNote diagnostic seed", path: main.path, line: 3, isWarning: true)],
                                          durationMilliseconds: 100, engine: "latexmk", synctexAvailable: true, inputsCurrent: true))
            layout()
            try await Task.sleep(for: .milliseconds(55))
            layout()

            let left = workspace.sourceEditor(in: .left)
            left.focus()
            let leftText = try unwrap(window.firstResponder as? NSTextView, "Left editor keyboard focus missing")
            leftText.setSelectedRange(NSRange(location: 9, length: 6))
            let selection = leftText.selectedRange()
            leftText.insertText("% unsaved insertion\n", replacementRange: NSRange(location: 0, length: 0))
            leftText.setSelectedRange(selection)
            let output = try unwrap(walk(workspace).compactMap { $0 as? ActionButton }.first {
                ($0.title == "展开输出" || $0.title == "⌃ 展开输出") && !$0.isHiddenOrHasHiddenAncestor
            }, "Left output button missing")
            let tabs = try visibleStrips(workspace)
            let leftStrip = tabs[0], rightStrip = tabs[1]
            let log = try unwrap(walk(workspace).compactMap { $0 as? NSTabView }.first, "Compile log missing")
            let logPane = walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.CompileOutput" } ?? log
            let outline = try unwrap(walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Sidebar missing")
            let viewer = try unwrap(walk(pdf).compactMap { $0 as? PDFView }.first, "Real PDF view missing")
            try check(pdf.pageCount == 2, "ResearchNote PDF did not show two pages: \(pdf.pageCount)")
            func rect(_ view: NSView) -> [CGFloat] {
                let r = view.convert(view.bounds, to: workspace)
                return [r.minX, workspace.bounds.height - r.maxY, r.width, r.height]
            }
            func geometries(_ rightEditor: SourceEditor? = nil) -> [String: Any] {
                let lhs = rect(left)
                let rhs = rect(rightEditor ?? pdf)
                let outputFrame = logPane.isHiddenOrHasHiddenAncestor ? [] : rect(logPane)
                let leftOutput = outputFrame.count == 4 && outputFrame[0] < rhs[0] ? outputFrame[3] : 0
                let rightOutput = outputFrame.count == 4 && outputFrame[0] >= rhs[0] ? outputFrame[3] : 0
                return ["leftHeader": rect(leftStrip), "rightHeader": rect(rightStrip),
                        "leftBody": lhs, "rightBody": rhs, "leftFooterHeight": size.height - lhs[1] - lhs[3] - leftOutput,
                        "rightFooterHeight": size.height - rhs[1] - rhs[3] - rightOutput, "pdfViewer": rect(viewer),
                        "sidebar": rect(outline), "log": outputFrame,
                        "rightOutputVisible": rightEditor.map { source in
                    let candidates = walk(workspace).compactMap { $0 as? ActionButton }
                    return candidates.contains { !$0.isHiddenOrHasHiddenAncestor &&
                        ($0.accessibilityIdentifier() == "TeXeed.RightCompileOutput" || $0.toolTip == "编译输出") &&
                        rect($0)[0] >= rect(source)[0] }
                } as Any? ?? NSNull()]
            }
            let sourcePDF = geometries()
            let initialControls = visibleControls(workspace)
            let initialHeap = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            output.performClick(nil)
            let afterOutputAction = heap()
            layout()
            let immediate = elapsed(start)
            let afterOutputLayout = heap()
            try await Task.sleep(for: .milliseconds(45)); layout()
            let settled = elapsed(start)
            let extraHeap = heap() - initialHeap
            let actualControls = visibleControls(workspace)
            let leftLog = geometries()
            let sameFocusAfterOpening = window.firstResponder === leftText
            if !baseline { try check(sameFocusAfterOpening, "Opening left output took the source editor focus") }
            log.selectTabViewItem(at: 1)
            let key = WorkspaceView.sourceTabKey(method.path)
            workspace.placeBaseTab(key, in: .right, at: nil)
            workspace.showSourceTab(in: .right, path: method.path, text: methodText, wrap: true, editable: true)
            let right = workspace.sourceEditor(in: .right)
            right.focus()
            workspace.updateCursor(language: "LaTeX")
            layout()
            try await Task.sleep(for: .milliseconds(20)); layout()
            let moved = geometries(right)
            let movedX = (moved["log"] as? [CGFloat])?.first
            let named = "编译失败 · sections/method.tex · " + String(repeating: "计划记录和文件信息1234；", count: 40)
            let statusHeap = heap()
            let statusStarted = DispatchTime.now().uptimeNanoseconds
            workspace.setStatus(named, building: true, available: true)
            let afterStatusUpdate = heap()
            layout()
            let statusDispatch = elapsed(statusStarted)
            let afterStatusLayout = heap()
            try await Task.sleep(for: .milliseconds(45)); layout()
            let statusSettled = elapsed(statusStarted)
            let statusLiveBytes = heap() - statusHeap
            let statusVisible = visibleControls(workspace)
            workspace.setStatus(initialStatus, building: false, available: true)
            layout()
            var rightStatusEvidence: [String: Any]?
            if !baseline {
                try check(moved["rightOutputVisible"] as? Bool == true && movedX.map { abs($0 - rect(right)[0]) < 0.05 } == true &&
                          abs(rect(logPane)[2] - rect(right)[2]) < 0.05 && abs(rect(logPane)[3] - 206) < 0.05 &&
                          abs(rect(rightStrip)[3] - 42) < 0.05 && abs((moved["rightFooterHeight"] as? CGFloat ?? 0) - 28) < 0.05 &&
                          log.indexOfTabViewItem(log.selectedTabViewItem!) == 1,
                          "Compiled log did not move right: \(moved)")
                let rightOutput = try unwrap(walk(workspace).compactMap { $0 as? ActionButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.RightCompileOutput" && !$0.isHiddenOrHasHiddenAncestor &&
                    rect($0)[0] >= rect(right)[0]
                }, "No right log toggle")
                rightOutput.performClick(nil); layout()
                try check(log.isHiddenOrHasHiddenAncestor && right.hasDocumentKeyboardFocus, "Collapsing right output did not preserve the right source focus")
                rightOutput.performClick(nil); layout()
                try check(!log.isHiddenOrHasHiddenAncestor && right.hasDocumentKeyboardFocus, "Expanding right output did not preserve the right source focus")
                try check(rightOutput.title == "⌄ 收起输出" && rightOutput.accessibilityLabel() == "收起输出" &&
                          rightOutput.state == .on && output.title == "⌄ 收起输出" && output.state == .on,
                          "Left and right buttons did not reflect the same expanded state")
                let footer = try unwrap(rightOutput.superview, "Right status bar missing")
                let compileStatus = try unwrap(walk(footer).compactMap { $0 as? NSTextField }.first {
                    $0.accessibilityIdentifier() == "TeXeed.CompileStatus"
                }, "Separate noninteractive compilation status missing")
                let cursor = try unwrap(walk(footer).compactMap { $0 as? NSTextField }.first {
                    !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.hasPrefix("行 ") &&
                    rect($0)[0] >= rect(right)[0] && rect($0)[1] > size.height - 28
                }, "Right source cursor status missing")
                let cursorBefore = rect(cursor)
                let statusBefore = rect(compileStatus)
                let rightBox = rect(rightOutput)
                let leftBox = rect(output)
                try check(compileStatus.stringValue == initialStatus && compileStatus.toolTip == initialStatus &&
                          abs(rightBox[0] - statusBefore[0] - statusBefore[2] - 6) <= 0.5 &&
                          abs(rightBox[3] - 22) <= 0.5 && abs(leftBox[3] - 22) <= 0.5 &&
                          abs(rightBox[1] - (size.height - 28 + 3.5)) <= 0.25,
                          "Compiler button geometry did not follow the status text: \(statusBefore), \(rightBox)")
                if ProcessInfo.processInfo.environment["TEXEED_MATCHED_STATUS_FONTS"] == "1" {
                    try check(abs(rightBox[2] - 84.5333) <= 0.5 && abs(leftBox[2] - 84.5333) <= 0.5,
                              "Compiler button width differed from KUMA: \(leftBox), \(rightBox)")
                    if size.width > 1000 {
                        try check(abs(statusBefore[2] - 162.6067) <= 0.5,
                                  "Windows status text width differed from KUMA: \(statusBefore)")
                    }
                }
                let labelPoint = compileStatus.convert(NSPoint(x: compileStatus.bounds.midX, y: compileStatus.bounds.midY), to: footer.superview)
                let outputPoint = rightOutput.convert(NSPoint(x: rightOutput.bounds.midX, y: rightOutput.bounds.midY), to: footer.superview)
                let labelHit = footer.hitTest(labelPoint)
                let outputHit = footer.hitTest(outputPoint)
                try check(labelHit !== rightOutput && labelHit?.isDescendant(of: rightOutput) != true &&
                          (outputHit === rightOutput || outputHit?.isDescendant(of: rightOutput) == true),
                          "Compiler status or output button had the wrong hit target")
                workspace.setStatus(named, building: true, available: true)
                layout()
                let statusAfter = rect(compileStatus)
                let outputAfter = rect(rightOutput)
                let cursorAfter = rect(cursor)
                try check(compileStatus.stringValue == named && compileStatus.toolTip == named &&
                          compileStatus.lineBreakMode == .byTruncatingTail && compileStatus.usesSingleLineMode &&
                          abs(outputAfter[0] - statusAfter[0] - statusAfter[2] - 6) <= 0.5 &&
                          outputAfter[0] + outputAfter[2] <= cursorAfter[0] && cursorAfter == cursorBefore &&
                          abs(outputAfter[2] - rightBox[2]) <= 0.5 && statusAfter[2] <= rect(right)[2],
                          "A long status shifted the cursor or displaced the toggle: status \(statusBefore)→\(statusAfter), caret \(cursorBefore)→\(cursorAfter)")
                workspace.setStatus(initialStatus, building: false, available: true)
                layout()
                rightStatusEvidence = ["initial": initialStatus, "updated": named, "tooltip": named,
                                       "statusBefore": statusBefore, "statusAfter": statusAfter,
                                       "cursorBefore": cursorBefore, "cursorAfter": cursorAfter, "leftHint": output.title,
                                       "leftToggle": leftBox, "rightToggle": rightBox, "rightToggleAfter": outputAfter]

            }
            _ = workspace.activateBaseTab(main.path)
            workspace.showBaseTab(in: .right, view: pdf)
            layout()
            let backToPDF = geometries()
            _ = workspace.activateBaseTab(WorkspaceView.sourceTabKey(main.path))
            left.focus()
            layout()
            let backToSource = geometries()
            if !baseline {
                let lhs = rect(left)
                try check((backToSource["log"] as? [CGFloat])?.first.map { abs($0 - lhs[0]) < 0.05 } == true &&
                          log.indexOfTabViewItem(log.selectedTabViewItem!) == 1, "Output did not return to left: \(backToSource)")
                let leftHeader = rect(leftStrip), rightHeader = rect(rightStrip), logBox = rect(logPane)
                try check(abs(leftHeader[3] - 42) < 0.05 && abs(rightHeader[3] - 42) < 0.05 && abs(logBox[3] - 206) < 0.05,
                          "The workspace dimensions do not match: \(backToSource)")
                try check(abs((sourcePDF["leftFooterHeight"] as? CGFloat ?? 0) - 28) < 0.05 &&
                          abs((sourcePDF["rightFooterHeight"] as? CGFloat ?? 0) - 28) < 0.05,
                          "Base source or PDF status is not a 28-point row")
            }
            try check(leftText.selectedRange() == selection && left.text.hasPrefix("% unsaved insertion\n") &&
                      (try? String(contentsOf: main, encoding: .utf8)) == mainText, "Selection, draft or disk changed")
            results.append(["viewport": [size.width,size.height], "sourcePDF": sourcePDF, "leftLog": leftLog,
                            "rightSource": moved, "backToPDF": backToPDF, "backToSource": backToSource,
                            "focusUntouchedByLog": sameFocusAfterOpening, "outputDispatchMs": immediate,
                            "outputSettledMs": settled, "netLiveMallocBytes": extraHeap,
                            "outputActionNetLiveBytes": afterOutputAction - initialHeap,
                            "outputLayoutNetLiveBytes": afterOutputLayout - afterOutputAction,
                            "visibleControlsBefore": initialControls, "visibleControls": actualControls,
                            "statusDispatchMs": statusDispatch, "statusSettledMs": statusSettled,
                            "statusUpdateNetLiveBytes": afterStatusUpdate - statusHeap,
                            "statusLayoutNetLiveBytes": afterStatusLayout - afterStatusUpdate,
                            "statusNetLiveBytes": statusLiveBytes, "statusVisibleControls": statusVisible,
                            "rightStatus": rightStatusEvidence as Any? ?? NSNull()])

            if size.width > 1000 {
                let edgeID = workspace.additionalDocks
                workspace.forgetBaseTabs([main.path])
                edgeID.add(main.path, at: .bottom)
                layout()
                let docked = try unwrap(edgeID.preview(for: main.path), "Independent preview was not mounted")
                docked.display(pdfURL)
                try await Task.sleep(for: .milliseconds(30))
                layout()
                let pane = try unwrap(docked.superview, "Independent preview missing owning pane")
                let dockStrip = try unwrap(walk(pane).compactMap { $0 as? WorkspaceTabStrip }.first,
                                           "Independent preview tab strip missing")
                let dockHeader = rect(dockStrip)
                let dockBody = rect(docked)
                try check(abs(dockHeader[3] - 42) < 0.05 && abs(dockBody[1] - dockHeader[1] - 42) < 0.05 &&
                          docked.pageCount == 2, "Independent preview header or PDF changed")
                results[results.count - 1]["independentHeader"] = dockHeader
                results[results.count - 1]["independentPDFBody"] = dockBody
            }
            window.orderOut(nil)
        }
        let pointerEvidence = CommandLine.arguments.contains("--native-chrome-focus")
            ? try await actualFocusRoutes(project: directory, pdfURL: pdfURL, baseline: baseline) : nil
        let unchanged = !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front
        try check(unchanged, "Test would affect foreground")
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["frontUnchanged": unchanged, "rows": results, "actualFocusRoutes": pointerEvidence as Any? ?? NSNull()],
                                                           options: [.sortedKeys]), as: UTF8.self))
    }

    private static func compileErrorOutput(project: URL, front: pid_t?) async throws -> [String: Any] {
        let main = project.appendingPathComponent("main.tex")
        let other = project.appendingPathComponent("other.tex")
        let baseline = CommandLine.arguments.contains("--baseline")
        let input = "\\documentclass{article}\n\\begin{document}\n"
        let ending = "\n\\end{document}\n"
        try (input + "Initially valid." + ending).write(to: main, atomically: true, encoding: .utf8)
        try (input + "Other tab." + ending).write(to: other, atomically: true, encoding: .utf8)
        let frame = NSRect(x: -4200, y: 50, width: 1440, height: 740)
        let window = GeometryWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let view = WorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.applyTheme(dark: true)
        view.setTabs([.init(path: main.path, title: "main.tex", selected: true),
                      .init(path: other.path, title: "other.tex")], selection: { _ in }, close: { _ in }, show: { _ in })
        view.placeBaseTab(WorkspaceView.sourceTabKey(main.path), in: .left, at: nil)
        view.placeBaseTab(WorkspaceView.sourceTabKey(other.path), in: .right, at: nil)
        view.updateBaseVisibility()
        view.showSourceTab(in: .left, path: main.path, text: input + ending, wrap: true, editable: true)
        view.showSourceTab(in: .right, path: other.path, text: input + ending, wrap: true, editable: true)
        view.setStatus("就绪", building: false, available: true)
        view.layoutSubtreeIfNeeded()
        let buttons = walk(view).compactMap { $0 as? ActionButton }.filter {
            ["TeXeed.LeftCompileOutput", "TeXeed.RightCompileOutput"].contains($0.accessibilityIdentifier())
        }
        try check(buttons.count == 2 && buttons.allSatisfy { !$0.isHiddenOrHasHiddenAncestor }, "Missing dual source output controls")
        let output = try unwrap(walk(view).first { $0.accessibilityIdentifier() == "TeXeed.CompileOutput" }, "Compiler output host")
        let engine = try unwrap(ProcessInfo.processInfo.environment["TEXEED_TEST_XELATEX"], "XeLaTeX fixture path")
        let state = Workspace()
        state.livePreview = false
        state.settings.engine = "xelatex"
        state.settings.enginePath = engine
        var samples: [[String: Any]] = []
        var handledLog: String?
        var workError: String?
        state.onError = { workError = $0.localizedDescription }
        state.onState = {
            let compilation = state.previewCompilation
            let changed = compilation?.log != handledLog
            let start = DispatchTime.now().uptimeNanoseconds
            let memory = changed ? heap() : 0
            view.setStatus(state.status, building: state.building, available: true)
            view.setLogs(compilation)
            let dispatch = elapsed(start)
            view.layoutSubtreeIfNeeded()
            if let compilation, changed {
                handledLog = compilation.log
                samples.append(["success": compilation.success, "dispatchMs": dispatch, "layoutMs": elapsed(start),
                                "netLiveBytes": heap() - memory, "visibleControls": visibleControls(view)])
            }
        }
        state.open(main.path)
        try await waitFor("opening compiler fixture") { !state.opening && state.mainPath == main.path }
        func compile(_ contents: String) async throws -> Compilation {
            let previous = samples.count
            state.edit(input + contents + ending)
            state.build()
            try await waitFor("XeLaTeX result") { !state.building && (samples.count > previous || workError != nil) }
            try check(workError == nil, "Compiler bridge error: \(workError ?? "")")
            return try unwrap(state.previewCompilation, "Compiler result")
        }
        let initialWidth = buttons.map { $0.frame.width }
        let left = try unwrap(buttons.first { $0.accessibilityIdentifier() == "TeXeed.LeftCompileOutput" }, "Left output toggle")
        func yellowPixels(_ button: NSView) throws -> Int {
            let box = NSRect(x: button.bounds.maxX - 19, y: button.bounds.midY - 6, width: 12, height: 12)
            let pixels = try unwrap(button.bitmapImageRepForCachingDisplay(in: box), "Warning color sample")
            button.cacheDisplay(in: box, to: pixels)
            var count = 0
            for y in 0..<pixels.pixelsHigh {
                for x in 0..<pixels.pixelsWide {
                    guard let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.redComponent > 0.8, color.greenComponent > 0.45, color.blueComponent < 0.35 { count += 1 }
                }
            }
            return count
        }
        func buttonReadings() throws -> [[String: Any]] {
            try buttons.map { button in
                ["width": button.frame.width, "help": button.accessibilityHelp() as Any? ?? NSNull(),
                 "yellowPixels": try yellowPixels(button)]
            }
        }
        let first = try await compile("\\fixtureUnknownCommand")
        try check(!first.success && output.isHiddenOrHasHiddenAncestor, "A failed build opened the output panel")
        let dark = try buttonReadings()
        try check(buttons.map { $0.frame.width } == initialWidth, "Error badge displaced a collapsed button")
        if !baseline {
            try check(dark.allSatisfy { $0["help"] as? String == "编译有错误" && ($0["yellowPixels"] as? Int ?? 0) > 6 },
                      "Missing dark compile failure badge or accessibility help: \(dark)")
        }
        left.performClick(nil)
        view.applyTheme(dark: false)
        view.layoutSubtreeIfNeeded()
        let expandedWidth = buttons.map { $0.frame.width }
        let second = try await compile("\\fixtureAnotherUnknownCommand")
        try check(!second.success && !output.isHiddenOrHasHiddenAncestor, "A failed build closed the output panel")
        let light = try buttonReadings()
        try check(buttons.map { $0.frame.width } == expandedWidth, "Error badge displaced an expanded button")
        if !baseline {
            try check(light.allSatisfy { $0["help"] as? String == "编译有错误" && ($0["yellowPixels"] as? Int ?? 0) > 6 },
                      "Missing light compile failure badge or accessibility help: \(light)")
        }
        let success = try await compile("\\PackageWarning{fixture}{a warning only}\nRecovered.")
        try check(success.success && !output.isHiddenOrHasHiddenAncestor, "A successful build changed the output panel")
        let recovered = try buttonReadings()
        try check(buttons.map { $0.frame.width } == expandedWidth &&
                  buttons.allSatisfy { $0.accessibilityHelp() != "编译有错误" }, "Recovery retained an error badge or displaced a button")
        if !baseline { try check(recovered.allSatisfy { $0["yellowPixels"] as? Int == 0 }, "Recovery left warning pixels") }
        let unchanged = !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front
        return ["frontUnchanged": unchanged, "darkFailure": dark, "lightFailure": light,
                "recovered": recovered, "samples": samples]
    }

    private static func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "TeXeedChromeProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out at " + label])
    }

    private static func coldConversationFocus(project: URL) async throws -> [String: Any] {
        let main = project.appendingPathComponent("main.tex")
        let method = project.appendingPathComponent("sections/method.tex")
        let other = project.appendingPathComponent("sections/introduction.tex")
        let ai = "texeed://ai/cold-focus", draft = "冷开时保留的会话草稿"
        let mainKey = WorkspaceView.sourceTabKey(main.path), methodKey = WorkspaceView.sourceTabKey(method.path)
        let otherKey = WorkspaceView.sourceTabKey(other.path)
        let saved = WorkspaceTabLayout(left: .init(tabs: [mainKey, methodKey, ai], active: ai),
                                       right: .init(tabs: [otherKey, main.path], active: otherKey), focused: .left)
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "live")
        defaults.set([main.path: ["baseTabs": try JSONEncoder().encode(saved), "tabs": [main.path, method.path, other.path],
                                  "active": main.path]], forKey: "projectViews")
        let window = GeometryWindow(contentRect: NSRect(x: -5300, y: 50, width: 1280, height: 720),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        delegate.application(NSApp, open: [main])
        let workspace = try unwrap(window.contentView.flatMap { walk($0).compactMap { $0 as? WorkspaceView }.first },
                                   "missing cold project workspace")
        func composer() -> NSTextView? {
            walk(workspace).compactMap { $0 as? NSTextView }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() == "AI 对话输入" && $0.string == draft
            }
        }
        let right = workspace.sourceEditor(in: .right)
        for _ in 0..<180 {
            if workspace.activeBaseTab(in: .left) == ai, workspace.activeBaseTab(in: .right) == otherKey,
               right.isEditable, composer() != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let input = try unwrap(composer(), "cold launch did not restore the original conversation draft")
        try check(workspace.baseTabLayout == saved && right.isEditable, "cold launch did not restore the saved grids")
        try check(window.makeFirstResponder(input), "could not establish initial AI composer focus")
        let left = workspace.sourceEditor(in: .left)
        func tab() throws {
            let event = try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
                charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48), "missing native Ctrl+Tab")
            window.sendEvent(event)
            workspace.layoutSubtreeIfNeeded()
        }
        let memoryBefore = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try tab()
        let dispatchMs = elapsed(start)
        let immediateFocus = left.hasDocumentKeyboardFocus
        try await Task.sleep(for: .milliseconds(100))
        workspace.layoutSubtreeIfNeeded()
        let settledMs = elapsed(start)
        let netLiveBytes = heap() - memoryBefore
        let controls = visibleControls(workspace)
        let focus = left.hasDocumentKeyboardFocus && left.documentPath == main.path && workspace.activeBaseTab(in: .left) == mainKey
        let rightPreserved = workspace.activeBaseTab(in: .right) == otherKey && right.documentPath == other.path
        if focus {
            let editor = try unwrap(window.firstResponder as? NSTextView, "source editor did not accept text")
            editor.insertText("% cold focus\n", replacementRange: NSRange(location: 0, length: 0))
            try tab()
            try check(left.hasDocumentKeyboardFocus && left.documentPath == method.path, "second tab did not focus its source")
            try tab()
            try check((window.firstResponder as? PDFDockTab)?.tabKey == ai && composer() === input,
                      "return to the AI tab lost its title focus or existing draft")
            try tab()
            try check(left.text.hasPrefix("% cold focus\n") && left.hasDocumentKeyboardFocus, "source draft or caret lost on return")
        }
        try check(rightPreserved, "cold shortcut switched the other grid")
        if !CommandLine.arguments.contains("--baseline") { try check(focus, "first source tab did not get the keyboard after cold launch") }
        return ["immediateFocus": immediateFocus, "settledFocus": focus, "otherGridPreserved": rightPreserved,
                "draftsPreserved": focus, "dispatchMs": dispatchMs, "settledMs": settledMs, "netLiveBytes": netLiveBytes,
                "visibleControls": controls]
    }

    private static func actualFocusRoutes(project: URL, pdfURL: URL, baseline: Bool) async throws -> [String: Any] {
        let app = NSApplication.shared
        let frame = NSRect(x: -5300, y: 50, width: 1280, height: 720)
        let window = GeometryWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.setContentSize(frame.size)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let main = project.appendingPathComponent("main.tex").standardizedFileURL
        let method = project.appendingPathComponent("sections/method.tex").standardizedFileURL
        let mainText = try String(contentsOf: main, encoding: .utf8)
        let methodText = try String(contentsOf: method, encoding: .utf8)
        delegate.application(app, open: [main])
        for _ in 0..<160 {
            if window.representedURL?.standardizedFileURL.resolvingSymlinksInPath().path == main.path { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(window.representedURL?.standardizedFileURL.resolvingSymlinksInPath().path == main.path, "Bridge did not open ResearchNote: expected \(main.path), found \(window.representedURL?.path ?? "nil")")
        let content = try unwrap(window.contentView, "Missing application window content")
        let workspace = try unwrap(walk(content).compactMap { $0 as? WorkspaceView }.first, "Missing production workspace")
        let openedSource = workspace.sourceEditor(in: .left)
        for _ in 0..<160 {
            if openedSource.documentPath == main.path, openedSource.isEditable { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(openedSource.documentPath == main.path && openedSource.isEditable,
                  "Project opening did not finish before the pointer test")
        workspace.applyTheme(dark: false)
        let lkey = WorkspaceView.sourceTabKey(main.path)
        let rkey = WorkspaceView.sourceTabKey(method.path)
        workspace.onRow?(.init(title: "method.tex", path: method.path))
        for _ in 0..<100 {
            if workspace.tabLocation(owning: rkey) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(workspace.tabLocation(owning: rkey) != nil, "Project controller did not open method.tex")
        workspace.setPreviewTabs([.init(path: main.path, title: "预览 · main.tex")], selection: { _ in }, close: { _ in })
        workspace.setLogs(Compilation(success: true, pdfPath: pdfURL.path, log: "ResearchNote pointer fixture", diagnostics: [],
                                      durationMilliseconds: 100, engine: "latexmk", synctexAvailable: true, inputsCurrent: true))
        workspace.placeBaseTab(rkey, in: .right, at: nil)
        workspace.showSourceTab(in: .left, path: main.path, text: mainText, wrap: true, editable: true)
        workspace.showSourceTab(in: .right, path: method.path, text: methodText, wrap: true, editable: true)
        workspace.updateBaseVisibility()
        let left = workspace.sourceEditor(in: .left)
        let right = workspace.sourceEditor(in: .right)
        _ = workspace.activateBaseTab(lkey)
        left.focus()
        let logs = try unwrap(walk(workspace).compactMap { $0 as? NSTabView }.first, "Missing original compile tabs")
        let logHost = walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.CompileOutput" } ?? logs
        func layout() { workspace.layoutSubtreeIfNeeded() }
        layout()
        let leftOutput = try unwrap(walk(workspace).compactMap { $0 as? ActionButton }.first {
            ($0.title == "展开输出" || $0.title == "⌃ 展开输出") && !$0.isHiddenOrHasHiddenAncestor
        }, "Missing left output command")
        leftOutput.performClick(nil)
        logs.selectTabViewItem(at: 1)
        layout()

        var clickedKey: String?
        var firstResponder: String?
        let originalPointer = window.onPrimaryPointer
        window.onPrimaryPointer = { [weak workspace] point in
            clickedKey = workspace?.activeTab(atWindowPoint: point)
            originalPointer?(point)
        }
        defer { window.onPrimaryPointer = originalPointer }
        func click(at point: NSPoint) throws {
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                let native = try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "Cannot create source pointer event")
                let quartz = try unwrap(native.cgEvent, "Source pointer event has no Quartz backing")
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
                let event = try unwrap(NSEvent(cgEvent: quartz),  "Cannot bind source pointer event to the window")
                try check(event.window === window, "Click did not bind to the hidden window")
                return event
            }
            app.postEvent(try mouse(.leftMouseUp), atStart: true)
            window.sendEvent(try mouse(.leftMouseDown))
            app.discardEvents(matching: .leftMouseUp, before: nil)
            firstResponder = window.firstResponder.map { String(describing: type(of: $0)) }
        }
        func clickText(_ editor: SourceEditor) throws {
            let text = try unwrap(walk(editor).compactMap { $0 as? NSTextView }.first(where: { $0.isEditable }), "Editable source missing")
            let point = text.convert(NSPoint(x: text.textContainerOrigin.x + 12, y: text.textContainerOrigin.y + 8), to: nil)
            let testedPoint = content.superview?.convert(point, from: nil) ?? point
            let hit = content.hitTest(testedPoint)
            try check(hit === text, "Synthetic click must land in the visible text view; got \(String(describing: hit))")
            try click(at: point)
        }
        func paneX(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: workspace).minX }
        func keyboardCycle() async throws -> [String: Any] {
            try check(workspace.onPreviewDock?(main.path, .base(group: .left, index: nil, split: false)) == true,
                      "Could not place the source and preview in one pane")
            func tab(_ modifiers: NSEvent.ModifierFlags, repeatKey: Bool = false) throws {
                let event = try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
                    charactersIgnoringModifiers: "\t", isARepeat: repeatKey, keyCode: 48), "Cannot create Ctrl+Tab event")
                window.sendEvent(event)
                layout()
            }
            try check(workspace.activeBaseTab(in: .left) == main.path, "Preview did not end up on the left")
            let rightKey = workspace.activeBaseTab(in: .right)
            try tab(.control)
            let sourceReached = workspace.activeBaseTab(in: .left) == lkey && left.hasDocumentKeyboardFocus
            let memoryBefore = heap()
            let started = DispatchTime.now().uptimeNanoseconds
            try tab([.control, .shift])
            let dispatch = elapsed(started)
            try await Task.sleep(for: .milliseconds(45))
            layout()
            let settled = elapsed(started)
            let liveBytes = heap() - memoryBefore
            let controls = visibleControls(workspace)
            let previewReached = workspace.activeBaseTab(in: .left) == main.path
            let titleFocused = (window.firstResponder as? PDFDockTab)?.tabKey == main.path
            try tab(.control, repeatKey: true)
            let repeatIgnored = workspace.activeBaseTab(in: .left) == main.path
            let otherPanePreserved = workspace.activeBaseTab(in: .right) == rightKey
            let leftBeforeFocusTransfer = workspace.activeBaseTab(in: .left)
            right.focus()
            try tab(.control)
            let keyboardPaneHonored = workspace.activeBaseTab(in: .left) == leftBeforeFocusTransfer &&
                workspace.activeBaseTab(in: .right) == rightKey
            if !baseline {
                try check(sourceReached && previewReached && titleFocused && repeatIgnored && otherPanePreserved && keyboardPaneHonored,
                          "Same-pane keyboard focus: source \(sourceReached), PDF \(previewReached), title \(titleFocused), repeat \(repeatIgnored), right \(otherPanePreserved), transferred focus \(keyboardPaneHonored)")
            }
            return ["source": sourceReached, "preview": previewReached, "title": titleFocused,
                    "repeatIgnored": repeatIgnored, "otherPanePreserved": otherPanePreserved, "keyboardPaneHonored": keyboardPaneHonored,
                    "dispatchMs": dispatch, "settledMs": settled, "netLiveBytes": liveBytes, "visibleControls": controls]
        }
        let previousLeft = workspace.activeBaseTab(in: .left), previousRight = workspace.activeBaseTab(in: .right)
        try clickText(right)
        try await Task.sleep(for: .milliseconds(25)); layout()
        let rightClickMoves = abs(paneX(logHost) - paneX(right)) < 0.1 && !logHost.isHiddenOrHasHiddenAncestor
        try check(clickedKey == rkey && workspace.activeBaseTab(in: .left) == previousLeft &&
                  workspace.activeBaseTab(in: .right) == previousRight,
                  "Direct right click should preserve tabs: hit \(clickedKey ?? "-"), first responder \(firstResponder ?? "-"), focus \(right.hasDocumentKeyboardFocus), moved \(rightClickMoves), left \(previousLeft ?? "-")→\(workspace.activeBaseTab(in: .left) ?? "-"), right \(previousRight ?? "-")→\(workspace.activeBaseTab(in: .right) ?? "-")")
        if !baseline { try check(rightClickMoves && logs.indexOfTabViewItem(logs.selectedTabViewItem!) == 1,
                                 "Direct right source focus did not move the expanded log") }
        try clickText(left)
        try await Task.sleep(for: .milliseconds(25)); layout()
        let leftClickMoves = abs(paneX(logHost) - paneX(left)) < 7.1 && !logHost.isHiddenOrHasHiddenAncestor
        try check(clickedKey == lkey && leftClickMoves,
                  "Direct left click hit \(clickedKey ?? "-") vs \(lkey), responder \(firstResponder ?? "-"), " +
                  "left focus \(left.hasDocumentKeyboardFocus), focused group \(workspace.baseTabLayout.focused), " +
                  "log visible \(!logHost.isHiddenOrHasHiddenAncestor), log/source X \(paneX(logHost))/\(paneX(left))")
        let keyboardEvidence = try await keyboardCycle()
        if baseline { return ["rightClickMoves": rightClickMoves, "leftClickMoves": leftClickMoves, "keyboard": keyboardEvidence] }
        try check(workspace.onPreviewDock?(main.path, .base(group: .right, index: nil, split: false)) == true,
                  "Could not restore the preview to its starting pane")
        _ = workspace.activateBaseTab(rkey)
        workspace.showSourceTab(in: .right, path: method.path, text: methodText, wrap: true, editable: true)
        workspace.updateBaseVisibility()
        layout()

        try clickText(right)
        try await Task.sleep(for: .milliseconds(25)); layout()
        let viewer = workspace.pdfPreview(in: .right)
        viewer.display(pdfURL)
        _ = workspace.activateBaseTab(main.path)
        workspace.showBaseTab(in: .right, view: viewer)
        layout()
        try check(logHost.isHiddenOrHasHiddenAncestor && leftOutput.title == "⌄ 收起输出",
                  "Showing PDF must hide the output owner without clearing the checked state")
        leftOutput.performClick(nil); layout()
        try check(logHost.isHiddenOrHasHiddenAncestor && leftOutput.title == "⌃ 展开输出",
                  "A checked WPF-equivalent toggle must first close the hidden-owner output")
        leftOutput.performClick(nil); layout()
        try check(!logHost.isHiddenOrHasHiddenAncestor && abs(paneX(logHost) - paneX(left)) < 0.1 &&
                  logs.indexOfTabViewItem(logs.selectedTabViewItem!) == 1,
                  "Second explicit click must open the same output in the chosen source pane")
        let leftFocusedAfterClicks = left.hasDocumentKeyboardFocus
        let outputLocation = leftOutput.convert(NSPoint(x: leftOutput.bounds.midX, y: leftOutput.bounds.midY), to: nil)
        try click(at: outputLocation)
        layout()
        let buttonFocused = window.firstResponder === leftOutput
        try check(buttonFocused && logHost.isHiddenOrHasHiddenAncestor && leftOutput.state == .off,
                  "Mouse click did not close compiler output and retain focus on the toggle")
        return ["rightClickMoves": rightClickMoves, "leftClickMoves": leftClickMoves,
                "hiddenOwnerClosesBeforeReopen": true, "retainedLogPage": true,
                "leftNativeKeyboardFocusAfterClicks": leftFocusedAfterClicks, "mouseToggleFocused": buttonFocused,
                "keyboard": keyboardEvidence]
    }

    private static func visibleStrips(_ workspace: WorkspaceView) throws -> [WorkspaceTabStrip] {
        let strips = walk(workspace).compactMap { $0 as? WorkspaceTabStrip }.filter { !$0.isHiddenOrHasHiddenAncestor }
        guard strips.count == 2 else { throw NSError(domain: "Expected two base workspace strips, got \(strips.count)", code: 2) }
        return strips.sorted { $0.convert(.zero, to: workspace).x < $1.convert(.zero, to: workspace).x }
    }
    private static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    private static func visibleControls(_ view: NSView) -> Int {
        walk(view).filter { $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count
    }
    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw NSError(domain: label, code: 2) }
    }
    private static func unwrap<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw NSError(domain: label, code: 2) }
        return value
    }
    private static func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    private static func heap() -> Int { var stat = malloc_statistics_t(); malloc_zone_statistics(nil, &stat); return Int(stat.size_in_use) }
}
