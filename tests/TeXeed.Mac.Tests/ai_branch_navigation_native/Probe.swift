import AppKit
import CoreText
import Darwin

@MainActor private final class BranchProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let bytes = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: bytes, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let control = CommandLine.arguments.contains("--record")
        let previous = NSWorkspace.shared.frontmostApplication
        defer {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                _ = previous?.activate(options: [])
            }
        }
        let window = BranchProbeWindow(contentRect: NSRect(x: -4000, y: 90, width: 876, height: 727),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let start = ContinuousClock.now, before = heap()
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        pane.layoutSubtreeIfNeeded()
        let sync = ms(since: start)
        let owner = AIWorkspaceController(view: pane, window: window)
        let root = CommandLine.arguments[1]
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing reader")
        let scroll = try need(reader.enclosingScrollView, "missing transcript clip")
        func button(_ title: String) throws -> NSButton {
            try need(views(pane).compactMap { $0 as? NSButton }.first { $0.title == title }, "missing " + title)
        }
        let up = try button("↑ 上游会话"), down = try button("↓ 下游会话"), map = try button("会话关系")
        let toolbar = try need(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AIBranchToolbar" }, "missing toolbar")
        let dock = views(toolbar).first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchNavigationDock" } ?? toolbar
        func frame(_ view: NSView) -> [CGFloat] {
            let rect = view.convert(view === scroll.contentView ? view.visibleRect : view.bounds, to: pane)
            return [rect.minX, pane.isFlipped ? rect.minY : pane.bounds.height - rect.maxY, rect.width, rect.height]
        }
        func frame(_ popup: NSWindow) -> [CGFloat] {
            let rect = pane.convert(window.convertFromScreen(popup.frame), from: nil)
            return [rect.minX, pane.isFlipped ? rect.minY : pane.bounds.height - rect.maxY, rect.width, rect.height]
        }
        func menuWindow() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChildrenPopup" }
        }
        func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, characters: chars,
                                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code), "missing key event")
            NSApp.postEvent(event, atStart: false)
        }
        func click(_ row: NSView, in popup: NSWindow, type: NSEvent.EventType) throws {
            let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0),
                "missing mouse event")
            NSApp.postEvent(event, atStart: false)
        }
        func hit(_ button: NSButton, center: Bool) -> Bool {
            let box = button.bounds
            let p = center ? NSPoint(x: box.midX, y: box.midY) : NSPoint(x: box.minX + 0.5, y: box.minY + 0.5)
            let at = button.convert(p, to: pane)
            return pane.hitTest(pane.convert(at, to: pane.superview)) === button
        }
        func snapshot(_ id: String) -> [String: Any] {
            ["phase": id, "tab": owner.currentConversationID ?? "", "toolbar": frame(toolbar),
             "dock": frame(dock), "map": frame(map), "up": frame(up), "down": frame(down),
             "viewport": frame(scroll.contentView), "enabled": [up.isEnabled, down.isEnabled, map.isEnabled],
             "centerHits": [hit(up, center: true), hit(down, center: true), hit(map, center: true)],
             "cornerHits": [hit(up, center: false), hit(down, center: false), hit(map, center: false)],
             "mainFocus": window.firstResponder === window]
        }
        func load(_ id: String, _ title: String) async throws {
            owner.show(root: root, selecting: id)
            try await until(title) { owner.currentConversationID == id && reader.string.contains(title + "的独立可定位标记。") }
            pane.layoutSubtreeIfNeeded()
        }
        func near(_ actual: [CGFloat], _ expected: [CGFloat], _ caption: String, tolerance: CGFloat = 0.55) throws {
            try check(zip(actual, expected).allSatisfy { abs($0 - $1) < tolerance }, "\(caption): \(actual) != \(expected)")
        }
        func sourceY(_ text: String) throws -> CGFloat {
            let glyph = (reader.string as NSString).range(of: text)
            try check(glyph.location != NSNotFound, "missing real source marker")
            let manager = try need(reader.layoutManager, "missing layout manager")
            let container = try need(reader.textContainer, "missing text container")
            let r = manager.glyphRange(forCharacterRange: glyph, actualCharacterRange: nil)
            manager.ensureLayout(for: container)
            let line = manager.lineFragmentRect(forGlyphAt: r.location, effectiveRange: nil)
            let baseline = reader.textContainerOrigin.y + line.minY + manager.location(forGlyphAt: r.location).y
            // KUMA centers the forward insertion rectangle, measured 18.45 DIP above the baseline.
            return baseline - 18.45 - scroll.documentVisibleRect.minY
        }
        var states: [[String: Any]] = []
        try await load("isolated", "孤立根")
        states.append(snapshot("isolated"))
        try check(!up.isEnabled && !down.isEnabled && map.isEnabled, "wrong isolated controls")
        try await load("root", "关系根")
        states.append(snapshot("root"))
        try check(!up.isEnabled && down.isEnabled && map.isEnabled, "wrong root controls")
        if !control {
            try near(frame(dock), [20, 7, 842, 25.29], "navigation dock", tolerance: 0.005)
            try near(frame(up), [23, 7, 79.70, 25.29], "up", tolerance: 0.005)
            try near(frame(down), [111.70, 7, 79.70, 25.29], "down", tolerance: 0.005)
            try near(frame(map), [789, 7, 70, 25.29], "map", tolerance: 0.005)
            // The reader and its parent both extend to the pane edge since Windows 0.6.27.
            try near(frame(scroll.contentView), [8, 39.29, 854, 566.71], "reading clip", tolerance: 0.005)
            let rail = try need(scroll.verticalScroller, "missing reading rail")
            try near(frame(rail), [862, 39.29, 14, 566.71], "reading rail", tolerance: 0.005)
            try check(hit(down, center: true) && !hit(down, center: false) && !hit(up, center: true),
                      "rounded or disabled button has the wrong pointer bounds")
            try check(dock.subviews.compactMap { ($0 as? NSButton)?.title } == ["会话关系", "↑ 上游会话", "↓ 下游会话"],
                      "logical dock order differs")
        }
        let menu = try need(down.menu, "missing downstream action data")
        try check(menu.items.map(\.title) == ["中间分支", "辅助分支"], "wrong downstream menu")
        var menus: [[String: Any]] = []
        if control {
            _ = window.makeFirstResponder(down)
            let item = menu.items[0]
            let selector = try need(item.action, "missing baseline command selector")
            try check(NSApp.sendAction(selector, to: item.target, from: item), "baseline command did not dispatch")
        } else {
            func space(_ type: NSEvent.EventType) throws -> NSEvent {
                try need(NSEvent.keyEvent(with:type, location:.zero, modifierFlags:[], timestamp:0,
                    windowNumber:window.windowNumber, context:nil, characters:" ", charactersIgnoringModifiers:" ",
                    isARepeat:false, keyCode:49), "missing space")
            }
            try check(window.makeFirstResponder(down),"cannot focus downstream")
            down.keyDown(with:try space(.keyDown))
            try check(down.isHighlighted && menuWindow() == nil, "space opened menu before release")
            _ = window.makeFirstResponder(map)
            try check(!down.isHighlighted, "pressed state survived focus loss")
            _ = window.makeFirstResponder(down)
            down.keyDown(with:try space(.keyDown))
            down.keyUp(with:try space(.keyUp))
            let popup = try need(menuWindow(), "missing owned menu")
            let menuFrame = frame(popup)
            try near(menuFrame, [111.5, 32.5, 118, 60.48], "two child menu")
            let view = try need(popup.contentView, "missing menu contents")
            let row = try need(views(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChild.middle" },
                               "missing actual first menu command")
            try row.dataWithPDF(inside: row.bounds).write(to: URL(fileURLWithPath:root).appendingPathComponent("menu.pdf"))
            let rowRect = view.convert(row.convert(row.bounds, to: view), to: nil)
            try near([rowRect.minX, popup.frame.height - rowRect.maxY, rowRect.width, rowRect.height],
                     [5, 5, 108, 25.24], "first child row")
            menus.append(["outer": menuFrame, "first": [rowRect.minX, popup.frame.height - rowRect.maxY, rowRect.width, rowRect.height]])
            try check(window.firstResponder === down && !popup.canBecomeKey, "popup stole native activation from its button")
            try key(53, "\u{001B}")
            try await Task.sleep(for: .milliseconds(70))
            try check(menuWindow() === popup && window.firstResponder === down, "resting Esc changed the owner or menu")
            let second = try need(views(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChild.aux" },
                                  "missing second item")
            try key(48, "\t")
            try await until("Tab entered first menu item") { popup.firstResponder === row }
            try key(48, "\t")
            try await until("Tab entered second menu item") { popup.firstResponder === second }
            try key(115, "\u{F729}")
            try key(119, "\u{F72B}")
            try key(49, " ")
            try await Task.sleep(for:.milliseconds(50))
            try check(menuWindow() === popup && popup.firstResponder === second, "Home/End or Space changed menu")
            try key(48, "\t")
            try await until("Tab wrapped") { popup.firstResponder === row }
            try key(48, "\t", flags:.shift)
            try await until("reverse Tab wrapped") { popup.firstResponder === second }
            try key(125, "\u{F701}")
            try await until("keyboard entered first menu item") { popup.firstResponder === row }
            try click(second, in:popup, type:.mouseMoved)
            try await until("pointer took over second menu item") { popup.firstResponder === second }
            try check(window.firstResponder === down && !popup.isKeyWindow, "pointer activated menu window")
            try key(126, "\u{F700}")
            try await until("Up followed pointer position") { popup.firstResponder === row }
            try key(53, "\u{001B}")
            try await until("Esc closed focused menu") { menuWindow() == nil }
            try check(window.firstResponder === down, "Esc did not restore downstream focus")
            down.performClick(nil)
            let reopenedWindow = try need(menuWindow(), "menu did not reopen")
            let reopened = try need(reopenedWindow.contentView, "menu has no content")
            let action = try need(views(reopened).first { $0.accessibilityIdentifier() == "TeXeed.AI.BranchChild.middle" },
                                  "missing reopened command")
            try click(action, in: reopenedWindow, type: .leftMouseDown)
            try await until("mouse pressed first menu item") { reopenedWindow.firstResponder === action }
            try check(window.firstResponder === down && !reopenedWindow.isKeyWindow, "row press activated the popup")
            try click(action, in: reopenedWindow, type: .leftMouseUp)
        }
        try await until("middle after menu command") { owner.currentConversationID == "middle" && reader.string.contains("中间分支的独立可定位标记。") }
        states.append(snapshot("middle-from-menu"))
        try check(up.isEnabled && down.isEnabled && map.isEnabled, "wrong intermediate controls")
        if !control { try check(window.firstResponder === window, "downstream selected conversation did not restore project focus") }
        if !control {
            _ = window.makeFirstResponder(down)
            down.keyDown(with:try need(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                isARepeat:false,keyCode:36),"missing return"))
            let one = try need(menuWindow(), "missing single child menu")
            let size = frame(one)
            // The window server aligns the offscreen panel outer edges to whole points.
            try near(size, [111.5, 32.5, 82, 35.24], "one child menu", tolerance: 1)
            menus.append(["outer": size])
            try key(125, "\u{F701}")
            try await until("single row keyboard focus") { (one.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.BranchChild.leaf" }
            try key(53, "\u{001B}")
            try await until("single row menu closed") { menuWindow() == nil }
        }
        up.performClick(nil)
        try await until("root after upstream click") { owner.currentConversationID == "root" && reader.string.contains("关系根的独立可定位标记。") }
        let source = try sourceY("关系根的独立可定位标记。")
        if !control {
            try check(window.firstResponder === window, "upstream reveal did not restore project focus")
            try check(abs(source - scroll.documentVisibleRect.height / 2) < 1,
                      "upstream insertion edge fell at \(source) instead of the visible center")
        }

        pane.focusComposer()
        let beforeSearch = frame(scroll.contentView), beforeToolbar = frame(toolbar)
        let operation = ContinuousClock.now, deltaHeap = heap()
        pane.showSearch()
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(75))
        let opened = frame(scroll.contentView)
        let search = try need(views(pane).compactMap { $0 as? AIMessageSearchBar }.first, "missing search bar")
        let query = try need(views(search).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityLabel() == "查找当前 AI 对话"
        }, "missing search field")
        if !control {
            try near(frame(search), [0, 35.29, 876, 38.25], "search host", tolerance: 0.005)
            try near(Array(frame(query).prefix(2)), [20, 35.29], "query origin", tolerance: 0.005)
            try near([frame(query)[3]], [30.25], "query height", tolerance: 0.005)
            try near(frame(toolbar), beforeToolbar, "search changed the branch toolbar")
            try near(opened, [8, 77.54, 854, 528.46], "reading clip with search", tolerance: 0.005)
            let rail = try need(scroll.verticalScroller, "missing reading rail during search")
            try near(frame(rail), [862, 77.54, 14, 528.46], "reading rail with search", tolerance: 0.005)
            try check(query.currentEditor() === window.firstResponder, "search did not get the actual field editor")
        }
        search.onClose?()
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(75))
        if !control {
            try near(frame(scroll.contentView), beforeSearch, "search close did not restore reading clip")
            let composer = try need(views(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "AI 对话输入"
            }, "missing composer")
            try check(window.firstResponder === composer, "search did not return first responder to composer")
        }
        let allocated = heap()
        var matchedFaces: [String] = []
        #if !TEXEED_BRANCH_BASELINE
        let label = AIBranchNavigationTypography.label("↑ 上游会话", size: 13, ink: .black)
        let textLine = CTLineCreateWithAttributedString(label)
        let runs = CTLineGetGlyphRuns(textLine) as? [CTRun] ?? []
        matchedFaces = runs.map {
            let values = CTRunGetAttributes($0) as NSDictionary
            let font = values[kCTFontAttributeName] as! CTFont
            return CTFontCopyPostScriptName(font) as String
        }
        if CommandLine.arguments.contains("--expect-windows-ui-faces") {
            try check(matchedFaces.contains("SegoeUI") && matchedFaces.contains("MicrosoftYaHeiUI"),
                      "configured Windows faces were not shaped: \(matchedFaces)")
        }
        #endif
        let report: [String: Any] = ["states": states, "menus": menus, "matchedFaces": matchedFaces,
            "anchorY": source, "search": [beforeSearch, opened, frame(scroll.contentView)],
            "measurement": ["mountMs": sync, "mountNetHeap": deltaHeap - before, "searchRoundTripMs": ms(since: operation),
                            "searchNetHeap": allocated - deltaHeap,
                            "visibleControls": views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]]
        if !control {
            _ = window.makeFirstResponder(map)
            try check(pane.moveConversationFocus(reverse:false) && window.firstResponder === down, "skip disabled upstream")
            try check((down as? AIItemsFocusable)?.keyboardFocus == true, "missing keyboard focus")
            try down.dataWithPDF(inside:down.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("focus.pdf"))
            try check(pane.moveConversationFocus(reverse:true) && window.firstResponder === map, "return to relations")
            try check((down as? AIItemsFocusable)?.keyboardFocus == false, "stale keyboard focus")
            let longMenu = AIComposerChoicesPopup()
            let choices = (0..<60).map { AIComposerChoice(id:"item\($0)",label:"下游",isAvailable:true,help:"下游") }
            longMenu.show(choices,selectedID:nil,anchor:down,workspace:pane,openedFromMouse:false,
                          commandPoint:.zero,readingLayout:.init(width:108,captionHeight:15.24,branchNavigation:true)) { _ in }
            let panel = try need(menuWindow(),"missing long menu")
            let surface = try need(panel.contentView,"missing menu surface")
            let list = try need(views(surface).compactMap { $0 as? NSScrollView }.first,"missing menu scroll")
            try near([panel.frame.width,panel.frame.height,list.frame.minX,list.frame.minY,list.frame.width,list.frame.height],
                     [122,570,5,5,112,560],"60-item menu")
            try near([list.contentSize.width,list.documentView!.frame.height],[98,1514.4],"scroll document")
            let wheel = try need(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:-1,
                                         wheel2:0,wheel3:0), "missing wheel")
            list.scrollWheel(with:try need(NSEvent(cgEvent:wheel),"missing native wheel"))
            try near([list.contentView.bounds.minY],[48],"menu wheel")
            try key(126, "\u{F700}")
            try await until("last item visible") { (panel.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.BranchChild.item59" }
            try near([list.contentView.bounds.minY],[954.4],"last item scroll")
            try key(125, "\u{F701}")
            try await until("first item visible") { (panel.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.BranchChild.item0" }
            try near([list.contentView.bounds.minY],[0],"first item scroll")
            longMenu.close()
            for (name, button) in [("up",up),("down",down),("map",map)] {
                let pdf = button.dataWithPDF(inside: button.bounds)
                try pdf.write(to: URL(fileURLWithPath:root).appendingPathComponent(name + ".pdf"))
            }
            for dark in [false,true] {
                pane.applyTheme(dark:dark)
                pane.layoutSubtreeIfNeeded()
                let palette = Palette(dark:dark)
                for button in [up,down,map] {
                    let command = try need(button as? AIBranchNavigationButton,"missing branch command")
                    try check(command.titleColor(palette) == palette.chatInk, "incorrect navigation foreground")
                }
            }
            owner.show(root:root, selecting:"empty")
            let ball = try need(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AIBookmarkBall" },"missing bookmark ball")
            try await until("empty conversation") {
                owner.currentConversationID == "empty" && map.isEnabled && !down.isEnabled && !ball.isHiddenOrHasHiddenAncestor
            }
            pane.layoutSubtreeIfNeeded()
            try near(frame(ball),[3 + 840 * 0.98,35.29 + (727 - 35.29 - 36) * 0.45,36,36],"bookmark canvas",tolerance:0.1)
            pane.focusComposer()
            let editor = window.firstResponder
            _ = window.makeFirstResponder(map)
            for (back, target) in [(false,ball),(false,reader),(true,ball),(true,map),(false,ball),(false,reader)] {
                let source = window.firstResponder
                let changed = pane.moveConversationFocus(reverse:back)
                try check(changed && window.firstResponder === target,"empty focus sequence \(String(describing:source)) -> \(target), \(changed) got \(String(describing:window.firstResponder))")
            }
            try check(pane.moveConversationFocus(reverse:false) && window.firstResponder === editor,"empty editor target")
            let canvas = try need(ball.superview, "missing bookmark canvas")
            canvas.removeFromSuperview()
            for width: CGFloat in [380,876,20,876] {
                canvas.setFrameSize(NSSize(width:width,height:691.71))
                canvas.layoutSubtreeIfNeeded()
                try near([ball.frame.minX],[347],"resize clamping",tolerance:0.1)
            }
            // The standalone window enforces the composer's minimum width.
            // Exercise the same dock independently at split-pane widths.
            toolbar.removeFromSuperview()
            for (width, expected) in [(860.0,79.70),(380,79.70),(300,79.70),(260,58.30),(200,0)] {
                toolbar.setFrameSize(NSSize(width:width,height:35.29))
                toolbar.layoutSubtreeIfNeeded()
                try near([dock.frame.minX + map.frame.minX, map.frame.width], [width - 87,70], "right dock", tolerance:0.01)
                try near([dock.frame.minX + up.frame.minX, up.frame.width], [23,79.7], "upstream", tolerance:0.01)
                try near([down.frame.width], [expected], "clipped downstream", tolerance:0.01)
            }
        }
        await owner.finishCleanup()
        return report
    }

    static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }
    static func ms(since start: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to: .now).components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }
    static func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }; return value
    }
    static func check(_ okay: Bool, _ message: String) throws {
        if !okay { throw Failure(errorDescription: message) }
    }
    static func until(_ message: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !test() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        try check(test(), "timed out: " + message)
    }
}
