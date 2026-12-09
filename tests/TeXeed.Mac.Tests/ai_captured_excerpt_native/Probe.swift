import AppKit
import Darwin

@main @MainActor enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(CommandLine.arguments.contains("--foreground") ? .regular : .accessory)
        Task {
            do {
                let result = try await run(app)
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let candidate = CommandLine.arguments[2] == "candidate"
        let foreground = CommandLine.arguments.contains("--foreground")
        let mixedFocus = CommandLine.arguments.contains("--mixed-focus")
        let priorApp = NSWorkspace.shared.frontmostApplication
        defer {
            if foreground && app.isActive && priorApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                priorApp?.activate()
            }
        }
        let frame = NSRect(x: foreground ? 90 : -2200, y: foreground ? 110 : -1400, width: 900, height: 720)
        let host = TeXeedWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        host.title = "项目"
        if mixedFocus { host.alphaValue = 0 }
        let pane = AIWorkspaceView(frame: .zero)
        host.contentView = pane
        if foreground {
            host.orderFrontRegardless()
            host.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
        }
        else { host.orderFront(nil) }
        let controller = AIWorkspaceController(view: pane, window: host)
        controller.show(root: CommandLine.arguments[1], selecting: "root")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "No main reader")
        func links() -> [(String, NSRange)] {
            guard let storage = reader.textStorage else { return [] }
            var result: [(String, NSRange)] = []
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let key = value as? String, key.hasPrefix("texeed-citation-history:") { result.append((key, range)) }
            }
            return result
        }
        try await until("four visible history links [\(reader.string.prefix(300))]") { links().count == 4 }
        if foreground { try await until("main window is key") { app.isActive && host.isKeyWindow } }
        pane.layoutSubtreeIfNeeded()
        let ready = ContinuousClock.now, heapBefore = heap()
        var opened: [(NSWindow, AIReadingTextView)] = []
        func open(_ index: Int) throws -> (NSWindow, AIReadingTextView) {
            let link = links()[index]
            let existing = host.childWindows ?? []
            try check(pane.textView(reader, clickedOnLink: link.0, at: link.1.location), "History link did not activate")
            let window = try require(host.childWindows?.first { child in !existing.contains(where: { $0 === child }) },
                                     "Missing standalone capture after activating \(link.0)")
            try check(window.title == "第 1 轮 · 批注时的原文", "Wrong window type")
            let root = try require(window.contentView, "Missing content")
            let body = try require(views(root).compactMap { $0 as? AIReadingTextView }.first, "Missing quote body")
            return (window, body)
        }
        if mixedFocus {
            func openHistory() async throws -> (NSWindow, NSView) {
                pane.onRevisionHistory?("source")
                let identifier = "TeXeed.AI.RevisionHistoryWindow"
                try await until("history becomes key") { app.keyWindow?.accessibilityIdentifier() == identifier }
                let history = try require(app.keyWindow, "No history window")
                let content = try require(history.contentView, "No history content")
                func versionPicker() -> AIChoicePicker? {
                    views(content).compactMap { $0 as? AIChoicePicker }.first { $0.isEnabled }
                }
                try await until("history version picker loads") { versionPicker() != nil }
                return (history, try require(versionPicker(), "No version picker"))
            }
            func openExcerpt() async throws -> (NSWindow, NSView) {
                let (window, body) = try open(0)
                try await until("excerpt becomes key") { window.isKeyWindow }
                return (window, body)
            }
            var orders: [[String: Any]] = []
            for historyFirst in [true, false] {
                host.makeKey()
                let first = try await (historyFirst ? openHistory() : openExcerpt())
                try check(first.0.makeFirstResponder(first.1), "First tool lost its responder")
                host.makeKey()
                let second = try await (historyFirst ? openExcerpt() : openHistory())
                try check(first.0.isVisible, "Second tool hid the first")
                let count = [first.0, second.0].compactMap(\.contentView).flatMap(views).filter {
                    $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count
                let closeStart = ContinuousClock.now, bytesBeforeClose = heap()
                second.0.close()
                let dispatched = closeStart.duration(to: .now)
                try await Task.sleep(for: .milliseconds(120))
                let returned = first.0.isKeyWindow && first.0.firstResponder === first.1
                orders.append(["first": first.0.title, "second": second.0.title,
                               "afterClosingSecond": app.keyWindow?.title ?? "",
                               "restoredFirstResponder": returned, "visibleControls": count,
                               "closeDispatchMS": Double(dispatched.components.seconds) * 1000 +
                                   Double(dispatched.components.attoseconds) / 1e15,
                               "closeNetLiveBytes": heap() - bytesBeforeClose])
                if candidate { try check(returned, "Sibling did not regain its prior responder") }
                first.0.close()
                try await until("last tool returns to owner") { host.isKeyWindow }
            }
            return ["orders": orders]
        }
        var all: [[[String: Any]]] = []
        for index in 0..<4 {
            let (window, body) = try open(index)
            opened.append((window,body))
            if foreground {
                try await until("excerpt becomes key") { window.isKeyWindow }
                try check(window.firstResponder === window, "Opening captured quote did not start on window")
                if index == 0 {
                    try key(48, "\t", flags: [], window: window)
                    try check(window.firstResponder === body, "Tab did not enter the document")
                    try key(48, "\t", flags: .shift, window: window)
                    try check(window.firstResponder === body, "Shift-Tab left the document")
                    try key(53, "\u{1b}", flags: [], window: window)
                    try check(window.isVisible && window.firstResponder === body, "Esc closed the modeless capture or changed focus")
                }
            }
            let control = try require(window.contentView, "Missing quote surface")
            let scroll = try require(body.enclosingScrollView, "Missing quote viewport")
            let topLeft = NSPoint(x: window.frame.minX,y: window.frame.maxY)
            if index == 1 || index == 2 {
                try await until("native formula resolved") { formulas(body).first?.1.isResolved == true }
            }
            if !candidate && index == 3 {
                try await until("baseline project picture decoded") {
                    guard let storage = body.textStorage, storage.length > 0 else { return false }
                    return (storage.attribute(.attachment,at:0,effectiveRange:nil) as? AIReadingPictureAttachment)?.image != nil
                }
            }
            var sizes: [[String: Any]] = []
            for (width,height) in [(680.0,400.0),(352.0,235.0)] {
                window.setFrame(NSRect(x: topLeft.x,y: topLeft.y-height,width:width,height:height),display:true)
                control.layoutSubtreeIfNeeded()
                let layout = try require(body.layoutManager, "No text layout")
                let container = try require(body.textContainer, "No text container")
                layout.ensureLayout(for: container)
                let glyphs = layout.glyphRange(for: container)
                var rows: [[String: Any]] = []
                layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
                    let baseline = layout.location(forGlyphAt: range.location)
                    rows.append(["start":layout.characterIndexForGlyph(at:range.location),"frame":rect(fragment),
                                 "baseline":fragment.minY + baseline.y + body.textContainerOrigin.y])
                }
                let pictureCount = pictures(body)
                let rootInset = control.convert(scroll.bounds, from: scroll)
                let y = control.isFlipped ? rootInset.minY : control.bounds.height-rootInset.maxY
                let formulas = formulas(body)
                let formulaRows = formulas.map { (range,group) -> [String: Any] in
                    let glyph = layout.glyphIndexForCharacter(at: range.location)
                    let attachment = body.textStorage?.attribute(.attachment,at:range.location,effectiveRange:nil) as? NSTextAttachment
                    let fragment = layout.lineFragmentRect(forGlyphAt: glyph,effectiveRange:nil)
                    let position = layout.location(forGlyphAt: glyph)
                    let bounds = attachment?.bounds ?? .zero
                    // NSLayoutManager reports the attachment glyph at the bottom of
                    // the box, rather than at the adjoining text's baseline.
                    let box = NSRect(x: fragment.minX + position.x + bounds.minX + body.textContainerOrigin.x,
                        y: fragment.minY + position.y - bounds.height + body.textContainerOrigin.y,
                        width: bounds.width, height: bounds.height)
                    return ["source":group.specification.source,"display":group.specification.display,
                            "resolved":group.isResolved,"hasImage":attachment?.image != nil,"box":rect(box),
                            "bounds":rect(bounds),"glyphBaseline":position.y]
                }
                if candidate {
                    try check(abs(window.frame.width-width)<0.01 && abs(window.frame.height-height)<0.01, "Wrong frame size")
                    try check(abs(rootInset.minX-6.5)<0.01 && abs(y-29)<0.01 &&
                              abs(scroll.frame.width-(width-13))<0.01 && abs(scroll.frame.height-(height-35.5))<0.01,
                              "Client is not WPF-sized: \(rootInset)")
                    try check(body.textContainerOrigin == NSPoint(x:5,y:0) && !body.isEditable &&
                              abs(scroll.contentView.bounds.width-(width-13))<0.01, "Wrong read-only viewport gutters")
                    try check(abs(window.frame.minX-topLeft.x)<0.01 && abs(window.frame.maxY-topLeft.y)<0.01, "Resize moved top left")
                    try check(pictureCount==0 && !body.string.contains("另一个") && !body.string.contains("最新"), "Captured quote loaded external or later content")
                    if index==0 { try check(rows.count==(width==680 ? 2 : 4), "Wrong folded text: \(rows)") }
                    if index != 2 {
                        let lines = rows.compactMap { $0["baseline"] as? CGFloat }
                        try check(lines.enumerated().allSatisfy { abs($0.element-(18.5+28.125*CGFloat($0.offset))) < 0.01 },
                                  "Wrong captured text baselines: \(lines)")
                    }
                    if index==1 || index==2 {
                        try check(formulaRows.count==1 && formulaRows[0]["hasImage"] as? Bool==true, "No resolved formula")
                        let measured = formulaRows[0]["box"] as? [CGFloat] ?? []
                        let reference: [CGFloat] = index==1 ? [99,5.5,43.5,15.5] : [5,0,56,39.5]
                        try check(measured.count==4 && zip(measured,reference).allSatisfy { abs($0.0-$0.1) <= 0.25 },
                                  "Captured formula differs from KUMA: \(measured)")
                        try check(!body.string.contains("(1)"), "Literal display unexpectedly drew a number")
                    }
                    if index==3 { try check(body.string=="旧插图蓝方块", "Saved picture text differs") }
                }
                sizes.append(["window":[window.frame.width,window.frame.height],"client":[rootInset.minX,y,rootInset.width,rootInset.height],
                    "clip":rect(scroll.contentView.bounds),"textOrigin":[body.textContainerOrigin.x,body.textContainerOrigin.y],
                    "text":body.string,"rows":rows,"formulas":formulaRows,"pictures":pictureCount,
                    "views":views(control).filter{ !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count,
                    "controls":views(control).filter{ $0 is NSControl && !$0.visibleRect.isEmpty && !$0.isHiddenOrHasHiddenAncestor }.count])
            }
            all.append(sizes)
        }
        var focusResults: [Bool] = []
        if foreground {
            try check(opened.allSatisfy { $0.0.isVisible }, "Windows did not remain independently modeless")
            let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.isEditable }, "No owner composer")
            host.makeKey(); try check(host.makeFirstResponder(composer) && host.isKeyWindow, "Owner cannot take focus with four captures open")
            opened.last?.0.makeKey()
            for index in (0..<opened.count).reversed() {
                opened[index].0.close()
                let expected = index == 0 ? host : opened[index-1].0
                try await until("closing capture returns focus \(index)") { expected.isKeyWindow }
                if index == 1 { try check(expected.firstResponder === opened[0].1, "Previous reader lost its last focus") }
                if index == 0 { try check(expected.firstResponder === composer, "Owner composer focus was not restored") }
                focusResults.append(true)
            }
            pane.applyTheme(dark:false)
            let (direct,lightBody) = try open(0)
            try await until("direct excerpt becomes key") { direct.isKeyWindow }
            let ink = (lightBody.textStorage?.attribute(.foregroundColor,at:0,effectiveRange:nil) as? NSColor)?.usingColorSpace(.sRGB)
            if let ink {
                try check([ink.redComponent,ink.greenComponent,ink.blueComponent].map { Int(($0*255).rounded()) } == [31,35,40],
                          "Light caption and formula should use the same WPF ink")
            } else { throw Failure(errorDescription:"No highlight-free light text color") }
            let link = host.firstResponder
            let commands = AppDelegate(window: host)
            let close = NSMenuItem(title:"关闭当前标签", action:NSSelectorFromString("closeTab"),keyEquivalent:"w")
            close.target = commands
            let menu = NSMenu()
            menu.addItem(close)
            try check(commands.validateMenuItem(close) && close.title=="关闭窗口", "Close shortcut is not enabled for the excerpt")
            let cmdW = try require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:direct.windowNumber,context:nil,
                characters:"w",charactersIgnoringModifiers:"w",isARepeat:false,keyCode:13),"Missing ⌘W")
            let sent = withExtendedLifetime(commands) { menu.performKeyEquivalent(with:cmdW) }
            try check(sent, "⌘W did not dispatch to the window command")
            try await until("direct close returns owner focus (excerpt visible: \(direct.isVisible))") { host.isKeyWindow }
            withExtendedLifetime(commands) {}
            try check(host.firstResponder === link && link is AIProjectSourceLinkFocus, "Direct close did not return to source link")
            focusResults.append(true)
        }
        // Retain any deferred AppKit layout and scroll reflection in the sample.
        try await Task.sleep(for:.milliseconds(115))
        let elapsed = ready.duration(to:.now).components
        let bytes = heap()-heapBefore
        if candidate && !foreground, let window = opened.last?.0 {
            window.performClose(nil)
            try check(!window.isVisible && host.childWindows?.count == 3, "Closing the custom caption affected the wrong window")
        }
        if foreground {
            var request=BridgeRequest("aiMathAssets")
            request.mathSpecs=[.init(source:"x+1",display:false),.init(source:#"\frac{a}{b}=2"#,display:true)]
            let rendered: [AIMathResult] = try await Bridge.required(request)
            try check(rendered.count==2 && rendered.allSatisfy { $0.asset?.hasPrefix("<svg ")==true && $0.error==nil },
                      "Formula engine did not return SVG")
        }
        return ["layouts":all,"focused":focusResults, "netLiveBytes":bytes,
                "settledMS":Double(elapsed.seconds)*1000+Double(elapsed.attoseconds)/1e15]
    }

    static func formulas(_ body: NSTextView) -> [(NSRange,AIFormulaGroup)] {
        guard let storage=body.textStorage else { return [] }
        var result: [(NSRange,AIFormulaGroup)] = []
        storage.enumerateAttribute(.texeedFormulaGroup,in:NSRange(location:0,length:storage.length)) { value,range,_ in
            if let formula=value as? AIFormulaGroup { result.append((range,formula)) }
        }
        return result
    }

    static func pictures(_ body: NSTextView) -> Int {
        guard let storage=body.textStorage else { return 0 }
        var result=0
        storage.enumerateAttribute(.texeedReadingPicture,in:NSRange(location:0,length:storage.length)) { value,_,_ in
            if value != nil { result+=1 }
        }
        return result
    }

    static func key(_ code:UInt16,_ text:String,flags:NSEvent.ModifierFlags,window:NSWindow) throws {
        window.sendEvent(try require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
            characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code),"Missing native key"))
    }
    static func rect(_ rect:NSRect)->[CGFloat] { [rect.minX,rect.minY,rect.width,rect.height] }
    static func heap()->Int { var data=malloc_statistics_t();malloc_zone_statistics(nil,&data);return Int(data.size_in_use) }
    static func views(_ view:NSView)->[NSView] { [view]+view.subviews.flatMap(views) }
    static func until(_ description:String,_ condition:()->Bool) async throws {
        for _ in 0..<500 { if condition() { return }; try await Task.sleep(for:.milliseconds(10)) }
        throw Failure(errorDescription:"Timed out: "+description)
    }
    static func check(_ ok:@autoclosure ()->Bool,_ message:String)throws { if !ok() { throw Failure(errorDescription:message) } }
    static func require<T>(_ value:T?,_ message:String)throws->T {
        guard let value else { throw Failure(errorDescription:message) };return value
    }
}
