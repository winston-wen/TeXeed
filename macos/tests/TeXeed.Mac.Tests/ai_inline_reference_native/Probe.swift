import AppKit
import CoreText

@MainActor private final class FixtureWindow: TeXeedWindow {
    override var isKeyWindow: Bool { CommandLine.arguments.contains("--foreground-preview") ? super.isKeyWindow : true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum InlineReferenceProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(CommandLine.arguments.contains("--foreground-preview") ? .regular : .prohibited)
        Task {
            do { try await run(); exit(0) }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let window = FixtureWindow(contentRect: NSRect(x: 20, y: 100, width: 700, height: 575),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        let foreground = CommandLine.arguments.contains("--foreground-preview")
        let previous = NSWorkspace.shared.frontmostApplication
        defer { if foreground && previous?.processIdentifier != getpid() { previous?.activate() } }
        if foreground {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
            try await until("Activate isolated project") { window.isKeyWindow && NSApp.isActive }
        } else {
            window.alphaValue = 0
            window.orderBack(nil)
        }
        let controller = AIWorkspaceController(view: pane, window: window)
        defer { controller.close(); window.close() }
        controller.show(root: root)
        try await until("Notebook visible") { pane.draft == "主草稿不动" }
        pane.layoutSubtreeIfNeeded()
        let refs: NSButton = try need(all(pane).compactMap { $0 as? NSButton }.first { $0.title == "引用 · 2" }, "Reference anchor")
        let badge = CommandLine.arguments.contains("--mixed") ? "附件 · 1" : CommandLine.arguments.contains("--paths") ? "附件 · 4" : CommandLine.arguments.contains("--pasted") ? "附件 · 2" : "附件 · 3"
        let attachments: NSButton = try need(all(pane).compactMap { $0 as? NSButton }.first { $0.title == badge }, "Attachment anchor")
        func panel() -> NSWindow? { window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ItemsPopup" } }
        func node<T>(_ child: NSWindow, _ suffix: String) throws -> T {
            try need(child.contentView.map(all)?.first { $0.accessibilityIdentifier().hasSuffix(suffix) } as? T,
                "Missing \(suffix)")
        }
        func box(_ view: NSView, in child: NSWindow) -> [CGFloat] {
            let content = child.contentView!
            let converted = content.convert(view.bounds, from: view)
            return [converted.minX, content.isFlipped ? converted.minY : content.bounds.height - converted.maxY,
                converted.width, converted.height]
        }
        if CommandLine.arguments.contains("--mixed") {
            window.setContentSize(NSSize(width:860,height:727))
            pane.layoutSubtreeIfNeeded()
            func names(_ popup: NSWindow) -> [String] {
                all(popup.contentView!).compactMap { $0 as? NSTextField }.filter { $0.stringValue.hasPrefix("#") }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }.map(\.stringValue)
            }
            func removeFirst(_ popup: NSWindow) throws {
                let deletes = all(popup.contentView!).compactMap { $0 as? NSButton }.filter { $0.title == "×" }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
                try click(try need(deletes.first,"Delete button"))
            }
            refs.performClick(nil)
            let initial = try need(panel(),"Initial references")
            let start = names(initial)
            try check(start == ["#1 · main.tex · 源码批注","#3 · PDF 第 3 页 · 区域"],"Mixed titles \(start)")
            refs.performClick(nil)
            attachments.performClick(nil)
            let files = try need(panel(),"Attachments")
            try removeFirst(files)
            try await until("Attachment deletion") { attachments.title == "附件 · 0" }
            try check(panel() === files && files.firstResponder === files,"Attachment deletion focus")
            attachments.performClick(nil)
            refs.performClick(nil)
            let list = try need(panel(),"References after attachment deletion")
            let refresh = names(list)
            try check(refresh == [start[0],"#2 · PDF 第 3 页 · 区域"],"Attachment renumbering \(refresh)")
            try removeFirst(list)
            try await until("Reference deletion") { refs.title == "引用 · 1" }
            try await Task.sleep(for:.milliseconds(130))
            let final = names(list)
            try check(final == ["#1 · PDF 第 3 页 · 区域"] && panel() === list && list.firstResponder === list,
                "Reference deletion \(final), focus \(String(describing:list.firstResponder))")
            let outer: NSScrollView = try node(list,"ItemsScroll")
            try matches([outer.contentSize.width,outer.contentSize.height,outer.contentView.bounds.minY],[452,89.83,0])
            refs.performClick(nil)
            refs.performClick(nil)
            try check(names(try need(panel(),"Reopen")) == final,"Reopened numbers")
            let saved = try await stored(root)
            try check(saved.references.count == 1 && saved.references[0].text == "PDF 批注" && pane.draft == "主草稿不动","Surviving draft")
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:[start,refresh,final])+Data([10]))
            return
        }
        if CommandLine.arguments.contains("--answer") {
            let narrow = CommandLine.arguments.contains("--narrow")
            let measure = CommandLine.arguments.contains("--measure")
            window.setContentSize(NSSize(width:narrow ? 380 : 860,height:727))
            pane.layoutSubtreeIfNeeded()
            refs.performClick(nil)
            let popup = try need(panel(),"Reference list")
            let row: NSView = try node(popup,"ReferenceRow.ref-source")
            let disclosure = try need(all(row).compactMap { $0 as? AIItemsDisclosure }.first,"Context")
            try await Task.sleep(for:.milliseconds(130))
            let before = heap(), start = ProcessInfo.processInfo.systemUptime
            disclosure.performClick(nil)
            let sync = (ProcessInfo.processInfo.systemUptime-start)*1000
            if CommandLine.arguments.contains("--formula") {
                try await until("Formula preview") { all(row).contains { $0.accessibilityLabel() == "所选公式" } }
            }
            try await Task.sleep(for:.milliseconds(160))
            popup.contentView?.layoutSubtreeIfNeeded()
            let settled = (ProcessInfo.processInfo.systemUptime-start)*1000
            let delta = heap()-before
            let outer: NSScrollView = try node(popup,"ItemsScroll")
            outer.contentView.scroll(to:.zero)
            let state = try need(all(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == "待提交" },"State")
            let target = try need(all(row).first { item in
                if item.isHiddenOrHasHiddenAncestor { return false }
                if item.accessibilityLabel() == "所选公式" { return true }
                return item is NSTextField && String(describing:type(of:item)) == "ContextLabel"
            },"Answer preview")
            let lines = Mirror(reflecting:target).descendant("lines") as? [CTLine] ?? []
            let ends = lines.map { line in
                let range = CTLineGetStringRange(line)
                return range.location + range.length
            }
            let labels = all(popup.contentView!).compactMap { $0 as? NSTextField }.filter { $0.stringValue.hasPrefix("#") }
            var report: [String:Any] = ["state":box(state,in:popup),"syncMs":sync,"settledMs":settled,"liveBytes":delta,
                "controls":all(popup.contentView!).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
                "frame":box(target,in:popup),"ends":ends,"popup":[popup.frame.width,popup.frame.height],
                "titles":labels.map(\.stringValue),"text":(target as? NSTextField)?.stringValue ?? target.toolTip ?? ""]
            if let image = (target as? NSImageView)?.image { report["size"] = [image.size.width,image.size.height] }
            if !measure {
                try target.dataWithPDF(inside:target.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("answer.pdf"))
                try check(popup.makeFirstResponder(disclosure),"Focus disclosure")
                try click(target)
                try check(popup.firstResponder === outer.documentView?.subviews.first,"Answer click should focus list")
                try check(popup.makeFirstResponder(disclosure),"Focus disclosure")
                for _ in 0..<2 {
                    try key(48,characters:"\t",in:popup)
                    try check(popup.firstResponder is NSStackView,"Container Tab")
                }
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:report,options:.sortedKeys)+Data([10]))
            return
        }
        if CommandLine.arguments.contains("--fields") {
            let width = CommandLine.arguments.contains("--narrow") ? 380 : 860
            window.setContentSize(NSSize(width:CGFloat(width),height:727))
            pane.layoutSubtreeIfNeeded()
            refs.performClick(nil)
            let popup = try need(panel(),"Reference list")
            let row: NSView = try node(popup,"ReferenceRow.ref-source")
            let editor: NSTextView = try node(popup,"ReferenceComment.ref-source")
            let disclosure = try need(all(row).compactMap { $0 as? AIItemsDisclosure }.first,"Context")
            let before = heap(), start = ProcessInfo.processInfo.systemUptime
            disclosure.performClick(nil)
            let sync = (ProcessInfo.processInfo.systemUptime-start)*1000
            try await Task.sleep(for:.milliseconds(150))
            popup.contentView?.layoutSubtreeIfNeeded()
            let settled = (ProcessInfo.processInfo.systemUptime-start)*1000
            let delta = heap()-before
            let source = try need(all(row).compactMap { $0 as? NSTextView }.first { !$0.isEditable },"Source")
            let state = try need(all(row).compactMap { $0 as? NSTextField }.first { $0.stringValue == "待提交" },"State")
            let outer: NSScrollView = try node(popup,"ItemsScroll")
            outer.contentView.scroll(to:.zero)
            var report: [String:Any] = ["state":box(state,in:popup),"syncMs":sync,"settledMs":settled,"liveBytes":delta,
                "controls":all(popup.contentView!).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            for (name, field) in [("source",source),("note",editor)] {
                let manager = field.layoutManager!, container = field.textContainer!
                manager.ensureLayout(for:container)
                var lines = [String](), baselines = [CGFloat]()
                manager.enumerateLineFragments(forGlyphRange:NSRange(location:0,length:manager.numberOfGlyphs)) { rect,_,_,range,_ in
                    let chars = manager.characterRange(forGlyphRange:range,actualGlyphRange:nil)
                    lines.append((field.string as NSString).substring(with:chars))
                    baselines.append(rect.minY+manager.location(forGlyphAt:range.location).y+field.textContainerOrigin.y)
                }
                let x = field.textContainerOrigin.x+manager.location(forGlyphAt:0).x
                report[name] = ["frame":box(field.enclosingScrollView!,in:popup),"x":x,"width":field.frame.width,"lines":lines,"y":baselines,
                    "font":field.font?.fontName ?? ""] as [String:Any]
                if !CommandLine.arguments.contains("--legacy") {
                    try field.dataWithPDF(inside:field.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent(name+".pdf"))
                }
            }
            if !CommandLine.arguments.contains("--legacy") {
                try state.dataWithPDF(inside:state.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("state.pdf"))
                for field in [source, editor] {
                    let value = field.string
                    let manager = field.layoutManager!
                    func point(_ index: Int) -> NSPoint {
                        let glyph = manager.glyphIndexForCharacter(at:index)
                        let rect = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
                        let x = field.textContainerOrigin.x + manager.location(forGlyphAt:glyph).x
                        return field.convert(NSPoint(x:x+0.1,y:field.textContainerOrigin.y+rect.midY),to:nil)
                    }
                    let end = value.contains("\n") ? (width == 380 ? 56 : field === source ? 76 : 71) : 9
                    field.scrollRangeToVisible(NSRange(location:0,length:end))
                    for (a,b) in [(6,6),(1,end)] {
                        try check(popup.makeFirstResponder(disclosure),"Disclosure focus")
                        NSApp.postEvent(try event(.leftMouseUp,in:popup,point:point(b)),atStart:true)
                        if a != b { NSApp.postEvent(try event(.leftMouseDragged,in:popup,point:point(b)),atStart:true) }
                        let down = try event(.leftMouseDown,in:popup,point:point(a))
                        NSApp.sendEvent(down)
                        try check(popup.firstResponder === field && field.selectedRange() == NSRange(location:a,length:b-a)
                            && field.string == value,"Selection \(field.selectedRange()), expected \(a)..<\(b), source \(field === source)")
                    }
                }
                try check(popup.makeFirstResponder(source),"Source focus")
                try key(48,characters:"\t",modifiers:.shift,in:popup)
                try check(popup.firstResponder is NSStackView,"Shift Tab from source")
                try check(popup.makeFirstResponder(editor),"Note focus")
                for flags: NSEvent.ModifierFlags in [[],.shift] {
                    // Materialize the expectation before AppKit mutates the bridged text storage.
                    let expected = (editor.string as NSString).replacingCharacters(in:NSRange(location:6,length:0),with:"\t")
                    editor.setSelectedRange(NSRange(location:6,length:0))
                    try key(48,characters:"\t",modifiers:flags,in:popup)
                    try check(popup.firstResponder === editor && editor.string == expected,
                        "Tab \(flags.rawValue), focus \(popup.firstResponder === editor), actual \(editor.string.debugDescription), expected \(expected.debugDescription)")
                }
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:report,options:.sortedKeys)+Data([10]))
            return
        }
        if CommandLine.arguments.contains("--titles") {
            let legacy = CommandLine.arguments.contains("--legacy")
            var samples = [String:Any]()
            window.setContentSize(NSSize(width:860,height:727))
            pane.layoutSubtreeIfNeeded()
            let start = ProcessInfo.processInfo.systemUptime
            let initial = heap()
            refs.performClick(nil)
            let dispatch = (ProcessInfo.processInfo.systemUptime-start)*1000
            let popup = try need(panel(),"Reference list")
            let content = try need(popup.contentView,"Reference surface")
            for width in [860,380,860] {
                let label = samples.isEmpty ? "initial" : width == 380 ? "narrow" : "restored"
                let bytes = samples.isEmpty ? initial : heap()
                let begin = samples.isEmpty ? start : ProcessInfo.processInfo.systemUptime
                window.setContentSize(NSSize(width:CGFloat(width),height:727))
                pane.layoutSubtreeIfNeeded()
                let sync = samples.isEmpty ? dispatch : (ProcessInfo.processInfo.systemUptime-begin)*1000
                try await Task.sleep(for:.milliseconds(130))
                content.layoutSubtreeIfNeeded()
                let views = all(content).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                let settled = (ProcessInfo.processInfo.systemUptime-begin)*1000
                let delta = heap()-bytes
                let names = views.compactMap { $0 as? NSTextField }.filter { $0.stringValue.hasPrefix("#") }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
                let deletes = views.compactMap { $0 as? NSButton }.filter { $0.title == "×" }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
                try check(names.count == 2 && deletes.count == 2,"Missing titles")
                let done = try need(views.compactMap { $0 as? NSButton }.first { $0.title == "完成" },"Done")
                let labels = views.compactMap { $0 as? NSTextField }
                let heading = try need(labels.first { $0.stringValue == "引用与批注 · 2" },"Heading")
                let detail = try need(labels.first { $0.stringValue == "查看上下文" },"Context label")
                let captions: [NSView] = [done,heading,detail]
                let texts = names.map { Mirror(reflecting:$0).descendant("visibleTitle") as? String ?? "" }
                samples[label] = ["syncMs":sync,"settledMs":settled,"liveBytes":delta,
                    "controls":views.filter { $0 is NSControl }.count,"views":views.count,
                    "captions":captions.map { box($0,in:popup) },"titles":names.map { box($0,in:popup) },"text":texts,"buttons":deletes.map { box($0,in:popup) }] as [String:Any]
                if !legacy {
                    let editor: NSTextView = try node(popup,"ReferenceComment.ref-source")
                    let toggle: NSButton = try node(popup,"ReferenceCheck.ref-source")
                    let row: NSView = try node(popup,"ReferenceRow.ref-source")
                    let disclosure = try need(all(row).compactMap { $0 as? AIItemsDisclosure }.first,"Context")
                    try check(names.allSatisfy { $0.toolTip == String($0.stringValue.dropFirst(5)) },"Title tooltip")
                    try check(popup.makeFirstResponder(editor),"Focus editor")
                    try click(names[0])
                    let list = try need(popup.firstResponder as? NSStackView,"Title should focus list")
                    let stops: [NSView] = [list,deletes[0],toggle,disclosure,editor]
                    for stop in stops.dropFirst() {
                        try key(48,characters:"\t",in:popup)
                        try check(popup.firstResponder === stop,"Forward Tab to \(stop)")
                    }
                    try check(popup.makeFirstResponder(disclosure),"Focus disclosure")
                    for stop in stops.dropLast(2).reversed() {
                        try key(48,characters:"\t",modifiers:.shift,in:popup)
                        try check(popup.firstResponder === stop,"Backward Tab to \(stop)")
                    }
                    if label == "initial" {
                        for (i,item) in (names + deletes + captions).enumerated() {
                            try item.dataWithPDF(inside:item.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("title-\(i).pdf"))
                        }
                    }
                }
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:samples,options:.sortedKeys)+Data([10]))
            return
        }
        if CommandLine.arguments.contains("--paths") {
            let legacy = CommandLine.arguments.contains("--legacy")
            var samples = [String:Any]()
            window.setContentSize(NSSize(width:860,height:727))
            pane.layoutSubtreeIfNeeded()
            let start = ProcessInfo.processInfo.systemUptime
            let initial = heap()
            attachments.performClick(nil)
            let dispatch = (ProcessInfo.processInfo.systemUptime-start)*1000
            let popup = try need(panel(),"Attachment list")
            let content = try need(popup.contentView,"Attachment surface")
            try await until("Image file thumbnail") {
                all(content).contains { ($0 as? NSImageView)?.image != nil && !$0.isHiddenOrHasHiddenAncestor }
            }
            for width in [860,380,860] {
                let label = samples.isEmpty ? "initial" : width == 380 ? "narrow" : "restored"
                let bytes = samples.isEmpty ? initial : heap()
                let begin = samples.isEmpty ? start : ProcessInfo.processInfo.systemUptime
                window.setContentSize(NSSize(width:CGFloat(width),height:727))
                pane.layoutSubtreeIfNeeded()
                let sync = samples.isEmpty ? dispatch : (ProcessInfo.processInfo.systemUptime-begin)*1000
                try await Task.sleep(for:.milliseconds(130))
                content.layoutSubtreeIfNeeded()
                let views = all(content).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
                let settled = (ProcessInfo.processInfo.systemUptime-begin)*1000
                let delta = heap()-bytes
                let paths = views.compactMap { $0 as? AIAttachmentPathLabel }.sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
                let buttons = views.compactMap { $0 as? NSButton }.filter { $0.title == "×" }.sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
                try check(paths.count == 4 && buttons.count == 4,"Missing paths")
                let widths = paths.map { Mirror(reflecting:$0).descendant("segmentWidths") as? [CGFloat] ?? [] }
                samples[label] = ["syncMs":sync,"settledMs":settled,"liveBytes":delta,
                    "controls":views.filter { $0 is NSControl }.count,"views":views.count,
                    "window":[popup.frame.width,popup.frame.height],"paths":paths.map { box($0,in:popup) },
                    "segments":widths,"text":paths.map(\.displayedPath),"buttons":buttons.map { box($0,in:popup) }] as [String:Any]
                if !legacy {
                    try check(paths.allSatisfy { $0.toolTip == $0.fullPath && $0.superview?.toolTip == $0.fullPath },"Tooltip lost path")
                    try check(paths[1].displayedPath.hasSuffix("…") && paths[2].displayedPath.hasSuffix("\\OK\\") &&
                        paths[3].displayedPath.hasSuffix("复核End\\") && paths[3].displayedPath.contains("\\…"),"Path clipping: \(paths.map(\.displayedPath))")
                    try matches([widths[3][0]], [min(34, AIBranchNavigationTypography.advance("C:\\X",size:13))])
                    try matches([box(paths[0],in:popup)[0]],[79])
                    try matches([box(paths[1],in:popup)[2]],[width==860 ? 403.11 : 279.11])
                    for i in paths.indices {
                        let frame = box(paths[i],in:popup)
                        let remove = box(buttons[i],in:popup)
                        try matches([frame[1]+frame[3]/2],[remove[1]+remove[3]/2])
                        try click(paths[i])
                        try check(popup.firstResponder is NSStackView && panel() === popup,"Filename click left list")
                        if label == "initial" {
                            try paths[i].dataWithPDF(inside:paths[i].bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("path-\(i).pdf"))
                        }
                    }
                }
            }
            if !legacy {
                let paths = all(content).compactMap { $0 as? AIAttachmentPathLabel }
                let visible = paths.map(\.displayedPath)
                for dark in [false,true] {
                    pane.applyTheme(dark:dark)
                    try await Task.sleep(for:.milliseconds(50))
                    try check(paths.map(\.displayedPath) == visible, "Theme changed path clipping")
                    for (i,path) in paths.enumerated() {
                        try path.dataWithPDF(inside:path.bounds).write(to:URL(fileURLWithPath:root)
                            .appendingPathComponent("ink-\(dark)-\(i).pdf"))
                    }
                }
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:samples,options:.sortedKeys)+Data([10]))
            return
        }
        if CommandLine.arguments.contains("--pasted") {
            let narrow = CommandLine.arguments.contains("--narrow")
            let grouped = CommandLine.arguments.contains("--grouped")
            let previous = CommandLine.arguments.contains("--legacy")
            window.setContentSize(NSSize(width:narrow ? 380 : 860,height:727))
            pane.layoutSubtreeIfNeeded()
            let bytes = heap()
            let start = ProcessInfo.processInfo.systemUptime
            attachments.performClick(nil)
            let sync = (ProcessInfo.processInfo.systemUptime-start)*1000
            let popup = try need(panel(),"Attachment window")
            let body = try need(popup.contentView,"Attachment content")
            func pictures() -> [NSImageView] {
                all(body).compactMap { $0 as? NSImageView }.filter { $0.accessibilityLabel() == "粘贴的图片" }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
            }
            func buttons() -> [NSButton] {
                all(body).compactMap { $0 as? NSButton }.filter { $0.title == "×" }
                    .sorted { box($0,in:popup)[1] < box($1,in:popup)[1] }
            }
            if !previous { try await until("Two pasted images") { pictures().count == 2 } }
            try await Task.sleep(for:.milliseconds(130))
            body.layoutSubtreeIfNeeded()
            let views = all(body).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
            let settled = (ProcessInfo.processInfo.systemUptime-start)*1000
            let cost = heap()-bytes
            let frames = pictures().map { box($0,in:popup) }
            let removes = buttons().map { box($0,in:popup) }
            let output:[String:Any] = ["syncMs":sync,"settledMs":settled,"liveBytes":cost,
                "controls":views.filter { $0 is NSControl }.count,"views":views.count,
                "window":[popup.frame.width,popup.frame.height],"pictures":frames,"remove":removes]
            if CommandLine.arguments.contains("--origin") {
                let labels = all(body).compactMap { $0 as? AIInlineReferenceRow.ContextLabel }
                let origin = try need(labels.first { $0.stringValue.contains("file1") }, "Exercise source")
                for dark in [false,true] {
                    pane.applyTheme(dark:dark)
                    try await Task.sleep(for:.milliseconds(50))
                    try check(origin.textColor == Palette(dark:dark).chatMuted, "Exercise origin color")
                    try matches(box(origin,in:popup), [35,73.58,narrow ? 306 : 430,34.58])
                    try matches(removes[0],[narrow ? 317.11 : 441.11,112.16,20.89,19.29])
                    try origin.dataWithPDF(inside:origin.bounds).write(to:URL(fileURLWithPath:root)
                        .appendingPathComponent("origin-\(dark).pdf"))
                }
            }
            if !previous {
                let clip: NSScrollView = try node(popup, "ItemsScroll")
                try matches([clip.contentView.bounds.width],[narrow ? 330 : 454])
                let title = try need(all(body).compactMap { $0 as? AIItemsLabel }.first { $0.stringValue == "粘贴的图片" }, "Picture title")
                for dark in [false,true] {
                    pane.applyTheme(dark: dark)
                    try await Task.sleep(for: .milliseconds(50))
                    try matches(box(title,in:popup),[35,73.58,clip.contentView.bounds.width - 24,17.29])
                    try check(title.textColor == Palette(dark: dark).chatInk, "Picture title color")
                    try title.dataWithPDF(inside:title.bounds).write(to:URL(fileURLWithPath:root)
                        .appendingPathComponent("title-\(dark).pdf"))
                }
                let survivor = pictures()[1]
                let checkBox: NSButton = try node(popup,"AttachmentCheck.pasted-0")
                let done = try need(all(body).compactMap { $0 as? NSButton }.first { $0.title == "完成" },"Done")
                try matches(box(checkBox,in:popup),[15,73.58,20,14])
                try matches(frames[0],[35,96.87,226.15,140])
                try matches(removes[0],[narrow ? 319.11 : 443.11,96.87,18.89,19.29])
                let nextY:CGFloat = grouped ? 242.87 : 273.16
                try matches(frames[1],[35,nextY,narrow ? 281.11 : 405.11,narrow ? 28.11 : 40.51],tolerance:1.1)
                try matches(removes[1],[narrow ? 319.11 : 443.11,nextY,18.89,19.29],tolerance:1.1)
                if !grouped { try matches([popup.frame.height],[narrow ? 323.27 : 335.67],tolerance:1.5) }
                try click(pictures()[0])
                try check(popup.firstResponder is NSStackView && NSApp.modalWindow == nil,"Picture took focus")
                try check(popup.makeFirstResponder(done),"Completion focus")
                var focus = [NSResponder?]()
                for _ in 0..<(grouped ? 7 : 10) {
                    try key(48,characters:"\t",in:popup)
                    focus.append(popup.firstResponder)
                }
                try check(focus[0] is NSStackView && focus[1] === checkBox && focus[2] is NSStackView &&
                          focus[3] is NSStackView && focus[4] === buttons()[0] && focus[focus.count-2] === buttons()[1] &&
                          focus.last! === done,"Attachment tab stops")
                if narrow {
                    try click(checkBox)
                    try await until("Uncheck persisted") { try await stored(root).attachments.first?.selected == false }
                }
                if grouped {
                    try check(popup.makeFirstResponder(buttons()[0]), "Focus image remove")
                    try key(36,characters:"\r",in:popup)
                } else { try click(buttons()[0]) }
                try await until("First picture removed") { attachments.title == "附件 · 1" && pictures().count == 1 }
                try await Task.sleep(for:.milliseconds(130))
                try matches(box(pictures()[0],in:popup),[35,96.87,narrow ? 281.11 : 405.11,narrow ? 28.11 : 40.51])
                try check(window.firstResponder === window && panel() === popup, "Removal stole owner focus")
                try check(pictures()[0] === survivor,"Surviving image was reloaded")
                let saved = try await stored(root)
                try check(saved.attachments.first?.selected == !(narrow && grouped) && popup.firstResponder === popup,"Selection or focus changed")
                try click(buttons()[0])
                try await until("Empty list") { attachments.title == "附件 · 0" && abs(popup.frame.height - 82.58) < 1 }
                let empty = try await stored(root)
                try check(empty.attachments.isEmpty && pane.draft == "主草稿不动" && panel() === popup && popup.firstResponder === popup,"Lost draft or popup")
                if grouped && !narrow {
                    try click(done)
                    let board = NSPasteboard.withUniqueName()
                    defer { board.releaseGlobally() }
                    let bytes = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("comment.png"))
                    let composer = try need(all(pane).compactMap { $0 as? AIComposer }.first,"Composer")
                    try check(board.setData(bytes,forType:.png) && composer.acceptPastedAttachments(board),"PNG paste failed")
                    try await until("Clipboard badge") { attachments.title == "附件 · 1" }
                    attachments.performClick(nil)
                    try await until("Clipboard picture") {
                        panel()?.contentView.map(all)?.contains { $0 is NSImageView && $0.accessibilityLabel() == "粘贴的图片" } == true
                    }
                    try check(pane.draft == "主草稿不动","Paste changed draft")
                }
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:output,options:.sortedKeys) + Data([10]))
            return
        }
        if CommandLine.arguments.contains("--measure-only") {
            var values: [String:[String:Double]] = [:]
            for (name, button) in [("references",refs),("attachments",attachments)] {
                let bytes = heap()
                let start = ProcessInfo.processInfo.systemUptime
                button.performClick(nil)
                let synchronous = (ProcessInfo.processInfo.systemUptime-start)*1000
                try await Task.sleep(for:.milliseconds(130))
                pane.layoutSubtreeIfNeeded()
                let floating = try need(panel(), "Missing measured popup")
                floating.contentView?.layoutSubtreeIfNeeded()
                let views = floating.contentView.map(all) ?? []
                let controls = views.filter { node in
                    guard node is NSControl, !node.isHiddenOrHasHiddenAncestor, !node.visibleRect.isEmpty else { return false }
                    var parent = node.superview
                    while let view = parent { if view is NSControl { return false }; parent = view.superview }
                    return true
                }
                values[name] = ["syncMs":synchronous,"settledMs":(ProcessInfo.processInfo.systemUptime-start)*1000,
                    "liveBytes":Double(heap()-bytes),"controls":Double(controls.count)]
                if name == "references" {
                    let row: NSView = try node(floating, "ReferenceRow.ref-source")
                    let toggle = try need(all(row).compactMap { $0 as? AIItemsDisclosure }.first, "Context")
                    let comment: AICommentTextView = try node(floating, "ReferenceComment.ref-source")
                    let png = try Data(contentsOf: URL(fileURLWithPath:root).appendingPathComponent("comment.png"))
                    func measure(_ phase:String, save:Bool = false, _ action:() -> Void) async throws {
                        let initial = heap()
                        let begin = ProcessInfo.processInfo.systemUptime
                        action()
                        let delay = (ProcessInfo.processInfo.systemUptime - begin) * 1000
                        if save { try await controller.flushForHistory() }
                        try await Task.sleep(for: .milliseconds(130))
                        floating.contentView?.layoutSubtreeIfNeeded()
                        let count = all(floating.contentView!).filter { node in
                            guard node is NSControl, !node.isHiddenOrHasHiddenAncestor, !node.visibleRect.isEmpty else { return false }
                            var parent = node.superview
                            while let view = parent { if view is NSControl { return false }; parent = view.superview }
                            return true
                        }.count
                        values[phase] = ["syncMs":delay,"settledMs":(ProcessInfo.processInfo.systemUptime-begin)*1000,
                            "liveBytes":Double(heap()-initial),"controls":Double(count)]
                    }
                    let pdfRow: NSView = try node(floating,"ReferenceRow.ref-pdf")
                    let pdfToggle = try need(all(pdfRow).compactMap { $0 as? AIItemsDisclosure }.first,"PDF context")
                    let outer: NSScrollView = try node(floating,"ItemsScroll")
                    let startPDF = ProcessInfo.processInfo.systemUptime
                    let initialPDF = heap()
                    pdfToggle.performClick(nil)
                    let syncPDF = (ProcessInfo.processInfo.systemUptime - startPDF)*1000
                    func snapshots() -> [NSImageView] {
                        all(pdfRow).compactMap { $0 as? NSImageView }.filter {
                            $0.accessibilityLabel() == "所选 PDF 区域" || $0.accessibilityLabel()?.hasPrefix("查看图片 · PDF 第") == true
                        }.sorted { box($0,in:floating)[1] < box($1,in:floating)[1] }
                    }
                    try await until("four PDF pictures mounted") { snapshots().count == 4 }
                    try await Task.sleep(for:.milliseconds(130))
                    outer.contentView.scroll(to:NSPoint(x:0,y:174))
                    floating.contentView?.layoutSubtreeIfNeeded()
                    let picture = try need(snapshots().first,"Large picture")
                    func visible(_ root:NSView) -> Double {
                        Double(all(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)
                    }
                    let shown = visible(floating.contentView!)
                    values["pdf"] = ["syncMs":syncPDF,"settledMs":(ProcessInfo.processInfo.systemUptime-startPDF)*1000,
                        "liveBytes":Double(heap()-initialPDF),"controls":shown]
                    let startClick = ProcessInfo.processInfo.systemUptime
                    let clickBytes = heap()
                    var modalControls = 0.0, openTime = 0.0, openHeap = 0
                    let timer = Timer(timeInterval:0,repeats:false) { _ in
                        MainActor.assumeIsolated {
                            guard let modal = NSApp.modalWindow else { return }
                            openTime = (ProcessInfo.processInfo.systemUptime-startClick)*1000
                            openHeap = heap()-clickBytes
                            modalControls = visible(modal.contentView!)
                            modal.performClose(nil)
                        }
                    }
                    RunLoop.main.add(timer,forMode:.modalPanel)
                    try click(picture)
                    timer.invalidate()
                    let supportsPreview = picture.accessibilityLabel() != "所选 PDF 区域"
                    try check((modalControls > 0) == supportsPreview,"Missing PDF preview")
                    let syncClick = (ProcessInfo.processInfo.systemUptime-startClick)*1000
                    try await Task.sleep(for:.milliseconds(130))
                    try check(panel() === floating && outer.contentView.bounds.minY == 174,"Preview moved the popup")
                    values["preview"] = ["syncMs":syncClick,"settledMs":(ProcessInfo.processInfo.systemUptime-startClick)*1000,
                        "liveBytes":Double(heap()-clickBytes),"controls":modalControls,"openMs":openTime,"openBytes":Double(openHeap)]
                    outer.contentView.scroll(to:.zero)
                    pdfToggle.performClick(nil)
                    try await Task.sleep(for:.milliseconds(130))
                    try await measure("expand") { toggle.performClick(nil) }
                    toggle.performClick(nil)
                    try await Task.sleep(for:.milliseconds(130))
                    try focusEditor(comment,in:floating)
                    try await measure("twoLines",save:true) {
                        comment.insertText("\n第二行", replacementRange:NSRange(location:(comment.string as NSString).length,length:0))
                    }
                    try await measure("paste",save:true) { comment.pasteImage?(png) }
                    let saved = try await stored(root)
                    try check(saved.references.first?.imageCount == 1,"Missing persisted picture")
                }
                try need(views.compactMap { $0 as? NSButton }.first { $0.title == "完成" }, "Completion").performClick(nil)
            }
            let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }
        var geometry: [String:Any] = [:]
        refs.performClick(nil)
        let referencePanel = try need(panel(), "Reference popup window")
        try check(window.firstResponder === refs && !referencePanel.isKeyWindow,
                  "Opening moved key target: owner \(String(describing:window.firstResponder)), panel \(referencePanel.isKeyWindow)")
        try key(48, characters: "\t", in: window)
        try check(window.firstResponder === attachments && panel() === referencePanel, "Tab out of References did not reach Attachments")
        try key(48, characters: "\t", modifiers: .shift, in: window)
        try check(window.firstResponder === refs, "Shift+Tab back did not reach References")
        try key(48, characters: "\t", modifiers: .shift, in: window)
        try check((window.firstResponder as? NSButton)?.accessibilityLabel() == "会话权限" && panel() === referencePanel, "Shift+Tab did not reach permission")
        try key(48, characters: "\t", in: window)
        try check(window.firstResponder === refs, "Tab did not return to reference anchor")

        let first: NSTextView = try node(referencePanel, "ReferenceComment.ref-source")
        let second: NSTextView = try node(referencePanel, "ReferenceComment.ref-pdf")
        let checkBox: NSButton = try node(referencePanel, "ReferenceCheck.ref-source")
        let firstRow: NSView = try node(referencePanel, "ReferenceRow.ref-source")
        let secondRow: NSView = try node(referencePanel, "ReferenceRow.ref-pdf")
        let scroll: NSScrollView = try node(referencePanel, "ItemsScroll")
        let comment1 = try need(first.enclosingScrollView, "First comment clip")
        let comment2 = try need(second.enclosingScrollView, "Second comment clip")
        referencePanel.contentView?.layoutSubtreeIfNeeded()
        func outline(_ view: NSView) -> CALayer? {
            view.layer?.sublayers?.first { $0.name == "TeXeed.AI.ReferenceCommentBorder" }
        }
        let normal = Palette(dark: true).line.cgColor
        try check(outline(comment1)?.borderColor == normal && outline(comment1)?.frame == comment1.bounds,
                  "Missing initial border \(String(describing:outline(comment1))) \(comment1.bounds)")
        let focusBorder = Palette(dark:true).practiceFieldFocus.cgColor
        let hoverBorder = NSColor(srgbRed:126/255, green:180/255, blue:234/255, alpha:1).cgColor
        func pointer(_ type: NSEvent.EventType, target: NSView? = nil) throws {
            let event = try need(NSEvent.enterExitEvent(with:type, location:.zero, modifierFlags:[],
                timestamp:0, windowNumber:referencePanel.windowNumber, context:nil,
                eventNumber:0, trackingNumber:0, userData:nil), "Field pointer event")
            if type == .mouseEntered { (target ?? comment1).mouseEntered(with:event) }
            else { (target ?? comment1).mouseExited(with:event) }
        }
        try pointer(.mouseEntered)
        try check(outline(comment1)?.borderColor == hoverBorder && outline(comment1)?.cornerRadius == 0 &&
                  outline(comment1)?.borderWidth == 1 && outline(comment2)?.borderColor == normal, "Comment hover or geometry")
        try pointer(.mouseExited)
        try check(outline(comment1)?.borderColor == normal, "Comment exit")
        referencePanel.contentView?.layoutSubtreeIfNeeded()
        geometry["references"] = ["window":[referencePanel.frame.width, referencePanel.frame.height],
            "scroll":box(scroll,in:referencePanel),"row1":box(firstRow,in:referencePanel),"row2":box(secondRow,in:referencePanel),
            "check":box(checkBox,in:referencePanel),"comment1":box(comment1,in:referencePanel),"comment2":box(comment2,in:referencePanel)]
        try matches(box(checkBox,in:referencePanel), [16,79.23,20,14])
        try matches(box(comment1,in:referencePanel), [16,123.16,448,30.25])
        try matches(box(comment2,in:referencePanel), [16,212.99,448,30.25])
        try matches([referencePanel.frame.height], [266.24], tolerance: 1.1)
        func verifySnapshots() async throws {
            let pdf = try need(all(secondRow).compactMap { $0 as? AIItemsDisclosure }.first, "PDF disclosure")
            pdf.performClick(nil)
            try await until("Four selected regions") {
                all(secondRow).compactMap { $0 as? NSImageView }.filter { $0.accessibilityLabel()?.hasPrefix("查看图片 · PDF 第") == true }.count == 4
            }
            try await Task.sleep(for: .milliseconds(130))
            let captions = all(secondRow).compactMap { $0 as? NSTextField }.filter { $0.stringValue.hasPrefix("PDF 第") }
                .sorted { box($0,in:referencePanel)[1] < box($1,in:referencePanel)[1] }
            try check(captions.map(\.stringValue) == ["PDF 第 3 页","PDF 第 2 页","PDF 第 2 页","PDF 第 1 页"], "PDF captions")
            let pictures = all(secondRow).compactMap { $0 as? NSImageView }.filter { $0.accessibilityLabel()?.hasPrefix("查看图片 · PDF 第") == true }
                .sorted { box($0,in:referencePanel)[1] < box($1,in:referencePanel)[1] }
            for (caption,picture) in zip(captions,pictures).dropFirst() {
                try matches([box(picture,in:referencePanel)[1] - box(caption,in:referencePanel)[1],picture.bounds.height,picture.bounds.width,box(picture,in:referencePanel)[0]],[17.29,140,315,75.5],tolerance:1)
            }
            let pdfImage = pictures[0]
            try matches([pdfImage.bounds.width,pdfImage.bounds.height],[224.36,140],tolerance:0.45)
            geometry["thumbnail"] = box(pdfImage,in:referencePanel)
            let title = "PDF 第 3 页圈选区域"
            try check(pdfImage.accessibilityLabel() == "查看图片 · " + title && pdfImage.toolTip == nil, "Snapshot label")
            scroll.contentView.scroll(to: NSPoint(x:0,y:174))
            let point = pdfImage.convert(NSPoint(x:pdfImage.bounds.midX,y:pdfImage.bounds.midY),to:nil)
            try check(pdfImage.visibleRect.contains(pdfImage.convert(point,from:nil)), "Snapshot not visible")
            if foreground { referencePanel.makeKey() }
            _ = referencePanel.makeFirstResponder(first)
            NSApp.sendEvent(try event(.leftMouseDown,in:referencePanel,point:point))
            try check(NSApp.modalWindow == nil && referencePanel.firstResponder is NSStackView, "Mouse down did not focus list")
            func verifyModal(_ launch: () throws -> Void) throws {
                var result: Result<Void, Error>?
                let timer = Timer(timeInterval:0.03,repeats:false) { _ in
                    MainActor.assumeIsolated {
                        result = Result {
                            let modal = try need(NSApp.modalWindow,"Missing preview")
                            if foreground {
                                try check(modal.isKeyWindow && !window.isKeyWindow && !referencePanel.isKeyWindow, "Preview must own key focus")
                                geometry["modalKey"] = modal.isKeyWindow
                            }
                            try check(modal.parent === referencePanel && modal.title == title, "Wrong snapshot owner or title")
                            try check((modal.firstResponder as? NSButton)?.title == "关闭","Wrong initial focus")
                            let nodes = all(try need(modal.contentView,"Preview surface"))
                            let viewport = try need(nodes.compactMap { $0 as? NSScrollView }.first,"Snapshot viewport")
                            let full = try need(viewport.documentView?.subviews.compactMap { $0 as? NSImageView }.first,"Full image")
                            let toolbar = try need(nodes.first { $0.accessibilityIdentifier() == "TeXeed.AI.ImagePreview.Toolbar" },"Toolbar")
                            let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
                            let percent = try need(toolbar.subviews.compactMap { $0 as? NSTextField }.first,"Scale")
                            try check(buttons.map(\.title) == ["−","+","适应","100%","关闭"],"Toolbar order")
                            let fit = full.frame.size
                            geometry["pdfImage"] = ["toolbar":box(toolbar,in:modal),"viewport":box(viewport,in:modal),
                                "fit":[fit.width,fit.height],"window":[modal.frame.width,modal.frame.height]]
                            try matches([modal.frame.width,modal.frame.height],[1000,720])
                            try matches([viewport.bounds.width,viewport.bounds.height],[955,603.26])
                            try matches([fit.width,fit.height],[953,595.63])
                            try check(percent.stringValue == "60%" && !viewport.hasVerticalScroller && !viewport.hasHorizontalScroller,"Initial fit")
                            buttons[1].performClick(nil)
                            try matches([viewport.contentView.frame.width,viewport.contentView.frame.height,full.frame.width],[941,591.26,1191.25])
                            buttons[0].performClick(nil)
                            try check(percent.stringValue == "60%" && viewport.hasVerticalScroller && viewport.hasHorizontalScroller,"Manual zoom rails")
                            buttons[2].performClick(nil)
                            try check(!viewport.hasVerticalScroller && !viewport.hasHorizontalScroller,"Fit retained rails")
                            buttons[3].performClick(nil)
                            try matches([full.frame.width,full.frame.height],[1600,1000])
                            try key(53,characters:"\u{1b}",in:modal)
                        }
                        if case .failure = result { NSApp.stopModal() }
                    }
                }
                RunLoop.main.add(timer,forMode:.modalPanel)
                defer { timer.invalidate() }
                try launch()
                try need(result,"Snapshot never opened").get()
                try check(NSApp.modalWindow == nil && referencePanel.firstResponder === pdfImage,"Esc did not return focus")
            }
            try verifyModal { NSApp.sendEvent(try event(.leftMouseUp,in:referencePanel,point:point)) }
            try await Task.sleep(for:.milliseconds(850))
            try check(panel() === referencePanel && pdf.expanded && referencePanel.firstResponder === pdfImage,"Lost popup or snapshot focus")
            try matches([scroll.contentView.bounds.minY],[174])
            if foreground {
                try check(referencePanel.isKeyWindow && NSApp.keyWindow === referencePanel, "Missing panel key focus after Escape")
                geometry["returnedKey"] = referencePanel.isKeyWindow
                geometry["offsetAfterEscape"] = scroll.contentView.bounds.minY
            }
            try verifyModal { try key(49,characters:" ",in:referencePanel) }
            try matches([scroll.contentView.bounds.minY],[174])
        }
        if foreground {
            geometry["ownerKey"] = window.isKeyWindow
            try await verifySnapshots()
            let json = try JSONSerialization.data(withJSONObject: geometry, options: [.sortedKeys])
            FileHandle.standardOutput.write(json + Data([10]))
            return
        }
        let comment = try need(first as? AICommentTextView, "Inline comment")
        try focusEditor(comment, in:referencePanel)
        var heights = [CGFloat]()
        for (lines, expected) in [(2,46.50),(10,140.0),(1,30.25)] {
            let input = lines == 1 ? "源码批注" : Array(repeating:"行",count:lines).joined(separator:"\n")
            comment.insertText(input,replacementRange:NSRange(location:0,length:(comment.string as NSString).length))
            try await Task.sleep(for:.milliseconds(90))
            if lines == 10 {
                window.setContentSize(NSSize(width:860,height:727))
                try await Task.sleep(for:.milliseconds(160))
                try check(!comment1.hasVerticalScroller, "Comment scrollbar should be hidden")
                scroll.contentView.scroll(to:.zero)
                comment1.contentView.scroll(to:.zero)
                let wheel = try need(CGEvent(scrollWheelEvent2Source:nil, units:.pixel, wheelCount:1, wheel1:-48, wheel2:0, wheel3:0), "Comment wheel")
                let event = try need(NSEvent(cgEvent:wheel), "Comment wheel event")
                comment1.scrollWheel(with:event)
                try await Task.sleep(for:.milliseconds(90))
                let offset = comment1.contentView.bounds.minY
                try matches([offset,scroll.contentView.bounds.minY],[36.5,0],tolerance:1)
                comment1.scrollWheel(with:event)
                try await Task.sleep(for:.milliseconds(90))
                try matches([scroll.contentView.bounds.minY],[34.96],tolerance:1.1)
                geometry["commentScroll"] = [offset, scroll.contentView.bounds.minY]
                window.setContentSize(NSSize(width:700,height:575))
                try await Task.sleep(for:.milliseconds(140))
                scroll.contentView.scroll(to:.zero)
            }
            heights.append(comment1.bounds.height)
            try matches([comment1.bounds.height],[expected])
        }
        geometry["heights"] = heights
        let commentData = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("comment.png"))
        let other = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("thumb.png"))
        let selection = comment.selectedRange()
        comment.pasteImage?(commentData)
        comment.pasteImage?(other)
        try await controller.flushForHistory()
        try await Task.sleep(for:.milliseconds(130))
        func pictures() -> [NSImageView] {
            all(firstRow).compactMap { $0 as? NSImageView }.filter { $0.accessibilityLabel() == "批注图片" }
                .sorted { box($0,in:referencePanel)[1] < box($1,in:referencePanel)[1] }
        }
        func removals() -> [NSButton] {
            all(firstRow).compactMap { $0 as? NSButton }.filter { $0.toolTip == "移除此图片" }
                .sorted { box($0,in:referencePanel)[1] < box($1,in:referencePanel)[1] }
        }
        try check(pictures().count == 2 && removals().count == 2, "Missing comment pictures")
        try check(removals().allSatisfy { $0 is AIItemsButton && $0.contentTintColor == Palette(dark:true).chatInk },
                  "Comment picture controls lost item-button styling")
        for (name, view) in [("editor", comment as NSView), ("remove", removals()[0] as NSView)] {
            try view.dataWithPDF(inside:view.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent(name + ".pdf"))
        }
        try check(referencePanel.firstResponder === comment && comment.selectedRange() == selection,"Paste moved focus or caret")
        geometry["pictures"] = (pictures() as [NSView] + removals()).map { box($0,in:referencePanel) }
        try matches(box(pictures()[0],in:referencePanel),[16,159.41,226.15,140])
        try matches(box(pictures()[1],in:referencePanel),[16,305.41,315,140])
        try matches(box(removals()[0],in:referencePanel),[428.11,159.41,18.89,19.29])
        try click(pictures()[0])
        try check(referencePanel.firstResponder is NSStackView && panel() === referencePanel, "Picture should focus outer list")
        try click(removals()[0])
        try check(referencePanel.firstResponder === referencePanel, "Removal must clear keyboard focus")
        try await controller.flushForHistory()
        try await Task.sleep(for:.milliseconds(120))
        try check(panel() === referencePanel, "Single removal dismissed popup")
        try check(pictures().count == 1, "After first deletion: \(pictures().count) pictures")
        try matches(box(pictures()[0],in:referencePanel),[16,159.41,315,140])
        refs.performClick(nil)
        refs.performClick(nil)
        try await until("Reloaded one comment picture") { pictures().count == 1 }
        try await Task.sleep(for:.milliseconds(130))
        try matches(box(pictures()[0],in:referencePanel),[16,159.41,315,140])
        try click(removals()[0])
        try await controller.flushForHistory()
        try await Task.sleep(for:.milliseconds(110))
        let wide = try Data(contentsOf: URL(fileURLWithPath:root).appendingPathComponent("wide.png"))
        comment.pasteImage?(wide)
        try await controller.flushForHistory()
        try await Task.sleep(for:.milliseconds(130))
        let beforeResize = try need(pictures().first,"Wide image")
        try matches(box(beforeResize,in:referencePanel),[16,159.41,409.11,40.91])
        geometry["wide"] = box(beforeResize,in:referencePanel)
        window.setContentSize(NSSize(width:380,height:575))
        try await Task.sleep(for:.milliseconds(180))
        geometry["narrow"] = box(beforeResize,in:referencePanel)
        try matches(box(beforeResize,in:referencePanel),[16,159.41,285.11,28.51])
        try click(removals()[0])
        window.setContentSize(NSSize(width:700,height:575))
        try await controller.flushForHistory()
        try await Task.sleep(for:.milliseconds(130))
        let cleared = try await stored(root)
        try check(cleared.references[0].imageCount == 0 && cleared.references[0].text == "源码批注" && pane.draft == "主草稿不动","Removing pictures changed draft")
        try matches(box(comment2,in:referencePanel),[16,212.99,448,30.25])
        let toggle = try need(all(firstRow).compactMap { $0 as? AIItemsDisclosure }.first, "Source disclosure")
        if !CommandLine.arguments.contains("--long") {
            pane.applyTheme(dark:false)
            try await Task.sleep(for:.milliseconds(50))
        }
        try check(referencePanel.makeFirstResponder(checkBox), "Checkbox before disclosure")
        try key(48,characters:"\t",in:referencePanel)
        try check(referencePanel.firstResponder === toggle, "Tab to context")
        try key(36,characters:"\r",in:referencePanel)
        try await Task.sleep(for: .milliseconds(150))
        try check(referencePanel.firstResponder === toggle && toggle.expanded, "Enter moved focus")
        try toggle.dataWithPDF(inside:toggle.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("toggle.pdf"))
        referencePanel.contentView?.layoutSubtreeIfNeeded()
        if CommandLine.arguments.contains("--long") {
            let original = try need(all(firstRow).compactMap { $0 as? NSTextView }.first { !$0.isEditable && $0.string.contains("第20行") }, "Long source")
            let inner = try need(original.enclosingScrollView, "Long clip")
            try matches([inner.bounds.height,inner.contentView.bounds.minY],[140,0])
            try check(original.bounds.height > 340 && inner.verticalScroller?.isHidden == false, "Missing source overflow: \(original.bounds)")
            let rail = try need(inner.verticalScroller as? AIStableScrollRail, "Source rail")
            try matches([rail.frame.minX,rail.frame.minY,rail.frame.width,rail.frame.height],[inner.bounds.width-15,1,14,138],tolerance:0.3)
            try matches([rail.rect(for:.knob).height],[max(24,138*126/(original.bounds.height-14))])
            let below = rail.convert(NSPoint(x:7,y:100),to:nil)
            NSApp.postEvent(try event(.leftMouseUp,in:referencePanel,point:below),atStart:true)
            rail.mouseDown(with:try event(.leftMouseDown,in:referencePanel,point:below))
            try matches([inner.contentView.bounds.minY,scroll.contentView.bounds.minY],[126,0])
            try check(referencePanel.makeFirstResponder(original), "Source page focus")
            let selected = NSRange(location:141,length:3)
            let sourceText = try need(original as? AIInlineReferenceRow.SourceText,"Source view")
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("原内容",forType:.string)
            original.setSelectedRange(NSRange(location:2,length:0))
            sourceText.copySelection(to:board)
            try check(board.string(forType:.string) == "原内容","Empty copy cleared clipboard")
            original.setSelectedRange(selected)
            let before = original.string
            sourceText.copySelection(to:board)
            try check(board.string(forType:.string) == (before as NSString).substring(with:selected),"Copy included other text")
            for (code,chars) in [(7,"x"),(9,"v"),(36,"\r"),(53,"\u{1b}")] {
                try key(UInt16(code),characters:chars,modifiers:code < 10 ? .control : [],in:referencePanel)
                try check(original.string == before && original.selectedRange() == selected &&
                          referencePanel.firstResponder === original && panel() === referencePanel, "Read-only key \(code)")
            }
            inner.contentView.scroll(to:NSPoint(x:0,y:304))
            scroll.contentView.scroll(to:NSPoint(x:0,y:48))
            for (code,control,y) in [(115,false,304),(119,false,304),(116,false,304),(121,false,304),
                                     (115,true,304),(119,true,304),(121,true,430),(116,true,304),(116,true,178)] {
                try key(UInt16(code),characters:"",modifiers:control ? [.control,.function] : .function,in:referencePanel)
                try matches([inner.contentView.bounds.minY,scroll.contentView.bounds.minY],[CGFloat(y),48])
                try check(referencePanel.firstResponder === original && original.selectedRange() == selected, "Page moved selection")
            }
            scroll.contentView.scroll(to:.zero)
            inner.contentView.scroll(to:.zero)
            let cg = try need(CGEvent(scrollWheelEvent2Source:nil, units:.pixel, wheelCount:1, wheel1:-48, wheel2:0, wheel3:0), "Wheel")
            let wheel = try need(NSEvent(cgEvent:cg), "Native wheel")
            inner.scrollWheel(with:wheel)
            try await Task.sleep(for:.milliseconds(100))
            try matches([inner.contentView.bounds.minY,scroll.contentView.bounds.minY],[48,0])
            try check(rail.active, "Rail did not light up")
            try matches([rail.rect(for:.knob).minY],[6],tolerance:0.3)
            try await Task.sleep(for:.milliseconds(190))
            inner.scrollWheel(with:wheel)
            try await Task.sleep(for:.milliseconds(300))
            try check(rail.active, "Second movement did not extend activity")
            try await Task.sleep(for:.milliseconds(270))
            try check(!rail.active, "Rail stayed active")
            try matches([inner.contentView.bounds.minY],[96])
            inner.contentView.scroll(to:NSPoint(x:0,y:original.bounds.height-inner.contentView.bounds.height))
            inner.scrollWheel(with:wheel)
            try await Task.sleep(for:.milliseconds(100))
            try matches([scroll.contentView.bounds.minY],[48])
            inner.contentView.scroll(to: NSPoint(x:0,y:48))
            scroll.contentView.scroll(to: NSPoint(x:0,y:36))
            refs.performClick(nil)
            try check(panel() == nil,"Dismiss for reopen")
            refs.performClick(nil)
            try await Task.sleep(for:.milliseconds(150))
            try check(toggle.expanded && panel() === referencePanel, "Expansion lost")
            try matches([inner.contentView.bounds.minY,scroll.contentView.bounds.minY],[48,36])
            print("{\"sourceHeight\":\(original.bounds.height),\"inner\":48,\"outer\":36}")
            return
        }
        let source = try need(all(firstRow).compactMap { $0 as? NSTextView }.first { !$0.isEditable && $0.string == "合成源文" }, "Read-only source")
        let state = try need(all(firstRow).compactMap { $0 as? NSTextField }.first { $0.stringValue == "待提交" }, "Reference state")
        let sourceBox = try need(source.enclosingScrollView,"Source box")
        let file = try need(all(firstRow).compactMap { $0 as? AIInlineReferenceRow.ContextLabel }.first, "Source filename")
        for dark in [false,true] {
            if dark {
                pane.applyTheme(dark:true)
                try await Task.sleep(for:.milliseconds(50))
            }
            let ink = Palette(dark:dark)
            try check(file.textColor == ink.chatInk && state.textColor == ink.chatMuted && source.textColor == ink.chatInk,
                      "Expanded source theme")
        }
        try check(outline(sourceBox)?.borderColor == normal && source.backgroundColor == Palette(dark:true).sidebar, "Source theme")
        try pointer(.mouseEntered,target:sourceBox)
        try check(outline(sourceBox)?.borderColor == hoverBorder, "Source hover")
        geometry["context"] = [box(sourceBox,in:referencePanel),box(state,in:referencePanel),box(comment1,in:referencePanel)]
        try matches(box(sourceBox,in:referencePanel),[17,139.45,432,31.29],tolerance:1.1)
        try matches([box(state,in:referencePanel)[0] + state.alignmentRectInsets.left,box(state,in:referencePanel)[1]],[17,170.74],tolerance:1.1)
        try matches(box(comment1,in:referencePanel),[16,189.03,434,30.25],tolerance:1.1)
        for step in 1...5 {
            try key(48, characters:"\t", in:referencePanel)
            if step == 3 {
                try key(53,characters:"\u{1b}",in:referencePanel)
                try check(referencePanel.firstResponder === source && toggle.expanded, "Escape on source")
                try check(outline(sourceBox)?.borderColor == focusBorder, "Source keyboard focus")
                try pointer(.mouseExited,target:sourceBox)
                try key(0,characters:"a",modifiers:.control,in:referencePanel)
                try check(source.selectedRange() == NSRange(location:0,length:source.string.utf16.count), "Select source only")
                for dark in [false,true] {
                    pane.applyTheme(dark:dark)
                    try await Task.sleep(for:.milliseconds(50))
                    let selected = source.selectedTextAttributes
                    try check(selected[.backgroundColor] as? NSColor == Palette(dark:dark).practiceSelection &&
                              selected[.foregroundColor] as? NSColor == Palette(dark:dark).practiceSelectionInk, "Selected ink")
                }
            } else if step == 5 {
                try check(outline(sourceBox)?.borderColor == normal, "Source blur")
                try check(source.selectedRange().length == source.string.utf16.count &&
                          source.selectedTextAttributes[.backgroundColor] as? NSColor == .clear, "Inactive source selection")
                try check(referencePanel.firstResponder === first && outline(comment1)?.borderColor == focusBorder, "Tab to comment")
                try pointer(.mouseEntered)
                try pointer(.mouseExited)
                try check(outline(comment1)?.borderColor == focusBorder, "Hover displaced focus border")
            } else { try check(referencePanel.firstResponder is NSStackView, "Tab to container") }
        }
        let unchanged = first.string
        try key(48,characters:"\t",modifiers:.control,in:referencePanel)
        let imageStop = referencePanel.firstResponder
        try check(imageStop is NSStackView && first.string == unchanged, "Ctrl Tab to empty images")
        try key(48,characters:"\t",in:referencePanel)
        try check((referencePanel.firstResponder as? NSButton)?.title == "×", "Next reference")
        try key(48,characters:"\t",modifiers:.shift,in:referencePanel)
        try check(referencePanel.firstResponder === imageStop, "Reverse to images")
        try key(48,characters:"\t",modifiers:.shift,in:referencePanel)
        try check(referencePanel.firstResponder === first, "Reverse to comment")
        try key(48,characters:"\t",modifiers:[.control,.shift],in:referencePanel)
        try check(referencePanel.firstResponder is NSStackView && first.string == unchanged, "Reverse to PDF group")
        let doneReference = try need(all(referencePanel.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "完成" }, "Reference Done")
        try check(referencePanel.makeFirstResponder(doneReference), "Focus Done")
        try key(48,characters:"\t",modifiers:.shift,in:referencePanel)
        try check(referencePanel.firstResponder is NSStackView, "Reverse to last image group")
        try key(48,characters:"\t",modifiers:.shift,in:referencePanel)
        try check(referencePanel.firstResponder === second, "Reverse to last editor")
        try check(referencePanel.makeFirstResponder(doneReference), "Return to Done")
        try key(48,characters:"\t",in:referencePanel)
        let heading = try need(referencePanel.firstResponder as? AIItemsDisclosure, "Reference heading")
        try key(36,characters:"\r",in:referencePanel)
        try key(48,characters:"\t",in:referencePanel)
        try check(!heading.expanded && referencePanel.firstResponder === doneReference, "Collapsed forward")
        try key(48,characters:"\t",modifiers:.shift,in:referencePanel)
        try check(referencePanel.firstResponder === heading, "Collapsed reverse")
        try key(36,characters:"\r",in:referencePanel)
        toggle.performClick(nil)
        try await verifySnapshots()
        scroll.contentView.scroll(to:.zero)
        try need(all(secondRow).compactMap { $0 as? AIItemsDisclosure }.first, "PDF disclosure").performClick(nil)
        try await Task.sleep(for:.milliseconds(120))
        try click(checkBox)
        try check(referencePanel.firstResponder === checkBox && checkBox.state == .off, "Click did not focus and change reference checkbox")
        try key(53, characters: "\u{1b}", in: referencePanel)
        try check(panel() === referencePanel && referencePanel.firstResponder === checkBox, "Escape disrupted reference checkbox")
        try focusEditor(first, in: referencePanel)
        first.insertText("甲", replacementRange: NSRange(location: (first.string as NSString).length, length: 0))
        try focusEditor(second, in: referencePanel)
        second.insertText("乙", replacementRange: NSRange(location: (second.string as NSString).length, length: 0))
        try key(53, characters: "\u{1b}", in: referencePanel)
        try check(panel() === referencePanel && referencePanel.firstResponder === second, "Escape disrupted inline editor")
        try check(outline(comment1)?.borderColor == normal && outline(comment2)?.borderColor == focusBorder, "Focus border after Escape")
        let markers = ["源码批注甲", "PDF 批注乙"]
        try await controller.flushForHistory()
        var snapshot = try await stored(root)
        try check(snapshot.references.map(\.text) == markers && snapshot.references[0].selected == false,
                  "Batch did not preserve both notes and selection")
        try check(first.string == markers[0] && second.string == markers[1] && referencePanel.firstResponder === second &&
                  (try? node(referencePanel,"ReferenceComment.ref-pdf") as NSTextView) === second, "Saving replaced the focused editor")
        let paneSnap = pane.draft

        // Close by Confirm using the inline editor; no model is called.
        try key(36, characters: "\r", modifiers: .control, in: referencePanel)
        try await until("Ctrl+Enter closed only the item popup") { panel() == nil && window.firstResponder === window }
        try check(pane.draft == paneSnap, "Inline confirmation changed main draft")
        attachments.performClick(nil)
        let attachmentPanel = try need(panel(),"Attachment popup window")
        try check(window.firstResponder === attachments, "Opening attachments did not focus anchor")
        try key(48, characters: "\t", in: window)
        try check((window.firstResponder as? NSButton)?.accessibilityLabel() == "AI 对话模型" && panel() === attachmentPanel, "Tab did not reach Model")
        try key(48, characters: "\t", modifiers: .shift, in: window)
        try check(window.firstResponder === attachments, "Model back-tab did not return to attachments")
        let fileCheck: NSButton = try node(attachmentPanel,"AttachmentCheck.att-file")
        let folderCheck: NSButton = try node(attachmentPanel,"AttachmentCheck.att-folder")
        let pictureCheck: NSButton = try node(attachmentPanel,"AttachmentCheck.att-image")
        func attachmentThumbnail() -> NSImageView? {
            attachmentPanel.contentView.map(all)?.compactMap { $0 as? NSImageView }.first {
                $0.image != nil && !$0.isHidden && $0.accessibilityLabel()?.hasPrefix("图片附件：") == true
            }
        }
        try await until("Attachment preview decoded") {
            attachmentThumbnail() != nil
        }
        try await until("Attachment popup fitting includes the thumbnail row") {
            abs(attachmentPanel.frame.height - 196.16) <= 1.1
        }
        attachmentPanel.contentView?.layoutSubtreeIfNeeded()
        let image = try need(attachmentThumbnail(), "Visible attachment image")
        geometry["attachments"] = ["window":[attachmentPanel.frame.width,attachmentPanel.frame.height],
            "file":box(fileCheck,in:attachmentPanel),"folder":box(folderCheck,in:attachmentPanel),
            "image":box(pictureCheck,in:attachmentPanel),"thumbnail":box(image,in:attachmentPanel)]
        try matches(box(fileCheck,in:attachmentPanel),[15,73.58,20,14])
        try matches(box(folderCheck,in:attachmentPanel),[15,105.87,20,14])
        try matches(box(pictureCheck,in:attachmentPanel),[15,138.16,20,14])
        try matches(box(image,in:attachmentPanel),[35,148.16,36,16])
        fileCheck.isEnabled = false
        try check(abs(fileCheck.alphaValue - 0.45) < 0.001 && !fileCheck.acceptsFirstResponder, "Disabled check")
        fileCheck.isEnabled = true
        try check(fileCheck.alphaValue == 1, "Enabled check")
        let done = try need(all(attachmentPanel.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "完成" }, "Done")
        let pressPoint = done.convert(NSPoint(x:done.bounds.midX,y:done.bounds.midY),to:nil)
        let outside = NSPoint(x:pressPoint.x-60,y:pressPoint.y)
        NSApp.sendEvent(try event(.leftMouseDown,in:attachmentPanel,point:pressPoint))
        try check(attachmentPanel.firstResponder === done && done.isHighlighted,"Done pointer focus")
        NSApp.sendEvent(try event(.leftMouseDragged,in:attachmentPanel,point:outside))
        try check(!done.isHighlighted,"Done drag out")
        NSApp.sendEvent(try event(.leftMouseUp,in:attachmentPanel,point:outside))
        try check(panel() === attachmentPanel && attachmentPanel.firstResponder === done,"Done cancellation")
        try key(48,characters:"\t",in:attachmentPanel)
        try key(48,characters:"\t",modifiers:.shift,in:attachmentPanel)
        try check(attachmentPanel.firstResponder === done, "Reverse tab to Done")
        try done.dataWithPDF(inside:done.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("done.pdf"))
        try key(48,characters:"\t",in:attachmentPanel)
        try key(48,characters:"\t",in:attachmentPanel)
        try check(attachmentPanel.firstResponder === fileCheck, "Tab did not reach attachment check")
        try fileCheck.dataWithPDF(inside:fileCheck.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("check-focused.pdf"))
        try key(49,characters:" ",in:attachmentPanel)
        try check(fileCheck.state == .on, "Space toggled checkbox on press")
        NSApp.sendEvent(try need(NSEvent.keyEvent(with:.keyUp,location:.zero,modifierFlags:[],timestamp:0,
            windowNumber:attachmentPanel.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",
            isARepeat:false,keyCode:49),"Space release"))
        try check(fileCheck.state == .off,"Space did not toggle checkbox on release")
        try fileCheck.dataWithPDF(inside:fileCheck.bounds).write(to:URL(fileURLWithPath:root).appendingPathComponent("check-off.pdf"))
        try key(53, characters: "\u{1b}", in: attachmentPanel)
        try await until("Attachment selection saved") { try await stored(root).attachments.first?.selected == false }
        try check(panel() === attachmentPanel && attachmentPanel.firstResponder === fileCheck &&
                  (try? node(attachmentPanel,"AttachmentCheck.att-file") as NSButton) === fileCheck, "Escape or save moved attachment focus")
        func releaseSpace() throws {
            NSApp.sendEvent(try need(NSEvent.keyEvent(with:.keyUp,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:attachmentPanel.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",
                isARepeat:false,keyCode:49),"Space release"))
        }
        try check(attachmentPanel.makeFirstResponder(done), "Focus Done")
        try key(49,characters:" ",in:attachmentPanel)
        try check(panel() === attachmentPanel && done.isHighlighted, "Done closed on Space press")
        try key(48,characters:"\t",in:attachmentPanel)
        try releaseSpace()
        try check(panel() === attachmentPanel && !done.isHighlighted,"Tab failed to cancel Space")
        try key(48,characters:"\t",modifiers:.shift,in:attachmentPanel)
        try key(36,characters:"\r",in:attachmentPanel)
        try check(panel() == nil && window.firstResponder === window, "Return on Done")
        attachments.performClick(nil)
        try await until("Reopen for Space") { panel() === attachmentPanel }
        try check(attachmentPanel.makeFirstResponder(done), "Focus reopened Done")
        try key(49,characters:" ",in:attachmentPanel)
        try check(panel() === attachmentPanel, "Premature close")
        try releaseSpace()
        try check(panel() == nil && window.firstResponder === window, "Done did not return focus to the main window")
        controller.close()
        await controller.finishCleanup()
        snapshot = try await stored(root)
        try check(snapshot.draft == paneSnap && snapshot.references.map(\.text) == markers &&
                  snapshot.attachments.map(\.selected) == [false,true,true], "Saved notebook lost text, selection or draft")
        let json = try JSONSerialization.data(withJSONObject: geometry, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
    }

    static func stored(_ root: String) async throws -> AIConversation {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "scenario"
        let result: AINotebook = try await Bridge.required(request)
        return try need(result.conversations.first { $0.id == "scenario" }, "Persisted conversation")
    }

    static func focusEditor(_ editor: NSTextView, in panel: NSWindow) throws {
        // The mouse monitor selects the actual child editor before the text system handles the caret.
        let point = editor.convert(NSPoint(x: 7, y: editor.visibleRect.midY), to: nil)
        let down = try event(.leftMouseDown, in: panel, point: point)
        let up = try event(.leftMouseUp, in: panel, point: point)
        NSApp.postEvent(up, atStart: true)
        NSApp.sendEvent(down)
        try check(panel.firstResponder === editor, "Pointer did not move focus into the inline text view")
    }
    static func click(_ view: NSView) throws {
        let window = try need(view.window,"Clicked item is detached")
        let point = view.convert(NSPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
        NSApp.sendEvent(try event(.leftMouseDown,in:window,point:point))
        NSApp.sendEvent(try event(.leftMouseUp,in:window,point:point))
    }
    static func event(_ type: NSEvent.EventType, in window:NSWindow, point:NSPoint) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with:type, location:point, modifierFlags:[], timestamp:ProcessInfo.processInfo.systemUptime,
            windowNumber:window.windowNumber, context:nil, eventNumber:3, clickCount:1,
            pressure:type == .leftMouseUp ? 0 : 1), "Create mouse event")
    }
    static func key(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], in window:NSWindow) throws {
        NSApp.sendEvent(try need(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:characters,
            charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code),"Create key event"))
    }
    static func all(_ root:NSView) -> [NSView] { [root]+root.subviews.flatMap(all) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func check(_ value: Bool,_ message:String) throws { if !value { throw Failure(errorDescription:message) } }
    static func need<T>(_ value:T?,_ message:String) throws -> T {
        guard let value else { throw Failure(errorDescription:message) }
        return value
    }
    static func matches(_ actual:[CGFloat],_ wanted:[CGFloat],tolerance:CGFloat = 0.78) throws {
        try check(actual.count == wanted.count && zip(actual,wanted).allSatisfy { abs($0-$1)<=tolerance },
                  "Geometry \(actual) did not match \(wanted)")
    }
    static func until(_ caption:String,_ predicate:() async throws -> Bool) async throws {
        for _ in 0..<150 {
            if try await predicate() { return }
            try await Task.sleep(for:.milliseconds(30))
        }
        throw Failure(errorDescription: caption)
    }
}
