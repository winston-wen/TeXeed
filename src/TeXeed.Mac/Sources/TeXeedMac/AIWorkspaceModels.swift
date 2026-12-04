import Foundation

enum AIConversationPermission: String, Codable, CaseIterable {
    case fullAccess, askBeforeShell, readOnly

    var label: String {
        switch self {
        case .fullAccess: return "完全访问"
        case .askBeforeShell: return "执行前询问"
        case .readOnly: return "只读"
        }
    }
}

struct AIAnswerSelection: Codable, Equatable {
    let turnId: String
    let segmentId: String
    let offset: Int
    let length: Int
    let quote: String
    let revision: String
}

struct AISourceQuote: Codable, Equatable {
    let file: String
    let startLine: Int
    let endLine: Int
    let offset: Int
    let text: String
    let revision: String
}

struct AIPDFQuote: Codable {
    let page: Int
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let imageBase64: String
}

struct AIPDFPosition: Decodable, Equatable {
    let page: Int
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct AIPastedQuoteImage: Codable, Equatable {
    let imageBase64: String
}

struct AIAnnotationInput: Codable {
    var kind: String
    var answer: AIAnswerSelection?
    var sources: [AISourceQuote]?
    var pdfBlocks: [AIPDFQuote]?
    var pdfRevision: String?
    var images: [AIPastedQuoteImage]?
    var pdfPath: String?
}

struct AIAnswerSegment: Decodable, Equatable {
    let id: String
    let text: String
    let revision: String
    let linkOffsets: [String: Int]?
}

struct AIAnswerAnchor: Decodable, Equatable {
    let turnId: String
    let segmentId: String
    let offset: Int
    let length: Int
    let quote: String
    let revision: String
    let textOffset: Int?
    let capturedRevisionId: String?
    let previewBefore: String?
    let previewAfter: String?
}

struct AIAttachmentInput: Encodable {
    let kind: String
    var path: String?
    var name: String?
    var mimeType: String?
    var base64: String?
    var mentionToken: String?
}

struct AIAttachment: Decodable, Equatable {
    let id: String
    let name: String
    let kind: String
    let selected: Bool
    let fileCount: Int
    let isFolder: Bool

    var typeLabel: String {
        switch kind {
        case "reference": return isFolder ? "目录引用" : "文件引用"
        case "image": return "粘贴图片"
        default: return "上传快照"
        }
    }
}

struct AIReference: Decodable, Equatable {
    let id: String
    let title: String
    let text: String
    let selected: Bool
    let protected: Bool
    let selectionLocked: Bool
    let sourceConversationId: String?
    let answerAnchor: AIAnswerAnchor?
    let sources: [AISourceQuote]
    let pdfPath: String?
    let pdfBlocks: [AIPDFPosition]
    let imageCount: Int
    let ownerId: String?

    var summary: String {
        if let answerAnchor { return answerAnchor.quote }
        if let content = sources.first { return content.text }
        if let page = pdfBlocks.first?.page { return "PDF 第 \(page) 页" }
        return ""
    }
}

struct AIBranchLink: Decodable, Equatable {
    let id: String
    let title: String
    let anchor: AIAnswerAnchor
    let targetTurnId: String?
}

struct AITurn: Decodable, Equatable {
    let id: String
    let question: String
    let prompt: String?
    let answer: String
    let incomplete: Bool
    let canRetry: Bool?
    let error: String?
    let endReason: String?
    let sentTime: String
    let answerTime: String
    let segments: [AIAnswerSegment]
    let hasRevisions: Bool
    let hasRevisionDraft: Bool
    let references: [AIReference]
    let attachmentNames: [String]
}

struct AIConversation: Decodable {
    let id: String
    let title: String
    let draft: String
    let turns: [AITurn]
    let selectedModelId: String?
    let selectedReasoningEffort: String?
    let permission: AIConversationPermission
    let parentConversationId: String?
    let branchAnchor: AIAnswerAnchor?
    let references: [AIReference]
    let attachments: [AIAttachment]
    let children: [AIBranchLink]
    let pendingRevision: AIRevisionClarification?
}

struct AINotebook: Decodable {
    let activeConversationId: String
    let conversations: [AIConversation]
}

struct AIRevisionPart: Codable, Equatable {
    let kind: String
    var value: String
    var source: String? = nil
    var references: [String]? = nil
}

struct AIRevisionParagraph: Codable {
    let level: Int
    let parts: [AIRevisionPart]
}

struct AIRevisionChange: Codable {
    let row: String
    let position: String
    let paragraphs: [AIRevisionParagraph]
}

struct AIRevisionRow: Decodable {
    let id: String
    let segmentId: String
    let text: String
    let level: Int
    let locked: Bool
    let parts: [AIRevisionPart]
}

struct AIRevision: Decodable {
    let turnId: String
    let version: String
    let rows: [AIRevisionRow]
    let userDraft: AIRevisionDraftState?
    let history: [AIRevisionRecord]?
    let permission: AIConversationPermission
    let requiresApproval: Bool
    let canModelRevise: Bool
}

struct AIRevisionRecord: Decodable {
    let id: String
    let author: String
    let at: String?
    let source: String?
    let rows: [AIRevisionRow]?
}

struct AIRevisionProposal: Decodable {
    let turnId: String
    let version: String
    let changes: [AIRevisionChange]
    let preview: String
    let requiresApproval: Bool
    let operationId: String
    let awaitingReply: Bool?
    let question: String?
    let revisionTaskId: String?
    let notice: String?
}

struct AIRevisionClarification: Decodable {
    let taskId: String
    let turnId: String
    let question: String
}

struct AIRevisionTarget: Decodable {
    let turnId: String?
    let notice: String?
}

struct AIRevisionDraftState: Decodable {
    let version: String
    let rows: [AIRevisionRow]
}

struct AIAnnotationDetail: Decodable {
    let reference: AIReference
    let images: [AIPastedQuoteImage]
    let pdfPreviewImage: String?
}
