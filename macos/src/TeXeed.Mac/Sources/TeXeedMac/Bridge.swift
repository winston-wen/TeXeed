import Foundation

struct Project: Decodable {
    let root: String
    var directoryIdentity: String? = nil
    var matchesDirectory: Bool {
        directoryIdentity == nil || directoryIdentity == ProjectDirectoryView.identity(root)
    }
    let mainPath: String
    var name: String
    var configuredName: String? = nil
    let documentTitle: String
    let isMarkdown: Bool
    let isolateEntryOutputs: Bool
    let warnings: [String]
    let files: [ProjectFile]
    let index: ProjectIndex
}

struct ProjectFile: Decodable {
    let path: String
    let relativePath: String
    let kind: String
    let content: String
    let name: String
    let isEditable: Bool
}

struct ProjectIndex: Decodable {
    let outline: [IndexEntry]
    let labels: [IndexEntry]
    let citations: [IndexEntry]
    let todos: [IndexEntry]
    let bookmarks: [IndexEntry]

    static let empty = Self(outline: [], labels: [], citations: [], todos: [], bookmarks: [])
}

struct IndexEntry: Decodable {
    let title: String
    let path: String
    let line: Int
    let detail: String
    let level: Int
    let location: String
}

struct SourcePoint: Codable {
    let path: String
    let line: Int
    let column: Int
}

struct PDFPoint: Codable {
    let page: Int
    let x: Double
    let y: Double
    var width: Double? = nil
    var height: Double? = nil
}

struct Compilation: Decodable {
    let success: Bool
    let pdfPath: String?
    let log: String
    let diagnostics: [Diagnostic]
    let durationMilliseconds: Double
    let engine: String
    let synctexAvailable: Bool
    let inputsCurrent: Bool?

    var hasErrors: Bool { !success || diagnostics.contains { !$0.isWarning } }
}

struct Diagnostic: Decodable {
    let message: String
    let path: String
    let line: Int
    let isWarning: Bool
}

struct CachedPreview: Decodable {
    let pdfPath: String
    let synctexAvailable: Bool
    let isCurrent: Bool?
}

struct Toolchain: Decodable {
    struct Tool: Decodable {
        let name: String
        let path: String
    }
    let engines: [Tool]
    let synctexPath: String?
}

struct Formatted: Decodable { let text: String }
struct RenderedMarkdown: Decodable {
    let html: String
    let formulas: [MarkdownFormula]
    let tables: [MarkdownTable]
}
struct SourceChange: Encodable {
    let original: String
    let content: String
}

struct SourceSearchOptions: Encodable, Equatable {
    var caseSensitive = false
    var wholeWords = false
    var regex = false
}

struct SourceSearchMatch: Decodable {
    let offset: Int
    let length: Int
    let replacement: String?
}

struct SourceSearchResult: Decodable {
    let matches: [SourceSearchMatch]
    let error: String?
}

struct BridgeSettings: Codable, Equatable {
    var engine = "auto"
    var enginePath = ""
    var synctexPath = ""
    var autoWidthMaximumCm = 30.0
}

