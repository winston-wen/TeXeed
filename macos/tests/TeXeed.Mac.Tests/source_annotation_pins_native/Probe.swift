import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor @main private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws -> [String: Any] {
        let targetTest = CommandLine.arguments.contains("--target")
        let before = CommandLine.arguments.contains("--before") && !targetTest
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let root = try need(ProcessInfo.processInfo.environment["TEXEED_SOURCE_PINS_PROJECT"], "Missing project")
        let main = root + "/main.tex", other = root + "/parts/other.tex"
        let id = "legacy-source"
        let draft = "保留主输入草稿"
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 50, width: 1320, height: 740),
                                 styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        window.orderBack(nil)
        delegate.application(app, open: [URL(fileURLWithPath: main)])
        let workspace = try await until("the loaded TeX project") {
            guard window.representedURL?.path == main else { return nil as WorkspaceView? }
            return views(window.contentView).compactMap { $0 as? WorkspaceView }.first
        }
        func pin() -> NSButton? {
            views(workspace).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.SourceAnnotation." + id &&
                    !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }
        }
        func tab(_ title: String) async throws -> NSButton {
            try await until("source tab " + title) {
                window.contentView?.layoutSubtreeIfNeeded()
                return views(workspace).compactMap { $0 as? PDFDockTab }.first {
                    $0.title == title && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }
            }
        }
        _ = try await tab("main.tex")
        if !before { _ = try await until("the cold source pin with no conversation tab") { pin() } }
        try check(delegate.probeSourcePinConversationID == nil, "The cold source workspace opened a full AI conversation")
        delegate.probeOpenSourceForPin(other)
        let otherButton = try await tab("other.tex")
        try click(otherButton, in: window)
        _ = try await until("the active second source tab") {
            workspace.editor.documentPath == other ? true : nil
        }
        try check(pin() == nil, "The same words in a different file gained the first file's pin")
        try click(try await tab("main.tex"), in: window)
        _ = try await until("the active original source tab") {
            workspace.editor.documentPath == main ? true : nil
        }
        let target = before ? nil : try await until("the original pin after actual tab selection") { pin() }
        let visibleSourceControls = views(workspace.editor).filter {
            $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }.count
        let reader = try need(views(workspace.editor).compactMap { $0 as? NSTextView }.first, "Missing native editor")
        if targetTest {
            delegate.probeAnnotationPair()
            _ = try await until("two conversation targets") {
                workspace.editor.annotationDestinations?().map(\.id) == ["source-annotation-fixture","target"] &&
                views(workspace).compactMap { $0 as? NSTextView }.contains { $0.string == draft } ? true : nil
            }
            let original = workspace.baseTabLayout.right.active
            let range = (reader.string as NSString).range(of: "First sentence.")
            let closing = CommandLine.arguments.contains("--close-target")
            reader.setSelectedRange(closing ? NSRange(location:range.location,length:0) : range)
            let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
            let mouse = try need(NSEvent.mouseEvent(with: .rightMouseDown,
                location: window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY)), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1), "source menu")
            let menu = try need(reader.menu(for: mouse), "source annotation menu")
            let index = try need(menu.items.firstIndex { ($0 as? AIAnnotationMenuItem)?.conversationID == "target" }, "target item")
            let start = DispatchTime.now().uptimeNanoseconds
            let heap = mallocBytes()
            menu.performActionForItem(at: index)
            func editor() -> NSTextView? {
                NSApp.windows.flatMap { views($0.contentView) }.compactMap { $0 as? NSTextView }.first {
                    $0.accessibilityLabel() == "批注文本" && $0.window?.isVisible == true && $0.window?.firstResponder === $0
                }
            }
            if closing {
                try check(workspace.editor.markingSource, "source not armed")
                delegate.closeProbeTarget()
                reader.setSelectedRange(range)
                workspace.editor.beginAnnotation()
                try check(delegate.probeStatus == "批注目标会话已关闭。" && workspace.editor.markingSource && editor() == nil,
                          "source closed target: " + delegate.probeStatus)
                return ["closedTarget":true, "stillMarking":true]
            }
            let input: NSTextView = try await until("target editor") { editor() }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            let bytes = mallocBytes() - heap
            let first = workspace.editor.annotationDestinations?().first?.id
            let pinVisible = pin() != nil
            let sourceControls = views(workspace.editor).filter {
                $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            try check(workspace.baseTabLayout.right.active == original, "target replaced the foreground tab")
            input.insertText("发给乙", replacementRange:input.selectedRange())
            let key = try need(NSEvent.keyEvent(with: .keyDown, location:.zero,modifierFlags:.control,timestamp:0,
                windowNumber:input.window?.windowNumber ?? 0,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                isARepeat:false,keyCode:36),"confirm")
            try check(input.performKeyEquivalent(with:key), "target confirmation")
            _ = try await until("target editor closed") { editor() == nil ? true : nil }
            var request = BridgeRequest("aiNotebook")
            request.root = root
            let saved: AINotebook = try await Bridge.required(request)
            let recipient = try need(saved.conversations.first { $0.id == "target" },"missing target")
            let added = try need(recipient.references.last, "target did not receive source selection")
            try check(added.text == "发给乙" && recipient.draft == "乙的草稿" &&
                      saved.conversations.first { $0.id == "source-annotation-fixture" }?.draft == draft, "draft changed")
            if !CommandLine.arguments.contains("--before") {
                try check(first == "target" && !pinVisible && saved.activeConversationId == "target",
                          "target=\(String(describing:first)) oldPin=\(pinVisible) active=\(saved.activeConversationId)")
                let newPin: NSButton = try await until("target source pin") {
                    views(workspace.editor).compactMap { $0 as? NSButton }.first {
                        $0.accessibilityIdentifier() == "TeXeed.SourceAnnotation." + added.id && !$0.isHiddenOrHasHiddenAncestor
                    }
                }
                try activate(newPin)
                _ = try await until("reopened target comment") { editor()?.string == "发给乙" ? true : nil }
            }
            return ["ms":elapsed,"bytes":bytes,"first":first ?? "", "oldPin":pinVisible,"active":saved.activeConversationId,
                    "controls":sourceControls]
        }
        let sourceViewport = try need(reader.enclosingScrollView?.contentView, "Missing source editor viewport")
        let origin = sourceViewport.bounds.origin
        let initialFrame = target.map { $0.convert($0.bounds, to: nil) }
        let startBytes = mallocBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        if let target {
            try check(target.title == "1", "The cold legacy entry lost its pending number")
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let source = workspace.editor
            let parent = try need(source.superview, "Source editor is detached from the workspace")
            let hit = source.hitTest(parent.convert(point, from: nil))
            try check(hit === target, "The source overlay did not route the numbered pin point to its button")
            try activate(target)
            _ = try await until("the cold pin to select its saved conversation") {
                delegate.probeSourcePinConversationID == "source-annotation-fixture" ? true : nil
            }
        } else {
            delegate.probeOpenPinConversation()
            let references: NSButton = try await until("the baseline reference list control") {
                views(workspace).compactMap { $0 as? NSButton }.first {
                    $0.title == "引用 · 1" && !$0.isHiddenOrHasHiddenAncestor
                }
            }
            try activate(references)
            let edit: NSButton = try await until("the baseline annotation list action") {
                NSApp.windows.flatMap { views($0.contentView) }.compactMap { $0 as? NSButton }
                    .first { $0.title == "编辑批注" && $0.window?.isVisible == true }
            }
            try activate(edit)
        }
        var field: NSTextView = try await until("the original focused annotation editor") {
            NSApp.windows.flatMap { views($0.contentView) }.compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "批注文本" && $0.window?.firstResponder === $0
            }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let bytes = mallocBytes() - startBytes
        let longTitle = CommandLine.arguments.contains("--wrapped")
        let popup = field.window
        let popupWidth = popup?.frame.width ?? 0
        let popupHeight = popup?.frame.height ?? 0
        let popupControls = popup?.contentView.map { views($0).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count } ?? 0
        if popup?.accessibilityIdentifier() == "TeXeed.AI.DocumentAnnotationPopup" {
            try check(abs(popupWidth - 340) < 1 && abs(popupHeight - (longTitle ? 169.25 : 159.75)) < 1, "unexpected popup size \(popupWidth) × \(popupHeight)")
            if let panel = popup, let surface = panel.contentView {
                func local(_ control: NSView) -> NSRect {
                    let r = panel.convertToScreen(control.convert(control.bounds, to:nil))
                    return NSRect(x:r.minX-panel.frame.minX, y:panel.frame.maxY-r.maxY,width:r.width,height:r.height)
                }
                let scroll = field.enclosingScrollView!
                let input = local(field)
                try check(abs(input.minX-30.5) < 1.1 && abs(input.minY - (longTitle ? 60 : 50.5)) < 1.1 &&
                          abs(input.width-295) < 1.1 && abs(input.height-72) < 1.1,"input frame \(input), ruler \(String(describing:scroll.verticalRulerView?.frame)), text \(local(field)), bounds \(scroll.contentView.bounds)")
                for (name,x,w) in [("Done",269.0,58.0),("Delete",239.0,28.0)] {
                    guard let item = views(surface).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotation"+name })
                         else { throw NSError(domain:"Missing "+name,code:1) }
                    let r = local(item)
                    try check(abs(r.minX-x) < 1 && abs(r.width-w) < 1 && abs(r.minY-13) < 1 && abs(r.height-28) < 1,"button \(name) \(r)")
                }
            }
            let esc = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:popup?.windowNumber ?? 0,context:nil,characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",
                isARepeat:false,keyCode:53)!
            field.keyDown(with:esc)
            try check(popup?.firstResponder === field && popup?.isVisible == true,"Esc dismissed the annotation")
        }
        let caret = field.selectedRange()
        try check(field.string == "原批注甲" && caret == NSRange(location: 4, length: 0),
                  "The saved annotation did not receive focus at the end")
        field.insertText("乙", replacementRange: caret)
        if longTitle {
            window.setFrameOrigin(NSPoint(x: window.frame.minX + 12, y: window.frame.minY))
            _ = try await until("source annotation to close after window movement") { popup?.isVisible != true ? true : nil }
            let target = try need(pin(), "Missing source pin after window movement")
            try activate(target)
            field = try await until("reopen source draft after window movement") {
                NSApp.windows.flatMap { views($0.contentView) }.compactMap { $0 as? NSTextView }.first {
                    $0.window?.isVisible == true && $0.window?.firstResponder === $0 && $0.string == "原批注甲乙"
                }
            }
        }
        let confirm = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
            windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36), "Missing Ctrl+Enter")
        try check(field.performKeyEquivalent(with: confirm), "Ctrl+Enter did not confirm the existing annotation")
        _ = try await until("the annotation popup to close") { field.window?.isVisible != true ? true : nil }
        var request = BridgeRequest("aiNotebook")
        request.root = root
        request.conversationId = "source-annotation-fixture"
        let end: AINotebook = try await Bridge.required(request)
        let conversation = try need(end.conversations.first { $0.id == request.conversationId }, "Missing saved notebook")
        let reference = try need(conversation.references.first, "Missing the original annotation")
        try check(conversation.references.count == 1 && reference.id == id && reference.text == "原批注甲乙" &&
                  reference.sources.first?.offset == 45 && conversation.draft == draft && conversation.turns.isEmpty,
                  "Editing changed the original reference ID, exact selection, or independent draft")
        try check(before || sourceViewport.bounds.origin == origin, "Editing from the source pin scrolled the source document")
        var evidence: [String: Any] = ["before": before, "millisecondsToFocus": elapsed, "netLiveMallocBytes": bytes,
            "visibleSourceControls": visibleSourceControls, "caret": caret.location, "popupWidth": popupWidth, "popupHeight": popupHeight, "popupControls": popupControls, "draft": draft, "id": id,
            "sourceTabsRoundTrip": true, "foregroundChanged": false]
        if let initialFrame {
            window.makeFirstResponder(reader)
            reader.insertText("% preceding\n", replacementRange: NSRange(location: 0, length: 0))
            let moved: NSRect = try await until("the original pin after inserting a preceding line") {
                guard let button = pin() else { return nil }
                let rect = button.convert(button.bounds, to: nil)
                return rect.minY < initialFrame.minY - 10 ? rect : nil
            }
            let quote = (reader.string as NSString).range(of: "First sentence.")
            try check(quote == NSRange(location: 57, length: 15) && moved.minX == initialFrame.minX,
                      "The same-file edit did not preserve the source annotation's right edge or UTF-16 anchor")
            evidence["pinFrame"] = rect(initialFrame)
            evidence["pinFrameAfterInsertion"] = rect(moved)
            evidence["glyphOffsetAfterInsertion"] = quote.location
        }
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier && app.activationPolicy() == .prohibited,
                  "The test changed the foreground")
        return evidence
    }

    private static func activate(_ button: NSButton) throws {
        try check(button.sendAction(button.action, to: button.target), "Could not dispatch the native button action")
    }

    private static func click(_ view: NSButton, in window: NSWindow) throws {
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing in-process pointer event")
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        view.mouseDown(with: try event(.leftMouseDown))
    }

    private static func until<T>(_ reason: String, _ read: () throws -> T?) async throws -> T {
        for _ in 0..<250 {
            if let value = try read() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure(errorDescription: "Timed out waiting for " + reason)
    }

    private static func rect(_ frame: NSRect) -> [CGFloat] { [frame.minX, frame.minY, frame.width, frame.height] }

    private static func mallocBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap(views)
    }

    private static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func check(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure(errorDescription: reason) }
    }
}
