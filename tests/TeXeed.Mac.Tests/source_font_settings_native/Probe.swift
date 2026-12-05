import AppKit

private final class ProbeWindow: TeXeedWindow {
    override func center() {}
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor
private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(app); exit(0) }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws {
        let arguments = CommandLine.arguments
        let path = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let mode = arguments[3]
        let suite = ProcessInfo.processInfo.environment["TEXEED_FONT_PROBE_DEFAULTS"]!
        let defaults = try require(UserDefaults(suiteName: suite), "Missing isolated settings")
        defaults.set(false, forKey: "live")
        if mode == "--verify" { defaults.set(250, forKey: "debounce") }
        let window = ProbeWindow(contentRect: NSRect(x: -2500, y: -1500, width: 1110, height: 720),
                                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let delegate = AppDelegate(window: window)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification, object: app))
        let workspace = try require(window.contentView.flatMap { views($0).compactMap { $0 as? WorkspaceView }.first },
                                    "Native workspace did not mount")
        let main = path.appendingPathComponent("main.tex").path
        let notes = path.appendingPathComponent("notes.md").path
        let cached = path.appendingPathComponent("cached.tex").path
        delegate.application(app, open: [URL(fileURLWithPath: main)])
        let left = workspace.sourceEditor(in: .left)
        let right = workspace.sourceEditor(in: .right)
        do {
            try await until("Main TeX tab did not open") { sameFile(left.documentPath, main) }
        } catch {
            let sheetText = window.attachedSheet?.contentView.map { views($0).compactMap { ($0 as? NSTextField)?.stringValue } }
            throw Failure("Main tab open failed. Window \(window.title), left \(left.documentPath ?? "none"), right \(right.documentPath ?? "none"), sheet \(sheetText ?? [])")
        }

        if mode == "--reopen" {
            try expectFace(left, name: "Menlo-Regular", size: 24)
            let sheet = try await settings(window)
            try check(try control(NSComboBox.self, in: sheet, label: "编辑器字体").stringValue == "Menlo" &&
                      control(NSTextField.self, in: sheet, label: "编辑器字号").doubleValue == 24,
                      "Restarted settings did not reopen with the saved font")
            try enter("", into: control(NSComboBox.self, in: sheet, label: "编辑器字体"), in: sheet)
            try await close(sheet, owner: window, action: "保存")
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 24)
            let reset = try await settings(window)
            try enter("15", into: control(NSTextField.self, in: reset, label: "编辑器字号"), in: reset)
            try await close(reset, owner: window, action: "保存")
            try trigger(["视图", "主题", "GitHub Light Default"])
            try expectFace(left, name: "Sarasa-Mono-SC-Regular", size: 15)
            try trigger(["视图", "主题", "One Dark Pro Ristretto"])
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
            print("PASS fresh process restored Menlo 24, blank family reset at 24, default theme faces reset at 15")
            defaults.removePersistentDomain(forName: suite)
            return
        }

        delegate.fontProbeSelectSource(cached)
        try await until("Cached source fixture did not open") { sameFile(left.documentPath, cached) }
        let cachedView = try source(left)
        cachedView.setSelectedRange(NSRange(location: 2, length: 1))
        delegate.fontProbeSelectSource(main)
        try await until("Main source tab did not return") { sameFile(left.documentPath, main) }
        delegate.fontProbeSelectSource(notes)
        try await until("Markdown fixture did not open") { sameFile(left.documentPath, notes) }
        let openNotes = try require(left.documentPath, "Missing native Markdown path")
        workspace.placeBaseTab(WorkspaceView.sourceTabKey(openNotes), in: .right, at: 0, split: true)
        delegate.fontProbeSelectSource(main)
        try await until("Both source panes were not mounted") {
            sameFile(left.documentPath, main) && sameFile(right.documentPath, notes)
        }
        let leftView = try source(left)
        let original = left.text
        leftView.setSelectedRange(NSRange(location: 2, length: 0))
        if mode == "--verify" {
            leftView.insertText("X", replacementRange: leftView.selectedRange())
            leftView.setSelectedRange(NSRange(location: 2, length: 1))
        }
        let draft = left.text
        try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
        let liveFace = try inspectedFont(right)
        try check(right.isPresentingMarkdown, "The Markdown fixture should start rendered")

        if mode == "--verify" {
            let canceled = try await settings(window)
            let size = try control(NSTextField.self, in: canceled, label: "编辑器字号")
            let delay = try control(NSTextField.self, in: canceled, label: "编译延迟（毫秒）")
            let save = try control(NSButton.self, in: canceled, label: "保存")
            let combo = try control(NSComboBox.self, in: canceled, label: "编辑器字体")
            let sheetView = try require(canceled.contentView, "Missing settings contents")
            sheetView.layoutSubtreeIfNeeded()
            let sizeRect = size.convert(size.bounds, to: nil)
            let delayRect = delay.convert(delay.bounds, to: nil)
            try check(delayRect.maxX < sizeRect.minX && abs(delayRect.midY - sizeRect.midY) < 0.1,
                      "The compile delay and font size are not in the expected order on one row")
            try check(combo.objectValues.isEmpty && canceled.makeFirstResponder(combo),
                      "The native font list should load only when it is used")
            try check(combo.objectValues.contains { ($0 as? String) == "Menlo" }, "The editable combo does not list installed families")
            try check(delay.stringValue == "250", "Opening changed an existing older delay preference")
            let originalFont = defaults.data(forKey: "sourceFontPreferences")
            for value in ["9", "31", "abc"] {
                try enter(value, into: size, in: canceled)
                try await verifyWarning(save, focused: size, value: value, settings: canceled, owner: window)
                try check(defaults.data(forKey: "sourceFontPreferences") == originalFont &&
                          defaults.integer(forKey: "debounce") == 250, "Invalid size saved a preference")
                try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
            }
            let pdfWidth = try control(NSTextField.self, in: canceled, label: "自动宽度上限（厘米）")
            try enter("0", into: pdfWidth, in: canceled)
            try check(!save.isEnabled && canceled.attachedSheet == nil, "Invalid PDF width no longer disables Save")
            try enter("30", into: pdfWidth, in: canceled)
            try enter("15.5", into: size, in: canceled)
            try check(save.isEnabled, "A fractional size within the allowed range is unavailable")
            try enter("10001", into: delay, in: canceled)
            try await verifyWarning(save, focused: delay, value: "10001", settings: canceled, owner: window)
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
            try await close(canceled, owner: window, action: "取消")
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
            try check(defaults.data(forKey: "sourceFontPreferences") == originalFont &&
                      defaults.integer(forKey: "debounce") == 250, "Cancel changed an existing preference")

            for (value, validDelay) in [("10", "400"), ("15.5", "10000")] {
                let proportional = try await settings(window)
                try enter("Arial", into: control(NSComboBox.self, in: proportional, label: "编辑器字体"), in: proportional)
                try enter(value, into: control(NSTextField.self, in: proportional, label: "编辑器字号"), in: proportional)
                try enter(validDelay, into: control(NSTextField.self, in: proportional, label: "编译延迟（毫秒）"), in: proportional)
                try await close(proportional, owner: window, action: "保存")
                try check(defaults.integer(forKey: "debounce") == Int(validDelay), "A valid delay boundary did not save")
                let size = try require(Double(value), "Missing numeric fixture size")
                try expectFace(left, name: "ArialMT", size: size)
                let live = try inspectedFont(right)
                try check(live.familyName == liveFace.familyName && live.pointSize == max(12, size + 1),
                          "The live Markdown size did not follow the source size floor")
                if size == 15.5 { try recordProportionalGlyphs(leftView) }
            }
            let reset = try await settings(window)
            try enter("", into: control(NSComboBox.self, in: reset, label: "编辑器字体"), in: reset)
            try enter("15", into: control(NSTextField.self, in: reset, label: "编辑器字号"), in: reset)
            try await close(reset, owner: window, action: "保存")
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
        }

        let beforeOpen = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        let sheet = try await settings(window)
        let openMilliseconds = elapsed(start)
        try await Task.sleep(for: .milliseconds(80))
        let extraOpen = heap() - beforeOpen
        let controls = views(try require(sheet.contentView, "Missing settings sheet view"))
            .compactMap { $0 as? NSControl }.filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        var fontEntry: [String: Any] = [:]
        if mode != "--baseline" {
            let combo = try control(NSComboBox.self, in: sheet, label: "编辑器字体")
            try check(combo.objectValues.isEmpty, "Settings eagerly loaded the font catalogue")
            let beforeFontEntry = heap()
            let fontEntryStart = DispatchTime.now().uptimeNanoseconds
            try enter("Menlo", into: combo, in: sheet)
            try enter("24", into: control(NSTextField.self, in: sheet, label: "编辑器字号"), in: sheet)
            fontEntry = ["milliseconds": elapsed(fontEntryStart), "liveBytes": heap() - beforeFontEntry]
            try expectFace(left, name: "Sarasa-Mono-SC-Light", size: 15)
        }
        let beforeSave = heap()
        let saveStart = DispatchTime.now().uptimeNanoseconds
        try await close(sheet, owner: window, action: "保存")
        let saveMilliseconds = elapsed(saveStart)
        try await Task.sleep(for: .milliseconds(100))
        let settledSave = elapsed(saveStart)
        let extraSave = heap() - beforeSave

        if mode == "--verify" {
            try expectFace(left, name: "Menlo-Regular", size: 24)
            let resizedLive = try inspectedFont(right)
            try check(resizedLive.familyName == liveFace.familyName && resizedLive.pointSize == 25,
                      "Markdown reading lost its family or did not resize: \(resizedLive)")
            right.toggleMarkdownPresentation()
            try expectFace(right, name: "Menlo-Regular", size: 24)
            try check(left.text == draft && leftView.selectedRange() == NSRange(location: 2, length: 1),
                      "Saving preferences changed the active source draft or selection")
            delegate.fontProbeSelectSource(cached)
            try await until("The cached source tab did not return") { sameFile(left.documentPath, cached) }
            try expectFace(left, name: "Menlo-Regular", size: 24)
            try check(cachedView.selectedRange() == NSRange(location: 2, length: 1), "The cached tab lost its selection")
            delegate.fontProbeSelectSource(main)
            try await until("The edited source tab did not return") { sameFile(left.documentPath, main) }
            leftView.undoManager?.undo()
            try check(left.text == original, "Changing fonts removed source undo")
            try trigger(["视图", "主题", "GitHub Light Default"])
            try expectFace(left, name: "Menlo-Regular", size: 24)
            try trigger(["视图", "主题", "One Dark Pro Ristretto"])
            try expectFace(left, name: "Menlo-Regular", size: 24)
            print("PASS owned warning, size/delay focus restoration and draft, Cancel, PDF validity, both panes, Markdown, and undo")
        } else {
            let font = try inspectedFont(left)
            try printJSON(["openMilliseconds": openMilliseconds, "openLiveBytes": extraOpen, "settingsControls": controls,
                           "saveMilliseconds": saveMilliseconds, "settledSaveMilliseconds": settledSave,
                           "saveLiveBytes": extraSave, "sourcePointSize": font.pointSize,
                           "sourceFont": font.fontName, "renderedMarkdownSize": try inspectedFont(right).pointSize,
                           "fontEntry": fontEntry])
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.synchronize()
    }

    static func settings(_ window: NSWindow) async throws -> NSWindow {
        try trigger(["排版", "设置…"])
        try await until("The native 排版 settings sheet did not open") { window.attachedSheet != nil }
        return try require(window.attachedSheet, "Missing native sheet")
    }

    static func trigger(_ path: [String]) throws {
        var menu = NSApp.mainMenu
        for title in path.dropLast() { menu = menu?.item(withTitle: title)?.submenu }
        let item = try require(path.last.flatMap { menu?.item(withTitle: $0) }, "Missing menu \(path)")
        let action = try require(item.action, "Missing menu action for \(path)")
        try check(NSApp.sendAction(action, to: item.target, from: item), "Did not route \(path)")
    }

    static func close(_ sheet: NSWindow, owner: NSWindow, action: String) async throws {
        try control(NSButton.self, in: sheet, label: action).performClick(nil)
        try await until("Settings did not close after \(action)") { owner.attachedSheet == nil }
    }

    static func verifyWarning(_ save: NSButton, focused field: NSTextField, value: String,
                              settings: NSWindow, owner: NSWindow) async throws {
        try check(save.isEnabled, "Source draft unexpectedly disabled the Save command")
        let before = heap()
        let started = DispatchTime.now().uptimeNanoseconds
        save.performClick(nil)
        try await until("Save did not present an owned settings warning") { settings.attachedSheet != nil }
        let warning = try require(settings.attachedSheet, "Missing native warning")
        let warningView = try require(warning.contentView, "Missing warning content")
        let labels = views(warningView).compactMap { ($0 as? NSTextField)?.stringValue }
        let okay = try control(NSButton.self, in: warning, label: "确定")
        try check(warning.sheetParent === settings && owner.attachedSheet === settings &&
                  labels.contains("检查设置") && labels.contains("编译延迟须为 400–10000 毫秒，字号须为 10–30。") &&
                  warning.defaultButtonCell === okay.cell, "Wrong native warning text, ownership or default action")
        try printJSON(["value": value, "warningMilliseconds": elapsed(started), "warningLiveBytes": heap() - before])
        okay.performClick(nil)
        try await until("Closing the warning did not restore the invalid input's focus") {
            settings.attachedSheet == nil && owner.attachedSheet === settings &&
                field.currentEditor() != nil && settings.firstResponder === field.currentEditor()
        }
        let typed = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        try check(typed == value, "Returning from the warning lost the typed value")
    }

    static func control<T: NSControl>(_ type: T.Type, in sheet: NSWindow, label: String) throws -> T {
        let root = try require(sheet.contentView, "Missing settings contents")
        return try require(views(root).compactMap { $0 as? T }.first {
            $0.accessibilityLabel() == label || ($0 as? NSButton)?.title == label
        }, "Missing settings control \(label)")
    }

    static func enter(_ text: String, into field: NSTextField, in sheet: NSWindow) throws {
        try check(sheet.makeFirstResponder(field), "Settings field did not focus")
        let editor = try require(field.currentEditor() as? NSTextView, "No live AppKit field editor")
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }

    static func inspectedFont(_ editor: SourceEditor) throws -> NSFont {
        let view = try source(editor)
        let storage = try require(view.textStorage, "Missing text storage")
        return try require(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, "Missing drawn font")
    }

    static func recordProportionalGlyphs(_ view: NSTextView) throws {
        let layout = try require(view.layoutManager, "Missing source glyph layout")
        let range = (view.string as NSString).range(of: "Wiii")
        try check(range.location != NSNotFound, "Missing matching WPF proportional text")
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        try check(glyphs.length == 4, "The proportional fixture has unexpected glyph shaping")
        let x = glyphs.location..<NSMaxRange(glyphs)
        let positions = x.map { layout.location(forGlyphAt: $0).x }
        let w = positions[1] - positions[0]
        let i = positions[2] - positions[1]
        try check(abs(w - 7.75) < 0.05 && abs(i - 7.75) < 0.05, "The native Arial caret did not follow the fixed half-em grid")
        try printJSON(["font": "ArialMT", "size": 15.5, "capitalWAdvance": w, "lowercaseIAdvance": i])
    }

    static func expectFace(_ editor: SourceEditor, name: String, size: CGFloat) throws {
        let actual = try inspectedFont(editor)
        try check(actual.fontName == name && actual.pointSize == size,
                  "Expected \(name) \(size), got \(actual.fontName) \(actual.pointSize)")
    }

    static func source(_ editor: SourceEditor) throws -> NSTextView {
        try require(views(editor).compactMap { $0 as? NSTextView }.first, "Missing source text view")
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func sameFile(_ opened: String?, _ fixture: String) -> Bool {
        guard let opened else { return false }
        return URL(fileURLWithPath: opened).resolvingSymlinksInPath()
            == URL(fileURLWithPath: fixture).resolvingSymlinksInPath()
    }

    static func until(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<550 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message)
    }

    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(message) }
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    static func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }

    static func printJSON(_ dictionary: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: dictionary, options: [.sortedKeys]), as: UTF8.self))
    }
}
