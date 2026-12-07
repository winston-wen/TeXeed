import AppKit

@main @MainActor
private struct HistoryWorkspaceProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let width = CGFloat(Double(args[2])!)
        NSApp.activate(ignoringOtherApps: true)
        let window = TeXeedWindow(contentRect: NSRect(x: -2700, y: 90, width: width, height: 727),
                                 styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        window.makeKey()
        let prior = heap(), start = ContinuousClock.now
        let history = AIHistoryView(frame: window.contentView!.bounds)
        history.applyAppearance(Palette(dark: args[3] == "dark"))
        history.openConversationIDs = { ["fixture-0"] }
        var opened: [String] = [], mutations: [AIHistoryMutation] = []
        history.onOpenConversation = { opened.append($0) }
        history.onMutation = { mutations.append($0) }
        window.contentView = history
        history.show(root: args[1])
        func control(_ label: String) -> NSControl? {
            all(history).compactMap { $0 as? NSControl }.first {
                $0.accessibilityLabel() == label || ($0 as? NSButton)?.title == label
            }
        }
        func title(_ id: String) -> NSButton? {
            all(history).compactMap { $0 as? NSButton }.first {
                $0.identifier?.rawValue == id && !($0.accessibilityLabel() ?? "").hasPrefix("选择对话：")
            }
        }
        func text(_ match: String, exact: Bool = false) -> NSTextField? {
            all(history).compactMap { $0 as? NSTextField }.first { exact ? $0.stringValue == match : $0.stringValue.contains(match) }
        }
        func key(_ code: UInt16, chars: String, flags: NSEvent.ModifierFlags = []) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                window.sendEvent(e)
            }
        }
        func focus() -> String {
            var responder = window.firstResponder
            if let editor = responder as? NSTextView, editor.isFieldEditor { responder = editor.delegate as? NSResponder }
            if responder === window { return "window" }
            if let control = responder as? NSControl, let label = control.accessibilityLabel(), !label.isEmpty { return label }
            if let item = responder as? NSView, !item.accessibilityIdentifier().isEmpty { return item.accessibilityIdentifier() }
            return responder.map { String(describing: type(of: $0)) } ?? "none"
        }
        func bounds(_ target: NSView?) -> [CGFloat] {
            guard let target else { return [] }
            let r = history.convert(target.bounds, from: target)
            return [r.minX, history.isFlipped ? r.minY : history.bounds.height - r.maxY, r.width, r.height]
        }
        func clickTitle(_ title: NSButton, _ count: Int) throws {
            let pos = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: nil)
            let e = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: pos, modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count,
                               pressure: 1), "pointer")
            title.mouseDown(with: e)
        }
        func enterQuery(_ q: String, with search: NSTextField) {
            _ = window.makeFirstResponder(search)
            if let edit = search.currentEditor() as? NSTextView {
                edit.selectAll(nil)
                edit.insertText(q, replacementRange: edit.selectedRange())
                if q.isEmpty { edit.didChangeText() }
            } else {
                search.stringValue = q
                history.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
            }
        }

        try await until("waiting for 20 fixture rows") { text("20 条") != nil && title("fixture-0") != nil }
        history.layoutSubtreeIfNeeded()
        let entry = ms(start)
        try await Task.sleep(for: .milliseconds(45))
        let settled = ms(start)
        let search = try unwrap(control("搜索 AI 历史对话") as? NSTextField, "history search")
        let first = try unwrap(title("fixture-0"), "first title")
        let subject = try unwrap(title("fixture-6"), "rename title")
        let firstCheck = all(history).compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "fixture-0" && ($0.accessibilityLabel() ?? "").hasPrefix("选择对话：")
        }
        var frames: [String: [CGFloat]] = ["search": bounds(search), "list": bounds(all(history).first { $0.accessibilityIdentifier() == "TeXeed.AI.HistoryViewport" } ?? first.superview?.superview?.superview),
             "row": bounds(first.superview), "title": bounds(first), "checkbox": bounds(firstCheck),
             "hint": bounds(text("单击标题打开")), "openBadge": bounds(text("已打开", exact: true)), "count": bounds(text("20 条")),
             "selected": bounds(text("已选中"))]
        for name in ["搜索历史对话","刷新","全选","取消选择","删除所选","历史页码","上一页","下一页","跳转页码"] {
            frames[name] = bounds(control(name))
        }
        let visible = all(history).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let visibleTitles = all(history).compactMap { $0 as? NSButton }.filter { item in
            item.identifier?.rawValue.hasPrefix("fixture-") == true && !(item.accessibilityLabel() ?? "").hasPrefix("选择对话：")
        }.count
        let entryFocus = focus()
        snapshot("entry", history)

        var tab: [String] = []
        for _ in 0..<7 { key(48, chars: "\t"); tab.append(focus()) }
        var reverse: [String] = []
        if let page = control("历史页码") {
            _ = window.makeFirstResponder(page)
            for _ in 0..<3 { key(48, chars: "\t", flags: .shift); reverse.append(focus()) }
        }
        try clickTitle(subject, 1)
        try clickTitle(subject, 2)
        try await until("inline rename editor") { control("AI 对话标题") != nil }
        let edit = try unwrap(control("AI 对话标题") as? NSTextField, "edit field")
        history.layoutSubtreeIfNeeded()
        frames["rename"] = bounds(edit); frames["submit"] = bounds(control("提交标题"))
        let selection = (edit.currentEditor() as? NSTextView)?.selectedRange()
        let renameFocus = focus()
        snapshot("rename", history)
        key(53, chars: "\u{1b}")
        try await until("escape") { control("AI 对话标题") == nil }
        let escapeFocus = focus()
        try clickTitle(try unwrap(title("fixture-6"), "renamed row"), 2)
        let secondEdit = try unwrap(control("AI 对话标题") as? NSTextField, "second editor")
        if let editor = secondEdit.currentEditor() as? NSTextView {
            editor.insertText("07 renamed fixture", replacementRange: editor.selectedRange())
        } else { secondEdit.stringValue = "07 renamed fixture" }
        key(36, chars: "\r")
        if control("AI 对话标题") != nil, !history.hasTitleEdit { throw Failure("rename editor stale") }
        try await until("Enter commits rename") { mutations.first?.renamed?.title == "07 renamed fixture" && control("AI 对话标题") == nil }
        let commitFocus = focus()

        let searchStart = ContinuousClock.now
        enterQuery("needle42", with: search)
        try await until("title, question and answer matches") { text("4 条") != nil }
        let filter = ms(searchStart)
        control("全选")?.performClick(nil)
        try await until("only closed rows selected") { text("已选中 3 条") != nil }
        enterQuery("draft-only", with: search)
        try await until("draft is excluded") { text("0 条") != nil }
        history.layoutSubtreeIfNeeded()
        frames["empty"] = bounds(all(history).first { $0.accessibilityIdentifier() == "TeXeed.AI.HistoryEmpty" } ?? text("没有匹配的对话"))
        let selectedOutsideFilter = text("已选中 3 条") != nil
        control("取消选择")?.performClick(nil)
        enterQuery("", with: search)
        try await until("clear search") { text("20 条") != nil }
        let next = try unwrap(control("下一页"), "next page")
        next.performClick(nil)
        try await until("second page") { title("fixture-0") == nil }
        control("上一页")?.performClick(nil)
        try await until("first page") { title("fixture-0") != nil }
        try clickTitle(try unwrap(title("fixture-8"), "openable row"), 1)
        try await until("release opens the original conversation") { opened == ["fixture-8"] }
        let leaf = try unwrap(all(history).compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "fixture-7" && ($0.accessibilityLabel() ?? "").hasPrefix("选择对话：")
        }, "closed checkbox")
        leaf.performClick(nil)
        let delete = try unwrap(control("删除所选"), "delete")
        _ = window.makeFirstResponder(delete)
        let deleteStart = ContinuousClock.now
        delete.performClick(nil)
        try await until("delete complete") { mutations.last?.deletedIds == ["fixture-7"] && text("19 条") != nil }
        let deletion = ms(deleteStart)
        let activeWindows = NSApp.windows.filter { $0.isVisible && $0 !== window }.count
        let memory = heap() - prior
        return ["frames":frames,"tab":tab,"reverse":reverse,"entryFocus":entryFocus,"renameFocus":renameFocus,
                "escapeFocus":escapeFocus,"commitFocus":commitFocus,"deleteFocus":focus(),"otherWindows":activeWindows,
                "renameSelectionLength":selection?.length ?? -1,"opened":opened,"selectedOutsideFilter":selectedOutsideFilter,
                "entryMs":entry,"settledMs":settled,"filterMs":filter,"deleteMs":deletion,"netHeapBytes":memory,
                "visibleControls":visible,"visibleTitles":visibleTitles]
    }

    private static func snapshot(_ name: String, _ history: NSView) {
        guard let folder = ProcessInfo.processInfo.environment["TEXEED_HISTORY_CAPTURE"],
              let bitmap = history.bitmapImageRepForCachingDisplay(in: history.bounds) else { return }
        history.cacheDisplay(in: history.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: folder).appendingPathComponent(name+".png"))
    }
    private static func heap() -> Int { var s = malloc_statistics_t(); malloc_zone_statistics(nil, &s); return Int(s.size_in_use) }
    private static func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now).components
        return Double(d.seconds) * 1e3 + Double(d.attoseconds) / 1e15
    }
    private static func until(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(message)
    }
    private static func unwrap<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(reason) }; return value
    }
    private struct Failure: Error { let reason: String; init(_ s: String) { reason = s } }
}
