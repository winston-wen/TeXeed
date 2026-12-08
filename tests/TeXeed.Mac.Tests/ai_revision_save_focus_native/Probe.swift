import AppKit
import Darwin
import PDFKit

@MainActor private final class ProbeApplication: NSApplication {
    weak var probeWindow: ProbeWindow?
    override var keyWindow: NSWindow? { probeWindow?.usesNativeActivation == true ? super.keyWindow : probeWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { probeWindow?.usesNativeActivation == true ? super.mainWindow : probeWindow ?? super.mainWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    var ordersForPointerEvents = false
    var usesNativeActivation = false
    override var isKeyWindow: Bool { usesNativeActivation ? super.isKeyWindow : true }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        if usesNativeActivation { super.makeKeyAndOrderFront(sender) }
    }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if ordersForPointerEvents { super.order(place, relativeTo: otherWin) }
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let conversation = "revision-save-focus"
    static let original = "待整理的原始回答。"
    static let changed = "带着尚未完成的整理草稿。"
    static let other = "这一轮是普通阅读正文。"
    static let draft = "保留主输入框草稿"
    static let sourcePrefix = "% 保存焦点测试的新源码草稿\n"

    static func main() {
        let app = ProbeApplication.shared as! ProbeApplication
        app.setActivationPolicy(CommandLine.arguments.contains("--real-pointer") ? .accessory : .prohibited)
        Task {
            do {
                let result = try await run(app)
                let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: ProbeApplication) async throws -> [String: Any] {
        let document = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL.resolvingSymlinksInPath()
        let mode = CommandLine.arguments[3]
        let notebook = URL(fileURLWithPath: CommandLine.arguments[4])
        let baseline = CommandLine.arguments.contains("--baseline")
        let observe = CommandLine.arguments.contains("--observe")
        let realPointer = CommandLine.arguments.contains("--real-pointer")
        let previousApp = NSWorkspace.shared.frontmostApplication
        let beforeBytes = try Data(contentsOf: document)
        let sourceWithDraft = Data(sourcePrefix.utf8) + beforeBytes
        let window = ProbeWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1500, height: 1050),
                                 styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        defer {
            window.orderOut(nil)
            if realPointer && app.isActive { _ = previousApp?.activate(from: .current, options: []) }
        }
        app.probeWindow = window
        UserDefaults.standard.set(false, forKey: "live")
        let delegate = AppDelegate(window: window, displayPrefersCurrentGrid: { _ in false })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.setContentSize(NSSize(width: 1500, height: 1050))
        delegate.application(app, open: [document])
        let workspace: WorkspaceView = try await until("native project") {
            guard window.representedURL?.path == document.path else { return nil }
            return views(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }
        let state = try require(Mirror(reflecting: delegate).descendant("state") as? Workspace, "Missing actual project state")
        let path = document.path
        _ = try await until("valid project visible") {
            state.activePath == path && !state.opening ? true : nil
        }
        if mode.hasPrefix("pdf") {
            workspace.onBuild?()
            _ = try await until("one-page compiled source") {
                !state.building && workspace.preview.pageCount == 1 ? true : nil
            }
            try check(workspace.onPreviewDock?(path, .edge(.bottom)) == true, "Independent dock rejected the actual PDF")
            _ = try await until("independent preview loaded") {
                workspace.additionalDocks.preview(for: path)?.pageCount == 1 ? true : nil
            }
        }

        let sourceKey = WorkspaceView.sourceTabKey(path)
        func sourceInput() throws -> NSTextView {
            let group = try require(workspace.baseTabLayout.group(owning: sourceKey), "Source tab lost")
            return try require(views(workspace.sourceEditor(in: group)).compactMap { $0 as? NSTextView }
                .first { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }, "No editable native source")
        }
        let input = try sourceInput()
        try check(window.makeFirstResponder(input), "Could not focus TeX source")
        input.insertText(sourcePrefix, replacementRange: NSRange(location: 0, length: 0))
        try check(state.dirty[path]?.hasPrefix(sourcePrefix) == true && (try Data(contentsOf: document)) == beforeBytes,
                  "Source draft was written earlier")

        let aiHistory = try require(app.mainMenu?.item(withTitle: "AI")?.submenu?.item(withTitle: "AI 历史")?.submenu,
                                    "Missing normal AI history menu")
        delegate.menuWillOpen(aiHistory)
        delegate.menuDidClose(aiHistory)
        let recent = try await until("actual recent conversation item") {
            aiHistory.items.first { ($0.representedObject as? String) == conversation }
        }
        delegate.menuWillOpen(aiHistory)
        try invoke(recent, app)
        delegate.menuDidClose(aiHistory)
        let pane: AIWorkspaceView = try await until("native conversation mounted") {
            views(workspace).compactMap { $0 as? AIWorkspaceView }.first {
                $0.accessibilityIdentifier() == "TeXeed.AIConversation." + conversation && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing native answer reader")
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "Missing native composer")
        _ = try await until("seeded answers and unchanged composer") {
            reader.string.contains(original) && reader.string.contains(other) && composer.string == draft ? true : nil
        }
        func revisionInput() -> NSTextView? {
            views(pane).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "正在整理的回答段落" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        func show(_ text: String) throws -> NSPoint {
            let range = (reader.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "Actual reader has no " + text)
            reader.scrollRangeToVisible(range)
            let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        }
        let paragraph = try show(original)
        let right = try pointer(.rightMouseDown, paragraph, window)
        let edit = try require(reader.menu(for: right)?.item(withTitle: "整理这一段"), "Missing actual edit paragraph command")
        try invoke(edit, app)
        let editor = try await until("focused AppKit revision paragraph") {
            revisionInput().flatMap { $0.string == original && window.firstResponder === $0 ? $0 : nil }
        }
        editor.insertText(changed, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try check(editor.string == changed, "Did not enter a real AI revision draft")
        window.alphaValue = 0
        window.ordersForPointerEvents = true
        if realPointer {
            window.usesNativeActivation = true
            window.center()
            window.makeKeyAndOrderFront(nil)
            app.activate()
            _ = try await until("native active project window") { app.isActive && window.isKeyWindow ? true : nil }
            try check(window.firstResponder === editor, "The fixture activation moved the starting revision focus")
        } else {
            window.order(.below, relativeTo: 0)
            try check(window.isVisible && !app.isActive, "The offscreen probe must receive AppKit pointer events")
        }

        func clickText(_ text: String, in view: NSTextView) throws {
            let range = (view.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "Missing click target \(text)")
            let layout = try require(view.layoutManager, "Click target has no text layout")
            let container = try require(view.textContainer, "Click target has no text container")
            view.scrollRangeToVisible(range)
            window.contentView?.layoutSubtreeIfNeeded()
            layout.ensureLayout(forCharacterRange: range)
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let glyphBounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let local = NSPoint(x: glyphBounds.midX + view.textContainerOrigin.x, y: glyphBounds.midY + view.textContainerOrigin.y)
            let point = view.convert(local, to: nil)
            let content = try require(window.contentView, "Missing window content")
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            try check(view.visibleRect.contains(local) && (hit === view || hit?.isDescendant(of: view) == true),
                      "Text click missed \(type(of: view)): hit \(String(describing: hit)), local \(local), visible \(view.visibleRect)")
            try click(point, in: window, app: app)
        }

        let startFocusHeap = heap()
        let startFocus = ContinuousClock.now
        switch mode {
        case "pdf":
            let pdf = try require(workspace.additionalDocks.preview(for: path), "Missing independent PDF")
            let view = try require(views(pdf).compactMap { $0 as? PDFView }.first, "Independent PDF has no PDFKit reader")
            let point = view.convert(NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY), to: nil)
            try click(point, in: window, app: app)
            try check(window.firstResponder !== editor && workspace.activeBaseTab(in: workspace.baseTabLayout.focused) == "texeed://ai/" + conversation,
                      "PDF body did not leave the AI base tab selected with changed keyboard focus")
        case "pdf-footer", "pdf-footer-control":
            let pdf = try require(workspace.additionalDocks.preview(for: path), "Missing independent PDF")
            let host = try require(pdf.superview, "Missing PDF dock host")
            let count = try require(views(host).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityIdentifier() == "TeXeed.PDF.Status" && !$0.isHiddenOrHasHiddenAncestor
            }, "No actual PDF status label")
            try click(count.convert(NSPoint(x: count.bounds.midX, y: count.bounds.midY), to: nil), in: window, app: app)
        case "pdf-tab":
            let tab = try require(views(workspace.additionalDocks).compactMap { $0 as? PDFDockTab }.first { $0.tabKey == path },
                                  "No actual independent PDF tab")
            try click(tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil), in: window, app: app)
        case "reader":
            if realPointer {
                try clickText(other, in: reader)
                let range = (reader.string as NSString).range(of: other)
                try check(window.firstResponder === reader && NSLocationInRange(reader.selectedRange().location, range),
                          "Clicking an ordinary answer did not focus its text")
            } else {
                try check(window.makeFirstResponder(reader), "Ordinary reading did not receive focus")
                try await Task.sleep(for: .milliseconds(40))
                let range = (reader.string as NSString).range(of: other)
                try check(range.location != NSNotFound, "Missing unrelated reading row after focus change")
                reader.setSelectedRange(NSRange(location: range.location, length: 0))
            }
        case "composer":
            if realPointer {
                try clickText(draft, in: composer)
                try check(window.firstResponder === composer, "Clicking the main composer did not give it keyboard focus")
            } else {
                try check(window.makeFirstResponder(composer), "Main composer did not receive focus")
            }
        case "source":
            let source = try sourceInput()
            let point = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.minY + 12), to: nil)
            try click(point, in: window, app: app)
            try check(window.makeFirstResponder(source), "TeX source did not receive focus")
        case "escape", "escape-control":
            editor.keyDown(with: try key(53, "\u{1b}", [], window))
            _ = try await until("Escape returned to the same rendered revision row") {
                window.firstResponder === reader && reader.string.contains(changed) ? true : nil
            }
        case "revision", "revision-control":
            try check(window.firstResponder === editor, "Revision is not the actual keyboard focus")
        default:
            throw Failure(description: "Unexpected focus fixture " + mode)
        }
        let focusDispatch = ms(startFocus)
        let focusHeap = heap() - startFocusHeap
        if !observe && !baseline && mode == "pdf" {
            try check(window.firstResponder is PDFView, "Clicking the PDF page left a non-PDF keyboard target")
        }
        if !observe && !baseline && mode == "pdf-tab" {
            try check((window.firstResponder as? PDFDockTab)?.tabKey == path, "Clicking the PDF title did not focus its button")
        }
        _ = try await until("draft on disk with no committed history") {
            let value = try? storedTurn(notebook)
            return value?.draft == true && value?.history == false ? true : nil
        }
        try check(try Data(contentsOf: document) == beforeBytes && composer.string == draft,
                  "Focus change flushed the wrong draft")
        let menu = try require(app.mainMenu?.item(withTitle: "文件")?.submenu, "Missing File menu")
        let item = try require(menu.items.first { $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == .command }, "Missing real Command-S item")
        app.mainMenu?.update()
        menu.update()
        let inputClass = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        let selectedTextOffset = (window.firstResponder as? NSTextView)?.selectedRange().location
        var focusPath = [inputClass]
        var parent = (window.firstResponder as? NSView)?.superview
        while let container = parent {
            focusPath.append(String(describing: type(of: container)))
            parent = container.superview
        }
        let title = item.title
        let enabled = item.isEnabled
        let initialHeap = heap()
        let start = ContinuousClock.now
        if mode.hasSuffix("-control") {
            let event = try key(1, "s", .control, window)
            try check(window.firstResponder?.performKeyEquivalent(with: event) == true,
                      "The focused revision target did not accept Control-S")
        } else {
            // AppKit dispatches the normal File menu equivalent through the hidden document window.
            app.sendEvent(try key(1, "s", .command, window))
        }
        let dispatch = ms(start)
        let wantsRevision = mode.hasPrefix("revision") || mode.hasPrefix("escape") || mode.hasPrefix("pdf-footer") ||
            (baseline && (mode.hasPrefix("pdf") || ["reader", "composer"].contains(mode)))
        let observed: (draft: Bool, history: Bool) = try await until("save settled for \(mode)") {
            guard let value = try? storedTurn(notebook), !state.building, window.attachedSheet == nil else { return nil }
            let wrote = (try? Data(contentsOf: document)) == sourceWithDraft
            if (observe || wantsRevision) && value.history && !value.draft && !wrote { return value }
            if (observe || !wantsRevision) && wrote && value.draft && !value.history { return value }
            return nil
        }
        try await Task.sleep(for: .milliseconds(150))
        workspace.layoutSubtreeIfNeeded()
        let settle = ms(start)
        let documentSaved = try Data(contentsOf: document) == sourceWithDraft
        let controls = views(workspace).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let netHeap = heap() - initialHeap
        try check(title == (observed.history ? "完成整理" : "保存并编译") && enabled,
                  "File item did not match the save target for \(mode): \(title)")
        if !observe && !baseline && observed.history {
            try check(window.firstResponder === window, "Completed revision did not restore main-window focus")
        }
        if CommandLine.arguments.contains("--resume") {
            try check(!wantsRevision, "Resume only follows a document save while editing")
            reader.mouseDown(with: try pointer(.leftMouseDown, show(changed), window))
            let resumed = try await until("same revision draft reopened after document save") {
                revisionInput().flatMap { $0.string == changed && window.firstResponder === $0 ? $0 : nil }
            }
            try check(resumed.string == changed, "Resuming editing changed the draft")
            app.sendEvent(try key(1, "s", .command, window))
            _ = try await until("explicitly focused revision committed after resuming") {
                let value = try? storedTurn(notebook)
                return value?.history == true && value?.draft == false ? true : nil
            }
            try check(try Data(contentsOf: document) == sourceWithDraft, "Finishing revision changed source bytes")
        }
        try check(composer.string == draft, "Save changed the visible conversation input")
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        try check(window.alphaValue == 0 && (realPointer ? app.isActive && frontmost : !app.isActive && !frontmost),
                  "The fixture did not preserve the requested window activation")
        return ["mode": mode, "menuTitle": title, "menuEnabled": enabled, "firstResponder": inputClass,
                "focusPath": focusPath, "selectedTextOffset": selectedTextOffset ?? -1,
                "pointerInActiveWindow": realPointer,
                "afterSaveResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil",
                "historyContainsRevision": observed.history, "revisionDraftPreserved": observed.draft,
                "sourceSaved": documentSaved, "resumedAndCommitted": CommandLine.arguments.contains("--resume"),
                "focusDispatchMs": focusDispatch, "focusNetHeapBytes": focusHeap,
                "dispatchMs": dispatch, "settledMs": settle, "netHeapBytes": netHeap, "visibleControls": controls]
    }

    static func storedTurn(_ url: URL) throws -> (draft: Bool, history: Bool) {
        let book = try require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "Invalid actual AI notebook")
        let conversations = try require(book["Conversations"] as? [[String: Any]], "No conversations persisted")
        let item = try require(conversations.first { $0["Id"] as? String == conversation }, "Seeded conversation lost")
        try check(item["Draft"] as? String == draft, "Save altered the persisted main input")
        let rounds = try require(item["Turns"] as? [[String: Any]], "No turns persisted")
        let turn = try require(rounds.first { $0["Id"] as? String == "revision-target" }, "No target turn")
        func containsChange(_ value: Any?) -> Bool {
            guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return false }
            return String(decoding: data, as: UTF8.self).contains(changed)
        }
        return (containsChange(turn["UserRevisionDraft"]), containsChange(turn["RevisionHistory"]))
    }

    static func invoke(_ item: NSMenuItem, _ app: NSApplication) throws {
        let action = try require(item.action, "Menu action is missing")
        try check(app.sendAction(action, to: item.target, from: item), "Actual menu action rejected")
    }

    static func pointer(_ type: NSEvent.EventType, _ point: NSPoint, _ window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "No native mouse event")
    }

    static func click(_ point: NSPoint, in window: NSWindow, app: NSApplication) throws {
        app.postEvent(try pointer(.leftMouseUp, point, window), atStart: true)
        app.sendEvent(try pointer(.leftMouseDown, point, window))
    }

    static func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags, _ window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: text, charactersIgnoringModifiers: text,
                                     isARepeat: false, keyCode: code), "No native key event")
    }

    static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }

    static func require<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(description: error) }
        return value
    }

    static func check(_ value: @autoclosure () throws -> Bool, _ error: String) throws {
        if try !value() { throw Failure(description: error) }
    }

    static func until<T>(_ phase: String, _ value: @MainActor () throws -> T?) async throws -> T {
        for _ in 0..<400 {
            if let value = try value() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(description: "Timed out waiting for " + phase)
    }

    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = (ContinuousClock.now - start).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }
}
