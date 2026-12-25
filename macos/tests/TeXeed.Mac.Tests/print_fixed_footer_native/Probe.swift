import AppKit

@MainActor @main enum PrintFooterProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        guard app.activationPolicy() == .prohibited, !app.isActive else { exit(2) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                var output = try await run()
                try check(!app.isActive, "The fixture activated")
                output["sameForeground"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == front
                let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = try PDFPrintSource(data: Data(contentsOf: input), title: "MixedColors", readingPage: 1,
                                        visiblePageRect: nil, originalURL: input)
        let owner = TeXeedWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: 800, height: 600),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        owner.isReleasedWhenClosed = false
        let docEditor = NSTextView(frame: owner.contentView!.bounds)
        docEditor.string = "No change to owner source"
        owner.contentView = docEditor
        let sourceSelection = NSRange(location: 2, length: 5)
        try check(owner.makeFirstResponder(docEditor), "No owner field focus")
        docEditor.setSelectedRange(sourceSelection)
        let started = now()
        let oldHeap = heap()
        let controller = AdvancedPrintWindow(source: source, asSheet: true)
        let printed = try need(controller.window, "No main native print window")
        let root = try need(printed.contentView, "Actual print hierarchy not created")
        func button(_ title:String, in parent:NSView) throws -> NSButton {
            try need(all(parent).compactMap{$0 as? NSButton}.first{$0.title == title}, "Missing "+title)
        }
        let setup = try button("页面设置…",in:root)
        let advanced = try button("高级打印设置…",in:root)
        let cancel = try button("取消",in:root)
        let save = try button("保存排版 PDF…",in:root)
        let submit = try button("打印",in:root)
        let range = try need(all(root).compactMap{$0 as? NSTextField}.first{$0.accessibilityLabel() == "指定页码范围"},
                             "Missing settings range input")
        let documentScroll = try need(range.enclosingScrollView, "Left pane is not scrollable")
        func rectangle(_ view:NSView) -> [CGFloat] {
            let r = view.convert(view.bounds, to:root)
            return [r.minX,r.minY,r.width,r.height]
        }
        func hittable(_ button:NSButton) -> Bool {
            let point = button.convert(NSPoint(x:button.bounds.midX,y:button.bounds.midY),to:root.superview)
            return root.hitTest(point) === button && button.isEnabled
        }
        func scroll(top:Bool) {
            let clip = documentScroll.contentView
            let target = CGRect(x: clip.bounds.minX, y: top ? 0 : 3000, width: clip.bounds.width, height: clip.bounds.height)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            documentScroll.reflectScrolledClipView(clip)
            root.layoutSubtreeIfNeeded()
        }
        owner.beginSheet(printed) { _ in }
        try check(owner.attachedSheet === printed, "Real owner did not attach the print sheet")
        try await Task.sleep(for:.milliseconds(50))
        let phase = (now() - started) / 1e6
        var sizes:[[String:Any]] = []
        for width in [1090.0,810.0] {
            printed.setFrame(CGRect(x:-30_000,y:-30_000,width:width,height:590),display:false)
            try await Task.sleep(for:.milliseconds(35))
            root.needsLayout = true
            root.layoutSubtreeIfNeeded()
            documentScroll.layoutSubtreeIfNeeded()
            documentScroll.documentView?.layoutSubtreeIfNeeded()
            scroll(top:true)
            let top = [rectangle(setup),rectangle(advanced),rectangle(cancel),rectangle(save),rectangle(submit)]
            let atTop = [hittable(setup),hittable(advanced)]
            let topY = documentScroll.contentView.bounds.minY
            scroll(top:false)
            let bottom = [rectangle(setup),rectangle(advanced),rectangle(cancel),rectangle(save),rectangle(submit)]
            let atBottom = [hittable(setup),hittable(advanced)]
            let bottomY = documentScroll.contentView.bounds.minY
            fputs("parents \(root.subviews.map { $0.frame }) trailing \(String(describing:submit.superview?.frame)) footer \(String(describing:submit.superview?.superview?.frame))\n",stderr)
            fputs("geometry root=\(root.bounds) scroll=\(documentScroll.bounds) doc=\(documentScroll.documentView?.frame ?? .zero) top=\(top) bottom=\(bottom) hits=\(atTop)/\(atBottom) clip=\(topY)→\(bottomY)\n",stderr)
            #if ORIGINAL
            try check(setup.enclosingScrollView === documentScroll && advanced.enclosingScrollView === documentScroll &&
                      atTop.contains(false), "Reference did not reproduce hidden settings commands")
            #else
            try check(setup.enclosingScrollView == nil && advanced.enclosingScrollView == nil &&
                      top == bottom && bottomY > topY + 10 && atTop == [true,true] && atBottom == [true,true],
                      "Fixed buttons not stable and hittable at both scroll edges: \(top) / \(bottom) / \(atTop) \(atBottom), scroll \(topY)→\(bottomY)")
            try check(top.map{$0[0]} == top.map{$0[0]}.sorted() && top[0][0] >= 14 && top[0][0] <= 18 &&
                      top.allSatisfy{$0[1] < 30 && $0[2] > 0} && abs(top[4][0] + top[4][2] - (root.bounds.width - 16)) < 0.75,
                      "Footer is not aligned to the full-width native content: \(top)")
            #endif
            sizes.append(["width":root.bounds.width, "requestedWidth":width,
                          "documentWidth":documentScroll.documentView?.frame.width ?? 0,
                          "documentHeight":documentScroll.documentView?.frame.height ?? 0, "top":top, "bottom":bottom, "topHit":atTop,
                          "bottomHit":atBottom, "scroll": [topY,bottomY]])
        }
        let potentialControls = all(root).filter{$0 is NSControl && !$0.isHiddenOrHasHiddenAncestor}
        let controls = potentialControls.filter { control in
            var area = control.convert(control.bounds, to: root)
            var current = control.superview
            while let parent = current {
                area = area.intersection(parent.convert(parent.bounds, to: root))
                if parent === root { break }
                current = parent.superview
            }
            return !area.isNull && area.width > 0 && area.height > 0
        }.count
        let afterGeometry = (now() - started) / 1e6
        for (entry, title, label) in [(setup,"页面设置","纸张宽度 mm"),(advanced,"高级打印设置","输出分辨率")] {
            try check(printed.attachedSheet == nil, "Settings sheets overlapped")
            entry.performClick(nil)
            let panel = try need(printed.attachedSheet, "The settings button did not open a modal child")
            let view = try need(panel.contentView,"Settings sheet view missing")
            view.layoutSubtreeIfNeeded()
            let labels = all(view).compactMap{$0.accessibilityLabel()} + all(view).compactMap{($0 as? NSTextField)?.stringValue}
            try check(panel.title == title && labels.contains(label) && panel.sheetParent === printed && printed.sheetParent === owner,
                      "Wrong settings sheet, controls or modal parent")
            let esc = try need(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:panel.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",
                isARepeat:false,keyCode:53),"Missing native Escape")
            let stop = try button("取消",in:view)
            try check(panel.performKeyEquivalent(with:esc) || stop.performKeyEquivalent(with:esc),"Escape did not reach settings Cancel")
            try await wait { printed.attachedSheet == nil }
            try check(owner.attachedSheet === printed, "Dismissing settings also closed the print window")
        }
        try await Task.sleep(for:.milliseconds(45))
        let settled = (now() - started) / 1e6
        let net = heap() - oldHeap
        cancel.performClick(nil)
        try await wait { owner.attachedSheet == nil }
        try check(owner.firstResponder === docEditor && docEditor.selectedRange() == sourceSelection &&
                  owner.alphaValue == 0 && printed.alphaValue == 0 && !NSApp.isActive,
                  "Print cancel lost exterior focus or activated the test")
        return ["sizes":sizes,"controls":controls,"nonHiddenControls":potentialControls.count,
                "openMS":phase,"geometryMS":afterGeometry,
                "settledMS":settled,"netHeapBytes":net,"ownerSelectionPreserved":true,"softwareBitmapProduced":false]
    }

    private static func wait(_ test:() -> Bool) async throws {
        for _ in 0..<120 {
            if test() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Failure(errorDescription:"Timed out waiting for AppKit sheet")
    }

    private static func all(_ view:NSView) -> [NSView] { [view]+view.subviews.flatMap(all) }
    private static func check(_ value:Bool,_ note:String) throws { if !value { throw Failure(errorDescription:note) } }
    private static func need<T>(_ value:T?,_ note:String) throws -> T {
        guard let value else { throw Failure(errorDescription:note) }
        return value
    }
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) }
    private static func heap() -> Int {
        var stats=malloc_statistics_t()
        malloc_zone_statistics(nil,&stats)
        return Int(stats.size_in_use)
    }
}
