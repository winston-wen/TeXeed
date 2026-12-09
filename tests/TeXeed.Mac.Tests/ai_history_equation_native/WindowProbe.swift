import AppKit
import Darwin

@main @MainActor private enum WindowProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .accessory || app.setActivationPolicy(.accessory) else { exit(2) }
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let before = CommandLine.arguments.contains("--before")
        let measure = CommandLine.arguments.contains("--measure")
        let previousApplication = NSWorkspace.shared.frontmostApplication
        defer {
            // Do not override a user switch made while the private fixture is running.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                _ = previousApplication?.activate(options: [])
            }
        }
        let owner = TeXeedWindow(contentRect: NSRect(x: 180, y: 130, width: 950, height: 670),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        owner.alphaValue = 0
        owner.orderFrontRegardless()
        defer { owner.orderOut(nil) }
        if CommandLine.arguments.contains("--activation-order") {
            return try await activationOrder(root: root, owner: owner,
                observe: before || CommandLine.arguments.contains("--observe-activation-order"))
        }

        func load(_ id: String? = nil, row: String? = nil) async throws -> AIRevisionHistoryPage {
            var request = BridgeRequest("aiRevisionHistory")
            request.root = root
            request.conversationId = "root"
            request.turnId = "history"
            request.revisionHistoryVersion = id
            request.revisionHistoryRow = row
            return try await Bridge.required(request)
        }
        let latest = try await load()
        let original = try await load("original", row: "body/16")
        func construct(_ page: AIRevisionHistoryPage) throws -> (AIRevisionHistoryDialog, NSWindow) {
            let dialog = AIRevisionHistoryDialog(page: page, projectRoot: root, dark: true, load: { try await load($0) })
            let window = try unwrap(Mirror(reflecting: dialog).children.first { $0.label == "window" }?.value as? NSWindow,
                                    "history did not create a real AppKit window")
            window.alphaValue = 0
            return (dialog, window)
        }
        func order(_ item: AIRevisionHistoryDialog, _ window: NSWindow) {
            item.open(over: owner)
        }
        let start = ContinuousClock.now, heap = bytes()
        let (dialog, window) = try construct(latest)
        defer { if window.parent != nil { dialog.close() } }
        order(dialog, window)
        let immediate = ms(start)
        let content = try unwrap(window.contentView, "missing history content")
        let picker = try unwrap(views(content).compactMap { $0 as? NSPopUpButton }.first, "missing native history version picker")
        let reader = try unwrap(views(content).compactMap { $0 as? AIReadingTextView }.first, "missing read-only history")
        let viewport = try unwrap(reader.enclosingScrollView, "missing native history viewport")
        try await until("latest history visible") {
            content.layoutSubtreeIfNeeded()
            return reader.string.contains("AI 最新版本") && picker.frame.width > 100 && viewport.frame.height > 100
        }
        try await Task.sleep(for: .milliseconds(80))
        let ready = ms(start), used = bytes() - heap
        let actualPicker = topFrame(picker, in: window)
        let actualReader = topFrame(viewport, in: window)
        let frame = window.frame
        let offset = viewport.documentVisibleRect.minY
        var result: [String: Any] = [
            "openDispatchMs": immediate, "openSettledMs": ready, "netHeapBytes": used,
            "visibleControls": views(content).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
            "picker": rect(actualPicker), "reader": rect(actualReader), "windowSize": [frame.width, frame.height],
            "minimumWindowSize": [window.minSize.width, window.minSize.height],
            "opensAtTop": offset, "windowFirstResponder": window.firstResponder === window,
            "centerDelta": [frame.midX - owner.frame.midX, frame.midY - owner.frame.midY]
        ]
        if before || measure { return result }
        try check(frame.size == NSSize(width: 720, height: 560) && window.parent === owner && owner.attachedSheet == nil,
                  "history is not a centered modeless owned 720×560 window")
        try check(abs(frame.midX - owner.frame.midX) <= 0.5 && abs(frame.midY - owner.frame.midY) <= 0.5,
                  "history is not centered over the owner")
        try check(window.firstResponder === window, "initial history focus was not the window: \(String(describing: window.firstResponder))")
        try check(actualPicker.minX == 22.5 && abs(actualPicker.minY - 45) <= 0.5 &&
                  abs(actualPicker.width - 675) <= 0.01 && abs(actualPicker.height - 23.29) <= 0.01 &&
                  abs(actualReader.minY - actualPicker.maxY - 10) <= 0.5 && abs(actualReader.height - 459.21) <= 0.5,
                  "incorrect history client docking: picker \(actualPicker), reader \(actualReader)")
        try check(abs((viewport.verticalScroller?.frame.width ?? 0) - 14) < 0.01,
                  "history rail width is not 14")

        let wheelCG = try unwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: -1, wheel2: 0, wheel3: 0), "missing a wheel notch")
        let wheel = try unwrap(NSEvent(cgEvent: wheelCG), "missing AppKit discrete wheel event")
        viewport.scrollWheel(with: wheel)
        try check(abs(viewport.documentVisibleRect.minY - 48) < 0.1, "one wheel notch did not move 48 points")
        viewport.contentView.scroll(to: .zero)
        viewport.reflectScrolledClipView(viewport.contentView)
        try await until("the real horizontal formula viewport") {
            views(content).contains { $0.accessibilityIdentifier() == "TeXeed.AIReadingDisplayFormula" }
        }
        let formulaView = try unwrap(views(content).compactMap { $0 as? NSScrollView }.first {
            $0.accessibilityIdentifier() == "TeXeed.AIReadingDisplayFormula"
        }, "missing independent wide formula scroll view")
        let horizontal = try unwrap(formulaView.horizontalScroller, "no horizontal formula rail")
        try check(abs(horizontal.frame.height - 12) < 0.1, "incorrect 12-point history formula rail: \(horizontal.frame)")
        let hclip = formulaView.contentView
        hclip.scroll(to: NSPoint(x: 90, y: 0))
        formulaView.reflectScrolledClipView(hclip)
        try check(hclip.bounds.minX > 0 && viewport.documentVisibleRect.minY == 0, "formula scrolling moved the outer history view")
        result["notch"] = 48
        result["wideFormulaRail"] = rect(horizontal.frame)

        func key(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: text,
                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), "could not create native window keyboard event")
        }
        func choices() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.HistoryVersions" }
        }
        func route(_ code: UInt16, _ text: String) throws { NSApp.postEvent(try key(code, text), atStart: true) }
        window.sendEvent(try key(48, "\t"))
        try check(window.firstResponder === picker, "first Tab did not reach the version picker")
        window.sendEvent(try key(118, ""))
        let menu = try unwrap(choices(), "F4 did not open WPF-style native version choices")
        let menuFrame = menu.frame
        try check(!menu.canBecomeKey && window.firstResponder === picker && abs(menuFrame.width - 675) <= 0.5
                  && abs(menuFrame.height - 83.87) <= 0.75, "wrong menu size or activation: \(menuFrame)")
        let menuLabels = views(try unwrap(menu.contentView, "missing menu surface"))
            .compactMap { ($0 as? NSTextField)?.stringValue }
        try check(menuLabels.count == 3 && menuLabels[0].hasSuffix("AI") && menuLabels[1].hasSuffix("用户")
                  && menuLabels[2].hasSuffix("原答 · AI"), "version choices are not newest first: \(menuLabels)")
        try route(125, "\u{F701}")
        try await Task.sleep(for: .milliseconds(30))
        try check(picker.indexOfSelectedItem == 0 && reader.string.contains("AI 最新版本"), "Down changed the saved selection before Enter")
        try route(53, "\u{1b}")
        try await until("Escape cancels the pending version") { choices() == nil }
        try check(picker.indexOfSelectedItem == 0 && window.firstResponder === picker, "Escape did not preserve selection and focus")
        window.sendEvent(try key(53, "\u{1b}"))
        try check(window.parent === owner, "Escape on closed selector dismissed history")

        let clip = viewport.contentView
        clip.scroll(to: NSPoint(x: 0, y: 140)); viewport.reflectScrolledClipView(clip)
        try check(clip.bounds.minY > 20, "history fixture is not vertically scrollable")
        window.sendEvent(try key(118, ""))
        try route(125, "\u{F701}")
        try await Task.sleep(for: .milliseconds(30))
        try route(36, "\r")
        try await until("user version and viewport at origin") { reader.string.contains("用户整理版本") && clip.bounds.minY == 0 }
        try check(picker.indexOfSelectedItem == 1 && window.firstResponder === picker, "Enter did not commit highlighted version")
        window.sendEvent(try key(126, "\u{F700}"))
        try await until("closed Up chooses newer version") { reader.string.contains("AI 最新版本") && picker.indexOfSelectedItem == 0 }

        let (citation, oldWindow) = try construct(original)
        order(citation, oldWindow)
        defer { if oldWindow.parent != nil { citation.close() } }
        let oldContent = try unwrap(oldWindow.contentView, "missing citation history content")
        let oldReader = try unwrap(views(oldContent).compactMap { $0 as? AIReadingTextView }.first, "missing citation history reader")
        let oldScroll = try unwrap(oldReader.enclosingScrollView, "missing citation viewport")
        let oldPicker = try unwrap(views(oldContent).compactMap { $0 as? NSPopUpButton }.first, "missing citation picker")
        try await until("citation opens the captured version and scrolls to its paragraph") {
            oldContent.layoutSubtreeIfNeeded()
            return oldReader.string.contains("原答标志") && oldPicker.indexOfSelectedItem == 2 && oldScroll.documentVisibleRect.minY > 110
        }
        try await Task.sleep(for: .milliseconds(130))
        let citationRange = (oldReader.string as NSString).range(of: "历史第 15 段")
        let historyLayout = try unwrap(oldReader.layoutManager, "missing historical text layout")
        let historyContainer = try unwrap(oldReader.textContainer, "missing historical text container")
        try check(citationRange.location != NSNotFound, "missing the captured original paragraph")
        let glyph = historyLayout.glyphRange(forCharacterRange: NSRange(location: citationRange.location, length: 1), actualCharacterRange: nil)
        let box = historyLayout.boundingRect(forGlyphRange: glyph, in: historyContainer)
        let oldBounds = oldScroll.documentVisibleRect
        let citationY = box.minY + oldReader.textContainerOrigin.y - oldBounds.minY
        try check(abs(citationY - oldBounds.height / 2) <= 0.75,
                  "citation did not start at the reading midpoint: \(citationY), viewport height \(oldBounds.height)")
        let (repeatDialog, repeatWindow) = try construct(latest)
        order(repeatDialog, repeatWindow)
        try check(owner.childWindows?.count == 3 && repeatWindow.parent === owner && oldPicker.indexOfSelectedItem == 2 && picker.indexOfSelectedItem == 0,
                  "multiple modeless windows did not preserve their own version")
        let isKeySequenceObservable = NSApp.isActive && repeatWindow.isKeyWindow
        repeatDialog.close()
        try check(owner.childWindows?.count == 2 && oldWindow.parent === owner, "close removed the wrong history window")
        if isKeySequenceObservable {
            try await until("closing the newest window reactivates the preceding history") { oldWindow.isKeyWindow }
        }
        citation.close()
        if isKeySequenceObservable {
            try await until("closing the citation window reactivates the first history") { window.isKeyWindow }
        }
        try check(owner.childWindows?.count == 1 && window.parent === owner, "close removed the owner or prior history")
        dialog.close()
        if isKeySequenceObservable {
            try await until("closing the last history makes the project key again") { owner.isKeyWindow }
        }
        result["keyRestorationObserved"] = isKeySequenceObservable
        result["menu"] = ["size": [menuFrame.width, menuFrame.height], "labels": menuLabels]
        result["citationOffset"] = oldBounds.minY
        result["citationViewportY"] = citationY
        result["modelessDistinctWindows"] = 3
        result["closedEscapeRetainedWindow"] = true
        result["selectorCancelAndCommit"] = true
        return result
    }

    static func activationOrder(root: String, owner: NSWindow, observe: Bool) async throws -> [String: Any] {
        let gatePath = try unwrap(ProcessInfo.processInfo.environment["TEXEED_HISTORY_TEST_GATE"], "Missing history gate")
        let gate = URL(fileURLWithPath: gatePath)
        let release = gate.appendingPathComponent("release")
        let ready = gate.appendingPathComponent("first-ready")
        defer { try? Data().write(to: release) }
        let pane = AIWorkspaceView(frame: .zero)
        owner.contentView = pane
        owner.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await until("owner window actually key") { NSApp.isActive && owner.isKeyWindow }
        let controller = AIWorkspaceController(view: pane, window: owner)
        controller.show(root: root, selecting: "root")
        let reader = try unwrap(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing conversation reader")
        try await until("both orders in the conversation") { reader.string.contains("第二扇历史窗口") }
        let first = "第 1 轮 · 编辑历史", second = "第 2 轮 · 编辑历史"
        func history(_ title: String) -> NSWindow? { owner.childWindows?.first { $0.title == title } }
        func content(_ title: String) -> String {
            guard let root = history(title)?.contentView else { return "" }
            return views(root).compactMap { $0 as? AIReadingTextView }.first?.string ?? ""
        }
        var keyOrder: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                               object: nil, queue: .main) { notification in
            MainActor.assumeIsolated {
                if let window = notification.object as? NSWindow, window.parent === owner {
                    window.alphaValue = 0
                    keyOrder.append(window.title)
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let start = ContinuousClock.now, memory = bytes()
        pane.onRevisionHistory?("history")
        try await until("the first response held by the bridge gate") {
            FileManager.default.fileExists(atPath: ready.path)
        }
        let firstOpenedWhileHeld = history(first)?.isVisible == true
        owner.makeKey()
        pane.onRevisionHistory?("history-fast")
        try await until("the second window has its actual answer") { content(second).contains("第二轮已保存短答") }
        let secondReadyMs = ms(start)
        let keyBeforeRelease = NSApp.keyWindow?.title ?? ""
        try Data().write(to: release)
        try await until("first window receives its delayed historical body") { content(first).contains("AI 最新版本") }
        try await Task.sleep(for: .milliseconds(150))
        let keyAfterRelease = NSApp.keyWindow?.title ?? ""
        let creationOrder = keyOrder
        let windowsSettledMs = ms(start), netHeap = bytes() - memory
        let controls = [history(first), history(second)].compactMap { $0?.contentView }.flatMap(views).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
        let active = try unwrap(NSApp.keyWindow, "No active history after loading")
        active.close()
        try await until("the other history receives focus when the front one closes") {
            let expected = keyAfterRelease == first ? second : first
            return NSApp.keyWindow?.title == expected
        }
        let restored = NSApp.keyWindow?.title ?? ""
        NSApp.keyWindow?.close()
        try await until("project regains key after closing both windows") { owner.isKeyWindow }
        var report: [String: Any] = ["firstOpenedWhileHeld": firstOpenedWhileHeld, "keyOrder": creationOrder,
            "keyBeforeRelease": keyBeforeRelease, "keyAfterRelease": keyAfterRelease, "keyAfterClose": restored,
            "secondReadyMs": secondReadyMs, "windowsSettledMs": windowsSettledMs, "netHeapBytes": netHeap, "visibleControls": controls]
        if !observe {
            try check(firstOpenedWhileHeld && Array(creationOrder.prefix(2)) == [first, second],
                      "History windows opened in response order: \(creationOrder), first present=\(firstOpenedWhileHeld)")
            try check(keyBeforeRelease == second && keyAfterRelease == second && restored == first,
                      "A loaded history stole another window's focus")
            if CommandLine.arguments.contains("--activation-lifecycle") {
                try FileManager.default.removeItem(at: release)
                try FileManager.default.removeItem(at: ready)
                pane.onRevisionHistory?("history")
                try await until("another pending initial page") { FileManager.default.fileExists(atPath: ready.path) }
                owner.makeKey()
                pane.onSelect?("secondary")
                try await until("switched to the other conversation") { reader.string.contains("切换后的会话") }
                try Data().write(to: release)
                try await until("history of the original conversation still loads") { content(first).contains("AI 最新版本") }
                try check(owner.isKeyWindow, "Loading the old conversation's history reactivated it")
                history(first)?.close()
                pane.onSelect?("root")
                try await until("returned to the first conversation") { reader.string.contains("第二扇历史窗口") }

                try FileManager.default.removeItem(at: release)
                try FileManager.default.removeItem(at: ready)
                pane.onRevisionHistory?("history")
                try await until("a pending history to close") { FileManager.default.fileExists(atPath: ready.path) }
                try unwrap(history(first), "Pending history never opened").close()
                try Data().write(to: release)
                try await Task.sleep(for: .milliseconds(260))
                try check(history(first) == nil && owner.isKeyWindow, "Closed history was reopened by its response")
                report["loadsAfterConversationSwitch"] = true
                report["closedPendingHistoryStaysClosed"] = true
            }
        }
        controller.close()
        await controller.finishCleanup()
        return report
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func topFrame(_ view: NSView, in window: NSWindow) -> NSRect {
        let r = window.convertToScreen(view.convert(view.bounds, to: nil))
        return NSRect(x: r.minX - window.frame.minX, y: window.frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    static func rect(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
    static func bytes() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return Int(info.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now).components
        return Double(d.seconds) * 1e3 + Double(d.attoseconds) / 1e15
    }
    static func check(_ test: @autoclosure () -> Bool, _ message: String) throws { if !test() { throw Failure(errorDescription: message) } }
    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func until(_ message: String, ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !ready() {
            try check(ContinuousClock.now < end, "Timed out: "+message)
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