struct BridgeRequest: Encodable {
    let command: String
    var mainPath: String?
    var root: String?
    var directoryIdentity: String?
    var path: String?
    var retainedPaths: [String]?
    var isolateEntryOutputs: Bool?
    var settings: BridgeSettings?
    var changes: [String: SourceChange]?
    var contents: [String: String]?
    var text: String?
    var activeSource: String?
    var tableRow: Int?
    var tableColumn: Int?
    var tableValue: String?
    var tableKind: String?
    var mathSpecs: [AIMathSpec]?
    var query: String?
    var sourceSearchOptions: SourceSearchOptions?
    var sourceSearchReplacement: String?
    var pdfPath: String?
    var source: SourcePoint?
    var point: PDFPoint?
    var viewport: Bool?
    var aiProfile: AIProfile?
    var profileId: String?
    var activateProfile: Bool?
    var reuseEmptyConversation: Bool?
    var selectedBodyOnly: Bool?
    var preserveActiveConversation: Bool?
    var expectedDraft: String?
    var recoverDraftId: String?
    var expectedEntries: [String: String]?
    var initializeConversationModel: Bool?
    var syncActiveModelDefaults: Bool?
    var excludedConversationIds: [String]?
    var conversationId: String?
    var turnFolds: [AITurnFoldEdit]?
    var headingFolds: [AIHeadingFoldEdit]?
    var readingPosition: AIReadingPosition?
    var historyRecentOnly: Bool?
    var historyIds: [String]?
    var historyOpenIds: [String]?
    var model: String?
    var modelContextWindows: [String: Int64]?
    var reasoningEffort: String?
    var bearer: String?
    var oauthAccount: AIOAuthAccount?
    var stream: Bool?
    var permission: AIConversationPermission?
    var answerSelection: AIAnswerSelection?
    var annotation: AIAnnotationInput?
    var referenceDrafts: [AIInlineReferenceDraftInput]?
    var referenceId: String?
    var bookmarkId: String?
    var bookmarkSort: String?
    var bookmarkPosition: AIBookmarkPosition?
    var referenceSelected: Bool?
    var attachments: [AIAttachmentInput]?
    var attachmentId: String?
    var attachmentItemId: String?
    var attachmentSelected: Bool?
    var combineFileAttachments: Bool?
    var skipInvalidAttachmentFiles: Bool?
    var attachmentPreviewIds: [String]?
    var turnId: String?
    var activityId: String?
    var queueAction: String?
    var queueItemId: String?
    var queueMove: Int?
    var steeringChannel: String?
    var formEdit: AIPracticeEdit?
    var revisionVersion: String?
    var revisionHistoryVersion: String?
    var revisionHistoryRow: String?
    var revisionChanges: [AIRevisionChange]?
    var revisionBeforeStructure: [AIRevisionChange]?
    var revisionUndoState: String?
    var revisionDraftFingerprint: String?
    var revisionApproved: Bool?
    var revisionRequireApproval: Bool?
    var revisionOperationId: String?
    var revisionTaskId: String?
    var revisionAnnotationIds: [String]?
    var revisionReceiptId: String?
    var revisionReceiptEndReason: String?
    var revisionApprovalFeedback: [AIRevisionApprovalNote]?
    var revisionDecisionNotes: [AIRevisionDecisionNote]?
    var revisionJoinRowId: String?
    var revisionJoinKeepRight: Bool?
    var revisionDeleteRowIds: [String]?
    var projectToolMailbox: String?
    var revisionToolMailbox: String?
    var projectShell: AIProjectShellRequest?
    var aiCompileEntry: String?
    var projectToolOperation: String?
    var projectToolDepth: Int?
    var projectToolOffset: Int?

    init(_ command: String, project: Project? = nil) {
        self.command = command
        mainPath = project?.mainPath
        root = project?.root
        directoryIdentity = project?.directoryIdentity
        isolateEntryOutputs = project?.isolateEntryOutputs
    }
}

struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct AIQuestionCheckpoint: Decodable {
    let text: String
    let containsReferences: Bool
    let sentQuestion: AISentQuestion?
    let references: [AIReference]?
    let sentTime: String?
    let pendingReferences: [AIReference]?
    let pendingAttachments: [AIAttachment]?
}

struct BridgeProgress: Decodable {
    let event: String
    let id: String?
    let text: String?
    let append: Bool?
    let reset: Bool?
    var details: String? = nil
    var displayTime: String? = nil
    var question: AIQuestionCheckpoint? = nil
    var notebook: AINotebook? = nil
    var practiceForms: [String: AIPracticeState]? = nil
}

enum Bridge {
    private struct Response<Value: Decodable>: Decodable {
        let ok: Bool
        let result: Value?
        let error: String?
    }

