import AppKit
import CoreText

@main @MainActor
private struct RecentMenuProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(app), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let main = URL(fileURLWithPath: CommandLine.arguments[1])
        UserDefaults.standard.set(false, forKey: "live")
        let window = TeXeedWindow(contentRect: NSRect(x: -2580, y: 90, width: 1140, height: 777),
                                 styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let ai = try need(app.mainMenu?.item(withTitle: "AI")?.submenu, "native AI menu")
        let legacy = ai.item(withTitle: "AI 历史")?.submenu
        let menu = legacy ?? ai
        let startIndex = legacy == nil ? 2 : 0
        let count = legacy == nil ? 9 : 7
        let initial = menu.items.map(\.title)
        let prior = heap(), begin = ContinuousClock.now
        delegate.application(app, open: [main])
        try await until("project menu result") { menu.items.count == count }
        let loaded = elapsed(begin)
        let old = menu.items
        let rows = Array(old.dropFirst(startIndex))
        let more = menu.item(withTitle: "其他")?.submenu?.items.map(\.title) ?? []
        let titles = old.map(\.title)
        let captions = rows.prefix(5).map { $0.toolTip ?? "" }
        let recentIDs = rows.prefix(5).map { $0.representedObject as? String ?? "" }
        let emojiFaces: [String] = rows[3].attributedTitle.map {
            let line = CTLineCreateWithAttributedString($0)
            return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
                guard let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont,
                      CTFontCopyTable(face as CTFont, 0x434f4c52, []) != nil, // COLR
                      CTFontCopyTable(face as CTFont, 0x73626978, []) == nil, // sbix
                      CTFontCopyTable(face as CTFont, 0x43424454, []) == nil else { return nil } // CBDT
                return face.fontName
            }
        } ?? []
        let active = window.firstResponder
        let start = ContinuousClock.now
        delegate.menuWillOpen(menu)
        _ = try await AIHistoryService.rename(root: main.deletingLastPathComponent().path, id: "recent-1", title: "会话二已改名")
        delegate.menuWillOpen(menu)
        try await Task.sleep(for: .milliseconds(320))
        let stable = zip(old,menu.items).allSatisfy { $0.0 === $0.1 } && old.count == menu.items.count
        let unchangedFocusDuringMenu = window.firstResponder === active
        let tracked = elapsed(start)
        menu.delegate?.menuDidClose?(menu)
        try await until("next menu shows the rename") { menu.items.count == count && menu.items[startIndex + 1].title == "会话二已改名" }
        let new = menu.items
        delegate.menuWillOpen(menu)
        try await Task.sleep(for: .milliseconds(240))
        menu.delegate?.menuDidClose?(menu)
        let stableUnchanged = zip(new,menu.items).allSatisfy { $0.0 === $0.1 }
        let loadDelta = elapsed(start)
        let item = menu.items[startIndex]
        let action = try need(item.action,"native target action")
        guard app.sendAction(action, to: item.target, from: item) else { throw Failure(reason: "actual command dispatch") }
        try await until("recent tab became visible") {
            all(window.contentView).contains {
                $0.accessibilityIdentifier() == "TeXeed.AIConversation.recent-0" && !$0.isHiddenOrHasHiddenAncestor
            }
        }
        let node = window.firstResponder
        let noComposer = node === window
        let existing = window.attachedSheet == nil && !app.windows.contains { $0 !== window && $0.isVisible }
        return ["other":more, "emojiFaces":emojiFaces,"initialTitles":initial,"titles":titles,"captions":captions,"recentIDs":recentIDs,
                "stableDuringRefresh":stable,"stableUnchanged":stableUnchanged,"sameProjectResponderDuringMenu":unchangedFocusDuringMenu,
                "mainWindowFocus":noComposer,"noNewWindow":existing,"loadedMs":loaded,"trackingRefreshMs":tracked,
                "twoRefreshesMs":loadDelta,"netHeapBytes":heap()-prior,"menuCommands":menu.items.count]
    }

    static func all(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view]+view.subviews.flatMap { all($0) }
    }
    static func heap() -> Int { var s = malloc_statistics_t(); malloc_zone_statistics(nil, &s); return Int(s.size_in_use) }
    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to:.now).components
        return Double(d.seconds)*1e3 + Double(d.attoseconds)/1e15
    }
    static func until(_ reason: String,_ condition: () -> Bool) async throws {
        for _ in 0..<350 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(12))
        }
        throw Failure(reason: reason)
    }
    static func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(reason: reason) }
        return value
    }
    struct Failure: Error { let reason: String }
}
