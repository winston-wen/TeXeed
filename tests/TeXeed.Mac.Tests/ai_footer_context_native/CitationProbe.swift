import AppKit
import Darwin

@MainActor enum CitationProbePasteboard {
    static let board = NSPasteboard.withUniqueName()
}

@MainActor private final class CitationWindow: TeXeedWindow {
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

    static func awaitValue<T>(_ message: String, _ value: () -> T?) async throws -> T {
        for _ in 0..<200 {
            if let result = value() { return result }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(message)
    }

    static func heap() -> Int {
        var information = malloc_statistics_t()
        malloc_zone_statistics(nil, &information)
        return information.size_in_use
    }

    static func run() async throws {
        let baseline = CommandLine.arguments.contains("--baseline")
        let reopened = CommandLine.arguments.contains("--reopen")
        let project = CommandLine.arguments[1]
        let window = CitationWindow(contentRect: NSRect(x: -2400, y: 40, width: 620, height: 850),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try require(window.contentView, "Missing content")
        let pane = AIWorkspaceView(frame: content.bounds)
        pane.autoresizingMask = [.width, .height]
        content.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: project, selecting: "footer-fixture")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing transcript")
        let scroll = try require(reader.enclosingScrollView, "Missing reader viewport")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        let phrase = "清晨开始"
        _ = try await awaitValue("Missing stored citation") { composer.string == "保留原稿" && reader.string.contains(phrase) ? true : nil }

        @MainActor struct Popup {
            let menu: NSMenu?
            let rows: [NSView]
            let labels: [String]
            let enabled: [Bool]
            let time: UInt64
        }
        var popups: [Popup] = []
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                               object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                popups.append(.init(menu: menu, rows: [], labels: menu.items.map(\.title), enabled: menu.items.map(\.isEnabled),
                                    time: DispatchTime.now().uptimeNanoseconds))
                let timer = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        func range(_ key: String) throws -> NSRange {
            let storage = try require(reader.textStorage, "Missing transcript attributes")
            var result: NSRange?
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard (value as? String) == "texeed-reference:\(key):0" else { return }
                result = range
                stop.pointee = true
            }
            return try require(result, "Missing \(key) citation link")
        }
        func point(_ range: NSRange) -> NSPoint {
            let rect = reader.firstRect(forCharacterRange: range, actualRange: nil)
            return window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
        }
        func select(_ anchor: NSRange, in scope: NSRange) throws -> NSRange {
            let text = reader.string as NSString
            let found = text.range(of: phrase, options: [], range: scope)
            try check(found.location != NSNotFound, "Missing caption sample at \(anchor.location)")
            reader.setSelectedRange(found)
            return found
        }
        func invoke(_ title: String, in popup: Popup) throws {
            if let menu = popup.menu {
                let item = try require(menu.item(withTitle: title), "Missing \(title)")
                try check(item.isEnabled, "\(title) disabled")
                menu.performActionForItem(at: menu.index(of: item))
            } else {
                let row = try require(popup.rows.first { $0.accessibilityLabel() == title }, "Missing \(title)")
                try check(row.isAccessibilityEnabled() && row.accessibilityPerformPress(), "\(title) did not activate")
            }
        }
        var record: [String: Any] = [:]
        func click(_ stage: String, at point: NSPoint, expected: [Bool]?) throws -> Popup? {
            let before = popups.count
            let bytes = heap()
            let time = DispatchTime.now().uptimeNanoseconds
            let y = scroll.contentView.bounds.minY
            func ownedMenu() -> NSWindow? {
                window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup" }
            }
            for kind in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                let event = try require(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1), "Missing context pointer event")
                NSApp.sendEvent(event)
                if !baseline && kind == .rightMouseDown {
                    try check(ownedMenu() == nil, "Citation popup opened before release")
                }
            }
            let popup: Popup?
            if let panel = ownedMenu(), let view = panel.contentView {
                let rows = views(view).filter { $0.accessibilityRole() == .menuItem }.sorted { $0.frame.minY < $1.frame.minY }
                popup = .init(menu: nil, rows: rows, labels: rows.compactMap { $0.accessibilityLabel() },
                              enabled: rows.map { $0.isAccessibilityEnabled() }, time: DispatchTime.now().uptimeNanoseconds)
            } else {
                popup = popups.count > before ? popups[before] : nil
            }
            if !baseline, let expected {
                try check(popup?.labels == ["为所选内容添加标签", "复制", "全选"] && popup?.enabled == expected,
                          "Unexpected \(stage) menu \(popup?.labels ?? []) \(popup?.enabled ?? [])")
            }
            try check(abs(scroll.contentView.bounds.minY - y) < 0.5, "Clicking citation changed viewport")
            record[stage] = ["enabled": popup?.enabled ?? [], "labels": popup?.labels ?? [],
                             "timeMs": popup.map { Double($0.time - time) / 1e6 as Any } ?? NSNull(),
                             "heap": heap() - bytes, "selection": reader.selectedRange().length,
                             "visibleViews": views(pane).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            return popup
        }

