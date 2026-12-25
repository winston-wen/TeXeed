import AppKit
import CoreText

@main @MainActor
private struct ReadingQuoteProbe {
    static let names = ["单引","多引首段","多引次段","外层起句","内层长句","外层续句","恢复正文"]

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
        let args=CommandLine.arguments, theme=args[2]
        let window=TeXeedWindow(contentRect:NSRect(x:-4000,y:90,width:876,height:727),
                                styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let pane=AIWorkspaceView(frame:.zero)
        pane.setProjectRoot(args[1]);pane.applyTheme(dark:theme=="dark")
        window.contentView=pane;window.orderBack(nil)
        let controller=AIWorkspaceController(view:pane,window:window)
        let reader=try need(walk(pane).compactMap{$0 as? AIReadingTextView}.first,"reader")
        let port=try need(reader.enclosingScrollView,"port")
        let storage=try need(reader.textStorage,"storage")
        let manager=try need(reader.layoutManager,"layout")
        let prior=allocated(),start=ContinuousClock.now
        controller.show(root:args[1],selecting:"root")
        for _ in 0..<300 {
            if storage.string.contains("恢复正文 End 78。") { break }
            try await Task.sleep(for:.milliseconds(12))
        }
        guard storage.string.contains("恢复正文 End 78。") else{throw Failure("answer ready")}
        try await Task.sleep(for:.milliseconds(145))
        let loaded=time(start)
        let mark=NSAttributedString.Key("TeXeed.AIAnswerQuotes")
        let gapKey=NSAttributedString.Key("TeXeed.AIQuoteExitGap")
        let verify=ProcessInfo.processInfo.environment["TEXEED_QUOTE_VERIFY"]=="1"
        var resizeMs=0.0,captures:[[String:Any]]=[]
        for width in [876,450,876] {
            let resized=ContinuousClock.now
            window.setContentSize(NSSize(width:width,height:727));pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(145))
            resizeMs += time(resized)
            let text=storage.string as NSString
            let begin=text.range(of:"正文起点"),end=text.range(of:"恢复正文 End 78。")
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
            var paragraphs:[String:[String:Any]]=[:],rules:[[String:Any]]=[],events:[String:Any]=[:]
            for name in names {
                let hit=text.range(of:name),r=text.lineRange(for:hit),point=leading(hit)
                let glyphs=manager.glyphRange(forCharacterRange:r,actualCharacterRange:nil)
                var lineFrames:[[CGFloat]]=[]
                manager.enumerateLineFragments(forGlyphRange:glyphs){ frame,_,_,_,_ in
                    lineFrames.append([origin.x+frame.minX,origin.y+frame.minY-top,frame.width,frame.height])
                }
                let first=text.rangeOfComposedCharacterSequence(at:hit.location)
                let ink=AIReadingTypography.inkBounds(for:storage.attributedSubstring(from:first))
                paragraphs[name]=["x":point.x-body.x+5,"firstInkX":point.x-body.x+5+ink.minX,
                                  "y":fragment(hit.location).minY-top,"baseline":point.y-top,
                                  "lines":lineFrames,"text":text.substring(with:r)]
            }
            var seen=Set<ObjectIdentifier>()
            storage.enumerateAttribute(mark,in:cover){ value,_,_ in
                guard let stack=value as? [NSObject] else{return}
                for quote in stack where seen.insert(ObjectIdentifier(quote)).inserted {
                    // Baseline probes also build against a revision without the new quote attribute.
                    let fields=Dictionary(uniqueKeysWithValues:Mirror(reflecting:quote).children.compactMap { c in c.label.map{($0,c.value)} })
                    guard let range=fields["range"] as? NSRange,let level=fields["level"] as? Int,
                          let left=fields["left"] as? CGFloat else{continue}
                    let extraTop=fields["enclosingTop"] as? CGFloat ?? 0,extraBottom=fields["enclosingBottom"] as? CGFloat ?? 0
                    let first=fragment(range.location),lastIndex=NSMaxRange(range)-1,last=fragment(lastIndex)
                    let exit=storage.attribute(gapKey,at:lastIndex,effectiveRange:nil) as? CGFloat ?? 0
                    let box=NSRect(x:origin.x+left,y:first.minY+extraTop,width:3,height:last.maxY-first.minY-extraTop-extraBottom-exit)
                    var item:[String:Any]=["x":box.minX-body.x+5,"y":box.minY-top,"h":box.height,"level":level]
                    if verify {
                        let limit=max(0,reader.bounds.height-port.contentView.bounds.height)
                        port.contentView.scroll(to:NSPoint(x:0,y:max(0,min(limit,box.minY-16))))
                        port.reflectScrolledClipView(port.contentView);pane.layoutSubtreeIfNeeded()
                        item["ink"]=stripe(reader,rect:box,expected:theme=="dark" ? "#F9CC6C" : "#0969DA",width:width,index:rules.count)
                    }
                    rules.append(item)
                }
            }
            if verify {
                let inner=text.range(of:"内层长句"),from=text.range(of:"外层起句"),to=text.range(of:"外层续句 Tail 67。")
                let f=fragment(inner.location),p=leading(inner)
                port.contentView.scroll(to:NSPoint(x:0,y:max(0,min(reader.bounds.height-port.contentView.bounds.height,f.minY-24))))
                port.reflectScrolledClipView(port.contentView);pane.layoutSubtreeIfNeeded()
                let location=reader.convert(NSPoint(x:p.x+3,y:p.y-7),to:nil)
                let event=try need(NSEvent.mouseEvent(with:.rightMouseDown,location:location,modifierFlags:[],
                              timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1),"right click")
                reader.setSelectedRange(NSRange(location:inner.location,length:0))
                let menu=reader.menu(for:event),raw=menu?.item(withTitle:"复制所在段落")?.representedObject as? NSValue
                events["paragraphCopy"]=raw.map {text.substring(with:$0.rangeValue)} ?? ""
                events["disabledBeforeDrag"]=menu?.item(withTitle:"复制所选")?.isEnabled == false
                let selection=NSRange(location:from.location,length:NSMaxRange(to)-from.location)
                reader.setSelectedRange(selection)
                events["selectedCopy"]=reader.formattedSelectionForClipboard() ?? ""
                let opened=reader.menu(for:event)
                events["enabledAfterDrag"]=opened?.item(withTitle:"复制所选")?.isEnabled == true
                events["selectedAfterMenu"]=reader.selectedRange() == selection
                reader.setSelectedRange(NSRange(location:begin.location,length:0))
            }
            captures.append(["width":width,"rules":rules,"paragraphs":paragraphs,"events":events])
        }
        let net=allocated()-prior,controls=walk(pane).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}.count
        controller.close();await controller.finishCleanup()
        return ["loadedMs":loaded,"resizeMs":resizeMs,"netHeapBytes":net,"visibleControls":controls,"captures":captures]
    }

    static func stripe(_ reader:NSView,rect:NSRect,expected:String,width:Int,index:Int)->[String:Any] {
        let bounds=NSRect(x:rect.minX-2,y:rect.minY-2,width:100,height:rect.height+4)
        guard let bitmap=reader.bitmapImageRepForCachingDisplay(in:bounds) else{return [:]}
        reader.cacheDisplay(in:bounds,to:bitmap)
        let sx=CGFloat(bitmap.pixelsWide)/bounds.width,sy=CGFloat(bitmap.pixelsHigh)/bounds.height
        func pixel(_ x:Int,_ y:Int)->String {
            var p=[Int](repeating:0,count:5)
            bitmap.getPixel(&p,atX:x,y:y)
            guard let rgb=NSColor(colorSpace:bitmap.colorSpace,components:p.prefix(4).map{CGFloat($0)/255},count:4)
                .usingColorSpace(.sRGB) else{return ""}
            return String(format:"#%02X%02X%02X",Int((rgb.redComponent*255).rounded()),
                          Int((rgb.greenComponent*255).rounded()),Int((rgb.blueComponent*255).rounded()))
        }
        let column=Int((3.5*sx).rounded()), row=Int((3*sy).rounded())
        func closeColor(_ actual:String)->Bool{
            let a=Array(actual.dropFirst()), e=Array(expected.dropFirst())
            guard a.count==6,e.count==6 else{return false}
            return stride(from:0,to:6,by:2).allSatisfy{ i in
                guard let v=Int(String(a[i..<i+2]),radix:16),let w=Int(String(e[i..<i+2]),radix:16) else{return false}
                return abs(v-w)<=1
            }
        }
        let matching=(0..<bitmap.pixelsHigh).filter{closeColor(pixel(column,$0))}
        let matchingWidth=(0..<Int(9*sx)).filter{closeColor(pixel($0,row))}.count
        if let folder=ProcessInfo.processInfo.environment["TEXEED_QUOTE_EVIDENCE"]{
            try? bitmap.representation(using:.png,properties:[:])?.write(
                to:URL(fileURLWithPath:folder).appendingPathComponent("stripe-\(width)-\(index).png"))
        }
        return ["measuredHeight":CGFloat(matching.count)/sy,"measuredWidth":CGFloat(matchingWidth)/sx,
                "first":matching.first.map{CGFloat($0)/sy} ?? -1,"color":pixel(column,row)]
    }
    static func walk(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{walk($0)}}
    static func need<T>(_ value:T?,_ why:String)throws->T{guard let value else{throw Failure(why)};return value}
    static func time(_ start:ContinuousClock.Instant)->Double{let t=start.duration(to:.now).components;return Double(t.seconds)*1e3+Double(t.attoseconds)/1e15}
    static func allocated()->Int{var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use)}
    struct Failure:Error{let reason:String;init(_ s:String){reason=s}}
}
