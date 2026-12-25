import Foundation

private protocol AIHostRequest: Decodable { var root: String { get } }

struct AIProjectToolRequest: AIHostRequest, Sendable {
    enum Action: String, Decodable, Sendable { case list, directory, search, read, replace, create, save, compile, shell }

    let name: Action
    let root: String
    let path: String?
    let relative: String?
    let expected: String?
    let offset: Int?
    let length: Int?
    let replacement: String?
    let content: String?
    let query: String?
    let depth: Int?
    let pageOffset: Int?
    let shell: AIProjectShellRequest?
}

// Carries the command that the user actually sees and approves, bound to its directory.
struct AIProjectShellRequest: Codable, Sendable {
    let notebookRoot: String
    let conversationId: String
    let command: String
    let workingDirectory: String
    let intent: String
    let impact: String
    let timeoutSeconds: Int
    let grantKey: String
}

struct AIRelatedRevisionApproval: AIHostRequest, Sendable {
    let root: String
    let conversationId: String
    let primaryTurnId: String
    let primaryOperationId: String
    let turnId: String
    let turn: Int
    let reasons: [String]
    let preview: String
}

struct AIProjectDecisionRequest: AIHostRequest, Sendable {
    struct Option: Decodable, Sendable {
        let label: String
        let description: String
    }
    let root: String
    let conversationId: String
    let question: String
    let options: [Option]
}

enum AIUserDecision: Sendable {
    case approve, deny, option(Int), feedback(String)
}

struct AIRevisionApprovalNote: Encodable {
    let preview: String
    let text: String
}

struct AIProjectInventory: Encodable, Sendable {
    let mainFile: String
    let engine: String
    let warnings: [String]
    let knownFiles: [String]
}

struct AIProjectToolReply: Encodable, Sendable {
    let ok: Bool
    let text: String?
    let error: String?
    let projectInventory: AIProjectInventory?
    let feedback: String?

    static func success(_ text: String? = nil) -> Self { .init(ok: true, text: text, error: nil, projectInventory: nil, feedback: nil) }
    static func inventory(_ value: AIProjectInventory) -> Self { .init(ok: true, text: nil, error: nil, projectInventory: value, feedback: nil) }
    static func failure(_ message: String) -> Self { .init(ok: false, text: nil, error: message, projectInventory: nil, feedback: nil) }
    static func revisionFeedback(_ text: String) -> Self { .init(ok: true, text: "feedback", error: nil, projectInventory: nil, feedback: text) }
}

@MainActor final class AIProjectToolMailbox {
    private let directory: URL
    private let root: String
    private var tasks: [String: Task<Void, Never>] = [:]
    private var received: Set<String> = []
    private var closed = false

    var directoryPath: String { directory.path }

    init(root: String) throws {
        self.root = Self.canonicalPath(root)
        let name = "TeXeed-project-tools-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    @discardableResult
    func accept(_ progress: BridgeProgress,
                perform: @escaping @MainActor (AIProjectToolRequest) async throws -> AIProjectToolReply) -> Bool {
        accept(progress, event: "projectTool", perform: perform)
    }

    @discardableResult
    func acceptRevision(_ progress: BridgeProgress,
                        decide: @escaping @MainActor (AIRelatedRevisionApproval) async throws -> AIUserDecision) -> Bool {
        accept(progress, event: "revisionApproval") { (request: AIRelatedRevisionApproval) in
            switch try await decide(request) {
            case .approve: return .success("approved")
            case .deny: return .success("denied")
            case .option: return .failure("这个窗口需要明确同意才能写回改稿。")
            case let .feedback(text): return .revisionFeedback(text)
            }
        }
    }

    @discardableResult
    func acceptDecision(_ progress: BridgeProgress,
                        decide: @escaping @MainActor (AIProjectDecisionRequest) async throws -> AIUserDecision) -> Bool {
        accept(progress, event: "projectDecision") { (request: AIProjectDecisionRequest) in
            guard (2...4).contains(request.options.count),
                  request.options.allSatisfy({ !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw BridgeError(message: "需要 2–4 个明确的决策选项。")
            }
            switch try await decide(request) {
            case let .option(index) where request.options.indices.contains(index): return .success("option-" + String(index))
            case .deny: return .success("denied")
            case let .feedback(text): return .revisionFeedback(text)
            default: return .failure("编辑器没有返回有效选择。")
            }
        }
    }

    private func accept<Request: AIHostRequest>(_ progress: BridgeProgress, event: String,
                        perform: @escaping @MainActor (Request) async throws -> AIProjectToolReply) -> Bool {
        guard progress.event == event else { return false }
        guard !closed, let id = progress.id, id.utf8.count == 32,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              received.insert(id).inserted else { return true }
        let destination = directory.appendingPathComponent(id + ".json")
        tasks[id] = Task { [weak self] in
            guard let self, !closed, !Task.isCancelled else { return }
            defer { tasks[id] = nil }
            let reply: AIProjectToolReply
            do {
                guard let message = progress.text, message.utf8.count <= 48 * 1024 * 1024 else {
                    throw BridgeError(message: "项目工具请求无效。")
                }
                let request = try JSONDecoder().decode(Request.self, from: Data(message.utf8))
                guard Self.canonicalPath(request.root) == root else {
                    throw BridgeError(message: "工具请求已不属于当前项目。")
                }
                try Task.checkCancellation()
                reply = try await perform(request)
            } catch {
                reply = .failure(error.localizedDescription)
            }
            guard !closed, !Task.isCancelled,
                  let data = try? JSONEncoder().encode(reply) else { return }
            do {
                try data.write(to: destination, options: .atomic)
            } catch {
                // A failed acknowledgement lets the bridge report a timeout. It does not retry a write.
            }
        }
        return true
    }

    func finish() {
        guard !closed else { return }
        closed = true
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    static func canonicalPath(_ path: String) -> String {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if normalized == "/tmp" || normalized == "/var" || normalized.hasPrefix("/tmp/") || normalized.hasPrefix("/var/") {
            return "/private" + normalized
        }
        return normalized
    }
}
