import AppKit

@main @MainActor
struct SettingsModelsProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }

    private final class OffscreenWindow: TeXeedWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                print("PASS native AI settings model directory")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(("FAIL " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[2])
        let historical = CommandLine.arguments.contains("--historical")
        let measuring = CommandLine.arguments.contains("--measure")
        let window = OffscreenWindow(contentRect: CGRect(x: -2400, y: -900, width: 890, height: 680),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        defer { withExtendedLifetime(delegate) {}; window.orderOut(nil) }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp))
        let root = try require(window.contentView, "welcome root")
        try check(window.representedURL == nil, "The fixture unexpectedly opened a project")
        let coldStart = clock()
        let coldHeap = heapBytes()
        try click("AI 设置", in: root)
        let settings = try require(views(root).compactMap { $0 as? AISettingsView }.first { !$0.isHiddenOrHasHiddenAncestor }, "settings view")
        try await until("Settings did not load A and B") { button("新建连接向导", in: settings) != nil && row("目录 A", in: settings) != nil }
        try edit("目录 A", in: settings)
        let model = try require(views(settings).compactMap { $0 as? NSComboBox }.first, "default model picker")
        let effort = try require(views(settings).compactMap { $0 as? NSPopUpButton }.first, "reasoning picker")
        if measuring {
            let cold = try await measure("a", in: directory, settings: settings, model: model, historical: historical,
                                         start: coldStart, heap: coldHeap)
            try click("取消", in: settings)
            let wait = max(0, 650 - (clock() - coldStart))
            try await Task.sleep(for: .microseconds(Int64(wait * 1_000)))
            let switchStart = clock()
            let switchHeap = heapBytes()
            try activate("目录 B", in: settings)
            let savedProfiles = directory.appendingPathComponent("ai/mac-profiles.json")
            try await until("The active profile was not saved") {
                guard let data = try? Data(contentsOf: savedProfiles),
                      let profiles = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return (profiles["ActiveProfileId"] as? String) == "b"
            }
            let persisted = clock() - switchStart
            try await until("B activation did not finish") { active("目录 B", in: settings) }
            try edit("目录 B", in: settings)
            var activated = try await measure("b", in: directory, settings: settings, model: model, historical: historical,
                                              start: switchStart, heap: switchHeap)
            activated["profilePersistedMs"] = persisted
            let metrics: [String: Any] = ["cold": cold, "activated": activated]
            print(String(decoding: try JSONSerialization.data(withJSONObject: metrics, options: .sortedKeys), as: UTF8.self))
            return
        }

        if historical {
            try await Task.sleep(for: .milliseconds(450))
            print("Historical A after opening: provider requested \(occurred("a-1", under: directory)), picker \(model.numberOfItems) rows.")
            try check(model.numberOfItems == 0, "Historical settings displayed the model catalog automatically")
            try check(model.stringValue == "a-second" && selectedEffort(effort) == "high",
                      "Historical settings did not expose the saved default")
            let nextRequest = "a-\(occurred("a-1", under: directory) ? 2 : 1)"
            try click("刷新模型", in: settings)
            try await until("Manual refresh did not make a loopback request") { occurred(nextRequest, under: directory) }
        }
        try await until("A model choices did not populate") { options(model) == ["a-first", "a-second"] }
        try check(occurred("a-1", under: directory), "No real endpoint request was made")
        try check(model.stringValue == "a-second" && selectedEffort(effort) == "high", "A saved selection changed")
        if historical {
            try click("取消", in: settings)
            try activate("目录 B", in: settings)
            try await until("Switching to B did not finish") { button("新建连接向导", in: settings) != nil && active("目录 B", in: settings) }
            try edit("目录 B", in: settings)
            try await Task.sleep(for: .milliseconds(450))
            print("Historical B after activation: provider requested \(occurred("b-1", under: directory)), picker \(model.numberOfItems) rows.")
            try check(model.numberOfItems == 0, "Historical B populated on activation")
            try check(window.representedURL == nil, "Historical settings left the welcome page")
            return
        }

        try check(!occurred("a-2", under: directory), "Opening the A settings editor repeated its model request")
        try click("取消", in: settings)
        let holdB = directory.appendingPathComponent("hold-b")
        try Data().write(to: holdB)
        try activate("目录 B", in: settings)
        try await until("The B switch did not return while the response was held") {
            active("目录 B", in: settings) && occurred("b-1", under: directory)
        }
        try edit("目录 B", in: settings)
        try check(options(model).isEmpty && model.stringValue == "b-second", "A's directory appeared in B")
        try check(window.makeFirstResponder(model), "Could not focus B's editable picker")
        let modelEditor = try require(model.currentEditor() as? NSTextView, "model field editor")
        modelEditor.insertText("b-first", replacementRange: NSRange(location: 0, length: modelEditor.string.utf16.count))
        let caret = modelEditor.selectedRange()
        let previewEffort = try require(effort.itemArray.first { ($0.representedObject as? String) == "low" }, "low reasoning")
        effort.select(previewEffort)
        try FileManager.default.removeItem(at: holdB)
        try await until("B model choices did not populate") { options(model) == ["b-first", "b-second"] }
        try check(model.stringValue == "b-first" && selectedEffort(effort) == "low" &&
                  model.currentEditor() === modelEditor && modelEditor.selectedRange() == caret,
                  "The reply replaced unsaved B values or moved the editing caret")
        try click("取消", in: settings)

        let holdA = directory.appendingPathComponent("hold-a")
        try Data().write(to: holdA)
        try activate("目录 A", in: settings)
        try await until("The second A request did not start") { active("目录 A", in: settings) && occurred("a-2", under: directory) }
        try activate("目录 B", in: settings)
        try await until("The B switch waited for the old A provider") {
            active("目录 B", in: settings) && occurred("b-2", under: directory)
        }
        try edit("目录 B", in: settings)
        try await until("B after a rapid switch lost its model choices") { options(model) == ["b-first", "b-second"] }
        try FileManager.default.removeItem(at: holdA)
        try await Task.sleep(for: .milliseconds(180))
        try check(options(model) == ["b-first", "b-second"] && model.stringValue == "b-second" && selectedEffort(effort) == "high",
                  "A late reply or the cancelled B draft replaced B's models or defaults")
        try click("取消", in: settings)
        try activate("目录 A", in: settings)
        try await until("The last A switch did not settle") { active("目录 A", in: settings) }
        try edit("目录 A", in: settings)
        try await until("A did not reload after the quick switch") { options(model) == ["a-first", "a-second"] }
        try check(model.stringValue == "a-second" && selectedEffort(effort) == "high", "A defaults did not survive the switches")
        try check(!occurred("a-4", under: directory) && !occurred("b-3", under: directory), "An automatic request was duplicated")
        try click("刷新模型", in: settings)
        try await until("Explicit refresh did not make a new A request") {
            occurred("a-4-done", under: directory) &&
            !(views(settings).compactMap { ($0 as? NSTextField)?.stringValue }.contains("正在刷新模型…"))
        }
        let stored: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
        try check(stored.activeProfileId == "a" && stored.profiles.map(\.model) == ["a-second", "b-second"] &&
                  stored.profiles.map(\.reasoningEffort) == ["high", "high"], "Saved defaults changed across reloading")
        try check(window.representedURL == nil && window.attachedSheet == nil, "A model load left welcome or opened a sheet")
        print("Candidate: cold A and activated B showed 2 items each without manual refresh; live B draft, saved defaults, late response, cancellation and explicit refresh passed.")
    }

    private static func measure(_ channel: String, in directory: URL, settings: AISettingsView, model: NSComboBox,
                                historical: Bool, start: Double, heap: Int) async throws -> [String: Any] {
        let mounted = clock()
        try await until("The loopback provider did not deliver its response") { occurred("\(channel)-1-done", under: directory) }
        let delivered = clock()
        var rowsMs: Double?
        if !historical {
            try await until("Native picker did not receive the actual rows") { options(model) == ["\(channel)-first", "\(channel)-second"] }
            rowsMs = clock() - start
        }
        try await Task.sleep(for: .milliseconds(70))
        settings.layoutSubtreeIfNeeded()
        let settled = clock()
        let net = heapBytes() - heap
        let controls = views(settings).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try check(!occurred("\(channel)-2", under: directory), "Model observation repeated one fetch")
        let values = options(model)
        try check(values.count == (historical ? 0 : 2), "Unexpected settled model choices")
        let visibleRows: Any = rowsMs.map { $0 as Any } ?? NSNull()
        return ["editorMs": mounted - start, "responseMs": delivered - start, "visibleRowsMs": visibleRows,
                "settledMs": settled - start, "netHeapBytes": net, "visibleControls": controls, "choices": values]
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime * 1_000 }
    private static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private static func options(_ control: NSComboBox) -> [String] { control.objectValues.compactMap { $0 as? String } }
    private static func selectedEffort(_ control: NSPopUpButton) -> String? { control.selectedItem?.representedObject as? String }
    private static func occurred(_ marker: String, under directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(marker).path)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func row(_ name: String, in view: NSView) -> NSView? {
        views(view).compactMap { $0 as? NSTextField }.first { $0.stringValue == name }?.superview?.superview
    }
    private static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }
    private static func click(_ title: String, in view: NSView) throws {
        let control = try require(button(title, in: view), title)
        if let action = control.action { control.sendAction(action, to: control.target) }
    }
    private static func edit(_ name: String, in view: NSView) throws { try click("编辑", in: require(row(name, in: view), name)) }
    private static func active(_ name: String, in view: NSView) -> Bool {
        row(name, in: view).map { views($0).compactMap { $0 as? NSSwitch }.first?.state == .on } ?? false
    }
    private static func activate(_ name: String, in view: NSView) throws {
        let row = try require(row(name, in: view), name)
        let toggle = try require(views(row).compactMap { $0 as? NSSwitch }.first, "activation switch")
        if let action = toggle.action { toggle.sendAction(action, to: toggle.target) }
    }

    private static func check(_ test: @autoclosure () -> Bool, _ message: String) throws {
        if !test() { throw Failure(errorDescription: message) }
    }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing \(message)") }
        return value
    }
    private static func until(_ message: String, interval: Int = 4, _ test: () -> Bool) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < until {
            if test() { return }
            try await Task.sleep(for: .milliseconds(interval))
        }
        throw Failure(errorDescription: message)
    }
}
