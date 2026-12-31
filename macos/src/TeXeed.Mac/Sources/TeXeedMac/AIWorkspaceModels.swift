import Foundation
import CryptoKit

enum AIConversationPermission: String, Codable, CaseIterable {
    case fullAccess, askBeforeShell, readOnly

    var label: String {
        switch self {
        case .fullAccess: return "完全访问"
        case .askBeforeShell: return "执行前询问"
        case .readOnly: return "只读"
        }
    }

    var description: String {
        switch self {
        case .fullAccess: return "按明确指令直接改稿。可编辑、保存及编译项目源码，使用当前 macOS 用户权限。"
        case .askBeforeShell: return "保存 AI 会话改稿前确认。项目源码编辑、保存和编译自动执行。"
        case .readOnly: return "仅使用项目读取与搜索工具；禁止修改、保存、编译及 Shell。"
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
    let pointX: Double?
    let pointY: Double?
}

struct AIPendingDocumentAnnotations: Decodable {
    let conversationId: String?
    let entries: [Entry]

    struct Entry: Decodable {
        let id: String
        let number: Int
        let sources: [AISourceQuote]
        let pdfRevision: String?
        let pdfRegion: AIPDFPosition?

        var pdfPin: PDFPendingAnnotation? {
            guard let pdfRegion, let pdfRevision, !pdfRevision.isEmpty else { return nil }
            return PDFPendingAnnotation(id: id, number: number, revision: pdfRevision, region: pdfRegion)
        }
    }
}

struct AIPastedQuoteImage: Codable, Equatable {
    let imageBase64: String
}

struct AIInlineImageEdit: Encodable {
    let add: AIPastedQuoteImage?
    let removeIndex: Int?
    let expectedHash: String?

    static func append(_ image: AIPastedQuoteImage) -> Self {
        .init(add: image, removeIndex: nil, expectedHash: nil)
    }

    static func remove(_ image: AIPastedQuoteImage, at index: Int) -> Self {
        let digest = SHA256.hash(data: Data(image.imageBase64.utf8))
        return .init(add: nil, removeIndex: index, expectedHash: digest.map { String(format: "%02X", $0) }.joined())
    }
}

struct AIInlineReferenceDraftInput: Encodable {
    let id: String
    let text: String
    let imageEdits: [AIInlineImageEdit]
    let selected: Bool?
}

struct AIAnnotationInput: Codable {
    var markedSource: Bool?
    var sourceConversationId: String?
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
    var kind: String? = nil
    let linkOffsets: [String: Int]?
    let presentation: AIAnswerPresentation?
    let hidden: [AIAnswerHiddenRange]?
}

struct AIAnswerHiddenRange: Decodable, Equatable {
    let start: Int
    let length: Int

    var range: NSRange { NSRange(location: start, length: length) }
}

struct AIAnswerPresentation: Decodable, Equatable {
    let formulas: [AIAnswerFormula]
    let tables: [AIAnswerTable]
    let headings: [AIAnswerHeading]?
    let links: [AIAnswerLink]?
    let styles: [AIAnswerStyle]?
    var listJoins: [AIAnswerListJoin]? = nil
    var quotes: [AIAnswerQuote]? = nil
    var quoteHidden: [AIAnswerHiddenRange]? = nil
    var listItems: [AIAnswerListItem]? = nil
    var listHidden: [AIAnswerHiddenRange]? = nil
    var textHidden: [AIAnswerHiddenRange]? = nil
    var columns: [AIAnswerColumns]? = nil
    var practiceParagraphs: [AIAnswerHiddenRange]? = nil
}

struct AIAnswerColumns: Decodable, Equatable {
    let start: Int
    let length: Int
    let cells: [AIAnswerHiddenRange]

    var range: NSRange { NSRange(location: start, length: length) }

    // The wide reference uses only direct column children. The narrow
    // reference instead renders the container's ordinary blocks in order.
    var outsideCells: [AIAnswerHiddenRange] {
        var cursor = start
        var result: [AIAnswerHiddenRange] = []
        for cell in cells {
            if cell.start > cursor { result.append(.init(start: cursor, length: cell.start - cursor)) }
            cursor = max(cursor, NSMaxRange(cell.range))
        }
        if cursor < NSMaxRange(range) { result.append(.init(start: cursor, length: NSMaxRange(range) - cursor)) }
        return result
    }
}

struct AIAnswerQuote: Decodable, Equatable {
    let start: Int
    let end: Int
    let level: Int
    var listLeading: Int? = nil
}

struct AIAnswerListItem: Decodable, Equatable {
    let start: Int
    let end: Int
    let group: Int
    let level: Int
    let leading: Int
    let number: Int?
}

struct AIAnswerListJoin: Decodable, Equatable {
    let start: Int
    let sibling: Bool
}

struct AIAnswerStyle: Decodable, Equatable {
    struct Traits: OptionSet {
        let rawValue: Int
        static let hidden = Self(rawValue: 1)
        static let emphasis = Self(rawValue: 2)
        static let italic = Self(rawValue: 4)
        static let strike = Self(rawValue: 8)
        static let code = Self(rawValue: 16)
        static let codeBlock = Self(rawValue: 32)
        static let thematicBreak = Self(rawValue: 64)
    }

    let start: Int
    let length: Int
    let traits: Int
    var kind: Traits { .init(rawValue: traits) }
    var end: Int { start + length }
}

struct AIAnswerLink: Decodable, Equatable {
    let start: Int
    let length: Int
    let labelStart: Int
    let labelLength: Int
    let destination: String?
    let target: AIFormulaTarget?
    let imageAlternative: String?

    var range: NSRange { NSRange(location: start, length: length) }
    var label: NSRange { NSRange(location: labelStart, length: labelLength) }
}

struct AIAnswerFormula: Decodable, Equatable {
    let start: Int
    let length: Int
    let source: String
    let copyTex: String
    let display: Bool
    let label: String?
    let number: String?
    let reference: String?
    let parenthesize: Bool?
    let target: AIFormulaTarget?
    let historicalPreview: AIHistoricalEquationPreview?

    var range: NSRange { NSRange(location: start, length: length) }
    var specification: AIMathSpec { .init(source: source, display: display) }
}

struct AIHistoricalEquationPreview: Decodable, Equatable {
    let source: String?
    let caption: String
}

struct AIFormulaTarget: Decodable, Equatable {
    let turnId: String
    let segmentId: String
    let offset: Int
    let length: Int
}

struct AIAnswerTable: Decodable, Equatable {
    let start: Int
    let length: Int
    let rows: [[AIAnswerCell]]

    var range: NSRange { NSRange(location: start, length: length) }
}

struct AIAnswerCell: Decodable, Equatable {
    let start: Int
    let length: Int
    let text: String
    let alignment: String?

    var range: NSRange { NSRange(location: start, length: length) }
}

struct AIAnswerSelectionPart: Decodable, Equatable {
    let kind: String
    let text: String
    let display: Bool?
    let copyTex: String?
}

struct AIMathSpec: Codable, Hashable {
    let source: String
    let display: Bool
}

struct AIMathSlice: Decodable {
    let left: Double
    let width: Double
}

struct AIMathResult: Decodable {
    let source: String
    let display: Bool
    let asset: String?
    let width: Double
    let height: Double
    let baseline: Double
    let error: String?
    var slices: [AIMathSlice]? = nil

    var specification: AIMathSpec { .init(source: source, display: display) }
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
    let previewKind: String?
    let previewSource: String?
    let previewNumber: String?
    let previewTableMarkdown: String?
    let previewImageUri: String?
    let previewParts: [AIAnswerSelectionPart]?

    var imageSummary: String {
        if let previewSource, !previewSource.isEmpty { return previewSource }
        let context = [previewBefore, previewAfter].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " … ")
        return context.isEmpty ? "图片（无文字说明）" : context
    }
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
    struct Row: Decodable, Equatable {
        let id: String
        let name: String
        let isFolder: Bool
        let canPreview: Bool
        let referencePath: String?

        func displayPath(in root: String) -> String {
            guard let referencePath, !referencePath.isEmpty else { return name }
            let windows = referencePath.hasPrefix("\\\\") || referencePath.dropFirst().hasPrefix(":\\") || referencePath.dropFirst().hasPrefix(":/")
            let separator = windows && referencePath.contains("\\") ? "\\" : "/"
            let absolute = referencePath.hasPrefix("/") || windows
            let path = absolute ? referencePath : (root as NSString).appendingPathComponent(referencePath)
            if !isFolder || path.hasSuffix("/") || windows && path.hasSuffix("\\") { return path }
            return path + separator
        }
    }

    let id: String
    let name: String
    let kind: String
    let selected: Bool
    let fileCount: Int
    let isFolder: Bool
    let rows: [Row]?
    let pastedImageCount: Int?
    var pastedImageIds: [String]?
    let formOrigin: String?

    var badgeCount: Int { rows.map { $0.count + (pastedImageCount ?? 0) } ?? fileCount }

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
    var state: String? = nil
    let text: String
    let selected: Bool
    let protected: Bool
    let selectionLocked: Bool
    let sourceConversationId: String?
    var attachmentOnly: Bool? = nil
    var hasReferenceContent: Bool? = nil
    let answerAnchor: AIAnswerAnchor?
    let sources: [AISourceQuote]
    let pdfPath: String?
    var pdfRevision: String? = nil
    let pdfBlocks: [AIPDFPosition]
    let imageCount: Int
    let ownerId: String?
    let citationHistory: AICitationHistory?
    var entryNumber: Int?
    var readingNumber: Int?

    var summary: String {
        if let answerAnchor { return answerAnchor.previewKind == "image" ? answerAnchor.imageSummary : answerAnchor.quote }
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

struct AIBookmark: Decodable, Equatable {
    let id: String
    let label: String
    let anchor: AIAnswerAnchor?
    let contextBefore: String?
    let contextAfter: String?
}

struct AIBookmarkPosition: Encodable {
    let x: CGFloat
    let y: CGFloat
}

enum AIBookmarkAction {
    case remove(String), sort(String), move(AIBookmarkPosition)
}

struct AIActivityRecord: Decodable, Equatable {
    let id: String
    let text: String
    let displayTime: String
    let hasDetails: Bool
    let beforeSegmentId: String?
}

struct AIActivityDetails: Decodable { let details: String? }

struct AISentQuestion: Decodable, Equatable {
    struct Part: Decodable, Equatable {
        let text: String
        let formula: String?
        let display: Bool
    }
    struct Row: Decodable, Equatable {
        let index: Int
        let prefix: String
        let copyText: String?
        let parts: [Part]
    }
    let segmentId: String
    let revision: String
    let rows: [Row]

    var text: String { rows.map { $0.prefix + $0.parts.map(\.text).joined() + "\r\n" }.joined() }
}

struct AITurn: Decodable, Equatable {
    let id: String
    var collapsed: Bool?
    var foldGroup: String?
    var collapsedSections: [String: Bool]?
    let question: String
    let prompt: String?
    var questionText: String? = nil
    var sentQuestion: AISentQuestion? = nil
    let answer: String
    let incomplete: Bool
    let hasStoppedAnswer: Bool?
    let canRetry: Bool?
    let revisionReceiptTarget: String?
    let revisionReceiptPrompt: String?
    var connectionProfileId: String? = nil
    var form: AIPracticeState?
    let error: String?
    let endReason: String?
    let sentTime: String
    let answerTime: String
    let segments: [AIAnswerSegment]
    var activities: [AIActivityRecord]? = nil
    let hasRevisions: Bool
    let hasRevisionDraft: Bool
    let references: [AIReference]
    let attachmentNames: [String]

    var foldState: AITurnFoldState {
        get { .init(collapsed: collapsed == true, group: foldGroup) }
        set { collapsed = newValue.collapsed; foldGroup = newValue.group }
    }
}

struct AIContextUsage: Decodable {
    let model: String
    let display: String
    let description: String
}

struct AIReadingPosition: Codable, Equatable {
    let turnId: String?
    let offset: Double
    let turnOffset: Double
}

struct AIConversation: Decodable {
    let id: String
    let title: String
    let draft: String
    var turns: [AITurn]
    let selectedModelId: String?
    let selectedReasoningEffort: String?
    let modelPreferenceExplicit: Bool?
    let contextUsage: AIContextUsage?
    let permission: AIConversationPermission
    let parentConversationId: String?
    let branchAnchor: AIAnswerAnchor?
    var branchTablePreview: AIAnswerSegment? = nil
    let lastSentAt: String?
    var references: [AIReference]
    var attachments: [AIAttachment]
    var entryVersions: [String: String]?
    let children: [AIBranchLink]
    var bookmarks: [AIBookmark]?
    var bookmarkSort: String?
    var bookmarkBallX: Double?
    var bookmarkBallY: Double?
    var readingPosition: AIReadingPosition?
    let pendingRevision: AIRevisionClarification?
    let followUps: AIFollowUpState?

    var showsUnsentBranchOrigin: Bool { parentConversationId != nil && turns.isEmpty && lastSentAt == nil }

    mutating func applyPracticeForms(_ forms: [String: AIPracticeState]) {
        guard !forms.isEmpty else { return }
        for index in turns.indices {
            if let form = forms[turns[index].id] { turns[index].form = form }
        }
    }
}

struct AIFollowUpState: Decodable, Equatable {
    let paused: Bool
    let pauseReason: String?
    let canDispatch: Bool
    let items: [AIFollowUpItem]
    let error: String?
}

struct AIFollowUpItem: Decodable, Equatable {
    let id: String
    let kind: String
    let prompt: String
    let state: String
    let entryCount: Int
    let error: String?
    let targetTurnId: String?
}

enum AIFollowUpAction {
    case edit(String, String), remove(String), move(String, Int), convert(String), retry(String), resume
}

struct AINotebook: Decodable {
    let activeConversationId: String
    var conversations: [AIConversation]
    private let relations: [AIConversationRelation]?
    var conversationRelations: [AIConversationRelation] {
        relations ?? conversations.map(AIConversationRelation.init)
    }
    let branchConversationId: String?
    let attachmentNotice: String?
}

struct AIRevisionPart: Codable, Equatable {
    let kind: String
    var value: String
    var source: String? = nil
    var references: [String]? = nil
}

struct AIRevisionParagraph: Codable, Equatable {
    let level: Int
    let parts: [AIRevisionPart]
}

struct AIRevisionChange: Codable {
    let row: String
    let position: String
    let paragraphs: [AIRevisionParagraph]
}

struct AIRevisionLocation {
    let segmentID: String
    let sourceOffset: Int
    let windowTop: CGFloat?
}

struct AIRevisionRow: Decodable {
    let id: String
    let segmentId: String
    let text: String
    let level: Int
    let locked: Bool
    let parts: [AIRevisionPart]
    let sourceStart: Int?
    let sourceLength: Int?

    var sourceRange: NSRange? {
        guard let sourceStart, let sourceLength else { return nil }
        return NSRange(location: sourceStart, length: sourceLength)
    }
}

struct AIRevision: Decodable {
    let turnId: String
    let version: String
    let undoState: String?
    let draftFingerprint: String?
    let rows: [AIRevisionRow]
    let userDraft: AIRevisionDraftState?
    let history: [AIRevisionRecord]?
    let notebook: AINotebook?
    let permission: AIConversationPermission
    let requiresApproval: Bool
    let canModelRevise: Bool
    let related: [AIRevisionImpactSummary]?
}

struct AIRevisionImpactSummary: Decodable {
    let target: String
    let turn: Int
    let reasons: [String]
}

struct AIRelatedRevisionResult: Decodable {
    let turns: [Int]
    let denied: Bool
}

struct AIRevisionRecord: Decodable {
    let id: String
    let author: String
    let at: String?
    let source: String?
    let rows: [AIRevisionRow]?
}

struct AICitationHistory: Decodable, Equatable {
    let turnId: String
    let turnNumber: Int
    let versionId: String?
    let rowId: String
    let excerpt: [AIAnswerSelectionPart]?
}

struct AIRevisionHistoryPage: Decodable {
    let turnId: String
    let turnNumber: Int
    let versionId: String
    let segment: AIAnswerSegment
    let row: AIAnswerHiddenRange?
    let versions: [AIRevisionRecord]
}

struct AIRevisionDecisionNote: Codable {
    let question: String
    let result: String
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
    let decisionNotes: [AIRevisionDecisionNote]?
    let reviewInstruction: String?
    let discussion: String?
}

struct AIRevisionSubmission: Decodable {
    let version: String
    let notebook: AINotebook
}

struct AIRevisionClarification: Decodable {
    let taskId: String
    let turnId: String
    let question: String
}

struct AIRevisionDraftState: Decodable {
    let version: String
    let rows: [AIRevisionRow]
    let segments: [AIAnswerSegment]?
}

struct AIAnnotationDetail: Decodable {
    var entryVersion: String?
    let reference: AIReference
    let images: [AIPastedQuoteImage]
    let pdfPreviewImage: String?
    var additionalPdfPreviews: [String?]? = nil
}
