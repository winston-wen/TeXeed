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

    struct Fixture: Decodable {
        let alternate: String
        let broken: String
        let defaultSource: String?
        let defaultBefore: String
        let defaultAfter: String
        let defaultPDFMarker: String?
        let alternateBefore: String?
        let alternateAfter: String
        let alternatePDFMarker: String?
        let defaultPages: Int
        let alternatePages: Int
        let alternateSyncLine: Int
    }

    static func run() async throws {
        let root = CommandLine.arguments[1]
        let workspaceRoot = URL(fileURLWithPath: root).standardizedFileURL.path
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
        let state = Workspace()
        state.livePreview = false
        state.settings.engine = "xelatex"
        state.settings.enginePath = CommandLine.arguments[2]
        let main = workspaceRoot + "/main.tex"
        let alternate = workspaceRoot + "/" + fixture.alternate
        let broken = workspaceRoot + "/" + fixture.broken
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
        let editedDefault = fixture.defaultSource.map { workspaceRoot + "/" + $0 } ?? main
        func stage(_ path: String, replacing original: String, with edited: String) async throws {
            var read = BridgeRequest("read")
            read.root = workspaceRoot
            read.path = path
            let file: ProjectFile = try await Bridge.required(read)
            try check(file.content.contains(original), "Fixture source is missing the pending draft marker: \(path)")
            state.retainAIEdit(file.content.replacingOccurrences(of: original, with: edited), file: file)
        }
        try await stage(editedDefault, replacing: fixture.defaultBefore, with: fixture.defaultAfter)
        if let original = fixture.alternateBefore {
            try await stage(alternate, replacing: original, with: fixture.alternateAfter)
        }
        var published: [String: String] = [:]
        var pageCounts: [String: Int] = [:]
        var publishCount = 0
        var stages: [String] = []
        state.onState = { stages.append(state.status) }
        state.onAICompilePreview = { path, pdf in
            publishCount += 1
            reader.document = PDFDocument(url: URL(fileURLWithPath: pdf))
            published[path] = reader.document?.string
            pageCounts[path] = reader.document?.pageCount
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
        let defaultMarker = fixture.defaultPDFMarker ?? fixture.defaultAfter
        let alternateMarker = fixture.alternatePDFMarker ?? fixture.alternateAfter
        try check(published[main]?.contains(defaultMarker) == true &&
                  published[alternate]?.contains(alternateMarker) == true &&
                  pageCounts[main] == fixture.defaultPages && pageCounts[alternate] == fixture.alternatePages &&
                  publishCount == 2,
                  "PDFKit did not load one genuine PDF per successful entry: \(published)")
        try check(state.entries[main]?.pdfPath != state.entries[alternate]?.pdfPath &&
                  state.entries[main]?.current == true && state.entries[alternate]?.current == true,
                  "Independent successful entry manifests were overwritten")
        try check(state.entries[broken]?.compilation?.success == false && state.entries[broken]?.pdfPath == nil &&
                  state.previewCompilation?.diagnostics.contains { $0.line > 0 && !$0.isWarning } == true,
                  "The real failing entry did not retain useful diagnostics")
        try check(stages.contains("正在排版，仍可继续编辑…") && stages.contains("编译未完成 · 已保留上次预览，请查看编译输出"),
                  "Workspace statuses did not expose real build progress and failure")
        try check(reader.document?.string?.contains(alternateMarker) == true,
                  "The failed verification replaced the established PDF")
        if let document = state.entries[alternate], let pdf = document.pdfPath {
            var forward = BridgeRequest("forward", project: document.project)
            forward.settings = state.settings
            forward.pdfPath = pdf
            forward.source = SourcePoint(path: alternate, line: fixture.alternateSyncLine, column: 1)
            let marker: PDFPoint? = try await Bridge.optional(forward)
            guard let marker else { throw BridgeError(message: "No real forward SyncTeX position in alternate result") }
            let source = try await state.inverse(marker, entry: alternate)
            try check(source.map { AIProjectToolMailbox.canonicalPath($0.path) } ==
                      AIProjectToolMailbox.canonicalPath(alternate) && state.mainPath == main,
                      "Alternate inverse source navigation used the default entry: \(String(describing: source))")
        }
        let saved = try String(contentsOfFile: editedDefault, encoding: .utf8)
        try check(saved.contains(fixture.defaultAfter), "Compilation did not save the actual editor draft")
        if fixture.alternateBefore != nil {
            let savedAlternate = try String(contentsOfFile: alternate, encoding: .utf8)
            try check(savedAlternate.contains(fixture.alternateAfter), "Compilation did not save the actual alternate draft")
        }
        let metrics = ["defaultPages": Double(pageCounts[main] ?? 0),
                       "alternatePages": Double(pageCounts[alternate] ?? 0),
                       "defaultCompileMs": state.entries[main]?.compilation?.durationMilliseconds ?? 0,
                       "alternateCompileMs": state.entries[alternate]?.compilation?.durationMilliseconds ?? 0,
                       "failedCompileMs": state.entries[broken]?.compilation?.durationMilliseconds ?? 0]
        let output = URL(fileURLWithPath: CommandLine.arguments[3]).deletingLastPathComponent()
        try JSONEncoder().encode(metrics).write(to: output.appendingPathComponent("metrics.json"))
        window.orderOut(nil)
    }

    static func check(_ claim: Bool, _ message: String) throws {
        if !claim { throw BridgeError(message: message) }
    }
}
