import AppKit
import PDFKit

@main @MainActor struct AICompileProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                print("PASS AppKit compile-project default, alternate preview, diagnostics and unchanged default")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let workspaceRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let state = Workspace()
        state.livePreview = false
        state.settings.engine = "xelatex"
        state.settings.enginePath = CommandLine.arguments[2]
        let main = workspaceRoot + "/main.tex"
        let alternate = workspaceRoot + "/notes/alternate.tex"
        let broken = workspaceRoot + "/notes/broken.tex"
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 680, height: 620), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let reader = PDFView(frame: window.contentLayoutRect)
        window.contentView = reader
        window.makeKeyAndOrderFront(nil)
        var openError = ""
        state.onError = { openError = $0.localizedDescription }
        state.open(main)
        for _ in 0..<320 where state.opening {
            try await Task.sleep(for: .milliseconds(25))
        }
        try check(!state.opening && state.mainPath == main && state.activePath == main, "Default source never opened: main=\(state.mainPath ?? "nil"), source=\(state.activePath ?? "nil"), expected=\(main), \(state.status) \(openError)")
        state.edit(state.activeText.replacingOccurrences(of: "Default marker", with: "Saved default marker"), for: main)
        var published: [String: String] = [:]
        var publishCount = 0
        var stages: [String] = []
        state.onState = { stages.append(state.status) }
        state.onAICompilePreview = { path, pdf in
            publishCount += 1
            reader.document = PDFDocument(url: URL(fileURLWithPath: pdf))
            published[path] = reader.document?.page(at: 0)?.string
            return (reader.document?.pageCount ?? 0) > 0
        }

        let mailbox = try AIProjectToolMailbox(root: root)
        defer { mailbox.finish() }
        var request = BridgeRequest("aiSend")
        request.root = root
        request.conversationId = "compiled"
        request.profileId = "fixture"
        request.text = "Compile the default then test the alternate and bad inputs"
        request.projectToolMailbox = mailbox.directoryPath
        let notebook: AINotebook = try await Bridge.streaming(request) { event in
            mailbox.accept(event) { request in
                switch request.name {
                case .list:
                    return .success(state.files.values.map(\.relativePath).sorted().joined(separator: "\n"))
                case .read:
                    return .success(request.path.flatMap { state.aiFile($0)?.text })
                case .compile:
                    return .success(try await state.compileAIProject(from: AIProjectToolMailbox.canonicalPath(root), alternative: request.relative))
                default:
                    return .failure("Unexpected project tool: \(request.name)")
                }
            }
        }
        try check(notebook.conversations.first { $0.id == "compiled" }?.turns.count == 1, "The tool run changed the conversation turn")
        try check(state.mainPath == main && state.activePath == main && state.dirty.isEmpty, "Alternate compile changed the actual workspace or lost the save")
        try check(published[main]?.contains("Saved default marker") == true &&
                  published[alternate]?.contains("Alternate marker") == true && publishCount == 2,
                  "PDFKit did not load one genuine PDF per successful entry: \(published)")
        try check(state.entries[main]?.pdfPath != state.entries[alternate]?.pdfPath &&
                  state.entries[main]?.current == true && state.entries[alternate]?.current == true,
                  "Independent successful entry manifests were overwritten")
        try check(state.entries[broken]?.compilation?.success == false && state.entries[broken]?.pdfPath == nil &&
                  state.previewCompilation?.diagnostics.contains { $0.line > 0 && !$0.isWarning } == true,
                  "The real failing entry did not retain useful diagnostics")
        try check(stages.contains("正在编译…") && stages.contains { $0.hasPrefix("编译失败") },
                  "Workspace statuses did not expose real build progress and failure")
        try check(reader.document?.page(at: 0)?.string?.contains("Alternate marker") == true,
                  "The failed verification replaced the established PDF")
        if let document = state.entries[alternate], let pdf = document.pdfPath {
            var forward = BridgeRequest("forward", project: document.project)
            forward.settings = state.settings
            forward.pdfPath = pdf
            forward.source = SourcePoint(path: alternate, line: 4, column: 1)
            let marker: PDFPoint? = try await Bridge.optional(forward)
            guard let marker else { throw BridgeError(message: "No real forward SyncTeX position in alternate result") }
            let source = try await state.inverse(marker, entry: alternate)
            try check(source.map { AIProjectToolMailbox.canonicalPath($0.path) } ==
                      AIProjectToolMailbox.canonicalPath(alternate) && state.mainPath == main,
                      "Alternate inverse source navigation used the default entry: \(String(describing: source))")
        }
        let saved = try String(contentsOfFile: main, encoding: .utf8)
        try check(saved.contains("Saved default marker"), "Compilation did not save the actual editor draft")
        window.orderOut(nil)
    }

    static func check(_ claim: Bool, _ message: String) throws {
        if !claim { throw BridgeError(message: message) }
    }
}
