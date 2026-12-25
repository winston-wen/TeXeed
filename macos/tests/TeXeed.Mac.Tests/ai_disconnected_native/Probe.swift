import AppKit

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    static func check(_ ok: Bool, _ what: String) throws {
        if !ok { throw Failure(message: what) }
    }
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }
    static func nodes(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(nodes) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func run() async throws {
        let args = CommandLine.arguments
        let baseline = args.contains("--baseline")
        let window = TeXeedWindow(contentRect: NSRect(x: -2200, y: -1000, width: 860, height: 727),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        let host = window.contentView!
        pane.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(pane)
        let widthConstraint = pane.widthAnchor.constraint(equalToConstant: 860)
        NSLayoutConstraint.activate([widthConstraint, pane.heightAnchor.constraint(equalToConstant: 727),
                                     pane.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                     pane.topAnchor.constraint(equalTo: host.topAnchor)])
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        var settings = 0
        controller.onSettingsRequested = { settings += 1 }
        let initial = heap(), start = ProcessInfo.processInfo.systemUptime
        controller.show(root: args[1], selecting: "root")
        let editor = nodes(pane).compactMap { $0 as? AIComposer }.first!
        func button(_ name: String) throws -> NSButton {
            guard let b = nodes(pane).compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == name })
            else { throw Failure(message: "missing " + name) }
            return b
        }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ owner: NSWindow) throws {
            let text = code == 53 ? "\u{1b}" : "\r"
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: owner.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { throw Failure(message: "key") }
            NSApp.sendEvent(event)
        }
        func notice() -> String {
            let field = nodes(pane).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerNoticeText" && !$0.isHiddenOrHasHiddenAncestor }
            return field?.accessibilityValue() as? String ?? ""
        }
        let draft = "一二三四五\n甲乙丙丁戊\n三\n四\n五"
        for _ in 0..<300 where editor.string != draft { try await Task.sleep(for: .milliseconds(10)) }
        try check(editor.string == draft, "draft missing")
        try await Task.sleep(for: .milliseconds(320))
        pane.layoutSubtreeIfNeeded()
        let settled = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let net = heap() - initial
        let visible = nodes(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let send = try button("发送"), model = try button("AI 对话模型"), effort = try button("AI 推理强度")
        let begin = ProcessInfo.processInfo.systemUptime
        send.performClick(nil)
        let dispatch = (ProcessInfo.processInfo.systemUptime - begin) * 1000
        try await Task.sleep(for: .milliseconds(580))
        pane.layoutSubtreeIfNeeded()
        let elapsed = (ProcessInfo.processInfo.systemUptime - begin) * 1000
        let missing = "请在 AI 设置中激活已配置的连接。"
        var layouts: [String: [String: [CGFloat]]] = [:]
        if !baseline {
            try check(send.isEnabled && !send.isHidden && window.firstResponder === send, "send focus")
            try check(notice() == missing && settings == 0 && editor.string == draft, "missing connection " + notice())
            try check(model.title.isEmpty && effort.title == "服务端默认", "placeholder " + model.title)
            try check(send.toolTip == "发送 · Ctrl+Enter" && editor.toolTip?.contains("Ctrl+Enter") == true, "tips")
            for b in [model, effort] {
                b.performClick(nil)
                try await Task.sleep(for: .milliseconds(60))
                guard let panel = window.childWindows?.first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.ChoicesPopup" })
                else { throw Failure(message: "no popup for " + b.title) }
                if b === model { try check(panel.frame.size == NSSize(width: 94, height: 2), "model frame \(panel.frame)") }
                else { try check(abs(panel.frame.height - 29.29) < 1, "effort frame \(panel.frame)") }
                try key(53, [], window)
                try check(panel.parent == nil && window.firstResponder === b, "escape focus " + b.title)
            }
            try check(window.makeFirstResponder(editor), "editor")
            editor.setSelectedRange(NSRange(location: 2, length: 0))
            for flags: NSEvent.ModifierFlags in [.control, .command] {
                pane.showNotice("")
                try key(36, flags, window)
                try check(notice() == missing && window.firstResponder === editor && editor.selectedRange().location == 2 &&
                          editor.string == draft, "shortcut \(flags) \(notice())")
            }
            editor.string = ""
            try key(36, .control, window)
            try check(notice() == "请输入问题，或选择要发送的标注。" && settings == 0, "blank")
            editor.string = draft
            pane.showNotice("")
            func frame(_ node: NSView) -> [CGFloat] {
                let rect = pane.convert(node.bounds, from: node)
                return [rect.minX, pane.isFlipped ? rect.minY : pane.bounds.height - rect.maxY, rect.width, rect.height]
            }
            func click(_ x: CGFloat, _ y: CGFloat) throws {
                let point = pane.convert(NSPoint(x: x, y: pane.isFlipped ? y : pane.bounds.height - y), to: nil)
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                }
                NSApp.postEvent(event(.leftMouseUp), atStart: true)
                let down = event(.leftMouseDown)
                if window.isKeyWindow && NSApp.isActive {
                    window.sendEvent(down)
                } else {
                    // An inactive offscreen window may discard a synthetic first click.
                    guard let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point) else {
                        throw Failure(message: "No target at \(x), \(y)")
                    }
                    if hit is NSTextView && hit.acceptsFirstResponder { window.makeFirstResponder(hit) }
                    hit.mouseDown(with: down)
                }
                if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                    window.sendEvent(up)
                }
            }
            for width: CGFloat in [860, 520, 380, 320] {
                widthConstraint.constant = width
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(70))
                pane.layoutSubtreeIfNeeded()
                let row = nodes(pane)
                var fields: [String: [CGFloat]] = [:]
                for id in ["TeXeed.AI.ComposerPanel", "TeXeed.AI.ComposerEditor", "TeXeed.AI.ComposerFooter",
                           "TeXeed.AI.ComposerBadgesViewport", "TeXeed.AI.ReadingHistoryScroll", "TeXeed.AIComposerLineNumbers"] {
                    guard let node = row.first(where: { $0.accessibilityIdentifier() == id }) else { throw Failure(message: id) }
                    fields[id] = frame(node)
                }
                for name in ["添加圈点与对话操作", "会话权限", "AI 对话模型", "AI 推理强度", "发送", "引导当前任务", "排队作为下一轮", "引用 · 0", "附件 · 0"] {
                    fields[name] = frame(try button(name))
                }
                let compact = width < 520
                try check(fields["TeXeed.AI.ComposerPanel"] == [0, compact ? 580 : 606, width, compact ? 147 : 121],
                          "panel \(width): \(fields)")
                try check(fields["TeXeed.AI.ComposerEditor"] == [21, compact ? 581 : 607, width - 36, 81], "editor")
                try check(fields["发送"] == [width - 50, 692, 24, 24], "send")
                try check(fields["引导当前任务"] == [width - 50, compact ? 589 : 615, 24, 24], "steer")
                try check(fields["排队作为下一轮"] == [width - 50, compact ? 620 : 646, 24, 24], "queue")
                if width == 860 {
                    guard let viewport = editor.enclosingScrollView as? AIComposerViewport,
                          let ruler = viewport.verticalRulerView as? AIComposerLineNumbers else { throw Failure(message: "input") }
                    try check(frame(ruler) == [21,607,33,81] && frame(viewport.contentView) == [21,619,789,60], "gutter or clip")
                    let plus = try button("添加圈点与对话操作")
                    for (x,y) in [(35,609),(35,614),(35,629),(35,684),(110,609),(110,614),(110,629),(110,684),(782,629),(782.5,629),(790,629)] as [(CGFloat,CGFloat)] {
                        editor.setSelectedRange(NSRange(location: 8, length: 0))
                        viewport.contentView.scroll(to: NSPoint(x: viewport.contentView.bounds.minX,y:0))
                        try check(window.makeFirstResponder(plus), "plus focus")
                        try click(x,y)
                        let text = y == 629 && x >= 54 && x <= 782
                        let focus = y >= 611 && x >= 54
                        try check(window.firstResponder === (focus ? editor as NSView : plus as NSView),
                                  "focus at \(x) \(y) was \(String(describing: window.firstResponder))")
                        try check(editor.selectedRange().location == (text ? (x == 110 ? 4 : 5) : 8),
                                  "caret at \(x) \(y): \(editor.selectedRange())")
                    }
                    try check(window.makeFirstResponder(plus), "plus")
                    try click(803,687.5)
                    try check(abs(viewport.contentView.bounds.minY - 40) < 0.01 && window.firstResponder === plus &&
                              ruler.visibleLabels().map(\.number) == [3,4,5], "rail page y=\(viewport.contentView.bounds.minY) focus=\(String(describing: window.firstResponder)) labels=\(ruler.visibleLabels().map(\.number))")
                }
                if width == 520 {
                    let files = try button("附件 · 0"), refs = try button("引用 · 0")
                    try check([files, refs].allSatisfy { abs($0.visibleRect.intersection($0.bounds).width - $0.bounds.width) < 0.5 },
                              "Reference row clips buttons at 520 points")
                    let center = files.convert(NSPoint(x: files.bounds.midX, y: files.bounds.midY), to: nil)
                    let hit = pane.hitTest(center)
                    try check(hit === files, "Attachment center missed the button")
                    try check(window.makeFirstResponder(refs) && pane.moveConversationFocus(reverse: false) &&
                              window.firstResponder === files, "attachment loses Tab focus")
                }
                layouts[String(Int(width))] = fields
            }
        }
        controller.close()
        await controller.finishCleanup()
        let data: [String: Any] = ["openMs": settled, "netHeap": net, "controls": visible, "dispatchMs": dispatch,
                                   "settledMs": elapsed, "settings": settings, "layouts": layouts]
        print(String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self))
    }
}
