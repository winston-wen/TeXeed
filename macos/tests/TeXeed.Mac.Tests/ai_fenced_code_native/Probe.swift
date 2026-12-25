import AppKit
import CoreText

@main @MainActor
private struct FencedCodeProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let window = TeXeedWindow(contentRect: NSRect(x: -4000, y: 90, width: 876, height: 727),
                                  styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.applyTheme(dark: args[2] == "dark")
        pane.setProjectRoot(args[1])
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let reader = try need(walk(pane).compactMap { $0 as? AIReadingTextView }.first, "reader")
        let port = try need(reader.enclosingScrollView,"reading scroll")
        let storage = try need(reader.textStorage,"layout storage")
        let layout = try need(reader.layoutManager,"layout manager")
        let prior = heap(), start = ContinuousClock.now
        controller.show(root: args[1], selecting: "root")
        try await until { reader.string.contains("合成夹具到此结束") }
        try await Task.sleep(for: .milliseconds(145))
        let loaded = elapsed(start)
        var resizeMs = 0.0
        var captures: [[String: Any]] = []

        func boxes(_ range: NSRange) -> [[String: Any]] {
            let origin=reader.textContainerOrigin
            let glyphs=layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var lines: [[String:Any]]=[]
            layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, whole, _ in
                let slice=NSIntersectionRange(glyphs,whole)
                guard slice.length>0 else {return}
                let chars=layout.characterRange(forGlyphRange: slice, actualGlyphRange: nil)
                let font=storage.attribute(.font, at: chars.location, effectiveRange: nil) as? NSFont
                let ink=layout.location(forGlyphAt: slice.location)
                lines.append(["text": (storage.string as NSString).substring(with: chars),
                              "x": origin.x+fragment.minX+ink.x, "y":origin.y+fragment.minY,
                              "w":fragment.width, "h":fragment.height, "usedHeight":used.height,
                              "baseline":origin.y+fragment.minY+ink.y,"font":font?.fontName ?? "",
                              "pt":font?.pointSize ?? 0])
            }
            return lines
        }
        for width in [876,450,876] {
            let began=ContinuousClock.now
            window.setContentSize(NSSize(width:width,height:727))
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(145))
            resizeMs += elapsed(began)
            let plain=storage.string as NSString
            let probe=plain.range(of:"甲段在代码前")
            let limit=plain.range(of:"戊段在引用之后。")
            guard probe.location != NSNotFound, limit.location != NSNotFound else { throw Failure(reason:"fixture subset") }
            let answer=NSRange(location:probe.location,length:NSMaxRange(limit)-probe.location)
            layout.ensureLayout(forCharacterRange: answer)
            var blocks: [[String:Any]]=[]
            storage.enumerateAttribute(.texeedAnswerCodeBlock,in:answer) { marker,range,_ in
                guard marker != nil else {return}
                let before=plain.lineRange(for:NSRange(location:max(probe.location,range.location-2),length:1))
                let style=storage.attribute(.paragraphStyle,at:range.location,effectiveRange:nil) as? NSParagraphStyle
                let after=plain.lineRange(for:NSRange(location:min(NSMaxRange(range)+1,plain.length-1),length:1))
                let pick=plain.substring(with:range)
                reader.setSelectedRange(range)
                let copied: String
                if let customized = reader.formattedSelectionForClipboard() { copied = customized }
                else {
                    // Ordinary NSTextView copying uses the same selected source, keeping system clipboard untouched.
                    copied = plain.substring(with: reader.selectedRange())
                }
                let context=reader.contextParagraph(at: range.location+range.length/2)
                blocks.append(["lines":boxes(range),"before":boxes(before),"after":boxes(after),
                    "sourceDisplay":pick,"copy":copied,"contextCopy":context.map(plain.substring(with:)) ?? "",
                    "head":style?.headIndent ?? 0,"tail":style?.tailIndent ?? 0,
                    "firstPad":style?.paragraphSpacingBefore ?? 0])
            }
            var landmarks: [String:[[String:Any]]]=[:]
            for marker in ["甲段在代码前","乙段在短","丙段位于","丁段在超长","引用 Acme","引用第二段","戊段在引用"] {
                let hit=plain.range(of:marker)
                if hit.location != NSNotFound {landmarks[marker]=boxes(plain.lineRange(for:hit))}
            }
            reader.setSelectedRange(NSRange(location:probe.location,length:0))
            var events: [String:Any]=[:]
            if ProcessInfo.processInfo.environment["TEXEED_FENCED_VERIFY"] == "1",
               let last=blocks.last, let lines=last["lines"] as? [[String:Any]], let first=lines.first,
               let firstX=first["x"] as? CGFloat, let firstY=first["y"] as? CGFloat {
                let target=NSPoint(x:firstX+3,y:firstY+28)
                let limit = max(0,reader.bounds.height - port.contentView.bounds.height)
                port.contentView.scroll(to: NSPoint(x:0,y:max(0,min(limit-24,firstY-36))))
                port.reflectScrolledClipView(port.contentView)
                pane.layoutSubtreeIfNeeded()
                events["ink"] = blockStripe(reader, first:first, last:lines.last!, width:width,
                                           expected:args[2] == "dark" ? "#403838" : "#EAEEF2")
                let p=reader.convert(target,to:nil)
                func click(_ type:NSEvent.EventType)throws->NSEvent {
                    try need(NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:0,
                                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,
                                pressure:type == .leftMouseDown ? 1 : 0),"real user click")
                }
                NSApp.postEvent(try click(.leftMouseUp),atStart:true)
                reader.mouseDown(with:try click(.leftMouseDown))
                events["readingFocus"] = window.firstResponder === reader
                let char = reader.characterIndexForInsertion(at: target)
                let allBlock = reader.contextParagraph(at: char)
                let right = try click(.rightMouseDown)
                let unselectedMenu = reader.menu(for:right)
                events["unselectedCopy"] = unselectedMenu?.item(withTitle:"复制所选")?.isEnabled == true
                events["contextCommand"] = unselectedMenu?.item(withTitle:"复制所在段落")?.isEnabled == true
                if let allBlock {
                    reader.setSelectedRange(allBlock)
                    let selectionMenu = reader.menu(for:right)
                    events["selectedCopy"] = selectionMenu?.item(withTitle:"复制所选")?.isEnabled == true
                    events["selectionHeld"] = reader.selectedRange() == allBlock
                    reader.setSelectedRange(NSRange(location:char,length:0))
                }
                let initial=port.contentView.bounds.origin
                func wheel(_ y:Int32,_ x:Int32) throws {
                    let raw=try need(CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:y,wheel2:x,wheel3:0),"wheel")
                    reader.scrollWheel(with:try need(NSEvent(cgEvent:raw),"AppKit wheel"))
                }
                try wheel(0,-120)
                let horizontal=port.contentView.bounds.origin
                try wheel(-90,0)
                try await Task.sleep(for:.milliseconds(30))
                let vertical=port.contentView.bounds.origin
                events["offsetInitial"]=[initial.x,initial.y]
                events["offsetHorizontal"]=[horizontal.x,horizontal.y]
                events["offsetVertical"]=[vertical.x,vertical.y]
                if let tab=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                        windowNumber:window.windowNumber,context:nil,characters:"\t",charactersIgnoringModifiers:"\t",isARepeat:false,keyCode:48) {
                    reader.keyDown(with:tab)
                }
                events["tab"]=(window.firstResponder as? NSView)?.accessibilityIdentifier() ?? ""
            }
            captures.append(["pane":width,"blocks":blocks,"landmarks":landmarks,
                             "portX":port.contentView.bounds.minX,"hasHorizontalRail":port.hasHorizontalScroller,"events":events])
        }
        let controls=walk(pane).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}.count
        let memory=heap()-prior
        controller.close()
        await controller.finishCleanup()
        return ["loadedMs":loaded,"resizeMs":resizeMs,"netHeapBytes":memory,"visibleControls":controls,"captures":captures]
    }
    static func blockStripe(_ reader:NSView, first:[String:Any], last:[String:Any], width:Int, expected:String)->[String:Any] {
        guard let x=first["x"] as? CGFloat,let top=first["y"] as? CGFloat,
              let lastY=last["y"] as? CGFloat,let lastH=last["h"] as? CGFloat else{return [:]}
        let bounds=NSRect(x:x-16,y:top-2,width:max(100,reader.bounds.maxX-x+16),height:lastY+lastH-top+4)
        guard let bitmap=reader.bitmapImageRepForCachingDisplay(in:bounds) else{return [:]}
        reader.cacheDisplay(in:bounds,to:bitmap)
        let scale=CGFloat(bitmap.pixelsHigh)/bounds.height
        guard scale>0 else{return [:]}
        let sx=CGFloat(bitmap.pixelsWide)/bounds.width
        let column=Int((12*sx).rounded())
        let scanline=Int((12*scale).rounded())
        func pixel(_ x:Int,_ y:Int)->String {
            var p=[Int](repeating:0,count:5)
            bitmap.getPixel(&p,atX:x,y:y)
            guard let rgb=NSColor(colorSpace:bitmap.colorSpace,components:p.prefix(4).map{CGFloat($0)/255},count:4)
                .usingColorSpace(.sRGB) else{return ""}
            return String(format:"#%02X%02X%02X",Int((rgb.redComponent*255).rounded()),
                          Int((rgb.greenComponent*255).rounded()),Int((rgb.blueComponent*255).rounded()))
        }
        let colors=(0..<bitmap.pixelsHigh).map{pixel(column,$0)}
        let painted=colors.indices.filter{colors[$0]==expected}
        let paintedWidth=(0..<bitmap.pixelsWide).filter{pixel($0,scanline)==expected}.count
        if let folder=ProcessInfo.processInfo.environment["TEXEED_FENCED_EVIDENCE"] {
            try? bitmap.representation(using:.png,properties:[:])?.write(
                to:URL(fileURLWithPath:folder).appendingPathComponent("paint-\(width).png"))
        }
        return ["paper":expected,"inkHeight":CGFloat(painted.count)/scale,"inkWidth":CGFloat(paintedWidth)/sx,
                "firstColorY":painted.first.map{CGFloat($0)/scale} ?? -1,
                "lastColorY":painted.last.map{CGFloat($0)/scale} ?? -1]
    }
    static func walk(_ view:NSView)->[NSView]{[view]+view.subviews.flatMap{walk($0)}}
    static func need<T>(_ value:T?,_ reason:String)throws->T{guard let value else {throw Failure(reason:reason)};return value}
    static func until(_ condition:()->Bool)async throws{
        for _ in 0..<300 {if condition(){return};try await Task.sleep(for:.milliseconds(12))}
        throw Failure(reason:"answer ready")
    }
    static func elapsed(_ start:ContinuousClock.Instant)->Double{
        let d=start.duration(to:.now).components;return Double(d.seconds)*1e3+Double(d.attoseconds)/1e15
    }
    static func heap()->Int{var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use)}
    struct Failure: Error {let reason:String}
}
