import AppKit
import Darwin
import PDFKit

@main @MainActor
private struct DockProbe {
    struct PersistedFixture: Codable {
        let layout: AdditionalPDFDocks.Layout
        let sourceGroup: WorkspaceTabGroup
        let leftConversation: String
        let rightConversation: String
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--drop-scale") { UserDefaults.standard.set(false, forKey: "live") }
        let delegate = AppDelegate(displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let window = try need(app.windows.first { $0.title == "TeXeed" }, "The app did not open its window")
        if CommandLine.arguments.contains("--pdf-marking") || CommandLine.arguments.contains("--drop-scale") { window.setFrameOrigin(NSPoint(x: -3000, y: 40)) }
        let projectURL = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let project = CommandLine.arguments.contains("--pdf-marking") ? projectURL.standardizedFileURL : projectURL
        let files = ["article-alpha", "article-beta", "article-gamma"].map { project.appendingPathComponent("\($0).tex").path }
        let a = files[0], b = files[1], c = files[2]
        delegate.application(app, open: [URL(fileURLWithPath: a)])
        try await until("Opening the first file") { window.representedURL?.path == a }
        log("PASS isolated workspace opened")
        let workspace = try need(walk(window.contentView).compactMap { $0 as? WorkspaceView }.first, "Workspace missing")
        window.setContentSize(NSSize(width: 1500, height: 960))
        let docks = workspace.additionalDocks
        #if LOCAL_SPLITS
        // Outer-edge scenarios exercise Shift; the four-cell scenario uses no modifier.
        docks.dragModifiers = { CommandLine.arguments.contains("--local-grid") || CommandLine.arguments.contains("--corners") ? [] : [.shift] }
        #endif
        if CommandLine.arguments.contains("--outer-reopen") {
            let saved = try JSONDecoder().decode(AdditionalPDFDocks.Layout.self,
                from: Data(contentsOf:project.appendingPathComponent("outer.json")))
            try await until("reopen edge and corner docks") {
                docks.layoutState == saved && docks.preview(for: b)?.pageCount == 2 &&
                    docks.preview(for: c)?.pageCount == 3 && docks.preview(for: a)?.pageCount == 1
            }
            workspace.layoutSubtreeIfNeeded()
            let rail = try need(walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarRail" }, "rail")
            let frame = rail.convert(rail.bounds, to:docks)
            try check(abs(frame.minX - (docks.bounds.width+4)/2) < 1 && abs(frame.height - (docks.bounds.height-4)/2) < 1, "restored rail \(frame)")
            log("PASS reopened outer layout with sidebar and corner")
            return
        }
        if CommandLine.arguments.contains("--corner-reopen") {
            let saved = try JSONDecoder().decode(AdditionalPDFDocks.Layout.self,
                from: Data(contentsOf: project.appendingPathComponent("four.json")))
            try await until("restoring corner grid") {
                docks.layoutState == saved && docks.preview(for: a)?.pageCount == 1 &&
                docks.preview(for: b)?.pageCount == 2 && docks.preview(for: c)?.pageCount == 3
            }
            log("PASS restored corner grid")
            return
        }
        if CommandLine.arguments.contains("--local-reopen") {
            let saved = try JSONDecoder().decode(AdditionalPDFDocks.Layout.self,
                from: Data(contentsOf:project.appendingPathComponent("four.json")))
            let ai = try need(saved.paths.first { $0.hasPrefix("texeed://ai/") }, "no conversation")
            try await until("reopening four cells and draft") {
                guard docks.layoutState == saved, let pane = conversationPane(ai, workspace: workspace),
                      !pane.isHiddenOrHasHiddenAncestor, docks.preview(for: b)?.pageCount == 2,
                      docks.preview(for: c)?.pageCount == 3 else { return false }
                return (try? conversationComposer(pane).string) == "四格未发草稿"
            }
            log("PASS fresh process restored four cells, both PDFs and conversation draft")
            return
        }
        if CommandLine.arguments.contains("--reopen") {
            let fixture = try JSONDecoder().decode(PersistedFixture.self, from: Data(contentsOf: project.appendingPathComponent("dock-state.json")))
            do {
                try await until("Reopening independent PDFs with both reading positions") {
                    docks.layoutState == fixture.layout
                        && previewMatches(docks.preview(for: b), page: 2, scale: 1.17)
                        && previewMatches(docks.preview(for: c), page: 3, scale: 1.28)
                }
            } catch {
                log("Reopened PDF readings beta \(String(describing: docks.preview(for: b)?.readingState())), "
                    + "gamma \(String(describing: docks.preview(for: c)?.readingState()))")
                throw error
            }
            try check(workspace.baseTabLayout.group(owning: WorkspaceView.sourceTabKey(c)) == fixture.sourceGroup,
                      "Reopening lost the source's base group")
            log("PASS fresh process restored outer layout/divider, independently selected PDF pages and scale, and source group")
            try await until("Reopening did not restore the original conversation tabs and drafts") {
                guard workspace.activeBaseTab(in: .left) == fixture.leftConversation,
                      workspace.activeBaseTab(in: .right) == fixture.rightConversation,
                      let left = conversationPane(fixture.leftConversation, workspace: workspace),
                      let right = conversationPane(fixture.rightConversation, workspace: workspace),
                      !left.isHiddenOrHasHiddenAncestor, !right.isHiddenOrHasHiddenAncestor else { return false }
                return (try? conversationComposer(left).string) == "第一条未发送草稿 · 更新"
                    && (try? conversationComposer(right).string) == "第二条未发送草稿"
            }
            let history = try await AIHistoryService.catalog(root: project.path, recentOnly: true)
            try check(history.activeConversationId.map { "texeed://ai/" + $0 } == fixture.rightConversation,
                      "A later write from the other tab replaced the focused conversation on disk")
            log("PASS fresh process restored both visible conversation tabs, their drafts and the last focused conversation")
            try await checkBranch(window: window, workspace: workspace, fixture: fixture)
            try Data().write(to: project.appendingPathComponent("reopened"))
            return
        }
        let state = try need(Mirror(reflecting: delegate).descendant("state") as? Workspace, "Workspace model")
        for (index, path) in files.enumerated() {
            if path != a { workspace.onOpenAsEntry?(path) }
            try await until("Opening \(path)") {
                !state.opening && !state.building && (try? header(path, workspace)) != nil && window.representedURL?.path == path
            }
            try click(header(path, workspace))
            workspace.onBuild?()
            try await until("Compiling a fresh \(index + 1)-page PDF") { !state.building && workspace.preview.pageCount == index + 1 }
            log("Compiled \(index + 1)-page \(URL(fileURLWithPath: path).lastPathComponent)")
        }
        if CommandLine.arguments.contains("--drop-scale") {
            let baseline = CommandLine.arguments.contains("--before-drop-scale")
            let paper = workspace.preview
            try await Task.sleep(for: .milliseconds(380))
            paper.setPreviewZoom(automatic: true, ratio: 1)
            paper.jumpToPage(2)
            let initial = try need(paper.readingState(), "initial")
            try check(initial.fitWidth && initial.page == 2, "initial page and fit")
            if CommandLine.arguments.contains("--outer") {
                let rail = try need(walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarRail" }, "rail")
                let box = workspace.bounds, w = box.width, h = box.height
                func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { workspace.convert(NSPoint(x:x,y:y),to:nil) }
                func sidebar() -> NSRect { rail.convert(rail.bounds,to:workspace) }
                let halfW = (w-4)/2, halfH = (h-4)/2
                let edges: [(AdditionalPDFDocks.Edge,NSPoint,NSPoint,NSRect)] = [
                    (.left, at(w*0.069,h/2), at(w*0.071,h/2), NSRect(x:0,y:0,width:halfW,height:h)),
                    (.right, at(w*0.931,h/2), at(w*0.929,h/2), NSRect(x:w-halfW,y:0,width:halfW,height:h)),
                    (.top, at(w/2,h*0.931), at(w/2,h*0.929), NSRect(x:0,y:h-halfH,width:w,height:halfH)),
                    (.bottom, at(w/2,h*0.069), at(w/2,h*0.071), NSRect(x:0,y:0,width:w,height:halfH))]
                let title = try header(b,workspace)
                let overTab = title.convert(NSPoint(x:title.bounds.midX,y:title.bounds.midY),to:nil)
                try check(docks.destination(for:c,at:overTab)?.destination == .edge(.top), "Shift versus title")
                setShift(false, in:workspace)
                guard case .base(_, .some, false) = docks.destination(for:c,at:overTab)?.destination else {
                    throw Failure("Title insertion missing")
                }
                setShift(true, in:workspace)
                for x in [CGFloat(11), w-11] {
                    guard case .corner = docks.destination(for:c,at:at(x,11))?.destination else {
                        throw Failure("Outer corner priority")
                    }
                    try check(docks.destination(for:c,at:at(x,12))?.destination == .edge(x == 11 ? .left : .right),
                              "12 point edge")
                }
                for (side,point,outside,expected) in edges {
                    let result = try need(docks.destination(for:c,at:point),"missing edge \(side)")
                    try check(result.destination == .edge(side) && result.frame == expected &&
                              docks.destination(for:c,at:outside)?.destination != .edge(side), "7% band \(side) \(result)")
                    let event = DockDrag(source:try header(c,workspace), point:point)
                    try check(docks.draggingEntered(event) == .move, "hover")
                    let cue = try need(Mirror(reflecting:docks).descendant("cue") as? NSView, "cue")
                    try check(cue.frame == expected.insetBy(dx:3,dy:3) && !cue.isHidden, "cue \(cue.frame)")
                    docks.draggingExited(event)
                    try check(cue.isHidden && docks.paths.isEmpty, "cancel changed layout")
                    try drop(c, at:point, into:workspace)
                    try await until("edge preview") { docks.preview(for:c)?.pageCount == 3 }
                    let pane = try need(docks.preview(for:c)?.superview, "edge pane")
                    let actual = pane.convert(pane.bounds,to:workspace)
                    let bar = sidebar()
                    log("edge \(side) pane \(actual), sidebar \(bar)")
                    try check(abs(actual.width-expected.width)<1 && abs(actual.height-expected.height)<1 &&
                        abs(actual.minX-expected.minX)<1 && abs(actual.minY-expected.minY)<1 &&
                        !bar.intersects(actual) && abs(bar.minX-(side == .left ? halfW+4 : 0))<1 &&
                        abs(bar.height-(side == .top || side == .bottom ? halfH : h))<1, "outer geometry")
                    setShift(false, in: workspace)
                    let back = workspace.preview
                    try drop(c,at:back.convert(CGPoint(x:back.bounds.midX,y:back.bounds.midY),to:nil),into:workspace)
                    setShift(true, in: workspace)
                    try await until("restored base after edge") { docks.paths.isEmpty && workspace.preview.pageCount == 3 }
                }
                try drop(c,at:at(w/2,4),into:workspace)
                try drop(b,at:at(4,h/2),into:workspace)
                let old = try need(docks.preview(for:c)?.superview,"nested bottom")
                let frame = old.convert(old.bounds,to:workspace)
                try check(abs(frame.minX-halfW-4)<1 && abs(frame.height-halfH)<1 && abs(sidebar().minX-halfW-4)<1,"nested edges")
                try drop(a,at:at(w-11,11),into:workspace)
                try await until("corner inside outer docks") { docks.preview(for:a)?.pageCount == 1 }
                let corner = try need(docks.preview(for:a)?.superview,"corner PDF")
                let nested = corner.convert(corner.bounds,to:workspace)
                try check(nested.minY > frame.maxY && nested.width < halfW/2 && sidebar().height < h/2, "nested corner \(nested)")
                let saved = try need(docks.layoutState,"layout")
                try JSONEncoder().encode(saved).write(to:project.appendingPathComponent("outer.json"))
                try await Task.sleep(for:.milliseconds(950))
                UserDefaults.standard.synchronize()
                return
            }
            if CommandLine.arguments.contains("--corners") {
                let bottom = { (x: CGFloat) in workspace.convert(CGPoint(x: x, y: 11), to: nil) }
                let end = bottom(workspace.bounds.maxX - 11)
                if CommandLine.arguments.contains("--single") {
                    let left = workspace.sourceEditor(in: .left)
                    let point = left.convert(CGPoint(x: left.bounds.midX, y: left.bounds.midY), to: nil)
                    for path in [a, b, c] { try drop(path, at: point, into: workspace) }
                    try check(workspace.baseTabLayout.right.tabs.isEmpty, "failed to merge original column")
                    try drop(c, at: end, into: workspace)
                    try await until("single column to lower right") { docks.preview(for: c)?.pageCount == 3 }
                    let root = try need(walk(docks).compactMap { $0 as? NSSplitView }.first, "grid root")
                    let right = try need(root.arrangedSubviews.last as? NSSplitView, "right split")
                    try check(abs(root.arrangedSubviews[0].frame.height - docks.bounds.height) < 1 &&
                              right.arrangedSubviews[0].isHidden && !right.arrangedSubviews[1].isHidden,
                              "single column did not reserve the upper right")
                    try drop(c, at: workspace.convert(CGPoint(x:workspace.bounds.width-11,y:workspace.bounds.height-2),to:nil), into:workspace)
                    let swapped = try need(walk(docks).compactMap { $0 as? NSSplitView }.first?.arrangedSubviews.last as? NSSplitView, "swapped split")
                    try check(!swapped.arrangedSubviews[0].isHidden && swapped.arrangedSubviews[1].isHidden,
                              "single corner move merged with the empty cell")
                    log("PASS single column reserves the upper right and swaps rows")
                    return
                }
                let drag = DockDrag(source: try header(c, workspace), point: end)
                let before = workspace.baseTabLayout
                try check(docks.draggingEntered(drag) == .move, "corner drag")
                let cue = try need(docks.destination(for: c, at: end)?.frame, "corner cue")
                try check(workspace.baseTabLayout == before && docks.paths.isEmpty, "hover mutated layout")
                if !baseline {
                    for x in [CGFloat(11),workspace.bounds.width-11] {
                        // Long fixture titles cover the right strip at y=11. Above them the corner wins.
                        for y in [CGFloat(11),workspace.bounds.height-2] {
                            let pt = workspace.convert(CGPoint(x:x,y:y),to:nil)
                            let frame = try need(docks.destination(for:c,at:pt)?.frame, "outer corner")
                            try check(frame.width > 200 && frame.height < docks.bounds.height * 0.51 &&
                                      (frame.midX > docks.bounds.midX) == (x > 11) && (frame.midY > docks.bounds.midY) == (y > 11),
                                      "wrong quadrant \(x) \(y) \(frame)")
                        }
                    }
                    try check(docks.destination(for:c,at:bottom(12)) == nil &&
                              docks.destination(for:c,at:workspace.convert(CGPoint(x:11,y:12),to:nil)) == nil, "12 pt boundary")
                }
                let cost = try await measureLayout(in: workspace) { docks.performDragOperation(drag) }
                let values: [String:Any] = ["counts":cost.counts,"cost":cost.statistics,"cue":[cue.width,cue.height]]
                try JSONSerialization.data(withJSONObject: values).write(to: project.appendingPathComponent("grid.json"))
                if baseline { return }
                try await until("lower right PDF") { docks.preview(for:c)?.pageCount == 3 }
                try drop(b, at: bottom(11), into: workspace)
                try await until("lower left PDF") { docks.preview(for:b)?.pageCount == 2 && docks.preview(for:a)?.pageCount == 1 }
                let frames = try [a,b,c].map { key in
                    let pdf = try need(docks.preview(for: key), "PDF in corner")
                    return pdf.convert(pdf.bounds, to:docks)
                }
                log("corner frames \(frames)")
                try check(frames[0].minY > frames[2].midY && frames[1].maxX < frames[2].minX &&
                          abs(frames[1].midY - frames[2].midY) < 1, "wrong corners")
                let rootSplit = try need(walk(docks).compactMap { $0 as? NSSplitView }.first, "root split")
                let rows = rootSplit.arrangedSubviews.compactMap { $0 as? NSSplitView }
                try check(rows.count == 2, "two row dividers")
                for (i, delta) in [(0,52),(1,-27)] {
                    let y = rows[i].arrangedSubviews[0].frame.height + CGFloat(delta)
                    rows[i].setPosition(y, ofDividerAt: 0)
                    workspace.layoutSubtreeIfNeeded()
                    try await until("synchronized row divider") {
                        rows.allSatisfy { abs($0.arrangedSubviews[0].frame.height - y) < 1 }
                    }
                }
                func center(_ row: Int, _ col: Int) -> CGPoint {
                    let view = rows[col].arrangedSubviews[row]
                    return view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
                }
                let slot = center(0,1)
                let lowerArea = rows[1].arrangedSubviews[1].frame
                try drop(a, at:center(1,0), into:workspace)
                try check(docks.layoutState?.groups.contains(where: { $0.tabs.isEmpty }) == true &&
                    rows[1].arrangedSubviews[1].frame == lowerArea, "empty right cell collapsed")
                try drop(a, at:slot, into:workspace)
                try await until("refilling empty right cell") {
                    docks.preview(for:a)?.pageCount == 1 && docks.layoutState?.group(containing:b)?.active == b
                }
                let saved = try need(docks.layoutState, "no grid")
                try JSONEncoder().encode(saved).write(to:project.appendingPathComponent("four.json"))
                try await Task.sleep(for:.milliseconds(950))
                UserDefaults.standard.synchronize()
                return
            }
            if CommandLine.arguments.contains("--local-grid") {
                let rail = try need(walk(workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarRail" }, "rail")
                let sidebar = rail.convert(rail.bounds, to: workspace)
                let left = workspace.sourceEditor(in: .left)
                let target = left.convert(CGPoint(x: left.bounds.midX, y: left.bounds.midY), to: docks)
                let bottomLeft = docks.convert(CGPoint(x: target.x, y: 6), to: nil)
                let drag = DockDrag(source: try header(c, workspace), point: bottomLeft)
                let before = workspace.baseTabLayout
                try check(docks.draggingEntered(drag) == .move, "left bottom")
                let cue = try need(docks.destination(for: c, at: bottomLeft)?.frame, "no cue")
                let baseline = CommandLine.arguments.contains("--before-drop-scale")
                if !baseline {
                    try check(abs(cue.width-left.bounds.width)<4 && abs(cue.height-(docks.bounds.height-4)/2)<0.51, "local cue: \(cue) vs \(left.bounds)")
                    for (proportion, split) in [(0.239,true),(0.241,false)] {
                        let location = docks.convert(CGPoint(x:target.x,y:(docks.bounds.height-42)*proportion),to:nil)
                        let rectangle = try need(docks.destination(for:c,at:location)?.frame,"missing body target")
                        try check((rectangle.height < docks.bounds.height*0.75) == split, "24% band")
                    }
                }
                docks.draggingExited(drag)
                try check(workspace.baseTabLayout == before && docks.paths.isEmpty, "cancel changed order")
                try check(docks.draggingEntered(drag) == .move, "reentry")
                let cost = try await measureLayout(in: workspace) { docks.performDragOperation(drag) }
                let values: [String:Any] = ["counts":cost.counts,"cost":cost.statistics,"cue":[cue.width,cue.height]]
                try JSONSerialization.data(withJSONObject: values).write(to:project.appendingPathComponent("grid.json"))
                if baseline { return }
                try await until("left bottom PDF") { docks.preview(for:c)?.pageCount == 3 }
                let lower = try need(docks.preview(for:c), "lower")
                let right = try need(docks.preview(for:b), "upper right")
                let bottomRight = docks.convert(CGPoint(x:docks.bounds.width*0.78,y:8), to:nil)
                try drop(b,at:bottomRight,into:workspace)
                try await until("right split") { docks.preview(for:b)?.pageCount == 2 && docks.preview(for:a)?.pageCount == 1 }
                let upper = try need(docks.preview(for:a), "upper")
                let frames = [left, lower, upper, right].map { ($0 as NSView).convert($0.bounds,to:docks) }
                log("four cells \(frames)")
                try check(frames[0].minY > frames[1].midY && frames[2].minY > frames[3].midY && frames[3].minX > frames[1].midX, "wrong cells")
                try check(rail.convert(rail.bounds,to:workspace) == sidebar, "rail moved")
                try check(docks.destination(for:b,at:bottomRight) == nil, "split a lone tab")
                let middle = upper.convert(CGPoint(x:upper.bounds.midX,y:upper.bounds.midY),to:nil)
                try drop(b,at:middle,into:workspace)
                try check(docks.layoutState?.groups.count == 2 && docks.layoutState?.group(containing:a)?.active == b, "merge")
                log("PASS local four cells, 24% boundaries, cancellation, merge")
                try trigger("AI", "AI 对话")
                func activeAI() -> String? {
                    let keys = workspace.baseTabLayout.left.tabs + workspace.baseTabLayout.right.tabs + docks.paths
                    return keys.first { $0.hasPrefix("texeed://ai/") }
                }
                try await until("opening AI in merged pane") {
                    guard let key = activeAI(), let pane = conversationPane(key, workspace: workspace) else { return false }
                    return (try? conversationComposer(pane).isEditable) == true
                }
                let key = try need(activeAI(), "no AI key")
                let ai = try need(conversationPane(key, workspace: workspace), "AI disappeared")
                let text = try conversationComposer(ai)
                text.insertText("四格未发草稿",replacementRange:NSRange(location:0,length:0))
                try drop(key,at:bottomRight,into:workspace)
                try await until("conversation in lower right") {
                    docks.layoutState?.group(containing:key)?.active == key && !ai.isHiddenOrHasHiddenAncestor
                        && ai.convert(ai.bounds,to:docks).midY < docks.bounds.midY && text.string == "四格未发草稿"
                }
                let saved = try need(docks.layoutState, "missing layout")
                try check(saved.groups.count == 3, "unexpected extra group")
                try JSONEncoder().encode(saved).write(to:project.appendingPathComponent("four.json"))
                try await Task.sleep(for:.milliseconds(950))
                UserDefaults.standard.synchronize()
                log("PASS mixed PDF/source/AI local split")
                return
            }
            let drag = DockDrag(source: try header(c, workspace), point: edge(docks, x: 0.995, y: 0.5))
            try check(docks.draggingEntered(drag) == .move, "Right edge failed")
            let cost = try await measureLayout(in: workspace) { docks.performDragOperation(drag) }
            let classes = Dictionary(grouping: walk(workspace).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }, by: { String(describing: type(of: $0)) }).mapValues { $0.count }
            let moved = try need(docks.preview(for: c), "missing moved PDF")
            try await Task.sleep(for: .milliseconds(380))
            let after = try need(moved.readingState(), "after")
            let outer = try need(walk(docks).compactMap { $0 as? NSSplitView }.first, "divider")
            let width = moved.bounds.width
            outer.setPosition(outer.bounds.width * 0.55, ofDividerAt: 0)
            workspace.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(180))
            let resizedWidth = moved.bounds.width
            let resized = try need(moved.readingState(), "resized")
            log("fit \(initial) → \(after) at \(width) → \(resized) at \(moved.bounds.width)")
            if !baseline {
                try check(after.fitWidth && after.page == 2 && abs(initial.zoom - after.zoom) < 0.0001, "Drop changed fit scale or page")
                try check(resized.fitWidth && resized.page == 2 && abs(resized.zoom - after.zoom) > 0.001, "Divider did not restore fit")
            }
            try click(header(b, workspace))
            try await until("second PDF mounted") { paper.pageCount == 2 }
            try await Task.sleep(for: .milliseconds(300))
            paper.setPreviewZoom(automatic: false, ratio: 1.3762)
            paper.jumpToPage(2)
            let manual = try need(paper.readingState(), "manual")
            let neighbor = try need(moved.readingState(), "neighbor")
            try dropOuter(b, at: edge(docks, x: 0.005, y: 0.5), into: workspace)
            try await Task.sleep(for: .milliseconds(380))
            let manualAfter = try need(docks.preview(for: b)?.readingState(), "manual after")
            let neighborAfter = try need(moved.readingState(), "neighbor after")
            log("manual \(manual) → \(manualAfter), neighbor \(neighbor) → \(neighborAfter)")
            if !baseline {
                try check(!manualAfter.fitWidth && manualAfter.page == 2 && abs(manual.zoom-manualAfter.zoom) < 0.0001, "manual changed")
                try check(neighborAfter.fitWidth && neighborAfter.page == 2 && abs(neighbor.zoom-neighborAfter.zoom) < 0.0001, "neighbor changed")
            }
            let result: [String: Any] = ["fit": [initial.zoom, after.zoom, resized.zoom], "widths": [width, resizedWidth, moved.bounds.width], "controls": classes,
                "manual": [manual.zoom, manualAfter.zoom], "neighbor": [neighbor.zoom, neighborAfter.zoom],
                "pages": [after.page, resized.page, manualAfter.page, neighborAfter.page],
                "cost": cost.statistics, "counts": cost.counts]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: project.appendingPathComponent("scale.json"))
            return
        }
        if CommandLine.arguments.contains("--pdf-marking") {
            try await checkPDFMarking(workspace: workspace, window: window, project: project, paths: files)
            return
        }
        try trigger("AI", "AI 设置")
        try await until("Opening AI Settings as a real preview tab") {
            walk(workspace).compactMap { $0 as? PDFDockTab }.contains { $0.title == "AI 设置" }
        }
        log("PASS three independent TeX builds created 1-, 2- and 3-page PDF previews and AI Settings opened in the tab strip")

        workspace.layoutSubtreeIfNeeded()
        let roomyTop = CGPoint(x: docks.bounds.midX, y: docks.bounds.maxY * 0.931)
        let belowTop = CGPoint(x: roomyTop.x, y: docks.bounds.maxY * 0.929)
        try check(docks.destination(for: c, at: docks.convert(roomyTop, to: nil))?.destination == .edge(.top)
                  && docks.destination(for: c, at: docks.convert(belowTop, to: nil))?.destination != .edge(.top),
                  "Top split outside the title strip is unavailable")
        try drop(c, at: docks.convert(roomyTop, to: nil), into: workspace)
        try check(docks.preview(for: c)?.pageCount == 3, "Top edge split failed to mount its own PDF")
        setShift(false, in: workspace)
        let topReturn = try need(workspace.preview.superview, "Missing base pane after top split")
        try drop(c, at: topReturn.convert(NSPoint(x: topReturn.bounds.midX, y: topReturn.bounds.midY), to: nil), into: workspace)
        try check(docks.paths.isEmpty, "Returning the only tab from the top left an empty pane")
        try dropOuter(b, at: edge(docks, x: 0.7, y: 0.005), into: workspace)
        try await until("B creates an independent bottom group") { docks.preview(for: b)?.pageCount == 2 }
        let firstID = try need(docks.layoutState?.group(containing: b)?.id, "No group for B")
        let bPreview = try need(docks.preview(for: b), "No native 2-page view")
        let bChip = try need(try header(b, workspace).superview, "Missing B tab container")
        try drop(a, at: bChip.convert(NSPoint(x: bChip.bounds.midX - 1, y: bChip.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, b], active: a, in: docks)
        try await until("A appears and B background PDF is hidden") {
            docks.preview(for: a)?.pageCount == 1 && docks.preview(for: a)?.superview != nil && bPreview.superview == nil
        }
        let pane = try need(docks.preview(for: a)?.superview, "No drop pane for A")
        workspace.layoutSubtreeIfNeeded()
        try drop(c, at: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, b, c], active: c, in: docks)
        try await until("C body drop displays just its 3-page PDF") {
            docks.preview(for: c)?.pageCount == 3 && docks.preview(for: c)?.superview != nil && docks.preview(for: a)?.superview == nil
        }
        let cChip = try need(try header(c, workspace).superview, "Missing C tab container")
        let cTabRight = cChip.convert(NSPoint(x: cChip.bounds.midX + 1, y: cChip.bounds.midY), to: nil)
        if CommandLine.arguments.contains("--measure-hover") {
            let event = DockDrag(source: try header(b, workspace), point: cTabRight)
            let result = try await measureHover(event, in: workspace, groupID: firstID, expected: [a, c, b], active: c)
            try result.write(to: project.appendingPathComponent("hover.json"))
            return
        }
        let draggedPDF = try header(b, workspace)
        let pdfHover = DockDrag(source: draggedPDF, point: cTabRight)
        let previousBaseFocus = workspace.baseTabLayout.focused
        try check(docks.draggingEntered(pdfHover) == .move, "The PDF strip rejected its own tab")
        try assertGroup(firstID, tabs: [a, b, c], active: c, in: docks)
        let marker = try need(docks.destination(for: b, at: cTabRight)?.frame, "Missing insertion marker")
        let strip = try need(cChip.enclosingScrollView, "Missing tab strip")
        let stripFrame = strip.convert(strip.bounds, to: docks)
        try check(marker.width == 3 && marker.minY == stripFrame.minY + 4 && marker.maxY == stripFrame.maxY - 4,
                  "Insertion marker does not follow strip edges")
        try check(walk(docks).contains { ($0 as? NSTextField)?.stringValue == draggedPDF.title && $0.superview?.superview === docks },
                  "Missing native dragged title")
        let hoveredPDF = try header(b, workspace)
        try check(hoveredPDF === draggedPDF && draggedPDF.window === window,
                  "Hover replaced or detached the native drag source")
        try check(docks.draggingUpdated(pdfHover) == .move && docks.performDragOperation(pdfHover),
                  "A stationary pointer or release canceled the same-strip reorder")
        try assertGroup(firstID, tabs: [a, c, b], active: c, in: docks)
        try check(docks.preview(for: b) === bPreview && bPreview.superview == nil && workspace.baseTabLayout.focused == previousBaseFocus,
                  "Same-strip reorder changed the active PDF or base focus")
        log("PASS tab midpoint insertion, page-body append, release-only same-group reorder, unchanged native tab/active page and hidden background PDF")

        workspace.layoutSubtreeIfNeeded()
        let oldLayout = docks.layoutState
        let away = DockDrag(source: try header(b, workspace), point: docks.convert(NSPoint(x: -10, y: 20), to: nil))
        try check(docks.draggingUpdated(away).isEmpty && !docks.performDragOperation(away) && oldLayout == docks.layoutState,
                  "Dropping beyond the workspace changed the layout")
        try dropOuter(b, at: edge(docks, x: 0.005, y: 0.35), into: workspace)
        let secondID = try need(docks.layoutState?.group(containing: b)?.id, "No outer left group for B")
        try check(secondID != firstID && docks.preview(for: b) === bPreview, "Global left edge failed to split outside the existing bottom group")
        try assertGroup(firstID, tabs: [a, c], active: c, in: docks)
        workspace.layoutSubtreeIfNeeded()
        let restored = try need(docks.preview(for: c)?.superview, "Original group vanished")
        try drop(b, at: restored.convert(NSPoint(x: restored.bounds.midX, y: restored.bounds.midY), to: nil), into: workspace)
        try assertGroup(firstID, tabs: [a, c, b], active: b, in: docks)
        try check(docks.layoutState?.group(id: secondID) == nil, "Moving the last tab out left an empty grid")
        log("PASS global edge split, outside cancellation, return to existing pane and pruning the empty grid")

        for path in [a, b, c] {
            workspace.layoutSubtreeIfNeeded()
            let target = workspace.preview.superview!
            try drop(path, at: target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil), into: workspace)
        }
        try check(docks.paths.isEmpty && workspace.preview.pageCount == 3,
                  "Returning all PDFs to the primary pane did not close the last dock and activate C")
        try check(workspace.primaryPreviewOrder.suffix(3) == [a, b, c], "Primary body drop did not append in order")
        log("PASS return to the primary group, activation, PDF state and removal of the last grid")

        let sourceA = WorkspaceView.sourceTabKey(a)
        let sourceB = WorkspaceView.sourceTabKey(b)
        let sourceC = WorkspaceView.sourceTabKey(c)
        try click(header(sourceA, workspace))
        workspace.sourceEditor(in: .left).focus()
        let sourceResponder = window.firstResponder
        let nativeSource = try header(sourceB, workspace)
        let sourceChip = try need(try header(sourceC, workspace).superview, "Missing source C tab container")
        let sourceHover = DockDrag(source: nativeSource, point: sourceChip.convert(
            NSPoint(x: sourceChip.bounds.midX + 1, y: sourceChip.bounds.midY), to: nil
        ))
        try check(docks.draggingEntered(sourceHover) == .move && workspace.baseTabLayout.left.tabs.suffix(3) == [sourceA, sourceB, sourceC],
                  "Source strip reordered before release")
        let hoveredSource = try header(sourceB, workspace)
        try check(hoveredSource === nativeSource && nativeSource.window === window && window.firstResponder === sourceResponder
                  && workspace.baseTabLayout.focused == .left && workspace.activeBaseTab(in: .left) == sourceA,
                  "Source-strip hover replaced its button or changed focus/selection")
        docks.draggingExited(sourceHover)
        try check(workspace.baseTabLayout.left.tabs.suffix(3) == [sourceA, sourceB, sourceC],
                  "Canceled drag changed source order")
        try check(docks.draggingEntered(sourceHover) == .move && docks.performDragOperation(sourceHover) &&
                  workspace.baseTabLayout.left.tabs.suffix(3) == [sourceA, sourceC, sourceB],
                  "Release did not insert the source at the indicated slot")
        log("PASS source strip preserves order until release and ignores canceled drags")
        try click(header(sourceC, workspace))
        let oldEditor = workspace.sourceEditor(in: .left)
        let input = try need(walk(oldEditor).compactMap { $0 as? NSTextView }.first { $0.isEditable && $0.string.contains("article-gamma") },
                             "Source C has no live editor")
        let draft = "% Side-by-side draft\n"
        input.insertText(draft, replacementRange: NSRange(location: 0, length: 0))
        let rightTarget = try need(workspace.preview.superview, "Missing right group")
        try drop(sourceC, at: rightTarget.convert(NSPoint(x: rightTarget.bounds.midX, y: rightTarget.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .right) == sourceC && workspace.sourceEditor(in: .right).text.hasPrefix(draft),
                  "Cross-type drop lost the source document or its unsaved draft")
        try click(header(sourceA, workspace))
        try check(workspace.sourceEditor(in: .left).documentPath == a && workspace.sourceEditor(in: .right).documentPath == c,
                  "The two groups do not retain independently selected source documents")
        let leftTarget = try need(workspace.sourceEditor(in: .left).superview, "Missing left source group")
        try drop("texeed://ai-settings", at: leftTarget.convert(NSPoint(x: leftTarget.bounds.midX, y: leftTarget.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .left) == "texeed://ai-settings" && workspace.activeBaseTab(in: .right) == sourceC,
                  "AI Settings did not move to the left group independently of the active right source")
        let rightSource = workspace.sourceEditor(in: .right)
        try drop("texeed://ai-settings", at: rightSource.convert(NSPoint(x: rightSource.bounds.midX, y: rightSource.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .right) == "texeed://ai-settings", "AI Settings did not return to the right group")
        try click(header(sourceC, workspace))
        try check(workspace.sourceEditor(in: .right).text.hasPrefix(draft), "Returning to the source tab did not preserve its draft")
        log("PASS source-to-right drop preserves its draft and side-local editor; AI Settings moves in both directions")
        if CommandLine.arguments.contains("--measure-close-range") {
            try await measureCloseRange(workspace: workspace, project: project, source: c, draft: draft)
            return
        }

        try trigger("AI", "AI 对话")
        try await until("Opening a conversation with a relations button") {
            guard let key = workspace.activeBaseTab(in: .right), key.hasPrefix("texeed://ai/"),
                  let pane = conversationPane(key, workspace: workspace) else { return false }
            return walk(pane).compactMap { $0 as? NSButton }.contains { $0.toolTip == "会话关系" && $0.isEnabled }
        }
        let firstConversation = try need(workspace.activeBaseTab(in: .right), "Conversation tab key missing")
        let firstPane = try need(conversationPane(firstConversation, workspace: workspace), "Conversation tab has no view")
        let relationButton = try need(walk(firstPane).compactMap { $0 as? NSButton }.first { $0.toolTip == "会话关系" },
                                      "No conversation relations button")
        try click(relationButton)
        try await until("Opening the real relationship tab") {
            workspace.activeBaseTab(in: .right)?.hasPrefix("texeed://ai-relationships/") == true
        }
        let relationship = try need(workspace.activeBaseTab(in: .right), "No saved relationship tab key")
        for key in [firstConversation, relationship] {
            try drop(key, at: leftTarget.convert(NSPoint(x: leftTarget.bounds.midX, y: leftTarget.bounds.midY), to: nil), into: workspace)
            try check(workspace.activeBaseTab(in: .left) == key, "Moving \(key) left did not activate its frame")
            try drop(key, at: rightTarget.convert(NSPoint(x: rightTarget.bounds.midX, y: rightTarget.bounds.midY), to: nil), into: workspace)
            try check(workspace.activeBaseTab(in: .right) == key, "Moving \(key) right did not activate its frame")
        }
        log("PASS AI conversation and relationship tabs move and activate in both base groups")

        try click(header(firstConversation, workspace))
        try trigger("AI", "AI 对话")
        let newConversationItem = try need(NSApp.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 对话"), "AI menu missing")
        try await until("The new-conversation action did not settle") { delegate.validateMenuItem(newConversationItem) }
        try check(workspace.baseTabLayout.right.tabs.filter { $0.hasPrefix("texeed://ai/") } == [firstConversation],
                  "The Windows new-conversation command duplicated an empty conversation")
        let firstComposer = try conversationComposer(firstPane)
        firstComposer.insertText("第一条未发送草稿", replacementRange: NSRange(location: 0, length: 0))
        try trigger("AI", "AI 对话")
        do {
            try await until("A draft-bearing conversation did not open a different tab") {
                guard let key = workspace.activeBaseTab(in: .right), key.hasPrefix("texeed://ai/"), key != firstConversation,
                      let pane = conversationPane(key, workspace: workspace) else { return false }
                return (try? conversationComposer(pane).isEditable) == true
            }
        } catch {
            let panes = walk(workspace).compactMap { $0 as? AIWorkspaceView }.map {
                [String(describing: $0.accessibilityIdentifier()), String($0.isHiddenOrHasHiddenAncestor),
                 String(describing: try? conversationComposer($0).isEditable)]
            }
            log("Conversation state: \(workspace.baseTabLayout), panes \(panes)")
            throw error
        }
        let secondConversation = try need(workspace.activeBaseTab(in: .right), "Second conversation key missing")
        let secondPane = try need(conversationPane(secondConversation, workspace: workspace), "Second conversation has no view")
        let secondComposer = try conversationComposer(secondPane)
        secondComposer.insertText("第二条未发送草稿", replacementRange: NSRange(location: 0, length: 0))
        try drop(firstConversation, at: leftTarget.convert(NSPoint(x: leftTarget.bounds.midX, y: leftTarget.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .left) == firstConversation && workspace.activeBaseTab(in: .right) == secondConversation &&
                  !firstPane.isHiddenOrHasHiddenAncestor && !secondPane.isHiddenOrHasHiddenAncestor,
                  "Two independent conversation panes did not stay open side by side")
        try check(firstComposer.string == "第一条未发送草稿" && secondComposer.string == "第二条未发送草稿",
                  "Opening a second conversation overwrote a draft or editor")
        log("PASS blank tab reuse and side-by-side conversation tabs preserve independent native drafts")

        try dropOuter(b, at: edge(docks, x: 0.7, y: 0.005), into: workspace)
        try dropOuter(c, at: edge(docks, x: 0.995, y: 0.55), into: workspace)
        let secondPreview = try need(docks.preview(for: b), "Missing bottom PDF")
        let thirdPreview = try need(docks.preview(for: c), "Missing right PDF")
        try await until("Two independent PDFs remained present after nested splits") { secondPreview.pageCount == 2 && thirdPreview.pageCount == 3 }
        let extra = try need(secondPreview.superview, "The bottom PDF did not mount")
        try drop(sourceC, at: extra.convert(NSPoint(x: extra.bounds.midX, y: extra.bounds.midY), to: nil), into: workspace)
        try check(docks.layoutState?.group(containing: sourceC)?.active == sourceC &&
                  docks.layoutState?.group(containing: b)?.tabs.contains(sourceC) == true,
                  "Dropping a source over a PDF body did not merge the tabs")
        workspace.layoutSubtreeIfNeeded()
        try drop(sourceC, at: secondPane.convert(NSPoint(x: secondPane.bounds.midX, y: secondPane.bounds.midY), to: nil), into: workspace)
        try check(workspace.activeBaseTab(in: .right) == sourceC && rightSource.text.hasPrefix(draft),
                  "Moving a source through a PDF group lost its draft")
        try click(header(secondConversation, workspace))
        try click(header(b, workspace))
        secondPreview.restoreReadingState(.init(page: 2, zoom: 1.17, fitWidth: false, x: nil, y: nil))
        thirdPreview.restoreReadingState(.init(page: 3, zoom: 1.28, fitWidth: false, x: nil, y: nil))
        let outer = try need(walk(docks).compactMap { $0 as? NSSplitView }.first, "No outer divider")
        let extent = outer.isVertical ? outer.bounds.width : outer.bounds.height
        outer.setPosition(extent * 0.64, ofDividerAt: 0)
        try await until("Moving the outer divider did not update persisted geometry") { abs((docks.layoutState?.outerRatio ?? 0) - 0.64) < 0.03 }
        do {
            try await until("Divider changes preserved each PDF's explicitly restored page center") {
                previewMatches(secondPreview, page: 2, scale: 1.17)
                    && previewMatches(thirdPreview, page: 3, scale: 1.28)
            }
        } catch {
            log("PDF readings before save beta \(String(describing: secondPreview.readingState())), "
                + "gamma \(String(describing: thirdPreview.readingState()))")
            throw error
        }
        try await verifyDockedPDFReading(thirdPreview, scale: 1.28)
        let saved = try need(docks.layoutState, "No layout to reopen")
        try click(header(firstConversation, workspace))
        firstComposer.insertText(" · 更新", replacementRange: NSRange(location: firstComposer.string.utf16.count, length: 0))
        try click(header(secondConversation, workspace))
        let fixture = PersistedFixture(layout: saved, sourceGroup: .right,
                                       leftConversation: firstConversation, rightConversation: secondConversation)
        try JSONEncoder().encode(fixture).write(to: project.appendingPathComponent("dock-state.json"))
        try await Task.sleep(for: .milliseconds(500))
        UserDefaults.standard.synchronize()
        let projects = try need(UserDefaults.standard.dictionary(forKey: "projectViews"), "Missing saved project view")
        let savedView = try need(projects[a] as? [String: Any], "Missing saved view for the first project entry")
        let savedPDFs = try need(savedView["pdfReadings"] as? Data, "Missing saved PDF positions")
        let readings = try JSONDecoder().decode([String: PDFReadingState].self, from: savedPDFs)
        try check(readings[b]?.page == 2 && readings[c]?.page == 3
                    && abs((readings[b]?.zoom ?? 0) - 1.17) < 0.03 && abs((readings[c]?.zoom ?? 0) - 1.28) < 0.03,
                  "Saved beta/gamma positions differ before the fresh process: \(readings)")
        log("PASS saved each docked PDF's independent page and zoom before the fresh process")
        try Data().write(to: project.appendingPathComponent("verified"))
    }

    private static func previewMatches(_ preview: PDFPreview?, page: Int, scale: Double) -> Bool {
        guard let preview, let reading = preview.readingState() else { return false }
        return preview.currentPageNumber == page && reading.page == page && abs(reading.zoom - scale) < 0.03
    }

    private static func verifyDockedPDFReading(_ preview: PDFPreview, scale: Double) async throws {
        let viewer = try need(walk(preview).compactMap { $0 as? PDFView }.first, "Missing docked PDFKit view")
        try await until("The compressed three-page dock fits vertically") {
            guard let document = viewer.document, let documentView = viewer.documentView,
                  let clip = documentView.enclosingScrollView?.contentView else { return false }
            return document.pageCount == 3 && documentView.bounds.height < clip.bounds.height
        }
        let host = try need(preview.superview, "Missing docked preview host")
        let status = try need(walk(host).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "TeXeed.PDF.Total" && !$0.isHiddenOrHasHiddenAncestor },
                              "Missing the dock's single PDF status line")
        try check(status.stringValue == "/ 3 页" && viewer.frame.height == preview.bounds.height,
                  "Docked page count or scroll viewport did not own its correct row")
        for page in [2, 1, 2, 3] {
            preview.restoreReadingState(.init(page: page, zoom: scale, fitWidth: false, x: nil, y: nil))
            try await until("Saved reading puts short page \(page) in view without changing zoom") {
                previewMatches(preview, page: page, scale: scale)
            }
        }
        log("PASS independent short-PDF reading position, manual zoom and single dock status row")
    }

    private static func measureHover(_ event: DockDrag, in workspace: WorkspaceView, groupID: String,
                                     expected: [String], active: String) async throws -> Data {
        let docks = workspace.additionalDocks
        let hover = try await measureLayout(in: workspace) { docks.draggingEntered(event) == .move }
        let reorderedOnHover = docks.layoutState?.group(id: groupID)?.tabs == expected
        let release = try await measureLayout(in: workspace) { docks.performDragOperation(event) }
        let group = docks.layoutState?.group(id: groupID)
        try check(group?.tabs == expected, "Release gave an invalid order")
        return try JSONSerialization.data(withJSONObject: [
            "hover": hover.statistics, "release": release.statistics,
            "hoverCounts": hover.counts, "releaseCounts": release.counts,
            "reorderedOnHover": reorderedOnHover, "preservedActiveAtRelease": group?.active == active,
        ], options: [.sortedKeys])
    }

    private static func measureCloseRange(workspace: WorkspaceView, project: URL, source: String, draft: String) async throws {
        let sourceKey = WorkspaceView.sourceTabKey(source)
        workspace.placeBaseTab(sourceKey, in: .right, at: 0)
        let keys = workspace.baseTabLayout.right.tabs
        try check(keys.count == 5 && keys.first == sourceKey, "The mixed close fixture lacks its five original tabs")
        try click(header(keys[1], workspace))
        let other = workspace.activeBaseTab(in: .left)
        let command = try need(header(keys[2], workspace).menu?.item(withTitle: "关闭左侧标签"), "Missing range close command")
        let action = try need(command.action, "Missing native menu action")
        let duration = try await measureLayout(in: workspace) { NSApp.sendAction(action, to: command.target, from: command) }
        try check(workspace.baseTabLayout.right.tabs == Array(keys.dropFirst(2)) && workspace.activeBaseTab(in: .left) == other,
                  "Close left did not remove exactly the chosen range from its own grid")
        let correct = workspace.activeBaseTab(in: .right) == keys[3]
        let path = URL(fileURLWithPath: source)
        let stored = try String(contentsOf: path, encoding: .utf8)
        try check(!stored.hasPrefix(draft), "Closing wrote the unsaved source to disk")
        workspace.onRow?(SidebarRow(title: path.lastPathComponent, path: source))
        try await until("Reopening the closed source lost its unsaved content") {
            guard let group = workspace.baseTabLayout.group(owning: sourceKey) else { return false }
            return workspace.sourceEditor(in: group).documentPath == source && workspace.sourceEditor(in: group).text.hasPrefix(draft)
        }
        if !CommandLine.arguments.contains("--allow-old-close") {
            try check(correct, "Closing the active tab did not reuse its Windows row index")
        }
        let data = try JSONSerialization.data(withJSONObject: ["preferredSurvivor": correct, "draftRestored": true,
            "timings": duration.statistics, "counts": duration.counts], options: [.sortedKeys])
        try data.write(to: project.appendingPathComponent("close-range.json"))
        log("PASS native close-left scope, independent opposite pane and retained unsaved source")
    }

    private static func measureLayout(in workspace: WorkspaceView, _ operation: () -> Bool) async throws
        -> (statistics: [String: Double], counts: [String: Int]) {
        let bytes = heapInUse()
        let start = ContinuousClock.now
        try check(operation(), "Native drag operation was rejected")
        workspace.layoutSubtreeIfNeeded()
        let synchronous = milliseconds(since: start)
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(18))
            workspace.layoutSubtreeIfNeeded()
        }
        let settled = milliseconds(since: start)
        let change = heapInUse() - bytes
        let views = walk(workspace).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return (["synchronousMilliseconds": synchronous, "settledMilliseconds": settled, "netHeapBytes": Double(change)],
                ["views": views.count, "controls": views.filter { $0 is NSControl }.count])
    }

    private static func heapInUse() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = (ContinuousClock.now - start).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    private static func conversationPane(_ key: String, workspace: WorkspaceView) -> AIWorkspaceView? {
        let id = key.dropFirst("texeed://ai/".count)
        return walk(workspace).compactMap { $0 as? AIWorkspaceView }.first { $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id }
    }

    private static func conversationComposer(_ pane: AIWorkspaceView) throws -> NSTextView {
        try need(walk(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "AI composer missing")
    }

    private static func checkBranch(window: NSWindow, workspace: WorkspaceView, fixture: PersistedFixture) async throws {
        let parent = try need(conversationPane(fixture.leftConversation, workspace: workspace), "Missing parent conversation")
        let reader = try need(walk(parent).compactMap { $0 as? AIReadingTextView }.first {
            $0.accessibilityLabel() == "AI 回答阅读区"
        }, "Missing parent answer")
        func formula() -> NSRange? {
            guard let text = reader.textStorage else { return nil }
            var result: NSRange?
            text.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: text.length)) { value, range, stop in
                if let group = value as? AIFormulaGroup, group.specification.source == "x^2", group.isResolved {
                    result = range
                    stop.pointee = true
                }
            }
            return result
        }
        try await until("The parent formula never rendered while another conversation was focused") { formula() != nil }
        let range = try need(formula(), "The parent formula is unavailable")
        try click(header(fixture.leftConversation, workspace))
        reader.scrollRangeToVisible(range)
        let screen = reader.firstRect(forCharacterRange: range, actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        let event = try need(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                             clickCount: 1, pressure: 1), "Cannot right-click the inline formula")
        let branch = try need(reader.menu(for: event)?.item(withTitle: "开辟新会话"), "Missing follow-up on the selected formula")
        let action = try need(branch.action, "Follow-up action missing")
        try check(branch.isEnabled && NSApp.sendAction(action, to: branch.target, from: branch), "Follow-up action failed")
        var origin: NSButton?
        try await until("Formula follow-up did not open in a distinct workspace tab") {
            let tabs = workspace.baseTabLayout
            let key = tabs[tabs.focused].active
            guard let key, key.hasPrefix("texeed://ai/"), key != fixture.leftConversation, key != fixture.rightConversation,
                  let child = conversationPane(key, workspace: workspace) else { return false }
            origin = walk(child).compactMap { $0 as? NSButton }.first { $0.title == "↑ 上游会话" && $0.isEnabled && !$0.isHidden }
            return origin != nil
        }
        try check(formula() != nil, "Opening the follow-up stripped the formula from the source tab")
        try click(need(origin, "Missing branch return button"))
        try await until("Go to origin did not activate the original tab and select the complete formula") {
            let tabs = workspace.baseTabLayout
            guard tabs[tabs.focused].active == fixture.leftConversation, let range = formula() else { return false }
            return !parent.isHiddenOrHasHiddenAncestor && NSIntersectionRange(range, reader.selectedRange()) == range
        }
        log("PASS right-click formula opens a separate follow-up tab and returns to the original rendered selection")
    }

    private static func checkPDFMarking(workspace: WorkspaceView, window: NSWindow, project: URL, paths: [String]) async throws {
        let docks = workspace.additionalDocks
        let leftHost = try need(workspace.sourceEditor(in: .left).superview, "Missing left base tab area")
        let leftTarget = leftHost.convert(NSPoint(x: leftHost.bounds.midX, y: leftHost.bounds.midY), to: nil)
        try drop(paths[0], at: leftTarget, into: workspace)
        try click(header(paths[1], workspace))
        try dropOuter(paths[2], at: edge(docks, x: 0.72, y: 0.004), into: workspace)
        let left = workspace.pdfPreview(in: .left)
        let right = workspace.pdfPreview(in: .right)
        let dock = try need(docks.preview(for: paths[2]), "Missing third docked PDF")
        let panes = [left, right, dock]
        try await until("All three PDF previews are independently visible") {
            zip(panes, [1, 2, 3]).allSatisfy { $0.pageCount == $1 && !$0.isHiddenOrHasHiddenAncestor && !$0.bounds.isEmpty }
        }
        for pane in panes { pane.applyAppearance(dark: false, invert: false, autoCrop: false) }
        workspace.layoutSubtreeIfNeeded()

        let visiblePages = try panes.map { pane in
            let viewer = try need(walk(pane).compactMap { $0 as? PDFView }.first, "Missing native PDFKit view")
            let page = try need(viewer.currentPage, "Missing visible PDF page")
            let rect = viewer.convert(page.bounds(for: viewer.displayBox), from: page).intersection(viewer.bounds)
            try check(rect.width > 75 && rect.height > 75, "The PDF page has too little visible area")
            return viewer.convert(rect, to: nil)
        }
        let points = visiblePages.map { CGPoint(x: $0.midX, y: $0.midY) }
        func menu(_ index: Int) -> NSMenu { panes[index].contextMenu(at: points[index]) }
        func states() -> [Bool] { panes.indices.map { menu($0).items.last?.title == "结束 AI 圈点" } }
        func begin(_ index: Int) throws {
            let context = menu(index)
            try check(context.items[1].title == "AI 圈点" && context.items[1].isEnabled, "Missing AI annotation command")
            context.performActionForItem(at: 1)
        }
        func finish() {
            for index in panes.indices {
                let context = menu(index)
                if context.items.last?.title == "结束 AI 圈点" { context.performActionForItem(at: context.items.count - 1) }
            }
        }
        func drag(_ index: Int) throws {
            let center = points[index]
            for (type, point) in [(NSEvent.EventType.leftMouseDown, CGPoint(x: center.x - 24, y: center.y + 22)),
                                  (.leftMouseDragged, center), (.leftMouseUp, CGPoint(x: center.x + 24, y: center.y - 22))] {
                let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1), "Missing region-selection gesture")
                try check(panes[index].handlePreviewEvent(event), "The PDF preview lost the region gesture")
            }
        }
        func liveBytes() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.size_in_use)
        }

        try begin(0)
        try check(states() == [true, false, false], "Opening a PDF context command armed multiple panes")
        try begin(1)
        let afterRight = states()
        finish()
        try begin(0)
        try begin(2)
        let afterDock = states()
        let escape = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "Missing Escape event")
        try check(dock.handlePreviewEvent(escape), "Escape did not leave the originating PDF mode")
        let afterEscape = states()
        finish()
        let old = CommandLine.arguments.contains("--allow-old-pdf-marking")
        if !old {
            try check(afterRight == [false, true, false] && afterDock == [false, false, true] && afterEscape == [false, false, false],
                      "Switching PDF marking left more than one cursor active: \(afterRight), \(afterDock)")
        }

        var visibleMenus: [[String]] = []
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: nil) { notification in
            MainActor.assumeIsolated {
                guard let context = notification.object as? NSMenu else { return }
                visibleMenus.append(context.items.map(\.title))
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated { context.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(tracking) }
        var afterSecondary: [[Bool]] = []
        for control in [false, true] {
            try begin(0)
            let priorMenus = visibleMenus.count
            for type in (control ? [NSEvent.EventType.leftMouseDown, .leftMouseUp] : [.rightMouseDown, .rightMouseUp]) {
                let event = try need(NSEvent.mouseEvent(with: type, location: points[1], modifierFlags: control ? .control : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1), "Missing secondary-click event")
                NSApp.sendEvent(event)
            }
            try await until("Showing the other PDF's actual context menu") { visibleMenus.count == priorMenus + 1 }
            try check(visibleMenus.last == ["跳转到源码", "AI 圈点"], "A secondary click opened the wrong preview menu")
            afterSecondary.append(states())
            finish()
        }
        if !old {
            try check(afterSecondary == [[false, false, false], [false, false, false]],
                      "Opening another PDF's menu left a hidden marking mode active: \(afterSecondary)")
        }

        var rightCaptures: [[AIPDFQuote]] = []
        right.onAnnotateSelection = { quotes, _ in rightCaptures.append(quotes) }
        try drag(1)
        try check(states() == [false, false, false], "An unarmed rectangle changed marking modes")
        try begin(0)
        try begin(1)
        let keptUnarmed = states() == [true, false, false]
        if !old || keptUnarmed {
            try check(keptUnarmed, "Marking in another pane removed the unarmed rectangle")
            try await until("Original preview confirmed its retained rectangle") { rightCaptures.count == 1 }
        }
        finish()

        let priorCaptures = rightCaptures.count
        try begin(1)
        try drag(1)
        try begin(0)
        if old { try await Task.sleep(for: .milliseconds(400)) }
        else { try await until("The accepted capture reaches its original PDF pane") { rightCaptures.count == priorCaptures + 1 } }
        let keptCapture = rightCaptures.count == priorCaptures + 1
        if !old {
            try check(keptCapture && states() == [true, false, false], "Transferring marking canceled a confirmed reference")
            try check(rightCaptures.allSatisfy { $0.count == 1 && $0.first?.page == 1 }, "The capture came from a different PDF page")
        }
        finish()

        var timings: [[String: Int]] = []
        for iteration in 0..<8 {
            try begin(0)
            let bytes = liveBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            try begin(1)
            let duration = DispatchTime.now().uptimeNanoseconds - start
            let delta = liveBytes() - bytes
            if iteration > 0 { timings.append(["nanoseconds": Int(duration), "netLiveMallocBytes": delta]) }
            finish()
        }
        let controls = panes.flatMap { walk($0) }.filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let result: [String: Any] = ["afterRight": afterRight, "afterDock": afterDock, "afterEscape": afterEscape, "retainedUnarmed": keptUnarmed,
                                     "retainedConfirmedCapture": keptCapture, "afterSecondary": afterSecondary,
                                     "visibleControls": controls, "samples": timings]
        try JSONSerialization.data(withJSONObject: result, options: .sortedKeys).write(to: project.appendingPathComponent("pdf-marking.json"))
        log("PASS three-pane PDF context annotation check")
    }

    private static func header(_ path: String, _ workspace: WorkspaceView) throws -> PDFDockTab {
        try need(walk(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == path }, "No native tab for \(path)")
    }

    private static func edge(_ docks: AdditionalPDFDocks, x: Double, y: Double) -> CGPoint {
        docks.convert(CGPoint(x: docks.bounds.width * x, y: docks.bounds.height * y), to: nil)
    }

    private static func setShift(_ pressed: Bool, in workspace: WorkspaceView) {
        #if LOCAL_SPLITS
        workspace.additionalDocks.dragModifiers = { pressed ? [.shift] : [] }
        #endif
    }

    private static func dropOuter(_ path: String, at location: CGPoint, into workspace: WorkspaceView) throws {
        setShift(true, in: workspace)
        defer { setShift(false, in: workspace) }
        try drop(path, at: location, into: workspace)
    }

    private static func drop(_ path: String, at location: CGPoint, into workspace: WorkspaceView) throws {
        let source = try header(path, workspace)
        let event = DockDrag(source: source, point: location)
        let docks = workspace.additionalDocks
        log("Drop \(source.title) at \(location) → \(String(describing: docks.destination(for: path, at: location)?.destination))")
        try check(docks.draggingEntered(event) == .move, "Drag destination rejected \(path) at \(location)")
        try check(docks.performDragOperation(event), "Drop did not move \(path)")
        workspace.layoutSubtreeIfNeeded()
    }

    private static func assertGroup(_ id: String, tabs: [String], active: String, in docks: AdditionalPDFDocks) throws {
        let group = try need(docks.layoutState?.group(id: id), "No group \(id)")
        try check(group.tabs == tabs && group.active == active, "Unexpected group order/selection \(group.tabs), active \(group.active)")
    }

    private static func click(_ tab: NSButton) throws {
        let action = try need(tab.action, "The tab has no action")
        try check(NSApp.sendAction(action, to: tab.target, from: tab), "The tab did not activate")
    }

    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    private static func trigger(_ menu: String, _ title: String) throws {
        let item = try need(NSApp.mainMenu?.item(withTitle: menu)?.submenu?.item(withTitle: title), "Missing menu \(menu) / \(title)")
        let action = try need(item.action, "\(title) has no action")
        try check(NSApp.sendAction(action, to: item.target, from: item), "\(title) did not dispatch")
    }

    private static func walk(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { walk($0) }
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(28)
        while !condition() {
            if ContinuousClock.now > deadline { throw Failure(message) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
