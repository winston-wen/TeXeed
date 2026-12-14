import AppKit

@main @MainActor struct ComposerModelsProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    @MainActor final class MenuProbe: NSObject {
        let choice: String?
        var rows: [String]?
        var checked: String?
        var allEnabled = false
        var openedAt = 0.0

        init(_ choice: String?) { self.choice = choice }

        @objc func opened(_ note: Notification) {
            guard let menu = note.object as? NSMenu, rows == nil else { return }
            rows = menu.items.map(\.title)
            checked = menu.items.first { $0.state == .on }?.title
            allEnabled = menu.items.allSatisfy(\.isEnabled)
            openedAt = ComposerModelsProbe.clock()
            let timer = Timer(timeInterval: 0.04, target: self, selector: #selector(finish(_:)), userInfo: menu, repeats: false)
            RunLoop.current.add(timer, forMode: .eventTracking)
            RunLoop.current.add(timer, forMode: .common)
        }

        @objc func finish(_ timer: Timer) {
            guard let menu = timer.userInfo as? NSMenu else { return }
            if let choice, let item = menu.item(withTitle: choice), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
            }
            menu.cancelTracking()
        }
    }

    @MainActor struct Pane {
        let view: AIWorkspaceView
        let controller: AIWorkspaceController
        var input: NSTextView? { walk(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" } }
        var model: NSButton? { button("AI 对话模型", view) }
        var effort: NSButton? { button("AI 推理强度", view) }
        var permission: NSButton? { button("会话权限", view) }
    }

    static func main() {
        let app = NSApplication.shared
        let picker = CommandLine.arguments.contains("--picker")
        app.setActivationPolicy(picker ? .prohibited : .accessory)
        Task {
            do { if picker { try await pickerProbe(); exit(0) }; try await run(); print("PASS native model, reasoning, permission, independent drafts and loopback send"); exit(0) }
            catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1) }
        }
        app.run()
    }

    /// Exercise the real owned popup without changing the active desktop application.
    static func pickerProbe() async throws {
        let window = NSWindow(contentRect: NSRect(x: -3000, y: 30, width: 876, height: 727),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let anchor = AIComposerKeyboardButton("测试模型", fire: {})
        anchor.frame = NSRect(x: 400, y: 300, width: 94, height: 24)
        pane.addSubview(anchor)
        pane.layoutSubtreeIfNeeded()
        let choices: [AIComposerChoice] = (0..<24).map { (i: Int) -> AIComposerChoice in
            AIComposerChoice(id: String(i), label: i == 2 ? "English Long Model Name 2026 中文测试模型超长名称 ABCDEFGHIJ"
                : i == 0 ? "中文" : i == 1 ? "Mini" : "Model " + String(i))
        }
        let checkResult = !CommandLine.arguments.contains("--record")
        var records: [[String:Any]] = []
        func open(_ index: Int) throws -> (NSWindow, NSView, NSScrollView) {
            pane.showComposerMenu(choices, selected: String(index), anchor: anchor) { _ in }
            let popup = try require("popup", choicesWindow(window))
            let list = try list(in: popup)
            popup.contentView?.layoutSubtreeIfNeeded()
            return (popup, list, try require("scroll", list.enclosingScrollView))
        }
        func rgb(_ color: NSColor?) -> [Int] {
            guard let c = color?.usingColorSpace(.sRGB) else { return [] }
            return [c.redComponent,c.greenComponent,c.blueComponent].map {Int(($0*255).rounded())}
        }
        try autoreleasepool { () throws -> Void in
            for dark in [true,false] {
                pane.applyTheme(dark: dark)
                let (popup, table, scroll) = try open(0)
                let first = rows(table)[0], second = rows(table)[1]
                let label = try require("caption", first.subviews.compactMap { $0 as? NSTextField }.first)
                let other = try require("second", second.subviews.compactMap { $0 as? NSTextField }.first)
                let normal = rgb(other.textColor), selected = rgb(label.textColor)
                let hover = rgb(first.layer?.backgroundColor.flatMap { NSColor(cgColor:$0) })
                let rail = try require("rail",scroll.verticalScroller)
                let frame = window.convertToScreen(anchor.convert(anchor.bounds,to:nil))
                var stops = [[Double]]()
                @MainActor func sample() {
                    let id = (popup.firstResponder as? NSView)?.accessibilityIdentifier() ?? ""
                    let hot = rows(table).first { $0.layer?.backgroundColor?.alpha == 1 }
                    let index = Double(id.split(separator:".").last ?? "") ?? -1
                    let active = Double(hot?.accessibilityIdentifier().split(separator:".").last ?? "") ?? -1
                    stops.append([index,active,scroll.contentView.bounds.minY/27.29,Double(rows(table).count)])
                }
                sample()
                for code: UInt16 in [121,121,121,116,116,115,119,115] {
                    try key(popup,code,"x")
                    sample()
                }
                let glyphFrame = label.convert(label.bounds,to:first)
                let fraction = rail.knobProportion
                let wheel = try require("wheel",CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1,
                                                        wheel1:-1,wheel2:0,wheel3:0).flatMap(NSEvent.init(cgEvent:)))
                scroll.scrollWheel(with:wheel)
                sample()
                try key(popup,125,"x")
                sample()
                for _ in 2...11 { try key(popup,125,"x"); sample() }
                try key(popup,53,"\u{1b}")
                let restored = window.firstResponder === anchor
                var offsets: [Double] = []
                for index in [1,5,10,11,12,13,16,23] {
                    let (again, _, secondScroll) = try open(index)
                    let offset = secondScroll.contentView.bounds.minY/27.29
                    offsets.append(offset)
                    if checkResult { try check(abs(offset-Double(min(index,13))) < 0.01, "Opening \(index) at \(offset)") }
                    try key(again,53,"\u{1b}")
                }
                let longFrame = popup.frame
                var small: [[CGFloat]] = []
                for count in [2,3] {
                    pane.showComposerMenu(Array(choices.prefix(count)), selected: choices[0].id, anchor: anchor) { _ in }
                    let short = try require("short menu", choicesWindow(window))
                    small.append([short.frame.width,short.frame.height])
                    try key(short,53,"\u{1b}")
                }
                let row: [String:Any] = ["dark":dark,"width":longFrame.width,"height":longFrame.height,"small":small,
                    "xDelta":longFrame.minX-frame.minX,"rail":rail.frame.width,"normal":normal,"selected":selected,
                    "hover":hover,"stops":stops,"fraction":fraction,"textX":glyphFrame.minX,"initialOffsets":offsets,"restored":restored]
                records.append(row)
                if checkResult {
                    let targets = [(0,0),(10,0),(21,11),(23,13),(13,13),(2,2),(0,0),(23,13),(0,0),(0,3)] + (1...11).map { ($0, $0 == 11 ? 1 : 0) }
                    for (state,target) in zip(stops,targets) {
                        try check(state[0] == Double(target.0) && state[1] == state[0] &&
                                  abs(state[2]-Double(target.1)) < 0.01 && state[3] <= 13, "Navigation \(row)")
                    }
                    try check(abs(fraction-11.0/24) < 0.001 && abs(glyphFrame.minX-8) < 0.01, "Item geometry \(row)")
                    try check(normal == (dark ? [255,241,243] : [31,35,40]) &&
                              selected == (dark ? [249,204,108] : [9,105,218]) &&
                              hover == (dark ? [75,66,66] : [221,244,255]), "Theme \(row)")
                    if CommandLine.arguments.contains("--windows-fonts") {
                        try check(abs(longFrame.width-424.31) <= 1 && abs(small[1][0]-410.31) <= 1, "Mixed-language width \(row)")
                    }
                    try check(restored && abs(longFrame.minX-frame.minX) <= 0.5 && abs(longFrame.height-320) <= 0.5 &&
                        abs(small[0][0]-94) <= 0.5 && abs(small[0][1]-56.58) <= 1 && abs(small[1][1]-83.87) <= 1 &&
                        abs(rail.frame.width-14) <= 0.5, "Popup layout or focus \(row)")
                }
            }
        }
        let startBytes = heap(), start = clock()
        var visible = 0
        for _ in 0..<5 {
            let (popup, table, _) = try open(0)
            for code: UInt16 in [121,121,121,116,116,115,119,115] {
                try key(popup,code,"x")
                popup.contentView?.layoutSubtreeIfNeeded()
                visible = max(visible,rows(table).count)
            }
            try key(popup,53,"\u{1b}")
        }
        let sync = clock() - start
        let immediate = heap() - startBytes
        try await Task.sleep(for: .milliseconds(80))
        let metrics: [String:Any] = ["sync":sync,"settled":clock()-start,"heap":heap()-startBytes,
                                    "immediateHeap":immediate,"rows":visible]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:["records":records,"metrics":metrics],options:.sortedKeys))
    }

    static func run() async throws {
        let project = CommandLine.arguments[1]
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let measuring = CommandLine.arguments.contains("--measure")
        let historical = CommandLine.arguments.contains("--historical")
        let checkContext = CommandLine.arguments.contains("--check-context")
        let checkDefaults = CommandLine.arguments.contains("--check-defaults")
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1030, height: 640), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        #if TEXEED_MODEL_CANDIDATE
        let models = AIComposerModelDirectory()
        let left = makePane(window, controller: { AIWorkspaceController(view: $0, window: window, composerModels: models) })
        let right = makePane(window, controller: { AIWorkspaceController(view: $0, window: window, composerModels: models) })
        #else
        let left = makePane(window, controller: { AIWorkspaceController(view: $0, window: window) })
        let right = makePane(window, controller: { AIWorkspaceController(view: $0, window: window) })
        #endif
        let stack = NSStackView(views: [left.view, right.view])
        stack.distribution = .fillEqually
        window.contentView = stack
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        let openStart = clock(), openHeap = heap()
        left.controller.show(root: project, selecting: "left")
        right.controller.show(root: project, selecting: "right")

        let leftDraft = "左栏未发送草稿 A-23", rightDraft = "右栏未发送草稿 B-47"
        try await until("same two drafts visible") { left.input?.string == leftDraft && right.input?.string == rightDraft }
        let openMs = clock() - openStart
        if !historical {
            try await until("initial A and B model names and different reasoning") {
                left.model?.title == "模型 A" && right.model?.title == "模型 B" && left.effort?.title == "低" && right.effort?.title == "中" &&
                left.model?.isEnabled == true && right.model?.isEnabled == true
            }
        }
        if checkDefaults {
            var opened = BridgeRequest("aiNotebook")
            opened.root = project
            opened.conversationId = "left"
            opened.preserveActiveConversation = true
            let first: AINotebook = try await Bridge.required(opened)
            try check(first.conversations.first(where: { $0.id == "left" })?.selectedModelId == "fixture-alpha",
                      "no-model conversation's current default was not persisted")
        }
        let catalogMs = clock() - openStart
        if checkContext {
            try check(label("当前工作区", left.view)?.stringValue == "两个测试模型" &&
                      label("当前工作区", right.view)?.stringValue == "两个测试模型", "the two panes show the wrong active connection")
            try check(label("上下文使用百分比", left.view)?.stringValue == "0.0%" &&
                      label("上下文使用百分比", right.view)?.stringValue == "—", "initial usage ignores model capacity")
        }
        try await Task.sleep(for: .milliseconds(250))
        var readings = ["openMs": openMs, "catalogMs": catalogMs, "openLiveBytes": Double(heap() - openHeap), "idleControls": Double(controls(stack))]
        let model = try require("model control", left.model ?? button("fixture-alpha · low", left.view))
        let popupStart = clock(), popupHeap = heap()
        if historical {
            model.performClick(nil)
            try await until("historical model dialog opened") { window.attachedSheet != nil }
            let sheet = try require("historical sheet", window.attachedSheet)
            readings["modelMenuMs"] = clock() - popupStart
            readings["openedControls"] = Double(controls(stack) + controls(try require("sheet content", sheet.contentView)))
            window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        } else {
            readings["modelMenuMs"] = try menu(model, ["模型 A", "模型 B"], checked: "模型 A") - popupStart
            readings["openedControls"] = Double(controls(stack) + lastMenuControls)
        }
        try await Task.sleep(for: .milliseconds(250))
        readings["menuLiveBytes"] = Double(heap() - popupHeap)
        if measuring {
            try await measureComposerOptions(window, left.view, readings: &readings)
            let resizeStart = clock(), resizeHeap = heap()
            window.setContentSize(NSSize(width: 760, height: 640))
            stack.layoutSubtreeIfNeeded()
            readings["narrowLayoutMs"] = clock() - resizeStart
            try await Task.sleep(for: .milliseconds(70))
            readings["narrowSettledMs"] = clock() - resizeStart
            readings["narrowLiveBytes"] = Double(heap() - resizeHeap)
            readings["narrowControls"] = Double(controls(stack))
            readings["narrowPaneWidth"] = left.view.bounds.width
        }
        try JSONSerialization.data(withJSONObject: readings, options: .sortedKeys).write(to: output.appendingPathComponent("metrics.json"))
        if measuring {
            for pane in [left, right] { pane.controller.close(); await pane.controller.finishCleanup() }
            return
        }

        let leftEffort = try require("left effort", left.effort), rightEffort = try require("right effort", right.effort)
        let rightModel = try require("right model", right.model), permission = try require("permission", left.permission)
        if nativeChoices {
            // The shared stack above intentionally lets each fixture reach its
            // minimum width for the model comparison. Use a window-sized pane
            // for pointer tests, so no arranged view extends outside its host.
            stack.removeArrangedSubview(left.view)
            left.view.removeFromSuperview()
            window.contentView = left.view
            left.view.layoutSubtreeIfNeeded()
            let input = try require("left composer", left.input)
            try verifyChoices(window, permission, input)
            try verifyBlankSend(window, left)
            try check(input.string == leftDraft, "Empty-send probe did not restore the fixture draft")
            #if TEXEED_MODEL_CANDIDATE
            try verifyScrollableChoices(window, left, model)
            if button("添加圈点与对话操作", left.view)?.menu == nil {
                try await verifyOptions(window, left, input)
            }
            #endif
            window.contentView = stack
            stack.insertArrangedSubview(left.view, at: 0)
            stack.layoutSubtreeIfNeeded()
        }
        _ = try menu(rightEffort, ["默认·中", "中", "低"], checked: "中")
        for control in [model, leftEffort, permission] {
            let event = try require("secondary click event", NSEvent.mouseEvent(with: .rightMouseDown, location: control.convert(.zero, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            try check(control.menu(for: event) == nil, "secondary click on \(control.title) yielded a context menu")
        }
        _ = try menu(permission, ["完全访问", "执行前询问", "只读"], checked: "完全访问", choose: "执行前询问")
        try await until("permission flipped within same pane") { permission.title == "执行前询问" }
        try check(right.permission?.title == "完全访问", "permission changed other conversation")
        _ = try menu(leftEffort, ["默认·低", "低", "高"], checked: "低", choose: "高")
        try await until("Alpha explicit high saved") { leftEffort.title == "高" && leftEffort.isEnabled }
        _ = try menu(model, ["模型 A", "模型 B"], checked: "模型 A", choose: "模型 B")
        try await until("unsupported high becomes Beta server default") { leftEffort.title == "默认·中" && model.title == "模型 B" && model.isEnabled }
        try check(leftEffort.toolTip == "不发送 reasoning.effort，由服务端决定。模型目录默认值：中", "server default tooltip differs")
        try check(left.input?.string == leftDraft && right.input?.string == rightDraft && rightEffort.title == "中",
                  "model switch replaced a draft or the other pane's effort: left=\(left.input?.string ?? "missing"), right=\(right.input?.string ?? "missing"), effort=\(rightEffort.title)")

        let send = try require("send", button("发送", left.view))
        send.performClick(nil)
        try await until("actual Beta request and only active pane disabled") {
            exists("request-0", output) && !model.isEnabled && !leftEffort.isEnabled && rightModel.isEnabled && rightEffort.isEnabled
        }
        try Data().write(to: output.appendingPathComponent("release-0"))
        try await until("reply saved and controls re-enabled") { model.isEnabled && left.input?.string.isEmpty == true }
        if checkContext {
            let usage = try require("usage after Beta", label("上下文使用百分比", left.view))
            try check(usage.stringValue == "—" && usage.toolTip?.contains("105 tokens") == true,
                      "Beta usage invented a percentage or dropped the measured tokens")
        }

        _ = try menu(leftEffort, ["默认·中", "中", "低"], checked: "默认·中", choose: "低")
        try await until("Beta explicit low saved") { leftEffort.title == "低" && model.isEnabled }
        try Data().write(to: output.appendingPathComponent("hide-beta"))
        try menuCommand("刷新模型", right.view)
        try await until("unavailable Beta displayed with saved ID and effort") {
            rightModel.title == "fixture-beta（当前不可用）" && rightEffort.title == "中（当前不可用）" &&
            model.title == "fixture-beta（当前不可用）" && leftEffort.title == "低（当前不可用）"
        }
        _ = try menu(rightModel, ["模型 A", "fixture-beta（当前不可用）"], checked: "fixture-beta（当前不可用）")
        _ = try menu(rightEffort, ["服务端默认", "中（当前不可用）"], checked: "中（当前不可用）")
        try require("send on missing model", button("发送", right.view)).performClick(nil)
        try await until("unavailable rejected without consuming draft") {
            walk(right.view).contains { view in
                let message = (view.accessibilityValue() as? String) ?? (view as? NSTextField)?.stringValue
                return message?.hasPrefix("当前会话选择的模型暂不可用") == true
            }
        }
        try check(right.input?.string == rightDraft && !exists("request-1", output), "missing Beta consumed the draft or sent a request")
        right.controller.close()
        await right.controller.finishCleanup()
        right.controller.show(root: project, selecting: "right")
        try await until("reopen retained missing model and draft") {
            right.input?.string == rightDraft && rightModel.title == "fixture-beta（当前不可用）" && rightEffort.title == "中（当前不可用）"
        }

        try FileManager.default.removeItem(at: output.appendingPathComponent("hide-beta"))
        try menuCommand("刷新模型", right.view)
        try await until("catalog restore retained two choices of effort for the same Beta") {
            rightModel.title == "模型 B" && rightEffort.title == "中" && model.title == "模型 B" && leftEffort.title == "低"
        }
        _ = try menu(model, ["模型 A", "模型 B"], checked: "模型 B", choose: "模型 A")
        try await until("Alpha keeps supported low") { leftEffort.title == "低" && model.title == "模型 A" && model.isEnabled }
        if checkContext {
            let usage = try require("usage after selecting Alpha", label("上下文使用百分比", left.view))
            try check(usage.stringValue == "0.0%", "Alpha incorrectly reused Beta's usage")
            let input = try require("left composer", left.input)
            window.makeFirstResponder(input)
            input.insertText("测量模型 A 的占用", replacementRange: NSRange(location: 0, length: 0))
            try require("send Alpha turn", button("发送", left.view)).performClick(nil)
            try await until("Alpha request left the app") { exists("request-1", output) }
            try Data().write(to: output.appendingPathComponent("release-1"))
            try await until("measured use 105 of 1000") {
                usage.stringValue == "10.5%" && usage.toolTip?.contains("105 tokens") == true && model.isEnabled
            }
            try check(label("上下文使用百分比", right.view)?.stringValue == "—", "usage leaked into another pane")
            left.controller.close()
            await left.controller.finishCleanup()
            left.controller.show(root: project, selecting: "left")
            try await until("measured usage survived reopen") { usage.stringValue == "10.5%" }
            // NSWindow may increase its requested size to fit this NSStackView.
            // Set the pane bounds explicitly as the workspace divider does.
            stack.removeArrangedSubview(left.view)
            left.view.removeFromSuperview()
            let compact = NSView(frame: stack.bounds)
            window.contentView = compact
            compact.addSubview(left.view)
            left.view.translatesAutoresizingMaskIntoConstraints = false
            let paneGuides = [
                left.view.leadingAnchor.constraint(equalTo: compact.leadingAnchor),
                left.view.topAnchor.constraint(equalTo: compact.topAnchor),
                left.view.heightAnchor.constraint(equalTo: compact.heightAnchor),
                left.view.widthAnchor.constraint(equalToConstant: 380)
            ]
            NSLayoutConstraint.activate(paneGuides)
            compact.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(70))
            let rowControls: [NSView] = [model, leftEffort, permission, usage, try require("send at 380 points", button("发送", left.view))]
            try check(rowControls.allSatisfy { left.view.bounds.contains(left.view.convert($0.bounds, from: $0)) && !$0.visibleRect.isEmpty },
                      "380 point footer loses a model, effort, permission, usage or send control")
            let footer = try require("responsive footer", walk(left.view).first { NSStringFromClass(type(of: $0)).hasSuffix("AIComposerFooter") })
            try check(left.view.bounds.width == 380 && footer.bounds.height >= 65 &&
                      abs(footer.convert(model.bounds, from: model).midY - footer.convert(permission.bounds, from: permission).midY) >= 26,
                      "380 point pane did not reflow the input controls: pane \(left.view.bounds.width), footer \(footer.bounds.height)")
            NSLayoutConstraint.deactivate(paneGuides)
            left.view.removeFromSuperview()
            window.contentView = stack
            stack.insertArrangedSubview(left.view, at: 0)
        }
        if checkDefaults {
            try Data().write(to: output.appendingPathComponent("hide-alpha"))
            try menuCommand("刷新模型", right.view)
            try await until("existing Alpha stays unavailable at global default fallback") {
                model.title == "fixture-alpha（当前不可用）" && rightModel.title == "模型 B"
            }
            var request = BridgeRequest("aiNew")
            request.root = project
            request.reuseEmptyConversation = true
            let notebook: AINotebook = try await Bridge.required(request)
            let new = notebook.conversations.first { $0.id == notebook.activeConversationId }
            try check(new?.selectedModelId == "fixture-beta" && new?.selectedReasoningEffort == "low",
                      "new conversation did not use the replacement default and compatible effort")
            try check(notebook.conversations.first(where: { $0.id == "left" })?.selectedModelId == "fixture-alpha",
                      "global fallback switched an existing conversation")
        }
        for pane in [left, right] { pane.controller.close(); await pane.controller.finishCleanup() }
    }

    static func makePane(_ window: NSWindow, controller makeController: (AIWorkspaceView) -> AIWorkspaceController) -> Pane {
        let view = AIWorkspaceView(frame: .zero)
        view.applyTheme(dark: true)
        let controller = makeController(view)
        controller.onOpenConversation = { _, _, _, _ in }
        return Pane(view: view, controller: controller)
    }

    static var nativeChoices = false
    static var lastMenuControls = 0

    static func choicesWindow(_ owner: NSWindow?) -> NSWindow? {
        owner?.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ChoicesPopup" }
    }

    static func list(in popup: NSWindow) throws -> NSView {
        try require("choices list", popup.contentView.flatMap {
            walk($0).first { $0.accessibilityIdentifier() == "TeXeed.AI.ChoicesList" }
        })
    }

    static func rows(_ list: NSView) -> [NSView] {
        list.subviews.sorted { $0.frame.minY < $1.frame.minY }
    }

    static func key(_ window: NSWindow, _ code: UInt16, _ char: String, _ flags: NSEvent.ModifierFlags = []) throws {
        let event = try require("key event", NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }

    static func click(_ view: NSView, at location: NSPoint? = nil) throws {
        let window = try require("mouse window", view.window)
        let visible = view is NSTextView ? view.visibleRect : view.bounds
        let point = view.convert(location ?? NSPoint(x: visible.midX, y: visible.midY), to: nil)
        let root = try require("mouse root", window.contentView)
        let hit = root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        if visible.isEmpty || (hit !== view && hit?.isDescendant(of: view) != true) {
            var chain: [String] = []
            var item: NSView? = view
            while let ancestor = item {
                chain.append("\(type(of: ancestor)): \(ancestor.frame) / \(ancestor.convert(point, from: nil))")
                item = ancestor.superview
            }
            throw Failure(errorDescription: "pointer at \(point) hit \(String(describing:hit)): \(chain.joined(separator: "; "))")
        }
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType, _ time: TimeInterval) throws -> NSEvent {
            try require("mouse event", NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: time, windowNumber: window.windowNumber, context: nil,
                eventNumber: 91, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp, now + 0.01), atStart: true)
        NSApp.sendEvent(try event(.leftMouseDown, now))
        // If the popup captured the press, deliver the matching release outside the normal loop.
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(up)
        }
    }

    static func verifyChoices(_ window: NSWindow, _ permission: NSButton, _ input: NSTextView) throws {
        window.makeFirstResponder(permission)
        try key(window, 36, "\r")
        try key(window, 49, " ")
        try check(choicesWindow(window) == nil, "closed Enter/Space opened the dropdown")
        try key(window, 118, "\u{f707}")
        let popup = try require("F4 choices popup", choicesWindow(window))
        let table = try list(in: popup)
        let visible = rows(table)
        try check(visible.count == 3, "permission list is not three visible rows")
        let first = visible[0], second = visible[1], third = visible[2]
        let frame = window.convertToScreen(permission.convert(permission.bounds, to: nil))
        try check(!popup.canBecomeMain && popup.parent === window && window.firstResponder === permission,
                  "selector transferred main window or lost the anchor")
        try check(abs(popup.frame.minX - frame.minX) <= 1 && abs(popup.frame.height - 83.87) <= 1,
                  "selector frame does not anchor to the button: \(popup.frame), \(frame)")
        try check(abs(first.frame.height - 27.29) < 0.05 && first.frame.minY == 0 && popup.firstResponder === first,
                  "initial row geometry or focus differs: \(first.frame), \(String(describing:popup.firstResponder))")
        try key(popup, 125, "\u{f701}")
        let hot = second.layer?.backgroundColor
        try check(popup.firstResponder === second && first.isAccessibilitySelected() && hot?.alpha == 1
            && first.layer?.backgroundColor?.alpha == 0, "arrow failed to separate selected row from focus/highlight")
        try key(popup, 48, "\t")
        try check(popup.firstResponder === third && second.layer?.backgroundColor == hot && first.isAccessibilitySelected(),
                  "Tab unexpectedly changed selection or hover")
        try key(popup, 49, " ")
        try check(choicesWindow(window) === popup && popup.firstResponder === third, "open Space changed the dropdown")
        try key(popup, 53, "\u{1b}")
        try check(choicesWindow(window) == nil && window.firstResponder === permission && permission.title == "完全访问",
                  "Escape did not close without committing")

        input.setSelectedRange(NSRange(location: 1, length: 0))
        try key(window, 118, "\u{f707}")
        try click(input)
        try check(choicesWindow(window) == nil && window.firstResponder === input && input.selectedRange().location != 1,
                  "a keyboard-opened popup consumed the editor click")

        input.setSelectedRange(NSRange(location: 1, length: 0))
        try click(permission)
        try check(choicesWindow(window) != nil, "pointer could not open selector")
        try click(input)
        try check(choicesWindow(window) == nil && window.firstResponder === permission && input.selectedRange().location == 1,
                  "a pointer-opened popup leaked the first outside click to the editor")
        try click(input)
        try check(window.firstResponder === input && input.selectedRange().location != 1,
                  "a pointer-opened popup swallowed a second click")
    }

    #if TEXEED_MODEL_CANDIDATE
    static func verifyScrollableChoices(_ window: NSWindow, _ pane: Pane, _ model: NSButton) throws {
        let options = (0..<24).map { index in
            AIComposerChoice(id: "picker-probe-\(index)", label: index == 7
                ? "GPT-6.2-Astra 企业研究混合版本 Expanded" : "回环模型 \(index)")
        }
        var saved: String?
        pane.view.showComposerMenu(options, selected: options[0].id, anchor: model) { saved = $0 }
        let popup = try require("24-item popup", choicesWindow(window))
        let content = try require("24-item surface", popup.contentView)
        let list = try list(in: popup)
        let scroll = try require("choice scroll", list.enclosingScrollView)
        let rail = try require("choice rail", scroll.verticalScroller)
        try check(abs(popup.frame.height - 320) <= 1 && abs(rail.frame.width - 14) <= 0.5 && scroll.hasVerticalScroller,
                  "24-item popup geometry \(popup.frame) rail \(rail.frame)")
        try check(rows(list).count == 12 && list.bounds.height > scroll.contentView.bounds.height,
                  "the first visible page isn't virtualized")
        try key(popup, 119, "\u{f72b}")
        try check(rows(list).count <= 13 && rows(list).last?.accessibilityIdentifier() == "TeXeed.AI.Choice.picker-probe-23" &&
                  scroll.contentView.bounds.minY > 0 &&
                  (popup.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.Choice.picker-probe-23",
                  "End did not scroll to and focus the last model")
        try key(popup, 48, "\t")
        try check(saved == nil, "Tab unexpectedly saved the model")
        try key(popup, 36, "\r")
        try check(saved == options.last?.id && choicesWindow(window) == nil && !content.bounds.isEmpty,
                  "Enter after Tab did not commit the highlighted model")
    }

    static func verifyOptions(_ window: NSWindow, _ pane: Pane, _ input: NSTextView) async throws {
        let add = try require("composer options anchor", button("添加圈点与对话操作", pane.view))
        let expected = ["上传文件", "引用文件", "引用文件夹", "添加圈点说明", "全选圈点", "清理已完成圈点", "刷新模型", "AI 设置"]
        func opened() -> NSWindow? { optionsWindow(window) }
        window.makeFirstResponder(add)
        try key(window, 109, "\u{f70d}", .shift)
        let popup = try require("options popup", opened())
        let entries = rows(try list(in: popup))
        let anchor = window.convertToScreen(add.convert(add.bounds, to: nil))
        try check(popup.parent === window && !popup.canBecomeMain && abs(popup.frame.width - 154) <= 0.5 &&
                  abs(popup.frame.height - 221.92) <= 0.5 && abs(popup.frame.minX - anchor.midX) < 1,
                  "Options window does not match the 154 × 221.92 frame: \(popup.frame) for \(anchor)")
        try check(entries.map { $0.accessibilityLabel() ?? "" } == expected, "wrong command sequence")
        let y: [CGFloat] = [5, 30.24, 55.48, 85.72, 110.96, 136.20, 166.44, 191.68]
        for (index, item) in entries.enumerated() {
            let frame = item.frame
            try check(abs(frame.minY + 1 - y[index]) < 0.05 && abs(frame.width - 144) < 0.5 &&
                      abs(frame.minX + 1 - 5) < 0.05 && abs(frame.height - 25.24) < 0.05 &&
                      item.layer?.backgroundColor?.alpha == 0, "wrong option row geometry or initial highlight: \(frame)")
        }
        try key(popup, 125, "\u{f701}")
        try check(popup.firstResponder === entries[0], "Down did not focus the first command")
        let originalTheme = pane.view.darkReadingTheme
        for dark in [false, true, originalTheme] {
            pane.view.applyTheme(dark: dark)
            popup.contentView?.layoutSubtreeIfNeeded()
            let theme = Palette(dark: dark)
            try check(entries[0].layer?.backgroundColor == theme.composerChoiceHover.cgColor &&
                      popup.firstResponder === entries[0], "Theme change lost option highlight or focus")
            for entry in entries {
                let label = try require("option label", entry.subviews.compactMap { $0 as? NSTextField }.first)
                let box = label.convert(label.bounds, to: entry)
                let top = entry.isFlipped ? box.minY : entry.bounds.height - box.maxY
                try check(label.textColor == theme.chatInk && abs(box.minX - 28) < 0.01 &&
                          abs(top + label.firstBaselineOffsetFromTop - 17.1867) < 0.01,
                          "Option text or baseline mismatch: \(box), \(label.firstBaselineOffsetFromTop)")
            }
        }
        try key(popup, 48, "\t")
        try check(popup.firstResponder === entries[1] && entries[1].layer?.backgroundColor?.alpha == 1,
                  "Tab did not move both highlight and command focus")
        try key(popup, 49, " ")
        try key(popup, 124, "\u{f703}")
        try check(opened() === popup && popup.firstResponder === entries[1], "Space or Right changed the command")
        try key(popup, 53, "\u{1b}")
        try check(opened() == nil && window.firstResponder === add, "Esc did not restore plus focus")

        try click(add)
        try check(opened() != nil, "click did not open plus")
        input.setSelectedRange(NSRange(location: 1, length: 0))
        try click(input)
        try check(opened() == nil && window.firstResponder === input && input.selectedRange().location != 1,
                  "first outside click did not put caret in the composer")

        let attachment = try require("attachment button", button("附件 · 0", pane.view))
        func items() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ItemsPopup" }
        }
        try click(add)
        let openingMenu = try require("menu before hit on attachment anchor", opened())
        let attachmentPoint = try require("exposed attachment anchor", [2.0, attachment.bounds.height - 2].compactMap { y -> NSPoint? in
            let candidate = NSPoint(x: attachment.bounds.midX, y: y)
            let screen = window.convertPoint(toScreen: attachment.convert(candidate, to: nil))
            return openingMenu.frame.contains(screen) ? nil : candidate
        }.first)
        try click(attachment, at: attachmentPoint)
        try check(opened() == nil && items() == nil && window.firstResponder === attachment,
                  "first exposed attachment click did not go to focus-only")
        try click(attachment, at: attachmentPoint)
        let old = try require("second click opens attachment popup", items())
        try click(add)
        try check(opened() == nil && items() === old && window.firstResponder === add,
                  "first reverse click changed the existing popup")
        try click(add)
        let both = try require("second reverse click opens plus", opened())
        try check(items() === old, "opening plus discarded the existing popup")
        try key(both, 53, "\u{1b}")
        try check(items() === old, "Escape removed both popups")
        let itemsContent = try require("attachment content", old.contentView)
        try click(try require("attachment Done", button("完成", itemsContent)))

        let unsent = String(decoding: Array(input.string.utf8), as: UTF8.self)
        input.setSelectedRange(NSRange(location: 1, length: 0))
        for (command, title) in [("上传文件", "选择附件"), ("引用文件", "选择要引用的文件"), ("引用文件夹", "选择附件文件夹")] {
            try menuCommand(command, pane.view)
            try await until("native owned picker: \(title)") { window.attachedSheet is NSOpenPanel }
            let picker = try require(title, window.attachedSheet as? NSOpenPanel)
            try check(picker.title == title && picker.sheetParent === window && opened() == nil,
                      "command did not transfer from the menu to the project window's own picker")
            picker.cancel(nil)
            try await until("cancelled picker restores options focus") {
                window.attachedSheet == nil && window.firstResponder === add
            }
            try check(input.string == unsent && input.selectedRange().location == 1 &&
                      button("附件 · 0", pane.view) != nil, "cancelled picker changed the draft, caret, or attachments")
        }

        window.makeFirstResponder(add)
        try key(window, 109, "\u{f70d}", .shift)
        let commandList = try require("options reopened", opened())
        for _ in 0..<4 { try key(commandList, 125, "\u{f701}") }
        let draft = input.string
        try key(commandList, 36, "\r")
        try await until("note added with focus on composer") {
            button("引用 · 1", pane.view) != nil && window.firstResponder === input
        }
        try check(opened() == nil && input.string == draft, "Add note replaced the composer draft")
    }
    #endif

    static func verifyBlankSend(_ window: NSWindow, _ pane: Pane) throws {
        let input = try require("composer", pane.input)
        let send = try require("idle Send", button("发送", pane.view))
        let original = String(decoding: Array(input.string.utf8), as: UTF8.self)
        defer { input.string = original; pane.view.showNotice("") }
        input.string = ""
        try check(send.isEnabled && button("停止", pane.view) == nil, "blank Send isn't enabled or Stop is visible")
        let center = send.convert(NSPoint(x: send.bounds.midX, y: send.bounds.midY), to: nil)
        let root = try require("composer window content", window.contentView)
        try check(root.hitTest(root.superview?.convert(center, from: nil) ?? center) === send, "idle Send is not hittable")
        send.performClick(nil)
        let notice = try require("composer notice", walk(pane.view).first {
            $0.accessibilityIdentifier() == "TeXeed.AI.ComposerNotice"
        })
        try check(walk(notice).contains { view in
            let text = (view as? NSTextField)?.stringValue ?? view.accessibilityValue() as? String
            return text == "请输入问题，或选择要发送的标注。" && !view.isHiddenOrHasHiddenAncestor
        } && window.attachedSheet == nil, "empty Send did not validate locally")
    }

    static func menu(_ button: NSButton, _ rows: [String], checked: String, choose: String? = nil) throws -> Double {
        let probe = MenuProbe(choose)
        let center = NotificationCenter.default
        center.addObserver(probe, selector: #selector(MenuProbe.opened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { center.removeObserver(probe) }
        button.performClick(nil)
        if let popup = choicesWindow(button.window) {
            let appeared = clock()
            nativeChoices = true
            let content = try require("choices content", popup.contentView)
            let table = try list(in: popup)
            let views = Self.rows(table)
            try check(views.map { $0.accessibilityLabel() ?? "" } == rows &&
                      views.first { $0.isAccessibilitySelected() }?.accessibilityLabel() == checked,
                "native choices \(button.title) expected \(rows)/\(checked), saw \(views.map { $0.accessibilityLabel() ?? "?" })")
            lastMenuControls = controls(content)
            if let choose, let index = rows.firstIndex(of: choose) {
                try click(views[index])
            } else { try key(popup, 53, "\u{1b}") }
            try check(choicesWindow(button.window) == nil, "native choices did not dismiss")
            return appeared
        }
        lastMenuControls = probe.rows?.count ?? 0
        try check(probe.rows == rows && probe.checked == checked && probe.allEnabled,
                  "AppKit popup \(button.title) expected \(rows)/\(checked), saw \(probe.rows ?? [])/\(probe.checked ?? "")/\(probe.allEnabled)")
        return probe.openedAt
    }

    static func optionsWindow(_ owner: NSWindow?) -> NSWindow? {
        owner?.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.OptionsPopup" }
    }

    static func measureComposerOptions(_ window: NSWindow, _ view: NSView, readings: inout [String: Double]) async throws {
        guard let add = button("添加圈点与对话操作", view) else { return } // Earlier archived versions lacked this control.
        let probe = MenuProbe(nil)
        let center = NotificationCenter.default
        center.addObserver(probe, selector: #selector(MenuProbe.opened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { center.removeObserver(probe) }
        let start = clock(), bytes = heap()
        add.performClick(nil)
        if let popup = optionsWindow(window) {
            readings["plusOpenMs"] = clock() - start
            readings["plusRows"] = Double(rows(try list(in: popup)).count)
            try key(popup, 53, "\u{1b}")
        } else if let commands = probe.rows {
            readings["plusOpenMs"] = probe.openedAt - start
            readings["plusRows"] = Double(commands.filter { !$0.isEmpty }.count)
        } else { return }
        try await Task.sleep(for: .milliseconds(250))
        readings["plusLiveBytes"] = Double(heap() - bytes)
    }

    static func menuCommand(_ title: String, _ view: NSView) throws {
        if let item = walk(view).compactMap({ ($0 as? NSButton)?.menu?.item(withTitle: title) }).first {
            try check(NSApp.sendAction(try require("menu action", item.action), to: item.target, from: item), "menu action not delivered")
            return
        }
        let add = try require("composer options", button("添加圈点与对话操作", view))
        add.performClick(nil)
        let popup = try require("options popup for \(title)", optionsWindow(view.window))
        let row = try require(title, rows(try list(in: popup)).first { $0.accessibilityLabel() == title })
        try click(row)
        try check(optionsWindow(view.window) == nil, "selecting \(title) did not close the command menu")
    }

    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: \(label)")
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ label: String, _ item: T?) throws -> T {
        guard let item else { throw Failure(errorDescription: "Missing \(label)") }
        return item
    }

    static func label(_ name: String, _ view: NSView) -> NSTextField? {
        walk(view).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == name }
    }

    static func button(_ name: String, _ view: NSView) -> NSButton? {
        walk(view).compactMap { $0 as? NSButton }.first { ($0.accessibilityLabel() == name || $0.title == name) && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func walk(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(walk) }
    static func controls(_ view: NSView) -> Int { walk(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count }
    static func exists(_ name: String, _ output: URL) -> Bool { FileManager.default.fileExists(atPath: output.appendingPathComponent(name).path) }
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
