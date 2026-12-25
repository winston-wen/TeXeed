import AppKit

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    private static let nextDraft = "下一条未发送草稿"

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        NSApp.run()
    }

    private static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1], scenario = CommandLine.arguments[2], prompt = CommandLine.arguments[3]
        let reopen = CommandLine.arguments.contains("--reopen")
        let baseline = CommandLine.arguments.contains("--baseline")
        let window = TeXeedWindow(contentRect: NSRect(x: -4500, y: 50, width: 970, height: 710),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        controller.show(root: root, selecting: "root")

        let reader = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 回答阅读区" }, "Reader missing")
        let composer = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "Composer missing")
        try await until("the original appears") { reader.string.contains("这句话只说明约定的范围。") }
        if reopen {
            try check(composer.string == nextDraft, "The next draft disappeared after reopening")
            try check(reader.string.contains("已写回第 1 轮的公式"), "The receipt disappeared after reopening")
            let linkedRows = sentLinks(reader)
            if scenario == "mixed" {
                try check(linkedRows.count == 4 && reader.string.contains("原文已更新"), "The reopened receipt lost references, attachments or the update marker")
            } else if scenario == "files" {
                try check(linkedRows.count == 2, "The reopened receipt lost its two attachment links")
            }
            if scenario == "mixed" || scenario == "files" {
                return ["reopenDraftPreserved": true, "reopenedLinks": linkedRows.count,
                        "attachment": try await inspectAttachment(in: view, reader: reader, window: window, mixed: scenario == "mixed")]
            }
            return ["reopenDraftPreserved": true, "reopenedLinks": linkedRows.count]
        }

        func sendButton() -> NSButton? {
            views(view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && ($0.title == "发送" || $0.accessibilityLabel() == "发送" || $0.toolTip == "发送")
            }
        }
        _ = window.makeFirstResponder(composer)
        composer.insertText(prompt, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try await until("the send button is ready") { sendButton()?.isEnabled == true }
        let startHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try require(sendButton(), "Send button missing").performClick(nil)
        let signal = URL(fileURLWithPath: root).appendingPathComponent("model-entered")
        try await until("the new receipt is visible while the model is still waiting") {
            FileManager.default.fileExists(atPath: signal.path) && (baseline || reader.string.contains(prompt) && composer.string.isEmpty)
        }
        let waiting = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let waitingHeap = heap() - startHeap
        let waitingControls = visibleControls(view)
        let attached = scenario == "mixed" || scenario == "files"
        let attachmentsVisible = reader.string.contains("local-upload.txt") && reader.string.contains("local-reference.txt")
        try check(baseline || !attached || attachmentsVisible,
                  "Both attachment names are required in the pending receipt")
        try check(scenario != "mixed" || reader.string.contains("只解释这句话，不要修改。"), "The discussion annotation disappeared")
        _ = window.makeFirstResponder(composer)
        composer.insertText(nextDraft, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        let fixture = URL(fileURLWithPath: root)
        func release(_ stage: String) {
            FileManager.default.createFile(atPath: fixture.appendingPathComponent(stage + "-release").path, contents: Data())
        }
        var viewport: [[String: Any]] = []
        let landmark = "后文的第 24 段。"
        let port = try require(reader.enclosingScrollView, "No reading scroll view")
        func range() -> NSRange { (reader.string as NSString).range(of: landmark) }
        func screenY() -> CGFloat? {
            let selected = range()
            guard selected.location != NSNotFound, let manager = reader.layoutManager else { return nil }
            manager.ensureLayout(forCharacterRange: selected)
            let glyph = manager.glyphIndexForCharacter(at: selected.location)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + reader.textContainerOrigin.y - port.documentVisibleRect.minY
        }
        var beforeY: CGFloat?
        if scenario == "viewport" {
            let clip = port.contentView
            var bounds = clip.bounds
            bounds.origin.y += try require(screenY(), "Later paragraph missing") - bounds.height * 0.60
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            port.reflectScrolledClipView(clip)
            let oldY = clip.bounds.minY
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -55, wheel2: 0, wheel3: 0)
            if let wheel, let event = NSEvent(cgEvent: wheel) { port.scrollWheel(with: event) }
            try await until("actual reading scroll while the model is held") { clip.bounds.minY > oldY + 15 }
            try check(window.makeFirstResponder(reader), "Could not focus reading area")
            reader.setSelectedRange(range())
            try await Task.sleep(for: .milliseconds(100))
            beforeY = try require(screenY(), "No position before write-back")
            try check(beforeY! > 0 && beforeY! < clip.bounds.height, "The selected paragraph is not visible")
        }
        func checkViewport(_ stage: String) throws {
            guard let beforeY else { return }
            let y = try require(screenY(), "Later reading text missing after \(stage)")
            let focus = window.firstResponder === reader
            let selected = reader.selectedRange() == range()
            viewport.append(["stage": stage, "beforeY": beforeY, "afterY": y, "shift": y - beforeY,
                             "readingFocus": focus, "selectionPreserved": selected])
            if ProcessInfo.processInfo.environment["TEXEED_RECORD_REVISION_SEND_VIEWPORT"] != "1" {
                try check(abs(y - beforeY) < 0.5 && focus && selected,
                          "Reading moved after \(stage): \(beforeY) to \(y), focus \(focus), selection \(selected)")
            }
        }
        release("model")
        if scenario == "approval" {
            func dialog() -> NSWindow? { window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval" } }
            try await until("approval is attached to the project window") { dialog() != nil }
            let approval = try require(dialog(), "Approval window missing")
            try check(approval.parent === window && approval.defaultButtonCell == nil, "Wrong owner or default approval")
            let content = try require(approval.contentView, "Approval contents missing")
            let allow = try require(views(content).compactMap { $0 as? NSButton }.first { $0.title == "同意修改" }, "Approval button missing")
            allow.performClick(nil)
            try await until("approval closes") { dialog() == nil }
        }
        if scenario == "viewport" {
            for (stage, number) in [("primary", 1), ("related", 2)] {
                try await until("the saved \(stage) revision is displayed") {
                    FileManager.default.fileExists(atPath: fixture.appendingPathComponent(stage + "-entered").path) &&
                        reader.string.contains("第 \(number) 轮新增的第 14 段。")
                }
                try await Task.sleep(for: .milliseconds(150))
                try checkViewport(stage)
                release(stage)
            }
        }
        if !baseline || scenario == "mixed" {
            try await until("the explanation appears in the receipt") { reader.string.contains("限定了约定的适用范围。") }
        }
        try await until("the send button returns") { sendButton()?.isEnabled == true }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        try await Task.sleep(for: .milliseconds(520))
        try checkViewport("finished")
        try check(composer.string == nextDraft, "The next draft disappeared")
        return ["waitingMs": waiting, "elapsedMs": elapsed, "visibleControls": visibleControls(view),
                "waitingControls": waitingControls, "waitingNetHeap": waitingHeap, "settledNetHeap": heap() - startHeap,
                "sentLinks": sentLinks(reader).count, "draftPreserved": true, "attachmentsVisible": attachmentsVisible,
                "viewport": viewport]
    }

    private static func inspectAttachment(in view: AIWorkspaceView, reader: NSTextView, window: NSWindow,
                                          mixed: Bool) async throws -> [String: Any] {
        let upload = "local-upload.txt", path = "local-reference.txt"
        let number = mixed ? 3 : 1
        let recordOnly = ProcessInfo.processInfo.environment["TEXEED_RECORD_ATTACHMENT_INTERACTION"] == "1"
        let boxID = "TeXeed.AI.SentAttachmentPreview"
        let port = try require(reader.enclosingScrollView, "No reading scroll view")
        let storage = try require(reader.textStorage, "Reader storage missing")
        let manager = try require(reader.layoutManager, "Reader layout missing")
        func attachment(_ name: String) -> NSRange { (reader.string as NSString).range(of: name) }
        func openOrClose(_ name: String) throws {
            let range = attachment(name)
            try check(range.location != NSNotFound, "Cannot locate \(name)")
            let key = try require(storage.attribute(.link, at: range.location, effectiveRange: nil), "\(name) is not a link")
            try check(view.textView(reader, clickedOnLink: key, at: range.location), "Could not activate \(name)")
        }
        func preview() -> NSView? { views(reader).first { $0.accessibilityIdentifier() == boxID } }
        func previewHeader() -> NSView? {
            preview().map { holder in views(holder).first { $0.accessibilityIdentifier() == boxID + ".Header" } ?? holder }
        }
        func caption() -> NSTextField? { previewHeader()?.subviews.compactMap { $0 as? NSTextField }.first }
        func firstResponder() -> String {
            if window.firstResponder === reader { return "reader" }
            if window.firstResponder === window { return "project-window" }
            guard let control = window.firstResponder as? NSView else { return "none" }
            let identifier = control.accessibilityIdentifier()
            return identifier.isEmpty ? String(describing: type(of: control)) : identifier
        }
        func key(_ code: UInt16, _ literal: String) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                  windowNumber: window.windowNumber, context: nil, characters: literal,
                  charactersIgnoringModifiers: literal, isARepeat: false, keyCode: code), "Key event missing")
            window.firstResponder?.keyDown(with: event)
        }
        func screenY(_ label: String) throws -> CGFloat {
            let selected = attachment(label)
            try check(selected.location != NSNotFound, "Text missing: \(label)")
            manager.ensureLayout(forCharacterRange: selected)
            let glyph = manager.glyphIndexForCharacter(at: selected.location)
            return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + reader.textContainerOrigin.y - port.documentVisibleRect.minY
        }
        func frame(_ item: NSView) -> [CGFloat] {
            let rect = reader.convert(item.bounds, from: item).offsetBy(dx: 0, dy: -port.documentVisibleRect.minY)
            return [rect.minX, rect.minY, rect.width, rect.height]
        }

        let receipt = "已写回第 1 轮的公式"
        reader.scrollRangeToVisible(attachment(upload))
        try check(window.makeFirstResponder(reader), "Could not focus the sent link")
        reader.setSelectedRange(NSRange(location: attachment(upload).location, length: 0))
        let originalY = try screenY(receipt)
        let linkY = try screenY(path)
        let startHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try openOrClose(upload)
        try await until("the attachment preview mounts") { caption()?.stringValue == "原文 · \(number)" }
        view.layoutSubtreeIfNeeded()
        let mounted = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let header = try require(previewHeader(), "Missing preview header")
        let title = try require(caption(), "Missing preview title")
        let close = try require(header.subviews.compactMap { $0 as? NSButton }.first, "Missing preview close")
        let geometry = ["header": frame(header), "label": frame(title), "close": frame(close)]
        let initialFocus = firstResponder()
        let receiptShift = try screenY(receipt) - originalY
        let linkShift = try screenY(path) - linkY
        try await Task.sleep(for: .milliseconds(160))
        let settled = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let netHeap = heap() - startHeap
        let controls = visibleControls(view)

        try key(53, "\u{1b}")
        try await Task.sleep(for: .milliseconds(60))
        let escapeClosed = preview() == nil
        if recordOnly && !escapeClosed { try openOrClose(upload) }
        try await until("preview closes after Escape or the baseline reset") { preview() == nil }
        if recordOnly {
            try openOrClose(upload)
        } else {
            try check(initialFocus == "TeXeed.AI.SentAttachmentLink" && firstResponder() == initialFocus, "Opening and Escape should keep the attachment link focused")
            try check(abs(header.frame.height - 18.9) < 0.1 && abs(close.frame.width - 17.8) < 0.1, "Preview controls do not match the observed bounds")
            try check(abs(receiptShift - 36.9) < 0.5 && abs(linkShift) < 0.5, "Preview moved the wrong text")
            try key(49, " ")
            try check(preview() == nil, "Space opened the attachment link")
            try key(36, "\r")
        }
        try await until("the first preview reopens") { caption()?.stringValue == "原文 · \(number)" }
        try openOrClose(path)
        try await until("the other entry replaces the first preview") { caption()?.stringValue == "原文 · \(number + 1)" }
        let nextClose = try require(previewHeader()?.subviews.compactMap { $0 as? NSButton }.first, "Missing replacement close")
        if recordOnly { _ = window.makeFirstResponder(nextClose) }
        else {
            try key(48, "\t")
            try check(window.firstResponder === nextClose, "Tab did not focus the open preview's close control")
        }
        nextClose.performClick(nil)
        try await until("the preview closes") { preview() == nil }
        let afterFocus = firstResponder()
        if !recordOnly {
            try check(afterFocus == "project-window", "Closing should return focus to the project window")
            try openOrClose(upload)
            try await until("the preview opens for body focus") { preview() != nil }
            _ = window.makeFirstResponder(reader)
            reader.setSelectedRange(NSRange(location: attachment(receipt).location, length: 0))
            try key(53, "\u{1b}")
            try await until("Escape closes from inside the same turn") { preview() == nil }
            try check(firstResponder() == "reader", "Escape moved the reader focus")
            window.setContentSize(NSSize(width: 550, height: 553))
            view.layoutSubtreeIfNeeded()
            reader.scrollRangeToVisible(attachment(path))
            try openOrClose(path)
            try await until("the narrow-pane preview is visible") { previewHeader() != nil }
            view.layoutSubtreeIfNeeded()
            let narrowClose = try require(previewHeader()?.subviews.compactMap { $0 as? NSButton }.first, "The narrow preview lost its close button")
            let right = reader.convert(narrowClose.bounds, from: narrowClose).maxX
            try check(right <= port.documentVisibleRect.maxX, "The close button was clipped after narrowing the pane")
            try openOrClose(path)
            try await until("the second click closes the narrow preview") { preview() == nil }
        }
        return ["geometry": geometry, "receiptShift": receiptShift, "lastLinkShift": linkShift,
                "escapeClosed": escapeClosed, "openFocus": initialFocus, "closeFocus": afterFocus,
                "mountMs": mounted, "settledMs": settled, "netHeap": netHeap, "visibleControls": controls]
    }

    private static func sentLinks(_ reader: NSTextView) -> Set<String> {
        guard let storage = reader.textStorage else { return [] }
        var links = Set<String>()
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let key = value as? String, key.hasPrefix("texeed-reference:") { links.insert(key) }
        }
        return links
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func visibleControls(_ view: NSView) -> Int {
        views(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
    }

    private static func heap() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func until(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Failure("Timeout: \(message)")
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
}
