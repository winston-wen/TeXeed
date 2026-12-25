import AppKit
import CoreText
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let shortTeX: String
        let longTeX: String
        let widths: [Int]
        let draft: String
    }
    struct Formula {
        let range: NSRange
        let glyph: NSRect
        let line: NSRect
        let attachment: NSTextAttachment
        let group: AIFormulaGroup
    }

    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let config = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
                let result = try await run(root: CommandLine.arguments[1], fixture: config)
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]), as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(root: String, fixture: Fixture) async throws -> [String: Any] {
        let before = CommandLine.arguments.contains("--baseline")
        let numberSize: CGFloat = before || CommandLine.arguments.contains("--baseline-number-font") ? 18 : 13
        let measuring = CommandLine.arguments.contains("--measure")
        let compareReturn = CommandLine.arguments.contains("--compare-return")
        let previousReturn = CommandLine.arguments.contains("--previous-return")
        let pid = ProcessInfo.processInfo.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4100, y: 42, width: CGFloat(fixture.widths[0]), height: 740),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: try require(window.contentView, "Missing host").bounds)
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "formula-width")
        defer { controller.close(); window.close() }
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let composer = try require(views(pane).compactMap { $0 as? AIComposer }.first, "Missing composer")
        let scroll = try require(reader.enclosingScrollView, "Missing reading scroll view")
        let storage = try require(reader.textStorage, "Missing reading storage")
        let layout = try require(reader.layoutManager, "Missing layout manager")
        let container = try require(reader.textContainer, "Missing text container")

        func glyphs(_ range: NSRange) -> NSRange {
            layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        }
        func bounds(_ range: NSRange) -> NSRect {
            let origin = reader.textContainerOrigin
            return layout.boundingRect(forGlyphRange: glyphs(range), in: container).offsetBy(dx: origin.x, dy: origin.y)
        }
        func line(_ range: NSRange) -> NSRect {
            layout.lineFragmentRect(forGlyphAt: glyphs(range).location, effectiveRange: nil)
        }
        func formula(_ label: String) -> Formula? {
            var formula: Formula?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let group = value as? AIFormulaGroup, group.source.contains("\\label{\(label)}"),
                   let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment {
                    formula = .init(range: range, glyph: bounds(range), line: line(range), attachment: attachment, group: group)
                    stop.pointee = true
                }
            }
            return formula
        }
        func number(_ group: AIFormulaGroup) throws -> NSRange {
            var number: NSRange?
            storage.enumerateAttribute(NSAttributedString.Key("TeXeed.AIDisplayFormulaNumber"), in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if value as? AIFormulaGroup === group {
                    number = range
                    stop.pointee = true
                }
            }
            return try require(number, "Missing formula number")
        }
        func formulaMenu(_ label: NSRange) throws -> NSMenu? {
            let rect = bounds(label)
            let point = reader.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing relative pointer event")
            if before { return reader.menu(for: event) }
            let root = try require(window.contentView, "Missing window content view")
            let hitPoint = root.superview?.convert(point, from: nil) ?? point
            let hit = root.hitTest(hitPoint)
            try check(hit === reader, "The current formula number hit \(String(describing: hit)) at \(point), expected reader")
            return hit?.menu(for: event)
        }
        func formulaContext(_ label: NSRange) throws -> [String] {
            try formulaMenu(label)?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        }
        func scrollNear(_ range: NSRange) {
            let clip = scroll.contentView
            var rect = clip.bounds
            rect.origin.y = max(0, bounds(range).minY - 24)
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            scroll.reflectScrolledClipView(clip)
        }

        try await until("saved answer and draft") {
            composer.string == fixture.draft && reader.string.contains("回到公式")
        }
        pane.layoutSubtreeIfNeeded()
        reader.onReadingPointerPress?()
        let short = try require(formula("energy"), "Missing short formula")
        let shortNumber = try number(short.group)
        scrollNear(short.range)
        try await until("short math artwork") {
            guard let formula = formula("energy") else { return false }
            return formula.group.isResolved && formula.attachment.bounds.height != 19
        }
        let original = try require(formula("energy"), "Missing installed short formula")
        try check(window.makeFirstResponder(reader), "Could not focus the reading selection")
        let labels = ["批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落",
                      "整理这一段", "请 AI 改这一轮", "编辑历史"]
        if CommandLine.arguments.contains("--wide") {
            let first = try require(formula("wide-display"), "Missing wide formula")
            scrollNear(first.range)
            try await until("wide TeX asset") { formula("wide-display")?.group.isResolved == true }
            func scrollers() -> [NSScrollView] {
                views(reader).compactMap { $0 as? NSScrollView }.filter {
                    $0.accessibilityIdentifier() == "TeXeed.AIReadingDisplayFormula" && !$0.visibleRect.isEmpty
                }
            }
            func scrollEvent(_ point: NSPoint, horizontal: Int32, vertical: Int32, phase: Int64 = 0,
                             momentum: Int64 = 0) throws -> NSEvent {
                let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                                wheel1: vertical, wheel2: horizontal, wheel3: 0), "Missing actual Quartz wheel")
                let screen = window.convertPoint(toScreen: reader.convert(point, to: nil))
                event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                return try require(NSEvent(cgEvent: event), "Missing AppKit wheel")
            }
            func hit(_ point: NSPoint) -> NSView? {
                let local = reader.convert(point, to: nil)
                return pane.hitTest(pane.superview?.convert(local, from: nil) ?? local)
            }
            func center(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }
            var wide: [[String: Any]] = []
            for width in fixture.widths {
                window.setContentSize(NSSize(width: CGFloat(width), height: pane.bounds.height))
                pane.frame.size = window.contentLayoutRect.size
                pane.layoutSubtreeIfNeeded()
                let formula = try require(formula("wide-display"), "Missing wide attachment after resize")
                scrollNear(formula.range)
                let tag = try number(formula.group)
                if !before {
                    try await until("fitted formula viewport", interval: .milliseconds(4)) {
                        reader.visibleRect.width == CGFloat(width) - 22 && scrollers().count == 1 &&
                        abs(reader.visibleRect.maxX - bounds(tag).maxX - 65) < 1
                    }
                }
                let inner = scrollers().first
                let sameLine = abs(line(tag).minY - line(formula.range).minY) < 0.25
                let captionBaseline = layout.location(forGlyphAt: glyphs(tag).location).y
                let captionTarget = (line(formula.range).height - 14.95) / 2 + 11.86
                let artwork = formula.attachment.bounds.size
                let rightGap = reader.visibleRect.maxX - bounds(tag).maxX
                let proseRange = (reader.string as NSString).range(of: "末尾。")
                let y = bounds(proseRange).minY - reader.visibleRect.minY
                let origin = scroll.contentView.bounds.origin
                let labelBox = bounds(tag)
                let paneLabelRight = reader.convert(NSPoint(x: labelBox.maxX, y: 0), to: pane).x
                let paneFormulaLeft = reader.convert(NSPoint(x: bounds(formula.range).minX, y: 0), to: pane).x
                let initialX = inner?.contentView.bounds.minX ?? 0
                let pointer = center(bounds(formula.range))
                let event = try scrollEvent(pointer, horizontal: -150, vertical: 0)
                let beforeHeap = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                reader.scrollWheel(with: event)
                let dispatch = DispatchTime.now().uptimeNanoseconds
                if !before {
                    try await until("horizontal wheel moved only the formula", interval: .milliseconds(4)) {
                        (inner?.contentView.bounds.minX ?? 0) > initialX + 50
                    }
                }
                try await Task.sleep(for: .milliseconds(30))
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                let heapChange = heap() - beforeHeap
                let x = inner?.contentView.bounds.minX ?? 0
                let controls = views(pane).filter {
                    ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count
                if !before {
                    try check(sameLine && abs(rightGap - 65) < 1 && x > initialX, "Wide formula lost its independent viewport or right tag")
                    try check(abs(paneLabelRight - (CGFloat(width) - 79)) < 1 && abs(paneFormulaLeft - 128) < 1,
                              "Formula or number missed its pane guide: \(paneFormulaLeft), \(paneLabelRight)")
                    try check(abs(captionBaseline - captionTarget) < 0.2,
                              "Wide formula caption missed the row center: \(captionBaseline) versus \(captionTarget)")
                    try check(scroll.contentView.bounds.origin == origin && bounds(tag) == labelBox &&
                              abs(bounds(proseRange).minY - reader.visibleRect.minY - y) < 0.25,
                              "Horizontal formula movement moved the reader, label or nearby prose")
                    for range in [formula.range, tag] {
                        let target = hit(center(bounds(range)))
                        let menu = try formulaContext(range)
                        try check(target === reader && menu == labels && reader.selectedRange() == formula.range &&
                                  reader.formattedSelectionForClipboard()?.components(separatedBy: fixture.longTeX).count == 2,
                                  "The scrolling formula or stationary number lost whole-formula copy")
                    }
                }
                wide.append(["width": width, "sameLine": sameLine, "rightGap": rightGap,
                             "artworkWidth": artwork.width, "artworkHeight": artwork.height,
                             "viewportWidth": inner?.contentSize.width ?? 0, "beforeX": initialX, "afterX": x,
                             "labelX": labelBox.minX, "paneFormulaLeft": paneFormulaLeft, "paneLabelRight": paneLabelRight,
                             "captionBaseline": captionBaseline, "captionTarget": captionTarget,
                             "outerY": origin.y,
                             "dispatchMs": Double(dispatch - start) / 1e6, "withWaitMs": elapsed,
                             "netLiveBytes": heapChange, "visibleControls": controls])
            }
            if before {
                try check(scrollers().isEmpty && wide.allSatisfy { $0["sameLine"] as? Bool == false }, "Baseline long overflow mismatch did not reproduce")
            }
            if measuring && !compareReturn || before { return ["wide": wide] }
            let current = try require(formula("wide-display"), "Missing wide formula after three sizes")
            let inner = try require(scrollers().first, "Missing independent formula scroller")
            let scroller = try require(inner.horizontalScroller, "Missing native horizontal scrollbar")
            let scrollBarPoint = scroller.convert(center(scroller.bounds), to: reader)
            try check(hit(scrollBarPoint) === scroller, "Native scrollbar did not own its actual mouse region")
            let pointer = center(bounds(current.range))
            let resting = scroll.contentView.bounds.origin
            let startX = inner.contentView.bounds.minX
            var outerStarts = 0
            let observer = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification,
                                                                  object: scroll, queue: nil) { _ in
                MainActor.assumeIsolated { outerStarts += 1 }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            reader.scrollWheel(with: try scrollEvent(pointer, horizontal: 0, vertical: 0, phase: 1))
            reader.scrollWheel(with: try scrollEvent(pointer, horizontal: -85, vertical: 0, phase: 2))
            reader.scrollWheel(with: try scrollEvent(pointer, horizontal: 0, vertical: 0, phase: 4))
            try check(outerStarts == 0 && scroll.contentView.bounds.origin == resting && inner.contentView.bounds.minX > startX + 50,
                      "The horizontal gesture or its zero-delta endpoints leaked to the outer reader")
            inner.scrollWheel(with: try scrollEvent(scrollBarPoint, horizontal: -80, vertical: 0, phase: 1))
            let afterHorizontal = inner.contentView.bounds.minX
            inner.scrollWheel(with: try scrollEvent(scrollBarPoint, horizontal: 1, vertical: 32, phase: 2))
            let afterDiagonalY = scroll.contentView.bounds.minY
            try check(abs(resting.y - afterDiagonalY - 32) < 0.5, "The formula scrollbar did not immediately forward 32 vertical points")
            inner.scrollWheel(with: try scrollEvent(scrollBarPoint, horizontal: 0, vertical: 0, phase: 4))
            try await Task.sleep(for: .milliseconds(18))
            inner.scrollWheel(with: try scrollEvent(scrollBarPoint, horizontal: 0, vertical: 24, momentum: 1))
            try await Task.sleep(for: .milliseconds(18))
            let momentum = try scrollEvent(scrollBarPoint, horizontal: 0, vertical: 30, momentum: 2)
            inner.scrollWheel(with: momentum)
            try await Task.sleep(for: .milliseconds(68))
            let afterMomentumY = scroll.contentView.bounds.minY
            // The same momentum delta is accepted whether hit-testing the inner rail or the reader.
            scroll.scrollWheel(with: momentum)
            try await Task.sleep(for: .milliseconds(68))
            let directMomentumY = scroll.contentView.bounds.minY
            #if !AI_DISPLAY_FORMULA_BASELINE
            let formulaScroll = try require(inner as? AIReadingFormulaScrollView, "Wrong native overflow scroll view")
            try check(!formulaScroll.scrollFormula(with: momentum), "The inner control claimed a vertical momentum event")
            #endif
            inner.scrollWheel(with: try scrollEvent(scrollBarPoint, horizontal: 0, vertical: 0, momentum: 3))
            try check(inner.contentView.bounds.minX == afterHorizontal &&
                      abs(afterDiagonalY - afterMomentumY - 54) < 0.5 &&
                      abs(afterMomentumY - directMomentumY - 30) < 0.5,
                      "The formula scrollbar swallowed the vertical part of a mixed gesture or its momentum")
            scrollNear(current.range)
            func captureInk() throws -> Data {
                let clip = inner.contentView
                let bitmap = try require(clip.bitmapImageRepForCachingDisplay(in: clip.bounds), "Could not capture real formula ink")
                clip.cacheDisplay(in: clip.bounds, to: bitmap)
                return try require(bitmap.representation(using: .png, properties: [:]), "Could not encode formula ink")
            }
            let middleInk = try captureInk()
            reader.scrollWheel(with: try scrollEvent(pointer, horizontal: -9000, vertical: 0))
            let document = try require(inner.documentView, "Missing formula canvas")
            try check(abs(inner.contentView.bounds.maxX - document.bounds.maxX) < 1.5, "The whole TeX canvas could not reach the right edge")
            let endpoint = inner.contentView.bounds.minX
            let endInk = try captureInk()
            try check(middleInk != endInk, "The viewport offsets changed without drawing different TeX ink")
            try middleInk.write(to: URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("formula-middle.png"))
            try endInk.write(to: URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("formula-end.png"))
            try check(try formulaContext(current.range) == labels && reader.formattedSelectionForClipboard()?.contains(fixture.longTeX) == true,
                      "The ink at the right end did not select the same formula")
            let content = reader.string as NSString
            let leading = content.range(of: "下面读段 19。")
            let following = content.range(of: "末尾。")
            try check(leading.location != NSNotFound && following.location != NSNotFound, "Missing adjacent drag phrases")
            let fromPoint = center(bounds(NSRange(location: leading.location + 2, length: 1)))
            let toPoint = center(bounds(NSRange(location: following.location + 2, length: 1)))
            func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: reader.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1), "Missing native drag event")
            }
            try check(hit(fromPoint) === reader && hit(toPoint) === reader, "Actual native text was outside the drag viewport")
            NSApp.postEvent(try mouse(.leftMouseDragged, at: toPoint), atStart: false)
            NSApp.postEvent(try mouse(.leftMouseUp, at: toPoint), atStart: false)
            reader.mouseDown(with: try mouse(.leftMouseDown, at: fromPoint))
            try check(NSIntersectionRange(reader.selectedRange(), current.range) == current.range && reader.selectedRange().length > current.range.length &&
                      reader.formattedSelectionForClipboard()?.components(separatedBy: fixture.longTeX).count == 2,
                      "Dragging across the rendered formula broke its one complete TeX range")
            scrollNear(original.range)
            try await until("wide scrollbar removed from the viewport") { scrollers().isEmpty }
            scrollNear(current.range)
            try await until("same visible formula restored at its horizontal position") {
                scrollers().first.map { abs($0.contentView.bounds.minX - endpoint) < 1.5 } == true
            }
            var request = BridgeRequest("aiNotebook")
            request.root = root
            func notebook() async throws -> AINotebook { try await Bridge.required(request) }
            func parent() async throws -> AIConversation? { try await notebook().conversations.first { $0.id == "formula-width" } }
            func invoke(_ title: String, at range: NSRange) throws {
                let menu = try require(formulaMenu(range), "Missing wide formula menu")
                let item = try require(menu.item(withTitle: title), "Missing wider formula action \(title)")
                try check(item.isEnabled, "Disabled wider formula action \(title)")
                menu.performActionForItem(at: menu.index(of: item))
            }
            let selected = try require(formula("wide-display"), "Missing scrolled formula for annotation")
            let quote = "$$" + fixture.longTeX + "$$"
            try invoke("批注到当前会话", at: selected.range)
            let popup = try await untilValue("annotation editor") {
                window.childWindows?.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationPopup"
                }?.contentView
            }
            let comment = try require(views(popup).compactMap { $0 as? NSScrollView }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationTextScroll"
            }?.documentView as? NSTextView, "Missing real annotation input")
            comment.insertText("长行间公式批注", replacementRange: comment.selectedRange())
            try require(views(popup).compactMap { $0 as? NSButton }.first { $0.title == "✓ 完成" }, "Missing annotation save").performClick(nil)
            _ = try await untilValue("saved full formula annotation") {
                try await parent()?.references.first { $0.text == "长行间公式批注" && $0.answerAnchor?.quote == quote && $0.answerAnchor?.previewKind == "formula" }
            }
            let afterAnnotation = try require(formula("wide-display"), "Missing source after annotation save")
            try invoke("开辟新会话", at: try number(afterAnnotation.group))
            let child = try await untilValue("persisted branch") { try await notebook().conversations.first { $0.parentConversationId == "formula-width" } }
            try check(child.branchAnchor?.quote == quote && child.references.contains { $0.protected && $0.answerAnchor?.quote == quote },
                      "New conversation lost its full immutable formula source")
            let returnButton = try await untilValue("branch return link") {
                views(pane).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
                }
            }
            let returnHeap = heap(), returnStart = DispatchTime.now().uptimeNanoseconds
            returnButton.performClick(nil)
            let returnDispatch = Double(DispatchTime.now().uptimeNanoseconds - returnStart) / 1e6
            var returned: [String: Any] = [:]
            func measureReturn() -> Bool {
                guard let recaptured = formula("wide-display"), let tag = try? number(recaptured.group) else { return false }
                let rectangle = reader.firstRect(forCharacterRange: recaptured.range, actualRange: nil)
                guard !rectangle.isEmpty else { return false }
                let top = reader.convert(window.convertFromScreen(rectangle), from: nil).minY
                let expected = max(0, min(top - scroll.contentSize.height / 2, reader.bounds.height - scroll.contentSize.height))
                returned = ["selectionLength": reader.selectedRange().length, "windowFocus": window.firstResponder === window,
                            "scrollY": scroll.documentVisibleRect.minY, "targetY": expected,
                            "independentScroller": scrollers().count == 1, "numberOnLine": abs(line(recaptured.range).minY - line(tag).minY) < 0.25,
                            "tagRight": bounds(tag).maxX, "formulaViewportWidth": scrollers().first?.contentSize.width ?? 0]
                return composer.string == fixture.draft && recaptured.group.isResolved && scrollers().count == 1
            }
            try await until("returning to the formula's original conversation") { measureReturn() }
            try await Task.sleep(for: .milliseconds(150))
            let returnSettled = Double(DispatchTime.now().uptimeNanoseconds - returnStart) / 1e6
            let returnAllocated = heap() - returnHeap
            try check(measureReturn(), "Formula return did not settle at its source")
            returned["dispatchMs"] = returnDispatch
            returned["settledMs"] = returnSettled
            returned["netLiveBytes"] = returnAllocated
            returned["visibleControls"] = views(pane).filter {
                ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }.count
            try check(returned["selectionLength"] as? Int == 0 && returned["windowFocus"] as? Bool == true &&
                      returned["numberOnLine"] as? Bool == !previousReturn &&
                      abs((returned["scrollY"] as? CGFloat ?? -.infinity) - (returned["targetY"] as? CGFloat ?? .infinity)) <= 1,
                      "Formula viewport or window focus after return: \(returned)")
            let source = try require(try await parent(), "Missing reopened original conversation")
            try check(source.draft == fixture.draft && source.turns.first?.answer.contains(quote) == true,
                      "Changing the reading projection modified durable draft or content")
            try check(NSWorkspace.shared.frontmostApplication?.processIdentifier != pid, "Wide probe became frontmost")
            return ["wide": wide, "return": returned, "gesture": ["outerY": resting.y, "verticalY": afterDiagonalY, "momentumY": afterMomentumY,
                    "directMomentumY": directMomentumY, "maximumX": endpoint],
                    "actions": ["saved full annotation", "branched from number", "returned to formula with window focus"]]
        }
        var readings: [[String: Any]] = []
        let viewportAnchor = (reader.string as NSString).range(of: "后述。")
        let reference = (reader.string as NSString).range(of: "回到公式")
        try check(viewportAnchor.location != NSNotFound && reference.location != NSNotFound, "Missing fixture prose")
        var liveReference: (String, Int)?
        let refExtent = (reader.string as NSString).paragraphRange(for: reference)
        storage.enumerateAttribute(.link, in: refExtent) { value, range, _ in
            if let value = value as? String { liveReference = (value, range.location) }
        }
        let link = try require(liveReference, "Missing numbered formula reference")
        let inlineFont = try require(storage.attribute(.font, at: link.1, effectiveRange: nil) as? NSFont,
                                     "No inline reference font")
        try check(inlineFont.pointSize == 18, "The inline formula reference no longer uses the body size")
        var frontOwnApp = false
        for (index, width) in fixture.widths.enumerated() {
            var resize: [String: Any] = [:]
            if index > 0 {
                let selected = reader.selectedRange()
                let beforeHeap = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                window.setContentSize(NSSize(width: CGFloat(width), height: pane.bounds.height))
                pane.frame.size = window.contentLayoutRect.size
                pane.layoutSubtreeIfNeeded()
                layout.ensureLayout(for: container)
                let dispatch = DispatchTime.now().uptimeNanoseconds
                if measuring {
                    var previous: [CGFloat]?
                    try await until("settled formula and viewport", interval: .milliseconds(4)) {
                        let label = bounds(shortNumber)
                        let state = [reader.visibleRect.width, reader.visibleRect.minY, label.minY, label.maxX]
                        defer { previous = state }
                        return previous == state && state[0] == CGFloat(width) - (before ? 0 : 44) &&
                            (before || abs(state[0] - state[3] - 65) < 1)
                    }
                } else {
                    try await Task.sleep(for: .milliseconds(130))
                }
                resize = ["dispatchMs": Double(dispatch - start) / 1e6,
                          "settledMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6,
                          "netLiveBytes": heap() - beforeHeap,
                          "visibleControls": views(pane).filter {
                    ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count]
                if !before {
                    try check(reader.selectedRange() == selected && window.firstResponder === reader,
                              "Resize changed the actual reading selection or focus")
                }
            }
            frontOwnApp = frontOwnApp || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            let rendered = try require(formula("energy"), "Missing formula after resize")
            let numberBounds = bounds(shortNumber)
            let numberFont = try require(storage.attribute(.font, at: shortNumber.location, effectiveRange: nil) as? NSFont,
                                         "No visible formula number font")
            try check(numberFont.pointSize == numberSize && numberFont.familyName == "Times New Roman",
                      "Wrong visible formula number font: \(numberFont)")
            let metrics = glyphMetrics(storage.attributedSubstring(from: shortNumber))
            let sameLine = abs(line(shortNumber).minY - rendered.line.minY) < 0.25
            let rightGap = reader.visibleRect.maxX - numberBounds.maxX
            let screenAnchor = bounds(viewportAnchor).minY - reader.visibleRect.minY
            if !measuring { reader.setSelectedRange(viewportAnchor) }
            let menu = try formulaContext(shortNumber)
            try check(menu == labels && reader.selectedRange() == rendered.range &&
                      reader.formattedSelectionForClipboard()?.contains(fixture.shortTeX) == true,
                      "Number context selected \(reader.selectedRange()), expected \(rendered.range), menu \(menu)")
            try check(composer.string == fixture.draft, "Resizing replaced the saved draft")
            if !before {
                try check(rendered.attachment === original.attachment && rendered.group === original.group,
                          "Resizing rebuilt the reader's formula")
                try check(sameLine && abs(rightGap - 65) < 1, "Visible number did not stay on the right of its original formula")
            }
            let row: [String: Any] = ["width": width, "readerWidth": reader.visibleRect.width,
                                     "formulaX": rendered.glyph.minX, "formulaLineY": rendered.line.minY,
                                     "numberX": numberBounds.minX, "numberRightGap": rightGap, "numberLineY": line(shortNumber).minY,
                                     "sameLine": sameLine, "fontName": numberFont.fontName, "fontSize": numberFont.pointSize,
                                     "anchorScreenY": screenAnchor, "clipTop": reader.visibleRect.minY,
                                     "anchorGlyphY": bounds(viewportAnchor).minY,
                                     "selectedTeX": reader.formattedSelectionForClipboard() ?? "", "link": link.0, "resize": resize]
            readings.append(row.merging(metrics) { _, current in current })
        }
        guard !frontOwnApp else { throw Failure(errorDescription: "The probe became frontmost") }
        if before {
            try check(readings[1]["sameLine"] as? Bool == false, "The historical shrinking problem did not reproduce")
        } else {
            let ys = readings.compactMap { $0["anchorScreenY"] as? CGFloat }
            try check(ys.count == fixture.widths.count && ys.allSatisfy { abs($0 - ys[0]) <= 1 },
                      "Short number resize shifted visible following prose: \(ys)")
        }

        scrollNear(reference)
        let previewStart = DispatchTime.now().uptimeNanoseconds
        let previewHeap = heap()
        try check(pane.textView(reader, clickedOnLink: link.0, at: link.1), "Formula reference did not dispatch")
        #if AI_DISPLAY_FORMULA_BASELINE
        let popup = try require(Mirror(reflecting: pane).descendant("equationPopover") as? NSPopover, "Missing historical formula preview")
        let surface = try require(popup.contentViewController?.view, "Missing historical preview content")
        #else
        let popup = try require(Mirror(reflecting: pane).descendant("equationPreview") as? AIEquationPreview, "Missing formula preview")
        let surface = try require(popup.contentView, "Missing live preview content")
        #endif
        let caption = try require(views(surface).compactMap { $0 as? NSTextField }.first { $0.stringValue == "(6)" },
                                  "Reference preview lacked the original formula caption")
        let previewFont = try require(caption.font, "Missing preview font")
        let previewMetrics = glyphMetrics(caption.attributedStringValue)
        try check(previewFont.pointSize == numberSize && previewFont.familyName == "Times New Roman" &&
                  previewMetrics.allSatisfy { name, value in abs((readings[0][name] as? CGFloat ?? -.infinity) - value) < 0.01 },
                  "The reference preview caption and reading number have different actual glyphs")
        surface.layoutSubtreeIfNeeded()
        let previewElapsed = Double(DispatchTime.now().uptimeNanoseconds - previewStart) / 1e6
        let previewControls = views(surface).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        let preview: [String: Any] = ["font": previewFont.fontName, "size": previewFont.pointSize,
                                      "dispatchMs": previewElapsed, "visibleControls": previewControls]
        let inline: [String: Any] = ["font": inlineFont.fontName, "size": inlineFont.pointSize]
        if measuring {
            try await Task.sleep(for: .milliseconds(80))
            let stable = ["netLiveBytes": heap() - previewHeap]
            return ["short": readings, "preview": preview.merging(previewMetrics) { _, current in current }
                .merging(stable) { _, current in current }, "inlineReference": inline]
        }
        popup.close()

        let initialLong = try require(formula("wide-display"), "Missing long formula")
        scrollNear(initialLong.range)
        try await until("long math artwork") {
            guard let formula = formula("wide-display") else { return false }
            return formula.group.isResolved && formula.attachment.bounds.height != 19
        }
        let long = try require(formula("wide-display"), "Missing rendered long formula")
        let longNumber = try number(long.group)
        let formulaScrolls = views(pane).compactMap { $0 as? NSScrollView }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.hasHorizontalScroller && $0.documentView != nil && !$0.visibleRect.isEmpty
        }
        try check(long.attachment.bounds.width > reader.visibleRect.width, "Long formula did not genuinely overflow")
        return ["short": readings, "preview": preview.merging(previewMetrics) { _, current in current },
                "inlineReference": inline,
                "longBaseline": ["visibleWidth": reader.visibleRect.width,
                    "artworkWidth": long.attachment.bounds.width, "artworkHeight": long.attachment.bounds.height,
                    "sameLine": abs(long.line.minY - line(longNumber).minY) < 0.25,
                    "nestedHorizontalScrollers": formulaScrolls.count]]
    }

    private static func glyphMetrics(_ text: NSAttributedString) -> [String: CGFloat] {
        let line = CTLineCreateWithAttributedString(text)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return ["inkWidth": ink.width, "inkHeight": ink.height, "advance": CGFloat(advance),
                "typographicHeight": ascent + descent + leading]
    }

    private static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(errorDescription: message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    private static func until(_ label: String, interval: Duration = .milliseconds(25), _ ready: () -> Bool) async throws {
        for _ in 0..<190 {
            if ready() { return }
            try await Task.sleep(for: interval)
        }
        throw Failure(errorDescription: "Timed out: " + label)
    }

    private static func untilValue<T>(_ label: String, _ read: () async throws -> T?) async throws -> T {
        for _ in 0..<190 {
            if let value = try await read() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: "Timed out: " + label)
    }
}
