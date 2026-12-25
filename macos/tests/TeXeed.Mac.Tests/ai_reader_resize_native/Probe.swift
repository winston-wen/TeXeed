import AppKit
import Darwin

@MainActor private final class ResizeProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let previous = NSWorkspace.shared.frontmostApplication
        defer {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                _ = previous?.activate(options: [])
            }
        }
        let kuma = ProcessInfo.processInfo.environment["TEXEED_RESIZE_FIXTURE"] == "kuma"
        let matchingFooter = ProcessInfo.processInfo.environment["TEXEED_MATCHING_FOOTER"] == "1"
        let size = NSSize(width: 1410, height: matchingFooter ? 648 : kuma ? 647 : 790)
        let window = ResizeProbeWindow(contentRect: NSRect(x: -3200, y: 88, width: size.width, height: size.height),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let workspace = WorkspaceView(frame: NSRect(origin: .zero, size: size))
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let pane = AIWorkspaceView(frame: .zero)
        let document = "/synthetic/reading/sample.tex"
        workspace.restoreSidebar(visible: false, width: nil)
        workspace.setTabs([.init(path: document, title: "sample.tex", selected: true)], selection: { _ in }, close: { _ in }, show: { _ in })
        workspace.setPreviewTabs([.init(path: "synthetic-chat", title: "阅读宽度", selected: true)], selection: { _ in }, close: { _ in })
        workspace.updateBaseVisibility()
        workspace.showSourceTab(in: .left, path: document, text: "\\section{旁边的文稿}", wrap: true, editable: true)
        workspace.showBaseTab(in: .right, view: pane)
        workspace.layoutSubtreeIfNeeded()
        let divider = try need(views(workspace).first { $0.accessibilityIdentifier() == "TeXeed.PreviewDivider" && !$0.isHidden },
                               "missing actual workspace splitter")
        let split = try need(divider.superview, "missing workspace split")
        workspace.restoreBaseSplitLeftFraction(1 - 970 / (split.bounds.width - 2))
        workspace.layoutSubtreeIfNeeded()

        let directory = AIComposerModelDirectory()
        let controller = AIWorkspaceController(view: pane, window: window, composerModels: directory)
        controller.show(root: CommandLine.arguments[1], selecting: "root")
        let reader = try need(views(pane).compactMap { $0 as? AIReadingTextView }.first, "missing native reader")
        let scroll = try need(reader.enclosingScrollView, "missing reader viewport")
        let clip = scroll.contentView
        let manager = try need(reader.layoutManager, "missing text layout")
        let container = try need(reader.textContainer, "missing text container")
        let text = try need(reader.textStorage, "missing text storage")
        let limit = ContinuousClock.now + .seconds(8)
        while !reader.string.contains(kuma ? "竹字锚点" : "竹，") {
            guard ContinuousClock.now < limit else { throw Failure(errorDescription: "fixture did not load") }
            try await Task.sleep(for: .milliseconds(10))
        }
        if matchingFooter {
            _ = try await directory.load().value
            let profile = AIProfile(id: "fixture", name: "GPT", baseUrl: "", model: "fixture",
                                    reasoningEffort: "", kind: "responses")
            let models = try JSONDecoder().decode([AIModelChoice].self, from: Data("""
                [{"id":"fixture","name":"Offline Fixture","reasoningEfforts":[],"effortChoices":[{"value":"","name":"服务端默认"}]}]
                """.utf8))
            pane.showComposerCatalog(.init(profile: profile, models: models))
            pane.showComposerConnection("GPT")
        }
        workspace.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(160))
        let footer = try need(views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerFooter" },
                              "missing composer footer")
        let badgeViewport = views(pane).first { $0.accessibilityIdentifier() == "TeXeed.AI.ComposerBadgesViewport" }
        let footerControls = (views(footer) + (badgeViewport.flatMap { $0.isDescendant(of: footer) ? nil : views($0) } ?? [])).compactMap { $0 as? NSControl }.filter { $0.accessibilityLabel() != nil }
        var captures: [[String: Any]] = []
        var capturedWheelDeltas: [CGFloat] = []
        let labels = kuma ? ["鹭字", "鹤字", "雁字", "雀字", "鲸字", "燕字", "凤字", "柏字", "柳字", "松字", "竹字"] :
            ["鹿，", "鹤，", "凤，", "柏，", "柳，", "松，", "竹，", "第 1 轮问题", "第 2 轮问题", "第 3 轮问题"]

        func rect(_ label: String) -> NSRect? {
            let range = (text.string as NSString).range(of: label)
            guard range.location != NSNotFound else { return nil }
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
            return manager.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
        }
        func snapshot(_ phase: String) {
            let visible = scroll.documentVisibleRect
            let viewport = window.convertToScreen(clip.convert(clip.bounds, to: nil))
            let points: [[String: Any]] = labels.compactMap { name in
                guard let bounds = rect(name) else { return nil }
                let frame = window.convertToScreen(reader.convert(bounds, to: nil))
                return ["name": name, "visible": bounds.intersects(visible),
                        "viewport": [bounds.minX - visible.minX, bounds.minY - visible.minY, bounds.width, bounds.height],
                        "screen": [frame.minX, frame.maxY, frame.width, frame.height]]
            }
            let at = manager.glyphIndex(for: NSPoint(x: 72 - reader.textContainerOrigin.x,
                                                     y: max(0, visible.minY + 2 - reader.textContainerOrigin.y)), in: container)
            var glyphRange = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: at, effectiveRange: &glyphRange)
            let line = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let preview = NSMaxRange(line) <= text.length ? (text.string as NSString).substring(with: line) : ""
            var sample: [String: Any] = ["phase": phase, "points": points, "firstLine": String(preview.prefix(50)),
                                         "firstCharacter": line.location, "paneWidth": pane.bounds.width,
                                         "viewportScreen": [viewport.minX, viewport.maxY],
                                         "viewportSize": [visible.width, visible.height], "offset": visible.minY]
            if phase == "grid-before" || phase == "grid-narrow-settled" || phase == "grid-restore-settled" {
                sample["footerHeight"] = footer.bounds.height
                sample["footerControls"] = footerControls.filter { !$0.isHiddenOrHasHiddenAncestor }.map { control -> [String: Any] in
                    let box = control.convert(control.bounds, to: pane)
                    let top = pane.isFlipped ? box.minY : pane.bounds.height - box.maxY
                    let value = (control as? NSButton)?.title ?? control.stringValue
                    let visible = badgeViewport.flatMap { control.isDescendant(of: $0) ? box.intersection($0.convert($0.bounds, to: pane)) : nil } ?? box
                    return ["label": control.accessibilityLabel() ?? "", "value": value,
                            "frame": [box.minX, top, box.width, box.height], "visibleWidth": visible.width]
                }
            }
            captures.append(sample)
        }
        func reveal(_ label: String, at y: CGFloat) throws {
            let anchor = try need(rect(label), "missing marker " + label)
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: anchor.minY - clip.bounds.minY - y)).origin)
            scroll.reflectScrolledClipView(clip)
        }
        func wheel(_ delta: Int32, whileDragging: Bool = false) throws {
            let q = try need(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                     wheel1: delta, wheel2: 0, wheel3: 0), "could not form continuous wheel")
            q.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            let input = try need(NSEvent(cgEvent: q), "could not form AppKit wheel")
            if whileDragging { window.sendEvent(input) }
            else { scroll.scrollWheel(with: input) }
        }
        func event(_ type: NSEvent.EventType, _ p: NSPoint) throws -> NSEvent {
            try need(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                        pressure: type == .leftMouseUp ? 0 : 1), "could not form workspace pointer event")
        }
        func drag(to width: CGFloat, name: String, wheels: Bool = false) async throws {
            let start = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
            let change = pane.bounds.width - width
            divider.mouseDown(with: try event(.leftMouseDown, start))
            for i in 1...8 {
                let p = NSPoint(x: start.x + change * CGFloat(i) / 8, y: start.y)
                divider.mouseDragged(with: try event(.leftMouseDragged, p))
                workspace.layoutSubtreeIfNeeded()
                snapshot(name + "-move-\(i)")
                if wheels && (i == 4 || i == 6) {
                    guard window.firstResponder === divider else {
                        throw Failure(errorDescription: "divider did not receive first responder while held")
                    }
                    let before = clip.bounds.minY
                    try wheel(i == 4 ? -64 : 48, whileDragging: true)
                    capturedWheelDeltas.append(clip.bounds.minY - before)
                    snapshot(name + (i == 4 ? "-wheel" : "-reverse"))
                }
                try await Task.sleep(for: .milliseconds(16))
            }
            divider.mouseUp(with: try event(.leftMouseUp, NSPoint(x: start.x + change, y: start.y)))
            workspace.layoutSubtreeIfNeeded()
            snapshot(name + "-release")
            try await Task.sleep(for: .milliseconds(160))
            snapshot(name + "-settled")
            guard abs(pane.bounds.width - width) < 1 else {
                throw Failure(errorDescription: "split did not arrive at \(width): \(pane.bounds.width)")
            }
        }

        try reveal(kuma ? "鹤字" : "凤，", at: kuma ? 191.6553 : scroll.contentSize.height * 0.52)
        try await Task.sleep(for: .milliseconds(150))
        snapshot("grid-before")
        let start = ContinuousClock.now, heapStart = heap()
        try await drag(to: 520, name: "grid-narrow")
        try await drag(to: 970, name: "grid-restore")
        let cost = start.duration(to: .now).components
        let measure: [String: Any] = ["milliseconds": Double(cost.seconds) * 1000 + Double(cost.attoseconds) / 1e15,
                                      "netHeap": heap() - heapStart,
                                      "controls": views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]

        try reveal(kuma ? "燕字" : "凤，", at: kuma ? 111.43 : scroll.contentSize.height * 0.5)
        try await Task.sleep(for: .milliseconds(140))
        snapshot("grid-wheel-before")
        try await drag(to: 520, name: "grid-wheel", wheels: true)
        let beforeWheel = clip.bounds.minY
        try wheel(-48)
        try await Task.sleep(for: .milliseconds(145))
        snapshot("after-release-wheel")
        let wheelDelta = clip.bounds.minY - beforeWheel
        try await drag(to: 970, name: "grid-wheel-restore")
        snapshot("search-before")
        pane.showSearch()
        workspace.layoutSubtreeIfNeeded()
        snapshot("search-open")
        try await Task.sleep(for: .milliseconds(160))
        snapshot("search-open-settled")
        let bar = try need(views(pane).compactMap { $0 as? AIMessageSearchBar }.first, "missing reader search")
        bar.onClose?()
        workspace.layoutSubtreeIfNeeded()
        snapshot("search-close")
        try await Task.sleep(for: .milliseconds(140))
        snapshot("search-close-settled")

        let startingSize = workspace.frame.size
        window.setContentSize(NSSize(width: startingSize.width - 530, height: startingSize.height))
        workspace.layoutSubtreeIfNeeded()
        snapshot("window-narrow")
        try await Task.sleep(for: .milliseconds(140))
        snapshot("window-narrow-settled")
        window.setContentSize(startingSize)
        workspace.layoutSubtreeIfNeeded()
        snapshot("window-restore")
        try await Task.sleep(for: .milliseconds(150))
        snapshot("window-restore-settled")
        return ["captures": captures, "measure": measure, "wheelDelta": wheelDelta,
                "capturedWheelDeltas": capturedWheelDeltas]
    }

    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    static func need<T>(_ value: T?, _ error: String) throws -> T {
        guard let value else { throw Failure(errorDescription: error) }
        return value
    }
}
