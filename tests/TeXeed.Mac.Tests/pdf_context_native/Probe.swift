import AppKit
import Darwin
import PDFKit

@MainActor private final class FeatureMenuTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "功能专用操作", action: nil, keyEquivalent: "")
        return menu
    }
}

@main @MainActor
private struct PDFContextProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.contains("--measure-source-menus") {
                    try await measureSourceMenus()
                } else {
                    try await run()
                }
            }
            catch {
                FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
            exit(0)
        }
        app.run()
        exit(2)
    }

    static func run() async throws {
        let app = NSApplication.shared
        var displayedMenus: [[String]] = []
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                displayedMenus.append(menu.items.map(\.title))
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(tracking) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let pdf = root.appendingPathComponent("preview.pdf")
        var paper = CGRect(x: 0, y: 0, width: 320, height: 440)
        guard let author = CGContext(pdf as CFURL, mediaBox: &paper, nil) else { throw Failure("Cannot make fixture PDF") }
        author.beginPDFPage(nil)
        author.setFillColor(CGColor(gray: 0.2, alpha: 1))
        author.fill(CGRect(x: 80, y: 160, width: 90, height: 90))
        author.endPDFPage()
        author.closePDF()

        let window = TeXeedWindow(contentRect: NSRect(x: -2500, y: 50, width: 940, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = try unwrap(window.contentView, "Missing window content")
        let primary = PDFPreview(frame: NSRect(x: 0, y: 0, width: 470, height: 560))
        let dock = PDFPreview(frame: NSRect(x: 470, y: 0, width: 470, height: 560))
        host.addSubview(primary)
        host.addSubview(dock)
        var inverse: [(Int, Double, Double)] = []
        var primaryMarkings: [Bool] = []
        var dockMarkings: [Bool] = []
        var captures: [([AIPDFQuote], String)] = []
        primary.onInverse = { inverse.append(($0, $1, $2)) }
        primary.onAnnotationModeChanged = { primaryMarkings.append($0) }
        dock.onAnnotationModeChanged = { dockMarkings.append($0) }
        primary.onAnnotateSelection = { captures.append(($0, $1)) }
        dock.onAnnotateSelection = { _, _ in }
        primary.display(pdf)
        dock.display(pdf)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        func windowPoint(_ point: CGPoint, _ preview: PDFPreview) throws -> CGPoint {
            let viewer = try unwrap(preview.subviews.first { $0 is PDFView } as? PDFView, "Missing PDF view")
            let page = try unwrap(viewer.document?.page(at: 0), "Missing fixture page")
            return viewer.convert(viewer.convert(point, from: page), to: nil)
        }

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = [], count: Int = 1,
                   in target: NSWindow? = nil) throws -> NSEvent {
            try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: (target ?? window).windowNumber,
                                          context: nil, eventNumber: 0, clickCount: count, pressure: 1), "Cannot make mouse event")
        }

        let point = try windowPoint(CGPoint(x: 120, y: 200), primary)
        let dockPoint = try windowPoint(CGPoint(x: 120, y: 200), dock)
        let menu = primary.contextMenu(at: point)
        try require(menu.items.map(\.title) == ["跳转到源码", "AI 圈点"], "Unexpected PDF context menu commands")
        try require(menu.items.allSatisfy(\.isEnabled), "Loaded page commands should be enabled")
        menu.performActionForItem(at: 0)
        let location = try unwrap(inverse.last, "Missing SyncTeX position")
        try require(location.0 == 1 && abs(location.1 - 120) < 0.1 && abs(location.2 - 240) < 0.1,
                    "SyncTeX moved to a different page point: \(location)")
        app.sendEvent(try mouse(.leftMouseDown, point, flags: .command))
        try require(inverse.count == 2, "AppKit did not dispatch Command-click before PDFKit")
        let margin = primary.contextMenu(at: CGPoint(x: -900, y: -900))
        try require(!margin.items[0].isEnabled && margin.items[1].isEnabled, "Outside-page SyncTeX must be disabled")

        func click(_ point: CGPoint, control: Bool = false, in target: NSWindow? = nil) throws {
            let flags: NSEvent.ModifierFlags = control ? .control : []
            app.sendEvent(try mouse(control ? .leftMouseDown : .rightMouseDown, point, flags: flags, in: target))
            app.sendEvent(try mouse(control ? .leftMouseUp : .rightMouseUp, point, flags: flags, in: target))
        }

        try click(point)
        try await until({ displayedMenus.count == 1 }, "AppKit did not display the primary PDF context menu")
        try click(dockPoint, control: true)
        try await until({ displayedMenus.count == 2 }, "AppKit did not display the docked PDF Control-click menu")
        try require(displayedMenus == [["跳转到源码", "AI 圈点"], ["跳转到源码", "AI 圈点"]],
                    "AppKit displayed a non-TeXeed PDF context menu: \(displayedMenus)")

        let topLeft = try windowPoint(CGPoint(x: 90, y: 240), primary)
        let bottomRight = try windowPoint(CGPoint(x: 150, y: 180), primary)
        func drag() throws {
            for (type, place) in [(NSEvent.EventType.leftMouseDown, topLeft), (.leftMouseDragged, point), (.leftMouseUp, bottomRight)] {
                try require(primary.handlePreviewEvent(try mouse(type, place)), "Lost PDF rectangle gesture \(type.rawValue)")
            }
        }

        try drag()
        try require(captures.isEmpty && primaryMarkings.isEmpty, "Unarmed drag must wait for context confirmation")
        primary.contextMenu(at: point).performActionForItem(at: 1)
        try await until({ captures.count == 1 }, "First PDF drag did not produce a capture")
        try verify(captures[0])
        let expected = primary.convert(topLeft, from: nil)
        let anchor = try unwrap(primary.annotationAnchor, "Missing annotation popup anchor")
        try require(abs(anchor.minX - expected.x - 4) < 2 && abs(anchor.maxY - expected.y) < 2,
                    "Popup anchor is detached from the selected PDF area: \(anchor)")

        primary.contextMenu(at: point).performActionForItem(at: 1)
        let marking = primary.contextMenu(at: point)
        try require(primaryMarkings == [true] && dockMarkings.isEmpty, "Drawing mode should affect only the originating pane")
        try require(marking.items.map(\.title) == ["跳转到源码", "AI 圈点", "结束 AI 圈点"] && !marking.items[1].isEnabled,
                    "Drawing menu should expose End and disable empty capture")
        try drag()
        try await until({ captures.count == 2 }, "Active PDF drag did not produce a capture")
        try verify(captures[1])
        _ = primary.handlePreviewEvent(try mouse(.rightMouseDown, point, count: 2))
        _ = primary.handlePreviewEvent(try mouse(.rightMouseUp, point, count: 2))
        try require(primaryMarkings == [true, false] && primary.contextMenu(at: point).items.count == 2,
                    "Secondary double-click must end marking without opening a menu")

        let view = try unwrap(primary.subviews.first { $0 is PDFView } as? PDFView, "Missing primary PDF view")
        let shown = try unwrap(view.document, "Missing loaded PDF")
        primary.restoreReadingState(.init(page: 1, zoom: 1.37, fitWidth: false, x: nil, y: nil))
        primary.display(pdf)
        try require(view.document === shown && abs((primary.readingState()?.zoom ?? 0) - 1.37) < 0.01,
                    "Republishing identical PDF bytes replaced the document or moved its zoom")
        let rebuilt = root.appendingPathComponent("rebuilt.pdf")
        guard let writer = CGContext(rebuilt as CFURL, mediaBox: &paper, nil) else { throw Failure("Cannot make rebuilt PDF") }
        for _ in 0..<2 {
            writer.beginPDFPage(nil)
            writer.setFillColor(CGColor(gray: 0.4, alpha: 1))
            writer.fill(CGRect(x: 30, y: 50, width: 80, height: 100))
            writer.endPDFPage()
        }
        writer.closePDF()
        try Data(contentsOf: rebuilt).write(to: pdf, options: .atomic)
        primary.display(pdf)
        try require(view.document !== shown && primary.pageCount == 2,
                    "Changed PDF bytes at the same URL did not load")
        menu.performActionForItem(at: 0)
        try require(inverse.count == 2, "An old menu navigated a replaced PDF")

        let textWindow = TeXeedWindow(contentRect: NSRect(x: -3100, y: 50, width: 550, height: 430),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        textWindow.isReleasedWhenClosed = false
        let plain = NSTextView(frame: NSRect(x: 20, y: 180, width: 180, height: 80))
        plain.string = "项目搜索或编辑"
        plain.setSelectedRange(NSRange(location: 0, length: 2))
        let feature = FeatureMenuTextView(frame: NSRect(x: 250, y: 180, width: 180, height: 80))
        let passive = NSTextField(labelWithString: "说明文字")
        passive.isSelectable = true
        passive.frame = NSRect(x: 20, y: 130, width: 170, height: 30)
        let field = NSTextField(string: "当前设置")
        field.frame = NSRect(x: 250, y: 130, width: 170, height: 30)
        for view in [plain, feature, passive, field] { textWindow.contentView?.addSubview(view) }
        textWindow.orderFrontRegardless()
        defer { textWindow.orderOut(nil) }
        let editingMenu = TeXeedTextContextMenu.editing(plain)
        try require(editingMenu.items.map(\.title) == ["剪切", "复制", "粘贴"], "Unexpected text context operations")
        try require(editingMenu.items[0].isEnabled && editingMenu.items[1].isEnabled, "Selected text should enable cut and copy")
        plain.isEditable = false
        let readOnly = TeXeedTextContextMenu.editing(plain)
        try require(readOnly.items.map(\.isEnabled) == [false, true, false], "Read-only text should only allow copy")
        plain.isEditable = true

        try click(CGPoint(x: 60, y: 220), in: textWindow)
        try click(CGPoint(x: 60, y: 220), control: true, in: textWindow)
        try click(CGPoint(x: 290, y: 220), in: textWindow)
        try click(CGPoint(x: 60, y: 143), in: textWindow)
        try click(CGPoint(x: 290, y: 143), in: textWindow)
        try require(Array(displayedMenus.dropFirst(2)) == [["剪切", "复制", "粘贴"], ["剪切", "复制", "粘贴"],
                                                         ["功能专用操作"], ["剪切", "复制", "粘贴"]],
                    "Scoped fallbacks changed feature or passive control routing: \(displayedMenus)")

        plain.isEditable = false
        plain.setSelectedRange(NSRange(location: 0, length: 2))
        let selectedRect = plain.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let selectedPoint = textWindow.convertPoint(fromScreen: CGPoint(x: selectedRect.midX, y: selectedRect.midY))
        try click(CGPoint(x: 180, y: 220), in: textWindow)
        try require(displayedMenus.count == 6, "Read-only context appeared outside the selected text")
        try click(selectedPoint, in: textWindow)
        try require(displayedMenus.count == 7 && displayedMenus.last == ["剪切", "复制", "粘贴"],
                    "Read-only context did not open on the selected text: \(displayedMenus)")

        let sheet = NSAlert()
        sheet.messageText = "TeXeed context fixture"
        let accessory = NSTextField(string: "对话框输入")
        accessory.frame = NSRect(x: 0, y: 0, width: 240, height: 28)
        sheet.accessoryView = accessory
        var closed = false
        sheet.beginTeXeedSheetModal(for: textWindow) { _ in closed = true }
        try await until({ sheet.window.sheetParent === textWindow }, "Accessory sheet did not attach")
        let sheetPoint = accessory.convert(CGPoint(x: accessory.bounds.midX, y: accessory.bounds.midY), to: nil)
        try click(sheetPoint, control: true, in: sheet.window)
        try require(displayedMenus.count == 8 && displayedMenus.last == ["剪切", "复制", "粘贴"],
                    "Owned accessory sheet did not get the TeXeed text menu: \(displayedMenus)")
        textWindow.endSheet(sheet.window, returnCode: .cancel)
        try await until({ closed }, "Accessory sheet completion did not run")

        let outside = NSWindow(contentRect: NSRect(x: -3200, y: 50, width: 420, height: 300),
                               styleMask: [.titled], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        let outsideText = NSTextView(frame: NSRect(x: 20, y: 150, width: 180, height: 80))
        outsideText.string = "System text context remains available"
        outside.contentView?.addSubview(outsideText)
        outside.orderFrontRegardless()
        defer { outside.orderOut(nil) }
        try click(CGPoint(x: 60, y: 185), in: outside)
        try require(displayedMenus.count == 9 && (displayedMenus.last?.count ?? 0) > 3,
                    "A window outside the TeXeed menu policy lost its AppKit menu: \(displayedMenus)")
        let sourceFixture = SourceContextFixture()
        defer { sourceFixture.window.orderOut(nil) }
        func checkSourceMenu(_ path: String, _ text: String, editable: Bool = true) throws -> NSMenu {
            let place = try sourceFixture.select(path, text, editable: editable)
            let previous = displayedMenus.count
            try click(place.point, in: sourceFixture.window)
            let rows = ["批注到当前会话", "", "撤销", "重做", "", "剪切", "复制", "粘贴", "全选", "",
                        "切换注释", "增加缩进", "减少缩进", "查找", "替换", "格式化文档"]
            try require(displayedMenus.count == previous + 1 && displayedMenus.last == rows,
                        "Unexpected native source menu rows for \(path)")
            let menu = try place.menu()
            try require(menu.items[0].isEnabled && menu.items[6].isEnabled && menu.items[5].isEnabled == editable,
                        "Source selection must enable annotation/copy and limit cut to editable text")
            return menu
        }
        var quotes: [AISourceQuote] = []
        sourceFixture.source.onAnnotateSelection = { quotes = $0 }
        let texMenu = try checkSourceMenu("example.tex", SourceContextFixture.tex)
        try require(texMenu.items.suffix(6).allSatisfy(\.isEnabled), "A TeX source command is unavailable")
        texMenu.performActionForItem(at: 0)
        try require(quotes.count == 1 && quotes[0].text == "物理", "Source annotation captured a different selection")
        texMenu.performActionForItem(at: 15)
        try require(sourceFixture.formatted == 1, "The TeX context did not invoke the formatter")
        texMenu.performActionForItem(at: 10)
        try require(sourceFixture.source.text.hasPrefix("% 物理"), "The TeX context did not toggle the comment")

        let markdownMenu = try checkSourceMenu("notes.md", SourceContextFixture.markdown)
        markdownMenu.performActionForItem(at: 15)
        try require(sourceFixture.formatted == 1, "The Markdown context invoked the TeX formatter")
        try require(markdownMenu.items.suffix(6).allSatisfy(\.isEnabled), "Markdown source command labels were disabled")
        markdownMenu.performActionForItem(at: 10)
        try require(sourceFixture.source.text == SourceContextFixture.markdown, "A TeX context command changed Markdown")

        let readOnlyMenu = try checkSourceMenu("locked.tex", SourceContextFixture.tex, editable: false)
        try require(readOnlyMenu.items.suffix(6).allSatisfy(\.isEnabled), "Read-only source command labels were disabled")
        for action in [10, 11, 12, 15] { readOnlyMenu.performActionForItem(at: action) }
        try require(sourceFixture.formatted == 1 && sourceFixture.source.text == SourceContextFixture.tex,
                    "A source command changed read-only text or invoked the formatter")
        print("PASS source context menu labels, source annotation and formatting safety")

        print("PASS native PDF and text context dispatch, exact SyncTeX point, pane routing, rectangular capture, popup anchor and marking")
    }

    @MainActor private final class SourceContextFixture {
        static let tex = "物理示例\n\\emph{A}\n"
        static let markdown = "物理示例\n\n*正文*\n"
        let window: TeXeedWindow
        let source: SourceEditor
        var formatted = 0

        init() {
            window = TeXeedWindow(contentRect: NSRect(x: -4500, y: 20, width: 640, height: 520),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            source = SourceEditor(frame: NSRect(x: 0, y: 0, width: 640, height: 520))
            window.contentView = source
            source.onFormat = { [weak self] in self?.formatted += 1 }
            source.onAnnotateSelection = { _ in }
            window.orderBack(nil)
        }

        func select(_ filename: String, _ body: String, editable: Bool) throws -> (point: CGPoint, menu: @MainActor () throws -> NSMenu) {
            let path = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(filename).path
            source.openDocument(path: path, text: body)
            source.isEditable = editable
            source.layoutSubtreeIfNeeded()
            let editor = try unwrap(views(in: source).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor },
                                    "Missing source text editor")
            let selection = (body as NSString).range(of: "物理")
            editor.setSelectedRange(selection)
            let glyph = editor.firstRect(forCharacterRange: NSRange(location: selection.location, length: 1), actualRange: nil)
            try require(glyph.width > 0, "Source did not lay out selection")
            let point = window.convertPoint(fromScreen: CGPoint(x: glyph.midX, y: glyph.midY))
            let event = try unwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Cannot make source menu event")
            return (point, { try unwrap(editor.menu(for: event), "Missing source context menu") })
        }

        var visibleControls: Int {
            views(in: source).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        private func views(in root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { views(in: $0) }
        }
    }

    private static func measureSourceMenus() async throws {
        let fixture = SourceContextFixture()
        defer { fixture.window.orderOut(nil) }
        let rounds = 400
        let scenarios = [
            ("tex", "example.tex", SourceContextFixture.tex, true),
            ("markdown", "notes.md", SourceContextFixture.markdown, true),
            ("readOnly", "locked.tex", SourceContextFixture.tex, false)
        ]
        func inUseMallocBytes() -> Int {
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)
            return Int(stats.size_in_use)
        }
        func dispatchFormat(in menu: NSMenu) {
            guard let command = menu.item(at: 15), command.isEnabled, let action = command.action else { return }
            NSApp.sendAction(action, to: command.target, from: command)
        }
        var readings: [[String: Any]] = []
        for (scenario, file, text, editable) in scenarios {
            let selection = try fixture.select(file, text, editable: editable)
            let menu = try selection.menu()
            let visible = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.count
            let controls = fixture.visibleControls
            for _ in 0..<25 { try autoreleasepool { dispatchFormat(in: try selection.menu()) } }
            try await Task.sleep(for: .milliseconds(120))
            let formattedAtStart = fixture.formatted
            let before = inUseMallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<rounds { try autoreleasepool { dispatchFormat(in: try selection.menu()) } }
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try await Task.sleep(for: .milliseconds(120))
            let net = inUseMallocBytes() - before
            readings.append([
                "scenario": scenario, "iterations": rounds, "millisecondsPerMenuAndAction": milliseconds / Double(rounds),
                "netNativeMallocBytes": net, "visibleMenuCommands": visible, "visibleEditorControls": controls,
                "formatCallbackCount": fixture.formatted - formattedAtStart
            ])
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: readings, options: .sortedKeys), as: UTF8.self))
    }

    private static func until(_ condition: () -> Bool, _ failure: String) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(failure)
    }

    private static func verify(_ capture: ([AIPDFQuote], String)) throws {
        try require(capture.0.count == 1 && capture.1.count == 64, "Wrong capture count or PDF fingerprint")
        let box = capture.0[0]
        try require(box.page == 1 && abs(box.x - 90) < 1.5 && abs(box.y - 200) < 1.5
                    && abs(box.width - 60) < 1.5 && abs(box.height - 60) < 1.5, "Wrong PDF selection rectangle")
        let png = try unwrap(Data(base64Encoded: box.imageBase64), "Missing PDF crop PNG")
        try require(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10], "Invalid PDF crop PNG")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message) }
    }
}
