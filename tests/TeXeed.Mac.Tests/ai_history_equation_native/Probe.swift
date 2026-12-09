import AppKit
import CoreText
import Darwin

@main @MainActor
private enum Probe {
    #if !TEXEED_HISTORY_LEGACY_POPOVER
    private final class SurfaceWindow: TeXeedWindow {
        override var isKeyWindow: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
    #endif
    struct Failure: LocalizedError { let errorDescription: String? }
    struct Fixture: Decodable {
        let activeTurn: String
        let historicalCaption: String
        let liveCaption: String
        let single: String
        let multi: String
    }

    static func main() {
        let app = NSApplication.shared
        let visibleReader = ["--live-surface", "--qualified-draft", "--equation-focus"].contains {
            CommandLine.arguments.contains($0)
        }
        let policy: NSApplication.ActivationPolicy = visibleReader ? .accessory : .prohibited
        guard app.activationPolicy() == policy || app.setActivationPolicy(policy) else { exit(2) }
        Task {
            do {
                let report = try await run()
                let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1]
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        #if !TEXEED_HISTORY_LEGACY_POPOVER
        if args.contains("--live-surface") { return try await live(in: root, fixture: fixture) }
        if args.contains("--equation-focus") {
            return try await equationFocus(in: root, table: args.contains("--table"), observe: args.contains("--observe-equation-focus"))
        }
        if args.contains("--qualified-draft") { return try await qualifiedDraft(in: root, mouse: args.contains("--mouse"),
                                                                                 observe: args.contains("--observe-qualified-draft")) }
        #endif
        let historical = args.contains("--before")
        let numberSize: CGFloat = args.contains("--baseline-number-font") ? 18 : 13
        func load(_ version: String? = nil) async throws -> AIRevisionHistoryPage {
            var request = BridgeRequest("aiRevisionHistory")
            request.root = root
            request.conversationId = "root"
            request.turnId = fixture.activeTurn
            request.revisionHistoryVersion = version
            return try await Bridge.required(request)
        }
        let latest = try await load()
        #if TEXEED_HISTORY_LEGACY_INIT
        let dialog = AIRevisionHistoryDialog(page: latest, dark: true, load: { try await load($0) })
        #else
        let dialog = AIRevisionHistoryDialog(page: latest, projectRoot: root, dark: true, load: { try await load($0) })
        #endif
        defer { dialog.close() }
        let window = try require(NSApp.windows.first { $0.title.hasSuffix("轮 · 编辑历史") }, "Missing native history window")
        let body = try require(window.contentView, "Missing native history content")
        let chooser = try require(views(body).compactMap { $0 as? NSPopUpButton }.first, "Missing chooser")
        let pane = try require(views(body).compactMap { $0 as? AIWorkspaceView }.first, "Missing native history pane")
        let reader = try require(views(body).compactMap { $0 as? AIReadingTextView }.first, "Missing native historical reader")
        let scroll = try require(reader.enclosingScrollView, "Missing history viewport")
        #if TEXEED_HISTORY_LEGACY_POPOVER
        let popover = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPopover" }?.value as? NSPopover,
                                  "Missing product equation preview")
        func previewView() -> NSView? { popover.contentViewController?.view }
        #else
        let popup = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPreview" }?.value as? AIEquationPreview,
                                "Missing product equation preview")
        func previewView() -> NSView? { popup.contentView }
        #endif
        func select(_ index: Int) throws {
            chooser.selectItem(at: index)
            let action = try require(chooser.action, "Missing version action")
            try expect(NSApp.sendAction(action, to: chooser.target, from: chooser), "Version selection was not dispatched")
        }
        func activate(_ caption: String) throws -> Bool {
            let range = (reader.string as NSString).range(of: caption)
            try expect(range.location != NSNotFound, "Missing saved caption " + caption)
            guard let link = reader.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) else { return false }
            return pane.textView(reader, clickedOnLink: link, at: range.location)
        }
        func doubleClick(_ caption: String) throws {
            let range = (reader.string as NSString).range(of: caption)
            let frame = try rectangle(range, in: reader)
            let point = reader.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 2, pressure: 1), "Could not form process-local double click")
            }
            #if TEXEED_HISTORY_LEGACY_POPOVER
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            #endif
            reader.mouseDown(with: try event(.leftMouseDown))
            #if !TEXEED_HISTORY_LEGACY_POPOVER
            reader.mouseUp(with: try event(.leftMouseUp))
            #endif
        }
        func graphic() -> NSImageView? {
            previewView().map { views($0).compactMap { $0 as? NSImageView }.first } ?? nil
        }
        func label(_ title: String) -> NSTextField? {
            previewView().map { views($0).compactMap { $0 as? NSTextField }.first { $0.stringValue == title } } ?? nil
        }
        func numberMetrics(_ title: String) throws -> [String: Any] {
            let caption = try require(label(title), "Missing native historical formula number \(title)")
            let font = try require(caption.font, "Missing native historical formula number font")
            try expect(font.familyName == "Times New Roman" && font.pointSize == numberSize,
                       "Wrong historical formula number font: \(font)")
            let line = CTLineCreateWithAttributedString(caption.attributedStringValue)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return ["font": font.fontName, "size": font.pointSize, "inkWidth": ink.width, "inkHeight": ink.height]
        }
        let latestCaption = "(" + fixture.liveCaption + ")"
        let frozenCaption = "(" + fixture.historicalCaption + ")"
        try expect(chooser.indexOfSelectedItem == 0 && reader.string.contains(latestCaption), "Latest historical revision was not selected")
        try select(1)
        try await until("original revision displayed") { reader.string.contains(frozenCaption) && !reader.string.contains("已校对。") }
        body.layoutSubtreeIfNeeded()
        let offset = scroll.documentVisibleRect.minY
        let originalY = try rowY(frozenCaption, reader: reader, scroll: scroll)
        let started = ContinuousClock.now
        let initialHeap = heap()
        let handled = try activate(frozenCaption)
        let immediate = elapsed(started)
        let initialImage = graphic()?.image
        if historical {
            try expect(!handled, "Baseline unexpectedly previews the frozen cross-turn reference")
        } else {
            try expect(handled, "Native history reference did not dispatch")
            try await until("historical TeX asset") {
                guard let image = graphic()?.image else { return false }
                return image !== initialImage && image.size.height > 30
            }
        }
        let assetReady = elapsed(started)
        try await Task.sleep(for: .milliseconds(80))
        let settled = elapsed(started)
        let controls = previewView().map { views($0).filter { $0 is NSControl }.count } ?? 0
        let bytes = heap() - initialHeap
        let finalY = try rowY(frozenCaption, reader: reader, scroll: scroll)
        try expect(offset == scroll.documentVisibleRect.minY && abs(finalY - originalY) < 0.5, "Preview moved the historical reference")
        let previewSize = previewView().map { [$0.frame.width, $0.frame.height] } ?? []
        let recordedImage = graphic()
        let assetSize = recordedImage?.image.map { [$0.size.width, $0.size.height] } ?? []
        let captionMetrics = historical ? [:] : try numberMetrics(frozenCaption)
        var latestMetrics: [String: Any] = [:]
        var verifiedMissing = false
        var verifiedSwitch = false
        var crossDoubleKeptPreview = false
        var localDoubleRevealedFormula = false
        var localTargetViewportFrame: [CGFloat] = []
        var localOffsets: [CGFloat] = []
        if !historical {
            try expect(recordedImage?.accessibilityLabel() == fixture.multi && label(frozenCaption) != nil,
                       "Wrong historic TeX or window caption")
            if !args.contains("--measure") {
                let body = previewView()
                try doubleClick(frozenCaption)
                try expect(previewView() === body && scroll.documentVisibleRect.minY == offset,
                           "Cross-turn double click replaced the historical preview or navigated away")
                crossDoubleKeptPreview = true
                let local = try activate("(1)")
                try expect(local && graphic()?.accessibilityLabel() == fixture.single && label("(1)") != nil,
                           "The historical local reference showed the wrong formula")
                _ = try numberMetrics("(1)")
                let before = scroll.documentVisibleRect.minY
                try doubleClick("(1)")
                #if TEXEED_HISTORY_LEGACY_POPOVER
                let targetRange = reader.selectedRange()
                #else
                let length = reader.textStorage?.length ?? 0
                var destination: NSRange?
                reader.textStorage?.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: length)) { attribute, range, _ in
                    if let group = attribute as? AIFormulaGroup, group.specification.source == fixture.single { destination = range }
                }
                let targetRange = try require(destination, "Historical destination is not laid out")
                #endif
                try expect(targetRange.length > 0 && targetRange.location < (reader.textStorage?.length ?? 0),
                           "Local double click has no destination")
                let group = reader.textStorage?.attribute(.texeedFormulaGroup, at: targetRange.location, effectiveRange: nil) as? AIFormulaGroup
                let zone = scroll.documentVisibleRect
                let frame = try rectangle(targetRange, in: reader)
                try expect(previewView() == nil && group?.specification.source == fixture.single &&
                           frame.minY >= zone.minY - 0.5 && frame.maxY <= zone.maxY + 0.5,
                           "Local double click failed to expose its exact historical formula: \(frame) in \(zone)")
                localTargetViewportFrame = [frame.minX - zone.minX, frame.minY - zone.minY, frame.width, frame.height]
                localOffsets = [before, zone.minY]
                localDoubleRevealedFormula = true
                let missing = try activate("(66:1 ?)")
                try expect(missing && label("未找到引用的公式") != nil && graphic() == nil,
                           "A historically missing equation acquired the current target")
                verifiedMissing = true
                try select(0)
                try await until("latest text after switching versions") { reader.string.contains("已校对。") }
                let newer = try activate(latestCaption)
                try expect(newer && graphic()?.accessibilityLabel() == fixture.single && label(latestCaption) != nil,
                           "The previous version's preview survived the version switch")
                latestMetrics = try numberMetrics(latestCaption)
                verifiedSwitch = true
            }
        }
        try expect(NSApp.activationPolicy() == .prohibited && NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive,
                   "Native preview exposed a desktop window")
        return ["handled": handled, "caption": frozenCaption, "oldTeX": recordedImage?.accessibilityLabel() ?? "",
                "assetSize": assetSize, "referenceViewportY": [originalY, finalY], "scrollOffset": offset,
                "dispatchMilliseconds": immediate, "assetMilliseconds": assetReady, "settledMilliseconds": settled,
                "netLiveHeapBytes": bytes, "previewControls": controls, "previewSize": previewSize, "missingStayedMissing": verifiedMissing,
                "switchReloadedPreview": verifiedSwitch, "crossDoubleKeptPreview": crossDoubleKeptPreview,
                "localDoubleRevealedFormula": localDoubleRevealedFormula,
                "localTargetViewportFrame": localTargetViewportFrame, "localOffsets": localOffsets,
                "savedCaptionGlyphs": captionMetrics, "latestCaptionGlyphs": latestMetrics]
    }

    #if !TEXEED_HISTORY_LEGACY_POPOVER
    static func qualifiedDraft(in root: String, mouse: Bool, observe: Bool) async throws -> [String: Any] {
        let window = SurfaceWindow(contentRect: NSRect(x: 70, y: 90, width: 780, height: 727),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "root")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing live reader")
        let scroll = try require(reader.enclosingScrollView, "Missing reader scroller")
        let clip = scroll.contentView
        let popup = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPreview" }?.value as? AIEquationPreview,
                                "Missing live popup instance")
        let first = "第一轮尚未提交的整理。", second = "第二轮尚未提交的整理。"
        func open(_ id: String, _ text: String) async throws {
            pane.onEditAnswer?(id, nil)
            try await until("revision focus for \(id)") { pane.focusedRevisionPanel?.revision.turnId == id }
            let input = try require(window.firstResponder as? NSTextView, "Missing native revision source")
            input.insertText(text, replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        }
        func event(_ type: NSEvent.EventType, _ at: NSPoint, _ count: Int = 1) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                        clickCount: count, pressure: 1), "No equation pointer")
        }
        func formulaRange(_ prefix: String = "w=") -> NSRange? {
            guard let storage = reader.textStorage else { return nil }
            var result: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let formula = value as? AIFormulaGroup, formula.specification.source.hasPrefix(prefix) {
                    result = range
                    stop.pointee = true
                }
            }
            return result
        }
        func formulaTop() throws -> CGFloat {
            let range = try require(formulaRange(), "Missing wide formula in actual transcript")
            return try rectangle(range, in: reader).minY - clip.bounds.minY
        }
        try await until("the far-off equation link") { reader.string.contains("远处的跨轮引用") }
        let measureRails = CommandLine.arguments.contains("--positioned-rails")
        let railPrefixes = ["w=", "v="]
        let railDistances: [Int32] = [-205, -119]
        var railOffsets: [CGFloat] = []
        func rail(_ prefix: String) -> AIReadingFormulaScrollView? {
            guard let range = formulaRange(prefix) else { return nil }
            return views(reader).compactMap { $0 as? AIReadingFormulaScrollView }.first {
                $0.characterOffset == range.location && !$0.visibleRect.isEmpty
            }
        }
        if measureRails {
            try await until("both published wide formulas and their independent rails") {
                railPrefixes.allSatisfy { rail($0) != nil }
            }
            for (prefix, distance) in zip(railPrefixes, railDistances) {
                let view = try require(rail(prefix), "Missing \(prefix) scroll view")
                let wheel = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                                wheelCount: 2, wheel1: 0, wheel2: distance, wheel3: 0),
                                        "Missing Quartz horizontal wheel")
                wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                view.scrollWheel(with: try require(NSEvent(cgEvent: wheel), "Missing AppKit horizontal wheel"))
                let offset = view.contentView.bounds.minX
                try expect(abs(offset + CGFloat(distance)) <= 1, "Formula \(prefix) did not move to the requested offset: \(offset)")
                railOffsets.append(offset)
            }
        }
        try await open("target", first)
        try await open("other", second)
        _ = window.makeFirstResponder(reader)
        try await until("both drafts rendered") { reader.string.contains(first) && reader.string.contains(second) }
        let link = (reader.string as NSString).range(of: "(1:1)", options: .backwards)
        let linkBox = try rectangle(link, in: reader)
        let visible = clip.bounds
        clip.scroll(to: clip.constrainBoundsRect(NSRect(x: visible.minX, y: linkBox.minY - 100,
                                                        width: visible.width, height: visible.height)).origin)
        scroll.reflectScrolledClipView(clip)
        pane.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let click = reader.convert(NSPoint(x: linkBox.midX, y: linkBox.midY), to: nil)
        let savedY = clip.bounds.minY
        let sourceSelection = (reader.string as NSString).range(of: "远处的跨轮引用")
        reader.setSelectedRange(mouse ? sourceSelection : NSRange(location: link.location, length: link.length))
        func selectedTextMatches() -> Bool {
            let range = reader.selectedRange()
            let wanted = mouse ? "远处的跨轮引用" : "(1:1)"
            return NSMaxRange(range) <= (reader.string as NSString).length &&
                (reader.string as NSString).substring(with: range) == wanted
        }
        reader.mouseDown(with: try event(.leftMouseDown, click))
        reader.mouseUp(with: try event(.leftMouseUp, click))
        try await until("preview tied to the actual cross-turn reference") { popup.contentView != nil }
        try expect(clip.bounds.minY == savedY && reader.string.contains(first) && reader.string.contains(second) &&
                   selectedTextMatches(),
                   "A preview changed the reading position or closed a revision")

        let start = ContinuousClock.now
        let bytes = heap()
        if mouse {
            reader.mouseDown(with: try event(.leftMouseDown, click, 2))
            reader.mouseUp(with: try event(.leftMouseUp, click, 2))
        } else {
            let key = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "No Ctrl+Enter")
            reader.keyDown(with: key)
        }
        try await until("formula preview closed for the jump") { popup.contentView == nil }
        if !observe || measureRails { try await until("target shows the published answer") { !reader.string.contains(first) } }
        try await Task.sleep(for: .milliseconds(220))
        let y = try formulaTop()
        let targetDraftStillShown = reader.string.contains(first)
        let otherDraftStillShown = reader.string.contains(second)
        var report: [String: Any] = ["method": mouse ? "double click" : "Ctrl+Enter", "targetTop": y,
            "targetDraftStillShown": targetDraftStillShown, "otherDraftStillShown": otherDraftStillShown,
            "outerBefore": savedY, "outerAfter": clip.bounds.minY, "readerFocused": window.firstResponder === reader,
            "sourceSelectionRetained": selectedTextMatches(), "settledMs": elapsed(start), "netHeapBytes": heap() - bytes,
            "visibleControls": views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
        if !observe || measureRails {
            try expect(!targetDraftStillShown && otherDraftStillShown, "The jump changed the wrong revision editor")
            try expect(abs(y - 24) <= 2, "Wide formula did not reach the expected inset: \(y)")
            try expect(window.firstResponder === reader && selectedTextMatches(),
                       "The jump changed the source focus or selection")
        }
        if measureRails {
            try await until("both formula rails mounted again after navigation") { railPrefixes.allSatisfy { rail($0) != nil } }
            let restored = railPrefixes.map { rail($0)?.contentView.bounds.minX ?? -1 }
            if !observe { try expect(restored == railOffsets, "Cross-turn navigation reset the wide formulas: \(railOffsets) to \(restored)") }
            report["railOffsetsBefore"] = railOffsets
            report["railOffsetsAfter"] = restored
        }
        controller.close()
        await controller.finishCleanup()
        return report
    }

    static func equationFocus(in root: String, table: Bool, observe: Bool) async throws -> [String: Any] {
        let window = SurfaceWindow(contentRect: NSRect(x: 70, y: 90, width: 780, height: 727),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "root")
        let outer = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing outer reader")
        let scroll = try require(outer.enclosingScrollView, "Missing outer scroll view")
        let clip = scroll.contentView
        let popup = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPreview" }?.value as? AIEquationPreview,
                                "Missing equation popup")
        try await until("reference turn") { outer.string.contains("远处的跨轮引用。") }
        try await Task.sleep(for: .milliseconds(190))
        outer.onReadingPointerPress?()
        let anchor = (outer.string as NSString).range(of: "远处的跨轮引用。")
        let y = try rectangle(anchor, in: outer).minY
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: y - clip.bounds.minY - 85)).origin)
        scroll.reflectScrolledClipView(clip)
        pane.layoutSubtreeIfNeeded()
        func sourceReader() -> AIReadingTextView? {
            views(outer).compactMap { $0 as? AIReadingTextView }.first {
                $0.string.contains("保留普通正文选区") && ($0 !== outer) == table
            }
        }
        try await until("the actual formula reference reader") { sourceReader() != nil }
        let source = try require(sourceReader(), "Missing source reader")
        let text = source.string as NSString
        let selection = text.range(of: "保留普通正文选区")
        func press(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), "Missing key event")
            window.firstResponder?.keyDown(with: event)
        }
        func focus() -> String {
            let target = window.firstResponder
            if target === outer { return "outer reading" }
            if target === source { return "table reading" }
            if let fold = target as? AITurnFoldFocusTarget, fold.part == .timestamp { return "sent time" }
            if target is AIComposer { return "composer" }
            if let view = target as? NSView {
                switch view.accessibilityIdentifier() {
                case "TeXeed.AI.ReplyTimestamp": return "reply time"
                case "TeXeed.AI.ComposerEditor": return "composer"
                default: break
                }
            }
            return String(describing: target.map { type(of: $0) })
        }
        func clickReference() throws {
            _ = window.makeFirstResponder(source)
            source.setSelectedRange(selection)
            let link = (source.string as NSString).range(of: "(1:1)")
            try expect(link.location != NSNotFound, "Missing cross-turn reference after layout")
            let glyphPoints = try (link.location..<NSMaxRange(link)).map { index in
                let box = try rectangle(NSRange(location: index, length: 1), in: source)
                return source.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            }
            let point = try require(glyphPoints.first(where: { source.equationReference(at: $0) != nil }),
                                    "Missing pointer hit on any glyph of the cross-turn reference")
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing pointer action")
                if type == .leftMouseDown { source.mouseDown(with: event) }
                else { source.mouseUp(with: event) }
            }
        }
        try clickReference()
        try expect(popup.contentView != nil && source.selectedRange() == selection, "Click failed to preview while retaining selection")
        let clickedFocus = focus(), startY = clip.bounds.minY
        try press(36, "\r", flags: .control)
        let stayed = popup.contentView != nil && clip.bounds.minY == startY
        let memory = heap(), start = ContinuousClock.now
        try press(48, "\t", flags: .shift)
        let firstBackward = focus()
        if table { try press(48, "\t", flags: .shift) }
        let secondBackward = focus()
        let backwardMs = elapsed(start)
        try await Task.sleep(for: .milliseconds(180))
        let settledMs = elapsed(start), bytes = heap() - memory
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try expect(focus() == secondBackward, "A queued action overrode keyboard focus")
        let selectedAfter = source.selectedRange() == selection
        _ = window.makeFirstResponder(source)
        source.setSelectedRange(selection)
        try press(48, "\t")
        let forward = focus()
        try press(48, "\t")
        let nextForward = focus()
        if !observe {
            try expect(clickedFocus == (table ? "table reading" : "outer reading") && stayed,
                       "Pointer and Ctrl+Enter acquired an unexpected reference focus")
            try expect(firstBackward == (table ? "outer reading" : "sent time"), "Unexpected first Shift+Tab target: \(firstBackward)")
            if table { try expect(secondBackward == "sent time", "Unexpected second Shift+Tab target: \(secondBackward)") }
            try expect(selectedAfter && forward == "reply time" && nextForward == "composer",
                       "Tab lost the source selection or reply/composer order: \(forward), \(nextForward)")
        }
        let report: [String: Any] = ["clickedFocus": clickedFocus, "previewStayed": stayed, "firstBackward": firstBackward,
                  "secondBackward": secondBackward, "forward": forward, "nextForward": nextForward, "selectionRetained": selectedAfter,
                  "backwardMs": backwardMs, "settledMs": settledMs, "netHeapBytes": bytes, "visibleControls": controls]
        controller.close()
        await controller.finishCleanup()
        return report
    }

    static func live(in root: String, fixture: Fixture) async throws -> [String: Any] {
        let previousApplication = NSWorkspace.shared.frontmostApplication
        defer {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                _ = previousApplication?.activate(options: [])
            }
        }
        let attached = SurfaceWindow(contentRect: NSRect(x: 65, y: 140, width: 800, height: 600),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        attached.alphaValue = 0
        let outer = try require(attached.contentView, "Missing AppKit host")
        let pane = AIWorkspaceView(frame: outer.bounds)
        pane.autoresizingMask = [.width, .height]
        outer.addSubview(pane)
        attached.orderFrontRegardless()
        defer { attached.orderOut(nil) }
        let view = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing live reader")
        let scroller = try require(view.enclosingScrollView, "Missing live scroll view")
        let clip = scroller.contentView
        let controller = AIWorkspaceController(view: pane, window: attached)
        controller.show(root: root, selecting: "root")
        let popup = try require(Mirror(reflecting: pane).children.first { $0.label == "equationPreview" }?.value as? AIEquationPreview,
                                "Missing live popup instance")
        try await until("live notebook") { view.string.contains("这是实际阅读滚动的起点") }
        outer.layoutSubtreeIfNeeded()
        try expect(attached.isVisible, "The private transparent test host could not be ordered")

        func frame(_ label: String) throws -> (NSRange, NSRect) {
            let range = (view.string as NSString).range(of: label)
            try expect(range.location != NSNotFound, "Missing live label " + label)
            return (range, try rectangle(range, in: view))
        }
        func bring(_ label: String) throws -> (NSRange, NSPoint) {
            let (range, box) = try frame(label)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(x: 0, y: max(0, box.minY - 120),
                                                           width: clip.bounds.width, height: clip.bounds.height)).origin)
            scroller.reflectScrolledClipView(clip)
            outer.layoutSubtreeIfNeeded()
            let hit = view.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            try expect(view.equationReference(at: hit) != nil, "Could not hit live link " + label)
            return (range, hit)
        }
        func mouse(_ type: NSEvent.EventType, at point: NSPoint, count: Int = 1, window: NSWindow? = nil) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: (window ?? attached).windowNumber, context: nil,
                                          eventNumber: 0, clickCount: count, pressure: 1), "Could not create native mouse event")
        }
        func click(_ location: NSPoint) throws {
            view.mouseDown(with: try mouse(.leftMouseDown, at: location))
            view.mouseUp(with: try mouse(.leftMouseUp, at: location))
        }
        func key(_ code: UInt16, text: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: attached.windowNumber, context: nil, characters: text,
                                        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), "Could not create native key event")
        }
        func rootView() throws -> NSView { try require(popup.contentView, "Missing equation surface") }
        func findLabel() throws -> NSTextField {
            try require(views(try rootView()).compactMap { $0 as? NSTextField }.first, "Missing preview caption")
        }
        func findMath() -> NSImageView? {
            popup.contentView.flatMap { views($0).compactMap { $0 as? NSImageView }.first }
        }
        func rect(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }

        let (first, coordinate) = try bring("(1)")
        view.mouseDown(with: try mouse(.leftMouseDown, at: coordinate))
        view.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: coordinate.x + 8, y: coordinate.y)))
        try expect(popup.contentView == nil, "A drag through the reference opened the preview")
        view.mouseDown(with: try mouse(.leftMouseDown, at: coordinate))
        try expect(popup.contentView == nil, "Equation preview opened on the first press")
        view.mouseUp(with: try mouse(.leftMouseUp, at: coordinate))
        try await until("cached single-line vector and caption") { (findMath()?.image?.size.width ?? 0) > 100 }
        let single = try rootView()
        let panel = try require(single.window, "Preview is not an owned panel")
        try expect(panel.parent === attached && !panel.canBecomeKey && attached.firstResponder === view,
                   "Formula preview took focus or became detached")
        let anchor = view.firstRect(forCharacterRange: NSRange(location: first.location, length: 1), actualRange: nil)
        try expect(abs(anchor.minX - panel.frame.minX) <= 0.75 && abs(anchor.minY - panel.frame.maxY - 3) <= 0.75,
                   "Preview not 3 points below the start of the native link: \(anchor) \(panel.frame)")
        try expect(abs(single.bounds.width - 203.22) <= 0.75 && abs(single.bounds.height - 41.822) <= 0.75,
                   "Unexpected single-line surface dimensions \(single.bounds)")
        let graphicsPDF = single.dataWithPDF(inside: single.bounds)
        if let core = ProcessInfo.processInfo.environment["TEXEED_HOME"] {
            try graphicsPDF.write(to: URL(fileURLWithPath: core).deletingLastPathComponent().appendingPathComponent("single-vector.pdf"))
        }
        let number = try findLabel()
        let numberFrame = number.frame
        let mathFrame = try require(findMath()?.enclosingScrollView?.frame, "Missing single formula viewport")
        try expect(abs(mathFrame.minX - 13) < 0.01 && abs(mathFrame.minY - 9) < 0.01
                   && abs(numberFrame.minX - mathFrame.maxX - 12) < 0.01 && number.font?.pointSize == 13,
                   "Formula, inset and caption gap did not match the dock order")
        let initial = clip.bounds.origin
        try click(coordinate)
        try expect(popup.contentView === single,
                   "A second ordinary click replaced the preview; open=\(popup.contentView != nil), before=\(initial), now=\(clip.bounds.origin)")
        try expect(clip.bounds.origin == initial, "A second ordinary click moved reading: \(initial) to \(clip.bounds.origin)")
        var externalClicks = 0
        let outside = ActionButton("夹具外部按钮", fire: { externalClicks += 1 })
        outside.frame = NSRect(x: outer.bounds.maxX - 120, y: 4, width: 112, height: 23)
        outer.addSubview(outside)
        let outsidePoint = outside.convert(NSPoint(x: outside.bounds.midX, y: outside.bounds.midY), to: nil)
        NSApp.postEvent(try mouse(.leftMouseUp, at: outsidePoint), atStart: true)
        NSApp.postEvent(try mouse(.leftMouseDown, at: outsidePoint), atStart: true)
        try await until("outside click dismisses and reaches the button") { popup.contentView == nil && externalClicks == 1 }
        outside.removeFromSuperview()
        try click(coordinate)
        attached.setFrame(attached.frame.offsetBy(dx: 4, dy: 0), display: true)
        try await until("owner moved and closed preview") { popup.contentView == nil }

        let (missing, missingPoint) = try bring("(ghost ?)")
        _ = attached.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: missing.location, length: 0))
        view.keyDown(with: try key(36, text: "\r", flags: [.control]))
        let missingSurface = try rootView()
        let diagnostic = try findLabel()
        try expect(diagnostic.stringValue == "未找到引用的公式" && findMath() == nil && attached.firstResponder === view,
                   "Ctrl+Enter on a missing reference did not retain focus and show the explanation")
        try expect(abs(missingSurface.bounds.width - 170) <= 0.75 && abs(missingSurface.bounds.height - 41.4) <= 0.75,
                   "Unexpected missing reference dimensions")
        NSApp.postEvent(try key(53, text: "\u{1b}"), atStart: true)
        try await until("escape closes without losing focus") { popup.contentView == nil }
        try expect(attached.firstResponder === view, "Escape changed the reading first responder")
        try click(missingPoint)
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 85))
        scroller.reflectScrolledClipView(clip)
        try await until("movement of the source anchor closes preview") { popup.contentView == nil }

        var axes: [String: Any] = [:]
        for (name, label, horizontal) in [("wide", "(2)", true), ("tall", "(3)", false)] {
            if !horizontal {
                attached.setContentSize(NSSize(width: 800, height: 440))
                pane.applyTheme(dark: false)
            }
            // Width and theme changes are a separate scenario; don't count their queued
            // TextKit restore as movement caused by the preview's later thumb drag.
            try await Task.sleep(for: .milliseconds(180))
            let (_, point) = try bring(label)
            try click(point)
            try await until(name + " vector with overflowing viewport") {
                guard let scrolled = findMath()?.enclosingScrollView else { return false }
                return horizontal ? scrolled.hasHorizontalScroller : scrolled.hasVerticalScroller
            }
            let surface = try rootView()
            let inner = try require(findMath()?.enclosingScrollView, "Missing independent " + name + " viewport")
            let rail = try require(horizontal ? inner.horizontalScroller : inner.verticalScroller, "Missing " + name + " rail")
            let dimensions = rail.frame
            let caption = try findLabel()
            let captionBefore = caption.frame
            let outerBefore = clip.bounds.origin
            let innerBefore = inner.contentView.bounds.origin
            for shifted in [false, true] {
                let wheel = try require(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                    wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0), "Missing preview wheel")
                if shifted { wheel.flags = .maskShift }
                inner.scrollWheel(with: try require(NSEvent(cgEvent: wheel), "Missing AppKit preview wheel"))
                try expect(inner.contentView.bounds.origin == innerBefore && clip.bounds.origin == outerBefore,
                           "A wheel event moved the preview or underlying transcript")
            }
            let thickness = horizontal ? dimensions.height : dimensions.width
            if horizontal {
                // The footer spans from the body text edge to four points before
                // the scroll viewport edge. The preview uses eight points less.
                let expected = clip.bounds.width - (56 - 8) - 4 - 8
                try expect(abs(surface.bounds.width - expected) <= 0.75,
                           "Wide preview width \(surface.bounds.width) differs from cap \(expected)")
            }
            try expect(abs(thickness - (horizontal ? 12 : 14)) < 0.01, "Wrong " + name + " rail thickness: \(dimensions)")
            let knob = rail.rect(for: .knob)
            let origin = rail.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
            let finish = horizontal ? NSPoint(x: origin.x + 25, y: origin.y) : NSPoint(x: origin.x, y: origin.y - 25)
            let window = try require(rail.window, "Missing panel for rail")
            NSApp.postEvent(try mouse(.leftMouseUp, at: finish, window: window), atStart: true)
            NSApp.postEvent(try mouse(.leftMouseDragged, at: finish, window: window), atStart: true)
            rail.mouseDown(with: try mouse(.leftMouseDown, at: origin, window: window))
            try expect(inner.contentView.bounds.origin != innerBefore && popup.contentView === surface
                       && clip.bounds.origin == outerBefore && caption.frame == captionBefore,
                       "Real thumb drag failed to move only the formula: \(name), inner \(innerBefore) → \(inner.contentView.bounds.origin), outer \(outerBefore) → \(clip.bounds.origin), same window \(popup.contentView === surface), same caption \(caption.frame == captionBefore)")
            axes[name] = ["surface": rect(surface.bounds), "viewport": rect(inner.contentView.frame), "rail": rect(dimensions),
                          "caption": rect(caption.frame), "contentOffset": [inner.contentView.bounds.minX, inner.contentView.bounds.minY]]
            attached.setContentSize(NSSize(width: 780, height: horizontal ? 600 : 450))
            try await until("owner resize closes " + name + " preview") { popup.contentView == nil }
        }

        try await Task.sleep(for: .milliseconds(150)) // settle the independent owner resize before measuring a preview
        let (cross, crossPoint) = try bring("(1:1)")
        let beforeCross = clip.bounds.origin
        try expect(!view.string.contains("跨轮目标"), "Fixture loaded with the target already expanded")
        try click(crossPoint)
        try await until("cached cross-turn formula") {
            guard let image = findMath(), (image.image?.size.height ?? 0) > 30 else { return false }
            return image.accessibilityLabel()?.contains(fixture.multi) == true
        }
        try expect(!view.string.contains("跨轮目标"), "Preview expanded the folded target")
        try expect(abs(clip.bounds.minY - beforeCross.y) <= 0.01,
                   "Preview changed the reading viewport: \(beforeCross), \(clip.bounds.origin)")
        view.setSelectedRange(NSRange(location: cross.location, length: 0))
        view.keyDown(with: try key(36, text: "\r", flags: .control))
        try expect(popup.contentView == nil && view.string.contains("跨轮目标") && clip.bounds.origin != beforeCross,
                   "Ctrl+Enter did not reveal the folded cross-turn target")
        let extent = NSRange(location: 0, length: view.textStorage?.length ?? 0)
        var destination: NSRange?
        view.textStorage?.enumerateAttribute(.texeedFormulaGroup, in: extent) { attr, range, _ in
            if (attr as? AIFormulaGroup)?.specification.source == fixture.multi { destination = range }
        }
        let target = try rectangle(require(destination, "Missing the expanded cross-turn formula"), in: view)
        let visible = scroller.documentVisibleRect
        try expect(target.minY >= visible.minY - 0.5 && target.maxY <= visible.maxY + 0.5,
                   "The cross-turn formula is not in the viewport after Ctrl+Enter")
        if let core = ProcessInfo.processInfo.environment["TEXEED_HOME"] {
            let directory = URL(fileURLWithPath: core).appendingPathComponent("ai/projects", isDirectory: true)
            try await until("the target fold state to persist") {
                guard let file = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "json" }), let data = try? Data(contentsOf: file),
                    let book = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                    let entry = (book["Conversations"] as? [[String: Any]])?.first,
                    let candidate = (entry["Turns"] as? [[String: Any]])?.first(where: { $0["Id"] as? String == "target" })
                else { return false }
                return candidate["Collapsed"] as? Bool == false
            }
        }
        return ["single": ["surface": rect(single.bounds), "formula": rect(mathFrame), "caption": rect(numberFrame)],
                "missing": rect(missingSurface.bounds), "axes": axes, "crossTargetRevealed": true,
                "crossTargetViewport": rect(target.offsetBy(dx: -visible.minX, dy: -visible.minY)),
                "preservedNativeOwnerAndFocus": true, "outsideClicks": externalClicks, "closedOnEscapeScrollMoveResize": true]
    }
    #endif

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func rowY(_ text: String, reader: AIReadingTextView, scroll: NSScrollView) throws -> CGFloat {
        let range = (reader.string as NSString).range(of: text)
        return try rectangle(range, in: reader).minY - scroll.documentVisibleRect.minY
    }

    static func rectangle(_ range: NSRange, in reader: AIReadingTextView) throws -> NSRect {
        try expect(range.location != NSNotFound, "Missing selected formula or link")
        let layout = try require(reader.layoutManager, "Missing TextKit history layout")
        let container = try require(reader.textContainer, "Missing TextKit history container")
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = reader.textContainerOrigin
        return box.offsetBy(dx: origin.x, dy: origin.y)
    }

    static func until(_ description: String, ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while !ready() {
            try expect(ContinuousClock.now < end, "Timed out before " + description)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func elapsed(_ started: ContinuousClock.Instant) -> Double {
        let duration = started.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
