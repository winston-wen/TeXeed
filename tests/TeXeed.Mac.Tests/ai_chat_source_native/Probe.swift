import AppKit

@main @MainActor enum ChatSourceProbe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited), !app.isActive else {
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
        let draft = disk.replacingOccurrences(of: "磁盘原样", with: "实时草稿")
        try check(draft != disk, "Fixture marker missing.")
        state.edit(draft, for: file.path)

        let host = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: 980, height: 850),
                            styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let view = AIWorkspaceView(frame: host.contentView!.bounds)
        host.contentView = view
        #if !ORIGINAL
        var requests: [String] = []
        var previews: [AIChatSourcePreview] = []
        view.onOpenSourceReference = { reference in
            requests.append(reference.label)
            let files = state.entry?.project.files.filter(reference.matches) ?? []
            guard files.count == 1, let file = files.first else { return }
            let preview = AIChatSourcePreview(reference: reference, file: file, text: state.text(for: file.path), dark: false)
            preview.contentView?.layoutSubtreeIfNeeded()
            preview.revealSource()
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
            reader.clicked(onLink: link, at: whereText.location)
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
        try check(!host.isVisible && previews.allSatisfy { !$0.isVisible } && !NSApp.isActive,
                  "An isolated window was presented.")
        print("PASS body, native table, nonlink, live source, selected line 17, no save, existing AI draft")
        #endif
    }

    static func heap() -> Int {
        var info = malloc_statistics_t()
        malloc_zone_statistics(nil, &info)
        return Int(info.size_in_use)
    }

    static func time(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
}
