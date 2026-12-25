import AppKit

@MainActor private final class LifecycleProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum RevisionLifecycleProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let draftTab = "texeed://ai/drafts"
    static let neighborTab = "texeed://ai/neighbor"
    static let firstDraft = "第一轮未完成的整理。"
    static let secondDraft = "第二轮未完成的整理。"

    static func main() {
        let application = NSApplication.shared
        guard application.activationPolicy() == .prohibited || application.setActivationPolicy(.prohibited) else {
            fputs("Could not isolate the probe from the foreground application\n", stderr)
            exit(2)
        }
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                try await run(application)
                try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                          "The hidden fixture changed the foreground application")
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        application.run()
    }

    static func run(_ app: NSApplication) async throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[2])
        let output = URL(fileURLWithPath: CommandLine.arguments[3])
        let observe = CommandLine.arguments.contains("--observe")
        UserDefaults.standard.set(false, forKey: "live")
        let window = LifecycleProbeWindow(contentRect: NSRect(x: -5000, y: 40, width: 1450, height: 900),
                                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [file])
        window.orderBack(nil)
        let workspace = delegate.lifecycleWorkspace
        try await wait("project in the main window") { window.representedURL?.path == file.path }

        func tab(_ key: String) -> PDFDockTab? {
            views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor }
        }
        func pane(_ id: String) -> AIWorkspaceView? {
            views(workspace).compactMap { $0 as? AIWorkspaceView }.first { $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id }
        }
        func press(_ target: NSView) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let content = try require(window.contentView, "No workspace content")
            let hit = try require(content.hitTest(content.superview?.convert(point, from: nil) ?? point), "No pointer hit")
            try check(hit === target || hit.isDescendant(of: target), "Pointer selected \(type(of: hit)) instead of \(type(of: target))")
            func event(_ kind: NSEvent.EventType) throws -> NSEvent {
                let input = try require(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "No mouse event")
                let quartz = try require(input.cgEvent, "No Quartz event")
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
                return try require(NSEvent(cgEvent: quartz), "No window-bound pointer")
            }
            app.postEvent(try event(.leftMouseUp), atStart: true)
            hit.mouseDown(with: try event(.leftMouseDown))
            app.discardEvents(matching: .leftMouseUp, before: nil)
        }
        delegate.lifecycleOpen("neighbor")
        try await wait("neighbor tab loaded") { tab(neighborTab)?.toolTip == "旁边的会话" }
        delegate.lifecycleOpen("drafts")
        try await wait("draft tab beside the neighbor") { tab(draftTab)?.toolTip == "同时整理两轮" }
        let view = try require(pane("drafts"), "No source conversation pane")
        let other = try require(pane("neighbor"), "No neighbor conversation pane")
        let group = try require(workspace.baseTabLayout.group(owning: draftTab), "Missing owning tab group")
        workspace.placeBaseTab(neighborTab, in: group, at: nil)
        delegate.lifecycleOpen("drafts")
        let reader = try require(views(view).compactMap { $0 as? AIReadingTextView }.first, "No AI reader")
        let clip = try require(reader.enclosingScrollView?.contentView, "No reader viewport")
        let composer = try require(views(view).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "No composer")
        func source() -> NSTextView? {
            (window.firstResponder as? NSTextView).flatMap { $0.accessibilityLabel() == "正在整理的回答段落" ? $0 : nil }
        }
        func openSource(_ id: String, original: String, draft: String) async throws -> AIRevisionPanel {
            view.onEditAnswer?(id, nil)
            try await wait("source focus for \(id)") { source()?.string == original }
            let editor = try require(source(), "No focused editor")
            let panel = try require(view.focusedRevisionPanel, "No focused revision panel")
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return panel
        }
        func rightClick(on text: String) throws -> NSMenu? {
            let range = (reader.string as NSString).range(of: text)
            guard range.location != NSNotFound, let manager = reader.layoutManager,
                  let container = reader.textContainer else { return nil }
            manager.ensureLayout(forCharacterRange: range)
            let glyph = manager.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
            let rect = manager.boundingRect(forGlyphRange: glyph, in: container)
            let origin = reader.textContainerOrigin
            let point = reader.convert(NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y), to: nil)
            let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "No right mouse event")
            return reader.menu(for: event)
        }
        func draftsInRevision() throws -> Bool {
            try [firstDraft, secondDraft].allSatisfy { text in
                try rightClick(on: text)?.item(withTitle: "取消整理") != nil
            }
        }

        try await wait("the preset main composer and the two turns") {
            !view.isHiddenOrHasHiddenAncestor && composer.string.contains("普通消息") && reader.string.contains("原本的第二轮正文。")
        }
        let first = try await openSource("first", original: "原本的第一轮正文。", draft: firstDraft)
        let second = try await openSource("second", original: "原本的第二轮正文。", draft: secondDraft)
        let send = try require(views(view).compactMap { $0 as? ActionButton }.first {
            $0.title == "发送" || $0.accessibilityLabel() == "发送"
        }, "No send button")
        try await wait("send control enabled") { !send.isHidden && send.isEnabled }
        try check(window.makeFirstResponder(composer), "Could not focus the ordinary composer")
        send.performClick(nil)
        do {
            try await wait("ordinary reply held by the loopback connection") {
                FileManager.default.fileExists(atPath: output.appendingPathComponent("request.json").path) &&
                    reader.string.contains("请简单确认收到这条普通消息。")
            }
        } catch {
            let notice = views(view).compactMap { ($0 as? AIComposerNotice)?.text }.filter { !$0.isEmpty }.joined(separator: " / ")
            throw Failure(errorDescription: "\(error.localizedDescription). Composer notice: \(notice)")
        }
        try await wait("drafts rendered during ordinary send") { (try? draftsInRevision()) == true && source() == nil }
        let during = try draftsInRevision()
        let release = output.appendingPathComponent("release")
        try Data().write(to: release)
        try await wait("ordinary reply delivered and composer cleared") {
            reader.string.contains("已收到普通消息。") && composer.string.isEmpty
        }
        try await wait("drafts still rendered after delivery") { (try? draftsInRevision()) == true }
        let after = try draftsInRevision()

        // Compare the settled reading position in the same clip before and after changing tabs.
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: 90), size: clip.bounds.size)).origin)
        reader.enclosingScrollView?.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(180))
        let readingY = clip.bounds.minY
        let before = ProcessInfo.processInfo.systemUptime
        let liveHeap = heap()
        try press(try require(tab(neighborTab), "Missing neighbor tab"))
        try await wait("main conversation hidden and neighbor visible") {
            view.isHiddenOrHasHiddenAncestor && !other.isHiddenOrHasHiddenAncestor
        }
        let neighborFocus = window.firstResponder === tab(neighborTab)
        try press(try require(tab(draftTab), "Missing draft tab"))
        try await wait("the same main conversation is visible again") {
            pane("drafts") === view && !view.isHiddenOrHasHiddenAncestor && other.isHiddenOrHasHiddenAncestor
        }
        try await Task.sleep(for: .milliseconds(160))
        let duration = (ProcessInfo.processInfo.systemUptime - before) * 1000
        let bytes = heap() - liveHeap
        let returnFocus = window.firstResponder === tab(draftTab)
        let returnedY = clip.bounds.minY
        let afterTabs = try draftsInRevision()
        view.onEditAnswer?("first", nil)
        try await wait("the first draft can be edited again") { source()?.string == firstDraft }
        let firstIdentity = view.focusedRevisionPanel === first
        view.onEditAnswer?("second", nil)
        try await wait("the second draft can be edited again") { source()?.string == secondDraft }
        let secondIdentity = view.focusedRevisionPanel === second
        let report: [String: Any] = [
            "duringSend": during, "afterSend": after, "afterTabs": afterTabs,
            "neighborTabFocus": neighborFocus, "returnedTabFocus": returnFocus,
            "firstEditorReused": firstIdentity, "secondEditorReused": secondIdentity,
            "readingBefore": readingY, "readingAfter": returnedY, "tabRoundTripMs": duration, "netHeapBytes": bytes,
            "visibleControls": views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count,
        ]
        await delegate.lifecycleClose()
        try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
            .write(to: output.appendingPathComponent("native.json"))
        guard !observe else { return }
        try check(during && after && afterTabs && firstIdentity && secondIdentity, "An ordinary send or tab switch closed a revision")
        try check(neighborFocus && returnFocus, "Selecting a conversation tab did not keep focus on the tab title")
        try check(abs(readingY - returnedY) <= 1, "The reading position changed on return: \(readingY) → \(returnedY)")
    }

    static func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap { views($0) } }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func wait(_ label: String, _ predicate: () -> Bool) async throws {
        let end = ProcessInfo.processInfo.systemUptime + 8
        while !predicate() && ProcessInfo.processInfo.systemUptime < end { try await Task.sleep(for: .milliseconds(20)) }
        try check(predicate(), "Timed out: \(label)")
    }

    static func check(_ assertion: Bool, _ message: String) throws {
        if !assertion { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