    static func optional<Value>(_ request: BridgeRequest) async throws -> Value? where Value: Decodable {
        let input = try JSONEncoder().encode(request)
        let call = ProcessCall()
        let task = Task.detached(priority: .userInitiated) {
            try await call.run(input: input)
        }
        let output = try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: {
            call.cancel()
        })
        try Task.checkCancellation()
        let response = try JSONDecoder().decode(Response<Value>.self, from: output)
        guard response.ok else { throw BridgeError(message: response.error ?? "TeXeed 核心命令执行失败。") }
        return response.result
    }

    @MainActor static func streaming<Value>(
        _ request: BridgeRequest, onProgress: (BridgeProgress) -> Void
    ) async throws -> Value where Value: Decodable {
        var request = request
        request.stream = true
        let input = try JSONEncoder().encode(request)
        let call = ProcessCall()
        let lines = AsyncThrowingStream<Data, Error>.makeStream()
        let driver = Task.detached(priority: .userInitiated) {
            do {
                try call.readLines(input: input) { _ = lines.continuation.yield($0) }
                lines.continuation.finish()
            } catch { lines.continuation.finish(throwing: error) }
        }
        return try await withTaskCancellationHandler(operation: {
            do {
                let decoder = JSONDecoder()
                var result: Response<Value>?
                for try await line in lines.stream {
                    let progress = try decoder.decode(BridgeProgress.self, from: line)
                    if progress.event == "result" {
                        result = try decoder.decode(Response<Value>.self, from: line)
                    } else {
                        onProgress(progress)
                    }
                }
                await driver.value
                try Task.checkCancellation()
                guard let result else { throw BridgeError(message: "AI 请求已结束，未收到结果。") }
                guard result.ok, let value = result.result else {
                    throw BridgeError(message: result.error ?? "AI 请求失败。")
                }
                return value
            } catch {
                call.cancel()
                await driver.value
                throw error
            }
        }, onCancel: { call.cancel() })
    }

    static func required<Value>(_ request: BridgeRequest) async throws -> Value where Value: Decodable {
        guard let value: Value = try await optional(request) else {
            throw BridgeError(message: "TeXeed 核心未返回所需的数据。")
        }
        return value
    }
}

private final class ProcessCall: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let active, active.isRunning { active.terminate() }
    }

    func run(input: Data) async throws -> Data {
        let location = try executable()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TeXeed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stdout = directory.appendingPathComponent("output")
        let stderr = directory.appendingPathComponent("error")
        try Data().write(to: stdout)
        try Data().write(to: stderr)

        let process = Process()
        process.executableURL = location
        let stdin = Pipe()
        let outputHandle = try FileHandle(forWritingTo: stdout)
        let errorHandle = try FileHandle(forWritingTo: stderr)
        defer {
            try? stdin.fileHandleForWriting.close()
            try? outputHandle.close()
            try? errorHandle.close()
        }
        process.standardInput = stdin
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        // The detached task owns the files until the child exits, even when its caller cancels.
        // Finish also covers an exit before the worker starts waiting, without running a polling loop.
        let (exitEvents, completion) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in completion.finish() }
        var exit = exitEvents.makeAsyncIterator()
        try begin(process)
        do {
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
        } catch {
            cancel()
            _ = await exit.next()
            throw error
        }
        _ = await exit.next()
        let data = try Data(contentsOf: stdout)
        if !data.isEmpty { return data }
        let details = (try? String(contentsOf: stderr, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let details, !details.isEmpty { throw BridgeError(message: details) }
        throw BridgeError(message: "TeXeed 核心已退出（\(process.terminationStatus)）。")
    }

    func readLines(input: Data, receive: (Data) -> Void) throws {
        let process = Process()
        process.executableURL = try executable()
        let stdin = Pipe()
        let stdout = Pipe()
        var environment = ProcessInfo.processInfo.environment
        environment["TEXEED_STREAM_HOST"] = String(getpid())
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try begin(process)
        do {
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            var incomplete = Data()
            while true {
                let chunk = stdout.fileHandleForReading.availableData
                guard !chunk.isEmpty else { break }
                incomplete.append(chunk)
                while let end = incomplete.firstIndex(of: 10) {
                    if end != incomplete.startIndex { receive(incomplete.prefix(upTo: end)) }
                    incomplete.removeSubrange(incomplete.startIndex...end)
                }
                if incomplete.count > 128 * 1024 * 1024 {
                    throw BridgeError(message: "AI 响应超出了读取上限。")
                }
            }
            if !incomplete.isEmpty { receive(incomplete) }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw BridgeError(message: "TeXeed AI 核心已退出。") }
        } catch {
            try? stdin.fileHandleForWriting.close()
            cancel()
            process.waitUntilExit()
            throw error
        }
    }

    private func begin(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run()
        active = process
    }

    private func executable() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        let candidates = [
            environment["TEXEED_MAC_BRIDGE"],
            Bundle.main.url(forAuxiliaryExecutable: "TeXeed.Mac.Bridge")?.path,
            Bundle.main.resourceURL?.appendingPathComponent("Runtime/TeXeed.Mac.Bridge").path
        ].compactMap { $0 }
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw BridgeError(message: "找不到 TeXeed 排版核心。请从 TeXeed.app 启动。")
        }
        return URL(fileURLWithPath: path)
    }
}
