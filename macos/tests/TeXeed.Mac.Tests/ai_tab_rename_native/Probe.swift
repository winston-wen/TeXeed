import AppKit

@MainActor private final class RenameProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor enum ConversationRenameProbe {
    struct Failure: LocalizedError { var errorDescription: String? }
    static let original = "Original synthetic title"
    static let updated = "Renamed synthetic title"
    static let left = "texeed://ai/left"
    static let target = "texeed://ai/target"
    static let right = "texeed://ai/right"

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            do {
                let result = try await run(app)
                try expect(!app.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                           "The hidden fixture changed the foreground app")
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let file = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let root = file.deletingLastPathComponent().path
        let baseline = CommandLine.arguments.contains("--baseline")
        let reopen = CommandLine.arguments.contains("--reopen")
        let measure = CommandLine.arguments.contains("--measure")
        UserDefaults.standard.set(false, forKey: "live")
        let window = RenameProbeWindow(contentRect: NSRect(x: -5000, y: 40, width: 1450, height: 780),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        delegate.application(app, open: [file])
        let workspace = delegate.renameProbeWorkspace
        try await wait("opening the TeX project") { window.representedURL?.path == file.path }

        func tab(_ key: String) -> PDFDockTab? {
            views(workspace).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == key && !$0.isHiddenOrHasHiddenAncestor }
        }
        func composer(_ id: String) -> NSTextView? {
            guard let pane = views(workspace).compactMap({ $0 as? AIWorkspaceView }).first(where: {
                $0.accessibilityIdentifier() == "TeXeed.AIConversation." + id
            }) else { return nil }
            return views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }
        }
        func controls(_ view: NSView?) -> Int {
            guard let view else { return 0 }
            return views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        func durableTitles() async throws -> [String: String] {
            let catalog = try await AIHistoryService.catalog(root: root)
            return Dictionary(uniqueKeysWithValues: catalog.matches.map { ($0.id, $0.title) })
        }
        if reopen {
            try await wait("original pane owners, renamed target and independent drafts after cold reopen") {
                tab(left)?.toolTip == original && tab(target)?.toolTip == updated &&
                workspace.baseTabLayout.group(owning: left) == .left && workspace.baseTabLayout.group(owning: target) == .right &&
                composer("left")?.string == "Preserved draft left + local" && composer("target")?.string == "Preserved draft"
            }
            return ["coldReopen": true, "target": updated, "other": original]
        }

        delegate.renameProbeOpen("left")
        try await wait("first conversation and its full title") { tab(left)?.toolTip == original && composer("left")?.string == "Preserved draft left" }
        workspace.placeBaseTab(left, in: .left, at: nil)
        delegate.renameProbeOpen("target")
        try await wait("same title in the second grid") { tab(target)?.toolTip == original && composer("target")?.string == "Preserved draft" }
        workspace.placeBaseTab(target, in: .right, at: nil)
        delegate.renameProbeOpen("right")
        try await wait("neighbor tab is loaded") { tab(right)?.toolTip == "Visible neighbor" }
        workspace.placeBaseTab(right, in: .right, at: nil)
        try await wait("a visible neighbor beside the target tab") { tab(right)?.toolTip == "Visible neighbor" && workspace.activeBaseTab(in: .right) == right }
        delegate.renameProbeOpen("left")
        try await wait("opposite pane focus") { workspace.baseTabLayout.focused == .left && workspace.activeBaseTab(in: .left) == left }
        let leftComposer = try need(composer("left"), "Missing first conversation editor")
        leftComposer.insertText(" + local", replacementRange: NSRange(location: leftComposer.string.utf16.count, length: 0))
        try expect(leftComposer.string == "Preserved draft left + local", "The other pane's draft was not edited")
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()

        func press(_ key: String, padding: Bool, count: Int) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let tab = try need(tab(key), "Missing tab for native click")
            let chip = try need(tab.superview as? WorkspaceTabChip, "Missing tab chip")
            let expected: NSView = padding ? chip : tab
            let x = padding ? expected.bounds.minX + 2 : expected.bounds.midX
            let point = expected.convert(NSPoint(x: x, y: expected.bounds.midY), to: nil)
            let root = try need(window.contentView, "Missing hit-test root")
            let nativeHit = try need(root.hitTest(root.superview?.convert(point, from: nil) ?? point), "No tab hit")
            try expect(nativeHit === expected || (!padding && nativeHit.isDescendant(of: tab)), "Double click hit a different control")
            func event(_ kind: NSEvent.EventType) throws -> NSEvent {
                let native = try need(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: count, pressure: 1), "Missing native click")
                let quartz = try need(native.cgEvent, "No Quartz event")
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
                quartz.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
                let result = try need(NSEvent(cgEvent: quartz), "No window-bound native click")
                try expect(result.clickCount == count && result.window === window, "Wrong click count or window")
                return result
            }
            app.postEvent(try event(.leftMouseUp), atStart: true)
            nativeHit.mouseDown(with: try event(.leftMouseDown))
            app.discardEvents(matching: .leftMouseUp, before: nil)
        }

        func renameWindow() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.RenameConversation" } ?? window.attachedSheet
        }

        func keyboard(_ character: String, code: UInt16, responder: NSResponder, sheet: NSWindow) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "Missing native key")
            if sheet.parent === window { sheet.sendEvent(event) }
            else { responder.keyDown(with: event) }
        }

        func measurePress(padding: Bool) async throws -> [String: Any] {
            try press(target, padding: padding, count: 1)
            let before = heap()
            let start = ContinuousClock.now
            try press(target, padding: padding, count: 2)
            let returned = milliseconds(start)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            if !baseline { try await wait("actual modal entered") { renameWindow() != nil } }
            window.contentView?.layoutSubtreeIfNeeded()
            let sheet = renameWindow()
            try expect((sheet == nil) == baseline, "Unexpected rename sheet after the actual tab gesture")
            try expect(workspace.activeBaseTab(in: .left) == left && workspace.activeBaseTab(in: .right) == (padding ? right : target) &&
                leftComposer.string == "Preserved draft left + local", "Double-click changed the wrong tab or opposite draft")
            return ["returnedMilliseconds": returned, "settledMilliseconds": milliseconds(start), "netHeapBytes": heap() - before,
                    "workspaceControls": controls(workspace), "dialogControls": controls(sheet?.contentView), "openedSheet": sheet != nil]
        }

        func nameField() throws -> (NSWindow, NSTextField, NSTextView) {
            let sheet = try need(renameWindow(), "Missing modal rename sheet")
            try expect(sheet.title == "重命名 AI 对话" && (sheet.parent ?? sheet.sheetParent) === window, "Rename is not an owned sheet")
            let style = try need(sheet.contentView, "Missing modal contents")
            let input = try need(views(style).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "AI 对话标题" }, "Missing filename field")
            let editor = try need(input.currentEditor() as? NSTextView, "The title did not take focus automatically")
            try expect(editor.string == original && editor.selectedRange() == NSRange(location: 0, length: original.utf16.count),
                       "The field did not select the complete untruncated title")
            return (sheet, input, editor)
        }

        var report: [String: Any] = [:]
        report["padding"] = try await measurePress(padding: true)
        if !baseline {
            let (sheet, _, editor) = try nameField()
            editor.insertText("Cancelled title", replacementRange: editor.selectedRange())
            try keyboard("\u{1b}", code: 53, responder: editor, sheet: sheet)
            try await wait("Escape dismissed only the rename sheet") { renameWindow() == nil }
            try expect((try await durableTitles())["target"] == original && tab(target)?.toolTip == original,
                       "Escape saved a rename")
        }
        if measure {
            try await delegate.renameProbeFlush()
            return report
        }
        delegate.renameProbeOpen("left")
        report["title"] = try await measurePress(padding: false)
        if !baseline {
            let (sheet, _, editor) = try nameField()
            let save = try need(views(try need(sheet.contentView, "Missing rename content")).compactMap { $0 as? NSButton }
                .first { $0.title == "确定" }, "Missing confirmation button")
            func replace(_ text: String) { editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count)) }
            replace("  ")
            try expect(!save.isEnabled, "Whitespace enabled confirmation")
            try keyboard("\r", code: 36, responder: editor, sheet: sheet)
            try expect(renameWindow() === sheet, "Return committed a whitespace title")
            replace(String(repeating: "x", count: 200))
            try expect(editor.string.utf16.count == 200 && save.isEnabled, "The 200 UTF-16 limit was not usable")
            editor.setSelectedRange(NSRange(location: 200, length: 0))
            try keyboard("z", code: 6, responder: editor, sheet: sheet)
            try expect(editor.string.utf16.count == 200, "A 201st UTF-16 unit was accepted")
            replace("  " + updated + "  ")
            try keyboard("\r", code: 36, responder: editor, sheet: sheet)
            try await wait("The title sheet finished after the native key") { renameWindow() == nil }
            let titles = try await durableTitles()
            try expect(titles["target"] == updated && titles["left"] == original && tab(target)?.toolTip == updated && tab(left)?.toolTip == original,
                       "The chosen ID did not own the only persisted title change")
            try expect(composer("target")?.string == "Preserved draft" && leftComposer.string == "Preserved draft left + local",
                       "Confirmation lost a conversation draft")
        }
        delegate.renameProbePersist()
        try await delegate.renameProbeFlush()
        _ = UserDefaults.standard.synchronize()
        return report
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func milliseconds(_ start: ContinuousClock.Instant) -> Double {
        let time = start.duration(to: .now).components
        return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
    }
    private static func heap() -> Int {
        var value = malloc_statistics_t()
        malloc_zone_statistics(nil, &value)
        return Int(value.size_in_use)
    }
    private static func expect(_ value: Bool, _ detail: String) throws {
        if !value { throw Failure(errorDescription: detail) }
    }
    private static func need<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw Failure(errorDescription: detail) }
        return value
    }
    private static func wait(_ detail: String, _ ready: () -> Bool) async throws {
        for _ in 0..<800 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(errorDescription: "Timed out: \(detail)")
    }
}
