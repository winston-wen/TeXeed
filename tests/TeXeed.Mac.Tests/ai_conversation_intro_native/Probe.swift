import AppKit
import Darwin

@MainActor private final class IntroWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--record")
        let window = IntroWindow(contentRect: NSRect(x: 20, y: 90, width: 876, height: 727),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let root = CommandLine.arguments[1], controller = AIWorkspaceController(view: pane, window: window)
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "reading document")
        let clip = try need(reader.enclosingScrollView?.contentView, "reading viewport")
        let composer = try need(views(pane).compactMap { $0 as? AIComposer }.first, "composer")
        let mark = "青岚文本锚点用于新开追问。"
        func find(_ name: String, label: String? = nil) -> NSView? {
            views(pane).first {
                ($0.accessibilityIdentifier() == name || (baseline && ($0 as? NSTextField)?.stringValue == label && label != nil))
                    && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        func box(_ view: NSView) -> [CGFloat] {
            let rect = view.convert(view.bounds, to: pane)
            return [rect.minX, pane.isFlipped ? rect.minY : pane.bounds.height - rect.maxY, rect.width, rect.height]
        }
        func sourceFrame(_ range: NSRange, line: Bool = false) throws -> [CGFloat] {
            let manager = try need(reader.layoutManager, "reading layout"), container = try need(reader.textContainer, "text container")
            manager.ensureLayout(forCharacterRange: range)
            let glyph = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = line ? manager.lineFragmentRect(forGlyphAt: glyph.location, effectiveRange: nil) :
                              manager.boundingRect(forGlyphRange: glyph, in: container)
            let r = reader.convert(rect.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y), to: pane)
            return [r.minX, pane.isFlipped ? r.minY : pane.bounds.height - r.maxY, r.width, r.height]
        }
        func resize(_ width: CGFloat) async throws {
            window.setContentSize(NSSize(width: width, height: 727))
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(160))
            pane.layoutSubtreeIfNeeded()
        }
        func select(_ id: String, when ready: @escaping () -> Bool) async throws {
            controller.show(root: root, selecting: id)
            try await until("ready " + id) { controller.currentConversationID == id && ready() }
            pane.layoutSubtreeIfNeeded()
        }
        func near(_ a: [CGFloat], _ b: [CGFloat], _ message: String, tolerance: CGFloat = 0.6) throws {
            try check(a.count == b.count && zip(a,b).allSatisfy { abs($0-$1)<tolerance }, message + ": \(a) != \(b)")
        }
        func snapshotEmpty(_ width: CGFloat) throws -> [String: Any] {
            let title = try need(find("TeXeed.AI.EmptyPrompt.Title", label: "AI 对话"), "empty title")
            let caption = try need(find("TeXeed.AI.EmptyPrompt.Caption", label: "从一个问题，或一处圈点开始。"), "empty caption")
            let hint = try need(find("TeXeed.AI.EmptyPrompt.Help", label: "在 PDF 预览中右键选择 AI 圈点，然后选择需要讨论的位置；也可在 AI 回答中右键批注所选内容。"), "empty help")
            var result: [String: Any] = ["viewport": box(clip), "title": box(title), "caption": box(caption), "hint": box(hint)]
            if !baseline {
                let empty = try need(find("TeXeed.AI.EmptyConversation"), "reading empty container")
                let stack = try need(find("TeXeed.AI.EmptyPrompt"), "empty prompt container")
                let delta = (876-width) / 2
                try near(box(empty), [8,39.29,width-22,188.5], "empty container")
                try near(box(stack), [32,84.29,width-58,108.5], "prompt container")
                try near(box(title), [397.878-delta,84.29,86.243,33.8], "title")
                try near(box(caption), [350-delta,130.09,182,16.9], "caption")
                try near(box(hint), [261-delta,158.99,360,33.8], "help")
                try check(title.superview === stack && stack.superview === empty && empty.superview === reader,
                          "intro is not recursively contained in the scroll document")
                result["container"] = box(empty)
                result["stack"] = box(stack)
            }
            return result
        }

        let begin = ContinuousClock.now, heapBefore = heap()
        try await select("empty") { find("TeXeed.AI.EmptyPrompt.Title", label: "AI 对话") != nil && composer.string == "root-empty-draft" }
        let emptyLoad = ms(begin)
        _ = window.makeFirstResponder(composer)
        let before = try snapshotEmpty(876)
        let resizeStart = ContinuousClock.now
        try await resize(520)
        let narrow = try snapshotEmpty(520)
        try await resize(876)
        let resizeMs = ms(resizeStart) - 320
        try check(composer.string == "root-empty-draft" && window.firstResponder === composer,
                  "empty pane resize changed draft or focus")
        let heapResize = heap() - heapBefore
        try await select("text-branch") { reader.string.contains(mark) && composer.string == "branch-text-retained" }
        let quote = (reader.string as NSString).range(of: mark)
        let body = try sourceFrame(quote)
        let bodyLine = try sourceFrame(quote, line: true)
        var header: [CGFloat] = [], button: [CGFloat] = [], caption: [CGFloat] = []
        var protectedReference = false
        if baseline { try check(reader.string.contains("追问出处"), "baseline lacks its inline source link") }
        else {
            let headerView = try need(find("TeXeed.AI.DraftOrigin.Header"), "source header")
            let returnButton = try need(find("TeXeed.AI.DraftOrigin.Return") as? NSButton, "source return button")
            let captionView = try need(find("TeXeed.AI.DraftOrigin.Caption"), "source caption")
            header = box(headerView); button = box(returnButton); caption = box(captionView)
            try near(header, [32,51.29,818,22.9], "draft source dock")
            try near(button, [781,51.29,66,22.9], "return button")
            try near(caption, [32,54.29,52,16.9], "draft source caption")
            try near([body[0],bodyLine[1]], [32,84.19], "literal source origin", tolerance: 0.85)
            try check(headerView.superview === reader && returnButton.superview === headerView,
                      "source buttons are outside the reading document")
            let p = returnButton.convert(NSPoint(x:0.5,y:0.5), to: headerView)
            try check(returnButton.hitTest(p) == nil, "rounded source button corner was hit")
            try await resize(520)
            try near(box(returnButton), [425,51.29,66,22.9], "narrow return")
            try await resize(876)
            let references = try need(views(pane).compactMap { $0 as? NSButton }.first { $0.title == "引用 · 1" }, "source reference list trigger")
            references.performClick(nil)
            func settings() -> [NSView] {
                (window.childWindows ?? []).compactMap(\.contentView).flatMap(views)
            }
            try await until("source reference row") { settings().contains { $0.accessibilityIdentifier().hasSuffix("ReferenceCheck.origin-ref") } }
            let included = try need(settings().first { $0.accessibilityIdentifier() == "TeXeed.AI.ReferenceCheck.origin-ref" } as? NSButton,
                                    "source reference check")
            let remove = try need(settings().compactMap { $0 as? NSButton }.first { $0.toolTip == "追问出处暂不可删除" },
                                  "disabled protected delete command")
            try check(!remove.isEnabled && included.isEnabled && included.state == .on, "reference protection and selection were conflated")
            func verifySelected(_ expected: Bool) async throws {
                var request = BridgeRequest("aiNotebook")
                request.root = root
                for _ in 0..<30 {
                    let book: AINotebook = try await Bridge.required(request)
                    if let current = book.conversations.first(where: { $0.id == "text-branch" }),
                       current.branchAnchor?.quote == mark, current.references.count == 1,
                       current.references[0].protected, current.references[0].selected == expected { return }
                    try await Task.sleep(for: .milliseconds(30))
                }
                throw Failure(errorDescription: "Reference selection was not saved without changing the protected source")
            }
            included.performClick(nil)
            try await verifySelected(false)
            included.performClick(nil)
            try await verifySelected(true)
            protectedReference = true
            references.performClick(nil)
            returnButton.performClick(nil)
        }
        if baseline {
            let link = (reader.string as NSString).range(of: "追问出处")
            try check(pane.textView(reader, clickedOnLink: "texeed-origin", at: link.location), "baseline source navigation")
        }
        try await until("return to source") { controller.currentConversationID == "source" && composer.string == "source-original-draft" }
        if !baseline {
            try check(window.firstResponder === window, "source return did not focus the workspace")
            let range = (reader.string as NSString).range(of: mark)
            // KUMA centers the forward insertion rect. The first glyph's
            // baseline is 18.45 DIP below that edge, not at the line midpoint.
            let line = try sourceFrame(range, line: true)
            let manager = try need(reader.layoutManager, "source layout")
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let baselineY = line[1] + manager.location(forGlyphAt: glyph).y
            let visible = box(clip)
            let delta = baselineY - (visible[1]+visible[3]/2)
            try check(abs(delta - 18.45) < 1, "source baseline relative to center: \(delta)")
        }
        try await select("text-branch") { reader.string.contains(mark) && composer.string == "branch-text-retained" }
        if !baseline {
            try check(find("TeXeed.AI.DraftOrigin.Return") != nil, "reopened branch no longer offers return")
        }
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        await controller.finishCleanup()
        return ["wideEmpty": before, "narrowEmpty": narrow, "sourceHeader": header, "sourceCaption": caption,
                "sourceReturn": button, "sourceBody": body, "sourceLine": bodyLine, "protectedReference": protectedReference,
                "measurement": ["emptyLoadMs": emptyLoad, "resizeQueueMs": resizeMs, "emptyNetHeap": heapResize, "visibleControls": controls]]
    }

    static func until(_ title: String, _ test: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(6))
        while ContinuousClock.now < end {
            if test() { return }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw Failure(errorDescription: "Timed out: " + title)
    }
    static func need<T>(_ value: T?, _ text: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + text) }
        return value
    }
    static func check(_ passed: Bool, _ text: String) throws {
        if !passed { throw Failure(errorDescription: text) }
    }
    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    static func heap() -> Int {
        var result = malloc_statistics_t()
        malloc_zone_statistics(nil, &result)
        return Int(result.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let x = start.duration(to: .now).components
        return Double(x.seconds)*1000 + Double(x.attoseconds)/1e15
    }
}
