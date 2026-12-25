import AppKit
import PDFKit

@main @MainActor
private struct Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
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

    static func run() async throws {
        let args = CommandLine.arguments
        let candidate = args[2] == "candidate"
        let dark = args[3] == "dark"
        let input = URL(fileURLWithPath: args[1]).standardizedFileURL
        let second = input.deletingLastPathComponent().appendingPathComponent("second.tex").path
        let aiKey = "texeed://ai/synthetic-pdf-neighbor"
        let group = "synthetic-dock"
        let win = NSWindow(contentRect: NSRect(x: -1700, y: -1400, width: 1170, height: 769),
                           styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: win.contentLayoutRect)
        win.contentView = workspace
        win.orderFront(nil)
        workspace.applyTheme(dark: dark)
        workspace.placeBaseTab(input.path, in: .right, at: 0)
        workspace.showBaseTab(in: .right, view: workspace.preview)
        workspace.updateBaseVisibility()
        workspace.layoutSubtreeIfNeeded()
        let adjustWidth = 876 - workspace.preview.bounds.width
        let baseArea = try require(workspace.preview.superview?.superview, "base status stack")
        let adjustHeight = 727 - (baseArea.bounds.height - 42)
        win.setContentSize(NSSize(width: 1170 + adjustWidth, height: 769 + adjustHeight))
        workspace.layoutSubtreeIfNeeded()

        func box(_ view: NSView, in host: NSView) -> [CGFloat] {
            let r = host.convert(view.bounds, from: view)
            let y = host.isFlipped ? r.minY - host.bounds.minY : host.bounds.maxY - r.maxY
            return [r.minX - host.bounds.minX, y, r.width, r.height]
        }

        func settle() async throws {
            workspace.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            workspace.layoutSubtreeIfNeeded()
        }

        func keyboard(_ key: UInt16, _ character: String, modifiers: NSEvent.ModifierFlags = [], in viewer: PDFView) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: key), "keyboard input")
            viewer.keyDown(with: event)
        }

        func findStatus(in host: NSView) -> NSTextField? {
            views(host).compactMap { $0 as? NSTextField }.first {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == (candidate ? "/ 6 页" : "6 页 · PDFKit")
            }
        }

        func pageField(in host: NSView) throws -> NSTextField {
            try require(views(host).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityIdentifier() == "TeXeed.PDF.Page" && !$0.isHiddenOrHasHiddenAncestor
            }, "missing current page field")
        }

        func capture(_ label: String, host: NSView, preview: PDFPreview) throws -> [String: Any] {
            let viewer = try require(views(preview).compactMap { $0 as? PDFView }.first, "PDFKit viewer")
            let scroll = try require(viewer.documentView?.enclosingScrollView, "PDFKit scroll viewer")
            let rails = [
                "horizontal": scroll.horizontalScroller.map { [
                    "frame": box($0, in: host), "enabled": $0.isEnabled, "hidden": $0.isHidden] as [String: Any]
                },
                "vertical": scroll.verticalScroller.map { [
                    "frame": box($0, in: host), "enabled": $0.isEnabled, "hidden": $0.isHidden] as [String: Any]
                }
            ].compactMapValues { $0 }
            let footer = findStatus(in: host)
            let footerBar = footer?.superview
            let layout = box(viewer, in: host)
            let previewBounds = box(preview, in: host)
            let adornments = views(preview).filter {
                $0 is NSButton || ($0 as? NSTextField).map { $0.isEditable || $0.accessibilityLabel() == "PDF 总页数" } == true
            }
            if candidate {
                try check(abs(previewBounds[3] - layout[3]) < 0.03 && abs(previewBounds[1] - layout[1]) < 0.03,
                          "\(label): viewer still leaves a reserved toolbar space")
                try check(adornments.isEmpty, "\(label): preview still contains the old controls")
                let caption = try require(footer, "missing page-count status: " + label)
                let footerView = try require(footerBar, "status host")
                let f = box(footerView, in: host)
                let aligned = caption.alignmentRect(forFrame: caption.frame)
                try check(abs(f[3] - 28) < 0.03 && abs(layout[1] + layout[3] - f[1]) < 0.03,
                          "\(label): unexpected space between the PDF and its status row: \(layout) / \(f)")
                let input = try pageField(in: footerView)
                let rect = box(input, in: footerView)
                try check(rect == [26, 3.5, 27, 22] && abs(aligned.minX - 57) < 0.51 &&
                          caption.font?.pointSize == 11, "\(label): field \(rect), caption \(aligned)")
            }
            let count = views(preview).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let pageBox = try footerBar.map { candidate ? try box(pageField(in: $0), in: $0) : [] } ?? []
            let footerControls = footerBar.map { views($0).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count } ?? 0
            return ["field": pageBox, "footerControls": footerControls, "stage": label, "pdf": previewBounds, "viewer": layout, "clip": box(scroll.contentView, in: host),
                    "panels": preview.subviews.count, "legacyToolbarControls": adornments.count, "visibleControls": count,
                    "rails": rails, "status": footerBar.map { box($0, in: host) } as Any? ?? NSNull(),
                    "caption": footer?.stringValue as Any? ?? NSNull(),
                    "captionAlignment": footer.map { x in let r = x.alignmentRect(forFrame: x.frame); return [r.minX, r.minY, r.width, r.height] } as Any? ?? NSNull(),
                    "zoom": preview.previewZoom, "page": preview.currentPageNumber ?? 0,
                    "horizontalOverflow": scroll.contentView.constrainBoundsRect(scroll.contentView.bounds.offsetBy(dx: 10000, dy: 0)).minX
                        - scroll.contentView.constrainBoundsRect(scroll.contentView.bounds.offsetBy(dx: -10000, dy: 0)).minX]
        }

        let beforeHeap = heap()
        let loadStart = ContinuousClock.now
        let preview = workspace.preview
        preview.applyAppearance(dark: dark, invert: dark, autoCrop: false)
        preview.display(input)
        workspace.setPreviewStatus(candidate ? "" : "6 页 · PDFKit")
        try await settle()
        let load = elapsed(loadStart)
        let baseHost = try require(preview.superview?.superview, "base preview host rows")
        var record = [try capture("base-fit", host: baseHost, preview: preview)]
        preview.setPreviewZoom(automatic: false, ratio: 1.12)
        try await settle()
        record.append(try capture("base-manual112", host: baseHost, preview: preview))
        let zoomStart = ContinuousClock.now
        preview.setPreviewZoom(automatic: false, ratio: 2)
        workspace.layoutSubtreeIfNeeded()
        let zoomDispatch = elapsed(zoomStart)
        try await settle()
        record.append(try capture("base-overflow", host: baseHost, preview: preview))
        let zoomSettled = elapsed(zoomStart)
        let viewer = try require(views(preview).compactMap { $0 as? PDFView }.first, "actual PDF view")
        preview.focusReading()
        try check(win.firstResponder === viewer, "paper did not take reading focus")
        for _ in 0..<14 {
            try keyboard(121, "\u{f72d}", in: viewer)
            if (preview.readingState()?.page ?? 1) > 1 { break }
        }
        try check((preview.readingState()?.page ?? 1) > 1, "Page Down did not move into another PDF page")
        try keyboard(119, "\u{f72b}", modifiers: .control, in: viewer)
        try await settle()
        try check(preview.readingState()?.page == 6 || preview.currentPageNumber == 6, "End did not reach the last page")
        try keyboard(115, "\u{f729}", modifiers: .control, in: viewer)
        try await settle()
        try check(preview.readingState()?.page == 1 || preview.currentPageNumber == 1, "Home did not reach the first page")

        let docks = workspace.additionalDocks
        let active = AdditionalPDFDocks.Group(id: group, tabs: [second, aiKey], active: second)
        let tree = AdditionalPDFDocks.Layout.split(axis: .columns, ratio: 0.65, first: .workspace, second: .group(active))
        let dockStart = ContinuousClock.now
        docks.restoreLayout(tree)
        workspace.layoutSubtreeIfNeeded()
        let docked = try require(docks.preview(for: second), "detached preview")
        let dockHost = try require(docked.superview, "detached preview host")
        docks.setPDF(path: second, url: input)
        try await settle()
        record.append(try capture("dock-fit", host: dockHost, preview: docked))
        docked.setPreviewZoom(automatic: false, ratio: 2)
        try await settle()
        record.append(try capture("dock-overflow", host: dockHost, preview: docked))
        let dockSettled = elapsed(dockStart)

        let bookmarked = PDFReadingState(page: 4, zoom: 1.7, fitWidth: false, x: nil, y: nil)
        docked.restoreReadingState(bookmarked)
        try await settle()
        let beforeSwitch = try require(docked.readingState(), "docked page to persist")
        let replaced = tree.updating(.init(id: group, tabs: [second, aiKey], active: aiKey))
        docks.restoreLayout(replaced)
        let ai = NSView()
        docks.showTab(in: group, view: ai)
        try await settle()
        if candidate {
            let host = try require(ai.superview, "AI tab host")
            try check(findStatus(in: host) == nil && docked.superview == nil, "background PDF status leaked into AI")
        }
        docks.restoreLayout(tree)
        try await settle()
        let afterSwitch = try require(docked.readingState(), "docked page after tab change")
        try check(beforeSwitch.page == 4 && afterSwitch.page == beforeSwitch.page &&
                  abs(afterSwitch.zoom - beforeSwitch.zoom) < 0.02, "switch changed the PDF tab's page or zoom")
        if candidate { _ = try capture("dock-restored", host: try require(docked.superview, "docked tab remount"), preview: docked) }

        let metrics: [String: Any] = ["loadMs": load, "zoomDispatchMs": zoomDispatch, "zoomSettledMs": zoomSettled,
                                      "dockSettledMs": dockSettled, "netHeapBytes": heap() - beforeHeap,
                                      "states": record, "edition": args[2], "theme": args[3]]
        if candidate {
            let field = try pageField(in: baseHost)
            let other = try pageField(in: dockHost)
            let zoom = preview.previewZoom
            func edit(_ value: String, in input: NSTextField) throws -> NSTextView {
                try check(win.makeFirstResponder(input), "field refused focus")
                let editor = try require(input.currentEditor() as? NSTextView, "field editor")
                try check(editor.selectedRange().length == editor.string.utf16.count, "focus did not select all digits")
                editor.insertText(value, replacementRange: editor.selectedRange())
                return editor
            }
            func enter(_ editor: NSTextView) throws {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "Return event")
                editor.keyDown(with: event)
            }
            let editor = try edit("3", in: field)
            try enter(editor)
            try await settle()
            try check(preview.readingState()?.page == 3 && field.stringValue == "3" && win.firstResponder === editor &&
                      editor.selectedRange() == NSRange(location: 0, length: 1), "Enter page=\(String(describing: preview.readingState())) field=\(field.stringValue) editor=\(editor.string) selection=\(editor.selectedRange()) active=\(win.firstResponder === editor)")
            for bad in ["", "abc", "0", "7", "-1", "+1", "1.0", "2147483648"] {
                if bad.isEmpty { editor.deleteBackward(nil) }
                else { editor.insertText(bad, replacementRange: editor.selectedRange()) }
                try enter(editor)
                try check(editor.string == "3" && preview.readingState()?.page == 3, "invalid input changed page: " + bad)
            }
            editor.insertText("2", replacementRange: editor.selectedRange())
            let scroll = try require(viewer.documentView?.enclosingScrollView, "scroll while typing")
            let clip = scroll.contentView
            let last = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.isFlipped ? 100000 : -100000))
            clip.scroll(to: last.origin)
            scroll.reflectScrolledClipView(clip)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            try await settle()
            try check(editor.string == "2" && preview.readingState()?.page == 6, "scroll replaced dirty digits: \(editor.string), page \(String(describing: preview.readingState())), focused \(win.firstResponder === editor)")
            let secondEditor = try edit("5", in: other)
            try await settle()
            try check(preview.readingState()?.page == 2 && docked.readingState()?.page == 4, "focus transfer committed wrong pane")
            try enter(secondEditor)
            try await settle()
            try check(docked.readingState()?.page == 5 && preview.readingState()?.page == 2 &&
                      abs(preview.previewZoom - zoom) < 0.001, "jump changed a neighboring page or scale")
            secondEditor.insertText("1", replacementRange: secondEditor.selectedRange())
            docks.restoreLayout(replaced)
            docks.showTab(in: group, view: ai)
            try await settle()
            try check(other.currentEditor() == nil && findStatus(in: dockHost) == nil, "hidden PDF kept page field focus")
            docks.restoreLayout(tree)
            try await settle()
            let restored = try pageField(in: dockHost)
            try check(docked.readingState()?.page == 1 && restored.stringValue == "1" &&
                      abs((docked.readingState()?.zoom ?? 0) - beforeSwitch.zoom) < 0.01, "switch lost page edit or zoom")
            _ = try edit("7", in: field)
            win.makeFirstResponder(nil)
            try check(field.stringValue == "2" && preview.readingState()?.page == 2, "invalid blur navigated")
            preview.setPreviewZoom(automatic: true, ratio: 1)
            try await settle()
            let fit = preview.previewZoom
            try enter(edit("4", in: field))
            try await settle()
            try check(preview.isAutomaticWidth && abs(preview.previewZoom - fit) < 0.001 &&
                      preview.readingState()?.page == 4, "automatic zoom changed")
            win.makeFirstResponder(nil)
            preview.display(nil)
            try check(field.isHidden && findStatus(in: baseHost) == nil, "empty preview retained navigation")
        }
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    private static func elapsed(_ t: ContinuousClock.Instant) -> Double {
        let c = t.duration(to: .now).components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
    private static func require<T>(_ v: T?, _ what: String) throws -> T {
        guard let v else { throw Failure(what) }
        return v
    }
    private static func check(_ v: @autoclosure () -> Bool, _ what: String) throws {
        if !v() { throw Failure(what) }
    }
}
