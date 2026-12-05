import AppKit

@MainActor private final class BookmarkWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum BookmarkProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let baseline = CommandLine.arguments.contains("--baseline")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = BookmarkWindow(contentRect: NSRect(x: -4200, y: 50, width: 820, height: 700),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        defer { withExtendedLifetime(delegate) {} }
        let clock = ContinuousClock()
        var heapInfo = malloc_statistics_t()
        malloc_zone_statistics(nil, &heapInfo)
        let beforeHeap = heapInfo.size_in_use
        let beforeOpen = clock.now
        var (pane, controller) = mount()
        window.orderBack(nil)
        try await ready(pane)
        let initial = beforeOpen.duration(to: clock.now)
        try await Task.sleep(for: .milliseconds(150))
        let controlsAtRest = controls(pane)
        malloc_zone_statistics(nil, &heapInfo)
        let settledHeap = heapInfo.size_in_use - beforeHeap
        var evidence: [String: Any] = ["baseline": baseline, "openMs": ms(initial), "restControls": controlsAtRest,
                                       "restNetHeap": settledHeap]
        if baseline {
            try check(views(pane).compactMap { $0 as? NSButton }.contains { $0.accessibilityLabel() == "标签" },
                      "Old toolbar bookmark menu changed")
            try check(find("TeXeed.AIBookmarkPanel", in: pane, as: NSView.self) == nil,
                      "Old app unexpectedly has a search panel")
            controller.close()
            await controller.finishCleanup()
            return evidence
        }

        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing reading view")
        let tail = (reader.string as NSString).range(of: "尾段 30.")
        reader.scrollRangeToVisible(tail)
        try await eventually("reading starts at the end before searching") {
            (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0) > 600
        }
        let ball = try need(find("TeXeed.AIBookmarkBall", in: pane, as: NSButton.self), "missing bookmark ball")
        let originalFrame = frame(ball, in: pane)
        try check(abs(originalFrame.width - 36) < 0.25 && abs(originalFrame.height - 36) < 0.25, "ball should be 36 × 36")
        try check(abs(originalFrame.minX / (pane.bounds.width - 36) - 0.98) < 0.01 &&
                  abs(originalFrame.minY / (pane.bounds.height - 36) - 0.45) < 0.01, "wrong default ball position")
        let settledScroll = reader.enclosingScrollView?.documentVisibleRect.origin
        window.makeFirstResponder(reader)
        let openStarted = clock.now
        let g = try key(5, "g", modifiers: .command, in: window)
        window.sendEvent(g)
        let search = try need(find("TeXeed.AIBookmarkSearch", in: pane, as: NSTextField.self), "search field did not open")
        let field = try need(search.currentEditor() as? NSTextView, "shortcut did not focus the search field")
        try check(window.firstResponder === field && reader.enclosingScrollView?.documentVisibleRect.origin == settledScroll,
                  "opening bookmarks moved the main reading view or missed focus")
        let panel = try need(find("TeXeed.AIBookmarkPanel", in: pane, as: NSView.self), "missing panel")
        let panelFrame = frame(panel, in: pane)
        try check(abs(panelFrame.maxX + 8 - originalFrame.minX) < 0.7 && panelFrame.width == 360 && abs(panelFrame.height - 244.16) < 0.5,
                  "bookmark panel should sit 8 points to the left")
        let table = try need(find("TeXeed.AIBookmarkList", in: pane, as: NSTableView.self), "missing results")
        let order = try need(find("TeXeed.AIBookmarkOrder", in: pane, as: NSPopUpButton.self), "missing sorter")
        pane.layoutSubtreeIfNeeded()
        let documentOrder = labels(table)
        let expected = ["Zulu", "B 书签", "第2问", "Gamma", "Alpha", "公式", "表格", "末节"]
        try check(documentOrder == expected, "wrong document order: \(documentOrder)")
        evidence["openPanelMs"] = ms(openStarted.duration(to: clock.now))
        evidence["panelControls"] = controls(pane)
        order.selectItem(at: 1)
        _ = order.sendAction(order.action, to: order.target)
        let alphabetical = labels(table)
        try check(alphabetical.count == expected.count && alphabetical.firstIndex(of: "Alpha")! < alphabetical.firstIndex(of: "Gamma")!,
                  "alphabetical sort did not reorder the names")
        let windowsAlphabetical = ["表格", "第2问", "公式", "末节", "Alpha", "B 书签", "Gamma", "Zulu"]
        if Locale.current.language.languageCode?.identifier == "zh" {
            try check(alphabetical == windowsAlphabetical, "different dictionary order from the Chinese Windows build")
        }
        field.insertText("回答标记乙", replacementRange: field.selectedRange())
        try check(labels(table) == ["Alpha"], "quote search did not match only Alpha")
        field.keyDown(with: try key(125, "\u{f701}", modifiers: [.function, .numericPad], in: window))
        try check(table.selectedRow == 0, "arrow did not select the result")
        field.keyDown(with: try key(48, "\t", in: window))
        try check(field.string == "Alpha", "Tab did not complete the label")
        let keptSelection = reader.selectedRange()
        field.keyDown(with: try key(36, "\r", in: window))
        try check(panel.isHidden && reader.selectedRange() == keptSelection, "Enter did not jump and preserve selection")
        let hit = (reader.string as NSString).range(of: "回答标记乙")
        let box = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: hit, actualRange: nil)), from: nil)
        let top = box.minY - (reader.enclosingScrollView?.documentVisibleRect.minY ?? 0)
        try check(abs(top - 24) < 1.0, "bookmark at \(top), expected 24 points from the viewport top")

        window.makeFirstResponder(reader)
        window.sendEvent(try key(5, "g", modifiers: .control, in: window))
        let reopenedField = try need(search.currentEditor() as? NSTextView, "reopen did not focus search")
        reopenedField.insertText("Alpha", replacementRange: reopenedField.selectedRange())
        _ = table.view(atColumn: 0, row: 0, makeIfNecessary: true)
        let remove = try need(views(table).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "删除标签 Alpha" },
                              "no remove affordance for the row")
        remove.performClick(nil)
        try await eventually("removal updated the actual bookmark list") { table.numberOfRows == 0 }
        try check(panel.isHidden == false, "removing one label closed the panel")
        let persistedAfterDelete = try await read(root)
        try check(persistedAfterDelete.bookmarks?.contains { $0.label == "Gamma" } == true &&
                  persistedAfterDelete.bookmarks?.count == 7, "deletion changed another bookmark")

        let point = ball.convert(NSPoint(x: ball.bounds.midX, y: ball.bounds.midY), to: nil)
        let moved = NSPoint(x: point.x - 100, y: point.y - 45)
        try check(pane.hitTest(pane.convert(point, from: nil)) === ball, "AppKit did not hit the bookmark button at its center")
        NSApp.postEvent(try mouse(.leftMouseUp, at: moved, in: window), atStart: true)
        NSApp.postEvent(try mouse(.leftMouseDragged, at: moved, in: window), atStart: true)
        window.sendEvent(try mouse(.leftMouseDown, at: point, in: window))
        let movedFrame = frame(ball, in: pane)
        try check(panel.isHidden && abs(movedFrame.minX - originalFrame.minX + 100) < 1 &&
                  abs(movedFrame.minY - originalFrame.minY - 45) < 1,
                  "drag at the bookmark moved from \(originalFrame) to \(movedFrame), panel hidden: \(panel.isHidden)")
        controller.close()
        await controller.finishCleanup()
        let saved = try await read(root)
        (pane, controller) = mount()
        try await ready(pane)
        let coldBall = try need(find("TeXeed.AIBookmarkBall", in: pane, as: NSButton.self), "ball missing after reopen")
        let coldFrame = frame(coldBall, in: pane)
        try check(abs(coldFrame.minX - movedFrame.minX) < 1 && abs(coldFrame.minY - movedFrame.minY) < 1,
                  "reopen lost the bookmark ball position")
        try check(!NSApp.isActive && front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "the hidden AppKit test changed the foreground")
        evidence["documentOrder"] = documentOrder
        evidence["alphabeticalOrder"] = alphabetical
        evidence["targetTopInset"] = top
        evidence["ball"] = rect(originalFrame)
        evidence["panel"] = rect(panelFrame)
        evidence["draggedBall"] = rect(movedFrame)
        evidence["coldBall"] = rect(coldFrame)
        evidence["draftPreserved"] = saved.draft == "保留主输入草稿"
        controller.close()
        await controller.finishCleanup()
        return evidence

        func mount() -> (AIWorkspaceView, AIWorkspaceController) {
            let view = AIWorkspaceView(frame: window.contentLayoutRect)
            window.contentView = view
            let controller = AIWorkspaceController(view: view, window: window)
            controller.show(root: root, selecting: "root")
            return (view, controller)
        }
    }

    private static func ready(_ pane: AIWorkspaceView) async throws {
        try await eventually("saved turn and composer") {
            pane.layoutSubtreeIfNeeded()
            return views(pane).compactMap { $0 as? NSTextView }.contains { $0.string == "保留主输入草稿" } &&
                views(pane).compactMap { $0 as? AIReadingTextView }.contains { $0.string.contains("尾段 30.") }
        }
    }

    private static func read(_ root: String) async throws -> AIConversation {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        let book: AINotebook = try await Bridge.required(request)
        return try need(book.conversations.first(where: { $0.id == "root" }), "missing saved conversation")
    }

    private static func find<T: NSView>(_ name: String, in pane: NSView, as: T.Type) -> T? {
        views(pane).compactMap { $0 as? T }.first {
            $0.accessibilityIdentifier() == name && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func controls(_ root: NSView) -> Int {
        views(root).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func labels(_ table: NSTableView) -> [String] {
        (0..<table.numberOfRows).compactMap { row in
            guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: true),
                  let label = views(view).compactMap({ $0 as? NSTextField }).first else { return nil }
            return label.stringValue.components(separatedBy: "  ").first
        }
    }

    private static func frame(_ view: NSView, in pane: NSView) -> NSRect {
        let box = pane.convert(view.bounds, from: view)
        return NSRect(x: box.minX, y: pane.isFlipped ? box.minY : pane.bounds.maxY - box.maxY,
                      width: box.width, height: box.height)
    }

    private static func rect(_ box: NSRect) -> [CGFloat] { [box.minX, box.minY, box.width, box.height] }

    private static func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), "could not make key")
    }

    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1), "could not make pointer event")
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func eventually(_ reason: String, _ ready: () -> Bool) async throws {
        for _ in 0..<220 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "timed out waiting for " + reason)
    }

    private static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func check(_ result: Bool, _ reason: String) throws {
        if !result { throw Failure(errorDescription: reason) }
    }
}
