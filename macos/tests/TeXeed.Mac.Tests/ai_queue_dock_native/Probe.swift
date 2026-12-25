import AppKit

@main @MainActor struct QueueDockProbe {
    static func all(_ view:NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil,&stats)
        return Int(stats.size_in_use)
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws {
        let args = CommandLine.arguments
        let evidence = URL(fileURLWithPath: args[1])
        let verify = args.contains("--verify")
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:860,height:727), styleMask:.borderless,
                              backing:.buffered,defer:false)
        window.alphaValue = 0
        let dock = AIFollowUpQueueView(frame:NSRect(x:0,y:0,width:824,height:120))
        window.contentView!.addSubview(dock)
        window.orderFront(nil)
        func layout() {
            dock.setFrameSize(NSSize(width:dock.frame.width,height:dock.intrinsicContentSize.height))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        func buttons() -> [NSButton] { all(dock).compactMap { $0 as? NSButton } }
        func button(_ title:String) -> NSButton { buttons().first { $0.title == title }! }
        func field() -> NSTextView { all(dock).compactMap { $0 as? NSTextView }.first! }
        func row(_ i:Int) -> NSView { all(dock).first { $0.accessibilityIdentifier() == "TeXeed.AI.FollowUp.q\(i)" }! }
        func message(_ i:Int) -> NSTextField { all(row(i)).compactMap { $0 as? NSTextField }.first! }
        func state(_ n:Int, paused:Bool = true) -> AIFollowUpState {
            let items = (0..<n).map { i in
                AIFollowUpItem(id:"q\(i)",kind:i == 2 ? "steer":"queue",
                    prompt:i == 1 ? String(repeating:"长消息 alpha 123 ", count:12) : "第 \(i+1) 条消息",
                    state:i == 2 ? "dispatching":"pending",entryCount:i == 1 ? 2:0,error:nil,targetTurnId:nil)
            }
            return AIFollowUpState(paused:paused,pauseReason:paused ? "暂停测试":nil,canDispatch:false,items:items,error:nil)
        }
        var report = [String:[String:Double]]()
        func measure(_ stage:String, _ action:()->Void) async throws {
            let before = heap(), start = ProcessInfo.processInfo.systemUptime
            action()
            layout()
            let sync = ProcessInfo.processInfo.systemUptime-start
            try await Task.sleep(for:.milliseconds(60))
            layout()
            let controls = all(dock).filter { view in
                guard view is NSControl, !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return false }
                if let clip = view.enclosingScrollView?.contentView, view.isDescendant(of:clip) {
                    return clip.bounds.intersects(clip.convert(view.bounds,from:view))
                }
                return dock.bounds.intersects(dock.convert(view.bounds,from:view))
            }
            report[stage] = ["syncMs":sync*1000,"settledMs":(ProcessInfo.processInfo.systemUptime-start)*1000,
                             "liveBytes":Double(heap()-before),"controls":Double(controls.count)]
        }
        let three = state(3), many = state(12)
        dock.setSteering(available:true,dispatching:[],accepted:[])
        try await measure("show") { dock.display(three,reset:true) }
        try await measure("light") { dock.applyTheme(Palette(dark:false)) }
        try await measure("edit") {
            let edit = button("编辑")
            _ = edit.sendAction(edit.action,to:edit.target)
        }
        precondition(field().string == "第 1 条消息")
        if verify { precondition(field().textColor == Palette(dark:false).chatInk) }
        if verify {
            let input = field()
            precondition(input.selectedRange() == NSRange(location:0,length:0))
            var changes: [String] = []
            dock.onChange = { if case let .edit(_,text) = $0 { changes.append(text) } }
            func submit(_ value:String) {
                field().string = value
                let save = button("保存")
                window.makeFirstResponder(save)
                _ = save.sendAction(save.action,to:save.target)
            }
            submit(" \t ")
            submit("")
            precondition(changes.isEmpty && window.firstResponder === button("保存"))
            submit("  abc  \n尾行  ")
            precondition(changes == ["  abc  \n尾行  "])
            let scroll = input.enclosingScrollView!
            let outline = scroll.layer!.sublayers!.first { $0.name == "TeXeed.AI.ReferenceCommentBorder" }!
            for dark in [true,false] {
                let theme = Palette(dark:dark)
                dock.applyTheme(theme)
                layout()
                precondition(window.makeFirstResponder(input))
                precondition(outline.borderColor == theme.practiceFieldFocus.cgColor)
                precondition(input.selectedTextAttributes[.backgroundColor] as? NSColor == theme.practiceSelection)
                precondition(input.selectedTextAttributes[.foregroundColor] as? NSColor == theme.practiceSelectionInk)
                window.makeFirstResponder(nil)
                precondition(outline.borderColor == theme.line.cgColor)
            }
            for (text, height) in [("中英文 abc",45.0),("a\nb",46.5),("a\nb\n",62.75),("1\n2\n3\n4\n5",95.25),("abc",45.0)] {
                input.string = text
                input.didChangeText()
                layout()
                let box = input.enclosingScrollView!
                precondition(abs(box.frame.height - height) < 0.01, "height \(box.frame.height) expected \(height)")
                precondition(input.textContainerOrigin.x + input.textContainer!.lineFragmentPadding == 11)
                precondition(input.textContainerInset.height == (height == 45 ? 14.375 : 7))
            }
            let first = field()
            window.makeFirstResponder(first)
            func press(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
                first.keyDown(with:NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,
                    timestamp:0,windowNumber:window.windowNumber,context:nil,characters:text,
                    charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!)
            }
            first.string = "abc"
            first.setSelectedRange(NSRange(location:1,length:0))
            press(36,"\r",.control)
            press(53,"\u{1b}")
            precondition(first.string == "abc" && first.selectedRange().location == 1 && window.firstResponder === first)
            press(36,"\r")
            precondition(first.string == "a\nbc")
            press(0,"a",.control)
            precondition(first.selectedRange() == NSRange(location:0,length:4))
            press(48,"\t")
            precondition(window.firstResponder === button("保存"))
            first.string = "保留一"
            let edit = button("编辑")
            _ = edit.sendAction(edit.action,to:edit.target)
            layout()
            let second = window.firstResponder as! NSTextView
            precondition(second !== first && first.window === window)
            second.string = "保留二"
            dock.setSaving(true)
            dock.setSaving(false)
            dock.finishEdit("q0")
            layout()
            precondition(field() === second && second.string == "保留二")
            submit("")
            precondition(changes.last == "")
            dock.onChange = nil
            dock.finishEdit("q1")
            precondition(all(dock).compactMap { $0 as? NSTextView }.isEmpty)
        }
        dock.finishEdit("q0")
        try await measure("overflow") { dock.display(many,reset:false) }
        if verify {
            dock.display(state(11),reset:true)
            layout()
            let list = all(dock).compactMap { $0 as? NSScrollView }.first { $0.accessibilityIdentifier() == "TeXeed.AI.Queue.Scroll" }!
            precondition(list.verticalScroller?.frame.width == 14)
            func wheel(_ delta: Int32) {
                let cg = CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1, wheel1:delta, wheel2:0, wheel3:0)!
                list.scrollWheel(with:NSEvent(cgEvent:cg)!)
            }
            wheel(-2)
            wheel(-1)
            precondition(list.contentView.bounds.minY == 48)
            wheel(1)
            precondition(list.contentView.bounds.minY == 0)
            func key(_ type: NSEvent.EventType, _ code: UInt16) -> NSEvent {
                let text = code == 49 ? " " : "\r"
                return NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:0,
                    windowNumber:window.windowNumber,context:nil,characters:text,
                    charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
            }
            var calls = 0
            dock.onChange = { _ in calls += 1 }
            let down = button("↓")
            window.makeFirstResponder(down)
            down.keyDown(with:key(.keyDown,49))
            precondition(calls == 0)
            down.keyUp(with:key(.keyUp,49))
            precondition(calls == 1)
            let failed = AIFollowUpItem(id:"q0",kind:"queue",prompt:"失败消息",
                state:"failed",entryCount:0,error:nil,targetTurnId:nil)
            dock.display(AIFollowUpState(paused:true,pauseReason:nil,canDispatch:false,items:[failed],error:nil),reset:true)
            layout()
            let retry = button("重试")
            window.makeFirstResponder(retry)
            retry.keyDown(with:key(.keyDown,49))
            retry.keyUp(with:key(.keyUp,49))
            precondition(calls == 1)
            retry.keyDown(with:key(.keyDown,36))
            precondition(calls == 2)
            dock.onChange = nil
            for value in ["第一\r\n第二\r\n第三","第一\n\n第三","第一\n第二\n"] {
                let item = AIFollowUpItem(id:"q0",kind:"queue",prompt:value,state:"pending",
                    entryCount:0,error:nil,targetTurnId:nil)
                dock.display(AIFollowUpState(paused:false,pauseReason:nil,canDispatch:false,items:[item],error:nil),reset:true)
                layout()
                precondition(abs(row(0).frame.height - 51.87) < 0.01)
                precondition(abs(button("编辑").frame.height - 51.87) < 0.01)
                precondition(message(0).toolTip == value)
            }
            let emoji = AIFollowUpItem(id:"q0",kind:"queue",prompt:"🌱 中文 👩‍💻 🇨🇳 1️⃣ ✨",
                state:"pending",entryCount:0,error:nil,targetTurnId:nil)
            dock.display(AIFollowUpState(paused:false,pauseReason:nil,canDispatch:false,items:[emoji],error:nil),reset:true)
            layout()
            let label = message(0)
            precondition(label.stringValue.hasSuffix(emoji.prompt) && label.toolTip == emoji.prompt)
            try label.dataWithPDF(inside:label.bounds).write(to:evidence.appendingPathComponent("emoji.pdf"))
            dock.display(many,reset:true)
            for width in [824,344] {
                dock.setFrameSize(NSSize(width:CGFloat(width),height:dock.frame.height))
                for dark in [false,true] {
                    dock.applyTheme(Palette(dark:dark))
                    layout()
                    let heading = all(dock).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("待处理消息") }!
                    for (name,view) in [("heading",heading as NSView),("message",message(0)),("button",button("编辑"))] {
                        try view.dataWithPDF(inside:view.bounds).write(to:evidence.appendingPathComponent("\(name)-\(width)-\(dark).pdf"))
                    }
                }
            }
        }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:report,options:.sortedKeys))
    }
}
