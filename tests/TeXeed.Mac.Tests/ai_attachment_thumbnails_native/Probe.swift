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
        let original = try Data(contentsOf: image)
        let window = FixtureWindow(contentRect: NSRect(x: -2450, y: -950, width: 850, height: 650),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let view = AIWorkspaceView(frame: window.contentView!.bounds)
        window.contentView = view
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: view, window: window)
        defer { controller.close(); window.orderOut(nil); clipboard.releaseGlobally() }
        controller.show(root: project.path)
        try await until("Loaded the saved draft") { view.draft == "KEEP-COMPOSER" }
        let composer = try require(views(view).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" })
        let mixed = NSPasteboardItem()
        mixed.setString(text.absoluteString, forType: .fileURL)
        mixed.setData(original, forType: .png)
        mixed.setString("PLAIN-CLIPBOARD", forType: .string)
        clipboard.clearContents()
        try check(clipboard.writeObjects([mixed, image as NSURL, folder as NSURL]), "Could not create the isolated clipboard")
        composer.paste(nil)
        try await until("Three FileDrop items became attachments") { button("附件 · 4", in: view) != nil }
        let pasted = try await snapshot(project.path)
        try check(pasted.attachments.map(\.name) == ["Legacy image group", "one.txt", "tiny.png", "empty/"], "Mixed composer paste lost path or uploaded redundant PNG representation")
        try check(pasted.attachments.map(\.kind) == ["upload", "upload", "upload", "reference"] && view.draft == "KEEP-COMPOSER",
                  "Mixed composer paste changed the draft or lost snapshot/reference kinds")

        let reference = AIReference(id: "note", title: "合成批注", text: "KEEP-COMMENT", selected: true,
                                    protected: false, selectionLocked: false, sourceConversationId: nil, answerAnchor: nil,
                                    sources: [], pdfPath: nil, pdfBlocks: [], imageCount: 0, ownerId: nil)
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
        try await until("Current path references appear separately") { button("附件 · 6", in: view) != nil }
        try "WRITTEN-NEW".write(to: text, atomically: true, encoding: .utf8)
        try Data(contentsOf: project.appendingPathComponent("changed.png")).write(to: image, options: .atomic)
        let popover = try require(Mirror(reflecting: controller).descendant("itemsPopover") as? NSPopover)
        popover.animates = false
        let start = ProcessInfo.processInfo.systemUptime
        let heapBefore = heapBytes()
        try click("附件 · 6", in: view)
        let dispatched = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        let content = try require(popover.contentViewController?.view)
        let measuring = CommandLine.arguments.contains("--measure")
        if measuring {
            try await Task.sleep(for: .milliseconds(650))
            let controls = views(content).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            let sample: [String: Any] = ["dispatchMs": dispatched, "liveHeapDeltaBytes": heapBytes() - heapBefore,
                                        "visibleControls": controls, "loadedImages": imageViews(content).filter { $0.image != nil }.count]
            let data = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
            print(String(decoding: data, as: UTF8.self))
            popover.close()
            return
        }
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
        try check(broken.isHidden && broken.image == nil && views(content).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "broken.png" },
                  "Damaged legacy image did not fall back to its filename")
        try check(thumbnails.count == 3 && button("empty/", in: content) != nil && button("images/tiny.png", in: content) != nil,
                  "Live path gained a thumbnail or folder lost its project-relative path and trailing slash")
        let archived = try require(uploaded.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let legacyImage = try require(legacy.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixel = try require(NSBitmapImageRep(cgImage: archived).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        let storedPixel = try require(NSBitmapImageRep(cgImage: legacyImage).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        try check(pixel.redComponent > 0.05 && pixel.blueComponent > 0.05 &&
                  abs(pixel.redComponent - storedPixel.redComponent) < 0.05 && abs(pixel.greenComponent - storedPixel.greenComponent) < 0.05,
                  "Uploaded image decoded the overwritten project path rather than the stored snapshot")
        popover.close()
        print("Close state shown=\(popover.isShown) loadedImages=\(thumbnails.filter { $0.image != nil }.count)")
        try await until("Popover close released decoded images") { !popover.isShown && thumbnails.allSatisfy { $0.image == nil && $0.isHidden } }
        print("PASS 36 pt upload/legacy thumbnails from stored snapshots, filename fallback, live path excluded, and unload on close")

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

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw BridgeError(message: message) }
    }

    static func require<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw BridgeError(message: "Missing native attachment control or data") }
        return value
    }

    static func until(_ message: String, _ predicate: () -> Bool) async throws {
        let clock = ContinuousClock(), limit = clock.now + .seconds(7)
        while clock.now < limit {
            if predicate() { return }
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
