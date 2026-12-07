import AppKit
import Darwin

@MainActor private final class FileMenuWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class MenuOpenMeter: NSObject, NSMenuDelegate {
    var openedAt: TimeInterval?
    weak var menu: NSMenu?
    func menuWillOpen(_ menu: NSMenu) { openedAt = ProcessInfo.processInfo.systemUptime }
    @objc func cancel(_ timer: Timer) { menu?.cancelTrackingWithoutAnimation() }
}

@main @MainActor private enum PracticeFileProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static let title = "合成证据 · 添加附件"
    static let snippet = "请添加一份材料吧 {{file:evidence:合成证据}}"
    static let captions = ["上传文件", "引用文件", "引用文件夹"]

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted])
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func fixture() throws -> AINotebook {
        let token = "{{file:evidence:合成证据}}"
        let field: [String: Any] = ["type": "file", "id": "evidence", "label": "合成证据", "token": token,
                                    "start": (snippet as NSString).range(of: token).location, "value": "",
                                    "locked": false, "attachments": []]
        let form: [String: Any] = ["state": "practice", "canConfirm": false, "canUnlock": false, "canSubmit": true,
                                   "blocks": [["segmentId": "attachment-answer", "fields": [field]]]]
        let segment: [String: Any] = ["id": "attachment-answer", "kind": "final", "revision": "original", "text": snippet]
        let turn: [String: Any] = ["id": "form", "question": "练习附件", "answer": snippet, "incomplete": false,
                                   "sentTime": "", "answerTime": "", "segments": [segment], "form": form, "references": [],
                                   "attachmentNames": [], "hasRevisions": false, "hasRevisionDraft": false]
        let session: [String: Any] = ["id": "root", "title": "附件测试", "draft": "主输入草稿", "turns": [turn],
                                      "permission": "readOnly", "references": [], "attachments": [], "children": []]
        return try JSONDecoder().decode(AINotebook.self, from: JSONSerialization.data(withJSONObject:
            ["activeConversationId": "root", "conversations": [session]]))
    }

    static func run() async throws -> [String: Any] {
        let capture = CommandLine.arguments.contains("--capture")
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let frame = NSRect(x: -2600, y: 90, width: 876, height: 727)
        let window = FileMenuWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        let pane = AIWorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = pane
        window.orderBack(nil)
        defer { window.close() }
        let model = try fixture()
        let loadingHeap = heap()
        let loading = ProcessInfo.processInfo.systemUptime
        pane.show(model)
        pane.layoutSubtreeIfNeeded()
        let loadDispatch = ms(since: loading)
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
        let loadHeap = heap() - loadingHeap
        let loadSettled = ms(since: loading)
        let button = try require(views(pane).compactMap { $0 as? NSButton }.first { $0.title == title }, "missing fixture button")
        let buttonPanel = button.convert(button.bounds, to: pane)
        let local = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let click = window.convertPoint(toScreen: local)
        var options = [String]()
        var openMS: Double = 0
        var measuredMenu = [CGFloat]()
        var measuredRows = [[CGFloat]]()
        var openedColors = [[Int]]()
        var attachmentRequests = [String]()
        pane.onPracticeAttachment = { _, _, kind in attachmentRequests.append(kind) }
        let baseHeap = heap()
        let started = ProcessInfo.processInfo.systemUptime

        #if PRACTICE_VECTOR_FILE
        let source = try require(button as? AIPracticeFileButton, "wrong field view")
        let idle = capture ? try paint(button, file: output.appendingPathComponent("button-idle.png")) : nil
        source.openPickerMenu(at: click)
        openMS = ms(since: started)
        let menu = try require(NSApp.windows.last { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeFileMenu" }, "missing child menu")
        let body = try require(menu.contentView.flatMap { views($0).first { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeFileMenuBody" } }, "missing menu body")
        let rows = body.subviews.compactMap { $0 as? NSButton }
        options = rows.map(\.title)
        let placed = menu.convertToScreen(body.convert(body.bounds, to: nil))
        measuredMenu = [placed.minX - click.x, placed.maxY - click.y, placed.width, placed.height]
        measuredRows = rows.map { rect($0.frame) }
        if let idle {
            let opened = try paint(button, file: output.appendingPathComponent("button-open.png"))
            _ = try paint(body, file: output.appendingPathComponent("menu-open.png"))
            openedColors = [try pixel(idle, x: 4, y: 12), try pixel(opened, x: 4, y: 12)]
            try check(openedColors[0][3] == 0 && openedColors[1] == [75, 66, 66, 255],
                      "button lost its transparent idle fill or highlighted menu state: \(openedColors)")
        }
        try check(menu.parent === window && source.isPickerMenuOpen && window.firstResponder === source,
                  "the popup was not owned or stole native focus")
        try await Task.sleep(for: .milliseconds(25))
        let escape = try key(53, "\u{1b}", window: window)
        try check(source.routePickerKey(escape) && !source.isPickerMenuOpen && window.firstResponder === source,
                  "Escape did not close menu and keep the button focused")
        #else
        let context = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: local, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            "missing historical pointer event")
        let native = try require(button.menu(for: context), "missing historical AppKit menu")
        let meter = MenuOpenMeter()
        native.delegate = meter
        meter.menu = native
        let close = Timer(timeInterval: 0.025, target: meter, selector: #selector(MenuOpenMeter.cancel), userInfo: nil, repeats: false)
        RunLoop.main.add(close, forMode: .eventTracking)
        RunLoop.main.add(close, forMode: .default)
        native.popUp(positioning: nil, at: local, in: window.contentView)
        close.invalidate()
        if let began = meter.openedAt { openMS = (began - started) * 1000 }
        options = native.items.map(\.title)
        #endif

        let closeMS = ms(since: started)
        try await Task.sleep(for: .milliseconds(60))
        pane.layoutSubtreeIfNeeded()
        let settledMS = ms(since: started)
        let liveBytes = heap() - baseHeap
        let visible = views(pane).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        var cases: [[String: Any]] = []
        #if PRACTICE_VECTOR_FILE
        try check(options == captions, "menu order differs")
        try check(abs(buttonPanel.minX - 207.247) < 0.25 && abs(buttonPanel.width - 176.36) < 0.25 &&
                  abs(buttonPanel.height - 29.4) < 0.1, "button hit bounds differ: \(buttonPanel)")
        try check(zip(measuredMenu, [0, 0, 130, 85.72]).allSatisfy { abs($0 - $1) < 0.04 },
                  "menu outer edge does not match the pointer and WPF dimensions: \(measuredMenu)")
        for (index, row) in measuredRows.enumerated() {
            let expected = [5.0, 5.0 + 25.24 * CGFloat(index), 120, 25.24]
            try check(zip(row, expected).allSatisfy { abs($0 - $1) < 0.01 }, "wrong menu item frame")
        }
        try check(attachmentRequests.isEmpty, "opening/canceling the context menu emitted a picker request")
        if capture {
            source.openPickerMenu(at: click)
            _ = source.routePickerKey(try key(125, "\u{f701}", window: window))
            _ = source.routePickerKey(try key(36, "\r", window: window))
            try check(attachmentRequests == ["upload"] && !source.isPickerMenuOpen && window.firstResponder === source,
                      "menu keyboard dispatch didn't restore the selected control")
            for kind in AIPracticeFileButton.Selection.allCases {
                let picker = kind.makePanel(projectRoot: output.path)
                picker.alphaValue = 0
                let index = AIPracticeFileButton.Selection.allCases.firstIndex(of: kind)!
                let titles = ["选择要上传的文件", "选择要引用的文件", "选择要引用的文件夹"]
                try check(picker.title == titles[index] && picker.message == titles[index] && picker.canChooseDirectories == (kind == .directory) &&
                          picker.canChooseFiles == (kind != .directory) && picker.allowsMultipleSelection == (kind != .directory),
                          "native picker options differ")
                var answer: NSApplication.ModalResponse?
                AIPracticeFileButton.presentPicker(picker, on: window, stillCurrent: { true }) { answer = $0 }
                try await until("real sheet became owned by main window") { window.attachedSheet === picker && picker.sheetParent === window }
                picker.cancel(nil)
                try await until("cancel returns intended native focus") { answer == .cancel && window.attachedSheet == nil && window.firstResponder === source }
                cases.append(["kind": kind.rawValue, "title": picker.title ?? "", "owner": true, "returnFocus": true])
            }
        }
        #endif
        return ["button": rect(buttonPanel), "menu": measuredMenu, "rows": measuredRows, "options": options, "pickerCases": cases,
                "openedColors": openedColors,
                "requests": attachmentRequests, "metrics": ["showDispatchMS": loadDispatch, "showSettledMS": loadSettled, "showHeap": loadHeap,
                  "openedMS": openMS, "dismissedMS": closeMS, "settledMS": settledMS, "liveBytesChanged": liveBytes, "visibleControls": visible]]
    }

    static func key(_ code: UInt16, _ text: String, window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code), "cannot create key event")
    }
    static func paint(_ view: NSView, file: URL) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        let image = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 4),
            pixelsHigh: Int(size.height * 4), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "couldn't capture the vector paint")
        image.size = size
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: file)
        return image
    }
    static func pixel(_ image: NSBitmapImageRep, x: Int, y: Int) throws -> [Int] {
        let c = try require(image.colorAt(x: x * 4, y: y * 4)?.usingColorSpace(.sRGB), "missing captured color")
        return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { Int(($0 * 255).rounded()) }
    }
    static func until(_ label: String, _ test: () -> Bool) async throws {
        for _ in 0 ..< 100 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: " + label)
    }
    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    static func rect(_ box: NSRect) -> [CGFloat] { [box.minX, box.minY, box.width, box.height] }
    static func ms(since start: TimeInterval) -> Double { (ProcessInfo.processInfo.systemUptime - start) * 1000 }
    static func check(_ ok: Bool, _ text: String) throws { if !ok { throw Failure(errorDescription: text) } }
    static func require<T>(_ value: T?, _ text: String) throws -> T {
        guard let value else { throw Failure(errorDescription: text) }
        return value
    }
    static func heap() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
}
