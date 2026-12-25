import AppKit
import CoreText

@main @MainActor
private struct ReadingListProbe {
    static let names = ["列表前正文","无序短项","无序长项","无序代码项","正文转到一位数列表","单位编号","连排编号",
                       "正文转到九起始列表","九号起始","十号项目","内层无序 Inner","内层无序末尾",
                       "十一号末项","内层有序 Inner One","内层有序 Inner Two","恢复正文"]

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
            if storage.string.contains("恢复正文 End 99。") { break }
            try await Task.sleep(for:.milliseconds(12))
        }
        guard storage.string.contains("恢复正文 End 99。") else{throw Failure("answer ready")}
        try await Task.sleep(for:.milliseconds(145))
        let loaded=time(start)
        let mark=NSAttributedString.Key("TeXeed.AIAnswerListMarker")
        let verify=ProcessInfo.processInfo.environment["TEXEED_LIST_VERIFY"]=="1"
        var resizeMs=0.0,captures:[[String:Any]]=[]
        for width in [876,450,876] {
            let resized=ContinuousClock.now
            window.setContentSize(NSSize(width:width,height:727));pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(145))
            resizeMs += time(resized)
            let text=storage.string as NSString
            let begin=text.range(of:"列表前正文"),end=text.range(of:"恢复正文 End 99。")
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
            let container=try need(reader.textContainer,"container")
            let paragraphStyle=try need(storage.attribute(.paragraphStyle,at:begin.location,effectiveRange:nil) as? NSParagraphStyle,"paragraph style")
            let right=origin.x+container.containerSize.width+paragraphStyle.tailIndent-body.x+5
            var paragraphs:[String:[String:Any]]=[:],rules:[[String:Any]]=[],events:[String:Any]=[:]
            for name in names {
                let hit=text.range(of:name),r=text.lineRange(for:hit),point=leading(hit)
                let glyphs=manager.glyphRange(forCharacterRange:r,actualCharacterRange:nil)
                var lineFrames:[[CGFloat]]=[]
                manager.enumerateLineFragments(forGlyphRange:glyphs){ frame,_,_,g,_ in
                    let glyph=max(g.location,glyphs.location), offset=manager.location(forGlyphAt:glyph)
                    lineFrames.append([origin.x+frame.minX+offset.x-body.x+5,origin.y+frame.minY-top,frame.height])
                }
                let first=text.rangeOfComposedCharacterSequence(at:hit.location)
                let ink=AIReadingTypography.inkBounds(for:storage.attributedSubstring(from:first))
                paragraphs[name]=["x":point.x-body.x+5,"firstInkX":point.x-body.x+5+ink.minX,
                                  "y":fragment(hit.location).minY-top,"baseline":point.y-top,
                                  "lines":lineFrames,"text":text.substring(with:r)]
            }
            storage.enumerateAttribute(mark,in:cover){ value,r,_ in
                guard let item=value as? NSObject else{return}
                let fields=Dictionary(uniqueKeysWithValues:Mirror(reflecting:item).children.compactMap { c in c.label.map{($0,c.value)} })
                guard let level=fields["level"] as? Int,let group=fields["group"] as? Int,
                      let indent=fields["leading"] as? CGFloat else{ return }
                let point=leading(r)
                var record:[String:Any]=["x":point.x-body.x+5,"baseline":point.y-top,"group":group,
                                         "level":level,"leading":indent,"number":fields["number"] as? Int ?? 0]
                if verify {
                    port.contentView.scroll(to:NSPoint(x:0,y:max(0,min(reader.bounds.height-port.contentView.bounds.height,point.y-40))))
                    port.reflectScrolledClipView(port.contentView);pane.layoutSubtreeIfNeeded()
                    record["ink"]=ink(reader,lead:point,theme:theme,width:width,index:rules.count)
                }
                rules.append(record)
            }
            if verify {
                let from=text.range(of:"九号起始"),to=text.range(of:"内层有序 Inner Two。")
                let selection=NSRange(location:from.location,length:NSMaxRange(to)-from.location)
                reader.setSelectedRange(selection)
                events["selectedNumbered"]=reader.formattedSelectionForClipboard() ?? text.substring(with:selection)
                let bulbFrom=text.range(of:"无序短项"),bulbTo=text.range(of:"，继续检查。")
                let bullets=NSRange(location:bulbFrom.location,length:NSMaxRange(bulbTo)-bulbFrom.location)
                reader.setSelectedRange(bullets)
                events["selectedBullets"]=reader.formattedSelectionForClipboard() ?? text.substring(with:bullets)
                reader.setSelectedRange(NSRange(location:begin.location,length:0))
            }
            let code=text.range(of:"x + 1")
            let font=storage.attribute(.font,at:code.location,effectiveRange:nil) as? NSFont
            captures.append(["width":width,"rules":rules,"paragraphs":paragraphs,"events":events,"right":right,
                             "code":["face":font?.fontName ?? "", "size":font?.pointSize ?? 0, "baseline":leading(code).y-top]])
        }
        let net=allocated()-prior,controls=walk(pane).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}.count
        controller.close();await controller.finishCleanup()
        return ["loadedMs":loaded,"resizeMs":resizeMs,"netHeapBytes":net,"visibleControls":controls,"captures":captures]
    }

    static func ink(_ reader:NSView,lead:NSPoint,theme:String,width:Int,index:Int)->[String:Any] {
        let bounds=NSRect(x:lead.x-44,y:lead.y-20,width:43,height:22)
        guard let bitmap=reader.bitmapImageRepForCachingDisplay(in:bounds) else{return [:]}
        reader.cacheDisplay(in:bounds,to:bitmap)
        let sx=CGFloat(bitmap.pixelsWide)/bounds.width, sy=CGFloat(bitmap.pixelsHigh)/bounds.height
        let expected:CGFloat=theme=="dark" ? 0.9 : 0.24
        var minX=Int.max,minY=Int.max,maxX=0,maxY=0,count=0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let rgb=bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else{continue}
                if theme=="dark" ? rgb.greenComponent<expected : rgb.greenComponent>expected { continue }
                minX=min(minX,x);minY=min(minY,y);maxX=max(maxX,x);maxY=max(maxY,y);count += 1
            }
        }
        if let folder=ProcessInfo.processInfo.environment["TEXEED_LIST_EVIDENCE"] {
            try? bitmap.representation(using:.png,properties:[:])?.write(
                to:URL(fileURLWithPath:folder).appendingPathComponent("marker-\(width)-\(index).png"))
        }
        guard count>0 else{return ["count":0]}
        return ["left":CGFloat(minX)/sx-44,"top":CGFloat(minY)/sy-20,"right":CGFloat(maxX+1)/sx-44,
                "width":CGFloat(maxX-minX+1)/sx,"height":CGFloat(maxY-minY+1)/sy,"count":count]
    }
    static func walk(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{walk($0)}}
    static func need<T>(_ value:T?,_ why:String)throws->T{guard let value else{throw Failure(why)};return value}
    static func time(_ start:ContinuousClock.Instant)->Double{let t=start.duration(to:.now).components;return Double(t.seconds)*1e3+Double(t.attoseconds)/1e15}
    static func allocated()->Int{var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use)}
    struct Failure:Error{let reason:String;init(_ s:String){reason=s}}
}
