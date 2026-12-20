import AppKit
import CoreText

// Keep the off-screen fixture independent of the display's usable height.
private final class FixtureWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor
private struct ColdReaderProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Sample: Codable {
        let cause: String
        let turn: Int
        let character: Int
        let line: String
        let lineY: CGFloat
        let turnY: CGFloat
        let offset: CGFloat
        let height: CGFloat
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        application.run()
        exit(2)
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let path = args[1]
        let store = URL(fileURLWithPath: args[2])
        let report = URL(fileURLWithPath: args[3])
        let mode = args[4]
        let measuringOldBuild = mode == "measure" &&
            ProcessInfo.processInfo.environment["TEXEED_RECORD_COLD_BASELINE"] == "1"
        // The original 1060-point request was capped by the test display; size the
        // fixture explicitly to KUMA's 566.87-DIP reader with current AppKit chrome.
        let narrowFence = mode == "fence-narrow"
        let window = FixtureWindow(contentRect: NSRect(x: -2000, y: -1000, width: narrowFence ? 450 : 876, height: ["motion", "live", "all", "measure"].contains(mode) ? 759 : 727),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        if ["math-multiline","math-selection","wrap","modifiers","carets","mixed","clicks","edges","keys","select","long-select"].contains(mode) { window.makeKeyAndOrderFront(nil) }
        else { window.orderFront(nil) }
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reader")
        let scroll = try require(reader.enclosingScrollView, "scroll view")
        let manager = try require(reader.layoutManager, "TextKit layout manager")
        let container = try require(reader.textContainer, "TextKit text container")
        let storage = try require(reader.textStorage, "TextKit storage")
        let viewport = { scroll.documentVisibleRect }
        // Offscreen windows may remain inactive. Deliver the same press to
        // the reader in that case so window activation cannot consume it.
        func sendPress(_ event: NSEvent) {
            if window.isKeyWindow { window.sendEvent(event) }
            else { reader.mouseDown(with: event) }
        }
        var samples: [Sample] = []
        defer {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(samples).write(to: report)
        }
        let initialHeap = heap()
        let start = ContinuousClock.now
        controller.show(root: path, selecting: "root")
        let fences = narrowFence || mode == "fence-selection" || mode == "fence-clicks" || mode == "fence-keys" || mode == "fence-direction" || mode == "fence-home"
        try await until("conversation loaded") { reader.string.contains(fences ? "合成夹具到此结束" : mode == "select" ? "丁段 fourth" : ["keys","long-select","carets","modifiers","wrap","edges","clicks","mixed","math-lines","math-wrap","math-bold","math-tall","math-selection","math-multiline","code-selection"].contains(mode) ? "阅读段落 200" : "第 11 组怎样读取？") }
        pane.layoutSubtreeIfNeeded()
        reader.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
        let loadMs = milliseconds(since: start)
        try await Task.sleep(for: .milliseconds(220))
        if fences || ["math-wrap", "math-bold", "math-tall","math-selection","math-multiline","code-selection"].contains(mode) {
            scroll.contentView.scroll(to:.zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(850))
            let multiline = mode == "math-multiline"
            let codeSelection = mode == "code-selection"
            if mode == "math-tall" || mode == "math-selection" || multiline || codeSelection {
                try await until("inline math rendered") {
                    var count = 0
                    storage.enumerateAttribute(.texeedFormulaGroup, in:NSRange(location:0,length:storage.length)) { value, _, _ in
                        if let group = value as? AIFormulaGroup, group.isResolved { count += 1 }
                    }
                    return count >= (codeSelection ? 1 : multiline ? 3 : 9)
                }
                try await Task.sleep(for:.milliseconds(160))
            }
            if fences || mode == "math-selection" || multiline || codeSelection {
                window.makeKey()
                window.makeFirstResponder(reader)
                try await until("selection focus") { window.isKeyWindow && window.firstResponder === reader }
                try await Task.sleep(for:.milliseconds(100))
                scroll.contentView.scroll(to:.zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                let text = reader.string as NSString
                var cursor = text.range(of:fences ? "甲段在代码前" : "前文").location
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                var boxes = [[CGFloat]](), copies = [String]()
                var visible = reader.visibleRect
                let bitmap = try require(reader.bitmapImageRepForCachingDisplay(in:visible),"drawing surface")
                let memory = heap(), begin = ContinuousClock.now
                var sync = 0.0
                if mode == "fence-keys" || mode == "fence-direction" || mode == "fence-home" {
                    let python = text.range(of:"def total").location
                    let following = text.range(of:"丙段位于").location
                    let longBlock = text.range(of:"0123456789ABCDEF").location
                    // AppKit retains Markdown layout separators. WPF uses one CRLF per boundary.
                    func relative(_ position: Int) -> Int {
                        if position >= longBlock { return 78 + position - longBlock }
                        if position >= following { return 63 + position - following }
                        return position - python
                    }
                    let cases: [(Int,UInt16,Bool,Int)] = [
                        (23,126,true,2),(23,125,true,2),(35,124,false,4),(37,123,false,4),
                        (35,124,true,3),(41,123,true,3),(61,124,false,2),(0,123,false,2),
                        (36,126,true,1),(36,125,true,1),
                        (23,125,false,4),(43,126,false,3),(35,125,false,2),(36,126,false,1),
                        (16,124,true,2),(21,123,true,2),(61,124,true,2),(0,123,true,2)
                    ]
                    var rows = [[String:Any]]()
                    var trials = cases.map { ($0.0, false, $0.2, Array(repeating:$0.1,count:$0.3)) }
                    if mode == "fence-direction" {
                        trials.removeAll()
                        for offset in [0,4,16,17,21,23,35,36,37,41,43,54,55,56,61] {
                            for upstream in [false,true] {
                                for key: UInt16 in [126,125] { trials.append((offset,upstream,false,[key])) }
                            }
                        }
                        for offset in [17,36,37,55,56] {
                            for delta in [-1,1] {
                                for key: UInt16 in [126,125] {
                                    trials.append((offset+delta,false,false,[delta < 0 ? 124 : 123,key]))
                                }
                            }
                        }
                    }
                    if mode == "fence-home" {
                        trials.removeAll()
                        let long = longBlock - python
                        for offset in [0,16,17,23,35,36,37,43,54,55,56,61] + [0,91,95,96,97,150,160,161,162].map({ long + $0 }) {
                            for key: UInt16 in [115,119] { trials.append((offset,false,false,[key])) }
                        }
                        for offset in [16,35,36,54,55,long+88,long+246] {
                            for key: UInt16 in [115,119] { trials.append((offset,false,false,[124,key])) }
                        }
                        for offset in [0,1,4,15,16,17,18,19,20,21,22,35,36,37,38,41,54,55,56,57,61] + [88,89,90,159,160,161].map({ long + $0 }) {
                            trials.append((offset,false,false,[119,119,115]))
                        }
                        for offset in [0,17,36,37,55] {
                            for key: UInt16 in [126,125] { trials.append((offset,false,false,[119,key])) }
                        }
                    }
                    for (offset, upstream, control, keys) in trials {
                        reader.setSelectedRange(NSRange(location:python+offset,length:0), affinity:upstream ? .upstream : .downstream, stillSelecting:false)
                        for code in keys {
                            let key = String(Unicode.Scalar([115:0xf729,119:0xf72b,123:0xf702,124:0xf703,125:0xf701,126:0xf700][code]!)!)
                            let event = NSEvent.keyEvent(with:.keyDown,location:.zero,
                                modifierFlags:control ? [.shift,.control] : [.shift],
                                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                                context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                            let press = ContinuousClock.now
                            window.sendEvent(event)
                            sync += milliseconds(since:press)
                            try await Task.sleep(for:.milliseconds(30))
                            let selected = reader.selectedRange()
                            let reverse = reader.selectionAffinity == .upstream
                            board.clearContents()
                            let copy = reader.writeSelection(to:board,types:[.string]) ? board.string(forType:.string) ?? "" : ""
                            let start = relative(selected.location), end = relative(NSMaxRange(selected))
                            rows.append(["range":reverse ? [end,start] : [start,end],"copy":copy,
                                         "offset":viewport().minY,"focus":window.firstResponder === reader])
                        }
                    }
                    let elapsed = milliseconds(since:begin), bytes = heap()-memory
                    let controls = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                    let data:[String:Any] = ["trace":rows,"metrics":[sync,elapsed,Double(bytes),Double(controls.count),Double(controls.filter { $0 is NSControl }.count)]]
                    print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
                    return
                }
                if mode == "fence-clicks" {
                    let python = text.range(of:"def total").location
                    let long = text.range(of:"0123456789ABCDEF").location
                    var rows = [[String:Any]]()
                    for (token, delta) in [("total",0),(", b)",0),("    result",1),("result",2),
                                           ("a + b",6),("return",1),("# end",0),("0123456789ABCDEF",91),("beta",0),
                                           ("0123456789ABCDEF",95),("0123456789ABCDEF",96),("0123456789ABCDEF",150),
                                           ("0123456789ABCDEF",162)] {
                        let index = text.range(of:token).location + delta
                        let start = index >= long ? long : python
                        let glyph = manager.glyphIndexForCharacter(at:index)
                        let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                        let ink = manager.location(forGlyphAt:glyph)
                        let point = NSPoint(x:reader.textContainerOrigin.x+line.minX+ink.x+(token == "a + b" ? 1 : 2.05),
                                            y:reader.textContainerOrigin.y+line.minY+ink.y-4)
                        try check(visible.contains(point),"offscreen fence click")
                        for count in [2,3] {
                            func mouse(_ type:NSEvent.EventType) -> NSEvent {
                                NSEvent.mouseEvent(with:type,location:reader.convert(point,to:nil),modifierFlags:[],
                                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                                    context:nil,eventNumber:1,clickCount:count,pressure:1)!
                            }
                            let press = ContinuousClock.now
                            NSApp.postEvent(mouse(.leftMouseUp),atStart:true)
                            sendPress(mouse(.leftMouseDown))
                            sync += milliseconds(since:press)
                            try await Task.sleep(for:.milliseconds(30))
                            let selected = reader.selectedRange()
                            board.clearContents()
                            let copy = reader.writeSelection(to:board,types:[.string]) ? board.string(forType:.string) ?? "" : ""
                            rows.append(["range":[selected.location-start,NSMaxRange(selected)-start],"copy":copy,
                                         "offset":viewport().minY,"focus":window.firstResponder === reader])
                        }
                    }
                    let elapsed = milliseconds(since:begin), bytes = heap()-memory
                    let controls = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                    let data:[String:Any] = ["trace":rows,"metrics":[sync,elapsed,Double(bytes),Double(controls.count),Double(controls.filter { $0 is NSControl }.count)]]
                    print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
                    return
                }
                var fragments = [[[CGFloat]]]()
                for n in 1...((multiline || fences) ? 1 : 8) {
                    let row = text.lineRange(for:NSRange(location:cursor,length:1))
                    let whole = NSRange(location:cursor,length:row.length-1)
                    var samples = [whole]
                    if codeSelection {
                        if n == 8 {
                            for token in ["foo_bar.txt","main.tex","a+b"] {
                                let body = text.range(of:token)
                                try check(body.location != NSNotFound,"missing inline code")
                                samples.append(body)
                                if token != "a+b" { samples.append(NSRange(location:NSMaxRange(body)+1,length:2)) }
                            }
                            let start = text.range(of:"前文").location+2
                            samples.append(NSRange(location:start,length:cursor+3-start))
                        }
                    } else if (2...5).contains(n) {
                        samples.append(NSRange(location:cursor+1,length:2))
                        samples.append(NSRange(location:cursor,length:1))
                    }
                    if multiline {
                        let second = text.range(of:"乙乙").location
                        let third = text.range(of:"\u{fffc}后文",options:[],range:NSRange(location:second,length:text.length-second)).location
                        let fourth = text.range(of:"阅读段落 004").location
                        samples = [(second,second+121),(second+38,second+89),(second+50,second+89),
                                   (second+38,second+51),(cursor+2,third+2),(second+84,fourth+3)]
                            .map { NSRange(location:$0.0,length:$0.1-$0.0) }
                    }
                    if fences {
                        let block = text.range(of:"def total")
                        let indent = text.range(of:"    result")
                        let empty = NSMaxRange(text.range(of:"a + b\n"))
                        let start = text.range(of:"乙段在短").location+2
                        let end = NSMaxRange(text.range(of:"丙段"))
                        samples = [
                            NSRange(location:block.location,length:NSMaxRange(text.range(of:"# end"))-block.location),
                            NSRange(location:indent.location+4,length:NSMaxRange(text.range(of:"return"))-indent.location-4),
                            NSRange(location:indent.location,length:4),NSRange(location:empty,length:1),
                            NSRange(location:start,length:end-start),text.range(of:"\\frac{1}{2}+x"),
                            text.range(of:String(repeating:"0123456789ABCDEF",count:10))
                        ]
                        try check(samples.allSatisfy { $0.location != NSNotFound && $0.length > 0 },"fence samples")
                    }
                    for selection in samples {
                        let offset: CGFloat = narrowFence && selection.length == 160 ? 160 : 0
                        if offset > 0 {
                            scroll.contentView.scroll(to:NSPoint(x:0,y:offset))
                            scroll.reflectScrolledClipView(scroll.contentView)
                            try await Task.sleep(for:.milliseconds(100))
                            visible = reader.visibleRect
                        }
                        let press = ContinuousClock.now
                        reader.setSelectedRange(selection)
                        ProbeSelection.last = nil
                        ProbeSelection.papers.removeAll(keepingCapacity:true)
                        reader.cacheDisplay(in:visible,to:bitmap)
                        sync += milliseconds(since:press)
                        let box = ProbeSelection.last?.boundingBoxOfPath ?? .null
                        if fences || multiline || codeSelection { fragments.append(ProbeSelection.rectangles()) }
                        try check(!box.isNull,"no selection path, paragraph \(n), key=\(window.isKeyWindow)")
                        try check(abs(viewport().minY-offset) < 0.01, "selection scrolled")
                        boxes.append([box.minX,box.minY,box.width,box.height])
                        board.clearContents()
                        copies.append(reader.writeSelection(to:board,types:[.string]) ? board.string(forType:.string) ?? "" : "")
                        try await Task.sleep(for:.milliseconds(30))
                    }
                    cursor = NSMaxRange(row)+1
                }
                let elapsed = milliseconds(since:begin), bytes = heap()-memory
                if multiline && ProcessInfo.processInfo.environment["TEXEED_KEY_METRICS"] != "1" {
                    let second = text.range(of:"乙乙").location
                    func spot(_ offset: Int) -> NSPoint {
                        let glyph = manager.glyphIndexForCharacter(at:second+offset)
                        let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                        return NSPoint(x:reader.textContainerOrigin.x+line.minX+manager.location(forGlyphAt:glyph).x+1,
                                       y:reader.textContainerOrigin.y+line.midY)
                    }
                    func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
                        NSEvent.mouseEvent(with:type, location:reader.convert(p,to:nil), modifierFlags:[],
                                           timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                                           context:nil,eventNumber:1,clickCount:1,pressure:1)!
                    }
                    for reverse in [false,true] {
                        reader.setSelectedRange(NSRange(location:0,length:0))
                        let a = spot(reverse ? 89 : 38), b = spot(reverse ? 38 : 89)
                        NSApp.postEvent(event(.leftMouseUp,b),atStart:true)
                        for step in (1...8).reversed() {
                            let t = CGFloat(step)/8
                            NSApp.postEvent(event(.leftMouseDragged, NSPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)),atStart:true)
                        }
                        sendPress(event(.leftMouseDown,a))
                        try await Task.sleep(for:.milliseconds(100))
                        try check(reader.selectedRange() == NSRange(location:second+38,length:51),"drag range")
                        ProbeSelection.last = nil
                        reader.cacheDisplay(in:visible,to:bitmap)
                        try check(ProbeSelection.rectangles() == fragments[1], "drag geometry")
                    }
                }
                let controls = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                let data:[String:Any] = ["papers":ProbeSelection.papers,"fragments":fragments,"boxes":boxes,"copies":copies,"metrics":[sync,elapsed,Double(bytes),Double(controls.count),Double(controls.filter { $0 is NSControl }.count)]]
                print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
                return
            }
            let elapsed = milliseconds(since:start), bytes = heap()-initialHeap
            let text = reader.string as NSString
            var startIndex = text.range(of:"前文").location
            var lines = [[CGFloat]]()
            var formulas = [[CGFloat]]()
            for paragraph in 1...9 {
                try check(startIndex < text.length, "missing math paragraph")
                let row = text.lineRange(for:NSRange(location:startIndex,length:1))
                let glyphs = manager.glyphRange(forCharacterRange:row,actualCharacterRange:nil)
                manager.enumerateLineFragments(forGlyphRange:glyphs) { rect, _, _, glyphs, _ in
                    let location = manager.location(forGlyphAt:glyphs.location)
                    let offset = manager.characterIndexForGlyph(at:glyphs.location) - row.location
                    lines.append([CGFloat(paragraph), CGFloat(offset),
                                  reader.textContainerOrigin.x + rect.minX + location.x,
                                  reader.textContainerOrigin.y + rect.minY + location.y, rect.height])
                }
                storage.enumerateAttribute(.attachment, in:row) { value, range, _ in
                    guard let box = value as? NSTextAttachment else { return }
                    let glyph = manager.glyphIndexForCharacter(at:range.location)
                    let rect = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                    let point = manager.location(forGlyphAt:glyph)
                    formulas.append([reader.textContainerOrigin.x + rect.minX + point.x,
                                     reader.textContainerOrigin.y + rect.minY + point.y - box.bounds.height,
                                     box.bounds.width,box.bounds.height])
                }
                startIndex = NSMaxRange(row) + 1
            }
            let visible = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let data:[String:Any] = ["lines":lines,"formulas":formulas,"metrics":[loadMs,elapsed,Double(bytes),Double(visible.count),Double(visible.filter { $0 is NSControl }.count)]]
            print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
            return
        }
        if mode == "math-lines" {
            let memory = heap(), begin = ContinuousClock.now
            scroll.contentView.scroll(to:.zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            pane.layoutSubtreeIfNeeded()
            let sync = milliseconds(since:begin)
            try await Task.sleep(for:.milliseconds(850))
            let elapsed = milliseconds(since:begin), bytes = heap()-memory
            var baselines = [CGFloat]()
            let text = reader.string as NSString
            var i = text.range(of:"前粗体后").location
            while i < text.length {
                let glyph = manager.glyphIndexForCharacter(at:i)
                let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                baselines.append(line.minY + manager.location(forGlyphAt:glyph).y + reader.textContainerOrigin.y)
                if text.character(at:i) == 0x9605 { break }
                i = NSMaxRange(text.lineRange(for:NSRange(location:i,length:1))) + 1
            }
            let visible = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let data:[String:Any] = ["baselines":baselines,"metrics":[sync,elapsed,Double(bytes),Double(visible.count),Double(visible.filter { $0 is NSControl }.count)]]
            print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
            return
        }
        if mode == "select" || mode == "long-select" {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let long = mode == "long-select"
            let targets = long ? ["阅读段落 027"] : ["第一问", "甲段", "第二问", "丙段"]
            var rows = [[String:Any]]()
            var sync = 0.0, elapsed = 0.0
            var allocation = 0
            for target in targets {
                let index = (reader.string as NSString).range(of:target).location
                try check(index != NSNotFound, "missing target")
                let rect = manager.lineFragmentUsedRect(forGlyphAt:manager.glyphIndexForCharacter(at:index), effectiveRange:nil)
                scroll.contentView.scroll(to:NSPoint(x:0,y:long ? 1000 : 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for:.milliseconds(80))
                let origin = reader.textContainerOrigin
                let point = NSPoint(x:68,y:rect.midY+origin.y)
                try check(viewport().contains(point), "click offscreen")
                func mouse(_ type:NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with:type,location:reader.convert(point,to:nil),modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                        context:nil,eventNumber:1,clickCount:1,pressure:1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp),atStart:true)
                sendPress(mouse(.leftMouseDown))
                try await Task.sleep(for:.milliseconds(80))
                try check(window.firstResponder === reader,"click failed")
                let actions = long ? ["ctrl","ctrl","page","escape","menu","up","down","left","right",
                    "pageUp","home","end","ctrlHome","ctrlEnd","space","shiftSpace","partial"] : ["ctrl","ctrl","menu"]
                let codes: [String:(UInt16,Int)] = ["up":(126,0xf700), "down":(125,0xf701),
                    "left":(123,0xf702),"right":(124,0xf703),"page":(121,0xf72d),"pageUp":(116,0xf72c),
                    "partial":(116,0xf72c),"home":(115,0xf729),"end":(119,0xf72b),"ctrlHome":(115,0xf729),
                    "ctrlEnd":(119,0xf72b),"space":(49,32),"shiftSpace":(49,32),"escape":(53,27)]
                let delay = ProcessInfo.processInfo.environment["TEXEED_KEY_METRICS"] == "1" ? 20 : 180
                for (i,action) in actions.enumerated() {
                    if long && i >= 5 {
                        if action == "partial" {
                            let range = (reader.string as NSString).range(of:"读段落 027\n\n阅读段落 ")
                            try check(range.location != NSNotFound, "partial range")
                            reader.setSelectedRange(range, affinity:.downstream, stillSelecting:false)
                        }
                        scroll.contentView.scroll(to:NSPoint(x:0,y:action == "partial" ? 3000 : 1000))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                    let (code,scalar) = codes[action] ?? (0,97)
                    let key = String(Unicode.Scalar(scalar)!)
                    let flags: NSEvent.ModifierFlags = action.hasPrefix("ctrl") ? .control : action == "shiftSpace" ? .shift : []
                    let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                        characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                    let before = heap(), start = ContinuousClock.now
                    if action == "menu" { reader.selectAll(nil) }
                    else { window.sendEvent(event) }
                    sync += milliseconds(since:start)
                    try await Task.sleep(for:.milliseconds(delay))
                    elapsed += milliseconds(since:start)
                    allocation += heap()-before
                    let range = reader.selectedRange()
                    board.clearContents()
                    let copied = reader.writeSelection(to:board,types:[.string]) ? board.string(forType:.string) ?? "" : ""
                    rows.append(["target":target,"action":action,"location":range.location,"length":range.length,
                        "text":copied,"offset":viewport().minY,"lineY":rect.minY+origin.y-viewport().minY,
                        "focus":window.firstResponder === reader])
                }
            }
            let visible = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let data: [String:Any] = ["trace":rows,"metrics":[sync,elapsed,Double(allocation),Double(visible.count),Double(visible.filter { $0 is NSControl }.count)]]
            print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
            return
        }
        if ["carets","modifiers","wrap","edges","clicks","mixed"].contains(mode) {
            let slow = ProcessInfo.processInfo.environment["TEXEED_KEY_METRICS"] != "1"
            func scrollTo(_ y: CGFloat) {
                scroll.contentView.scroll(to:NSPoint(x:0,y:y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            func point(_ target: String, after n: Int, fraction: CGFloat = 0.25) throws -> NSPoint {
                let index = (reader.string as NSString).range(of:target).location
                try check(index != NSNotFound, "missing target")
                let glyphs = manager.glyphRange(forCharacterRange:NSRange(location:index+n,length:1),actualCharacterRange:nil)
                let box = manager.boundingRect(forGlyphRange:glyphs,in:container)
                let origin = reader.textContainerOrigin
                return NSPoint(x:box.minX+origin.x+(["clicks","mixed"].contains(mode) ? box.width*fraction : 1),y:box.midY+origin.y)
            }
            func mouse(_ type:NSEvent.EventType,_ point:NSPoint, _ count:Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with:type,location:reader.convert(point,to:nil),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:count,pressure:1)!
            }
            var trace = [[String:Any]]()
            let marker = mode == "mixed" ? "前粗体后" : mode == "wrap" ? "甲乙丙丁" : mode == "clicks" ? "阅读段落 Alpha" : "阅读段落 027"
            let first = try point(marker,after:mode == "wrap" ? 7 : 1)
            let last = try point(mode == "mixed" ? "Hello bold" : mode == "wrap" ? "壹贰叁" : mode == "clicks" ? "下一段 Gamma" : "阅读段落 028",after:mode == "clicks" ? 4 : 5)
            let question = try point("核对阅读",after:1)
            let focus = { window.firstResponder === reader ? "text" : window.firstResponder === scroll ? "viewport" : "other" }
            var sync = 0.0, elapsed = 0.0, bytes = 0
            func observe(_ name:String) throws {
                // Read the current glyph position after each delayed layout pass.
                let line = try point(marker,after:1)
                let range = reader.selectedRange()
                let raw = storage.mutableString.substring(with:range)
                if mode == "mixed" {
                    trace.append(["copy":reader.formattedSelectionForClipboard() ?? raw])
                }
                if mode == "wrap", let copied = reader.formattedSelectionForClipboard() {
                    trace.append(["copy":copied])
                }
                trace.append(["step":name,"range":[range.location,range.length],"text":raw,
                              "focus":focus(),"affinity":reader.selectionAffinity.rawValue,
                              "offset":viewport().minY,"line27":line.y-viewport().minY])
            }
            func press(_ name:String, _ start:NSPoint, _ end:NSPoint? = nil, count:Int = 1, steps:Int = 1) async throws {
                reader.setSelectedRange(NSRange(location:0,length:0))
                scrollTo(start.y > 500 ? 1000 : 0)
                try await Task.sleep(for:.milliseconds(85))
                try check(viewport().contains(start),"click offscreen")
                let memory = heap(), t = ContinuousClock.now
                for click in 1...count {
                    let drag = click == count ? end : nil
                    NSApp.postEvent(mouse(.leftMouseUp,drag ?? start,click),atStart:true)
                    if let drag {
                        for step in (1...steps).reversed() {
                            let f = CGFloat(step)/CGFloat(steps)
                            let spot = NSPoint(x:start.x+(drag.x-start.x)*f, y:start.y+(drag.y-start.y)*f)
                            NSApp.postEvent(mouse(.leftMouseDragged,spot,click),atStart:true)
                        }
                    }
                    sendPress(mouse(.leftMouseDown,start,click))
                }
                sync += milliseconds(since:t)
                try await Task.sleep(for:.milliseconds(85))
                elapsed += milliseconds(since:t)
                bytes += heap()-memory
                try observe(name)
            }
            func key(_ name:String,_ code:UInt16,_ scalar:Int, from y:CGFloat? = nil, control:Bool = false, shift:Bool = false) async throws {
                if let y { scrollTo(y) }
                let key = String(Unicode.Scalar(scalar)!)
                var flags:NSEvent.ModifierFlags = control ? .control : []
                if shift { flags.insert(.shift) }
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                let memory = heap(), start = ContinuousClock.now
                window.sendEvent(event)
                sync += milliseconds(since:start)
                try await Task.sleep(for:.milliseconds(slow ? 220 : 30))
                elapsed += milliseconds(since:start)
                bytes += heap()-memory
                try observe(name)
            }
            var positions = [[Any]]()
            if mode == "mixed" {
                scrollTo(1000)
                try await Task.sleep(for:.milliseconds(850))
                let text = reader.string as NSString
                let start = text.range(of:marker).location
                let end = text.range(of:"阅读段落 031").location
                try check(end != NSNotFound && start < end, "mixed geometry")
                for index in start...end {
                    let glyph = manager.glyphIndexForCharacter(at:index)
                    let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                    let pos = manager.location(forGlyphAt:glyph)
                    let top = line.minY + reader.textContainerOrigin.y - viewport().minY
                    positions.append([text.substring(with:NSRange(location:index,length:1)),
                                      reader.textContainerOrigin.x + line.minX + pos.x, top, line.height, top + pos.y])
                }
                let math = try point("测",after:1,fraction:0.5)
                try check(reader.formulaRange(at:math) != nil,"formula hit")
                for n in [0,1,2,3,7,8,9,12,14,17] {
                    let spot = try n < 4 ? point(marker,after:n) : n == 17 ? point("测",after:0)
                        : point("foo_bar.txt",after:n-5)
                    try await press("first-\(n)",spot,count:2)
                }
                try await press("math",math,count:2)
                try await press("after",point("试 end",after:0),count:2)
                try await press("end",point("试 end",after:3),count:2)
                try await press("boldParagraph",first,count:3)
                try await press("mathParagraph",math,count:3)
                for n in [7,16,17,18] {
                    let spot = try n == 7 ? point("Hello bold",after:n) : point("a+b",after:n-16)
                    try await press("second-\(n)",spot,count:2)
                }
                try await press("codeParagraph",point("a+b",after:1),count:3)
                try await press("leading",point("后文",after:0),count:3)
                try await press("trailing",point("前文",after:0),count:3)
                for (side,fraction) in [("left",CGFloat(0.25)),("right",CGFloat(0.75))] {
                    for n in [4,5,17,18] {
                        try await press("\(side)-\(n)",point(marker,after:n,fraction:fraction),count:2)
                    }
                    let spot = try point("测",after:1,fraction:fraction)
                    try await press("\(side)-single",spot)
                    try await press("\(side)-double",spot,count:2)
                }
            } else if mode == "clicks" {
                for n in [1,3,4,7,13,15,16,18,21,23,26,27,28] {
                    try await press("double-\(n)",point(marker,after:n),count:2)
                }
                let alpha = try point(marker,after:7)
                try await press("gamma",last,count:2)
                try await press("paragraph",alpha,count:3)
                try await press("next",last,count:3)
                try await press("question",question,count:2)
                try await press("wholeQuestion",question,count:3)
                for n in 1...3 {
                    try await press("forward-\(n)",alpha,last,count:n)
                    try await press("reverse-\(n)",last,alpha,count:n)
                }
                for n in [1,3] {
                    try await press("right-\(n)",point(marker,after:n,fraction:0.75),count:2)
                }
                for (a,b) in [(7,9),(7,13),(7,14),(7,37),(13,7),(13,5),(37,7),(7,35),(35,7)] {
                    try await press("drag-\(a)-\(b)",point(marker,after:a),point(marker,after:b),steps:8)
                }
            } else if mode == "edges" {
                let keys: [(String,UInt16,Int)] = [
                    ("home",115,0xf729), ("end",119,0xf72b), ("pageUp",116,0xf72c), ("pageDown",121,0xf72d)
                ]
                // Compare short per-event heap samples with the settled heap of
                // the same window. Keep only one round of text in the trace.
                let repeats = ProcessInfo.processInfo.environment["TEXEED_EDGE_HEAP"] == "1" ? 4 : 1
                for iteration in 0..<repeats {
                    trace.removeAll(keepingCapacity:true)
                    let before = heap(), measured = bytes
                    var deltas = [Int]()
                    for name in ["caret","reverse","question","forward"] {
                        for control in [false,true] {
                            for (label,code,scalar) in keys {
                                if name == "reverse" { try await press(name,last,first) }
                                else if name == "forward" { try await press(name,first,last) }
                                else { try await press(name,name == "caret" ? first : question) }
                                let previous = bytes
                                try await key((control ? "ctrl-" : "") + label,code,scalar,control:control,shift:true)
                                if repeats > 1 { deltas.append(bytes - previous) }
                            }
                        }
                    }
                    if repeats > 1 {
                        try await Task.sleep(for:.milliseconds(300))
                        let values = [iteration,before,heap(),bytes-measured] + deltas
                        fputs("EDGE_HEAP " + values.map(String.init).joined(separator:",") + "\n",stderr)
                    }
                }
            } else if mode == "wrap" {
                try await press("start",first)
                for _ in 0..<5 { try await key("down",125,0xf701,shift:true) }
                for _ in 0..<5 { try await key("up",126,0xf700,shift:true) }
                try await press("reset",first)
                try await key("down",125,0xf701,shift:true)
                try await key("left",123,0xf702,shift:true)
                try await key("down",125,0xf701,shift:true)
                try await press("formula",point("前",after:0))
                for _ in 0..<3 { try await key("right",124,0xf703,shift:true) }
                for _ in 0..<3 { try await key("left",123,0xf702,shift:true) }
            } else if mode == "modifiers" {
                let keys: [(String,UInt16,Int,Bool,Bool)] = [
                    ("shiftRight",124,0xf703,false,true), ("shiftDown",125,0xf701,false,true),
                    ("ctrlRight",124,0xf703,true,false), ("ctrlDown",125,0xf701,true,false),
                    ("ctrlShiftRight",124,0xf703,true,true), ("left",123,0xf702,false,false),
                    ("right",124,0xf703,false,false), ("home",115,0xf729,false,false), ("end",119,0xf72b,false,false)
                ]
                for drag in [false,true] {
                    for (name,code,scalar,control,shift) in keys {
                        try await press(drag ? "forward" : "caret",first,drag ? last : nil)
                        try await key(name,code,scalar,control:control,shift:shift)
                    }
                }
                for (name,code,scalar) in [("left",123,0xf702),("right",124,0xf703),("up",126,0xf700),("down",125,0xf701)] {
                    for (control,shift) in [(false,true),(true,false),(true,true)] {
                        try await press("reverse",last,first)
                        try await key((control ? "ctrl-" : "") + (shift ? "shift-" : "") + name,
                                      UInt16(code),scalar,control:control,shift:shift)
                    }
                }
                try await press("first",first)
                for _ in 0..<7 { try await key("extendRight",124,0xf703,control:true,shift:true) }
                try await press("last",last)
                for _ in 0..<6 { try await key("extendLeft",123,0xf702,control:true,shift:true) }
            } else {
                for reverse in [true,false] {
                    try await press(reverse ? "reverse" : "forward",reverse ? last : first,reverse ? first : last)
                    try await key("pageDown",121,0xf72d,from:3000)
                    try await key("up",126,0xf700,from:0)
                }
                try await press("caret",first)
                try await key("pageUp",116,0xf72c,from:3000)
                try await key("down",125,0xf701,from:0)
                try await press("question",question)
                try await key("down",125,0xf701)
                try await key("pageDown",121,0xf72d)
                try await key("end",119,0xf72b)
                try await key("ctrlEnd",119,0xf72b,control:true)
                try await key("pageUp",116,0xf72c,from:1000)
                for x: CGFloat in [4,25] {
                    try await press("gutter",NSPoint(x:x,y:question.y))
                    try await key("pageDown",121,0xf72d)
                }
            }
            let visible = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let data:[String:Any] = ["positions":positions,"trace":trace,"metrics":[sync,elapsed,Double(bytes),Double(visible.count),Double(visible.filter { $0 is NSControl }.count)]]
            print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
            return
        }
        if mode == "keys" {
            let rows = try (1...200).map { n -> NSRect in
                let index = (reader.string as NSString).range(of: String(format: "阅读段落 %03d", n)).location
                try check(index != NSNotFound, "missing row")
                var rect = manager.lineFragmentUsedRect(forGlyphAt: manager.glyphIndexForCharacter(at: index), effectiveRange: nil)
                rect.origin.x += reader.textContainerOrigin.x
                rect.origin.y += reader.textContainerOrigin.y
                return rect
            }
            func click(_ y: CGFloat, x: CGFloat? = nil) async throws {
                scroll.contentView.scroll(to: NSPoint(x:0,y:y))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for:.milliseconds(150))
                let row = try require(rows.first { $0.minY >= viewport().minY + (y == 0 ? 0 : 40) }, "visible row")
                let p = reader.convert(NSPoint(x:x ?? (row.minX + 17), y:row.midY), to:nil)
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart:true)
                sendPress(mouse(.leftMouseDown))
                try await Task.sleep(for:.milliseconds(90))
                if x == nil { try check(window.firstResponder === reader, "reading focus") }
            }
            var timings = [Double]()
            var trace = [[String:Any]]()
            func record(_ name: String) throws {
                let clip = viewport()
                let index = try require(rows.firstIndex { $0.maxY > clip.minY }, "visible")
                let range = reader.selectedRange()
                trace.append(["key":name,"offset":clip.minY,"row":index+1,"y":rows[index].minY-clip.minY,
                              "selection":[range.location,range.length],"focus":window.firstResponder === reader ? "text" : window.firstResponder === scroll ? "viewport" : "other"])
            }
            try await click(0)
            try record("start")
            let before = heap()
            var elapsed = 0.0
            let sequence = [125,125,126,121,121,116,49,49,119,115,119,115]
            let codes = sequence + [115,119] + sequence + [121,121]
            for (i,code) in codes.enumerated() {
                if i == 14 { try await click(1000, x:4); try record("left") }
                if i == 26 { try await click(1000, x:700); try record("right") }
                if i == 27 { try await click(1000, x:25); try record("gutter") }
                let step = i >= 14 ? i-14 : i
                if i == 12 { try await click(1000); try record("middle") }
                let scalar = [125:0xf701,126:0xf700,121:0xf72d,116:0xf72c,49:32,119:0xf72b,115:0xf729][code]!
                let key = String(Unicode.Scalar(scalar)!)
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,
                    modifierFlags:step == 7 ? .shift : (step == 10 || step == 11 ? .control : []),
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:UInt16(code))!
                let t = ContinuousClock.now
                window.sendEvent(event)
                timings.append(milliseconds(since:t))
                try await Task.sleep(for:.milliseconds(ProcessInfo.processInfo.environment["TEXEED_KEY_METRICS"] == "1" ? 20 : 200))
                elapsed += milliseconds(since:t)
                try record(String(code))
            }
            reader.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
            try await Task.sleep(for:.milliseconds(350))
            try record("tail")
            var tail = [[CGFloat]]()
            var index = manager.glyphIndexForCharacter(at: (reader.string as NSString).range(of:"阅读段落 199").location)
            while index < manager.numberOfGlyphs {
                var span = NSRange()
                let line = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &span)
                tail.append([line.minY + reader.textContainerOrigin.y - viewport().minY, line.height])
                index = NSMaxRange(span)
            }
            let delta = heap()-before
            let visible = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let data: [String:Any] = ["tail":tail,"extra":manager.extraLineFragmentRect.height,"trace":trace,"height":viewport().height,"document":reader.bounds.height,
                "metrics":[timings.reduce(0,+),elapsed,Double(delta),Double(visible.count),Double(visible.filter { $0 is NSControl }.count)]]
            print(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self))
            return
        }
        if mode == "geometry" {
            var runs: [[String: Any]] = []
            for width: CGFloat in [970, 876, 860, 520, 970] {
                pane.setFrameSize(NSSize(width: width, height: pane.bounds.height))
                pane.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(145))
                let clip = scroll.contentView
                clip.scroll(to: .zero)
                scroll.reflectScrolledClipView(clip)
                let source = storage.string as NSString
                let target = source.range(of: "先读取本组样本中的数据")
                try check(target.location != NSNotFound, "missing common WPF paragraph")
                let paragraphRange = source.paragraphRange(for: target)
                let glyphs = manager.glyphRange(forCharacterRange: paragraphRange, actualCharacterRange: nil)
                let style = try require(storage.attribute(.paragraphStyle, at: target.location, effectiveRange: nil) as? NSParagraphStyle,
                                        "missing paragraph style")
                let origin = reader.textContainerOrigin
                let font = try require(storage.attribute(.font, at: target.location, effectiveRange: nil) as? NSFont,
                                       "missing actual paragraph font")
                var lines: [[String: Any]] = []
                manager.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, glyphRange, _ in
                    let chars = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                    let raw = source.substring(with: chars)
                    let value = raw.trimmingCharacters(in: .newlines)
                    guard !value.isEmpty else { return }
                    let length = (value as NSString).length
                    func mark(at character: Int) -> [[CGFloat]] {
                        let location = NSRange(location: character, length: 1)
                        let target = manager.glyphRange(forCharacterRange: location, actualCharacterRange: nil)
                        let cell = reader.convert(manager.boundingRect(forGlyphRange: target, in: container)
                            .offsetBy(dx: origin.x, dy: origin.y), to: pane)
                        let line = CTLineCreateWithAttributedString(storage.attributedSubstring(from: location))
                        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                        return [[cell.minX, cell.maxX], [cell.minX + ink.minX, cell.minX + ink.maxX]]
                    }
                    lines.append(["text": value, "count": length, "fragmentY": frame.minY + origin.y,
                                  "first": mark(at: chars.location), "last": mark(at: chars.location + length - 1)])
                }
                let clipBox = clip.convert(clip.bounds, to: pane)
                let lineWidth = container.containerSize.width - style.headIndent + style.tailIndent
                let expectedFirstLine: [CGFloat: Int] = [520: 22, 860: 41, 876: 42, 970: 47]
                try check(abs(pane.bounds.width - width) < 0.5 && abs(clipBox.minX - 8) < 0.5 &&
                          abs(clipBox.width - (width - 22)) < 0.5 && abs(lineWidth - (width - 113)) < 0.5 &&
                          lines.first?["count"] as? Int == expectedFirstLine[width],
                          "common WPF paragraph or reading frame differs at \(width): \(clipBox), \(lineWidth), \(lines)")
                runs.append(["paneWidth": pane.bounds.width, "clip": [clipBox.minX, clipBox.width],
                             "lineWidth": lineWidth,
                             "fontName": font.fontName, "pointSize": font.pointSize, "lines": lines])
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: runs, options: [.sortedKeys]), as: UTF8.self))
            return
        }

        let text = storage.string as NSString
        let regex = try NSRegularExpression(pattern: #"(?m)^\[(\d+)\]"#)
        let matches = regex.matches(in: storage.string, range: NSRange(location: 0, length: storage.length))
        let markers: [(Int, Int)] = matches.compactMap { match in
            Int(text.substring(with: match.range(at: 1))).map { ($0, match.range.location) }
        }
        try check(markers.map(\.0) == Array(1...11), "expected native turn badges, got \(markers.map(\.0))")
        func firstFormula() -> AIFormulaGroup? {
            var first: AIFormulaGroup?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
                first = value as? AIFormulaGroup
                if first != nil { stop.pointee = true }
            }
            return first
        }
        try check(firstFormula()?.isResolved == false, "cold long first turn formula already resolved or missing")
        if ProcessInfo.processInfo.environment["TEXEED_TEST_COLD_PRACTICE"] == "1" {
            let buttons = views(scroll).compactMap { $0 as? NSButton }.map(\.title)
            try check(buttons.contains("记录距离") && buttons.contains("记录时间"),
                      "mixed fixture did not mount native practice controls in the late turns")
        }

        func line(at character: Int) -> NSRect {
            let glyph = manager.glyphIndexForCharacter(at: character)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        @discardableResult func sample(_ cause: String) throws -> Sample {
            let visible = viewport()
            let y = visible.midY - reader.textContainerOrigin.y
            let glyph = manager.glyphIndex(for: NSPoint(x: 190, y: y), in: container)
            var glyphs = NSRange()
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
            let lineRange = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let owner = try require(markers.last { $0.1 <= lineRange.location }, "turn at \(lineRange.location)")
            let current = Sample(cause: cause, turn: owner.0, character: lineRange.location,
                                 line: (storage.string as NSString).substring(with: lineRange),
                                 lineY: rect.minY + reader.textContainerOrigin.y - visible.minY,
                                 turnY: line(at: owner.1).minY - visible.minY, offset: visible.minY, height: visible.height)
            samples.append(current)
            return current
        }
        func wheel(_ vertical: Int32, precise: Bool = true) throws {
            let quartz = try require(CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1,
                                             wheel1: vertical, wheel2: 0, wheel3: 0), "wheel event")
            quartz.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
            let native = try require(NSEvent(cgEvent: quartz), "native wheel event")
            scroll.scrollWheel(with: native)
        }
        func bottomGap() -> CGFloat { max(0, reader.bounds.maxY - viewport().maxY) }
        func requireMotion(_ old: Sample, _ new: Sample, upwards: Bool) throws {
            if upwards {
                try check(new.turn <= old.turn && (new.turn < old.turn || new.turnY >= old.turnY - 2),
                          "upward wheel reversed from \(old) to \(new)")
            } else {
                try check(new.turn >= old.turn && (new.turn > old.turn || new.turnY <= old.turnY + 2),
                          "downward wheel reversed from \(old) to \(new)")
            }
        }
        let initial = try sample("cold bottom")
        try check(initial.turn >= 8, "did not start among late turns: \(initial)")
        try check(measuringOldBuild ? abs(viewport().height - 566.71) <= 1 :
                  abs(viewport().width - 854) < 0.005 && abs(viewport().height - 566.71) < 0.005,
                  "Win/Mac reader viewport differs: \(viewport().size)")
        if mode != "live" {
            var previous = initial
            var visited = Set([initial.turn])
            var pulseMs: Double = 0
            let pulseStart = ContinuousClock.now
            let heapBefore = heap()
            let pulseCount = mode == "measure" ? 72 : 230
            var pulses = 0
            for index in 1...pulseCount {
                let dispatch = ContinuousClock.now
                try wheel(48)
                pulseMs += milliseconds(since: dispatch)
                pulses += 1
                let current = try sample("wheel up \(index)")
                try requireMotion(previous, current, upwards: true)
                previous = current
                visited.insert(current.turn)
                try await Task.sleep(for: .milliseconds(1))
                let frame = try sample("frame up \(index)")
                try requireMotion(previous, frame, upwards: true)
                previous = frame
                visited.insert(frame.turn)
                if mode != "measure", frame.turn == 1, frame.line.contains("先读取"), visited.contains(6) { break }
            }
            let stop = previous
            try await until("first formula rendered on approach") { firstFormula()?.isResolved == true }
            try await Task.sleep(for: .milliseconds(360))
            let fixedLineY = line(at: stop.character).minY - viewport().minY
            let settled = try sample("settled after cold upward wheel")
            if !measuringOldBuild {
                try check(abs(fixedLineY - stop.lineY) <= 2,
                          "visible row drifted \(stop.lineY) to \(fixedLineY) pt after release")
            }
            try check(settled.turn == 1 && visited.contains(6) && !visited.isDisjoint(with: [2, 3, 4, 5, 7]),
                      "did not cross long, short, and folded turns: \(visited.sorted())")
            let readerViews = views(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let metrics: [String: Double] = [
                "textWidth": container.containerSize.width,
                "viewportWidth": viewport().width, "viewportHeight": viewport().height,
                "loadedMilliseconds": loadMs, "syncWheelMilliseconds": pulseMs,
                "settledWheelMilliseconds": milliseconds(since: pulseStart), "pulses": Double(pulses),
                "netHeapBytes": Double(heap() - heapBefore), "visibleReaderViews": Double(readerViews.count),
                "visibleReaderControls": Double(readerViews.filter { $0 is NSControl }.count),
                "postReleaseDriftPoints": fixedLineY - stop.lineY
            ]
            print(String(decoding: try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]), as: UTF8.self))
            print("\(measuringOldBuild ? "BASELINE" : "PASS") cold upward motion visited \(visited.sorted()); \(stop.line.trimmingCharacters(in: .whitespacesAndNewlines)) at \(stop.lineY) → \(fixedLineY) pt")
            if mode == "measure" { return }
            previous = settled
            for direction in [-1, 1] {
                let beginning = previous.offset
                for index in 1...10 {
                    try wheel(Int32(48 * direction))
                    let new = try sample("reverse \(direction) \(index)")
                    try requireMotion(previous, new, upwards: direction > 0)
                    try check(abs(new.offset - previous.offset + CGFloat(48 * direction)) <= 0.5,
                              "precise wheel did not complete in this event: \(previous.offset) → \(new.offset)")
                    previous = new
                    try await Task.sleep(for: .milliseconds(2))
                }
                try check((previous.offset - beginning) * CGFloat(direction) < -120,
                          "reversal did not respond with user motion")
            }
            let stopAgain = previous
            for frame in 1...28 {
                try await Task.sleep(for: .milliseconds(17))
                let next = try sample("settling reversal \(frame)")
                try check(abs(line(at: stopAgain.character).minY - next.offset - stopAgain.lineY) <= 2,
                          "reader moved after reversing: \(stopAgain) -> \(next)")
            }
            let afterReversal = try sample("settled after reversal")
            try check(abs(line(at: stopAgain.character).minY - viewport().minY - stopAgain.lineY) <= 2,
                      "reader snapped back after reversing \(stopAgain) -> \(afterReversal)")
            let beforeNotch = viewport().minY
            try wheel(-1, precise: false)
            let afterNotch = try sample("discrete Windows-size notch")
            try check(abs(afterNotch.offset - beforeNotch - 48) <= 0.5, "one wheel notch did not move exactly 48 points")
            _ = pane.textView(reader, clickedOnLink: "texeed-turn:cold-10", at: 0)
            try await until("explicit turn 10 in viewport") {
                guard let marker = markers.first(where: { $0.0 == 10 }) else { return false }
                let box = line(at: marker.1)
                return viewport().intersects(box)
            }
            _ = try sample("explicit jump to turn 10")
            print("PASS real reversed AppKit wheel input and explicit turn-10 jump")
        }
        if mode == "motion" { return }

        let question = "冷读回归新问题。"
        let live = "还在实时生成正文。"
        func append(_ id: String, _ text: String) {
            pane.receive(BridgeProgress(event: "delta", id: id, text: text, append: nil, reset: nil))
        }
        pane.setActivity("正在连接…", sending: true, pending: question)
        try check(reader.string.contains(question) && bottomGap() <= 2, "explicit send did not reveal the waiting question")
        append("live", live)
        try await until("first live reply") { reader.string.contains(live) }
        try check(bottomGap() <= 2, "live reply did not follow bottom")
        let contentSize = pane.bounds.size
        let readingHeight = viewport().height
        window.setContentSize(NSSize(width: contentSize.width, height: contentSize.height - 100))
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        try check(viewport().height < readingHeight - 60 && bottomGap() <= 2,
                  "resize did not keep the reply visible: reader \(readingHeight) → \(viewport().height) pt, gap \(bottomGap())")
        window.setContentSize(contentSize)
        pane.layoutSubtreeIfNeeded()
        try await until("follow after restoring reader height") { abs(viewport().height - readingHeight) <= 2 && bottomGap() <= 2 }
        try wheel(18)
        let shallow = viewport().minY
        try check((10...28).contains(bottomGap()), "shallow wheel did not leave the measured tail")
        append("live", String(repeating: live + "\n\n", count: 9))
        try await until("growth after shallow user scroll") { reader.string.components(separatedBy: live).count > 8 }
        try check(abs(viewport().minY - shallow) <= 2, "small upward gesture was overwritten by a pending reply")
        for _ in 0..<9 { try wheel(73) }
        let user = try sample("user left live bottom")
        try check(bottomGap() > 120, "user wheel did not leave streaming bottom")
        append("live", String(repeating: live + "\n\n", count: 36))
        try await until("long live reply") { reader.string.components(separatedBy: live).count > 30 }
        let during = try sample("after live reading-away update")
        try check(user.line == during.line && abs(user.lineY - during.lineY) <= 2, "stream update displaced user")
        let original = try Data(contentsOf: store)
        defer { try? original.write(to: store, options: .atomic) }
        var book = try require(JSONSerialization.jsonObject(with: original) as? [String: Any], "fixture JSON")
        var conversations = try require(book["Conversations"] as? [[String: Any]], "fixture conversations")
        var turns = try require(conversations[0]["Turns"] as? [[String: Any]], "fixture turns")
        for attempt in 1...2 {
            let final = String(repeating: "第 \(attempt) 次已可靠保存的完整回答。\n\n", count: 43)
            let saved: [String: Any] = [
                "Id": "cold-\(11 + attempt)", "Question": question, "Answer": final, "CreatedAt": "2026-12-05T02:00:00Z",
                "Segments": [["Id": "answer", "Kind": "final", "Text": final]]
            ]
            turns.append(saved)
            conversations[0]["Turns"] = turns
            book["Conversations"] = conversations
            try JSONSerialization.data(withJSONObject: book).write(to: store, options: .atomic)
            var request = BridgeRequest("aiNotebook")
            request.root = path
            request.conversationId = "root"
            request.preserveActiveConversation = true
            let notebook: AINotebook = try await Bridge.required(request)
            pane.acceptLiveTurn("cold-\(11 + attempt)")
            pane.show(notebook, selectedID: "root", replaceDraft: false)
            pane.setActivity("", sending: false)
            try await Task.sleep(for: .milliseconds(220))
            if attempt == 1 {
                let complete = try sample("completion while reading earlier text")
                try check(complete.line == user.line && abs(complete.lineY - user.lineY) <= 2,
                          "completion pulled reader away from \(user.line) at \(user.lineY) pt to \(complete)")
                pane.setActivity("正在连接…", sending: true, pending: question)
                append("following", live)
                try await until("second live reply") { reader.string.contains(live) }
                try check(bottomGap() <= 2, "second explicit send did not follow bottom")
            } else {
                try check(bottomGap() <= 2, "final persisted answer did not remain at bottom: gap \(bottomGap())")
            }
        }
        await controller.finishCleanup()
        print("PASS explicit send follows, user wheel revokes follow, reliable completion honors both reading positions")
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
    }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure("missing " + name) }
        return value
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
        try check(condition(), "timed out: " + label)
    }
}

@MainActor enum ProbeSelection {
    static var papers = [[CGFloat]]()
    static var last: CGPath?
    static func rectangles() -> [[CGFloat]] {
        var rows = [[CGFloat]]()
        var rect = CGRect.null
        last?.applyWithBlock { item in
            switch item.pointee.type {
            case .moveToPoint, .addLineToPoint:
                rect = rect.union(CGRect(origin:item.pointee.points[0],size:.zero))
            case .closeSubpath:
                rows.append([rect.minX,rect.minY,rect.width,rect.height])
                rect = .null
            default: break
            }
        }
        return rows
    }
}
