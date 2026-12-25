import AppKit
import CoreText

@main @MainActor
private struct ReadingThematicProbe {
    static let names=["三横线上","三横线下","星线下","下划线下","列内线下","四格线下","引内线下","引用后","正文","标题后"]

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
            if storage.string.contains("标题后 H。") { break }
            try await Task.sleep(for:.milliseconds(12))
        }
        guard storage.string.contains("标题后 H。") else{throw Failure("answer ready")}
        try await Task.sleep(for:.milliseconds(145))
        let loaded=time(start)
        let mark=NSAttributedString.Key("TeXeed.AIThematicRule")
        let verify=ProcessInfo.processInfo.environment["TEXEED_THEMATIC_VERIFY"]=="1"
        var resizeMs=0.0,captures:[[String:Any]]=[]
        for width in [876,450,876] {
            let resized=ContinuousClock.now
            window.setContentSize(NSSize(width:width,height:727));pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(145))
            resizeMs += time(resized)
            let text=storage.string as NSString
            let begin=text.range(of:"三横线上"),end=text.range(of:"标题后 H。")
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
                guard let color=value as? NSColor,
                      let style=storage.attribute(.paragraphStyle,at:r.location,effectiveRange:nil) as? NSParagraphStyle else{return}
                let frame=fragment(r.location)
                let left=frame.minX+style.firstLineHeadIndent
                let y=frame.minY+style.paragraphSpacingBefore+28.625
                let rawRect=NSRect(x:left-2,y:y-4,width:right+body.x-5-left+4,height:8)
                var record:[String:Any]=["x":left-body.x+5,"centerY":y-top,
                                         "rowTop":frame.minY-top,"rowHeight":style.minimumLineHeight,
                                         "width":rawRect.width-4]
                if verify {
                    port.contentView.scroll(to:NSPoint(x:0,y:max(0,min(reader.bounds.height-port.contentView.bounds.height,y-40))))
                    port.reflectScrolledClipView(port.contentView);pane.layoutSubtreeIfNeeded()
                    record["ink"]=ink(reader,rect:rawRect,color:color,width:width,index:rules.count)
                }
                rules.append(record)
            }
            if verify {
                let cases=[("正文三条线","三横线上","下划线下 D。"),("列表两空格","列内线上","列内线下 L1。"),
                           ("列表四空格","四格线上","四格线下 M1。"),("引用","引内线上","引内线下 Q1。"),
                           ("Setext 对照","引用后","标题后 H。\n")]
                for (key,a,b) in cases {
                    let from=text.range(of:a),to=text.range(of:b)
                    guard from.location != NSNotFound && to.location != NSNotFound else {continue}
                    let selected=NSRange(location:from.location,length:NSMaxRange(to)-from.location)
                    reader.setSelectedRange(selected)
                    events[key]=reader.formattedSelectionForClipboard() ?? text.substring(with:selected)
                }
                reader.setSelectedRange(NSRange(location:begin.location,length:0))
            }
            captures.append(["width":width,"rules":rules,"paragraphs":paragraphs,"events":events,"right":right])
        }
        let net=allocated()-prior,controls=walk(pane).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty}.count
        controller.close();await controller.finishCleanup()
        return ["loadedMs":loaded,"resizeMs":resizeMs,"netHeapBytes":net,"visibleControls":controls,"captures":captures]
    }

    static func ink(_ reader:NSView,rect:NSRect,color:NSColor,width:Int,index:Int)->[String:Any] {
        guard let bitmap=reader.bitmapImageRepForCachingDisplay(in:rect),
              let want=color.usingColorSpace(.sRGB) else{return [:]}
        reader.cacheDisplay(in:rect,to:bitmap)
        let sx=CGFloat(bitmap.pixelsWide)/rect.width,sy=CGFloat(bitmap.pixelsHigh)/rect.height
        var bestRow=0,bestCount=0,minX=Int.max,maxX=0
        var midRows:[Int]=[]
        var pixel=[Int](repeating:0,count:5)
        for y in 0..<bitmap.pixelsHigh {
            var count=0,left=Int.max,right=0
            for x in 0..<bitmap.pixelsWide {
                bitmap.getPixel(&pixel,atX:x,y:y)
                guard let c=NSColor(colorSpace:bitmap.colorSpace,components:pixel.prefix(4).map({CGFloat($0)/255}),count:4)
                    .usingColorSpace(.sRGB) else{continue}
                if abs(c.redComponent-want.redComponent)>0.0079 || abs(c.greenComponent-want.greenComponent)>0.0079 ||
                    abs(c.blueComponent-want.blueComponent)>0.0079 {continue}
                count += 1;left=min(left,x);right=max(right,x)
                if x==bitmap.pixelsWide/2 {midRows.append(y)}
            }
            if count>bestCount {bestCount=count;bestRow=y;minX=left;maxX=right}
        }
        if let folder=ProcessInfo.processInfo.environment["TEXEED_THEMATIC_EVIDENCE"] {
            try? bitmap.representation(using:.png,properties:[:])?.write(
                to:URL(fileURLWithPath:folder).appendingPathComponent("line-\(width)-\(index).png"))
        }
        return ["count":bestCount,"row":CGFloat(bestRow)/sy,"left":minX==Int.max ? -1 : CGFloat(minX)/sx,
                "width":minX==Int.max ? -1 : CGFloat(maxX-minX+1)/sx,"thickness":CGFloat(midRows.count)/sy]
    }
    static func walk(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{walk($0)}}
    static func need<T>(_ value:T?,_ why:String)throws->T{guard let value else{throw Failure(why)};return value}
    static func time(_ start:ContinuousClock.Instant)->Double{let t=start.duration(to:.now).components;return Double(t.seconds)*1e3+Double(t.attoseconds)/1e15}
    static func allocated()->Int{var s=malloc_statistics_t();malloc_zone_statistics(nil,&s);return Int(s.size_in_use)}
    struct Failure:Error{let reason:String;init(_ s:String){reason=s}}
}
