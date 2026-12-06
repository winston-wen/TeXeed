import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let longTeX: String
        let widths: [Int]
        let draft: String
    }
    struct Formula {
        let range: NSRange
        let group: AIFormulaGroup
        let attachment: NSTextAttachment
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let config = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
                let result = try await run(root: CommandLine.arguments[1], fixture: config)
                let bytes = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                print(String(decoding: bytes, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(root: String, fixture: Fixture) async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--baseline")
        let measure = CommandLine.arguments.contains("--measure")
        let window = ProbeWindow(contentRect: NSRect(x: -4100, y: 42, width: CGFloat(fixture.widths[0]), height: 740),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: window.contentLayoutRect)
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let parentID = "formula-width"
        controller.show(root: root, selecting: parentID)
        defer { controller.close(); window.close() }

        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing real reading view")
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "Missing real branch composer")
        let outer = try require(reader.enclosingScrollView, "Missing outer reader scroll view")
        let storage = try require(reader.textStorage, "Missing reading storage")
        let layout = try require(reader.layoutManager, "Missing reading layout")
        let container = try require(reader.textContainer, "Missing reading container")
        let quote = "$$" + fixture.longTeX + "$$"
        let childDraft = "这条长公式的首轮草稿"
        func sourceButton() -> NSButton? {
            views(pane).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        func draftOriginVisible() -> Bool { sourceButton() != nil || reader.string.contains("追问出处") }

        func formula() -> Formula? {
            var item: Formula?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard let group = value as? AIFormulaGroup, group.source == quote,
                      let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment
                else { return }
                item = .init(range: range, group: group, attachment: attachment)
                stop.pointee = true
            }
            return item
        }
        func glyphs(_ range: NSRange) -> NSRange { layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil) }
        func rect(_ range: NSRange) -> NSRect {
            let origin = reader.textContainerOrigin
            return layout.boundingRect(forGlyphRange: glyphs(range), in: container).offsetBy(dx: origin.x, dy: origin.y)
        }
        func inners() -> [NSScrollView] {
            views(reader).compactMap { $0 as? NSScrollView }.filter {
                $0.accessibilityIdentifier() == "TeXeed.AIReadingDisplayFormula" && !$0.visibleRect.isEmpty
            }
        }
        func wheel(_ point: NSPoint, dx: Int32) throws {
            let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                            wheel1: 0, wheel2: dx, wheel3: 0), "Missing Quartz horizontal event")
            let screen = window.convertPoint(toScreen: reader.convert(point, to: nil))
            event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
            reader.scrollWheel(with: try require(NSEvent(cgEvent: event), "Missing native scroll event"))
        }
        func model() async throws -> AINotebook {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            return try await Bridge.required(request)
        }

        let parentFormula = try await until("parent anchor available") { formula() }
        reader.scrollRangeToVisible(parentFormula.range)
        _ = try await until("actual painted parent formula") { formula().flatMap { $0.group.isResolved ? $0 : nil } }
        let actual = rect(parentFormula.range)
        let click = reader.convert(NSPoint(x: actual.midX, y: actual.midY), to: nil)
        let mouse = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: click, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1), "Missing parent formula pointer")
        let menu = try require(reader.menu(for: mouse), "Missing parent formula context menu")
        let branch = try require(menu.item(withTitle: "开辟新会话"), "Missing branch command")
        try check(branch.isEnabled, "Branch command was disabled")
        menu.performActionForItem(at: menu.index(of: branch))
        let child = try await until("first unsent branch saved") {
            try await model().conversations.first { $0.parentConversationId == parentID && $0.turns.isEmpty && $0.id != "sent-empty-origin" }
        }
        try check(child.branchAnchor?.quote == quote && child.references.contains { $0.protected && $0.answerAnchor?.quote == quote },
                  "The branch source snapshot or protected entry changed")
        _ = try await until("actual child preview") {
            controller.currentConversationID == child.id && draftOriginVisible() ? formula().flatMap {
                $0.group.isResolved ? $0 : nil
            } : nil
        }
        try check(window.makeFirstResponder(composer), "Could not enter the branch first draft")
        composer.insertText(childDraft, replacementRange: composer.selectedRange())
        _ = try await until("branch first draft saved before resize") {
            try await model().conversations.first { $0.id == child.id && $0.draft == childDraft }
        }

        var geometries: [[String: Any]] = []
        for width in fixture.widths {
            let start = DispatchTime.now().uptimeNanoseconds
            window.setContentSize(NSSize(width: CGFloat(width), height: pane.bounds.height))
            pane.frame.size = window.contentLayoutRect.size
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            let source = try require(formula(), "No full formula in the first draft after resize")
            let label = (reader.string as NSString).range(of: "(19)")
            try check(label.location != NSNotFound, "Original formula number unavailable in the branch")
            let formulaRect = rect(source.range)
            let labelRect = rect(label)
            let clipY = outer.contentView.bounds.minY
            let inner = inners().first
            let beforeX = inner?.contentView.bounds.minX ?? 0
            let heapBefore = heap()
            let eventStart = DispatchTime.now().uptimeNanoseconds
            let displayed = formulaRect.intersection(reader.visibleRect)
            try wheel(NSPoint(x: displayed.midX, y: displayed.midY), dx: -150)
            let sent = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(28))
            let afterX = inner?.contentView.bounds.minX ?? 0
            let sameLine = abs(layout.lineFragmentRect(forGlyphAt: glyphs(source.range).location, effectiveRange: nil).minY -
                               layout.lineFragmentRect(forGlyphAt: glyphs(label).location, effectiveRange: nil).minY) < 0.25
            if baseline {
                try check(inner == nil && max(formulaRect.width, source.attachment.bounds.width) > CGFloat(width),
                          "Baseline no longer clips the long branch source")
            } else {
                try check(inner != nil && afterX > beforeX + 80 && sameLine, "The unsent formula did not scroll on its own at \(width) points")
                try check(rect(label) == labelRect && outer.contentView.bounds.minY == clipY,
                          "Horizontal branch-source scrolling moved the original number or outer reading")
            }
            try check(composer.string == childDraft && window.firstResponder === composer, "Branch draft or focus changed while resizing")
            geometries.append(["width": width, "naturalWidth": source.attachment.bounds.width,
                               "viewport": inner?.contentSize.width ?? 0, "beforeX": beforeX, "afterX": afterX,
                               "labelX": labelRect.minX, "labelSameLine": sameLine, "outerY": clipY,
                               "resizeAndScrollMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                               "wheelMs": Double(sent - eventStart) / 1e6, "wheelNetLiveBytes": heap() - heapBefore,
                               "visibleControls": views(pane).filter { ($0 is NSControl || $0 is NSTextView) &&
                                   !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count])
        }
        var result: [String: Any] = ["geometry": geometries]
        if measure { return result }
        if let sourceButton = sourceButton() { sourceButton.performClick(nil) }
        else {
            let origin = (reader.string as NSString).range(of: "追问出处")
            try check(pane.textView(reader, clickedOnLink: "texeed-origin", at: origin.location), "Source link did not dispatch")
        }
        _ = try await until("returned to actual full formula selection") {
            guard controller.currentConversationID == parentID, let source = formula() else { return nil as Bool? }
            return reader.selectedRange() == source.range && composer.string == fixture.draft ? true : nil
        }
        let reopened = try await model()
        controller.show(root: root, selecting: child.id, snapshot: reopened)
        _ = try await until("reopened first draft and its source") {
            controller.currentConversationID == child.id && composer.string == childDraft && draftOriginVisible() ? true : nil
        }
        if !baseline { _ = try await until("reopened formula viewport is usable") { inners().first } }
        let persisted = try require(try await model().conversations.first { $0.id == child.id }, "Lost branch after returning")
        try check(persisted.branchAnchor == child.branchAnchor && persisted.turns.isEmpty && persisted.draft == childDraft,
                  "Viewing the source changed the stored branch identity or first draft")
        controller.show(root: root, selecting: "sent-empty-origin", snapshot: try await model())
        _ = try await until("legacy sent branch display") {
            controller.currentConversationID == "sent-empty-origin" && composer.string == "旧草稿" ? formula().flatMap {
                $0.group.isResolved ? $0 : nil
            } : nil
        }
        try check(inners().isEmpty, "A branch with LastSentAt acquired an unsent source viewport")
        try check(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  "The offscreen test became frontmost")
        result["persisted"] = ["source": child.branchAnchor?.previewNumber ?? "", "draft": persisted.draft,
                               "reopened": true, "exactParentSelection": true, "legacySentPreviewUnaffected": true]
        return result
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func heap() -> Int {
        var data = malloc_statistics_t()
        malloc_zone_statistics(nil, &data)
        return data.size_in_use
    }

    private static func until<T>(_ label: String, _ ready: () async throws -> T?) async throws -> T {
        for _ in 0..<180 {
            if let value = try await ready() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: "Timed out: " + label)
    }
}
