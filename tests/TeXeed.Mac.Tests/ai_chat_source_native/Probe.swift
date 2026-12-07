import AppKit
import CoreGraphics

@main @MainActor enum ChatSourceProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        let foreground = ProcessInfo.processInfo.environment["TEXEED_CHAT_SOURCE_FOREGROUND"] == "1"
        let policy: NSApplication.ActivationPolicy = foreground ? .accessory : .prohibited
        guard app.activationPolicy() == policy || app.setActivationPolicy(policy) else {
            exit(2)
        }
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func read<T>(_ value: T?, _ note: String) throws -> T {
        guard let value else { throw Failure(errorDescription: note) }
        return value
    }

    static func check(_ condition: Bool, _ note: String) throws {
        if !condition { throw Failure(errorDescription: note) }
    }

    static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let foreground = env["TEXEED_CHAT_SOURCE_FOREGROUND"] == "1"
        let previousApp = NSWorkspace.shared.frontmostApplication
        let project = try read(env["TEXEED_PROBE_PROJECT"], "Missing project root.")
        var request = BridgeRequest("aiNotebook")
        request.root = project
        let notebook: AINotebook = try await Bridge.required(request)
        try check(notebook.conversations[0].draft == "保留草稿", "The original draft was not loaded.")
        let state = Workspace()
        state.livePreview = false
        state.open(project + "/main.tex")
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while state.opening || state.entry == nil {
            try check(ContinuousClock.now < deadline, "The actual fixture TeX project did not open.")
            try await Task.sleep(for: .milliseconds(10))
        }
        let file = try read(state.entry?.project.files.first(where: { $0.relativePath == "main.tex" }), "Main source not in loaded project.")
        let disk = try String(contentsOfFile: file.path, encoding: .utf8)
        #if TEXEED_CHAT_SOURCE_WINDOW
        if CommandLine.arguments.contains("--kuma-fixture") {
            try compareKUMA(file: file, text: disk)
            return
        }
        #endif
        let draft = disk.replacingOccurrences(of: "磁盘原样", with: "实时草稿")
        try check(draft != disk, "Fixture marker missing.")
        state.edit(draft, for: file.path)

        let host = TeXeedWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: 980, height: 850),
                            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let view = AIWorkspaceView(frame: host.contentView!.bounds)
        host.contentView = view
        defer {
            if foreground { host.orderOut(nil); previousApp?.activate() }
        }
        if foreground {
            host.center()
            host.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try await until("real project window activation") { host.isKeyWindow }
        }
        #if !ORIGINAL
        var requests: [String] = []
        var previews: [AIChatSourcePreview] = []
        var timings: [[String: Any]] = []
        #if TEXEED_CHAT_SOURCE_WINDOW
        var cascade: NSPoint?
        #endif
        view.onOpenSourceReference = { reference in
            requests.append(reference.label)
            let files = state.entry?.project.files.filter(reference.matches) ?? []
            guard files.count == 1, let file = files.first else { return }
            let before = heap()
            let start = DispatchTime.now().uptimeNanoseconds
            let preview = AIChatSourcePreview(reference: reference, file: file, text: state.text(for: file.path), dark: false)
            preview.contentView?.layoutSubtreeIfNeeded()
            #if TEXEED_CHAT_SOURCE_WINDOW
            if foreground { cascade = preview.open(over: host, cascadeTopLeft: cascade) }
            else { preview.revealSource() }
            #else
            preview.revealSource()
            #endif
            timings.append(["elapsedMs":time(start),"heap":heap() - before,
                            "visibleControls":preview.contentView.map { descendants($0).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count } ?? 0])
            previews.append(preview)
        }
        #endif
        let before = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        view.show(notebook)
        view.layoutSubtreeIfNeeded()
        let immediate = time(start)
        try await Task.sleep(for: .milliseconds(85))
        view.layoutSubtreeIfNeeded()
        let settled = time(start)
        let after = heap()
        let readers = descendants(view).compactMap { $0 as? AIReadingTextView }
        let controls = descendants(view).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        if CommandLine.arguments.contains("--measure") {
            print("synchronousMS=\(immediate) settledMS=\(settled) netHeapBytes=\(after - before) visibleControls=\(controls)")
            return
        }
        #if !ORIGINAL
        let full = try read(AIChatSourceReference(#"sections\intro.md:17—20"#), "Missing qualified code path.")
        try check(full.relativePath == "sections/intro.md" && full.line == 17 &&
                  AIChatSourceReference("read.TEX") == nil && AIChatSourceReference("symbol.swift") == nil &&
                  AIChatSourceReference("https://example.invalid/main.tex") == nil, "The Windows path grammar changed.")
        let body = try read(readers.first(where: { $0.string.contains("正文参见") }), "No answer reader.")
        let table = try read(readers.first(where: { $0 !== body && $0.string.contains("main.tex:17") }), "No native table reader.")
        let plain = try read(readers.first(where: { $0 !== body && $0.string.contains("裸文字") }), "No bare table cell.")
        for (reader, literal) in [(body, "main.tex"), (table, "main.tex:17")] {
            let storage = try read(reader.textStorage, "No actual text storage.")
            let whereText = (storage.string as NSString).range(of: literal)
            try check(whereText.location != NSNotFound, "Missing literal \(literal).")
            let values = storage.attributes(at: whereText.location, effectiveRange: nil)
            let link = try read(values[.link] as? String, "Missing native link \(literal).")
            let color = try read(values[.foregroundColor] as? NSColor, "Missing source-link accent.")
            let font = try read(values[.font] as? NSFont, "Missing monospace link font.")
            try check(font.pointSize == 14 && font.isFixedPitch && values[.underlineStyle] as? Int == 1,
                      "The code path is not 14-point monospace with an underline.")
            try check(color == Palette(dark: false).accent || color == Palette(dark: true).accent,
                      "The link uses an unexpected foreground.")
            if foreground, !host.isKeyWindow { host.makeKeyAndOrderFront(nil) }
            reader.clicked(onLink: link, at: whereText.location)
            if foreground {
                let preview = try read(previews.last, "No native modeless preview")
                try await until("preview became key without selecting text focus") {
                    preview.isKeyWindow && !host.isKeyWindow && preview.firstResponder === preview
                }
                let key = try read(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: preview.windowNumber,
                    context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48),
                    "No native Tab")
                preview.sendEvent(key)
                try check(preview.firstResponder is NSTextView, "Tab did not move to the text area")
                let esc = try read(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: preview.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53),
                    "No native Escape")
                preview.sendEvent(esc)
                try check(preview.isVisible, "Escape closed the modeless window")
                if previews.count == 1 {
                    host.makeKeyAndOrderFront(nil)
                    let composer = try read(descendants(view).compactMap { $0 as? AIComposer }.first, "No owner composer")
                    let before = composer.string
                    _ = host.makeFirstResponder(composer)
                    composer.insertText("仍可输入", replacementRange: NSRange(location: before.utf16.count, length: 0))
                    try check(composer.string == before + "仍可输入" && preview.isVisible, "Preview blocked the owner composer")
                    composer.insertText("", replacementRange: NSRange(location: before.utf16.count, length: "仍可输入".utf16.count))
                }
            }
        }
        let formulaCharacter = (body.string as NSString).range(of: "\u{FFFC}")
        try check(formulaCharacter.location != NSNotFound &&
                  body.textStorage?.attribute(.link, at: formulaCharacter.location, effectiveRange: nil) == nil,
                  "The sibling formula became a file link or was not mounted.")
        let ordinary = (plain.string as NSString).range(of: "裸文字 main.tex:17")
        try check(ordinary.location != NSNotFound &&
                  plain.textStorage?.attribute(.link, at: ordinary.location + "裸文字 ".utf16.count, effectiveRange: nil) == nil,
                  "A bare filename in the table became a link.")
        try check(requests == ["main.tex", "main.tex:17"] && previews.count == 2,
                  "The real text-view link missed the typed host action: \(requests).")
        let preview = previews[1]
        let editor = try read(preview.contentView.flatMap { descendants($0).compactMap { $0 as? NSTextView }.first },
                              "No native source editor.")
        let selection = editor.selectedRange()
        try check(!editor.isEditable && editor.string == draft && preview.title == "当前项目源码 · main.tex:17",
                  "The preview was editable, used disk instead of the actual draft, or had the wrong title.")
        try check((editor.string as NSString).substring(with: selection) == "第17行：实时草稿",
                  "The source link did not select the complete 17th line.")
        try check(try String(contentsOfFile: file.path, encoding: .utf8) == disk, "The preview wrote the real source.")
        if !foreground {
            try check(!host.isVisible && previews.allSatisfy { !$0.isVisible } && !NSApp.isActive,
                      "An isolated window was presented.")
        }
        #if TEXEED_CHAT_SOURCE_WINDOW
        if CommandLine.arguments.contains("--stress-fixture") {
            try check((editor.layoutManager?.firstUnlaidCharacterIndex() ?? draft.utf16.count) < draft.utf16.count / 3,
                      "Opening the early line laid out most of the large source")
            let sourceLines = EditorLineIndex.starts(in: draft as NSString)
            let line = try read(AIChatSourceReference("main.tex:\(sourceLines.count - 1)"), "No late reference")
            let tailPreview = AIChatSourcePreview(reference: line, file: file, text: draft, dark: false)
            tailPreview.revealSource()
            let tailContent = try read(tailPreview.contentView, "Late preview frame")
            let tailEditor = try read(descendants(tailContent).compactMap { $0 as? NSTextView }.first, "Late preview editor")
            let tailSelection = tailEditor.selectedRange()
            try check((draft as NSString).substring(with: tailSelection) == #"\end{document}"#,
                      "Large document's final source line was not selected")
            try check((tailEditor.enclosingScrollView?.contentView.bounds.minY ?? 0) > 100_000,
                      "The late line was not brought into the viewport")
        }
        #endif
        if CommandLine.arguments.contains("--window-geometry") {
            let frame = try read(preview.contentView, "No source window frame")
            let content = descendants(frame).first { $0.accessibilityIdentifier() == "TeXeed.AI.ChatSource.Client" } ?? frame
            content.layoutSubtreeIfNeeded()
            func box(_ r: NSRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }
            func tree(_ node: NSView) -> [String: Any] {
                let rect = node.convert(node.bounds, to: content)
                let top = content.isFlipped ? rect.minY : content.bounds.height - rect.maxY
                return ["type": String(describing: type(of: node)), "role": node.accessibilityIdentifier(),
                        "box": [rect.minX, top, rect.width, rect.height], "hidden": node.isHiddenOrHasHiddenAncestor,
                        "children": node.subviews.map(tree)]
            }
            let layout = try read(editor.layoutManager, "No source preview layout")
            let container = try read(editor.textContainer, "No source preview text container")
            layout.ensureLayout(for: container)
            var lines: [[String: Any]] = []
            let start = layout.glyphRange(for: container)
            layout.enumerateLineFragments(forGlyphRange: start) { _, used, _, glyphs, stop in
                let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let baseline = used.minY + editor.textContainerOrigin.y + layout.location(forGlyphAt: glyphs.location).y
                lines.append(["box": box(used), "from": chars.location, "length": chars.length, "baseline": baseline])
                if lines.count >= 15 { stop.pointee = true }
            }
            let report: [String: Any] = ["outer":[preview.frame.width, preview.frame.height],
                "client":[content.bounds.width,content.bounds.height], "subviews":tree(content),
                "origin":[editor.textContainerOrigin.x,editor.textContainerOrigin.y],
                "font":editor.font?.fontName ?? "", "size":editor.font?.pointSize ?? 0,
                "selection":[selection.location,selection.length], "fragments":lines, "timings":timings]
            print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),as: UTF8.self))
        }
        if foreground {
            try check(previews.allSatisfy { $0.parent === host && $0.isVisible } && host.attachedSheet == nil,
                      "Previews should coexist as owned modeless windows")
            if let output = env["TEXEED_CHAT_SOURCE_CAPTURE"], CGPreflightScreenCaptureAccess() {
                try await Task.sleep(for: .milliseconds(120))
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(preview.windowNumber), output]
                try capture.run()
                capture.waitUntilExit()
                try check(capture.terminationStatus == 0, "Could not capture isolated source preview")
            }
            preview.performClose(nil)
            try await until("previous preview recovered text focus") {
                previews[0].isKeyWindow && previews[0].firstResponder is NSTextView
            }
            previews[0].performClose(nil)
            try await until("project recovered the last source link") {
                host.isKeyWindow && (host.firstResponder as? NSView)?.accessibilityIdentifier() == "TeXeed.AI.ProjectSourceLink"
            }
        }
        print("PASS body, native table, nonlink, live source, selected line 17, no save, existing AI draft")
        #endif
    }

    static func heap() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return Int(info.size_in_use)
    }

    #if TEXEED_CHAT_SOURCE_WINDOW
    static func compareKUMA(file: ProjectFile, text: String) throws {
        let raw = text as NSString
        let starts = EditorLineIndex.starts(in: raw)
        try check(starts.count == 79, "Not the KUMA source fixture")
        for (link, start, count) in [("main.tex", 0, 0), ("main.tex:7-9", starts[6], 65), ("main.tex:999", starts[78], 14)] {
            let reference = try read(AIChatSourceReference(link), "No KUMA preview reference")
            let window = AIChatSourcePreview(reference: reference, file: file, text: text, dark: true)
            window.revealSource()
            let root = try read(window.contentView, "No KUMA preview view")
            let nativeText = try read(descendants(root).compactMap { $0 as? NSTextView }.first, "No KUMA preview text")
            try check(nativeText.selectedRange() == NSRange(location: start, length: count),
                      "Wrong logical range \(nativeText.selectedRange()) for \(link): expected {\(start), \(count)}")
            let scrolled = (nativeText.enclosingScrollView?.contentView.bounds.minY ?? 0) > 0
            try check(scrolled == link.hasSuffix(":999"), "Wrong initial view position for \(link)")
        }
        var snapshots: [[String: Any]] = []
        for width in [760.0, 450.0] {
            let reference = try read(AIChatSourceReference("main.tex:9"), "No source reference")
            let window = AIChatSourcePreview(reference: reference, file: file, text: text, dark: true)
            window.setFrame(NSRect(x: -1500, y: -1500, width: width, height: 600), display: false)
            window.revealSource()
            let root = try read(window.contentView, "No preview frame")
            func get(_ role: String) throws -> NSView {
                try read(descendants(root).first { $0.accessibilityIdentifier() == "TeXeed.AI.ChatSource." + role }, "Missing " + role)
            }
            let client = try get("Client"), rail = try get("VerticalRail"), gutter = try get("LineNumbers")
            let divider = try get("GutterDivider")
            let editor = try read(try get("Text") as? NSTextView, "No actual source text")
            let geometry = client.convert(client.bounds, to: root)
            let track = rail.convert(rail.bounds, to: client)
            let numbers = gutter.convert(gutter.bounds, to: client)
            let rule = divider.convert(divider.bounds, to: client)
            let body = editor.convert(editor.bounds, to: client)
            try check(geometry == NSRect(x: 6.5, y: 29, width: width - 13, height: 564.5) &&
                track == NSRect(x: width - 27, y: 0, width: 14, height: 564.5) &&
                numbers == NSRect(x: 0, y: 0, width: 14, height: 564.5) &&
                rule == NSRect(x: 16, y: 0, width: 1, height: 564.5) && body.minX == 19 && body.width == width - 46,
                "Client, text lane, or scrollbar differed: \(geometry) \(track) \(numbers) \(body)")
            let layout = try read(editor.layoutManager, "No text layout")
            let target = NSRange(location: starts[8], length: starts[9] - starts[8])
            let glyphs = layout.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
            var fragmentStarts: [Int] = [], baselines: [CGFloat] = []
            layout.enumerateLineFragments(forGlyphRange: glyphs) { r, _, _, glyphs, _ in
                fragmentStarts.append(layout.characterIndexForGlyph(at: glyphs.location) - target.location)
                baselines.append(r.minY + layout.location(forGlyphAt: glyphs.location).y)
            }
            let expected = width == 760 ? [0] + (0...16).map { 2 + 102 * $0 } : [0] + (0...29).map { 2 + 57 * $0 }
            try check(fragmentStarts == expected, "Wrapped positions for \(width): \(fragmentStarts), expected \(expected)")
            try check(zip(baselines, baselines.dropFirst()).allSatisfy { $1 - $0 == 17.5 } &&
                baselines.allSatisfy { ($0 - 13.5).truncatingRemainder(dividingBy: 17.5) == 0 }, "TextKit baselines did not match")
            try check(editor.selectedRange() == NSRange(location: starts[8], length: 1702), "Wrapped line lost part of its selection")
            snapshots.append(["outer":[width,600],"baselines":baselines,"fragmentStarts":fragmentStarts,
                              "client":[geometry.minX,geometry.minY,geometry.width,geometry.height],"font":editor.font?.fontName ?? ""])
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: snapshots, options: [.sortedKeys]), as: UTF8.self))
    }
    #endif

    static func until(_ phase: String, _ found: () -> Bool) async throws {
        for _ in 0..<200 {
            if found() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(errorDescription: "Timed out: " + phase)
    }

    static func time(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
}
