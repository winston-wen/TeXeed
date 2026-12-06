import AppKit

@main @MainActor struct AttachmentProbe {
    static let clipboard = NSPasteboard.withUniqueName()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        }
        app.run()
    }

    static func run() async throws {
        let project = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let text = project.appendingPathComponent("docs/one.txt")
        let image = project.appendingPathComponent("images/tiny.png")
        let folder = project.appendingPathComponent("empty", isDirectory: true)
        let deepFolder = project.appendingPathComponent("prefix-" + String(repeating: "长", count: 55))
            .appendingPathComponent("目标😀e\u{0301}文件夹", isDirectory: true)
        let longLeaf = project.appendingPathComponent(String(repeating: "中", count: 65) + "末尾END😀e\u{0301}", isDirectory: true)
        let original = try Data(contentsOf: image)
        let window = FixtureWindow(contentRect: NSRect(x: -2450, y: -950, width: 850, height: 650),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let container = window.contentView!
        let view = AIWorkspaceView(frame: container.bounds)
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        let paneWidth = view.widthAnchor.constraint(equalToConstant: 850)
        NSLayoutConstraint.activate([paneWidth, view.heightAnchor.constraint(equalToConstant: 650),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor), view.topAnchor.constraint(equalTo: container.topAnchor)])
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: view, window: window)
        defer { controller.close(); window.orderOut(nil); clipboard.releaseGlobally() }
        controller.show(root: project.path)
        try await until("Loaded the saved draft") { view.draft == "KEEP-COMPOSER" }
        controller.addAttachments([.init(kind: "upload", path: project.appendingPathComponent("earlier.txt").path)])
        try await until("Earlier upload remains an independent attachment") {
            try await snapshot(project.path).attachments.contains { $0.name == "earlier.txt" }
        }
        let composer = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" })
        let mixed = NSPasteboardItem()
        mixed.setString(text.absoluteString, forType: .fileURL)
        mixed.setData(original, forType: .png)
        mixed.setString("PLAIN-CLIPBOARD", forType: .string)
        clipboard.clearContents()
        try check(clipboard.writeObjects([mixed, image as NSURL, folder as NSURL]), "Could not create the isolated clipboard")
        composer.paste(nil)
        #if ATTACHMENT_GROUPS_BASELINE
        let afterPaste = 5
        #else
        let afterPaste = 6
        #endif
        try await until("Three FileDrop items became attachments") { button("附件 · \(afterPaste)", in: view) != nil }
        let pasted = try await snapshot(project.path)
        #if ATTACHMENT_GROUPS_BASELINE
        try check(pasted.attachments.map(\.name) == ["Legacy image group", "earlier.txt", "one.txt", "tiny.png", "empty/"], "Mixed composer paste lost path or uploaded redundant PNG representation")
        #else
        let mixedGroup = try require(pasted.attachments.last)
        try check(pasted.attachments.count == 3 && mixedGroup.name == "附件：3 个文件" &&
                  mixedGroup.rows?.map(\.name) == ["one.txt", "tiny.png", "empty/"], "Mixed composer paste lost the group or clipboard order")
        #endif
        try check(view.draft == "KEEP-COMPOSER", "Mixed composer paste changed the draft")

        let reference = try JSONDecoder().decode(AIReference.self, from: Data("""
            {"id":"note","title":"合成批注","text":"KEEP-COMMENT","selected":true,"protected":false,
             "selectionLocked":false,"sources":[],"pdfBlocks":[],"imageCount":0}
            """.utf8))
        let annotation = AIAnnotationEditor(detail: .init(reference: reference, images: [], pdfPreviewImage: nil))
        let comment = try require(views(annotation.view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "批注文本" })
        var committed: (String, [AIPastedQuoteImage])?
        annotation.onDone = { committed = ($0, $1) }
        comment.paste(nil)
        try click("✓ 完成", in: annotation.view)
        try check(committed?.0 == "KEEP-COMMENT" && committed?.1.count == 1 &&
                  committed?.1.first?.imageBase64 == original.base64EncodedString(),
                  "Mixed annotation paste did not select only the image")
        print("PASS mixed composer FileDrop priority and annotation bitmap priority on a named pasteboard")

        controller.addAttachments([.init(kind: "reference", path: text.path), .init(kind: "reference", path: image.path)])
        controller.addAttachments([.init(kind: "reference", path: deepFolder.path), .init(kind: "reference", path: longLeaf.path)])
        let ready = "附件 · \(afterPaste + 4)"
        try await until("Current path references appear separately") { button(ready, in: view) != nil }
        try "WRITTEN-NEW".write(to: text, atomically: true, encoding: .utf8)
        try Data(contentsOf: project.appendingPathComponent("changed.png")).write(to: image, options: .atomic)
        #if ATTACHMENT_GROUPS_BASELINE
        let popover = try require(Mirror(reflecting: controller).descendant("itemsPopover") as? NSPopover)
        popover.animates = false
        #endif
        let start = ProcessInfo.processInfo.systemUptime
        let heapBefore = heapBytes()
        try click(ready, in: view)
        let dispatched = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        #if ATTACHMENT_GROUPS_BASELINE
        let content = try require(popover.contentViewController?.view)
        #else
        let popover = try require(window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ItemsPopup" })
        let content = try require(popover.contentViewController?.view)
        #endif
        func popupWidth() -> CGFloat {
            #if ATTACHMENT_GROUPS_BASELINE
            popover.contentSize.width
            #else
            popover.frame.width
            #endif
        }
        func closePopup() {
            #if ATTACHMENT_GROUPS_BASELINE
            popover.close()
            #else
            (views(content).compactMap { $0 as? NSButton }.first { $0.title == "完成" })?.performClick(nil)
            #endif
        }
        let measuring = CommandLine.arguments.contains("--measure")
        if measuring {
            try await Task.sleep(for: .milliseconds(650))
            let controls = views(content).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let wide = popupWidth()
            let heapDelta = heapBytes() - heapBefore
            paneWidth.constant = 370
            container.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            let sample: [String: Any] = ["dispatchMs": dispatched, "liveHeapDeltaBytes": heapBytes() - heapBefore,
                                        "wideHeapDeltaBytes": heapDelta, "visibleControls": controls,
                                        "widePopup": wide, "narrowPopup": popupWidth(),
                                        "loadedImages": imageViews(content).filter { $0.image != nil }.count]
            let data = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
            print(String(decoding: data, as: UTF8.self))
            closePopup()
            return
        }
        #if !ATTACHMENT_GROUPS_BASELINE
        try await until("Upload and legacy thumbnails decoded in the real attachment popover") {
            imageViews(content).filter { $0.image != nil }.count == 2
        }
        let thumbnails = imageViews(content)
        let uploaded = try require(thumbnails.first { $0.accessibilityLabel() == "图片附件：tiny.png" })
        let legacy = try require(thumbnails.first { $0.accessibilityLabel() == "图片附件：legacy.png" })
        let broken = try require(thumbnails.first { $0.accessibilityLabel() == "图片附件：broken.png" })
        content.layoutSubtreeIfNeeded()
        try check(uploaded.bounds.size == NSSize(width: 36, height: 36) && legacy.bounds.size == uploaded.bounds.size,
                  "Thumbnail bounds did not match the Windows controls")
        let paths = { views(content).compactMap { $0 as? AIAttachmentPathLabel } }
        let brokenPath = try require(paths().first { $0.fullPath == "broken.png" })
        try check(broken.isHidden && broken.image == nil && brokenPath.displayedPath == "broken.png",
                  "Damaged legacy image filename is \(brokenPath.displayedPath) at \(brokenPath.bounds.width) pt, popup \(popupWidth()) pt")
        let emptyPath = folder.path + "/"
        try check(thumbnails.count == 3 && paths().contains { $0.fullPath == emptyPath } && paths().contains { $0.fullPath == image.path },
                  "Expected paths \(emptyPath), \(image.path), found \(paths().map(\.fullPath)); thumbnail slots \(thumbnails.count)")
        let archived = try require(uploaded.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let legacyImage = try require(legacy.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixel = try require(NSBitmapImageRep(cgImage: archived).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        let storedPixel = try require(NSBitmapImageRep(cgImage: legacyImage).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        try check(pixel.redComponent > 0.05 && pixel.blueComponent > 0.05 &&
                  abs(pixel.redComponent - storedPixel.redComponent) < 0.05 && abs(pixel.greenComponent - storedPixel.greenComponent) < 0.05,
                  "Uploaded image decoded the overwritten project path rather than the stored snapshot")
        let wide = popupWidth()
        paneWidth.constant = 370
        container.layoutSubtreeIfNeeded()
        do {
            try await until("Narrow attachment pane width follows the native host") { popupWidth() == 346 }
        } catch {
            throw BridgeError(message: "Narrow popup \(popupWidth()) for host \(view.bounds.width), visible \(popover.isVisible), owner \(String(describing: popover.parent))")
        }
        content.layoutSubtreeIfNeeded()
        let deep = try require(paths().first { $0.fullPath == deepFolder.path + "/" })
        let oversized = try require(paths().first { $0.fullPath == longLeaf.path + "/" })
        try check(wide == 480 && deep.displayedPath.contains("…") && deep.displayedPath.hasSuffix("/目标😀e\u{0301}文件夹/") &&
                  oversized.displayedPath.contains("…") && oversized.displayedPath.hasSuffix("末尾END😀e\u{0301}/"),
                  "Narrow path did not preserve its whole terminal component or truncated Unicode end: \(deep.displayedPath) | \(oversized.displayedPath)")
        let miniature = AIAttachmentPathLabel(deep.fullPath, isDirectory: true)
        miniature.frame.size = NSSize(width: 22, height: 20)
        miniature.layout()
        try check(miniature.displayedPath.hasSuffix("/"), "Terminal slash disappeared in a 22 pt path row")

        try clickAccessibility("附件：3 个文件", in: content, byPointer: true)
        try await until("One checkbox deselects the group only") {
            let stored = try await snapshot(project.path)
            return stored.attachments.first { $0.id == mixedGroup.id }?.selected == false &&
                stored.attachments.filter { $0.id != mixedGroup.id }.allSatisfy(\.selected)
        }
        try clickAccessibility("附件：3 个文件", in: content)
        try await until("Group checkbox toggles all members back on") {
            try await snapshot(project.path).attachments.first { $0.id == mixedGroup.id }?.selected == true
        }
        try clickAccessibility("移除附件 one.txt", in: content)
        try await until("Removing the first row keeps order and group identity") {
            let group = try await snapshot(project.path).attachments.first { $0.id == mixedGroup.id }
            return group?.name == "附件：2 项" && group?.rows?.map(\.name) == ["tiny.png", "empty/"] &&
                group?.rows?.last?.id == mixedGroup.rows?.last?.id && group?.selected == true
        }
        try clickAccessibility("移除附件 tiny.png", in: content)
        try await until("Removing the image leaves the same selected folder group") {
            try await snapshot(project.path).attachments.first { $0.id == mixedGroup.id }?.rows?.map(\.name) == ["empty/"]
        }
        #endif
        closePopup()
        #if !ATTACHMENT_GROUPS_BASELINE
        try await until("Popup close released decoded images") { !popover.isVisible && thumbnails.allSatisfy { $0.image == nil && $0.isHidden } }
        controller.close()
        await controller.finishCleanup()
        controller.show(root: project.path)
        try await until("Reload restores the remaining rows and independent selections") {
            let entries = try await snapshot(project.path).attachments
            return button("附件 · 8", in: view) != nil && entries.allSatisfy(\.selected) &&
                entries.first { $0.id == mixedGroup.id }?.rows?.map(\.name) == ["empty/"]
        }
        print("PASS native 480/346 pt popup, full paths and terminal slash, group selection, per-row removal, preserved snapshot thumbnails and reopen")
        #endif

        // Submit through the same bridge used by the composer to inspect matched upload/reference content at the test server.
        var deselect = BridgeRequest("aiAttachmentSelect")
        deselect.root = project.path
        deselect.conversationId = "fixture"
        deselect.attachmentId = "legacy-group"
        deselect.attachmentSelected = false
        let _: AINotebook = try await Bridge.required(deselect)
        var send = BridgeRequest("aiSend")
        send.root = project.path
        send.conversationId = "fixture"
        send.profileId = "local-attachments"
        send.text = "Compare upload and reference."
        let _: AINotebook = try await Bridge.required(send)
        await controller.finishCleanup()
    }

    static func snapshot(_ root: String) async throws -> AIConversation {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        let notebook: AINotebook = try await Bridge.required(request)
        return try require(notebook.conversations.first)
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    static func imageViews(_ view: NSView) -> [NSImageView] {
        views(view).compactMap { $0 as? NSImageView }.filter { $0.accessibilityLabel()?.hasPrefix("图片附件：") == true }
    }

    static func button(_ title: String, in view: NSView) -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func click(_ title: String, in view: NSView) throws {
        let control = try require(button(title, in: view))
        try check(control.isEnabled, "Cannot click " + title)
        control.performClick(nil)
    }

    static func clickAccessibility(_ label: String, in view: NSView, byPointer: Bool = false) throws {
        let control = try require(views(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label })
        guard byPointer else { control.performClick(nil); return }
        control.scrollToVisible(control.bounds)
        let window = try require(control.window)
        let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        let timestamp = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil,
                eventNumber: 12, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            NSApp.sendEvent(event)
        }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw BridgeError(message: message) }
    }

    static func require<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw BridgeError(message: "Missing native attachment control or data") }
        return value
    }

    static func until(_ message: String, _ predicate: () async throws -> Bool) async throws {
        let clock = ContinuousClock(), limit = clock.now + .seconds(7)
        while clock.now < limit {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw BridgeError(message: message)
    }

    static func heapBytes() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    private final class FixtureWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}
