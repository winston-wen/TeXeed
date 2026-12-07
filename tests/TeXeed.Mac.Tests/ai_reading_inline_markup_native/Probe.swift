import AppKit
import CoreText

@main @MainActor
private struct ReadingInlineMarkupProbe {
    static let words=["斜体 ItalA","ItalB 斜字","强调 BoldA","BoldB 粗字","单波浪 TildA","删除线 TildB",
                      "上标 Sup","双加号 Plus","高亮 Mark","邻链 ItalC","本地 Link","邻式 BoldC"]
    static let paragraphs=["甲 Aa","乙 Aa","丙 Aa","丁 Aa","戊 Aa"]
    static let strikeKey=NSAttributedString.Key("TeXeed.AIReadingStrike")

    static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data=try JSONSerialization.data(withJSONObject:try await run(),options:[.sortedKeys])
                print(String(decoding:data,as:UTF8.self));exit(0)
            } catch {
                fputs("FAIL: \(error)\n",stderr);exit(1)
            }
        }
        app.run()
    }

    static func run()async throws->[String:Any]{
        let args=CommandLine.arguments,theme=args[2]
        let window=TeXeedWindow(contentRect:NSRect(x:-1700,y:-1400,width:876,height:727),
                                styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let pane=AIWorkspaceView(frame:.zero)
        pane.setProjectRoot(args[1]);pane.applyTheme(dark:theme=="dark")
        window.contentView=pane;window.orderFront(nil)
        let controller=AIWorkspaceController(view:pane,window:window)
        let reader=try need(walk(pane).compactMap{$0 as? AIReadingTextView}.first,"reader")
        let port=try need(reader.enclosingScrollView,"port")
        let storage=try need(reader.textStorage,"storage")
        let manager=try need(reader.layoutManager,"layout")
        let container=try need(reader.textContainer,"container")
        let prior=allocated(),start=ContinuousClock.now
        controller.show(root:args[1],selecting:"root")
        for _ in 0..<300 {
            if storage.string.contains("终点 END。") { break }
            try await Task.sleep(for:.milliseconds(12))
        }
        guard storage.string.contains("终点 END。") else{throw Failure("answer ready")}
        try await Task.sleep(for:.milliseconds(145))
        let final=(storage.string as NSString).range(of:"终点 END。")
        reader.scrollRangeToVisible(final);port.reflectScrolledClipView(port.contentView)
        for index in 0..<200 {
            var resolved=false
            storage.enumerateAttribute(.texeedFormulaGroup,in:.init(location:0,length:storage.length)) { value,_,stop in
                if let group=value as? AIFormulaGroup,group.isResolved { resolved=true;stop.pointee=true }
            }
            if resolved { break }
            if index%20==0 { reader.scrollRangeToVisible(final) }
            try await Task.sleep(for:.milliseconds(12))
        }
        let loaded=time(start)
        let verify=ProcessInfo.processInfo.environment["TEXEED_INLINE_MARKUP_VERIFY"]=="1"
        var resizeMs=0.0,captures:[[String:Any]]=[]
        for width in [876,450,876] {
            let resized=ContinuousClock.now
            window.setContentSize(NSSize(width:width,height:727));pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(145))
            resizeMs+=time(resized)
            let text=storage.string as NSString
            let begin=text.range(of:"甲 Aa"),end=text.range(of:"终点 END。")
            let cover=NSRange(location:begin.location,length:NSMaxRange(end)-begin.location)
            manager.ensureLayout(forCharacterRange:cover)
            let origin=reader.textContainerOrigin
            func fragment(_ location:Int)->NSRect{
                let glyph=manager.glyphIndexForCharacter(at:location)
                return manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil).offsetBy(dx:origin.x,dy:origin.y)
            }
            func leading(_ range:NSRange)->NSPoint{
                let glyph=manager.glyphIndexForCharacter(at:range.location),f=fragment(range.location)
                let offset=manager.location(forGlyphAt:glyph)
                return NSPoint(x:f.minX+offset.x,y:f.minY+offset.y)
            }
            let body=leading(begin),top=fragment(begin.location).minY
            var measured:[[String:Any]]=[],stripes:[[String:Any]]=[]
            for word in words {
                let hit=try needRange(text.range(of:word),word),point=leading(hit)
                let attrs=storage.attributes(at:hit.location,effectiveRange:nil)
                let glyphRuns=CTLineGetGlyphRuns(CTLineCreateWithAttributedString(storage.attributedSubstring(from:hit))) as! [CTRun]
                let fonts=glyphRuns.map{run-> [String:Any] in
                    let f=(CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! NSFont
                    return ["face":f.fontName,"shear":CTFontGetMatrix(f as CTFont).c,"em":f.pointSize]
                }
                var label:[String:Any]=["text":word,"x":point.x-body.x+5,"baseline":point.y-top,"fonts":fonts,
                    "color":hex(attrs[.foregroundColor] as? NSColor),"link":attrs[.link] as? String ?? "",
                    "underline":attrs[.underlineStyle] as? Int ?? 0]
                label["strike"]=attrs[strikeKey] != nil
                measured.append(label)
                if let color=attrs[strikeKey] as? NSColor {
                    let glyphs=manager.glyphRange(forCharacterRange:hit,actualCharacterRange:nil)
                    manager.enumerateLineFragments(forGlyphRange:glyphs){ row,_,_,glyphRange,_ in
                        let slice=NSIntersectionRange(glyphRange,glyphs)
                        let baseline=origin.y+row.minY+manager.location(forGlyphAt:slice.location).y
                        manager.enumerateEnclosingRects(forGlyphRange:slice,withinSelectedGlyphRange:.init(location:NSNotFound,length:0),
                                                       in:container){ rect,_ in
                            let left=origin.x+rect.minX
                            let area=NSRect(x:left-1,y:baseline-9,width:rect.width+2,height:6)
                            var stripe:[String:Any]=["text":word,"x":left-body.x+5,"width":rect.width,"baseline":baseline-top]
                            if verify {
                                port.contentView.scroll(to:NSPoint(x:0,y:max(0,min(reader.bounds.height-port.contentView.bounds.height,baseline-25))))
                                port.reflectScrolledClipView(port.contentView);pane.layoutSubtreeIfNeeded()
                                stripe["ink"]=ink(reader,rect:area,color:color,width:width,index:stripes.count)
                            }
                            stripes.append(stripe)
                        }
                    }
                }
            }
            let baseline=try paragraphs.map { label -> Double in
                let r=try needRange(text.range(of:label),label)
                return leading(r).y-top
            }
            var formula:[String:Any]=[:]
            storage.enumerateAttribute(.texeedFormulaGroup,in:cover) { value,r,_ in
                if let group=value as? AIFormulaGroup {
                    let a=storage.attribute(.attachment,at:r.location,effectiveRange:nil) as? NSTextAttachment
                    formula=["source":group.specification.source,"baseline":leading(r).y-top+(a?.bounds.minY ?? 0),
                             "x":leading(r).x-body.x+5, "size":a.map { [$0.bounds.width,$0.bounds.height] } ?? [],
                             "resolved":group.isResolved,"image":a?.image != nil]
                }
            }
            var selected=""
            if verify {
                reader.setSelectedRange(cover)
                selected=reader.formattedSelectionForClipboard() ?? text.substring(with:cover)
                reader.setSelectedRange(.init(location:begin.location,length:0))
            }
            captures.append(["width":width,"baseline":baseline,"marks":measured,"stripes":stripes,"formula":formula,"selection":selected])
        }
        let net=allocated()-prior,controls=walk(pane).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}.count
        controller.close();await controller.finishCleanup()
        return ["loadedMs":loaded,"resizeMs":resizeMs,"netHeapBytes":net,"visibleControls":controls,"captures":captures]
    }

    static func ink(_ view:NSView,rect:NSRect,color:NSColor,width:Int,index:Int)->[String:Any] {
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:rect),let want=color.usingColorSpace(.sRGB) else{return [:]}
        view.cacheDisplay(in:rect,to:bitmap)
        let sx=CGFloat(bitmap.pixelsWide)/rect.width,sy=CGFloat(bitmap.pixelsHigh)/rect.height
        var pixels=[Int](repeating:0,count:5),runs:[[Int]]=[]
        for y in 0..<bitmap.pixelsHigh {
            var current=0,start=0,best=0,bestStart=0
            for x in 0..<bitmap.pixelsWide {
                bitmap.getPixel(&pixels,atX:x,y:y)
                let c=NSColor(colorSpace:bitmap.colorSpace,components:pixels.prefix(4).map{CGFloat($0)/255},count:4).usingColorSpace(.sRGB)
                if let c,abs(c.redComponent-want.redComponent)<0.008,abs(c.greenComponent-want.greenComponent)<0.008,
                   abs(c.blueComponent-want.blueComponent)<0.008 {
                    if current==0 { start=x }
                    current+=1
                    if current>best { best=current;bestStart=start }
                } else { current=0 }
            }
            runs.append([y,bestStart,best])
        }
        if let folder=ProcessInfo.processInfo.environment["TEXEED_INLINE_MARKUP_EVIDENCE"] {
            try? bitmap.representation(using:.png,properties:[:])?.write(
                to:URL(fileURLWithPath:folder).appendingPathComponent("strike-\(width)-\(index).png"))
        }
        let continuous=runs.filter { CGFloat($0[2])/sx>rect.width-8 }
        return ["left":CGFloat(continuous.first?[1] ?? 0)/sx,"width":CGFloat(continuous.first?[2] ?? 0)/sx,
                "fromBaseline":continuous.map{9-(CGFloat($0[0])+0.5)/sy},"paintRows":continuous.count]
    }

    static func hex(_ input:NSColor?)->String {
        guard let c=input?.usingColorSpace(.sRGB) else{return ""}
        return String(format:"#%02X%02X%02X",Int((c.redComponent*255).rounded()),Int((c.greenComponent*255).rounded()),
                      Int((c.blueComponent*255).rounded()))
    }
    static func walk(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{walk($0)}}
    static func needRange(_ r:NSRange,_ label:String)throws->NSRange{guard r.location != NSNotFound else{throw Failure(label)};return r}
    static func need<T>(_ value:T?,_ why:String)throws->T{guard let value else{throw Failure(why)};return value}
    static func time(_ start:ContinuousClock.Instant)->Double{let t=start.duration(to:.now).components;return Double(t.seconds)*1e3+Double(t.attoseconds)/1e15}
    static func allocated()->Int{var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use)}
    struct Failure:Error{let reason:String;init(_ s:String){reason=s}}
}
