import AppKit

@MainActor private final class ItemsWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum ItemsProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let recordOnly = CommandLine.arguments.contains("--baseline")
        let window = ItemsWindow(contentRect: NSRect(x: -2700, y: 450, width: 850, height: 650),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        window.alphaValue = 0
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        defer { controller.close(); window.close() }
        let fixture = Data("""
          {"activeConversationId":"scenario","conversations":[{"id":"scenario","title":"复测","draft":"保留草稿 Ag0","permission":"fullAccess","turns":[],"references":[],"attachments":[],"children":[]}]}
          """.utf8)
        let wheel = CommandLine.arguments.contains("--wheel")
        let populated = wheel || CommandLine.arguments.contains("--populated")
        var book = try JSONSerialization.jsonObject(with:fixture) as! [String:Any]
        if populated {
            var sessions = book["conversations"] as! [[String:Any]]
            sessions[0]["references"] = (1...(wheel ? 12 : 2)).map { n -> [String:Any] in
                ["id":"ref-\(n)", "title":"main.tex 第 \(n) 行", "text":"批注\(n)", "selected":true, "protected":false,
                 "selectionLocked":false, "sources":[["file":"main.tex","startLine":n,"endLine":n,"offset":0,
                 "text":wheel && n == 1 ? String(repeating:"示例文字\n", count:80) : "示例","revision":"1"]], "pdfBlocks":[], "imageCount":0]
            }
            sessions[0]["attachments"] = [["id":"file","name":"a.txt","kind":"upload","selected":true,"fileCount":1,"isFolder":false]]
            if wheel {
                sessions[0]["attachments"] = (1...12).map { n -> [String:Any] in
                    ["id":"file-\(n)","name":"file\(n).tex","kind":"upload","selected":true,"fileCount":1,"isFolder":false]
                }
            }
            book["conversations"] = sessions
        }
        controller.show(root: CommandLine.arguments[1], snapshot: try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject:book)))
        pane.layoutSubtreeIfNeeded()
        guard let edit = descendants(pane).compactMap({$0 as? AIComposer}).first,
              let refs = button(in: pane, wheel ? "引用 · 12" : populated ? "引用 · 2" : "引用 · 0"), let attachments = button(in: pane, wheel ? "附件 · 12" : populated ? "附件 · 1" : "附件 · 0") else {
            throw Failure(errorDescription:"Missing composer or popup anchors")
        }
        pane.focusComposer()
        edit.setSelectedRange(NSRange(location: 1, length: 2))

        func surface() -> NSWindow? {
            if let owned = window.childWindows?.first(where: {$0.accessibilityIdentifier() == "TeXeed.AI.ItemsPopup"}) { return owned }
            let baseline = Mirror(reflecting: controller).descendant("itemsPopover") as? NSPopover
            return baseline?.isShown == true ? baseline?.contentViewController?.view.window : nil
        }
        func name(_ sender: NSResponder?) -> String {
            if sender === edit { return "Composer" }
            if sender === refs { return "EntriesButton" }
            if sender === attachments { return "AttachmentsButton" }
            if sender === window { return "Window" }
            return sender.map {String(describing: type(of:$0))} ?? "nil"
        }
        func size(_ v: NSRect) -> [CGFloat] { [v.minX,v.minY,v.width,v.height] }
        var events: [[String:Any]] = []
        func report(_ label: String, anchor: NSView) -> [String:Any] {
            let overlay = surface()
            overlay?.contentView?.layoutSubtreeIfNeeded()
            let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let children = overlay?.contentView.map(descendants) ?? []
            let done = children.compactMap({$0 as? NSButton}).first { $0.title == "完成" }
            let title = children.compactMap({$0 as? NSTextField}).first { $0.stringValue == "附件" && !$0.isHiddenOrHasHiddenAncestor }
            let controls = children.compactMap { $0 as? NSControl }.filter { control in
                var ancestor = control.superview
                while let current = ancestor {
                    if current is NSControl { return false }
                    ancestor = current.superview
                }
                return !control.isHiddenOrHasHiddenAncestor && !control.visibleRect.isEmpty
            }
            func rect(_ view: NSView?, alignment: Bool = false) -> [CGFloat] {
                guard let view, let root = overlay?.contentView else { return [] }
                let frame = alignment ? root.convert(view.alignmentRect(forFrame: view.frame), from: view.superview)
                    : root.convert(view.bounds, from: view)
                return [frame.minX,root.isFlipped ? frame.minY : root.bounds.maxY - frame.maxY,frame.width,frame.height]
            }
            #if LEGACY_ITEMS
            let heading: NSButton? = nil
            let isExpanded = false
            #else
            let heading = children.compactMap { $0 as? AIItemsDisclosure }.first
            let isExpanded = heading?.expanded ?? false
            #endif
            let labelView = heading?.subviews.compactMap { $0 as? NSTextField }.first
            let state: [String:Any] = ["stage":label,"panelFocus":name(overlay?.firstResponder),"heading":rect(heading),"text":rect(labelView, alignment:true),"expanded":isExpanded,"focus":name(window.firstResponder),"open":overlay != nil,
                "owned":overlay?.parent === window,"key":overlay?.isKeyWindow ?? false,
                "frame":overlay.map {size($0.frame)} ?? [],"anchor":size(anchorFrame),
                "done":rect(done),"title":rect(title, alignment: true),"panelWidth":pane.bounds.width,
                "controls":controls.count,"controlTypes":controls.map{String(describing:type(of:$0))}]
            events.append(state)
            return state
        }
        func key(_ code: UInt16, _ text: String, type: NSEvent.EventType = .keyDown, flags: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) else { throw Failure(errorDescription:"Missing key event") }
            NSApp.sendEvent(event)
        }
        func escape() throws { try key(53, "\u{1b}") }
        func mouseClick(_ target: NSView) throws {
            guard let host = target.window else { throw Failure(errorDescription:"No mouse event host") }
            let visible = target is NSTextView ? target.visibleRect : target.bounds
            let point = target.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
            let content = host.contentView
            let hit = content?.hitTest(content?.superview?.convert(point, from: nil) ?? point)
            try check(hit === target || hit?.isDescendant(of: target) == true,
                      "Mouse sample did not reach \(type(of:target)), hit \(String(describing:hit)) at \(point), local \(target.bounds), visible \(target.visibleRect)")
            let now = ProcessInfo.processInfo.systemUptime
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: now,
                            windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: now + 0.02,
                            windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
            else { throw Failure(errorDescription:"Missing mouse events") }
            if target is NSButton {
                NSApp.sendEvent(down)
                NSApp.sendEvent(up)
            } else {
                NSApp.postEvent(up, atStart: true)
                NSApp.sendEvent(down)
            }
        }
        if wheel {
            var measurements = [String:[String:Double]]()
            for (kind,anchor) in [("references",refs),("attachments",attachments)] {
                anchor.performClick(nil)
                try await Task.sleep(for: .milliseconds(80))
                guard let root = surface()?.contentView,
                      let scroll = descendants(root).compactMap({ $0 as? NSScrollView }).first(where: {
                          $0.accessibilityIdentifier() == "TeXeed.AI.ItemsScroll"
                      }), let doc = scroll.documentView else { throw Failure(errorDescription:"Missing long list") }
                let clip = scroll.contentView
                let opening = clip.bounds.minY
                clip.scroll(to: .zero)
                scroll.reflectScrolledClipView(clip)
                let maxY = doc.bounds.height - clip.bounds.height
                try check(maxY > 96 && window.firstResponder === anchor, "Short list or wrong focus")
                func tick(_ direction: Int32) throws -> NSEvent {
                    guard let e = CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1,
                                          wheel1:direction,wheel2:0,wheel3:0).flatMap(NSEvent.init(cgEvent:))
                    else { throw Failure(errorDescription:"Wheel event") }
                    return e
                }
                let down = try tick(-1), up = try tick(1), double = try tick(-2)
                var offsets = [CGFloat]()
                for e in [down,down,up,up,double,up] {
                    scroll.scrollWheel(with:e)
                    try await Task.sleep(for: .milliseconds(20))
                    offsets.append(clip.bounds.minY)
                }
                clip.scroll(to: .zero)
                let sample = try await measure(window) {
                    scroll.scrollWheel(with:down)
                    scroll.scrollWheel(with:down)
                }
                let paired = clip.bounds.minY
                clip.scroll(to:NSPoint(x:0,y:maxY-10))
                scroll.scrollWheel(with:down)
                try await Task.sleep(for:.milliseconds(20))
                scroll.scrollWheel(with:down)
                if !recordOnly {
                    try check(abs(opening) < 0.51 && zip(offsets,[48,96,48,0,48,0]).allSatisfy { abs($0 - $1) < 0.51 } &&
                              abs(paired-48) < 0.51 && abs(clip.bounds.minY-maxY) < 1 && window.firstResponder === anchor,
                              "Wheel position or focus: \(kind) \(offsets) paired \(paired) \(clip.bounds.minY)/\(maxY)")
                }
                var result = sample
                result["opening"] = opening
                result["paired"] = paired
                result["first"] = offsets[0]
                result["second"] = offsets[1]
                result["end"] = clip.bounds.minY
                result["controls"] = Double(descendants(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)
                measurements[kind] = result
                clip.scroll(to: NSPoint(x:0, y:anchor === refs ? 96 : 48))
                anchor.performClick(nil)
            }
            // Alternate lists after closing from the anchor and from the popup's Done button.
            for (index,anchor) in [refs,attachments,refs,attachments].enumerated() {
                var result = try await measure(window) { anchor.performClick(nil) }
                guard let root = surface()?.contentView, let done = button(in:root,"完成"),
                      let scroll = descendants(root).compactMap({ $0 as? NSScrollView }).first(where: {
                          $0.accessibilityIdentifier() == "TeXeed.AI.ItemsScroll"
                      }) else { throw Failure(errorDescription:"Missing reopened list") }
                let clip = scroll.contentView
                let expected: CGFloat = [96,48,144,96][index]
                let offset = clip.bounds.minY
                result["offset"] = offset
                result["controls"] = Double(descendants(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count)
                measurements["reopen\(index)"] = result
                if !recordOnly {
                    try check(abs(offset-expected)<0.51 && window.firstResponder === anchor,
                              "Reopen \(index) expected \(expected), got \(offset)")
                }
                if index < 2 { clip.scroll(to:NSPoint(x:0,y:expected+48)) }
                try mouseClick(done)
                try check(surface() == nil, "Done did not close list")
            }
            let data = try JSONSerialization.data(withJSONObject:["measurement":measurements, "sequence":events],options:[.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
            return
        }
        let referenceOpen = try await measure(window, work: {
            refs.performClick(nil)
        })
        let reference = report("references-open", anchor: refs)
        if populated {
            #if LEGACY_ITEMS
            throw Failure(errorDescription:"Populated samples require inline references")
            #else
            guard let root = surface()?.contentView,
                  let header = descendants(root).compactMap({ $0 as? AIItemsDisclosure }).first else {
                throw Failure(errorDescription:"Missing references header")
            }
            let fold = try await measure(window) { try mouseClick(header) }
            let folded = report("fold",anchor:refs)
            let expand = try await measure(window) { try mouseClick(header) }
            let opened = report("expand",anchor:refs)
            guard let host = surface(), let esc = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:host.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",
                isARepeat:false,keyCode:53) else { throw Failure(errorDescription:"No popup for Escape") }
            NSApp.sendEvent(esc)
            let escaped = report("escape",anchor:refs)
            try check(folded["expanded"] as? Bool == false && opened["expanded"] as? Bool == true &&
                      escaped["open"] as? Bool == true && edit.string == "保留草稿 Ag0", "Disclosure or draft changed")
            if !recordOnly {
                let hit = opened["heading"] as? [CGFloat] ?? []
                let text = opened["text"] as? [CGFloat] ?? []
                try check(hit.count == 4 && zip(hit,[14,47.29,452,25.29]).allSatisfy { abs($0-$1)<0.51 } &&
                          text.count == 4 && zip(text,[35.06,51.29,422.94,17.29]).allSatisfy { abs($0-$1)<0.51 },
                          "Heading geometry: \(opened)")
                try check(host.firstResponder === header && !header.subviews.contains { $0 is NSImageView },
                          "Lost heading focus or unexpected image")
                try verifyGeometry(folded,width:480,height:86.58,attachment:false)
                try verifyGeometry(opened,width:480,height:266.24,attachment:false)
                func send(_ code: UInt16, _ text: String, up: Bool = false, shift: Bool = false) throws {
                    guard let event = NSEvent.keyEvent(with:up ? .keyUp : .keyDown,location:.zero,
                        modifierFlags:shift ? .shift : [],timestamp:0,windowNumber:host.windowNumber,context:nil,
                        characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)
                    else { throw Failure(errorDescription:"Missing header event") }
                    NSApp.sendEvent(event)
                }
                for expanded in [false,true] {
                    try send(49," ")
                    try check(header.expanded != expanded, "Space changed state before key up")
                    try send(49," ",up:true)
                    try await Task.sleep(for:.milliseconds(40))
                    try check(header.expanded == expanded && host.firstResponder === header,"Space or header focus")
                    let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(expanded ? "open.pdf" : "folded.pdf")
                    try header.dataWithPDF(inside: header.bounds).write(to: file)
                }
                try send(48,"\t")
                try check(host.firstResponder is NSStackView, "Tab did not focus the list")
                try send(48,"\u{19}",shift:true)
                try check(host.firstResponder === header, "Shift+Tab did not return to heading")
            }
            let data = try JSONSerialization.data(withJSONObject:["sequence":events,
                "measurement":["open":referenceOpen,"fold":fold,"expand":expand]],options:[.sortedKeys])
            FileHandle.standardOutput.write(data + Data([10]))
            return
            #endif
        }
        if !recordOnly {
            try check(reference["focus"] as? String == "EntriesButton" && reference["owned"] as? Bool == true &&
                      reference["key"] as? Bool == false && reference["controls"] as? Int == 1, "Wrong reference opening: \(reference)")
            try verifyGeometry(reference, width: 480, height: 59.29, attachment: false)
        }
        try escape()
        let escaped = report("references-escape", anchor: refs)
        if !recordOnly { try check(escaped["open"] as? Bool == true && escaped["focus"] as? String == "EntriesButton", "Escape changed references") }
        // Use the same outside click for both owned panels. Only the original NSPopover needs a direct close.
        if recordOnly, let legacy = Mirror(reflecting: controller).descendant("itemsPopover") as? NSPopover {
            legacy.close()
        } else {
            try mouseClick(edit)
            let outside = report("references-click-editor", anchor: refs)
            try check(outside["open"] as? Bool == false && outside["focus"] as? String == "Composer",
                      "Outside click was consumed or missed the editor: \(outside)")
        }

        let attachmentOpen = try await measure(window) { attachments.performClick(nil) }
        let attachment = report("attachments-open", anchor: attachments)
        if !recordOnly {
            try check(attachment["focus"] as? String == "AttachmentsButton" && attachment["key"] as? Bool == false &&
                      attachment["controls"] as? Int == 2, "Wrong attachment opening: \(attachment)")
            try verifyGeometry(attachment, width: 480, height: 82.58, attachment: true)
        }
        try escape()
        let attachmentEscape = report("attachments-escape", anchor: attachments)
        if !recordOnly {
            try check(attachmentEscape["open"] as? Bool == true && attachmentEscape["focus"] as? String == "AttachmentsButton",
                      "Escape changed attachments")
        }
        if recordOnly && surface() == nil { attachments.performClick(nil) }
        let resize = try await measure(window) { window.setContentSize(NSSize(width: 368, height: 650)) }
        let resized = report("attachments-resize", anchor: attachments)
        if !recordOnly {
            try verifyGeometry(resized, width: 344, height: 82.58, attachment: true)
            guard let content = surface()?.contentView, let done = button(in: content,"完成") else {
                throw Failure(errorDescription: "Missing completion control")
            }
            let original = pane.darkReadingTheme
            for dark in [false, true, original] {
                pane.applyTheme(dark: dark)
                try await Task.sleep(for: .milliseconds(45))
                let title = descendants(content).compactMap { $0 as? NSTextField }.first { $0.stringValue == "附件" }
                let palette = Palette(dark: dark)
                try check(content.layer?.backgroundColor == palette.panel.cgColor &&
                          content.layer?.borderColor == palette.guide.cgColor &&
                          title?.textColor == palette.chatInk && done.contentTintColor == palette.chatInk &&
                          window.firstResponder === attachments, "Theme or focus mismatch on open attachment list")
                try verifyGeometry(report("theme-\(dark)", anchor: attachments), width: 344, height: 82.58, attachment: true)
            }
            try mouseClick(done)
            let closed = report("attachments-done", anchor: attachments)
            try check(closed["open"] as? Bool == false && closed["focus"] as? String == "Window", "Wrong Done focus: \(closed)")
            refs.performClick(nil)
            refs.performClick(nil)
            try check(surface() == nil && window.firstResponder === refs, "Second click did not toggle the reference list")
            refs.performClick(nil)
            try mouseClick(attachments)
            let focusOnly = report("first-cross-click", anchor: refs)
            try check(focusOnly["open"] as? Bool == true && focusOnly["focus"] as? String == "AttachmentsButton" &&
                      focusOnly["title"] as? [CGFloat] == [], "First cross click replaced the captured list: \(focusOnly)")
            attachments.performClick(nil)
            let switched = report("activate-other-list", anchor: attachments)
            try verifyGeometry(switched, width: 344, height: 82.58, attachment: true)
            attachments.performClick(nil)
            attachments.performClick(nil)
            pane.isHidden = true
            try check(surface() == nil, "Hidden pane kept its child window")
            pane.isHidden = false

            window.setContentSize(NSSize(width: 520, height: 650))
            pane.layoutSubtreeIfNeeded()
            let buttons = descendants(pane).compactMap { $0 as? NSButton }
            guard let model = buttons.first(where: { $0.accessibilityLabel() == "AI 对话模型" }),
                  let options = buttons.first(where: { $0.accessibilityLabel() == "添加圈点与对话操作" }) else {
                throw Failure(errorDescription: "Missing keyboard targets")
            }
            try check(window.makeFirstResponder(attachments), "Could not focus attachments")
            try key(49, " ")
            try check(surface() == nil, "Space opened attachments before key release")
            try key(49, " ", type: .keyUp)
            try check(surface() != nil && window.firstResponder === attachments, "Space did not open attachments at its anchor")
            _ = report("attachments-space", anchor: attachments)
            try key(48, "\t")
            try check(surface() != nil && window.firstResponder === model, "Tab did not go to the model with attachments open")
            try key(48, "\u{19}", flags: .shift)
            try check(window.firstResponder === attachments, "Shift+Tab did not return to attachments")
            try escape()
            try check(surface() != nil && window.firstResponder === attachments, "Escape changed keyboard-opened attachments")
            try key(36, "\r")
            try check(surface() == nil && window.firstResponder === attachments, "Enter did not close attachments at its anchor")
            _ = report("attachments-enter", anchor: attachments)
            try check(window.makeFirstResponder(options), "Could not focus add button")
            try key(36, "\r")
            try check(window.childWindows?.contains(where: { $0.accessibilityIdentifier() == "TeXeed.AI.OptionsPopup" }) == true,
                      "Enter did not open the add menu")
            try escape()
            try check(window.firstResponder === options, "Escape did not return focus to the add button")
        }
        try check(edit.string == "保留草稿 Ag0" && !NSApp.isActive, "Draft or application activation changed")
        let data = try JSONSerialization.data(withJSONObject: ["sequence":events,
            "measurement":["referenceOpen":referenceOpen,"attachmentOpen":attachmentOpen,"resize":resize]], options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    static func verifyGeometry(_ record: [String:Any], width: CGFloat, height: CGFloat, attachment: Bool) throws {
        let frame = (record["frame"] as? [CGFloat]) ?? []
        let anchor = (record["anchor"] as? [CGFloat]) ?? []
        let done = (record["done"] as? [CGFloat]) ?? []
        let title = (record["title"] as? [CGFloat]) ?? []
        try check(frame.count==4 && anchor.count==4 && abs(frame[2]-width)<0.06 && abs(frame[3]-height)<1.01 &&
                  abs(frame[0]-anchor[0])<0.51 && abs(frame[1]-anchor[1]-anchor[3])<0.51, "Popup frame: \(record)")
        func match(_ a:[CGFloat],_ b:[CGFloat]) -> Bool {
            a.count==b.count && zip(a,b).allSatisfy{abs($0-$1)<0.51}
        }
        try check(match(done,[width-70,13,54,33.29]), "Done was not top-right at the WPF insets: \(record)")
        try check(!attachment || match(title,[13,46.29,width-26,17.29]), "Attachment heading differs: \(record)")
    }

    static func measure(_ window: NSWindow, work: () throws -> Void) async throws -> [String:Double] {
        let before = heap()
        let start = ProcessInfo.processInfo.systemUptime
        try work()
        let dispatch = (ProcessInfo.processInfo.systemUptime - start)*1000
        try await Task.sleep(for: .milliseconds(36))
        window.contentView?.layoutSubtreeIfNeeded()
        return ["dispatchMs":dispatch,"settledMs":(ProcessInfo.processInfo.systemUptime-start)*1000,
                "liveHeapBytes":Double(heap()-before)]
    }

    static func descendants(_ root: NSView) -> [NSView] { [root]+root.subviews.flatMap(descendants) }
    static func button(in root:NSView,_ title:String) -> NSButton? {
        descendants(root).compactMap{$0 as? NSButton}.first{$0.title==title && !$0.isHiddenOrHasHiddenAncestor}
    }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil,&stats)
        return Int(stats.size_in_use)
    }
    static func check(_ condition:Bool,_ message:String) throws {
        if !condition { throw Failure(errorDescription:message) }
    }
}
