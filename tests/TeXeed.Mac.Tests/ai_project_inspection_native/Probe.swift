import AppKit

@main @MainActor struct AIProjectInspectionProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                print("PASS AppKit read-only inventory, paging, unopened text and current editor draft")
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
        let main = workspaceRoot + "/main.tex"
        let workspace = Workspace()
        workspace.livePreview = false
        workspace.open(main)
        for _ in 0..<320 where workspace.opening {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard workspace.mainPath == main, workspace.activePath == main else {
            throw BridgeError(message: "The native project did not open")
        }
        let original = workspace.activeText
        let diskMarker = CommandLine.arguments[2]
        let liveMarker = CommandLine.arguments[3]
        let unopened = CommandLine.arguments[4]
        let live = original.replacingOccurrences(of: diskMarker, with: liveMarker)
        workspace.edit(live, for: main)
        let mailbox = try AIProjectToolMailbox(root: root)
        defer { mailbox.finish() }
        var request = BridgeRequest("aiSend")
        request.root = root
        request.conversationId = "read"
        request.profileId = "fixture"
        request.text = "只读地核对本文档和未引用模板。"
        request.projectToolMailbox = mailbox.directoryPath
        let result: AINotebook = try await Bridge.streaming(request) { event in
            mailbox.accept(event) { command in
                switch command.name {
                case .list:
                    return .inventory(try workspace.aiProjectInventory(root: AIProjectToolMailbox.canonicalPath(root)))
                case .directory, .search:
                    return .success(try await workspace.inspectAIProject(command, root: AIProjectToolMailbox.canonicalPath(root)))
                case .read:
                    return .success(command.path.flatMap { workspace.aiFile($0)?.text })
                default:
                    return .failure("Permission bypass reached the native host")
                }
            }
        }
        guard result.conversations.first(where: { $0.id == "read" })?.turns.first?.answer.contains("只读已核对") == true,
              workspace.text(for: main) == live, try String(contentsOfFile: main, encoding: .utf8) == original,
              workspace.files.keys.allSatisfy({ !$0.hasSuffix(unopened) }) else {
            throw BridgeError(message: "Inspection changed the project graph or lost the unsaved draft")
        }
    }
}
