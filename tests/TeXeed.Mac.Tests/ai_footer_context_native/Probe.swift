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
            let position = reader.convert(p, to: nil)
            let event = try require(NSEvent.mouseEvent(with: type, location: position, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing mouse event")
            NSApp.sendEvent(event)
        }
        var captures: [String: Any] = [:]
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
                for kind in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                    try pointer(kind, point)
                    if kind == .rightMouseDown { openedOnPress = popups.count > before || ownedMenu() != nil }
                }
                let menu = popups.count > before ? popups[before] : nil
                let panel = ownedMenu()
                let rows = panel.map(menuRows) ?? []
                let displayed = panel != nil ? rows.compactMap { $0.accessibilityLabel() } : menu?.labels ?? []
                let opened = panel.map { _ in DispatchTime.now().uptimeNanoseconds } ?? menu?.time
                if !baseline {
                    try check(!openedOnPress, "Menu opened on press at \(name)")
                    try check((panel != nil) == shouldOpen, "Wrong \(width) \(name) popup: \(displayed), at \(point), reader \(reader.visibleRect)")
                    if let panel {
                        try check(displayed == labels && rows.allSatisfy { $0.isAccessibilityEnabled() } && reader.selectedRange() == selection,
                                  "Footer menu or answer selection changed at \(name)")
                        try check(abs(panel.frame.width - 149.07) < 1 && abs(panel.frame.height - 85.72) < 1,
                                  "Footer menu frame \(panel.frame) differs from WPF")
                        try key(53, "\u{1b}", in: panel)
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
            try key(125, "\u{F701}", in: answerPanel)
            try key(125, "\u{F701}", in: answerPanel)
            try check(answerPanel.firstResponder === answerRows[4], "Down did not skip disabled rows")
            try key(48, "\t", in: answerPanel)
            try check(answerPanel.firstResponder === answerRows[5], "Tab did not cross the separator")
            try key(53, "\u{1b}", in: answerPanel)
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
            try key(125, "\u{F701}", in: questionPanel)
            try key(36, "\r", in: questionPanel)
            try check(ownedMenu() == nil && text.substring(with: reader.selectedRange()) == "请复核这段引文。", "Enter did not select only the question")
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
        let result = try JSONSerialization.data(withJSONObject: captures, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
