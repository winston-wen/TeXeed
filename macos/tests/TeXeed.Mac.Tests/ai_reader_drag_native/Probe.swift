import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let draft = "保留双键拖动前的草稿"

    static func main() {
        let app = NSApplication.shared
        guard app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run()
                let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: encoded, as: UTF8.self))
                exit(0)
            } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let baseline = CommandLine.arguments.contains("--baseline")
        let window = ProbeWindow(contentRect: NSRect(x: -2600, y: -2400, width: 980, height: 700),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "Missing content view")
        let pane = AIWorkspaceView(frame: content.bounds)
        pane.autoresizingMask = [.width, .height]
        content.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        defer { withExtendedLifetime(controller) {} }
        controller.show(root: CommandLine.arguments[1], selecting: "drag")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let outer = try require(reader.enclosingScrollView, "Missing outer scroll")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first {
            $0.accessibilityLabel() == "AI 对话输入"
        }, "Missing composer")
        try await until("fixture and saved draft") {
            pane.layoutSubtreeIfNeeded()
            return reader.string.contains("图像前标杆。") && composer.string == Self.draft
        }

        func place(_ clip: NSClipView, origin: NSPoint) {
            if clip === outer.contentView {
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: outer)
            }
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        func findLine(_ text: String, in view: NSTextView) throws -> NSRect {
            let range = (view.string as NSString).range(of: text)
            try check(range.location != NSNotFound, "Missing marker " + text)
            let manager = try require(view.layoutManager, "Missing text layout")
            let container = try require(view.textContainer, "Missing text container")
            manager.ensureLayout(forCharacterRange: range)
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        }

        func reveal(_ marker: String) async throws {
            pane.layoutSubtreeIfNeeded()
            let box = try findLine(marker, in: reader)
            place(outer.contentView, origin: NSPoint(x: 0, y: max(0, box.minY - 140)))
            try await Task.sleep(for: .milliseconds(120))
        }

        @MainActor func perform(_ surface: String, local: NSScrollView?, point: NSPoint,
                               marker: NSView, position: NSPoint, rightFirst: Bool, rightReleasedFirst: Bool,
                               selection: AIReadingTextView? = nil, expectsInitialRightSelection: Bool = false,
                               forceTracking: Bool = false) throws -> [String: Any] {
            let initial = NSPoint(x: local?.contentView.bounds.minX ?? 0, y: outer.contentView.bounds.minY)
            let initialMark = marker.convert(position, to: nil)
            let selectionAtStart = selection?.selectedRange()
            let to = NSPoint(x: point.x - 64, y: point.y + 40)
            let reversal = NSPoint(x: to.x + 26, y: to.y - 18)
            let leftStart: NSEvent.EventType = rightFirst ? .rightMouseDown : .leftMouseDown
            let rightStart: NSEvent.EventType = rightFirst ? .leftMouseDown : .rightMouseDown
            let firstUp: NSEvent.EventType = rightReleasedFirst ? .rightMouseUp : .leftMouseUp
            let lastUp: NSEvent.EventType = rightReleasedFirst ? .leftMouseUp : .rightMouseUp
            let requests: [(NSEvent.EventType, NSPoint)] = [
                (leftStart, point), (rightStart, point), (.leftMouseDragged, to),
                (.leftMouseDragged, reversal), (firstUp, reversal),
                (rightReleasedFirst ? .leftMouseDragged : .rightMouseDragged,
                 NSPoint(x: reversal.x - 25, y: reversal.y + 12)), (lastUp, reversal)
            ]
            let start = ProcessInfo.processInfo.systemUptime
            for (index, request) in requests.enumerated() {
                let event = try require(NSEvent.mouseEvent(with: request.0, location: request.1, modifierFlags: [],
                    timestamp: start + Double(index) / 1000, windowNumber: window.windowNumber, context: nil,
                    eventNumber: index + 1, clickCount: 1, pressure: 1), "Missing native mouse event")
                window.postEvent(event, atStart: false)
            }
            var states: [[String: Any]] = []
            var offsets: [Int: NSPoint] = [:]
            var positions: [Int: NSPoint] = [:]
            var cursors: [Int: Bool] = [:]
            var selectionAtSecondPress: NSRange?
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .leftMouseDragged,
                                               .rightMouseDragged, .leftMouseUp, .rightMouseUp]
            while let event = NSApp.nextEvent(matching: mask, until: .distantPast, inMode: .default, dequeue: true) {
                guard event.window === window else { continue }
                window.sendEvent(event)
                let i = event.eventNumber
                if forceTracking, i == 1, event.type == .leftMouseDown,
                   NSApp.nextEvent(matching: .rightMouseDown, until: .distantPast, inMode: .default, dequeue: false) != nil {
                    // The offscreen window can skip native delivery to its
                    // responder. Explicitly enter that real TextKit tracker.
                    selection?.mouseDown(with: event)
                }
                if rightFirst, i == 1 { selectionAtSecondPress = selection?.selectedRange() }
                let offset = NSPoint(x: (local?.contentView.bounds.minX ?? 0) - initial.x,
                                     y: outer.contentView.bounds.minY - initial.y)
                let mark = marker.convert(position, to: nil)
                let movement = NSPoint(x: mark.x - initialMark.x, y: mark.y - initialMark.y)
                let grabbing = NSCursor.current === AIReadingPointer.grabbing.cursor
                offsets[i] = offset
                positions[i] = movement
                cursors[i] = grabbing
                states.append(["event": i, "offset": [offset.x, offset.y], "visibleMark": [movement.x, movement.y], "grabbing": grabbing])
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            if !baseline {
                let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
                let chain = sequence(first: hit, next: { $0?.superview }).prefix(while: { $0 != nil })
                    .compactMap { $0.map { String(describing: type(of: $0)) } }.joined(separator: "/")
                try check(cursors[3] == true, "No grab on \(surface), right first \(rightFirst), point \(point), hit \(chain), states \(states)")
                let moved = try require(offsets[3], "Missing move after both presses on " + surface)
                let reversed = try require(offsets[4], "Missing drag reversal on " + surface)
                let firstMark = try require(positions[3], "Missing visible marker after movement")
                let lastMark = try require(positions[4], "Missing visible marker after reversal")
                try near(moved, NSPoint(x: local == nil ? 0 : 64, y: 40), surface + " drag")
                try near(reversed, NSPoint(x: local == nil ? 0 : 38, y: 22), surface + " reverse")
                try near(firstMark, NSPoint(x: local == nil ? 0 : -64, y: 40), surface + " visible mark")
                try near(lastMark, NSPoint(x: local == nil ? 0 : -38, y: 22), surface + " visible reversed mark")
                try check((cursors[2] ?? cursors[1]) == true && cursors[3] == true &&
                          cursors[5] == false && cursors[7] == false, "Incorrect cursor at a press or release: \(states)")
                for i in 5...7 {
                    try check(offsets[i] == reversed, "Movement after releasing one button: \(states)")
                }
                try check(NSApp.modalWindow == nil, "Chord opened a modal viewer")
                try check(window.childWindows?.contains {
                    $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup"
                } != true, "Chord opened a context menu")
                if expectsInitialRightSelection {
                    try check((selectionAtSecondPress?.length ?? 0) > 0 && selection?.selectedRange() == selectionAtSecondPress,
                              "Right press's hit selection was lost")
                }
                if forceTracking {
                    try check(cursors[2] == nil && selection?.selectedRange() == selectionAtStart,
                              "Native left selection tracking failed to hand over the press or retain the selection")
                }
            }
            return ["surface": surface, "rightFirst": rightFirst, "rightReleasedFirst": rightReleasedFirst,
                    "states": states, "elapsedMilliseconds": elapsed]
        }

        let heapBefore = heap()
        let start = ProcessInfo.processInfo.systemUptime
        var samples: [[String: Any]] = []
        try await reveal("普通正文标杆。")
        try await until("initial wide table") { views(pane).contains { ($0 as? AIReadingTable)?.hasHorizontalScroller == true } }
        let initialTable = try require(views(pane).compactMap { $0 as? AIReadingTable }.first, "Missing table")
        let tableBox = reader.convert(initialTable.bounds, from: initialTable)
        let tableOrigin = NSPoint(x: 0, y: max(0, tableBox.minY - 140))
        for (rightFirst, rightReleased) in [(true, false), (false, true), (true, true), (false, false)] {
            place(outer.contentView, origin: tableOrigin)
            try await until("visible wide table after reposition") {
                views(pane).contains { ($0 as? AIReadingTable)?.hasHorizontalScroller == true && !$0.visibleRect.isEmpty }
            }
            let table = try require(views(pane).compactMap { $0 as? AIReadingTable }.first { $0.hasHorizontalScroller },
                                    "Missing wide table after reposition")
            pane.layoutSubtreeIfNeeded()
            place(table.contentView, origin: .zero)
            let cell = try findLine("本列可见文字 2", in: table.textView)
            let frame = table.contentView.visibleRect
            let point = table.contentView.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            samples.append(try perform("wide-table", local: table, point: point, marker: table.textView,
                                       position: NSPoint(x: cell.midX, y: cell.midY),
                                       rightFirst: rightFirst, rightReleasedFirst: rightReleased))
        }
        try await reveal("公式前标杆。")
        try await until("mounted long display formula") {
            views(pane).contains { $0 is AIReadingFormulaScrollView && !$0.visibleRect.isEmpty }
        }
        let formula = try require(views(pane).compactMap { $0 as? AIReadingFormulaScrollView }.first { !$0.visibleRect.isEmpty },
                                  "Missing wide display formula")
        place(formula.contentView, origin: .zero)
        let box = formula.contentView.bounds
        let formulaPoint = formula.contentView.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        let formulaMarker = try require(formula.documentView, "Missing formula canvas")
        samples.append(try perform("wide-formula", local: formula, point: formulaPoint, marker: formulaMarker,
            position: .zero, rightFirst: true, rightReleasedFirst: false, selection: reader, expectsInitialRightSelection: true))

        try await reveal("图像前标杆。")
        try await until("mounted picture") { views(reader).contains { $0 is AIReadingPictureSurface && !$0.visibleRect.isEmpty } }
        let photo = try require(views(reader).compactMap { $0 as? AIReadingPictureSurface }.first { !$0.visibleRect.isEmpty },
                                "Missing answer picture")
        let photoFrame = photo.frame
        let photoPoint = reader.convert(NSPoint(x: photoFrame.midX, y: photoFrame.midY), to: nil)
        samples.append(try perform("image", local: nil, point: photoPoint, marker: reader,
            position: NSPoint(x: photoFrame.midX, y: photoFrame.midY), rightFirst: true, rightReleasedFirst: true,
            selection: reader, expectsInitialRightSelection: true))

        let tail = try findLine("图像下方 1。", in: reader)
        let textPoint = reader.convert(NSPoint(x: tail.midX, y: tail.midY), to: nil)
        reader.setSelectedRange((reader.string as NSString).range(of: "图像下方 1。"))
        samples.append(try perform("prose", local: nil, point: textPoint, marker: reader,
            position: NSPoint(x: tail.midX, y: tail.midY), rightFirst: false, rightReleasedFirst: true,
            selection: reader, forceTracking: true))

        let dragTime = samples.compactMap { $0["elapsedMilliseconds"] as? Double }.reduce(0, +)
        try await Task.sleep(for: .milliseconds(180))
        try check(composer.string == draft, "Unsent draft changed")
        try check(!NSApp.isActive, "Native probe activated the app")
        let visible = views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        return ["dragMilliseconds": dragTime, "settledMilliseconds": (ProcessInfo.processInfo.systemUptime - start) * 1000,
                "netLiveHeapBytes": heap() - heapBefore, "visibleViews": visible.count,
                "visibleControls": visible.filter { $0 is NSControl }.count, "samples": samples]
    }

    static func heap() -> Int {
        var stat = malloc_statistics_t()
        malloc_zone_statistics(nil, &stat)
        return Int(stat.size_in_use)
    }

    static func near(_ actual: NSPoint, _ expected: NSPoint, _ label: String) throws {
        try check(hypot(actual.x - expected.x, actual.y - expected.y) < 1.5, "\(label): actual \(actual), expected \(expected)")
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func until(_ label: String, _ ready: () -> Bool) async throws {
        for _ in 0..<320 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Missing " + label)
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(errorDescription: message) }
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
}
