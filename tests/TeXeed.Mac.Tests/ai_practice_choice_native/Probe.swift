import AppKit
import Darwin

@MainActor private final class ChoiceProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum ChoiceProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let labels = ["方案甲", "方案乙", "标记一", "标记二"]
    static let answer = "选择路径 {{radio:w-path:a:方案甲}} {{radio:w-path:b:方案乙}}\n\n选择标记 {{checkbox:w-flag1:标记一}} {{checkbox:w-flag2:标记二}}"

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApplication.shared.run()
    }

    static func model(locked: Bool) throws -> AINotebook {
        let pairs = [("radio", "w-path", "a"), ("radio", "w-path", "b"), ("checkbox", "w-flag1", ""), ("checkbox", "w-flag2", "")]
        let fields: [[String: Any]] = zip(labels, pairs).map { label, tuple in
            let (type, id, option) = tuple
            let token = type == "radio" ? "{{radio:\(id):\(option):\(label)}}" : "{{checkbox:\(id):\(label)}}"
            let editableValue = type == "radio" ? "" : "false"
            let value = !locked ? editableValue : (type == "radio" ? "b" : id == "w-flag1" ? "true" : "false")
            return ["type": type, "id": id, "token": token, "label": label, "option": option,
                    "start": (answer as NSString).range(of: token).location, "value": value, "locked": locked, "attachments": []]
        }
        let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": locked, "canSubmit": !locked,
                                   "blocks": [["segmentId": "options", "fields": fields]]]
        let segment: [String: Any] = ["id": "options", "kind": "final", "revision": "original", "text": answer]
        let turn: [String: Any] = ["id": "exercise", "question": "选择练习", "answer": answer, "incomplete": false,
                                   "sentTime": "", "answerTime": "", "segments": [segment], "form": form, "references": [],
                                   "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
        let session: [String: Any] = ["id": "root", "title": "选择练习", "draft": "主输入区草稿", "turns": [turn],
                                      "permission": "readOnly", "references": [], "attachments": [], "children": []]
        return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject:
            ["activeConversationId": "root", "conversations": [session]]))
    }

    static func run() async throws -> [String: Any] {
        let historical = CommandLine.arguments.contains("--historical")
        let capture = CommandLine.arguments.contains("--capture")
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let window = ChoiceProbeWindow(contentRect: NSRect(x: -2600, y: 90, width: 876, height: 727),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = pane
        if !CommandLine.arguments.contains("--no-window-order") { window.orderBack(nil) }
        defer { window.close() }
        let draft = try model(locked: false), locked = try model(locked: true)
        var edits: [[String]] = []
        pane.onPracticeEdit = { _, edit in edits.append([edit.type, edit.id, edit.value ?? ""]) }
        let openingHeap = heap()
        let opened = ProcessInfo.processInfo.systemUptime
        pane.show(draft)
        pane.layoutSubtreeIfNeeded()
        let openingMS = milliseconds(since: opened)
        try await settle(pane)
        let openedMS = milliseconds(since: opened)
        let openingHeapDelta = heap() - openingHeap
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing reader")
        let buttons = try labels.map { title in
            try require(views(reader).compactMap { $0 as? NSButton }.first { $0.title == title }, "missing \(title)")
        }
        let content = buttons.map { button in button.convert(button.bounds, to: pane) }
        let frames = content.map { NSRect(x: $0.minX, y: pane.isFlipped ? $0.minY : pane.bounds.maxY - $0.maxY, width: $0.width, height: $0.height) }
        var states: [[String: Any]] = []
        func mark(_ action: String) {
            states.append(["action": action, "focus": (window.firstResponder as? NSButton)?.title ?? "",
                           "checked": buttons.filter { $0.state == .on }.map(\.title)])
        }
        func deliver(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) throws {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try require(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                    "failed to make key event")
                // The actual Cocoa first responder receives each physical phase.
                if kind == .keyDown { window.firstResponder?.keyDown(with: event) }
                else { window.firstResponder?.keyUp(with: event) }
            }
        }
        let initialRadio = capture ? try snapshot(buttons[0], file: output.appendingPathComponent("radio-normal.png")) : nil
        let initialCheckbox = capture ? try snapshot(buttons[2], file: output.appendingPathComponent("checkbox-normal.png")) : nil
        var paint: [String: [Int]] = [:]
        var labelsInk: [[CGFloat]] = []
        if !historical, let initialRadio, let initialCheckbox {
            paint["radioNormal"] = pixel(initialRadio, 7, 7)
            paint["checkboxNormal"] = pixel(initialCheckbox, 7, 10)
            labelsInk = [labelInk(initialRadio), labelInk(initialCheckbox)]
            for (kind, name) in [(NSEvent.EventType.mouseEntered, "radioHover"), (.mouseExited, "radioExited")] {
                let pointer = try require(NSEvent.enterExitEvent(with: kind, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil),
                    "missing native hover event")
                if kind == .mouseEntered { buttons[0].mouseEntered(with: pointer) } else { buttons[0].mouseExited(with: pointer) }
                paint[name] = pixel(try snapshot(buttons[0], file: output.appendingPathComponent(name + ".png")), 7, 7)
            }
        }
        let heapBefore = heap()
        let started = ProcessInfo.processInfo.systemUptime
        _ = window.makeFirstResponder(buttons[0])
        buttons[0].performClick(nil)
        mark("click first radio")
        try deliver(124, "\u{f703}")
        mark("right")
        if capture {
            let focused = try snapshot(buttons[1], file: output.appendingPathComponent("radio-focus.png"))
            if !historical { paint["radioFocus"] = pixel(focused, 14.5, 0.5) }
        }
        try deliver(49, " ")
        mark("space")
        if capture && !historical {
            paint["radioChecked"] = pixel(try snapshot(buttons[1], file: output.appendingPathComponent("radio-checked.png")), 7, 7)
        }
        try deliver(48, "\t")
        mark("tab")
        try deliver(49, " ")
        mark("space on first checkbox")
        try deliver(124, "\u{f703}")
        mark("right on first checkbox")
        try deliver(49, " ")
        mark("space on second checkbox")
        if capture {
            let image = try snapshot(buttons[3], file: output.appendingPathComponent("checkbox-checked.png"))
            if !historical { paint["checkboxTick"] = pixel(image, 6, 14.7) }
        }
        try deliver(123, "\u{f702}")
        try deliver(49, " ")
        mark("left and space on first checkbox")
        let actionMS = milliseconds(since: started)
        try await settle(pane)
        let settledMS = milliseconds(since: started)
        let liveBytesChanged = heap() - heapBefore
        let visibleControls = views(pane).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        let deliveredEdits = edits
        _ = window.makeFirstResponder(reader)
        pane.show(locked)
        try await settle(pane)
        try check(buttons.allSatisfy { !$0.isEnabled } &&
                  buttons.filter { $0.state == .on }.map(\.title) == ["方案乙", "标记一"],
                  "saved selection not shown in the locked round")
        var lockedFocus: [String: Any] = [:]
        if !historical {
            let expected: [(String, [String])] = [
                ("方案甲", ["方案甲"]), ("方案乙", ["方案甲"]), ("方案乙", ["方案乙"]),
                ("标记一", ["方案乙"]), ("标记一", ["方案乙", "标记一"]),
                ("标记二", ["方案乙", "标记一"]), ("标记二", ["方案乙", "标记一", "标记二"]),
                ("标记一", ["方案乙", "标记二"])
            ]
            try check(zip(states, expected).allSatisfy { row, wanted in
                row["focus"] as? String == wanted.0 && row["checked"] as? [String] == wanted.1
            }, "keyboard focus and checked state diverged: \(states)")
            try check(edits.filter { $0[0] == "radio" }.map { $0[2] } == ["a", "b"] &&
                      edits.filter { $0[0] == "checkbox" }.map { $0[1] } == ["w-flag1", "w-flag2", "w-flag1"],
                      "the choice writes differ from deliberate activations: \(edits)")
            let expectedX: [CGFloat] = [135.247, 225.493, 135.247, 226.493]
            try check(zip(frames, expectedX).allSatisfy { frame, x in abs(frame.minX - x) < 0.3 } &&
                      zip(frames.map(\.width), [73.0, 73.0, 74.0, 74.0]).allSatisfy { abs($0 - $1) < 0.1 } &&
                      zip(frames.map(\.height), [22.4, 22.4, 23.4, 23.4]).allSatisfy { abs($0 - $1) < 0.1 },
                      "choice hit rectangles do not match WPF: \(frames)")
            if capture {
                try check(paint["radioNormal"] == [255, 255, 255] && paint["radioHover"] == [243, 249, 255] &&
                          paint["radioExited"] == [255, 255, 255] && paint["radioChecked"] == [33, 33, 33] &&
                          paint["checkboxNormal"] == [33, 28, 28] && paint["checkboxTick"] == [249, 204, 108] &&
                          paint["radioFocus"] == [255, 241, 243], "choice hover, focus or selection ink differs: \(paint)")
                let original: [[CGFloat]] = [[19.936, 2.168, 50.904, 16.614], [20.576, 3.474, 52.344, 16.344]]
                try check(zip(labelsInk, original).allSatisfy { measured, windows in
                    zip(measured, windows).allSatisfy { abs($0 - $1) < 0.35 }
                }, "choice text ink position or font differs: \(labelsInk)")
            }
            let host = try require(ancestor(buttons[0]) { $0 as? AIPracticeControl }, "missing locked-choice wrapper")
            let position = host.convert(NSPoint(x: 8, y: host.bounds.midY), to: nil)
            let press = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: position, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                "missing locked-choice pointer")
            host.mouseDown(with: press)
            try check(window.firstResponder === reader && edits == deliveredEdits, "locked pointer changed the selection or focused the wrong element")
            let beforePopup = NSApp.windows.filter { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlock" && $0.isVisible }.count
            try check(beforePopup == 0, "locked click unexpectedly opened a notice")
            try check(window.makeFirstResponder(host), "keyboard cannot focus the locked wrapper")
            try deliver(124, "\u{f703}")
            try check(window.firstResponder === host, "arrow key moved a locked wrapper's focus")
            try deliver(49, " ")
            let popup = try require(NSApp.windows.last(where: { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeUnlock" }),
                                    "space key didn't move into the locked option's notice")
            try check((popup.firstResponder as? NSButton)?.title == "解锁本轮题目" && edits == deliveredEdits,
                      "space must give the command focus without immediately unlocking")
            lockedFocus = ["pointerFocusedReader": true, "arrowStayedOnWrapper": true, "spaceFocusedCommand": true]
            if capture {
                let lockedImage = try snapshot(buttons[1], file: output.appendingPathComponent("radio-locked.png"))
                paint["radioLockedDot"] = pixel(lockedImage, 7, 7)
                try check(paint["radioLockedDot"] == [112, 112, 112], "locked radio lost the disabled fill")
            }
            pane.cancelPracticeUnlock()
        }
        return ["frames": frames.map(rect), "steps": states, "lockedFocus": lockedFocus, "edits": deliveredEdits,
                "paint": paint, "labelsInk": labelsInk,
                "metrics": ["showDispatchMS": openingMS, "showSettledMS": openedMS, "showHeap": openingHeapDelta,
                            "actionMS": actionMS, "settledMS": settledMS, "liveBytesChanged": liveBytesChanged, "visibleControls": visibleControls]]
    }

    static func snapshot(_ view: NSView, file: URL) throws -> NSBitmapImageRep {
        let size = view.bounds.size, scale: CGFloat = 8
        let image = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "missing bitmap capture")
        image.size = size
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: file)
        return image
    }
    static func pixel(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        guard let srgb = image.colorAt(x: Int(x * 8), y: Int(y * 8))?.usingColorSpace(.sRGB) else { return [] }
        return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].map { Int(($0 * 255).rounded()) }
    }
    static func labelInk(_ image: NSBitmapImageRep) -> [CGFloat] {
        var left = image.pixelsWide, top = image.pixelsHigh, right = 0, bottom = 0
        for y in 0 ..< image.pixelsHigh {
            for x in 148 ..< image.pixelsWide {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.alphaComponent >= 0.21, min(c.redComponent, c.greenComponent, c.blueComponent) >= 0.7 else { continue }
                left = min(left, x); right = max(right, x + 1)
                top = min(top, y); bottom = max(bottom, y + 1)
            }
        }
        return [left, top, right - left, bottom - top].map { CGFloat($0) / 8 }
    }
    static func settle(_ pane: NSView) async throws {
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
    }
    static func milliseconds(since start: TimeInterval) -> Double { (ProcessInfo.processInfo.systemUptime - start) * 1000 }
    static func rect(_ rect: NSRect) -> [CGFloat] { [rect.minX, rect.minY, rect.width, rect.height] }
    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func ancestor<T>(_ view: NSView, _ select: (NSView) -> T?) -> T? {
        var node = view.superview
        while let current = node {
            if let result = select(current) { return result }
            node = current.superview
        }
        return nil
    }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: message) }
        return value
    }
    static func check(_ predicate: Bool, _ message: String) throws {
        guard predicate else { throw Failure(errorDescription: message) }
    }
    static func heap() -> Int {
        var result = malloc_statistics_t()
        malloc_zone_statistics(nil, &result)
        return Int(result.size_in_use)
    }
}
