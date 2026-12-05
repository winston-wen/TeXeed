import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor @main private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(), options: .sortedKeys)
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let baseline = CommandLine.arguments.contains("--before")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let draft = "主输入框未提交的内容"
        let window = ProbeWindow(contentRect: NSRect(x: -4100, y: 35, width: 970, height: 870),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = try require(window.contentView, "Missing AppKit host")
        let pane = AIWorkspaceView(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "annotation-focus")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        let clipView = try require(reader.enclosingScrollView?.contentView, "Missing reading viewport")
        _ = try await wait("existing conversations and annotations to load") {
            reader.string.contains("第二行也需要批注") && composer.string == draft ? true : nil
        }
        let original = try await notebook(root)
        let originalConversation = try require(original.conversations.first, "Missing saved conversation")
        let ids = originalConversation.references.map(\.id)
        try check(ids.count == 2 && Set(ids).count == 2, "Expected exactly two stored references")
        let source = reader.string as NSString
        let firstSource = source.range(of: "我们选中")
        let secondSource = source.range(of: "第二行也")
        try check(firstSource.location != NSNotFound && secondSource.location != NSNotFound, "Missing exact answer source")
        reader.scrollRangeToVisible(firstSource)
        host.layoutSubtreeIfNeeded()
        var observations: [String: Any] = [:]
        let candidates = [("原批注一", "乙", firstSource), ("原批注二", "丙", secondSource)]

        func pin(_ id: String) -> NSButton? {
            views(pane).compactMap { $0 as? NSButton }
                .first { $0.accessibilityIdentifier() == "TeXeed.AIAnswerAnnotation.\(id)" &&
                    !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        }
        func visibleControls() -> Int {
            views(pane).compactMap { $0 as? NSControl }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        if baseline {
            try check(ids.allSatisfy { pin($0) == nil }, "The baseline has an original reading pin")
        } else {
            _ = try await wait("both original numbered annotation pins") {
                ids.allSatisfy { pin($0) != nil } ? true : nil
            }
        }
        observations["readerVisibleControls"] = visibleControls()
        for (index, item) in candidates.enumerated() {
            let beforeY = clipView.bounds.minY
            let beforeBytes = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            window.makeFirstResponder(composer)
            if baseline {
                let open = try require(views(pane).compactMap { $0 as? NSButton }.first { $0.title == "引用 · 2" }, "Missing references list")
                open.performClick(nil)
                let edits: [NSButton] = try await wait("the references list") {
                    let buttons = NSApp.windows.compactMap(\.contentView).flatMap(views)
                        .compactMap { $0 as? NSButton }.filter { $0.title == "编辑批注" && $0.window?.isVisible == true }
                    return buttons.count == 2 ? buttons : nil
                }
                edits[index].performClick(nil)
            } else {
                let target = try require(pin(ids[index]), "Missing visible annotation pin")
                let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
                try check(host.hitTest(host.convert(point, from: nil)) === target, "The annotation frame does not hit its own button")
                let box = window.convertToScreen(target.convert(target.bounds, to: nil))
                let glyph = reader.firstRect(forCharacterRange: NSRange(location: item.2.location, length: 1), actualRange: nil)
                let viewport = window.convertToScreen(clipView.convert(clipView.bounds, to: nil))
                try check(target.title == String(index + 1) && target.accessibilityLabel() == "编辑批注 \(index + 1)",
                          "The pin number does not match the reference order")
                try check(abs(viewport.maxX - box.maxX - 2) < 1 && abs(box.maxY - glyph.maxY) < 8,
                          "The numbered pin moved off its source line or right margin")
                observations["pin\(index + 1)"] = ["frame": rect(box.offsetBy(dx: -viewport.minX, dy: -viewport.minY)),
                                                  "glyph": rect(glyph.offsetBy(dx: -viewport.minX, dy: -viewport.minY))]
                try click(at: point, in: window)
            }
            let field: NSTextView = try await wait("annotation editor with actual keyboard focus") {
                NSApp.windows.compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSTextView }
                    .first { $0.accessibilityLabel() == "批注文本" && $0.window?.isVisible == true && $0.window?.firstResponder === $0 }
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let bytes = mallocBytes() - beforeBytes
            let caret = field.selectedRange()
            try check(field.string == item.0 && caret.location == (item.0 as NSString).length && caret.length == 0,
                      "The original annotation did not focus at the end of its own text")
            (field.window?.firstResponder as? NSTextView)?.insertText(item.1, replacementRange: caret)
            try check(field.string == item.0 + item.1 && composer.string == draft, "Input reached another annotation or the composer")
            let modifiers: NSEvent.ModifierFlags = !baseline && index == 0 ? .control : .command
            let confirm = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "Missing native Return event")
            try check(field.performKeyEquivalent(with: confirm), "The focused annotation did not handle its confirmation shortcut")
            _ = try await wait("annotation saved and popup closed") {
                let current = try await notebook(root).conversations.first
                return current?.references.first { $0.id == ids[index] }?.text == item.0 + item.1 &&
                    field.window?.isVisible != true ? true : nil
            }
            try check(abs(clipView.bounds.minY - beforeY) < 0.6, "Editing the pin moved the reading position")
            observations["edit\(index + 1)"] = ["milliseconds": elapsed, "netLiveMallocBytes": bytes, "caret": caret.location]
        }
        if !baseline {
            reader.scrollRangeToVisible(NSRange(location: source.length - 1, length: 1))
            _ = try await wait("offscreen pins removed") { ids.allSatisfy { pin($0) == nil } ? true : nil }
            window.setContentSize(NSSize(width: 480, height: 870))
            reader.scrollRangeToVisible(firstSource)
            _ = try await wait("pins after returning to the narrower reader") { ids.allSatisfy { pin($0) != nil } ? true : nil }
        }
        let final = try require(try await notebook(root).conversations.first, "Missing persisted conversation")
        try check(final.references.map(\.id) == ids && final.references.map(\.text) == ["原批注一乙", "原批注二丙"] &&
                  final.turns.count == originalConversation.turns.count && final.draft == draft && composer.string == draft,
                  "The application changed the reference identities, draft or unsent turn count")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The offscreen probe changed the foreground app")
        observations["referenceTexts"] = final.references.map(\.text)
        observations["draft"] = final.draft
        return observations
    }

    private static func click(at location: NSPoint, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing in-process pointer event")
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
    }

    private static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        return try await Bridge.required(request)
    }

    private static func wait<T>(_ reason: String, condition: () async throws -> T?) async throws -> T {
        for _ in 0..<150 {
            if let value = try await condition() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("Timed out waiting for \(reason)")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func rect(_ value: NSRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }
    private static func mallocBytes() -> Int {
        var result = malloc_statistics_t()
        malloc_zone_statistics(nil, &result)
        return result.size_in_use
    }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message) }
    }
}
