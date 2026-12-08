import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let menuID = "TeXeed.AI.ReadingMenuPopup"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let report = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--baseline")
        let measure = CommandLine.arguments.contains("--measure")
        // 保持 KUMA 0.6.23 对照所用的 332 点表内裁剪口。
        let paneWidth: CGFloat = baseline ? 467 : 445
        let window = ProbeWindow(contentRect: NSRect(x: -2600, y: -2400, width: paneWidth, height: 720),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = try need(window.contentView, "workspace host")
        let pane = AIWorkspaceView(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        defer { withExtendedLifetime(controller) {} }
        controller.show(root: CommandLine.arguments[1], selecting: "root")
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "answer reader")
        let outer = try need(reader.enclosingScrollView, "answer viewport")
        let composer = try need(views(pane).compactMap { $0 as? AIComposer }.first, "composer")

        func findTable() -> (AIReadingTable, NSRange)? {
            guard let storage = reader.textStorage else { return nil }
            var found: (AIReadingTable, NSRange)?
            storage.enumerateAttribute(.texeedEmbeddedTable, in: NSRange(location: 0, length: storage.length)) { item, range, stop in
                if let result = (item as? NSTextView)?.enclosingScrollView as? AIReadingTable {
                    found = (result, range)
                    stop.pointee = true
                }
            }
            return found
        }

        let (table, anchor) = try await until("table restored", findTable)
        let cell = try need(table.textView as? AIReadingTextView, "cell reader")
        let rail = try need(table.horizontalScroller as? AIReadingScrollbar, "wide table rail")
        let storage = try need(cell.textStorage, "cell storage")
        func rect(_ range: NSRange, in view: NSTextView) throws -> NSRect {
            try check(range.location != NSNotFound, "requested glyph is missing")
            let manager = try need(view.layoutManager, "layout manager")
            let container = try need(view.textContainer, "layout container")
            manager.ensureLayout(forCharacterRange: range)
            return manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                        in: container).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        }
        func placeTable() throws {
            let box = try rect(anchor, in: reader)
            let clip = outer.contentView
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
            let visible = NSRect(origin: NSPoint(x: 0, y: box.minY - 150), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(visible).origin)
            outer.reflectScrolledClipView(clip)
            pane.layoutSubtreeIfNeeded()
        }
        try placeTable()
        let formulaRange = try await until("table formula rendered") {
            guard table.superview != nil else { return nil as NSRange? }
            var header: NSRange?
            storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let formula = value as? AIFormulaGroup, formula.specification.source == "(c_0,c_1,c_2,c_3)", formula.isResolved {
                    header = range
                    stop.pointee = true
                }
            }
            return header
        }
        let old = (cell.string as NSString).range(of: "比较输入 ")
        let priorProse = (reader.string as NSString).range(of: "表前正文。")
        let composerDraft = composer.string
        let initiallyActive = NSApp.isActive
        let maxX = table.documentWidth - table.contentView.bounds.width
        try check(abs(table.contentView.bounds.width - 332) < 0.05, "reference table viewport changed")
        let total = storage.length

        func point(_ range: NSRange, in view: NSTextView) throws -> NSPoint {
            let box = try rect(range, in: view)
            return view.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        }
        func send(_ type: NSEvent.EventType, _ at: NSPoint, window target: NSWindow? = nil) throws {
            let target = target ?? window
            let event = try need(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1), "pointer event")
            NSApp.sendEvent(event)
        }
        func key(_ code: UInt16, _ character: String, to target: NSWindow) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "menu key")
            NSApp.sendEvent(event)
        }
        func menu() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == menuID && $0.isVisible }
        }
        func focus() -> String {
            if window.firstResponder === cell { return "table" }
            if window.firstResponder === reader { return "answer" }
            if window.firstResponder === composer { return "composer" }
            return "other"
        }
        func stage(_ name: String) -> [String: Any] {
            let range = cell.selectedRange()
            return ["event": name, "selection": [range.location, range.length], "focus": focus(),
                    "menu": menu() != nil, "takesFocus": menu()?.canBecomeKey ?? false,
                    "x": table.contentView.bounds.minX, "y": outer.contentView.bounds.minY,
                    "ownerVisible": window.isVisible,
                    "children": (window.childWindows ?? []).map { $0.accessibilityIdentifier() }]
        }
        func itemPoint(_ popup: NSWindow, label: String) throws -> NSPoint {
            let row = try need(popup.contentView.flatMap { views($0).first { $0.accessibilityLabel() == label } }, "menu row " + label)
            return row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        }

        let startHeap = heap()
        let beginning = ContinuousClock.now
        var cases: [String: [[String: Any]]] = [:]
        var synchronous: Double = 0
        var commonEvents = 0.0
        var commonHeap = 0
        let full = NSRange(location: 0, length: total)
        let empty = NSRange(location: 0, length: 0)
        let testCases = ["plain", "inside", "outside", "formula", "blank", "to-prose", "to-composer",
                         "rail-track", "rail-thumb", "right-first", "right-first-formula", "right-first-release-right"]
        for name in testCases {
            try placeTable()
            let requestedX = name == "right-first-formula" ? maxX - 50 : name == "formula" || name == "blank" ? maxX : 90
            table.scrollHorizontally(to: requestedX)
            let startX = table.contentView.bounds.minX
            let startY = outer.contentView.bounds.minY
            let starting = ["inside", "outside"].contains(name) ? old : empty
            cell.setSelectedRange(starting)
            _ = window.makeFirstResponder(composer)
            if name == "to-composer" { composer.setSelectedRange(NSRange(location: 0, length: 2)) }
            let at: NSPoint
            if name.contains("formula") {
                at = try point(formulaRange, in: cell)
            } else if name == "outside" {
                let range = (cell.string as NSString).range(of: "下一项")
                at = try point(range, in: cell)
            } else if name == "blank" {
                let box = try rect(formulaRange, in: cell)
                at = cell.convert(NSPoint(x: table.contentView.bounds.maxX - 4, y: box.midY), to: nil)
            } else if name == "rail-track" || name == "rail-thumb" {
                let x = name == "rail-thumb" ? rail.rect(for: .knob).midX : rail.bounds.width - 10
                at = rail.convert(NSPoint(x: x, y: rail.bounds.midY), to: nil)
            } else {
                at = try point(NSRange(location: old.location + 1, length: 1), in: cell)
            }
            let releasedAt: NSPoint
            if name == "to-prose" { releasedAt = try point(priorProse, in: reader) }
            else if name == "to-composer" { releasedAt = composer.convert(NSPoint(x: 18, y: 12), to: nil) }
            else { releasedAt = at }
            let started = ContinuousClock.now
            var trace: [[String: Any]] = []
            func capture(_ label: String) {
                if !measure { trace.append(stage(label)) }
            }
            capture("initial")
            try send(.rightMouseDown, at)
            capture("down")
            let isRail = name.hasPrefix("rail")
            let chord = name.hasPrefix("right-first")
            let downSelection: NSRange
            switch name {
            case "inside": downSelection = old
            case "outside": downSelection = NSRange(location: old.location, length: 0)
            case "formula", "right-first-formula": downSelection = formulaRange
            default: downSelection = empty
            }
            if !baseline {
                try check(cell.selectedRange() == downSelection, "\(name) changed selection on press: \(trace)")
                try check(focus() == (isRail ? "answer" : "table") && menu() == nil, "\(name) press: \(trace)")
            }
            if chord {
                try send(.leftMouseDown, at)
                let destination = NSPoint(x: at.x - 46, y: at.y + 21)
                try send(.leftMouseDragged, destination)
                capture("chord")
                let rightFirst = name == "right-first-release-right"
                try send(rightFirst ? .rightMouseUp : .leftMouseUp, destination)
                try send(rightFirst ? .leftMouseUp : .rightMouseUp, destination)
                if !baseline {
                    let expectedX = min(maxX, startX + 46)
                    try check(menu() == nil && cell.selectedRange() == downSelection &&
                        abs(table.contentView.bounds.minX - expectedX) < 0.08 &&
                        abs(outer.contentView.bounds.minY - startY - 21) < 0.08, "\(name) chord or release: \(trace)")
                }
            } else {
                if releasedAt != at { try send(.rightMouseDragged, releasedAt) }
                try send(.rightMouseUp, releasedAt)
                capture("up")
                if !baseline {
                    let expected = name.hasPrefix("to-") ? empty : name == "inside" || name == "formula" ? downSelection : full
                    try check(cell.selectedRange() == expected, "\(name) changed selection on release: \(trace)")
                    let expectedX = expected == full && !isRail ? maxX : startX
                    try check(abs(table.contentView.bounds.minX - expectedX) < 0.08 &&
                        abs(outer.contentView.bounds.minY - startY) < 0.08, "\(name) scrolled unexpectedly: \(trace)")
                    try check(menu()?.canBecomeKey == false && menu()?.parent === window && focus() == (isRail ? "answer" : "table"),
                              "\(name) menu opened with wrong owner or focus: \(trace)")
                    if expected == full {
                        let copied = cell.formattedSelectionForClipboard() ?? ""
                        try check(copied.contains("$(1,0,0,-1)$") && !copied.contains("|"), "unexpected table clipboard")
                    }
                }
                if let popup = menu() {
                    let row = isRail ? "滚动至此" : name == "to-composer" ? "复制" : "批注到当前会话"
                    if let p = try? itemPoint(popup, label: row) { try send(.mouseMoved, p, window: popup) }
                    capture("hover")
                    if !baseline {
                        try check(popup.canBecomeKey && (popup.firstResponder as? NSView)?.accessibilityLabel() == row,
                                  "\(name) did not transfer focus to the hovered row: \(trace)")
                    }
                    try key(53, "\u{1b}", to: popup)
                    capture("escape")
                    if !baseline {
                        try check(menu() == nil && focus() == (isRail ? "answer" : "table"), "\(name) Escape focus: \(trace)")
                    }
                }
            }
            capture("end")
            if !measure { cases[name] = trace }
            synchronous += ms(started)
            if name == "blank" {
                commonEvents = synchronous
                commonHeap = heap() - startHeap
            }
            await Task.yield()
        }
        var railCommands: [[String: Any]] = []
        if !baseline && !measure {
            let labels = ["滚动至此", "左边缘", "右边缘", "向左翻页", "向右翻页", "向左滚动", "向右滚动"]
            let rowY: [CGFloat] = [5, 48.125, 86.250, 129.375, 167.500, 210.625, 248.750]
            let middle = maxX / 2
            for (start, railX, expected) in [
                (0 as CGFloat, 245 as CGFloat, [341.675, 0, maxX, 0, 332, 0, 16]),
                (middle, 260, [maxX, 0, maxX, 0, maxX, middle - 16, middle + 16]),
                (maxX, 68, [0, 0, maxX, maxX - 332, maxX, maxX - 16, maxX])
            ] {
                for (index, label) in labels.enumerated() {
                    table.scrollHorizontally(to: start)
                    cell.setSelectedRange(empty)
                    let y = outer.contentView.bounds.minY
                    let track = rail.convert(NSPoint(x: railX, y: rail.bounds.midY), to: nil)
                    try send(.rightMouseDown, track)
                    try send(.rightMouseUp, track)
                    let popup = try need(menu(), "scroll command menu")
                    let row = try need(popup.contentView.flatMap { views($0).first { $0.accessibilityLabel() == label } }, "rail command " + label)
                    let box = row.convert(row.bounds, to: popup.contentView)
                    try check(abs(popup.frame.width - 118) < 0.05 && abs(popup.frame.height - 292) < 0.05 &&
                              abs(box.minX - 5) < 0.05 && abs(box.width - 108) < 0.05 && abs(box.height - 38.125) < 0.05 &&
                              abs(popup.frame.height - box.maxY - rowY[index]) < 0.05, "rail menu geometry: \(popup.frame) \(box)")
                    let p = try itemPoint(popup, label: label)
                    try send(.mouseMoved, p, window: popup)
                    try send(.leftMouseDown, p, window: popup)
                    try send(.leftMouseUp, p, window: popup)
                    let offset = table.contentView.bounds.minX
                    try check(menu() == nil && focus() == "answer" && abs(offset - expected[index]) < 0.06 &&
                              outer.contentView.bounds.minY == y, "\(label) from \(start) reached \(offset), expected \(expected[index])")
                    railCommands.append(["label": label, "start": start, "end": offset, "row": [5, rowY[index], 108, 38.125]])
                }
            }
            var reference: AIAnswerSelection?
            pane.onFollowUp = { reference = $0 }
            cell.setSelectedRange(empty)
            table.scrollHorizontally(to: 90)
            let p = try point(NSRange(location: old.location + 1, length: 1), in: cell)
            try send(.rightMouseDown, p)
            try send(.rightMouseUp, p)
            let popup = try need(menu(), "whole table reference menu")
            let followUp = try itemPoint(popup, label: "开辟新会话")
            try send(.mouseMoved, followUp, window: popup)
            try send(.leftMouseDown, followUp, window: popup)
            try send(.leftMouseUp, followUp, window: popup)
            try check(reference?.quote == table.originalSource && reference?.quote.contains("|---|") == true,
                      "full-table references lost their Markdown")
        }
        try await Task.sleep(for: .milliseconds(520))
        try check(composer.string == composerDraft, "test changed the draft")
        try check(NSApp.isActive == initiallyActive, "AppKit activation changed from \(initiallyActive) to \(NSApp.isActive)")
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return ["cases": cases, "railCommands": railCommands, "eventsMs": synchronous, "settledMs": ms(beginning), "heapBytes": heap() - startHeap,
                "commonEventsMs": commonEvents, "commonHeapBytes": commonHeap,
                "views": visible.count, "controls": visible.filter { $0 is NSControl }.count, "maxX": maxX]
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func heap() -> Int {
        var sample = malloc_statistics_t()
        malloc_zone_statistics(nil, &sample)
        return Int(sample.size_in_use)
    }

    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    static func need<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(errorDescription: description) }
        return value
    }

    static func check(_ condition: @autoclosure () -> Bool, _ description: @autoclosure () -> String) throws {
        if !condition() { throw Failure(errorDescription: description()) }
    }

    static func until<T>(_ description: String, _ find: () -> T?) async throws -> T {
        for _ in 0..<520 {
            if let value = find() { return value }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure(errorDescription: description)
    }
}
