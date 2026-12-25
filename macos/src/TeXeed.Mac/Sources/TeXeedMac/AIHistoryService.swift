import Foundation

struct AIHistoryEntry: Decodable, Equatable, Identifiable {
    let id: String
    let title: String
    let tabTitle: String
    let lastSend: String?
    let lastSendCaption: String?
}

struct AIHistoryCatalog: Decodable {
    let activeConversationId: String?
    let allIds: [String]
    let matches: [AIHistoryEntry]
    let recent: [AIHistoryEntry]
}

struct AIHistoryMutation: Decodable {
    let activeConversationId: String
    let renamed: AIHistoryEntry?
    let deletedIds: [String]
}

enum AIHistoryService {
    static func catalog(root: String, query: String = "", recentOnly: Bool = false) async throws -> AIHistoryCatalog {
        var request = BridgeRequest("aiHistory")
        request.root = root
        request.query = query
        request.historyRecentOnly = recentOnly
        return try await Bridge.required(request)
    }

    static func rename(root: String, id: String, title: String) async throws -> AIHistoryMutation {
        var request = BridgeRequest("aiHistoryRename")
        request.root = root
        request.conversationId = id
        request.text = title
        return try await Bridge.required(request)
    }

    static func delete(root: String, ids: Set<String>, openIDs: Set<String>) async throws -> AIHistoryMutation {
        var request = BridgeRequest("aiHistoryDelete")
        request.root = root
        request.historyIds = ids.sorted()
        request.historyOpenIds = openIDs.sorted()
        return try await Bridge.required(request)
    }
}