        if reopened {
            window.setContentSize(NSSize(width: 430, height: 850))
            content.layoutSubtreeIfNeeded()
            window.onKeyDown = { [weak window] event in
                guard let window else { return false }
                return AIWorkspaceView.handleBookmarkShortcut(event, in: window)
            }
            func openBookmark(_ label: String) throws {
                _ = window.makeFirstResponder(reader)
                let shortcut = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5), "Missing bookmark shortcut")
                window.sendEvent(shortcut)
                let panel = try require(views(pane).compactMap { $0 as? AIBookmarkPanel }.first, "Missing bookmark shelf")
                let search = try require(views(panel).compactMap { $0 as? NSTextField }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AIBookmarkSearch"
                }, "Missing bookmark search")
                let editor = try require(search.currentEditor() as? NSTextView, "Missing bookmark search focus")
                editor.insertText(label, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try check(panel.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))),
                          "Unable to open bookmark \(label)")
            }
            for (turn, label) in [("context-citing", "带提问的引文标签"), ("context-citing-only", "仅引文标签")] {
                scroll.contentView.scroll(to: .zero)
                reader.setSelectedRange(NSRange(location: 0, length: 0))
                try openBookmark(label)
                let row = try range(turn)
                let target = (reader.string as NSString).range(of: phrase, options: [], range: row)
                let box = reader.firstRect(forCharacterRange: target, actualRange: nil)
                let location = reader.convert(window.convertPoint(fromScreen: NSPoint(x: box.midX, y: box.midY)), from: nil)
                try check(reader.visibleRect.contains(location) && reader.selectedRange().length == 0,
                          "Bookmark \(label) did not reveal its own citation or changed selection")
                record[turn] = ["visible": true, "selection": reader.selectedRange().length, "scroll": scroll.contentView.bounds.minY]
            }
            try openBookmark("已有提问标签")
            let legacy = (reader.string as NSString).range(of: "复核这段")
            let legacyPoint = reader.convert(point(legacy), from: nil)
            try check(reader.visibleRect.contains(legacyPoint) && reader.selectedRange().length == 0,
                      "Legacy Mac prompt bookmark did not reveal its original range")
        } else {
            for width in [620, 430] {
                window.setContentSize(NSSize(width: width, height: 850))
                content.layoutSubtreeIfNeeded()
                let cited = try range("context-citing")
                reader.scrollRangeToVisible(cited)
                try await Task.sleep(for: .milliseconds(280))
                let layout = try require(reader.layoutManager, "Missing wrapped citation layout")
                let glyphs = layout.glyphRange(forCharacterRange: cited, actualCharacterRange: nil)
                var lines: [[Int]] = []
                let body = NSRange(location: cited.location + (baseline ? 0 : 3), length: cited.length - (baseline ? 0 : 3))
                layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, elements, _ in
                    let characters = layout.characterRange(forGlyphRange: elements, actualGlyphRange: nil)
                    let visible = NSIntersectionRange(body, characters)
                    if visible.length > 0 { lines.append([visible.location - body.location, NSMaxRange(visible) - body.location]) }
                }
                record["\(width)-layout"] = ["lane": scroll.contentSize.width, "lineRanges": lines]
                let first = point(NSRange(location: cited.location, length: 1))
                let last = point(NSRange(location: NSMaxRange(cited) - 8, length: 4))
                reader.setSelectedRange(NSRange(location: cited.location, length: 0))
                let popup = try click("\(width)-number", at: first, expected: [false, false, true])
                if !baseline {
                    try invoke("全选", in: require(popup, "Missing citation select-all"))
                    let expected = (reader.string as NSString).substring(with: NSRange(location: cited.location + 3, length: cited.length - 3)) + "\n"
                    let all = try require(try click("\(width)-all", at: first, expected: [true, true, true]), "Missing full citation menu")
                    try invoke("复制", in: all)
                    try check(CitationProbePasteboard.board.string(forType: .string) == expected, "Citation select-all copy included numbering or other blocks")
                }
                let selected = try select(cited, in: cited)
                let partial = try click("\(width)-other", at: last, expected: [true, true, true])
                if !baseline {
                    try check(reader.selectedRange() == selected, "Click on another wrapped line discarded citation selection")
                    try invoke("复制", in: require(partial, "Missing partial citation menu"))
                    try check(CitationProbePasteboard.board.string(forType: .string) == phrase, "Partial copy expanded the whole citation")
                    let prompt = (reader.string as NSString).range(of: "复核这段")
                    reader.setSelectedRange(prompt)
                    let cross = try require(try click("\(width)-cross", at: first, expected: [true, true, true]),
                                            "Missing restored citation menu")
                    try check(reader.selectedRange() == selected, "Citation did not restore its own selection")
                    try invoke("复制", in: cross)
                    try check(CitationProbePasteboard.board.string(forType: .string) == phrase, "Citation copied the prompt selection")
                    let promptPopup = try require(try click("\(width)-restored-prompt", at: point(prompt), expected: [true, true, true]),
                                                  "Missing restored prompt menu")
                    try check(reader.selectedRange() == prompt, "Returning to prompt lost its own selection")
                    try invoke("复制", in: promptPopup)
                    try check(CitationProbePasteboard.board.string(forType: .string) == "复核这段", "Prompt copied the citation selection")
                }
            }
            if !baseline {
                for (turn, label) in [("context-citing", "带提问的引文标签"), ("context-citing-only", "仅引文标签")] {
                    let cited = try range(turn)
                    reader.scrollRangeToVisible(cited)
                    let selected = try select(cited, in: cited)
                    let popup = try require(try click(turn, at: point(selected), expected: [true, true, true]), "Missing bookmark popup")
                    try invoke("为所选内容添加标签", in: popup)
                    let dialog = try await awaitValue("Missing bookmark name window") {
                        guard let modal = NSApp.modalWindow,
                              modal.accessibilityIdentifier() == "TeXeed.AI.AddBookmark", modal.parent === window
                        else { return nil as NSWindow? }
                        return modal
                    }
                    let surface = try require(dialog.contentView, "Missing bookmark name content")
                    let input = try require(views(surface).compactMap { $0 as? NSTextField }
                        .first { $0.accessibilityLabel() == "标签名称" }, "Missing bookmark field")
                    let editor = try require(input.currentEditor() as? NSTextView, "Bookmark field was not focused")
                    editor.insertText(label, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                    let enter = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: dialog.windowNumber, context: nil,
                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "Missing Enter")
                    NSApp.sendEvent(enter)
                    var request = BridgeRequest("aiNotebook")
                    request.root = project
                    var saved = false
                    for _ in 0..<100 {
                        let book: AINotebook = try await Bridge.required(request)
                        saved = book.conversations.first?.bookmarks?.contains { $0.label == label } == true
                        if saved { break }
                        try await Task.sleep(for: .milliseconds(25))
                    }
                    try check(saved, "Bookmark \(label) was not saved")
                }
            }
        }
        try check(composer.string == "保留原稿", "Citation menu changed composer draft")
        let result = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
        withExtendedLifetime(controller) {}
    }
}
