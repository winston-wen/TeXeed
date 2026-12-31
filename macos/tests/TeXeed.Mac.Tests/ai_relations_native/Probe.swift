import AppKit

@main @MainActor
private struct Probe {
    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static let rootGraph = "texeed://ai-relationships/root"
    static let childGraph = "texeed://ai-relationships/child"
    static let missingGraph = "texeed://ai-relationships/missing"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run(app)
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
        exit(2)
    }

    static func run(_ app: NSApplication) async throws {
        let path = CommandLine.arguments[2]
        let phase = CommandLine.arguments[1]
        let source = WorkspaceView.sourceTabKey(path)
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "live")
        if phase == "--seed" || phase == "--measure" || phase == "--geometry" {
            let layout = phase == "--seed" ? WorkspaceTabLayout(
                left: .init(tabs: [source, rootGraph], active: rootGraph),
                right: .init(tabs: [path, childGraph, missingGraph], active: path),
                focused: .left
            ) : WorkspaceTabLayout(
                left: .init(tabs: [source], active: source),
                right: .init(tabs: [path, "texeed://ai/root"], active: "texeed://ai/root"),
                focused: .right
            )
            defaults.set([path: ["projectRoot": (path as NSString).deletingLastPathComponent, "mainEntries": [path], "baseTabs": try JSONEncoder().encode(layout), "tabs": [path], "active": path]],
                         forKey: "projectViews")
        }
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [URL(fileURLWithPath: path)])
        let window = try await component("project opened") { app.windows.first { $0.representedURL?.lastPathComponent == "Main.tex" } }
        window.setContentSize(NSSize(width: 1280, height: phase == "--geometry" ? 827 : 795))
        let workspace = try require(views(window.contentView).compactMap { $0 as? WorkspaceView }.first, "no workspace")
        if phase == "--geometry" {
            try await measureGraphLayout(in: workspace, window: window)
            return
        }
        if phase == "--measure" {
            try await measureRelationship(in: workspace)
            return
        }
        let expectedLeft = phase == "--seed" ? rootGraph : source
        do {
            try await until("foreground and background slots restored from isolated project state") {
                workspace.activeBaseTab(in: .left) == expectedLeft &&
                    workspace.activeBaseTab(in: .right) == path && workspace.baseTabLayout.focused == (phase == "--seed" ? .left : .right) &&
                    workspace.baseTabLayout.group(owning: rootGraph) == .left &&
                    workspace.baseTabLayout.group(owning: childGraph) == .right &&
                    workspace.baseTabLayout.group(owning: missingGraph) == nil &&
                    workspace.pdfPreview(in: .right).pageCount == 3
            }
        } catch {
            print("Current layout: \(workspace.baseTabLayout), saved: \(String(describing: libraryLayout(defaults, path)))")
            print("PDF pages in left and right: \(workspace.pdfPreview(in: .left).pageCount), \(workspace.pdfPreview(in: .right).pageCount)")
            throw error
        }
        if phase == "--seed" {
            let canvas = try await visibleGraph("父会话 ROOT", in: workspace)
            try check(pdfStatusVisible(in: workspace), "visible PDF lost status when the other group showed the graph")
            canvas.mouseDown(with: mouse(at: nodePoint(0), view: canvas, clicks: 1, in: window))
            try check(window.firstResponder === canvas, "graph did not receive keyboard focus after selecting a node")
            try clickTab(source, in: workspace)
            try check(canvas.isHiddenOrHasHiddenAncestor && window.firstResponder !== canvas,
                      "inactive left graph retained visible content or keyboard focus")
            try clickTab(path, in: workspace)
            try check(workspace.baseTabLayout.focused == .right, "PDF did not take focus before closing")
            try await until("view snapshot written") {
                libraryLayout(defaults, path)?.focused == .right && libraryLayout(defaults, path)?.left.active == source
            }
            defaults.synchronize()
            print("PASS existing relationship restored in left foreground and right background with real PDF and status")
        } else {
            try check(views(workspace).allSatisfy { $0.accessibilityIdentifier() != "TeXeed.AIConversationGraph.Canvas" ||
                $0.isHiddenOrHasHiddenAncestor }, "reopening mounted an inactive graph in front of the PDF")
            try check(pdfStatusVisible(in: workspace), "reopening PDF lost its status")
            try clickTab(childGraph, in: workspace)
            let canvas = try await visibleGraph("子会话 CHILD", in: workspace)
            try check(workspace.pdfPreview(in: .right).isHiddenOrHasHiddenAncestor && !pdfStatusVisible(in: workspace),
                      "background PDF or status remained visible under the graph")
            canvas.mouseDown(with: mouse(at: nodePoint(1), view: canvas, clicks: 1, in: window))
            try clickTab(path, in: workspace)
            try check(canvas.isHiddenOrHasHiddenAncestor && window.firstResponder !== canvas && pdfStatusVisible(in: workspace),
                      "background graph retained focus or displaced the PDF status")
            try clickTab(childGraph, in: workspace)
            try clickTab(rootGraph, in: workspace)
            let rootCanvas = try await visibleGraph("父会话 ROOT", in: workspace)
            // In compact windows new tool tabs open in the focused group.
            try clickTab(childGraph, in: workspace)
            try check(workspace.baseTabLayout.focused == .right, "history must open in the right group for this fixture")
            try openHistory()
            let history = try await component("history tab") {
                views(workspace).compactMap { $0 as? AIHistoryView }.first { !$0.isHiddenOrHasHiddenAncestor }
            }
            let title = try await component("rename child through the native AI history") {
                views(history).compactMap { $0 as? NSButton }.first { $0.title == "子会话 CHILD" && $0.identifier?.rawValue == "child" }
            }
            title.mouseDown(with: mouse(at: NSPoint(x: title.bounds.midX, y: title.bounds.midY), view: title, clicks: 2, in: window))
            let input = try await component("title editor") {
                views(history).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "AI 对话标题" }
            }
            if let editor = input.currentEditor() { editor.string = "子会话 已改名" }
            input.stringValue = "子会话 已改名"
            let accept = try require(views(history).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "提交标题" },
                                     "no rename confirmation")
            accept.performClick(nil)
            let visible = try require(views(workspace).compactMap { $0 as? AIConversationGraph }.first {
                rootCanvas.isDescendant(of:$0)
            }, "left graph host")
            try await until("history rename reaches the graph's pending snapshot") {
                let pending = Mirror(reflecting:visible).descendant("pendingRelations") as? [AIConversationRelation]
                return pending?.contains { $0.id == "child" && $0.title == "子会话 已改名" } == true
            }
            rootCanvas.mouseDown(with: mouse(at:nodePoint(1),view:rootCanvas,clicks:1,in:window))
            try check(rootCanvas.accessibilityValue() as? String == "子会话 CHILD","rename displaced active graph")
            try clickTab(source,in:workspace)
            try clickTab(rootGraph,in:workspace)
            try await until("history rename updates the same graph after reactivation") {
                let target = nodePoint(1)
                rootCanvas.mouseDown(with: mouse(at: target, view: rootCanvas, clicks: 1, in: window))
                return rootCanvas.accessibilityValue() as? String == "子会话 已改名"
            }
            try check(!rootCanvas.isHiddenOrHasHiddenAncestor, "history action replaced the graph in the other group")
            try check(canvas.isHiddenOrHasHiddenAncestor, "history did not hide the right relationship")
            rootCanvas.mouseDown(with: mouse(at: nodePoint(1), view: rootCanvas, clicks: 2, in: window))
            let conversation = "texeed://ai/child"
            try await until("double-click opens exact conversation and restores its separate draft") {
                let pane = views(workspace).compactMap { $0 as? AIWorkspaceView }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AIConversation.child" && !$0.isHiddenOrHasHiddenAncestor
                }
                return workspace.baseTabLayout[workspace.baseTabLayout.focused].active == conversation &&
                    views(pane).compactMap { $0 as? NSTextView }.contains { $0.isEditable && $0.string == "子会话草稿 C-29" }
            }
            print("PASS fresh process restored PDF focus, switches hid background pages/status, history rename applied on graph reactivation, double-click retained conversation draft")
            if !CommandLine.arguments.contains("--workspace-only") {
                try await verifyToolbar(in: workspace)
            }
        }
    }

    struct Sample: Encodable {
        let synchronousMilliseconds: Double
        let heapBytesAtSettling: Int
        let visibleViews: Int
        let visibleControls: Int
        let retainedGraphs: Int
    }

    static func measureGraphLayout(in workspace: WorkspaceView, window: NSWindow) async throws {
        let root = try await component("root conversation for graph") { conversation("root", in: workspace) }
        let trigger = try await component("relationship button") {
            views(root).compactMap { $0 as? NSButton }.first { $0.toolTip == "会话关系" && $0.isEnabled }
        }
        trigger.performClick(nil)
        let canvas = try await visibleGraph("根会话 ROOT", in: workspace)
        let graph = try require(views(workspace).compactMap { $0 as? AIConversationGraph }.first { !$0.isHiddenOrHasHiddenAncestor }, "no graph")
        let layout = try require(Mirror(reflecting: canvas).descendant("layoutData") as? AIConversationGraphLayout, "no node layout")
        try check(layout.segments.count == 3 && layout.verticals.count == 2,"unmerged graph lanes")
        try check(layout.verticals.contains { $0.x == 74 && $0.top == 51 && $0.bottom == 285 },"branch span")
        for (index,node) in layout.nodes.enumerated() {
            let edge = NSRect(x:node.rect.midX,y:node.rect.minY - 0.75,width:1,height:0.5)
            try check(layout.rowsForDrawing(in:edge) == index..<(index + 1),"clipped focus edge")
        }
        try check(layout.rowsForDrawing(in:NSRect(x:0,y:-20,width:10,height:5)).isEmpty,"above graph")
        let scroll = try require(canvas.enclosingScrollView, "no graph viewport")
        let split = try require(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.BaseSplit" }, "no split")
        let graphs = views(graph)
        let title = try require(graphs.compactMap { $0 as? NSTextField }.first { $0.stringValue == "会话关系" }, "no title")
        let help = try require(graphs.compactMap { $0 as? NSTextField }.first { $0.stringValue == "双击打开会话" }, "no help")
        func rect(_ view: NSView, _ bounds: NSRect? = nil) -> [CGFloat] {
            let box = graph.convert(bounds ?? view.bounds, from: view)
            return [box.minX, graph.isFlipped ? box.minY : graph.bounds.maxY - box.maxY, box.width, box.height]
        }
        func move(_ point: NSPoint) throws -> [String: Any] {
            let event = try require(NSEvent.mouseEvent(with: .mouseMoved, location: canvas.convert(point, to: nil),
                                                      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 22, clickCount: 0, pressure: 0), "no mouse move")
            canvas.mouseMoved(with: event)
            return ["hand": NSCursor.current == NSCursor.pointingHand, "tip": canvas.toolTip ?? ""]
        }
        // A visible tab can be attached before the split view has positioned its clip.
        workspace.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try check(canvas.visibleRect.contains(nodePoint(1)), "hover outside viewport \(canvas.visibleRect)")
        let initialFocus = window.firstResponder === window
        let blank = try move(NSPoint(x: 22, y: 86))
        for point in [NSPoint(x:135,y:103),NSPoint(x:393,y:103),NSPoint(x:135,y:155),NSPoint(x:393,y:155)] {
            try check(layout.nodeIndex(at:point) == 1,"node corner")
        }
        try check(layout.nodeIndex(at:NSPoint(x:133,y:103)) == nil,"outside node")
        let hovered = try move(nodePoint(1))
        let exit = try require(NSEvent.enterExitEvent(with:.mouseExited,location:.zero,modifierFlags:[],
            timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:23,trackingNumber:0,userData:nil),"exit")
        canvas.mouseExited(with:exit)
        try check(canvas.toolTip == nil && NSCursor.current == NSCursor.arrow,"stale hand or title")
        _ = try move(nodePoint(1))
        let cleared = try move(NSPoint(x: 22, y: 86))
        canvas.mouseDown(with: mouse(at: nodePoint(1), view: canvas, clicks: 1, in: window))
        let focusAfterClick = window.firstResponder === canvas
        let selected = canvas.accessibilityValue() as? String ?? ""
        let folder = URL(fileURLWithPath: try require(ProcessInfo.processInfo.environment["TEXEED_GRAPH_CAPTURE"], "no output path"))
        var samples: [[String: Any]] = []
        for width: CGFloat in [620, 330] {
            workspace.restoreBaseSplitLeftFraction(1 - width / (split.bounds.width - 2))
            try await Task.sleep(for: .milliseconds(40))
            workspace.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let rail = scroll.horizontalScroller.flatMap { $0.superview === scroll && !$0.isHidden ? rect($0) : nil }
            let nodes = layout.nodes.map { node in
                ["id": node.id, "frame": rect(canvas, node.rect),
                 "visibleWidth": node.rect.intersection(canvas.visibleRect).width] as [String: Any]
            }
            samples.append(["panel": [graph.bounds.width, graph.bounds.height], "title": rect(title), "help": rect(help),
                            "viewport": rect(scroll.contentView), "canvas": [canvas.bounds.width, canvas.bounds.height],
                            "horizontalScroller": rail as Any, "nodes": nodes,
                            "titleFont": title.font?.fontName ?? "", "helpFont": help.font?.fontName ?? ""])
            try graph.dataWithPDF(inside: graph.bounds).write(to: folder.appendingPathComponent("graph-\(Int(width))-dark.pdf"))
        }
        func key(_ code: UInt16, _ characters: String) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    characters: characters, charactersIgnoringModifiers: characters,
                                                    isARepeat: false, keyCode: code), "no graph keyboard event")
            canvas.keyDown(with: event)
        }
        let clip = scroll.contentView
        let normalSize = scroll.frame.size
        scroll.setFrameSize(NSSize(width:330,height:140))
        (scroll as? AIReadingDocumentScrollView)?.adjustRails(to: canvas.frame.size)
        clip.scroll(to:NSPoint(x:32,y:0))
        for (index, y) in [48,96,48,96].enumerated() {
            let cg = try require(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,
                                         wheel1:index == 2 ? 1 : -1,wheel2:0,wheel3:0),"wheel")
            if index == 3 { cg.flags = .maskShift }
            scroll.scrollWheel(with:try require(NSEvent(cgEvent:cg),"wheel event"))
            try check(clip.bounds.minY == CGFloat(y) && clip.bounds.minX == 32,"graph wheel \(clip.bounds)")
        }
        try key(123,"\u{f702}")
        try check(clip.bounds.minX == 16 && clip.bounds.minY == 96 && window.firstResponder === canvas,
                  "scrolled graph left arrow")
        window.makeFirstResponder(scroll)
        for (code,point) in [(124, NSPoint(x:32,y:96)),(125,NSPoint(x:32,y:112)),
                             (123, NSPoint(x:16,y:112)),(126,NSPoint(x:16,y:96))] {
            let arrow = try require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",
                isARepeat:false,keyCode:UInt16(code)),"viewport key")
            scroll.keyDown(with:arrow)
            try check(clip.bounds.origin == point && canvas.accessibilityValue() as? String == selected,"viewport arrow")
        }
        scroll.setFrameSize(normalSize)
        (scroll as? AIReadingDocumentScrollView)?.adjustRails(to: canvas.frame.size)
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        canvas.mouseDown(with: mouse(at: nodePoint(1), view: canvas, clicks: 1, in: window))
        let singleClickOffset = clip.bounds.minX
        let backtab = try require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.shift,
            timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\t",
            charactersIgnoringModifiers:"\t",isARepeat:false,keyCode:48),"graph backtab")
        canvas.keyDown(with:backtab)
        try check((window.firstResponder as? PDFDockTab)?.tabKey == rootGraph,"reverse tab to graph title")
        window.makeFirstResponder(canvas)
        try key(48,"\t")
        let divider = (window.firstResponder as? NSView)?.accessibilityIdentifier()
        try check(divider == "TeXeed.SidebarDivider" || divider == "TeXeed.PreviewDivider","forward tab")
        window.makeFirstResponder(canvas)
        canvas.mouseDown(with: mouse(at: NSPoint(x:22,y:86), view:canvas, clicks:1, in:window))
        try check(window.firstResponder === scroll && canvas.accessibilityValue() as? String == selected,"blank focus \(String(describing:window.firstResponder)), selected \(String(describing:canvas.accessibilityValue()))")
        try key(53,"\u{1b}")
        canvas.mouseDown(with: mouse(at: nodePoint(1), view: canvas, clicks: 1, in: window))
        try check(window.firstResponder === canvas && clip.bounds.minX == 0,"node refocus")
        try key(124,"\u{f703}")
        try check(clip.bounds.minX == 16 && canvas.accessibilityValue() as? String == selected,"right arrow")
        try key(123,"\u{f702}")
        try check(clip.bounds.minX == 16 && (window.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.PreviewDivider",
                  "top row left arrow should reach preview divider")
        window.makeFirstResponder(canvas)
        clip.scroll(to:.zero)
        scroll.reflectScrolledClipView(clip)
        var keyboard: [[String: Any]] = []
        for (code, character) in [(126 as UInt16, "\u{f700}"), (125, "\u{f701}"), (125, "\u{f701}")] {
            try key(code, character)
            keyboard.append(["selected": canvas.accessibilityValue() as? String ?? "", "x": clip.bounds.minX])
        }
        try key(36, "\r")
        _ = try await component("keyboard opens the grandchild conversation") { conversation("grandchild", in: workspace) }
        let openedWindowFocus = window.firstResponder === window
        try clickTab(rootGraph, in: workspace)
        _ = try await visibleGraph("孙会话 GRANDCHILD", in: workspace)
        let returned: [String: Any] = ["focusIsTab": (window.firstResponder as? PDFDockTab)?.tabKey == rootGraph,
                                       "focusIsGraph": window.firstResponder === canvas, "x": clip.bounds.minX]
        graph.appearance = NSAppearance(named: .aqua)
        try graph.dataWithPDF(inside: graph.bounds).write(to: folder.appendingPathComponent("graph-330-light.pdf"))
        var pageOffset: CGFloat?
        if let rail = scroll.horizontalScroller as? AIReadingScrollbar {
            let point = NSPoint(x: rail.bounds.maxX - 1, y: rail.bounds.midY)
            let down = mouse(at: point, view: rail, clicks: 1, in: window)
            let up = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: down.locationInWindow, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 1, clickCount: 1, pressure: 0), "no scroller release")
            window.postEvent(up, atStart: true)
            rail.mouseDown(with: down)
            pageOffset = clip.bounds.minX
        }
        let updated = try JSONDecoder().decode([AIConversationRelation].self,
            from: Data(#"[{"id":"root","title":"新标题"},{"id":"child","title":"子","parentConversationId":"root"}]"#.utf8))
        graph.update(updated)
        try check(clip.bounds.minX > 0 && canvas.accessibilityValue() as? String == "孙会话 GRANDCHILD","active snapshot lost")
        graph.activateSnapshot()
        try check(clip.bounds.origin == .zero && canvas.accessibilityValue() as? String == "新标题","stale graph")
        let output: [String: Any] = ["initialWindowFocus": initialFocus, "focusAfterClick": focusAfterClick,
                                     "selection": selected, "blankHover": blank, "nodeHover": hovered, "hoverCleared": cleared,
                                     "samples": samples, "pageOffset": pageOffset as Any,
                                     "singleClickOffset": singleClickOffset, "keyboard": keyboard,
                                     "openedWindowFocus": openedWindowFocus, "returned": returned]
        let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    static func measureRelationship(in workspace: WorkspaceView) async throws {
        let root = try await component("root conversation for measurement") { conversation("root", in: workspace) }
        let trigger = try await component("relationship button for measurement") {
            views(root).compactMap { $0 as? NSButton }.first { $0.toolTip == "会话关系" && $0.isEnabled }
        }
        let action = try require(trigger.action, "relationship button has no action")
        let clock = ContinuousClock()
        func heap() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return Int(statistics.size_in_use)
        }
        var samples: [Sample] = []
        for index in 0..<9 {
            try clickTab("texeed://ai/root", in: workspace)
            try await Task.sleep(for: .milliseconds(150))
            let before = heap()
            let start = clock.now
            try check(NSApp.sendAction(action, to: trigger.target, from: trigger), "could not open the relationship tab")
            workspace.layoutSubtreeIfNeeded()
            let duration = start.duration(to: clock.now).components
            try await Task.sleep(for: .milliseconds(500))
            let hosted = views(workspace)
            let graphs = hosted.filter { $0.accessibilityIdentifier() == "TeXeed.AIConversationGraph" }
            try check(graphs.contains { !$0.isHiddenOrHasHiddenAncestor }, "relationship graph was not visible")
            let milliseconds = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
            if index >= 2 {
                let visible = hosted.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                samples.append(Sample(synchronousMilliseconds: milliseconds, heapBytesAtSettling: heap() - before,
                                      visibleViews: visible.count, visibleControls: visible.filter { $0 is NSControl }.count,
                                      retainedGraphs: graphs.count))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(decoding: try encoder.encode(samples), as: UTF8.self))
    }

    static func verifyToolbar(in workspace: WorkspaceView) async throws {
        let child = try await component("visible child conversation") { conversation("child", in: workspace) }
        let childButtons = try toolbarButtons(child)
        try check(childButtons.up.isEnabled && !childButtons.down.isEnabled, "leaf must enable upstream and disable downstream")
        func heap() -> Int {
            var sample = malloc_statistics_t()
            malloc_zone_statistics(nil, &sample)
            return Int(sample.size_in_use)
        }
        func elapsed(_ start: ContinuousClock.Instant) -> Double {
            let delta = start.duration(to: .now).components
            return Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
        }
        func navigate(expectedSelection: NSRange?, stage: String) async throws -> (AIWorkspaceView, AIReadingTextView, [String: Any]) {
            let memory = heap(), start = ContinuousClock.now
            childButtons.up.performClick(nil)
            let dispatch = elapsed(start)
            let root = try await component("upstream toolbar opens its source") { conversation("root", in: workspace) }
            let quoteText = "Parent answer source marker 483."
            let reader = try await component("upstream reader contains the source") {
                views(root).compactMap { $0 as? AIReadingTextView }.first { reader in
                    reader.string.contains(quoteText) && (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0) > 0
                }
            }
            let arrival = elapsed(start), arrivedHeap = heap() - memory
            let reached = ContinuousClock.now
            let window = try require(reader.window, "upstream reader did not mount in a window")
            let scroll = try require(reader.enclosingScrollView, "upstream reader has no viewport")
            let notice = try require(views(root).compactMap { $0 as? AIComposerNotice }.first, "missing notice region")
            let quote = (reader.string as NSString).range(of: quoteText)
            let showBaseline = CommandLine.arguments.contains("--record-upstream")
            var samples: [[String: Any]] = []
            for delay in [0, 750, 1500] {
                if delay > 0 { try await Task.sleep(until: reached.advanced(by: .milliseconds(delay)), clock: .continuous) }
                let screen = reader.firstRect(forCharacterRange: quote, actualRange: nil)
                let box = reader.convert(window.convertFromScreen(screen), from: nil)
                let clip = scroll.documentVisibleRect
                let selection = reader.selectedRange()
                let active = window.firstResponder === window && conversation("root", in: workspace) === root
                try check(active && (expectedSelection.map { selection == $0 } ?? (selection.length == 0)),
                          "upstream navigation changed the reader selection or project focus")
                try check(!box.isEmpty && clip.contains(box.origin), "source is outside the reading viewport")
                let manager = try require(reader.layoutManager, "missing source layout")
                let glyph = manager.glyphIndexForCharacter(at: quote.location)
                let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let baseline = fragment.minY + reader.textContainerOrigin.y + manager.location(forGlyphAt: glyph).y
                let delta = baseline - 18.45 - clip.midY
                if !showBaseline {
                    try check(abs(delta) < 0.5 && notice.isHiddenOrHasHiddenAncestor,
                              "\(stage) source at \(delay) ms was \(delta) pt from center with notice \(notice.text)")
                }
                samples.append(["delayMs": delay, "timeFromClickMs": elapsed(start), "panelWidth": root.bounds.width,
                                "viewport": [clip.minX, clip.minY, clip.width, clip.height],
                                "sourceBox": [box.minX, box.minY, box.width, box.height], "centerDelta": delta,
                                "baselineFromCenter": baseline - clip.midY,
                                "loadingNoticeVisible": !notice.isHiddenOrHasHiddenAncestor,
                                "windowFocus": active, "selection": [selection.location, selection.length]])
            }
            let metrics: [String: Any] = ["stage": stage, "dispatchMs": dispatch, "arrivalMs": arrival,
                                          "netHeapAtArrival": arrivedHeap, "netHeapAtSettling": heap() - memory,
                                          "samples": samples,
                                          "visibleControls": views(root).filter {
                                              $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                                          }.count]
            return (root, reader, metrics)
        }
        let (root, source, cold) = try await navigate(expectedSelection: nil, stage: "cold")
        let rootButtons = try toolbarButtons(root)
        try check(!rootButtons.up.isEnabled && rootButtons.down.isEnabled, "incorrect upstream controls after returning")
        let window = try require(source.window, "upstream reader did not mount in a window")
        try check(views(root).compactMap { $0 as? NSTextView }.contains { $0.isEditable && $0.string == "父会话草稿 R-17" },
                  "upstream navigation lost the parent draft")
        let selection = (source.string as NSString).range(of: "Reference paragraph 18.")
        try check(selection.location != NSNotFound, "missing independent selection")
        source.setSelectedRange(selection)
        let menu = try require(rootButtons.down.menu, "downstream has no popup menu")
        try check(menu.items.map(\.title) == ["子会话 已改名"], "one child must still be an explicit renamed menu option")
        rootButtons.down.performClick(nil)
        let popup = try await component("native downstream popup") {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChildrenPopup" }
        }
        try check(window.firstResponder === rootButtons.down && !popup.canBecomeKey, "downstream popup took window focus")
        try check(conversation("root", in: workspace) === root, "clicking downstream alone switched the conversation")
        let choice = try await component("child command in the popup") {
            views(popup.contentView).first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChild.child" }
        }
        try check(choice.accessibilityPerformPress(), "child menu did not dispatch")
        try await until("selecting the sole menu choice opens its own conversation") { conversation("child", in: workspace) === child }
        let (_, _, warm) = try await navigate(expectedSelection: selection, stage: "warm")
        let folder = URL(fileURLWithPath: try require(ProcessInfo.processInfo.environment["TEXEED_GRAPH_CAPTURE"], "no output path"))
        let report = try JSONSerialization.data(withJSONObject: [cold, warm], options: [.sortedKeys, .prettyPrinted])
        try report.write(to: folder.appendingPathComponent("upstream.json"))
        print("PASS actual toolbar upstream source position and explicit single downstream menu choice")
    }

    static func toolbarButtons(_ pane: AIWorkspaceView) throws -> (up: NSButton, down: NSButton) {
        let toolbar = try require(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AIBranchToolbar" }, "missing toolbar")
        let buttons = views(toolbar).compactMap { $0 as? NSButton }
        let visible = buttons.filter { !$0.isHiddenOrHasHiddenAncestor }
        try check(visible.first?.accessibilityIdentifier() == "TeXeed.AIBookmarkBall", "missing toolbar bookmark")
        let shown = visible.map(\.title)
        try check(shown == ["", "会话关系", "↑ 上游会话", "↓ 下游会话"], "unexpected toolbar buttons: \(shown)")
        let up = try require(buttons.first { $0.title == "↑ 上游会话" }, "missing upstream button")
        let down = try require(buttons.first { $0.title == "↓ 下游会话" }, "missing downstream button")
        return (up, down)
    }

    static func conversation(_ id: String, in workspace: WorkspaceView) -> AIWorkspaceView? {
        views(workspace).compactMap { $0 as? AIWorkspaceView }.first {
            $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    static func nodePoint(_ index: Int) -> NSPoint { NSPoint(x: 222 + 42 * index, y: 51 + 78 * index) }

    static func pdfStatusVisible(in workspace: WorkspaceView) -> Bool {
        views(workspace).compactMap { $0 as? NSTextField }.contains {
            $0.stringValue == "/ 3 页" && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    static func libraryLayout(_ defaults: UserDefaults, _ path: String) -> WorkspaceTabLayout? {
        guard let item = defaults.dictionary(forKey: "projectViews")?[path] as? [String: Any],
              let data = item["baseTabs"] as? Data else { return nil }
        return try? JSONDecoder().decode(WorkspaceTabLayout.self, from: data)
    }

    static func visibleGraph(_ title: String, in workspace: WorkspaceView) async throws -> NSView {
        try await component("visible graph \(title)") {
            views(workspace).first {
                $0.accessibilityIdentifier() == "TeXeed.AIConversationGraph.Canvas" &&
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityValue() as? String == title
            }
        }
    }

    static func clickTab(_ key: String, in workspace: WorkspaceView) throws {
        let tab = try require(views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor },
                              "missing workspace tab \(key)")
        tab.performClick(nil)
    }

    static func openHistory() throws {
        let ai = try require(NSApp.mainMenu?.item(withTitle: "AI")?.submenu, "missing AI menu")
        ai.delegate?.menuWillOpen?(ai)
        defer { ai.delegate?.menuDidClose?(ai) }
        let item = try require(ai.item(withTitle: "管理 AI 会话历史"), "missing manage history menu")
        let action = try require(item.action, "no manage history action")
        try check(NSApp.sendAction(action, to: item.target, from: item), "menu did not dispatch")
    }

    static func mouse(at point: NSPoint, view: NSView, clicks: Int, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
                           timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                           clickCount: clicks, pressure: 1)!
    }

    static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    static func until(_ name: String, _ condition: () -> Bool) async throws {
        _ = try await component(name) { condition() ? true : nil }
    }

    static func component<T>(_ name: String, _ value: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("timed out: " + name)
    }
}
