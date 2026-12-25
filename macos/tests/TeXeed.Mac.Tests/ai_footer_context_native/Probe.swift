import AppKit
import CoreText
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { CommandLine.arguments.contains("--foreground") ? super.isKeyWindow : true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message) }
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func heap() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return info.size_in_use
    }

    static func run() async throws {
        let before = CommandLine.arguments.contains("--baseline")
        let baseline = before && !CommandLine.arguments.contains("--before-owned")
        let compareComposer = CommandLine.arguments.contains("--compare-composer")
        let previousComposer = compareComposer && baseline
        let foreground = CommandLine.arguments.contains("--foreground")
        let previousApp = NSWorkspace.shared.frontmostApplication
        let window = ProbeWindow(contentRect: NSRect(x: -2400, y: 40, width: 620, height: 850),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "Missing window content")
        let pane = AIWorkspaceView(frame: content.bounds)
        if CommandLine.arguments.contains("--light") { pane.applyTheme(dark: false) }
        pane.autoresizingMask = [.width, .height]
        content.addSubview(pane)
        if foreground {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
        defer {
            window.orderOut(nil)
            if foreground, previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp?.activate() }
        }
        if foreground {
            for _ in 0..<120 where !NSApp.isActive || !window.isKeyWindow { try await Task.sleep(for: .milliseconds(25)) }
            try check(NSApp.isActive && window.isKeyWindow, "Probe could not acquire the foreground window")
        }
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: CommandLine.arguments[1], selecting: "footer-fixture")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing transcript")
        let viewport = try require(reader.enclosingScrollView, "Missing viewport")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        let answer = "已收到引用，这里是本轮回答的正文。"
        for _ in 0..<200 where !reader.string.contains(answer) || composer.string != "保留原稿" {
            try await Task.sleep(for: .milliseconds(25))
        }
        let text = reader.string as NSString
        let stamp = text.range(of: "答复", options: .backwards)
        let selection = text.range(of: "收到引用")
        try check(stamp.location != NSNotFound && selection.location != NSNotFound, "Missing fixture footer")
        let lm = try require(reader.layoutManager, "Missing text layout")
        let container = try require(reader.textContainer, "Missing text container")

        @MainActor struct Popup {
            let labels: [String]
            let enabled: [Bool]
            let time: UInt64
            let menu: NSMenu
        }
        var popups: [Popup] = []
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                               object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                popups.append(.init(labels: menu.items.map(\.title), enabled: menu.items.map(\.isEnabled),
                                    time: DispatchTime.now().uptimeNanoseconds, menu: menu))
                let timer = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let labels = ["整理这一轮", "请 AI 改这一轮", "编辑历史"]
        func ownedMenu() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" }
        }
        func menuRows(_ panel: NSWindow) -> [NSView] {
            guard let surface = panel.contentView else { return [] }
            return views(surface).filter { $0.accessibilityRole() == .menuItem }
                .sorted { $0.frame.minY < $1.frame.minY }
        }
        func key(_ code: UInt16, _ char: String = "", flags: NSEvent.ModifierFlags = [], in target: NSWindow) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: target.windowNumber, context: nil, characters: char,
                charactersIgnoringModifiers: char, isARepeat: false, keyCode: code), "Missing key event")
            NSApp.sendEvent(event)
        }
        func pointer(_ type: NSEvent.EventType, _ p: NSPoint, flags: NSEvent.ModifierFlags = []) throws {
            NSApp.sendEvent(try mouse(type, p, flags: flags))
        }
        func mouse(_ type: NSEvent.EventType, _ p: NSPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let position = reader.convert(p, to: nil)
            return try require(NSEvent.mouseEvent(with: type, location: position, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing mouse event")
        }
        if CommandLine.arguments.contains("--cold-menu-keys") {
            func range(_ phrase: String, in view: NSTextView) throws -> NSRange {
                let result = (view.string as NSString).range(of: phrase)
                try check(result.location != NSNotFound, "Missing cold menu sample \(phrase)")
                return result
            }
            func point(_ span: NSRange, in view: NSTextView, label: String) throws -> NSPoint {
                if view === composer {
                    let glyph = composer.firstRect(forCharacterRange: NSRange(location: 1, length: 1), actualRange: nil)
                    return reader.convert(window.convertPoint(fromScreen: NSPoint(x: glyph.minX + glyph.width * 0.25, y: glyph.midY)),
                                          from: nil)
                }
                let manager = try require(view.layoutManager, "Missing menu source layout")
                let text = try require(view.textContainer, "Missing menu source container")
                let glyph = manager.glyphRange(forCharacterRange: NSRange(location: span.location, length: 1),
                                               actualCharacterRange: nil)
                let box = manager.boundingRect(forGlyphRange: glyph, in: text).offsetBy(dx: view.textContainerOrigin.x,
                                                                                          dy: view.textContainerOrigin.y)
                try check(view.visibleRect.contains(NSPoint(x: box.midX, y: box.midY)),
                          "Cold \(label) menu glyph \(box) is outside \(view.visibleRect)")
                return reader.convert(NSPoint(x: box.midX, y: box.midY), from: view)
            }
            let tableAnchor = try range("表格按键样本", in: reader)
            reader.scrollRangeToVisible(tableAnchor)
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            let table = try require(views(reader).compactMap { $0 as? AIReadingTable }.first, "Missing cold menu table")
            let tableReader = table.textView
            let actions: [(String, UInt16, String, NSEvent.ModifierFlags)] = [
                ("escape", 53, "\u{1b}", []), ("down", 125, "\u{F701}", []),
                ("tab", 48, "\t", []), ("shift-tab", 48, "\t", .shift), ("enter", 36, "\r", []),
            ]
            var cases: [String: Any] = [:]
            let originalDraft = composer.string
            let sources: [(String, NSTextView, NSRange, NSRange)] = [
                ("answer", reader, selection, selection),
                ("table", tableReader, try range("保留表格选区", in: tableReader), try range("保留表格选区", in: tableReader)),
                ("composer", composer, NSRange(location: 0, length: 2), NSRange(location: 0, length: 2)),
                ("footer", reader, stamp, selection),
            ]
            for (label, source, hit, retained) in sources {
                for (action, code, character, flags) in actions {
                    if source === composer { composer.string = originalDraft }
                    _ = window.makeFirstResponder(source)
                    source.setSelectedRange(retained)
                    if source === tableReader {
                        reader.scrollRangeToVisible(tableAnchor)
                        content.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(60))
                        let clip = viewport.contentView
                        let tableFrame = table.convert(table.bounds, to: reader)
                        let y = max(0, tableFrame.minY - 60)
                        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: y - clip.bounds.minY)).origin)
                        viewport.reflectScrolledClipView(clip)
                        table.reveal(hit)
                    } else { source.scrollRangeToVisible(hit) }
                    content.layoutSubtreeIfNeeded()
                    let location = try point(hit, in: source, label: label)
                    try pointer(.rightMouseDown, location)
                    try pointer(.rightMouseUp, location)
                    let panel = try require(ownedMenu(), "\(label) did not open the cold menu")
                    let rows = menuRows(panel)
                    let priorSelection = source.selectedRange(), y = viewport.contentView.bounds.minY, draft = composer.string
                    let startsInSource = window.firstResponder === source
                    try check(!panel.canBecomeKey && rows.allSatisfy { panel.firstResponder !== $0 }, "\(label) focused a row at opening")
                    let started = DispatchTime.now().uptimeNanoseconds, memory = heap()
                    try key(code, character, flags: flags, in: window)
                    let dispatched = DispatchTime.now().uptimeNanoseconds
                    try await Task.sleep(for: .milliseconds(70))
                    let stillOpen = ownedMenu() === panel
                    let focusedRow = rows.first { panel.firstResponder === $0 }
                    if !before {
                        try check(stillOpen && focusedRow == nil && !panel.canBecomeKey, "\(label)/\(action) gave focus to a cold menu")
                        switch (label, action) {
                        case ("composer", "tab"), ("composer", "shift-tab"):
                            try check(window.firstResponder === composer && composer.string == "\t原稿", "\(label)/\(action) did not insert a tab")
                        case ("composer", "enter"):
                            try check(window.firstResponder === composer && composer.string == "\n原稿", "Composer Enter did not insert a newline")
                        case (_, "tab"):
                            try check((window.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.ReplyTimestamp",
                                      "\(label)/\(action) skipped the reply time")
                        case ("table", "shift-tab"):
                            try check(window.firstResponder === reader, "Backward traversal skipped the outer answer")
                        case (_, "shift-tab"):
                            try check((window.firstResponder as? AITurnFoldFocusTarget)?.part == .timestamp,
                                      "\(label)/\(action) skipped the sent time")
                        default:
                            try check(window.firstResponder === source, "\(label)/\(action) changed the source focus")
                        }
                        if source !== composer {
                            try check(source.selectedRange() == priorSelection, "\(label)/\(action) changed the source selection")
                        }
                    }
                    let measured: [String: Any] = [
                        "open": stillOpen, "focusedRow": focusedRow?.accessibilityLabel() ?? "",
                        "startsInSource": startsInSource, "ownerFocused": window.firstResponder === source,
                        "panelKey": panel.isKeyWindow, "panelCanBecomeKey": panel.canBecomeKey,
                        "selectionRetained": source.selectedRange() == priorSelection, "draftRetained": composer.string == draft,
                        "composerText": source === composer ? composer.string : "",
                        "viewportDelta": viewport.contentView.bounds.minY - y, "rows": rows.count,
                        "dispatchMs": Double(dispatched - started) / 1e6,
                        "settledMs": Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6,
                        "netHeapBytes": heap() - memory,
                    ]
                    cases["\(label)/\(action)"] = measured
                    if stillOpen {
                        let prior = window.firstResponder
                        let first = try require(rows.first { $0.isAccessibilityEnabled() }, "No enabled cold menu row")
                        let location = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
                        let hover = try require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                            eventNumber: 0, clickCount: 0, pressure: 0), "Missing menu hover")
                        NSApp.sendEvent(hover)
                        try check(panel.firstResponder === first, "\(label)/\(action) did not hand over focus to the first hovered row")
                        try key(53, "\u{1b}", in: panel)
                        if !before { try check(window.firstResponder === prior, "\(label)/\(action) returned to the wrong source") }
                    }
                    try check(ownedMenu() == nil, "\(label)/\(action) left a menu behind")
                }
            }
            let data = try JSONSerialization.data(withJSONObject: cases, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            controller.close()
            await controller.finishCleanup()
            return
        }
        if CommandLine.arguments.contains("--selection-paint") {
            let storage = try require(reader.textStorage, "Missing reading text")
            for _ in 0..<100 where !reader.string.contains("链接可见词") { try await Task.sleep(for: .milliseconds(25)) }
            func range(_ phrase: String, last: Bool = false) throws -> NSRange {
                let result = storage.mutableString.range(of: phrase, options: last ? .backwards : [])
                try check(result.location != NSNotFound, "Missing paint sample \(phrase)")
                return result
            }
            func formula(display: Bool, wide: Bool = false) async throws -> NSRange {
                for _ in 0..<160 {
                    var match: (NSRange, AIFormulaGroup)?
                    storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, extent, stop in
                        guard let group = value as? AIFormulaGroup, group.specification.display == display,
                              group.specification.source.hasSuffix("=820") == wide else { return }
                        match = (extent, group)
                        stop.pointee = true
                    }
                    let (extent, group) = try require(match, "Missing formula selection sample")
                    reader.scrollRangeToVisible(extent)
                    if group.isResolved { return extent }
                    try await Task.sleep(for: .milliseconds(50))
                }
                throw Failure("Formula never resolved to vector artwork")
            }
            func rect(_ range: NSRange) -> NSRect {
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                return lm.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: reader.textContainerOrigin.x,
                                                                                     dy: reader.textContainerOrigin.y)
            }
            let destination = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
            _ = try await formula(display: false)
            _ = try await formula(display: true)
            _ = try await formula(display: true, wide: true)
            var samples: [String: Any] = [:]
            for name in ["plain", "question", "citation", "link", "multiline", "inline", "display", "overflow", "overflow-scrolled"] {
                let chosen: NSRange
                switch name {
                case "plain": chosen = try range("乙丙丁戊")
                case "question": chosen = try range("复核这段")
                case "citation": chosen = try range("清晨开始", last: true)
                case "link": chosen = try range("链接可见词")
                case "multiline":
                    let start = try range("甲段选起").location
                    chosen = NSRange(location: start, length: NSMaxRange(try range("乙处结束")) - start)
                default: chosen = try await formula(display: name != "inline", wide: name.hasPrefix("overflow"))
                }
                reader.scrollRangeToVisible(chosen)
                if foreground, name == "plain" { reader.scrollRangeToVisible(try range("答复", last: true)) }
                content.layoutSubtreeIfNeeded()
                var scrollFrame: NSRect?
                var railClass: String?
                if name.hasPrefix("overflow") {
                    var projection: AIReadingFormulaScrollView?
                    for _ in 0..<100 {
                        projection = views(pane).compactMap { $0 as? AIReadingFormulaScrollView }
                            .first { $0.frame.intersects(reader.visibleRect) }
                        if projection != nil { break }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    let scroller = try require(projection, "Wide formula has no projected rail")
                    scrollFrame = scroller.frame
                    railClass = scroller.horizontalScroller.map { String(describing: type(of: $0)) }
                    let clip = scroller.contentView
                    let offset = name == "overflow" ? 0 : (scroller.formula.bounds.width - clip.bounds.width) / 2
                    clip.scroll(to: NSPoint(x: offset, y: 0))
                    scroller.reflectScrolledClipView(clip)
                    try check(abs(clip.bounds.minX - offset) < 1, "Wide formula did not scroll")
                }
                let glyphs = lm.glyphRange(forCharacterRange: chosen, actualCharacterRange: nil)
                let line = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                    .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
                let selectedRect = rect(chosen)
                let crop = NSRect(x: 0, y: min(line.minY, selectedRect.minY) - 3,
                                  width: reader.visibleRect.maxX,
                                  height: max(line.maxY, selectedRect.maxY) - min(line.minY, selectedRect.minY) + 6).intersection(reader.visibleRect)
                let windowCrop = reader.convert(crop, to: content)
                let bitmap = try require(content.bitmapImageRepForCachingDisplay(in: windowCrop), "Missing paint bitmap")
                func capture() { content.cacheDisplay(in: windowCrop, to: bitmap) }
                func save(_ state: String) throws {
                    let png = try require(bitmap.representation(using: .png, properties: [:]), "Missing paint image")
                    try png.write(to: destination.appendingPathComponent(name + "-" + state + ".png"))
                }
                _ = window.makeFirstResponder(reader)
                reader.setSelectedRange(NSRange(location: chosen.location, length: 0))
                capture()
                try save("clear")
                let beforeHeap = heap(), start = DispatchTime.now().uptimeNanoseconds
                reader.setSelectedRange(chosen)
                let stateMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                content.layoutSubtreeIfNeeded()
                capture()
                let selectionMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                let selectedHeap = heap() - beforeHeap
                try save("selected")
                if foreground, name == "plain" {
                    func menuPaint(_ name: String, at point: NSPoint) throws {
                        try check(reader.visibleRect.contains(point), "Hidden paint menu target")
                        try pointer(.rightMouseDown, point)
                        try pointer(.rightMouseUp, point)
                        let panel = try require(ownedMenu(), "Paint fixture did not open \(name)")
                        let item = try require(menuRows(panel).first, "Missing first paint menu command")
                        let point = item.convert(NSPoint(x: item.bounds.midX, y: item.bounds.midY), to: nil)
                        let move = try require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                            eventNumber: 0, clickCount: 0, pressure: 0), "Missing paint menu hover event")
                        NSApp.sendEvent(move)
                        capture()
                        try save(name)
                        try key(53, "\u{1b}", in: panel)
                        try check(reader.selectedRange() == chosen, "Paint menu changed the selected text")
                    }
                    try menuPaint("answer-menu", at: NSPoint(x: selectedRect.midX, y: selectedRect.midY))
                    let footer = rect(try range("答复", last: true))
                    try menuPaint("footer-menu", at: NSPoint(x: footer.midX, y: footer.midY))
                }
                _ = window.makeFirstResponder(composer)
                capture()
                try save("inactive")
                try check(reader.selectedRange() == chosen, "Paint pass changed selection")
                var baselines: [CGFloat] = []
                lm.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, row, _ in
                    baselines.append(reader.textContainerOrigin.y + fragment.minY + lm.location(forGlyphAt: row.location).y)
                }
                var observation: [String: Any] = ["line": [line.minX, line.minY, line.width, line.height],
                                 "crop": [crop.minX, crop.minY, crop.width, crop.height],
                                 "glyphBox": [selectedRect.minX, selectedRect.minY, selectedRect.width, selectedRect.height],
                                 "baselines": baselines, "selection": [chosen.location, chosen.length],
                                 "stateMs": stateMs, "selectionMs": selectionMs, "heapBytes": selectedHeap,
                                 "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
                if let scrollFrame { observation["scrollFrame"] = [scrollFrame.minX, scrollFrame.minY, scrollFrame.width, scrollFrame.height] }
                if let railClass { observation["railClass"] = railClass }
                samples[name] = observation
            }
            let data = try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            withExtendedLifetime(controller) {}
            return
        }
        if CommandLine.arguments.contains("--selection-scope") {
            let cases = [
                ("question-1", "引文来源", true), ("answer-1", "观察记录", false),
                ("question-2", "复核这段", true), ("answer-2", "收到引用", false)
            ]
            func position(_ range: NSRange, fraction: CGFloat) -> NSPoint {
                let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
                return reader.convert(window.convertPoint(fromScreen: NSPoint(x: rect.minX + rect.width * fraction, y: rect.midY)), from: nil)
            }
            func reveal(_ range: NSRange) {
                reader.scrollRangeToVisible(range)
                content.layoutSubtreeIfNeeded()
            }
            var observations: [String: Any] = [:]
            for (name, phrase, _) in cases {
                let range = text.range(of: phrase)
                try check(range.location != NSNotFound, "Missing \(name) fixture")
                reveal(range)
                let first = position(NSRange(location: range.location, length: 1), fraction: 0.25)
                let last = position(NSRange(location: NSMaxRange(range) - 1, length: 1), fraction: 0.75)
                try check(reader.visibleRect.contains(first) && reader.visibleRect.contains(last), "Hidden selection at \(name)")
                let memory = heap(), start = DispatchTime.now().uptimeNanoseconds
                if ProcessInfo.processInfo.environment["TEXEED_SELECTION_DRAGS"] == "1" {
                    NSApp.postEvent(try mouse(.leftMouseDragged, last), atStart: false)
                    NSApp.postEvent(try mouse(.leftMouseUp, last), atStart: false)
                    try pointer(.leftMouseDown, first)
                } else {
                    _ = window.makeFirstResponder(reader)
                    reader.setSelectedRange(range)
                }
                try check(reader.selectedRange() == range, "\(name) did not select \(phrase): \(reader.selectedRange())")
                observations["select-" + name] = ["selection": [range.location, range.length],
                    "selectionMs": Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, "netHeapBytes": heap() - memory,
                    "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            }
            func checkMenu(_ name: String, at hit: String, retaining phrase: String, question: Bool, collapsed: Bool = false) throws {
                let hitRange = text.range(of: hit)
                try check(hitRange.location != NSNotFound, "Missing target for \(name)")
                reveal(hitRange)
                let sampleOffset = hitRange.location + min(1, hitRange.length - 1)
                let point = position(NSRange(location: sampleOffset, length: 1), fraction: 0.35)
                let windowPoint = reader.convert(point, to: nil)
                let target = content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint)
                try check(reader.visibleRect.contains(point) && target === reader,
                          "Wrong hit for \(name): \(String(describing: target)), \(point), \(reader.visibleRect)")
                let start = DispatchTime.now().uptimeNanoseconds
                let memory = heap()
                try pointer(.rightMouseDown, point)
                let pressed = reader.selectedRange()
                try pointer(.rightMouseUp, point)
                let panel = try require(ownedMenu(), "No \(name) menu at \(point), insertion \(reader.characterIndexForInsertion(at: point))")
                let ended = DispatchTime.now().uptimeNanoseconds
                let commands = Dictionary(uniqueKeysWithValues: menuRows(panel).compactMap { view in
                    view.accessibilityLabel().map { ($0, view.isAccessibilityEnabled()) }
                })
                let copy = commands[question ? "复制" : "复制所选"] == true
                let bookmark = commands[question ? "为所选内容添加标签" : "添加标签"] == true
                let selected = reader.selectedRange()
                let actual = copy ? reader.formattedSelectionForClipboard() ?? text.substring(with: selected) : nil
                if !before {
                    let range = text.range(of: phrase)
                    let expected = collapsed ? NSRange(location: range.location, length: 0) : range
                    try check(pressed == expected && copy != collapsed && bookmark != collapsed && (collapsed || actual == phrase),
                              "Wrong selection for \(name): \(pressed); expected \(expected), copy=\(actual ?? "<disabled>"), bookmark=\(bookmark)")
                }
                try key(53, "\u{1b}", in: panel)
                try check(window.firstResponder === reader && composer.string == "保留原稿", "Selection menu lost focus or draft")
                observations[name] = ["selection": [pressed.location, pressed.length], "copy": actual as Any? ?? NSNull(),
                                      "bookmark": bookmark, "openMs": Double(ended - start) / 1e6,
                                      "netHeapBytes": heap() - memory,
                                      "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            }
            for (name, phrase, isQuestion) in cases {
                if name == "question-2" {
                    _ = window.makeFirstResponder(composer)
                    if !before { try check((lm as? AIReadingLinkChrome)?.suppressInactiveSelection == true, "Inactive answer still paints its selection") }
                }
                try checkMenu(name, at: phrase, retaining: phrase, question: isQuestion)
            }
            let footerStamp = text.range(of: "答复", options: .backwards)
            reveal(footerStamp)
            let footerPoint = position(footerStamp, fraction: 0.5)
            let lastAnswer = reader.selectedRange()
            try pointer(.rightMouseDown, footerPoint)
            try pointer(.rightMouseUp, footerPoint)
            let footer = try require(ownedMenu(), "No footer menu on retained selection")
            try check(reader.selectedRange() == lastAnswer, "Footer open changed the last answer selection")
            if !before {
                let row = try require(menuRows(footer).first, "Missing footer action")
                let hover = try require(NSEvent.mouseEvent(with: .mouseMoved, location: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: footer.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0), "Missing footer hover")
                NSApp.sendEvent(hover)
                try check((lm as? AIReadingLinkChrome)?.suppressInactiveSelection == true, "Footer hover kept answer selection paint")
            }
            try key(53, "\u{1b}", in: footer)
            try pointer(.leftMouseDown, footerPoint)
            try pointer(.leftMouseUp, footerPoint)
            if !before {
                try check(reader.selectedRange() == lastAnswer && window.firstResponder === viewport,
                          "Left click in footer did not preserve selection and focus reading scroll view")
            }
            try checkMenu("question-1-outside", at: "这是", retaining: "引文来源", question: true)
            try checkMenu("answer-1-outside", at: "来源后记", retaining: "观察记录", question: false, collapsed: true)
            pane.applyTheme(dark: false)
            try checkMenu("question-2-after-theme", at: "复核这段", retaining: "复核这段", question: true)
            try checkMenu("answer-2-after-theme", at: "收到引用", retaining: "收到引用", question: false)
            try checkMenu("answer-2-outside", at: "本轮回答", retaining: "收到引用", question: false, collapsed: true)
            let data = try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            withExtendedLifetime(controller) {}
            return
        }
        var captures: [String: Any] = [:]
        var focusHandoffs: [String: Any] = [:]
        func recordFocus(_ name: String, panel: NSWindow, source: NSResponder) throws {
            guard CommandLine.arguments.contains("--menu-focus") else { return }
            let snapshot = ["openedOwnerKey": window.isKeyWindow, "openedPanelKey": panel.isKeyWindow,
                            "openedPanelCanBecomeKey": panel.canBecomeKey,
                            "openedSourceFocused": window.firstResponder === source]
            let answerRange = reader.selectedRange(), draftRange = composer.selectedRange()
            let draft = composer.string, y = viewport.contentView.bounds.minY
            let rows = menuRows(panel)
            let enabled = rows.filter { $0.isAccessibilityEnabled() }
            let first = try require(enabled.first, "Missing enabled row for \(name)")
            let location = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
            let mouse = try require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0), "Missing menu hover")
            let memory = heap(), start = DispatchTime.now().uptimeNanoseconds
            NSApp.sendEvent(mouse)
            let afterHover = DispatchTime.now().uptimeNanoseconds
            let hovered = ["hoverPanelKey": panel.isKeyWindow, "hoverPanelCanBecomeKey": panel.canBecomeKey,
                           "hoverFirstFocused": panel.firstResponder === first]
            if !before {
                try check(!snapshot["openedPanelCanBecomeKey"]! && snapshot["openedSourceFocused"]! &&
                          (!foreground || snapshot["openedOwnerKey"]! && !snapshot["openedPanelKey"]!),
                          "\(name) took focus on open: \(snapshot)")
                try check(hovered["hoverPanelCanBecomeKey"]! && hovered["hoverFirstFocused"]! && (!foreground || hovered["hoverPanelKey"]!),
                          "\(name) did not transfer focus to the hovered row: \(hovered)")
            }
            var index = 0
            for (code, char, flags, step) in [(UInt16(125), "\u{F701}", NSEvent.ModifierFlags(), 1),
                                              (48, "\t", [], 1), (48, "\t", .shift, -1)] {
                try key(code, char, flags: flags, in: panel)
                index = (index + step + enabled.count) % enabled.count
                try check(panel.firstResponder === enabled[index], "\(name) did not move to enabled row \(index)")
            }
            try key(53, "\u{1b}", in: panel)
            let finished = DispatchTime.now().uptimeNanoseconds
            let restored = window.firstResponder === source
            try check(ownedMenu() == nil && (before || restored) && (!foreground || window.isKeyWindow) &&
                      reader.selectedRange() == answerRange && composer.selectedRange() == draftRange &&
                      composer.string == draft && abs(viewport.contentView.bounds.minY - y) < 0.5,
                      "\(name) changed focus, selection, draft or viewport: focus restored=\(restored), " +
                      "answer=\(reader.selectedRange()), draft=\(composer.selectedRange()), offset=\(viewport.contentView.bounds.minY-y)")
            focusHandoffs[name] = ["open": snapshot, "hover": hovered, "restored": restored,
                "hoverMs": Double(afterHover - start) / 1e6, "navigationAndCloseMs": Double(finished - afterHover) / 1e6,
                "heapBytes": heap() - memory, "rows": rows.count,
                "visiblePaneViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
        }
        var menuTypography: [String: Any] = [:]
        func recordTypography(_ name: String, panel: NSWindow) throws {
            guard CommandLine.arguments.contains("--menu-typography"), let surface = panel.contentView else { return }
            surface.layoutSubtreeIfNeeded()
            var fields: [[String: Any]] = []
            for row in menuRows(panel) {
                for label in views(row).compactMap({ $0 as? NSTextField }) where !label.isHidden {
                    let string = label.attributedStringValue
                    let line = CTLineCreateWithAttributedString(string)
                    let runs = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).map { run -> [String: Any] in
                        let attributes = CTRunGetAttributes(run) as NSDictionary
                        let font = attributes[kCTFontAttributeName] as? NSFont
                        return ["font": font?.fontName ?? "", "points": font?.pointSize ?? 0, "glyphs": CTRunGetGlyphCount(run)]
                    }
                    let rect = panel.convertToScreen(label.convert(label.bounds, to: nil))
                    let top = panel.frame.maxY - rect.maxY
                    let leading = rect.minX - panel.frame.minX
                    let baseline = top + label.firstBaselineOffsetFromTop
                    let textOrigin = leading + label.alignmentRectInsets.left
                    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                    fields.append(["title": label.stringValue, "fontRuns": runs,
                                   "frame": [leading, top, rect.width, rect.height], "textOrigin": textOrigin, "baseline": baseline,
                                   "ink": [textOrigin + ink.minX, baseline - ink.maxY, ink.width, ink.height]])
                }
            }
            menuTypography[name] = fields
            if let image = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) {
                surface.cacheDisplay(in: surface.bounds, to: image)
                let root = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
                try image.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(name + ".png"))
            }
        }
        if !baseline || compareComposer {
            let expectedDraft = composer.string
            var samples: [String: Any] = [:]
            func composerPoint(_ location: Int) -> NSPoint {
                let glyph = composer.firstRect(forCharacterRange: NSRange(location: location, length: 1), actualRange: nil)
                return reader.convert(window.convertPoint(fromScreen: NSPoint(x: glyph.minX + glyph.width * 0.25, y: glyph.midY)),
                                      from: nil)
            }
            let cutCopyPaste = ["剪切(T)", "复制(C)", "粘贴(P)"]
            for (name, startInReader, original, click, expected) in [
                ("inside-selection", false, NSRange(location: 0, length: 2), 1, NSRange(location: 0, length: 2)),
                ("outside-selection", false, NSRange(location: 0, length: 2), 3, NSRange(location: 3, length: 0)),
                ("from-caret", false, NSRange(location: 3, length: 0), 1, NSRange(location: 1, length: 0)),
                ("from-answer", true, NSRange(location: 3, length: 0), 1, NSRange(location: 1, length: 0))
            ] {
                let previous = startInReader ? reader as NSTextView : composer
                _ = window.makeFirstResponder(previous)
                reader.setSelectedRange(selection)
                composer.setSelectedRange(original)
                let point = composerPoint(click)
                let inWindow = reader.convert(point, to: nil)
                try check(content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow) === composer,
                          "Composer sample missed its text view at \(name)")
                let memory = heap(), started = DispatchTime.now().uptimeNanoseconds, before = popups.count
                try pointer(.rightMouseDown, point)
                let openedOnPress = popups.count > before || ownedMenu() != nil
                let focusedOnPress = window.firstResponder === composer
                let selectionOnPress = composer.selectedRange()
                try pointer(.rightMouseUp, point)
                let panel = ownedMenu()
                let rows = panel.map(menuRows) ?? []
                let displayed = panel == nil ? popups.dropFirst(before).first?.labels ?? [] : rows.compactMap { $0.accessibilityLabel() }
                let opened = panel.map { _ in DispatchTime.now().uptimeNanoseconds } ?? popups.dropFirst(before).first?.time
                if !previousComposer {
                    try check(!openedOnPress && focusedOnPress && selectionOnPress == original,
                              "Composer press changed selection or missed focus at \(name): \(selectionOnPress), popup=\(openedOnPress)")
                    let menu = try require(panel, "Composer popup missing on release at \(name)")
                    try check(displayed == cutCopyPaste && composer.selectedRange() == expected && reader.selectedRange() == selection,
                              "Composer release changed the wrong selection at \(name): \(composer.selectedRange()), \(reader.selectedRange())")
                    try check(rows.prefix(2).allSatisfy { $0.isAccessibilityEnabled() == (expected.length > 0) },
                              "Wrong Cut and Copy state at \(name)")
                    try check(abs(menu.frame.width - 175.33) < 1 && abs(menu.frame.height - 77) < 1 &&
                              rows.allSatisfy { abs($0.frame.width - 162.33) < 0.6 && abs($0.frame.height - 22) < 0.6 },
                              "Wrong standard menu layout at \(name): \(menu.frame), \(rows.map(\.frame))")
                    let local = try require(rows.first, "Missing first command")
                    let rect = menu.convertToScreen(local.convert(local.bounds, to: nil))
                    try check(abs(rect.minX - menu.frame.minX - 4) < 0.6 && abs(menu.frame.maxY - rect.maxY - 3) < 0.6,
                              "Standard menu row starts at the wrong inset: \(rect), menu \(menu.frame)")
                    if name == "inside-selection" { try recordTypography("composer-edit", panel: menu) }
                    if name == "inside-selection", CommandLine.arguments.contains("--menu-focus") {
                        try recordFocus("composer", panel: menu, source: composer)
                    } else { try key(53, "\u{1b}", in: menu) }
                    try check(ownedMenu() == nil && window.firstResponder === composer, "Composer lost focus after Escape")
                }
                try await Task.sleep(for: .milliseconds(50))
                samples[name] = ["labels": displayed, "openedOnPress": openedOnPress, "focusedOnPress": focusedOnPress,
                                 "selectionOnPress": [selectionOnPress.location, selectionOnPress.length],
                                 "selectionOnRelease": [composer.selectedRange().location, composer.selectedRange().length],
                                 "openMs": opened.map { Double($0 - started) / 1e6 as Any } ?? NSNull(),
                                 "netHeapBytes": heap() - memory, "rowWidths": rows.map { $0.frame.width },
                                 "rowHeights": rows.map { $0.frame.height },
                                 "popupViews": panel?.contentView.map { views($0).count } ?? 0,
                                 "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            }
            if !previousComposer {
                let chosen = NSRange(location: 0, length: 2)
                composer.setSelectedRange(chosen)
                try key(109, "\u{F70D}", flags: .shift, in: window)
                let panel = try require(ownedMenu(), "Composer Shift+F10 did not show the menu")
                try check(menuRows(panel).compactMap { $0.accessibilityLabel() } == cutCopyPaste &&
                          composer.selectedRange() == chosen && window.firstResponder === composer,
                          "Composer keyboard menu moved its selection or focus")
                try key(53, "\u{1b}", in: panel)
            }
            try check(composer.string == expectedDraft, "Opening the composer menu changed the draft")
            captures["composer"] = samples
        }
        for width in [620, 430] {
            window.setContentSize(NSSize(width: width, height: 850))
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let line = text.paragraphRange(for: stamp)
            func rect(_ range: NSRange, entireLine: Bool) -> NSRect {
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let raw = entireLine ? lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                    : lm.boundingRect(forGlyphRange: glyphs, in: container)
                return raw.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
            }
            let row = rect(line, entireLine: true)
            let ink = rect(stamp, entireLine: false)
            let separator = rect(NSRange(location: NSMaxRange(line), length: 1), entireLine: true)
            let clip = viewport.contentView
            let area = row.union(separator)
            let center = NSPoint(x: clip.bounds.minX, y: area.midY - clip.bounds.height / 2)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: center, size: clip.bounds.size)).origin)
            viewport.reflectScrolledClipView(clip)
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(90))
            try check(reader.visibleRect.minY <= area.minY && reader.visibleRect.maxY >= area.maxY + 9,
                      "Footer not fully visible after settling at \(width): \(area), reader \(reader.visibleRect)")
            let paragraph = reader.textStorage?.attribute(.paragraphStyle, at: stamp.location, effectiveRange: nil) as? NSParagraphStyle
            let leading = reader.textContainerOrigin.x + (paragraph?.firstLineHeadIndent ?? 0)
            let local: [(String, NSPoint, Bool)] = [
                ("glyph", .init(x: ink.midX, y: ink.midY), true),
                ("tail", .init(x: row.minX + row.width * 0.73, y: row.midY), true),
                ("under", .init(x: leading + 12, y: separator.minY + separator.height * 0.48), true),
                ("line", .init(x: row.minX + row.width * 0.60, y: separator.maxY - 1), true),
                ("left", .init(x: leading - 8, y: row.midY), false),
                ("below", .init(x: row.minX + 60, y: separator.maxY + 9), false)
            ]
            var samples: [String: Any] = ["rect": [row.minX, row.minY, row.width, separator.maxY - row.minY]]
            _ = window.makeFirstResponder(reader)
            reader.setSelectedRange(selection)
            for (name, point, shouldOpen) in local {
                let before = popups.count
                let viewportY = viewport.contentView.bounds.minY
                let memory = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                var openedOnPress = false
                var hitOnPress = ""
                var pressMenus: [[String]] = []
                for kind in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                    try pointer(kind, point)
                    if kind == .rightMouseDown {
                        openedOnPress = popups.count > before || ownedMenu() != nil
                        let windowPoint = reader.convert(point, to: nil)
                        let hit = content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint)
                        hitOnPress = hit.map { String(describing: type(of: $0)) + " " + $0.accessibilityIdentifier() } ?? "nil"
                        pressMenus = popups.dropFirst(before).map(\.labels)
                        if let panel = ownedMenu() { pressMenus.append(menuRows(panel).compactMap { $0.accessibilityLabel() }) }
                    }
                }
                let menu = popups.count > before ? popups[before] : nil
                let panel = ownedMenu()
                let rows = panel.map(menuRows) ?? []
                let displayed = panel != nil ? rows.compactMap { $0.accessibilityLabel() } : menu?.labels ?? []
                let opened = panel.map { _ in DispatchTime.now().uptimeNanoseconds } ?? menu?.time
                if !baseline || compareComposer {
                    try check(!openedOnPress, "Menu opened on press at \(width) \(name), hit \(hitOnPress), reader \(reader.visibleRect), menus \(pressMenus)")
                    try check((panel != nil) == shouldOpen, "Wrong \(width) \(name) popup: \(displayed), at \(point), reader \(reader.visibleRect)")
                    if let panel {
                        try check(displayed == labels && rows.allSatisfy { $0.isAccessibilityEnabled() } && reader.selectedRange() == selection,
                                  "Footer menu or answer selection changed at \(name)")
                        try check(abs(panel.frame.width - 149.07) < 1 && abs(panel.frame.height - 85.72) < 1,
                                  "Footer menu frame \(panel.frame) differs from WPF")
                        if name == "glyph", width == 620 { try recordTypography("reply-footer", panel: panel) }
                        if width == 620, name == "glyph", CommandLine.arguments.contains("--menu-focus") {
                            try recordFocus("footer-from-answer", panel: panel, source: reader)
                        } else { try key(53, "\u{1b}", in: panel) }
                        try check(ownedMenu() == nil && window.firstResponder === reader, "Escape did not return focus to reader")
                    }
                }
                try check(abs(viewport.contentView.bounds.minY - viewportY) < 0.5, "Reading shifted at \(name)")
                try await Task.sleep(for: .milliseconds(50))
                samples[name] = ["labels": displayed, "openMs": opened.map { Double($0 - start) / 1e6 as Any } ?? NSNull(),
                                 "netHeapBytes": heap() - memory, "selection": reader.selectedRange().length,
                                 "openedOnPress": openedOnPress, "rowHeights": rows.map { $0.frame.height },
                                 "popupViews": panel?.contentView.map { views($0).count } ?? 0,
                                 "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
                reader.setSelectedRange(selection)
            }
            if !baseline || compareComposer {
                _ = window.makeFirstResponder(composer)
                let chosen = NSRange(location: 0, length: 2)
                composer.setSelectedRange(chosen)
                var focusSamples: [String: Any] = [:]
                for (name, point, shouldOpen) in local {
                    reader.setSelectedRange(selection)
                    try pointer(.rightMouseDown, point)
                    try check(ownedMenu() == nil && window.firstResponder === composer, "Footer press stole composer focus at \(width) \(name)")
                    let answerOnPress = reader.selectedRange()
                    try pointer(.rightMouseUp, point)
                    try check((ownedMenu() != nil) == shouldOpen && window.firstResponder === composer &&
                              composer.selectedRange() == chosen,
                              "Footer release altered composer or answer selection at \(width) \(name)")
                    if !previousComposer || shouldOpen {
                        try check(answerOnPress == selection && reader.selectedRange() == selection,
                                  "Footer \(name) at \(width) changed answer selection: \(answerOnPress), \(reader.selectedRange())")
                    }
                    focusSamples[name] = ["selectionOnPress": answerOnPress.length, "selectionOnRelease": reader.selectedRange().length]
                    if let panel = ownedMenu() {
                        if width == 620, name == "glyph", CommandLine.arguments.contains("--menu-focus") {
                            try recordFocus("footer-from-composer", panel: panel, source: composer)
                        } else { try key(53, "\u{1b}", in: panel) }
                    }
                    try check(window.firstResponder === composer, "Footer dismissal moved composer focus at \(width) \(name)")
                }
                samples["composerFocus"] = focusSamples
            }
            if !baseline {
                _ = window.makeFirstResponder(reader)
                reader.setSelectedRange(NSRange(location: line.location, length: 0))
                try key(109, "\u{F70D}", flags: .shift, in: window)
                let panel = try require(ownedMenu(), "Focused footer did not open from keyboard")
                try check(menuRows(panel).compactMap { $0.accessibilityLabel() } == labels, "Wrong focused footer commands")
                try key(53, "\u{1b}", in: panel)
            }
            captures[String(width)] = samples
        }
        if !baseline {
            func readingPoint(_ value: String) throws -> NSPoint {
                let range = text.range(of: value)
                try check(range.location != NSNotFound, "Missing fixture \(value)")
                reader.scrollRangeToVisible(range)
                content.layoutSubtreeIfNeeded()
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = lm.boundingRect(forGlyphRange: glyphs, in: container)
                return NSPoint(x: rect.midX + reader.textContainerOrigin.x, y: rect.midY + reader.textContainerOrigin.y)
            }
            let body = try readingPoint("正文")
            reader.setSelectedRange(selection)
            try pointer(.rightMouseDown, body)
            try check(reader.selectedRange().length == 0 && ownedMenu() == nil, "Answer selection did not change on the press alone")
            try pointer(.rightMouseUp, body)
            let answerPanel = try require(ownedMenu(), "Body menu missing on release")
            let answerRows = menuRows(answerPanel)
            try check(answerRows.compactMap { $0.accessibilityLabel() } == [
                "批注到当前会话", "开辟新会话", "添加标签", "复制所选", "复制所在段落", "整理这一段", "请 AI 改这一轮", "编辑历史"
            ], "Wrong body commands")
            try check(answerRows.map { $0.isAccessibilityEnabled() } == [true, false, false, false, true, true, true, true],
                      "Wrong body menu enabled states")
            try check(abs(answerPanel.frame.width - 155.20) < 1 && abs(answerPanel.frame.height - 216.92) < 1, "Wrong cold body frame")
            try recordTypography("answer", panel: answerPanel)
            try key(125, "\u{F701}", in: answerPanel)
            try key(125, "\u{F701}", in: answerPanel)
            try check(answerPanel.firstResponder === answerRows[4], "Down did not skip disabled rows")
            try key(48, "\t", in: answerPanel)
            try check(answerPanel.firstResponder === answerRows[5], "Tab did not cross the separator")
            try key(53, "\u{1b}", in: answerPanel)
            if CommandLine.arguments.contains("--menu-focus") {
                reader.setSelectedRange(selection)
                let selectedBody = try readingPoint("收到引用")
                try pointer(.rightMouseDown, selectedBody)
                try pointer(.rightMouseUp, selectedBody)
                try recordFocus("answer", panel: require(ownedMenu(), "No answer focus popup"), source: reader)
            }
            let question = try readingPoint("这段引文")
            try pointer(.leftMouseDown, question, flags: .control)
            try check(ownedMenu() == nil, "Control-click opened before release")
            try pointer(.leftMouseUp, question, flags: .control)
            let questionPanel = try require(ownedMenu(), "Control-click question menu missing")
            let questionRows = menuRows(questionPanel)
            try check(questionRows.compactMap { $0.accessibilityLabel() } == ["为所选内容添加标签", "复制", "全选"],
                      "Wrong question commands")
            try check(questionRows.map { $0.isAccessibilityEnabled() } == [false, false, true], "Wrong question menu enabled states")
            try check(abs(questionPanel.frame.width - 178) < 1 && abs(questionPanel.frame.height - 85.72) < 1, "Wrong question frame")
            try recordTypography("question", panel: questionPanel)
            try key(125, "\u{F701}", in: questionPanel)
            try key(36, "\r", in: questionPanel)
            try check(ownedMenu() == nil && text.substring(with: reader.selectedRange()) == "请复核这段引文。", "Enter did not select only the question")
            if CommandLine.arguments.contains("--menu-focus") {
                let questionSelection = reader.selectedRange()
                for (name, origin) in [("question-from-window", window as NSResponder), ("question-from-composer", composer as NSResponder)] {
                    try check(window.makeFirstResponder(origin === window ? nil : origin) && window.firstResponder === origin,
                              "Could not focus the original responder for \(name)")
                    try pointer(.rightMouseDown, question)
                    let focusedOnPress = window.firstResponder === reader
                    if !before {
                        try check(focusedOnPress && reader.selectedRange() == questionSelection && ownedMenu() == nil,
                                  "Question press did not focus its text with the original selection for \(name)")
                    }
                    try pointer(.rightMouseUp, question)
                    let panel = try require(ownedMenu(), "No question focus popup for \(name)")
                    try recordFocus(name, panel: panel, source: before && !focusedOnPress ? origin : reader)
                }
            }
            reader.scrollRangeToVisible(stamp)
            reader.setSelectedRange(NSRange(location: stamp.location, length: 0))
            _ = window.makeFirstResponder(reader)
            var target: String?
            let edit = pane.onEditAnswer
            pane.onEditAnswer = { id, location in
                if location == nil { target = id }
                edit?(id, location)
            }
            try key(109, "\u{F70D}", flags: .shift, in: window)
            let panel = try require(ownedMenu(), "Missing native command menu")
            try key(125, "\u{F701}", in: panel)
            try key(36, "\r", in: panel)
            try check(target == "context-citing", "Footer did not invoke whole-turn editing")
            func openedEditor() -> Bool {
                views(pane).compactMap { $0 as? AIRevisionPanel }.contains { $0.revision.turnId == "context-citing" }
            }
            for _ in 0..<150 where !openedEditor() { try await Task.sleep(for: .milliseconds(25)) }
            try check(openedEditor(), "Whole-turn editing did not mount its native editor")
        }
        try check(composer.string == "保留原稿", "Footer menu changed draft")
        if !menuTypography.isEmpty { captures["menuTypography"] = menuTypography }
        if !focusHandoffs.isEmpty { captures["focusHandoffs"] = focusHandoffs }
        let result = try JSONSerialization.data(withJSONObject: captures, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
