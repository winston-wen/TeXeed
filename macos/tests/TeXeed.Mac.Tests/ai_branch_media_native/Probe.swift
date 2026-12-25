import AppKit

@main @MainActor private enum BranchMediaProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let report = try await run()
                let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
                try data.write(to: URL(fileURLWithPath: CommandLine.arguments[3]).appendingPathComponent("metrics.json"))
                print("PASS draft-origin media, viewport and protected/sent source transitions")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1], output = URL(fileURLWithPath: args[3])
        let ids = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let baseline = args.contains("--baseline")
        let measure = args.contains("--measure")
        let window = NSWindow(contentRect: NSRect(x: 30, y: 50, width: 876, height: 727), styleMask: [.titled,.resizable],
                              backing: .buffered, defer: false)
        if ProcessInfo.processInfo.environment["TEXEED_BRANCH_MEDIA_VISIBLE"] != "1" { window.alphaValue = 0 }
        let view = AIWorkspaceView(frame: window.contentLayoutRect)
        view.applyTheme(dark: true)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        let controller = AIWorkspaceController(view: view, window: window)
        defer { withExtendedLifetime(controller) {}; window.orderOut(nil) }
        let reader = try require(walk(view).compactMap { $0 as? AIReadingTextView }.first, "main reader")
        let composer = try require(walk(view).compactMap { $0 as? AIComposer }.first, "composer")
        let clip = try require(reader.enclosingScrollView?.contentView, "outer clip")

        func select(_ id: String, ready: @escaping () -> Bool) async throws {
            controller.show(root: root, selecting: id)
            try await until("open " + id) { controller.currentConversationID == id && ready() }
            view.layoutSubtreeIfNeeded()
        }
        func part(_ id: String) -> NSView? { walk(view).first { $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor } }
        func controls(_ name: String) -> NSButton? {
            walk(view).compactMap { $0 as? NSButton }.first { !$0.isHiddenOrHasHiddenAncestor && ($0.title == name || $0.accessibilityLabel() == name) }
        }
        func figure(_ name: String, in text: NSTextView) -> (Int, AIReadingPictureAttachment)? {
            guard let storage = text.textStorage else { return nil }
            var answer: (Int, AIReadingPictureAttachment)?
            storage.enumerateAttribute(.texeedReadingPicture, in: NSRange(location: 0, length: storage.length)) { object, range, stop in
                if (object as? AIReadingPicture)?.alternative == name,
                   let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? AIReadingPictureAttachment {
                    answer = (range.location, attachment)
                    stop.pointee = true
                }
            }
            return answer
        }
        func count() -> Int {
            walk(view).filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        func screenshot(_ name: String) throws {
            guard !measure else { return }
            view.displayIfNeeded()
            let image = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "screenshot")
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        }
        func write(_ text: String) {
            _ = window.makeFirstResponder(composer)
            composer.insertText(text, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        }
        func rightSource(checkAlignment: Bool = true) async throws -> [Double] {
            try await until("returned table is mounted") {
                part("TeXeed.AIReadingTable") is AIReadingTable
            }
            let table = try require(part("TeXeed.AIReadingTable") as? AIReadingTable, "returned table")
            let layout = try require(table.textView.layoutManager, "table text layout")
            let source = (table.textView.string as NSString).range(of: "玄武最右栏")
            try check(source.location != NSNotFound, "Returned table missed the sixth column source")
            let glyph = layout.glyphIndexForCharacter(at: source.location)
            let first = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
            let viewport = table.contentView.bounds
            let expected = min(first - 20, table.documentWidth - viewport.width)
            try check(expected > 0, "The source must start past the initial horizontal viewport")
            if checkAlignment { try near(viewport.minX, expected, "right column returned at the WPF horizontal stop") }
            return [viewport.minX, viewport.width, first - viewport.minX]
        }
        func pictureOverTable() async throws -> [Double] {
            func picture() -> AIReadingPictureSurface? {
                reader.subviews.compactMap { $0 as? AIReadingPictureSurface }
                    .first { $0.accessibilityLabel() == "查看图片 · 独立标定图片" }
            }
            let table = try require(part("TeXeed.AIReadingTable") as? AIReadingTable, "returned table")
            try await until("source image projects over the table") {
                picture().map { !$0.frame.intersection(table.frame).isEmpty } == true
            }
            let surface = try require(picture(), "source image surface")
            let intersection = surface.frame.intersection(table.frame).intersection(reader.visibleRect)
            try check(!intersection.isEmpty, "The visible image and table do not overlap")
            let point = NSPoint(x: intersection.midX, y: intersection.midY)
            let hit = reader.hitTest(reader.convert(point, to: reader.superview))
            try check(hit === surface, "The table covered the projected image's right-click target")
            let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: reader.convert(point, to: nil),
                                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "image right click")
            let menu = try require(hit?.menu(for: event), "projected picture menu")
            try check(menu.items.contains { $0.title == "开辟新会话" } &&
                      reader.selectedRange().location == surface.sourceOffset,
                      "Overlapping right click did not select the picture's own source")
            return [point.x, point.y, intersection.width, intersection.height]
        }

        var evidence: [String: Any] = [:]
        let tableID = try require(ids["table"], "wide branch ID")
        try await select("parent") { composer.string == "源会话独立草稿" }
        try await Task.sleep(for: .milliseconds(150))
        let memory = heap(), start = ms()
        try await select(tableID) { part("TeXeed.AI.DraftOrigin.Return") != nil && composer.string == "未发送的宽表草稿" }
        var metrics: [String: Double] = ["openMs": ms() - start]
        try await Task.sleep(for: .milliseconds(150))
        view.layoutSubtreeIfNeeded()
        metrics["heapAtOpen"] = Double(heap() - memory)
        metrics["openControls"] = Double(count())
        var wideTable: AIReadingTable?
        var wide: [Double] = [], wideWidth = 0.0, wideOffset = 0.0, initial = 0.0
        if !baseline {
            try await until("real table and contents") {
                guard let table = part("TeXeed.AI.DraftOrigin.Table") as? AIReadingTable else { return false }
                return figure("表内量块", in: table.textView) != nil && table.documentWidth > 1_400
            }
            let table = try require(part("TeXeed.AI.DraftOrigin.Table") as? AIReadingTable, "draft table")
            try check(table.superview === reader && table.documentView === table.textView, "Table or scroll container outside reading document")
            let original = try require(figure("表内量块", in: table.textView), "picture in table")
            try check(original.1.bounds.size == NSSize(width: 120, height: 56), "Source picture dimensions changed")
            try check(hasFormula(table.textView, tex: "x^2+y^2=1"), "Original formula object lost in the table")
            wideTable = table
            wide = rect(table, in: view)
            try near(wide[0],32,"table guide")
            try near(wide[2],808,"wide table viewport")
            wideWidth = table.documentWidth
            try near(wideWidth,1776.74,"literal WPF column extent")
            if !measure {
                initial = clip.bounds.minY
                try pageRight(table, window: window)
                wideOffset = table.contentView.bounds.minX
                try near(wideOffset,808,"wide track page")
                try near(clip.bounds.minY,initial,"outer reader moved during horizontal scroll")
                try screenshot("table-wide")
            }
        } else {
            try check(reader.string.contains("玄武最右栏") && part("TeXeed.AI.DraftOrigin.Table") == nil,
                      "Baseline source is not its historical flattened quote")
        }
        var resize = ms()
        window.setContentSize(NSSize(width: 520, height: 727))
        view.layoutSubtreeIfNeeded()
        metrics["narrowLayoutMs"] = ms() - resize
        try await Task.sleep(for: .milliseconds(90))
        if let table = wideTable { try near(table.frame.width,452,"narrow table viewport") }
        if let table = wideTable, !measure {
            let narrow = rect(table, in: view)
            try near(narrow[2],452,"narrow table viewport")
            try near(table.documentWidth,wideWidth,"grid dragged columns changed their extent")
            try near(table.contentView.bounds.minX,wideOffset,"grid drag lost horizontal offset")
            try pageRight(table, window: window)
            let narrowOffset = table.contentView.bounds.minX
            try near(narrowOffset,wideOffset+452,"narrow track page")
            try near(clip.bounds.minY,initial,"outer reader moved while paging narrow table")
            try screenshot("table-narrow")
            evidence["table"] = ["wide": wide, "narrow": narrow, "documentWidth": wideWidth,
                                  "widePage": wideOffset, "narrowPage": narrowOffset]
        }
        resize = ms()
        window.setContentSize(NSSize(width: 876, height: 727))
        view.layoutSubtreeIfNeeded()
        metrics["wideLayoutMs"] = ms() - resize
        try await Task.sleep(for: .milliseconds(90))
        metrics["heapAfterResize"] = Double(heap() - memory)
        metrics["controlsAfterResize"] = Double(count())
        try check(composer.string == "未发送的宽表草稿", "Grid resize modified the independent draft")

        if !measure, !baseline {
            let reference = try require(controls("引用 · 1"), "reference menu with protected branch source")
            reference.performClick(nil)
            func popupViews() -> [NSView] { (window.childWindows ?? []).compactMap(\.contentView).flatMap(walk) }
            try await until("expanded context command is mounted") {
                popupViews().contains { $0.accessibilityLabel() == "查看上下文" }
            }
            let disclose = try require(popupViews().compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "查看上下文" },
                                       "context disclosure")
            disclose.performClick(nil)
            try await until("whole table context is literal lines including source TeX") {
                popupViews().compactMap { $0 as? NSTextField }.contains { label in
                    label.stringValue.contains("字段与量块") && label.stringValue.contains("$x^2+y^2=1$") &&
                        label.stringValue.contains("己末")
                }
            }
            try check(!popupViews().contains { $0 is AIReadingTable || $0.accessibilityLabel() == "回到出处" },
                      "Reference popup duplicated the document table or the return command")
            let locked = try require(popupViews().compactMap { $0 as? NSButton }.first { $0.toolTip == "追问出处暂不可删除" },
                                     "protected origin delete")
            try check(!locked.isEnabled, "Branch origin can be deleted")
            reference.performClick(nil)
        }

        if !measure {
            for (index, name) in ["table","mixed","formula","tableImage","picture","rightColumn"].enumerated() {
                let id = try require(ids[name], name + " branch")
                if name == "rightColumn" { window.setContentSize(NSSize(width: 520, height: 727)) }
                try await select(id) { part("TeXeed.AI.DraftOrigin.Return") != nil }
                switch name {
                case "mixed":
                    if !baseline {
                        try check(reader.string.contains("青岚公式前 ") && reader.string.contains(" 青岚公式后") &&
                                  !reader.string.contains("丙末") && hasFormula(reader, tex: "x^2+y^2=1") && !reader.string.contains("(1)"),
                                  "Mixed source includes cells outside the selection or misrepresents its inline formula")
                    }
                case "formula":
                    if !baseline {
                        try check(hasFormula(reader, tex: "x^2+y^2=1") && reader.string.contains("(1)") &&
                                  !reader.string.contains("青岚公式前"), "A picked formula did not become its own display equation")
                    }
                case "tableImage", "picture":
                    let alt = name == "tableImage" ? "表内量块" : "独立标定图片"
                    try await until("load source image " + name) { figure(alt, in: reader) != nil }
                    let item = try require(figure(alt, in: reader), alt)
                    if name == "picture", !baseline {
                        _ = window.makeFirstResponder(reader)
                        reader.setSelectedRange(NSRange(location: item.0, length: 0))
                        var imageResult: [String: Any] = [:]
                        let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
                            MainActor.assumeIsolated {
                                if let modal = NSApp.modalWindow {
                                    imageResult = ["title": modal.title, "size": [modal.frame.width,modal.frame.height],
                                                   "owner": modal.parent === window, "sheet": modal.sheetParent != nil,
                                                   "ownerKeyWhileOpen": window.isKeyWindow]
                                    if let keyboard = Self.key(53, in: modal) { modal.sendEvent(keyboard) }
                                } else { imageResult["missing"] = true }
                            }
                        }
                        RunLoop.main.add(timer, forMode: .modalPanel)
                        RunLoop.main.add(timer, forMode: .default)
                        if let keyboard = key(36, in: window) { reader.keyDown(with: keyboard) }
                        timer.invalidate()
                        try check(imageResult["owner"] as? Bool == true && imageResult["sheet"] as? Bool == false &&
                                  imageResult["title"] as? String == alt, "Image did not use an owned independent modal: \(imageResult)")
                        try check(window.firstResponder === reader && reader.selectedRange().location == item.0,
                                  "Modal close did not return to the image location")
                        evidence["image"] = imageResult
                    }
                default: break
                }
                try screenshot("before-" + name)
                let back = try require(part("TeXeed.AI.DraftOrigin.Return") as? NSButton, "draft origin return")
                back.performClick(nil)
                try await until("returns to existing source") { controller.currentConversationID == "parent" && composer.string == "源会话独立草稿" }
                try check(window.firstResponder === window, "Returning from the origin did not activate the workspace")
                if name == "rightColumn" {
                    evidence["rightBeforeSend"] = try await rightSource()
                    evidence["pictureOverTable"] = try await pictureOverTable()
                    let table = try require(part("TeXeed.AIReadingTable") as? AIReadingTable, "returned table")
                    table.scrollHorizontally(to: 0)
                    try near(table.contentView.bounds.minX, 0, "parked table before the post-send return")
                }
                try await select(id) { part("TeXeed.AI.DraftOrigin.Return") != nil }
                write("合成首问 " + name)
                try require(controls("发送"), "send").performClick(nil)
                try await until("first question entered the thread") {
                    part("TeXeed.AI.DraftOrigin.Return") == nil && FileManager.default.fileExists(atPath: output.appendingPathComponent("request-\(index).json").path)
                }
                try Data().write(to: output.appendingPathComponent("release-\(index)"))
                try await until("send completed and source left list") {
                    reader.string.contains("回环答复 \(index)") && controls("引用 · 0") != nil && controls("停止") == nil
                }
                try require(part("TeXeed.AI.BranchUpstream") as? NSButton, "new sent round upstream").performClick(nil)
                try await until("post-send navigation returns to the source") { controller.currentConversationID == "parent" && composer.string == "源会话独立草稿" }
                if name == "rightColumn" { evidence["rightAfterSend"] = try await rightSource() }
            }
        } else if let rightID = ids["rightColumn"] {
            window.setContentSize(NSSize(width: 520, height: 727))
            try await select(rightID) { part("TeXeed.AI.DraftOrigin.Return") != nil }
            let back = try require(part("TeXeed.AI.DraftOrigin.Return") as? NSButton, "draft origin return")
            let returnMemory = heap(), returnStart = ms()
            back.performClick(nil)
            try await until("measured source became active") { controller.currentConversationID == "parent" && composer.string == "源会话独立草稿" }
            evidence["rightReturn"] = try await rightSource(checkAlignment: false)
            metrics["returnMs"] = ms() - returnStart
            try await Task.sleep(for: .milliseconds(150))
            metrics["returnSettledMs"] = ms() - returnStart
            metrics["returnNetHeap"] = Double(heap() - returnMemory)
            metrics["returnControls"] = Double(count())
        }
        return ["geometry": evidence, "measurement": metrics]
    }

    static func hasFormula(_ reader: NSTextView, tex: String) -> Bool {
        guard let storage = reader.textStorage else { return false }
        var seen = false
        storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if (value as? AIFormulaGroup)?.specification.source == tex { seen = true; stop.pointee = true }
        }
        return seen
    }
    static func key(_ code: UInt16, in window: NSWindow) -> NSEvent? {
        let text = code == 53 ? "\u{1b}" : "\r"
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
    }
    static func pageRight(_ table: AIReadingTable, window: NSWindow) throws {
        let rail = try require(table.horizontalScroller as? AIReadingScrollbar, "horizontal vector rail")
        let page = rail.rect(for: .incrementPage)
        try check(!page.isEmpty, "No remaining space on horizontal track")
        let point = rail.convert(NSPoint(x: page.midX, y: page.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 100, clickCount: 1, pressure: 1), "page click event")
        }
        NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
        rail.mouseDown(with: try mouse(.leftMouseDown))
    }
    static func heap() -> Int { var sample = malloc_statistics_t(); malloc_zone_statistics(nil, &sample); return Int(sample.size_in_use) }
    static func ms() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func rect(_ node: NSView, in root: NSView) -> [Double] {
        let r = root.convert(node.bounds, from: node)
        return [r.minX, root.isFlipped ? r.minY : root.bounds.maxY-r.maxY,r.width,r.height]
    }
    static func walk(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(walk) }
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + message) }
        return value
    }
    static func check(_ value: Bool, _ label: String) throws {
        if !value { throw Failure(errorDescription: label) }
    }
    static func near(_ a: Double, _ b: Double, _ label: String) throws {
        try check(abs(a-b)<0.6,"\(label): \(a) != \(b)")
    }
    static func until(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure(errorDescription: "Timed out waiting for " + label)
    }
}
