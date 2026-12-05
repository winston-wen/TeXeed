import AppKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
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
        let baseline = CommandLine.arguments.contains("--baseline")
        let window = ProbeWindow(contentRect: NSRect(x: -2400, y: 40, width: 620, height: 850),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "Missing window content")
        let pane = AIWorkspaceView(frame: content.bounds)
        pane.autoresizingMask = [.width, .height]
        content.addSubview(pane)
        window.orderBack(nil)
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
        var captures: [String: Any] = [:]
        var finalPopup: NSMenu?
        for width in [620, 430] {
            window.setContentSize(NSSize(width: width, height: 850))
            content.layoutSubtreeIfNeeded()
            reader.scrollRangeToVisible(stamp)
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
            let local: [(String, NSPoint, Bool)] = [
                ("glyph", .init(x: ink.midX, y: ink.midY), true),
                ("tail", .init(x: row.minX + row.width * 0.73, y: row.midY), true),
                ("under", .init(x: row.minX + 40, y: separator.minY + separator.height * 0.48), true),
                ("line", .init(x: row.minX + row.width * 0.60, y: separator.maxY - 1), true),
                ("left", .init(x: row.minX - 14, y: row.midY), false),
                ("below", .init(x: row.minX + 60, y: separator.maxY + 9), false)
            ]
            var samples: [String: Any] = ["rect": [row.minX, row.minY, row.width, separator.maxY - row.minY]]
            reader.setSelectedRange(selection)
            for (name, point, shouldOpen) in local {
                let position = reader.convert(point, to: nil)
                let before = popups.count
                let viewportY = viewport.contentView.bounds.minY
                let memory = heap()
                let start = DispatchTime.now().uptimeNanoseconds
                for kind in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                    let event = try require(NSEvent.mouseEvent(with: kind, location: position, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1), "Missing mouse event")
                    NSApp.sendEvent(event)
                }
                let menu = popups.count > before ? popups[before] : nil
                if !baseline {
                    try check((menu != nil) == shouldOpen, "Wrong \(width) \(name) popup: \(menu?.labels ?? [])")
                    if let menu {
                        finalPopup = menu.menu
                        try check(menu.labels == labels && menu.enabled.allSatisfy { $0 } && reader.selectedRange() == selection,
                                  "Footer menu or answer selection changed at \(name)")
                    }
                }
                try check(abs(viewport.contentView.bounds.minY - viewportY) < 0.5, "Reading shifted at \(name)")
                samples[name] = ["labels": menu?.labels ?? [], "openMs": menu.map { Double($0.time - start) / 1e6 as Any } ?? NSNull(),
                                 "netHeapBytes": heap() - memory, "selection": reader.selectedRange().length,
                                 "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
                reader.setSelectedRange(selection)
            }
            if !baseline {
                window.makeFirstResponder(reader)
                reader.setSelectedRange(NSRange(location: line.location, length: 0))
                let before = popups.count
                let key = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{F70D}",
                    charactersIgnoringModifiers: "\u{F70D}", isARepeat: false, keyCode: 109), "Missing Shift+F10")
                NSApp.sendEvent(key)
                try check(popups.count == before + 1 && popups.last?.labels == labels, "Focused footer did not open from keyboard")
            }
            captures[String(width)] = samples
        }
        if !baseline {
            var target: String?
            let edit = pane.onEditAnswer
            pane.onEditAnswer = { id, location in
                if location == nil { target = id }
                edit?(id, location)
            }
            try require(finalPopup, "Missing native command menu").performActionForItem(at: 0)
            try check(target == "context-citing", "Footer did not invoke whole-turn editing")
            func openedEditor() -> Bool {
                views(pane).compactMap { $0 as? AIRevisionPanel }.contains { $0.revision.turnId == "context-citing" }
            }
            for _ in 0..<150 where !openedEditor() { try await Task.sleep(for: .milliseconds(25)) }
            try check(openedEditor(), "Whole-turn editing did not mount its native editor")
        }
        try check(composer.string == "保留原稿", "Footer menu changed draft")
        let result = try JSONSerialization.data(withJSONObject: captures, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
