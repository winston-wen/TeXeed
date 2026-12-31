import AppKit
import CoreText
import CryptoKit
import Security

struct AIProfile: Codable, Equatable {
    let id: String
    var name: String
    var baseUrl: String
    var model: String
    var reasoningEffort: String
    var kind: String
    var executablePath: String? = nil
}

struct AIProfiles: Decodable {
    let profiles: [AIProfile]
    let activeProfileId: String?

    var active: AIProfile? { profiles.first { $0.id == activeProfileId } }
}

struct AIModelChoice: Decodable {
    let id: String
    let name: String
    let reasoningEfforts: [String]?
    let defaultReasoningEffort: String?
    let contextWindow: Int64?
    let effortChoices: [AIReasoningChoice]?
}

struct AIReasoningChoice: Decodable {
    let value: String
    let name: String
}

enum AIKeychain {
    private static let service = "TeXeed.Desktop.AI"

    static func read(profile: AIProfile) throws -> String? {
        var query = identity(profile)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try checked(status)
        guard let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String, profile: AIProfile) throws {
        let data = Data(token.utf8)
        let id = identity(profile)
        let status = SecItemUpdate(id as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = id
            attributes[kSecValueData as String] = data
            try checked(SecItemAdd(attributes as CFDictionary, nil))
        } else { try checked(status) }
    }

    static func remove(profile: AIProfile) throws {
        let status = SecItemDelete(identity(profile) as CFDictionary)
        if status != errSecItemNotFound { try checked(status) }
    }

    private static func identity(_ profile: AIProfile) -> [String: Any] {
        let origin = URLComponents(string: profile.baseUrl).map {
            let scheme = $0.scheme?.lowercased() ?? ""
            let host = $0.host?.lowercased() ?? ""
            let port = $0.port ?? (scheme == "https" ? 443 : 80)
            return "\(scheme)://\(host):\(port)"
        } ?? ""
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: profile.id + "|" + origin]
    }

    private static func checked(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw BridgeError(message: SecCopyErrorMessageString(status, nil) as String? ?? "无法访问 AI 连接的钥匙串项目。")
        }
    }
}

private enum AITurnTextLine: Int {
    case timestamp, question, lastQuestion, lastReference
}

private extension NSAttributedString.Key {
    static let texeedTurnTextLine = Self("TeXeed.AITurnTextLine")
}

@MainActor final class AIWorkspaceView: NSView, NSTextViewDelegate, NSLayoutManagerDelegate, ReadingDragSurface {
    var onSelect: ((String) -> Void)?
    var onDraft: ((String) -> Void)?
    var onSend: ((String) -> Void)?
    var onEnqueue: (() -> Void)?
    var onSteer: (() -> Void)?
    var onFollowUpAction: ((AIFollowUpAction) -> Void)?
    var onRetry: ((String) -> Void)?
    var onTurnFold: (([AITurnFoldEdit]) -> Void)?
    var onHeadingFold: (([AIHeadingFoldEdit]) -> Void)?
    var onActivityDetails: ((String, String) async throws -> String?)?
    var onPracticeEdit: ((String, AIPracticeEdit) -> Void)?
    var practiceDraftValue: ((String, String, AIPracticeField) -> String?)?
    var onPracticeAttachment: ((String, AIPracticeEdit, String) -> Void)?
    var onPracticeAction: ((String, AIPracticePanel.Action) -> Void)?
    var onPracticeUnlock: ((String, @escaping (Bool) -> Void) -> Void)?
    var onStop: (() -> Void)?
    var onModel: ((AIComposerChoiceKind, NSView) -> Void)?
    var onAdjacentModel: ((AIComposerChoiceKind, NSView, Int) -> Void)?
    var onModelCatalogReady: ((AIComposerCatalog) -> Void)?
    var onPermissions: ((NSView) -> Void)?
    var onAdjacentPermission: ((NSView, Int) -> Void)?
    var onRelationships: (() -> Void)?
    var onAddAttachment: ((String) -> Void)?
    var onPasteAttachments: (([AIAttachmentInput]) -> Void)?
    var onMention: ((AIAttachmentInput, String, String) -> Void)?
    var onAttachments: ((NSView) -> Void)?
    var onReferences: ((NSView) -> Void)?
    var onItemsThemeChanged: (() -> Void)?
    var onDismissItems: (() -> Void)?
    var annotationDestinations: (() -> [AIAnnotationDestination])?
    private(set) var annotationDestinationID: String?
    var onAnswerAnnotation: ((AIAnswerSelection, NSRect) -> Void)?
    var onEditAnswerAnnotation: ((String, NSView) -> Void)?
    var onAnnotationModeChanged: (() -> Void)?
    var onReadingViewportMovement: (() -> Void)?
    var onReadingPositionChange: (() -> Void)?
    var onFollowUp: ((AIAnswerSelection) -> Void)?
    var onAddBookmark: ((AIAnswerSelection, String?) -> Void)?
    var onBookmarkAction: ((AIBookmarkAction) -> Void)?
    var onComposerCommand: ((String) -> Void)?
    var onBranchOrigin: (() -> Void)?
    var onBranchPreviewReturn: (() -> Void)?
    var onBranchUpstream: (() -> Void)?
    var onBranchDownstream: ((String) -> Void)?
    var onOpenReference: ((AIReference) -> Void)?
    var onOpenSourceReference: ((AIChatSourceReference) -> Void)?
    var onCitationHistory: ((AIReference) -> Void)?
    var onEditAnswer: ((String, AIRevisionLocation?) -> Void)?
    var onLeaveRevisionForEquation: ((String) async throws -> Void)?
    var onRevisionHistory: ((String) -> Void)?
    private let transcript = AIReadingTextView()
    private let reading: AIWorkspaceReadingScrollView
    private var navigationStartOffset: CGFloat?
    private var autoScrollMonitor: Any?
    private let readerSurface = NSView()
    private enum ReadingRegion {
        static let left: CGFloat = 8
        static let rail: CGFloat = 14
    }
    private weak var readingArea: ReadingArea?
    private var searchBar: AIMessageSearchBar?
    private var searchQuery: WindowsOrdinalQuery?
    private var searchMatches: [String] = []
    private var searchIndex = 0
    private var emptyIntro: AIEmptyConversationPrompt?
    private var draftOriginHeader: AIConversationOriginHeader?
    private let foldOverlay = AITurnFoldOverlay()
    private var revisionSurfaces: [String: AIRevisionPanel] = [:]
    private var revisionResizes: [String: Task<Void, Never>] = [:]
    private let composer = AIComposer()
    private let composerLines = AIComposerLineNumbers(scrollView: nil, orientation: .verticalRuler)
    private weak var composerPanel: NSView?
    private weak var composerReferences: AIComposerReferenceRow?
    private weak var composerInnerLine: NSView?
    private weak var composerDivider: NSView?
    private var composerHeight: NSLayoutConstraint?
    private var requestedComposerHeight = AIComposerLineNumbers.defaultEditorHeight
    private var followUps: AIFollowUpQueueView?
    private weak var composerStack: NSStackView?
    private weak var composerRow: NSStackView?
    private var savingFollowUps = false
    private var steeringTurn: String?
    private var canSteer: Bool { steeringTurn != nil }
    private static let steeringHandoff = "引导已保存，等待当前任务交接。"
    private static let convertedSteeringHandoff = "排队消息已转为引导，等待当前任务交接。"
    private var steerDispatches: Set<String> = []
    private var steerReceipts: Set<String> = []
    private let mentions = AIMentionPicker()
    private var projectRoot: String?
    private var mentionContents: [AIMentionCandidate]?
    private var mentionScan: Task<[AIMentionCandidate], Never>?
    private var mentionLookup: Task<Void, Never>?
    private let status = AIComposerNotice(frame: .zero)
    private let contextUsage = AIComposerFooterLabel(labelWithString: "—")
    private let connectionName = AIComposerFooterLabel(labelWithString: "未激活连接")
    private var liveContextUsage: AIContextUsage?
    private var composerFooter: AIComposerFooter?
    private var composerChoicesPopup: AIComposerChoicesPopup?
    private let modelButton = AIComposerKeyboardButton("默认模型", fire: {})
    private let effortButton = AIComposerKeyboardButton("服务端默认", fire: {})
    private var composerCatalog: AIComposerCatalog?
    private var preferencesBusy = false
    private let sendButton = AIComposerIconButton("发送", fire: {})
    private let steerButton = AIComposerIconButton("引导当前任务", fire: {})
    private let queueButton = AIComposerIconButton("排队作为下一轮", fire: {})
    private let stopButton = AIComposerIconButton("停止", fire: {})
    private let addAttachment = AIComposerOptionsButton("添加附件", fire: {})
    private let attachmentsButton = AIComposerCountButton("附件", fire: {})
    private let referencesButton = AIComposerCountButton("引用", fire: {})
    private let currentFileButton = AIComposerCountButton("", fire: {})
    private var currentFile: String?
    private var excludedFile = false
    var activeSource: String? { excludedFile ? nil : currentFile }

    func followSource(_ path: String?) {
        guard currentFile != path else { return }
        currentFile = path
        excludedFile = false
        refreshCurrentFile()
    }

    private func refreshCurrentFile() {
        currentFileButton.isHidden = currentFile == nil
        guard let currentFile else { return }
        let file = (currentFile as NSString).lastPathComponent
        let short = file.count > 18 ? String(file.prefix(9)) + "…" + String(file.suffix(8)) : file
        currentFileButton.title = excludedFile ? "当前文件 +" : short + " ×"
        currentFileButton.toolTip = currentFile
        currentFileButton.setAccessibilityLabel((excludedFile ? "恢复当前文件 " : "移出当前文件 ") + currentFile)
    }
    private lazy var bookmarkShelf: AIBookmarkShelf? = {
        guard !historyOnly else { return nil }
        let shelf = AIBookmarkShelf()
        shelf.workspace = self
        return shelf
    }()
    private let relationButton = AIConversationNavigationButton("会话关系", fire: {})
    private let sourceButton = AIConversationNavigationButton("↑ 上游会话", fire: {})
    private let downstreamButton = AIConversationNavigationButton("↓ 下游会话", fire: {})
    private var downstream: [AIConversationRelation] = []
    private let permissionButton = AIComposerKeyboardButton("只读", fire: {})
    private var visibleReferences: [String: AIReference] = [:]

    func moveConversationFocus(reverse: Bool) -> Bool {
        guard let window, let responder = window.firstResponder, responder !== composer else { return false }
        if bookmarkShelf?.moveFocusInPanel(reverse: reverse, reader: transcript) == true { return true }
        if let target = searchBar?.tabTarget(from: responder, reverse: reverse, reader: transcript, bookmark: bookmarkShelf?.keyboardButton) {
            guard window.makeFirstResponder(target) else { return false }
            (target as? AIItemsFocusable)?.keyboardFocus = true
            return true
        }
        if responder === bookmarkShelf?.keyboardButton && !reverse {
            return window.makeFirstResponder(transcript)
        }
        if responder === transcript {
            // Populated conversations route Tab through their own reading stops.
            guard current?.turns.isEmpty == true, current?.branchAnchor == nil, pendingQuestion == nil else { return false }
            if !reverse { return window.makeFirstResponder(composer) }
            guard let ball = bookmarkShelf?.keyboardButton, window.makeFirstResponder(ball) else { return false }
            (ball as? AIItemsFocusable)?.keyboardFocus = true
            return true
        }
        // Windows visits the composer controls before the navigation dock and bookmark button.
        var controls: [NSView] = [composer, steerButton, queueButton, addAttachment, permissionButton,
                                 referencesButton, attachmentsButton, currentFileButton, modelButton, effortButton, sendButton,
                                 stopButton, relationButton, sourceButton, downstreamButton]
        if let button = bookmarkShelf?.keyboardButton { controls.append(button) }
        let available = controls.filter { !$0.isHiddenOrHasHiddenAncestor && ($0 as? NSControl)?.isEnabled != false }
        guard let index = available.firstIndex(where: { $0 === responder }) else { return false }
        let destination = index + (reverse ? -1 : 1)
        guard available.indices.contains(destination), window.makeFirstResponder(available[destination]) else { return false }
        (available[destination] as? AIItemsFocusable)?.keyboardFocus = true
        return true
    }
    private var bodySpans: [BodySpan] = []
    private var externalPins: [AnswerAnnotationTarget] = []

    func setExternalPins(_ references: [AIReference]) {
        let next = references.compactMap { item -> AnswerAnnotationTarget? in
            guard !item.protected, let number = item.readingNumber, let anchor = item.answerAnchor else { return nil }
            return .init(id: item.id, number: number, anchor: anchor, comment: item.text)
        }
        guard next != externalPins else { return }
        let old = Set(externalPins.map(\.id))
        answerAnnotationTargets.removeAll { old.contains($0.id) }
        externalPins = next
        answerAnnotationTargets += next
        resolveAnswerAnnotations()
        updateFoldOverlay()
    }

    private var answerAnnotationTargets: [AnswerAnnotationTarget] = []
    private var answerAnnotationLocations: [AnswerAnnotationLocation] = []
    private var answerAnnotationButtons: [String: ActionButton] = [:]
    private var bookmarkFlagTargets: [BookmarkFlagTarget] = []
    private var bookmarkFlagLocations: [BookmarkFlagLocation] = []
    private let formulaAssets = AIReadingMath()
    private let pictureAssets = AIReadingPictures()
    private var hasPictures = false
    private var hasReadingFormulas = false
    private let equationPreview = AIEquationPreview()
    private var deferredEquationJump: Task<Void, Never>?
    private var equationDestinations: [String: AIFormulaTarget] = [:]
    private var historicalEquationLinks: [String: AIAnswerFormula] = [:]
    private var liveEquationLinks: [String: AIAnswerFormula] = [:]
    private var formulaRun: Task<Void, Never>?
    private var practicePanels: [String: AIPracticePanel] = [:]
    private weak var practiceUnlockPanel: AIPracticePanel?
    private var practicePlacements: [PracticePlacement] = []
    private var tablePlacements: [TablePlacement] = []
    private var columnPlacements: [(table: AIReadingColumns, range: NSRange)] = []
    private var tableViews: [TableIdentity: AIReadingTable] = [:]
    private var hasDisplayFormulaRows = false
    private var formulaScrollers: [ObjectIdentifier: AIReadingFormulaScrollView] = [:]
    private var formulaHorizontalPositions: [AIFormulaGroup.DisplayRow.PositionKey: CGFloat] = [:]
    private weak var menuReader: AIReadingTextView?
    private var practiceLayout: Task<Void, Never>?
    private var answerSpans: [(id: String, range: NSRange)] = []
    private var replyFooters: [(id: String, range: NSRange)] = []
    private struct ReadingScope: Hashable { let root: String?; let conversation: String }
    private struct ReadingTurnMarker {
        let id: String
        var start: NSRange
        let collapsed: Bool
        let compactGroup: ClosedRange<Int>?
    }
    private var readingMarkers: [ReadingTurnMarker] = []
    private var viewportByConversation: [ReadingScope: AIReadingPosition] = [:]
    private var readingScope: ReadingScope?
    private var pendingViewport: AIReadingPosition?
    private var viewportRestoreTask: Task<Void, Never>?
    private var coldViewportReflow = false
    private var turnMenuAnchor = 0
    private struct AnswerMenuOwner: Hashable { let turn: String; let segment: String }
    private var answerMenusWithReadingLineHeight: Set<AnswerMenuOwner> = []
    private var questionSpans: [(turn: String, range: NSRange, live: Bool)] = []
    private enum SelectionOwner: Hashable {
        case question(String), references(String), answer(String, String?)
    }
    private struct SelectionSpan {
        let owner: SelectionOwner
        var range: NSRange
    }
    private struct ScopedSelection {
        let localRange: NSRange
        let text: String
        let affinity: NSSelectionAffinity
    }
    private var selectionSpans: [SelectionSpan] = []
    private var scopedSelections: [SelectionOwner: ScopedSelection] = [:]
    private var changingReadingStorage = false
    private struct CitationSpan {
        struct Piece {
            var visible: NSRange
            let source: NSRange
            let atomic: Bool
        }

        let turn: String
        let model: AISentQuestion
        var range: NSRange
        var pieces: [Piece]

        func map(_ selection: NSRange, toSource: Bool) -> NSRange? {
            var mapped: NSRange?
            for piece in pieces {
                let from = toSource ? piece.visible : piece.source
                let to = toSource ? piece.source : piece.visible
                let hit = NSIntersectionRange(selection, from)
                guard hit.length > 0 else { continue }
                let result = piece.atomic ? to : NSRange(location: to.location + hit.location - from.location, length: hit.length)
                mapped = mapped.map { NSUnionRange($0, result) } ?? result
            }
            return mapped
        }
    }
    private var citationSpans: [CitationSpan] = []
    private struct FoldLabelPaint {
        let number: CTLine
        let hint: CTLine?
        let focusedHint: CTLine?
    }
    private struct FoldControl {
        let id: String
        let target: NSRange
        let label: NSRange?
        let hint: NSRange?
        var isTimestamp = false
        var paint: FoldLabelPaint?
        var unfoldedScrollAnchor: NSRange?
    }
    private struct FoldFocusSurfaces {
        let primary: AITurnFoldFocusTarget
        var hint: AITurnFoldFocusTarget?
    }
    private var foldControls: [FoldControl] = []
    private var foldedRows: [FoldControl] = []
    private var foldFocusSurfaces: [String: FoldFocusSurfaces] = [:]
    private var idleFoldSurfaces: [AITurnFoldFocusTarget] = []
    private var answerDividers: [(range: NSRange, footer: Bool)] = []
    private struct TurnOrdinal {
        var divider: NSRange? = nil
        let label: String
        var sample: NSRange
    }
    private var turnOrdinals: [TurnOrdinal] = []
    private struct HeadingControl {
        let turnID: String
        let key: String
        var range: NSRange
    }
    private var headingControls: [HeadingControl] = []
    private var hasReadingJoinBaselines = false
    private struct TurnLinkOrigin {
        let turn: String
        let destination: String
        let opensConversation: Bool
        let label: String
        let reader: AIReadingTextView?
        var range: NSRange
    }
    private var turnLinkOrigins: [String: TurnLinkOrigin] = [:]
    private enum InlineStop {
        case heading(turn: String, key: String)
        case reply(String)
        case turnLink(String)
        case activity(String)
        case sentAttachment(String)
    }
    private struct SentAttachmentLink {
        let turn: String
        let index: Int
        let title: String
        let range: NSRange
    }
    private var inlineStop: (conversation: String, target: InlineStop)?
    private var inlineFocus: AIReadingInlineFocus?
    private var sentAttachmentLinks: [String: SentAttachmentLink] = [:]
    private var sentAttachmentPreview: AISentAttachmentPreview?
    private static let foldHintInset = "\u{2003}\u{2003}\u{2003}\u{2003}\u{2002}\u{2002}"

    private struct TableIdentity: Hashable {
        let conversation: String
        let turn: String
        let segment: String
        let sourceOffset: Int
    }

    private struct TablePlacement {
        var offset: Int
        let key: TableIdentity
        let view: AIReadingTable
        var spacerSize: NSSize
        var draftOrigin = false
    }

    private struct PracticePlacement {
        var offset: Int
        let view: NSView
        var size: NSSize
        let reader: AIReadingTextView?
        let followsReadingWidth: Bool
        let stretchesToCell: Bool
        let baselineFromTop: CGFloat?
    }

    private struct BodySpan {
        let turn: String
        let segment: AIAnswerSegment
        var range: NSRange
        let source: NSRange
        var atom = false
        var reader: AIReadingTextView? = nil

        func rawRange(_ visible: NSRange) -> NSRange {
            atom ? source : NSRange(location: source.location + visible.location - range.location, length: visible.length)
        }

        func visibleRange(_ raw: NSRange) -> NSRange {
            atom ? range : NSRange(location: range.location + raw.location - source.location, length: raw.length)
        }
    }

    private struct AnswerAnnotationTarget: Equatable {
        let id: String
        let number: Int
        let anchor: AIAnswerAnchor
        let comment: String
    }

    private struct AnswerAnnotationLocation {
        let id: String
        let number: Int
        let reader: AIReadingTextView
        let offset: Int
    }

    private struct BookmarkFlagTarget: Equatable {
        let id: String
        let anchor: AIAnswerAnchor
        let before: String?
        let after: String?
    }

    private struct BookmarkFlagLocation {
        let reader: AIReadingTextView
        let offset: Int
        var questionStart: Int?
    }
    private var current: AIConversation?
    private var loadingDraft = false
    private var pendingQuestion: String?
    private var acceptedTurnID: String?
    private var acceptedQuestion: AIQuestionCheckpoint?
    private var retryingTurn: String?
    private var practiceProgress: String?
    private var liveReplyText: String?
    private var liveReplyStatus: AILiveReplyStatus?
    private var liveSentStamp: AILiveSentStamp?
    private var retryReplyFooters: [String: AIRetryReplyFooter] = [:]
    private var continuingPractice = false
    private var isSending = false
    private(set) var editsWaitingPracticeDuringSend = false
    private var followsLiveReply = false
    private var readingResize: Task<Void, Never>?
    private var readingLaneRefresh: Task<Void, Never>?
    private var renderedReadingInsets: AIReadingLanes.Insets?
    private var renderedColumnMode: Bool?
    private var renderedColumnWidth: CGFloat = 0
    private var renderedFormulaNumberTabStop: CGFloat?
    private var practiceWidthAnchor: (editor: NSTextView, conversation: String?, range: NSRange, screenY: CGFloat)?
    private var widthReadingOrigin: NSPoint?
    private var holdsColumnTextWidth = false
    private var widthReadingSettle: Task<Void, Never>?
    private enum PendingReadingSegment {
        case text(String)
        case activity(AIActivityRecord, String?)
    }
    private struct ActivityRow {
        let turn: String
        let record: AIActivityRecord
        let live: Bool
        var range: NSRange
    }
    private var activityRows: [String: ActivityRow] = [:]
    private var activityTabStops: [String: [(range: NSRange, activity: String?)]] = [:]
    private var activityFocusAfterLoad: String?
    private var openActivities: [String: AIActivityDetailView] = [:]
    private var activityDetails: [String: String] = [:]
    private var activityLoads: [String: Task<Void, Never>] = [:]
    private var pendingOrder: [String] = []
    private var pendingSegments: [String: PendingReadingSegment] = [:]
    private var pendingRedraw: Task<Void, Never>?
    private var palette = Palette(dark: true)
    private let historyOnly: Bool
    private var historyPage: AIRevisionHistoryPage?
    private var historyRevealPending = false
    private var historyRevealTask: Task<Void, Never>?
    private var preciseHistoryLayout = false
    private var historyScrollTrailing: NSLayoutConstraint?
    private static let historyTrailingReserve: CGFloat = 34
    private var readingPictureLayout: Task<Void, Never>?
    private var readingPictureSurfaces: [ObjectIdentifier: AIReadingPictureSurface] = [:]
    private var readingPicturePool: [AIReadingPictureSurface] = []
    private var answerPictureViewports: [AIAnswerPictureViewport] = []
    private var readingPictureReach: CGFloat = 0
    private var readingPictureStatuses: [ObjectIdentifier: AIReadingPictureStatusCell] = [:]

    override convenience init(frame: NSRect) {
        self.init(frame: frame, historyOnly: false)
    }

    init(frame: NSRect, historyOnly: Bool) {
        self.historyOnly = historyOnly
        self.reading = AIWorkspaceReadingScrollView()
        super.init(frame: frame)
        build()
        formulaAssets.onReady = { [weak self] specs in self?.refreshFormulaAttachments(specs) }
        pictureAssets.onReady = { [weak self] url, asset in self?.refreshPictureAttachments(url, asset: asset) }
        applyTheme(dark: true)
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        stopReadingAutoScroll()
        if newWindow !== window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
            }
            onDismissItems?()
            composerChoicesPopup?.close(restoreAnchor: false)
            equationPreview.close()
        }
        if newWindow == nil { cancelPracticeUnlock() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        monitorReadingAutoScroll()
        if window != nil {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(updateDisplayFormulaSelectionForWindow(_:)), name: name, object: nil)
            }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        stopReadingAutoScroll()
        cancelPracticeUnlock()
        bookmarkShelf?.dismiss()
        equationPreview.close()
        onDismissItems?()
        composerChoicesPopup?.close(restoreAnchor: false)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        monitorReadingAutoScroll()
    }

    private func monitorReadingAutoScroll() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, autoScrollMonitor == nil else { return }
        autoScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            self?.beginReadingAutoScroll(event) == true ? nil : event
        }
    }

    private func stopReadingAutoScroll() {
        (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
        ReadingAutoScroll.stop(in: reading)
        if let autoScrollMonitor { NSEvent.removeMonitor(autoScrollMonitor) }
        autoScrollMonitor = nil
    }

    private func beginReadingAutoScroll(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2, let window, let content = window.contentView,
              !reading.isHiddenOrHasHiddenAncestor else { return false }
        let location: NSPoint
        if event.window === window { location = event.locationInWindow }
        else if event.window == nil, window.isKeyWindow { location = window.convertPoint(fromScreen: event.locationInWindow) }
        else { return false }
        guard reading.contentView.visibleRect.contains(reading.contentView.convert(location, from: nil)) else { return false }
        if formulaScroller(at: location) != nil { return false }
        var target = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
        // Inspect the actual hit path so links and nested controls keep their own input.
        while let view = target, view !== reading {
            if let reader = view as? AIReadingTextView,
               reader.hasLink(at: reader.convert(location, from: nil)) { return false }
            if let text = view as? NSTextView, text.isEditable { return false }
            if let field = view as? NSTextField {
                if field.isEditable { return false }
            } else if (view is NSControl && !(view is AIReadingPictureSurface)) || view is AIPracticeControl {
                return false
            }
            if let nested = view as? NSScrollView {
                let clip = nested.contentView
                if clip.documentRect.width > clip.bounds.width + 0.5 || clip.documentRect.height > clip.bounds.height + 0.5 { return false }
            }
            target = view.superview
        }
        guard target === reading else { return false }
        return ReadingAutoScroll.begin(event, in: reading, profile: .conversation, onFirstMovement: { [weak self] in
            self?.readingScrollBegan()
        })
    }

    func dragScrollTarget(at point: NSPoint, hit: NSView) -> ReadingDragGesture.Target? {
        // Windows installs the chord on the conversation's outer reader.
        // Independent excerpts and the composer have their own input.
        guard !historyOnly, !reading.isHiddenOrHasHiddenAncestor,
              reading.bounds.contains(reading.convert(point, from: nil)) else { return nil }
        var horizontal: NSScrollView?
        var text: AIReadingTextView?
        var ancestor: NSView? = hit
        while let view = ancestor {
            if text == nil { text = view as? AIReadingTextView }
            if horizontal == nil, let scroll = view as? NSScrollView, ReadingDragGesture.Target.overflows(.horizontal, in: scroll) {
                horizontal = scroll
            }
            if view === reading {
                // A wide formula's ink deliberately passes pointer hit testing
                // through to the transcript so right-click and selection work.
                return .init(surface: self, vertical: reading, horizontal: horizontal ?? formulaScroller(at: point), text: text)
            }
            ancestor = view.superview
        }
        return nil
    }

    func readingDragDidMove(finished: Bool) {
        if !finished { reading.resetWheelNavigation() }
        trackReadingNavigation(finished: finished)
    }

    private func formulaScroller(at pointInWindow: NSPoint) -> AIReadingFormulaScrollView? {
        guard !formulaScrollers.isEmpty else { return nil }
        let point = transcript.convert(pointInWindow, from: nil)
        return formulaScrollers.values.first { $0.frame.contains(point) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != bounds.width {
            composerFooter?.refreshSize(panelWidth: newSize.width)
            status.resize(panelWidth: newSize.width)
            if practiceWidthAnchor == nil, let editor = window?.firstResponder as? NSTextView,
               let field = editor.enclosingScrollView?.superview as? AIPracticeMultiline,
               field.isDescendant(of: self), let anchor = practiceReadingAnchor() {
                practiceWidthAnchor = (editor, current?.id, anchor.range, anchor.screenY)
            }
            if !historyOnly, current != nil, practiceWidthAnchor == nil, !followsLiveReply {
                if widthReadingOrigin == nil { widthReadingOrigin = reading.contentView.bounds.origin }
                scheduleWidthReadingSettle()
            }
        }
        super.setFrameSize(newSize)
        updateComposerHeight()
        if widthReadingOrigin != nil { scheduleReadingLaneRefresh() }
    }

    private func updateComposerHeight() {
        guard let composerHeight, bounds.height > 0 else { return }
        let minimum = AIComposerLineNumbers.minimumEditorHeight
        let maximum = max(minimum, bounds.height * 0.65)
        let height = min(max(requestedComposerHeight, minimum), maximum)
        if composerHeight.constant != height { composerHeight.constant = height }
    }

    func applyTheme(dark: Bool) {
        palette = Palette(dark: dark)
        paint(self, palette.editor)
        transcript.backgroundColor = palette.editor
        transcript.applySelectionTheme(palette)
        for table in tableViews.values {
            (table.textView as? AIReadingTextView)?.applySelectionTheme(palette)
        }
        (reading.verticalScroller as? AIReadingScrollbar)?.applyTheme(dark: dark)
        for view in formulaScrollers.values { view.applyTheme(palette) }
        updateDisplayFormulaSelection()
        if historyOnly {
            if let historyPage { displayHistory(historyPage) }
            return
        }
        revisionSurfaces.values.forEach { $0.applyTheme(palette) }
        bookmarkShelf?.applyTheme(palette)
        followUps?.applyTheme(palette)
        searchBar?.applyTheme(palette)
        let paper = composerPaper
        composer.backgroundColor = paper
        if let composerPanel { paint(composerPanel, paper) }
        composerReferences?.paper = paper
        if let composerInnerLine { paint(composerInnerLine, dark ? palette.line : palette.practiceGuide) }
        updateComposerDivider(focused: composerPanelHasFocus)
        composer.textColor = palette.ink
        composer.insertionPointColor = palette.revisionCaret
        let font = AIComposerTypography.font(dark: dark)
        if let viewport = composer.enclosingScrollView as? AIComposerViewport {
            viewport.applyFontMetrics(font)
            viewport.applyRailTheme(dark: dark)
        }
        composer.font = font
        if let storage = composer.textStorage { AIReadingEmoji.styleEditor(storage) }
        var typing = composer.typingAttributes
        typing[.font] = font
        typing[.foregroundColor] = palette.ink
        typing[.paragraphStyle] = composer.defaultParagraphStyle
        composer.typingAttributes = typing
        composerLines.labelFont = font
        composerLines.ink = palette.muted
        composerLines.focusedPaper = EditorPalette(dark: dark).question
        composerLines.paper = paper
        composerLines.needsDisplay = true
        status.ink = palette.chatMuted
        for label in [contextUsage, connectionName] { label.textColor = palette.chatMuted }
        for button in [relationButton, sourceButton, downstreamButton] { button.apply(palette) }
        for button in [sendButton, steerButton, queueButton, stopButton, addAttachment] { button.style(palette) }
        for button in [referencesButton, attachmentsButton, currentFileButton] { button.style(palette) }
        for choice in [permissionButton, modelButton, effortButton] {
            choice.contentTintColor = palette.chatMuted
            choice.hoverColor = palette.composerChoiceHover
        }
        onItemsThemeChanged?()
        if composerChoicesPopup?.isOpen == true { composerChoicesPopup?.updateTheme(dark: dark) }
        renderTranscript(scrollToEnd: false)
    }

    func show(_ notebook: AINotebook?, selectedID: String? = nil, replaceDraft: Bool = true, completingReply: Bool = false,
              preservingReadingTurn: Bool = false) {
        let selected = selectedID ?? notebook?.activeConversationId
        let conversations = notebook?.conversations ?? []
        let next = selected.flatMap { id in conversations.first { $0.id == id } } ?? conversations.first
        let nextScope = next.map { ReadingScope(root: projectRoot, conversation: $0.id) }
        let replacingConversation = nextScope != readingScope
        let transcriptChanged = completingReply || replacingConversation || next?.turns != current?.turns ||
            next?.children != current?.children || next?.branchAnchor != current?.branchAnchor ||
            next?.branchTablePreview != current?.branchTablePreview || next?.showsUnsentBranchOrigin != current?.showsUnsentBranchOrigin
        if replacingConversation {
            minimizedNotes.removeAll()
            fullNotes.removeAll()
            sentAttachmentPreview = nil
            cancelWidthReadingRestore()
            (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
            ReadingAutoScroll.stop(in: reading)
            cancelPracticeUnlock()
            acceptedTurnID = nil
            acceptedQuestion = nil
            retryReplyFooters.removeAll()
            followsLiveReply = false
            openActivities.removeAll()
            activityDetails.removeAll()
            activityLoads.values.forEach { $0.cancel() }
            activityLoads.removeAll()
            activityFocusAfterLoad = nil
            mentions.dismiss()
            equationPreview.close()
        }
        if replacingConversation {
            deferredEquationJump?.cancel()
            formulaHorizontalPositions.removeAll(keepingCapacity: true)
            if let previous = readingScope, let position = snapshotReadingPosition() {
                viewportByConversation[previous] = position
            }
            cancelViewportRestore()
            if current != nil { cancelAnnotation() }
        }
        readingScope = nextScope
        current = next
        // Resolve the newest waiting turn once per notebook update, not on each keystroke.
        waitingTurn = next?.turns.last(where: { $0.form?.state == .waiting })?.id
        hasSelectedReference = next?.references.contains {
            $0.selected && $0.attachmentOnly != true && $0.hasReferenceContent != false
        } == true
        let scrollToEnd = followsLiveReply
        if completingReply { setActivity("", sending: false, redrawTranscript: false) }
        if replacingConversation {
            composerChoicesPopup?.close(restoreAnchor: false)
            answerMenusWithReadingLineHeight.removeAll(keepingCapacity: true)
            selectionSpans.removeAll(keepingCapacity: true)
            scopedSelections.removeAll(keepingCapacity: true)
            transcript.setSelectedRange(NSRange(location: 0, length: 0))
            searchQuery = nil
            searchBar?.clear()
        }
        if searchBar != nil && (replacingConversation || searchQuery != nil) { updateSearchMatches() }
        let annotationTargets = (next?.references.compactMap { reference -> AnswerAnnotationTarget? in
            guard reference.sourceConversationId == next?.id, !reference.protected,
                  let number = reference.readingNumber, let anchor = reference.answerAnchor else { return nil }
            return AnswerAnnotationTarget(id: reference.id, number: number, anchor: anchor, comment: reference.text)
        } ?? []) + externalPins
        let annotationsChanged = annotationTargets != answerAnnotationTargets
        answerAnnotationTargets = annotationTargets
        let bookmarkTargets = next?.bookmarks?.compactMap { bookmark -> BookmarkFlagTarget? in
            guard !bookmark.label.isEmpty, let anchor = bookmark.anchor else { return nil }
            return .init(id: bookmark.id, anchor: anchor, before: bookmark.contextBefore, after: bookmark.contextAfter)
        } ?? []
        let bookmarkFlagsChanged = bookmarkTargets != bookmarkFlagTargets
        bookmarkFlagTargets = bookmarkTargets
        if replacingConversation {
            steerDispatches.removeAll()
            steerReceipts.removeAll()
            liveContextUsage = nil
        }
        showFollowUps(next?.followUps, reset: replacingConversation)
        updateSteeringHandoff()
        referencesButton.title = "引用 · \(next?.references.count ?? 0)"
        let attachmentCount = next?.attachments.reduce(0) { $0 + $1.badgeCount } ?? 0
        attachmentsButton.title = "附件 · \(attachmentCount)"
        permissionButton.title = next?.permission.label ?? "只读"
        permissionButton.toolTip = next?.permission.description
        updateComposerPreferences()
        if replaceDraft || replacingConversation {
            loadingDraft = true
            let draft = next?.draft ?? ""
            if composer.string != draft { replaceComposerText(draft) }
            loadingDraft = false
        }
        if replacingConversation { composer.resetDraftUndo() }
        composer.isEditable = next != nil && !savingFollowUps
        bookmarkShelf?.update(next, liveTurn: bookmarkableLiveTurn)
        updateBranchNavigation(notebook?.conversationRelations ?? [])
        for control in [referencesButton, attachmentsButton, addAttachment] { control.isEnabled = next != nil && !savingFollowUps }
        relationButton.isEnabled = next != nil
        if transcriptChanged {
            renderTranscript(scrollToEnd: scrollToEnd,
                             preservingReadingTurn: (continuingPractice || completingReply || preservingReadingTurn) && !replacingConversation)
            if completingReply, scrollToEnd, !replacingConversation, let divider = turnOrdinals.last?.divider,
               let row = foldTextRect(divider, line: true) {
                let clip = reading.contentView
                scrollReading(to: max(0, row.minY - 5), clip: clip)
            }
        }
        else if annotationsChanged || bookmarkFlagsChanged {
            if annotationsChanged { resolveAnswerAnnotations() }
            if bookmarkFlagsChanged { resolveBookmarkFlags() }
            updateFoldOverlay()
        }
        if replacingConversation {
            pendingViewport = nextScope.flatMap { viewportByConversation[$0] } ?? next?.readingPosition
                ?? .init(turnId: nil, offset: 0, turnOffset: 0)
            scheduleReadingPositionRestore()
        }
        refreshSend()
    }

    func setActivity(_ text: String, sending: Bool, pending: String? = nil, retrying: String? = nil,
                     continuingPractice: Bool = false, redrawTranscript: Bool = true, editWaitingPractice: Bool = false,
                     keepPracticeUnlockNotice: Bool = false) {
        let hadLiveStatus = liveReplyText != nil
        let previousPracticeProgress = practiceProgress
        practiceProgress = sending && continuingPractice && !text.isEmpty ? text : nil
        let acceptedPractice = previousPracticeProgress == nil && practiceProgress != nil
        let inline = sending && !continuingPractice && (pending != nil || retrying != nil || acceptedTurnID != nil)
        let phase = inline ? (text.isEmpty ? "等待 AI 响应" : text) : nil
        updateLiveReplyStatus(phase)
        showNotice(practiceProgress == nil && !inline ? text : "")
        let previousSending = isSending
        if acceptedPractice, let retrying {
            practicePanels[retrying]?.setReplyProgress(practiceProgress, palette: palette)
            if let footer = retryReplyFooters[retrying], let window, window.firstResponder === footer {
                _ = window.makeFirstResponder(window)
            }
        }
        if sending && !previousSending {
            cancelPracticeUnlock(waitingOnly: keepPracticeUnlockNotice)
            if continuingPractice {
                followsLiveReply = retrying == current?.turns.last?.id && readingTailDistance <= 45
            } else {
                followsLiveReply = pending != nil || retrying != nil || readingTailDistance <= 45
            }
        }
        isSending = sending
        if sending != previousSending { liveContextUsage = nil }
        if !sending {
            acceptedTurnID = nil
            acceptedQuestion = nil
        }
        let editWaitingFields = sending && editWaitingPractice
        if previousSending != sending || editsWaitingPracticeDuringSend != editWaitingFields {
            editsWaitingPracticeDuringSend = editWaitingFields
            refreshPracticeEditing()
        }
        if pendingQuestion != pending || retryingTurn != retrying || self.continuingPractice != continuingPractice {
            let finishingPractice = self.continuingPractice && !sending
            pendingQuestion = pending
            retryingTurn = retrying
            self.continuingPractice = continuingPractice
            pendingSegments.removeAll()
            pendingOrder.removeAll()
            pendingRedraw?.cancel()
            pendingRedraw = nil
            // The waiting footer is still in place while the bridge saves the answer.
            let waitingForConfirmation = sending && continuingPractice && practiceProgress == nil &&
                retrying.flatMap { practicePanels[$0]?.replacesAnswerTime } == true
            if redrawTranscript && !waitingForConfirmation {
                renderTranscript(scrollToEnd: followsLiveReply, preservingReadingTurn: finishingPractice)
            }
        } else if redrawTranscript && (acceptedPractice || hadLiveStatus != inline || previousSending != sending && current?.turns.last?.canRetry == true) {
            renderTranscript(scrollToEnd: followsLiveReply)
        }
        bookmarkShelf?.update(current, liveTurn: bookmarkableLiveTurn)
        if !sending {
            followsLiveReply = false
            liveReplyStatus = nil
            liveSentStamp = nil
        }
        composer.isEditable = current != nil && !savingFollowUps
        updateComposerPreferences()
        refreshSend()
    }

    func receive(_ progress: BridgeProgress) {
        if progress.event == "contextUsage" {
            guard isSending, let payload = progress.text, let data = payload.data(using: .utf8),
                  let usage = try? JSONDecoder().decode(AIContextUsage.self, from: data) else { return }
            liveContextUsage = usage
            updateComposerContext()
            return
        }
        switch progress.event {
        case "status":
            if let turn = retryingTurn, continuingPractice, isSending {
                guard let phase = progress.text, !phase.isEmpty, practiceProgress != phase else { return }
                practiceProgress = phase
                guard let panel = practicePanels[turn] else { return }
                panel.setReplyProgress(phase, palette: palette)
                let width = readingLanes.footerWidth
                resizeReplyFooter(panel, width: width, height: panel.fitFooter(width: width))
            } else if liveReplyText != nil, isSending {
                if let phase = progress.text, !phase.isEmpty { updateLiveReplyStatus(phase) }
            } else {
                showNotice(progress.text ?? "")
            }
        case "delta", "activity":
            // Show progress in the original footer until the bridge saves the completed continuation.
            guard !continuingPractice, let id = progress.id else { return }
            if progress.reset == true {
                pendingSegments.removeValue(forKey: id)
                pendingOrder.removeAll { $0 == id }
            } else {
                let previous = pendingSegments[id]
                if previous == nil { pendingOrder.append(id) }
                let text = progress.text ?? ""
                if progress.event == "activity" {
                    let details = (progress.details?.isEmpty == false ? progress.details : text) ?? text
                    let extra = details != text || details.rangeOfCharacter(from: .newlines) != nil
                    let activity = AIActivityRecord(id: id, text: text, displayTime: progress.displayTime ?? "",
                                                    hasDetails: extra, beforeSegmentId: nil)
                    pendingSegments[id] = .activity(activity, extra ? details : nil)
                } else if progress.append == true, case let .text(prefix)? = previous {
                    pendingSegments[id] = .text(prefix + text)
                } else {
                    pendingSegments[id] = .text(text)
                }
            }
            guard pendingRedraw == nil else { return }
            pendingRedraw = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(60))
                    guard let self else { return }
                    pendingRedraw = nil
                    renderTranscript(scrollToEnd: followsLiveReply)
                } catch { return }
            }
        default: break
        }
    }

    private func updateLiveReplyStatus(_ value: String?) {
        guard value != liveReplyText else { return }
        liveReplyText = value
        guard let value, let status = liveReplyStatus else { return }
        let width = readingLanes.footerWidth
        resizeReplyFooter(status, width: width, height: status.fit(value, width: width, palette: palette))
    }

    private func resizeReplyFooter(_ status: NSView, width: CGFloat, height: CGFloat) {
        guard let index = practicePlacements.firstIndex(where: { $0.view === status }),
              abs(practicePlacements[index].size.height - height) >= 0.25,
              let storage = transcript.textStorage else { return }
        let anchor = followsLiveReply ? nil : practiceReadingAnchor()
        updateReadingPlacement(index, width: width, height: height, storage: storage)
        if followsLiveReply { scrollToReadingTail() }
        else if let anchor { restorePracticeReading(anchor.range, screenY: anchor.screenY) }
        schedulePracticeLayout()
    }

    var draft: String { composer.string }

    func setFollowUpsSaving(_ saving: Bool) {
        savingFollowUps = saving
        composer.isEditable = current != nil && !saving
        for control in [referencesButton, attachmentsButton, addAttachment] { control.isEnabled = current != nil && !saving }
        followUps?.setSaving(saving)
        updateComposerPreferences()
        refreshSend()
    }

    func setSteeringTurn(_ turn: String?) {
        guard steeringTurn != turn else { return }
        steeringTurn = turn
        if turn != nil { steerDispatches.removeAll(); steerReceipts.removeAll() }
        updateSteeringRows()
        refreshSend()
    }

    func dispatchingSteer(_ id: String) {
        if steerDispatches.insert(id).inserted { updateSteeringRows() }
    }

    func acceptSteer(_ id: String) {
        if steerReceipts.insert(id).inserted {
            steerDispatches.remove(id)
            updateSteeringRows()
        }
    }

    private func updateSteeringRows() {
        followUps?.setSteering(available: canSteer, dispatching: steerDispatches, accepted: steerReceipts)
        updateSteeringHandoff()
    }

    private var steeringHandoffPending: Bool {
        guard let steeringTurn else { return false }
        return current?.followUps?.items.contains {
            $0.kind == "steer" && $0.targetTurnId == steeringTurn &&
                ($0.state == "pending" || $0.state == "dispatching") && !steerReceipts.contains($0.id)
        } == true
    }

    func showSteeringHandoff(converted: Bool) {
        guard steeringHandoffPending else { return }
        showNotice(converted ? Self.convertedSteeringHandoff : Self.steeringHandoff)
    }

    private func updateSteeringHandoff() {
        if (status.text == Self.steeringHandoff || status.text == Self.convertedSteeringHandoff),
           !steeringHandoffPending { showNotice("") }
    }

    func prepareToRevealNewReply() {
        historyRevealPending = false
        practiceWidthAnchor = nil
        cancelWidthReadingRestore()
        followsLiveReply = true
    }

    func acceptQueuedMessage(_ id: String) {
        prepareToRevealNewReply()
        followUps?.accepted(id)
    }

    func acceptPracticeForms(_ forms: [String: AIPracticeState]) {
        guard !forms.isEmpty else { return }
        current?.applyPracticeForms(forms)
        for (turn, form) in forms {
            practicePanels[turn]?.apply(form, busy: isSending, editWaitingFields: editsWaitingPracticeDuringSend)
        }
    }

    private func refreshPracticeEditing() {
        for turn in current?.turns ?? [] {
            if let form = turn.form {
                practicePanels[turn.id]?.apply(form, busy: isSending, editWaitingFields: editsWaitingPracticeDuringSend)
            }
        }
    }

    func finishEditingQueuedMessage(_ id: String) { followUps?.finishEdit(id) }

    private var bookmarkableLiveTurn: String? {
        guard isSending, retryingTurn == nil, let question = acceptedQuestion, !question.containsReferences,
              let text = pendingQuestion, text == question.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return acceptedTurnID
    }

    func acceptLiveTurn(_ id: String, question: AIQuestionCheckpoint? = nil, redraw: Bool = true) {
        guard isSending, id != acceptedTurnID else { return }
        acceptedTurnID = id
        acceptedQuestion = question
        liveSentStamp?.display(question?.sentTime, palette: palette)
        guard redraw else { return }
        if current?.turns.contains(where: { $0.id == id }) == true ||
            (current?.showsUnsentBranchOrigin == true && hasDisplayFormulaRows) {
            renderTranscript(scrollToEnd: followsLiveReply)
        } else if let question, let sent = question.sentQuestion, pendingQuestion != nil {
            if !insertLiveCitations(sent, for: question, turn: id) {
                renderTranscript(scrollToEnd: followsLiveReply)
            }
        } else if let index = questionSpans.lastIndex(where: { $0.live }) {
            questionSpans[index].turn = id
        }
        bookmarkShelf?.update(current, liveTurn: bookmarkableLiveTurn)
    }

    private func insertLiveCitations(_ sent: AISentQuestion, for checkpoint: AIQuestionCheckpoint, turn: String) -> Bool {
        guard let pendingQuestion, pendingOrder.isEmpty, let storage = transcript.textStorage,
              let ordinal = turnOrdinals.last,
              ordinal.sample.length == pendingQuestion.utf16.count + 1 else { return false }
        let end = practicePlacements.first(where: { $0.view === liveSentStamp })?.offset ?? storage.length
        guard NSMaxRange(ordinal.sample) == end else { return false }
        let textStart = ordinal.sample.location
        let keepPrompt = checkpoint.text == pendingQuestion && !pendingQuestion.isEmpty
        let insertAt = keepPrompt ? textStart + pendingQuestion.utf16.count + 1 : textStart
        var attributes = storage.attributes(at: textStart, effectiveRange: nil)
        attributes[.font] = AIReadingTypography.body
        let citations = NSMutableAttributedString()
        if !keepPrompt, !checkpoint.text.isEmpty {
            citations.append(AIReadingTypography.chatText(checkpoint.text + "\n", attributes: attributes))
        }
        appendSentQuestion(sent, turnID: turn, references: checkpoint.references ?? [],
                           attributes: attributes, metadata: [:], to: citations, at: insertAt)
        let extent = NSRange(location: textStart, length: insertAt + citations.length - textStart)
        if questionSpans.last?.live == true { questionSpans.removeLast() }
        questionSpans.append((turn, extent, true))
        turnOrdinals[turnOrdinals.count - 1].sample.length = extent.length
        // The checkpoint precedes reply text, so only the pending question's tail needs new layout.
        let clip = reading.contentView
        let origin = clip.bounds.origin
        let delta = insertAt + citations.length - end
        for index in practicePlacements.indices where practicePlacements[index].offset >= end {
            practicePlacements[index].offset += delta
        }
        storage.replaceCharacters(in: NSRange(location: insertAt, length: end - insertAt), with: citations)
        if followsLiveReply {
            scrollToReadingTail()
        } else if clip.bounds.origin != origin {
            clip.scroll(to: origin)
            reading.reflectScrolledClipView(clip)
        }
        updateVisibleFormulas()
        return true
    }

    @discardableResult func clearDraft(ifMatching submitted: String) -> Bool {
        guard composer.string.trimmingCharacters(in: .whitespacesAndNewlines) == submitted.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return false }
        loadingDraft = true
        replaceComposerText("")
        composer.resetDraftUndo()
        loadingDraft = false
        refreshSend()
        return true
    }

    private func replaceComposerText(_ text: String) {
        let attributes = composer.typingAttributes
        composer.textStorage?.setAttributedString(AIReadingEmoji.style(text, attributes: attributes))
        composer.typingAttributes = attributes
        composerLines.textChanged()
    }

    // The top bars share fractional edges. The surrounding stack still owns the composer and notices.
    private final class ReadingArea: NSView {
        let navigation: AIBranchNavigationBar
        let surface: NSView
        let region = NSView()
        let scroll: NSScrollView
        var search: AIMessageSearchBar?
        override var isFlipped: Bool { true }

        init(navigation: AIBranchNavigationBar, surface: NSView, scroll: NSScrollView) {
            self.navigation = navigation
            self.surface = surface
            self.scroll = scroll
            super.init(frame: .zero)
            addSubview(navigation)
            addSubview(surface)
            surface.addSubview(region)
            region.setAccessibilityIdentifier("TeXeed.AI.ReadingRegion")
            region.addSubview(scroll)
        }

        required init?(coder: NSCoder) { nil }

        func install(_ bar: AIMessageSearchBar) {
            search = bar
            addSubview(bar, positioned: .below, relativeTo: surface)
        }

        override func layout() {
            super.layout()
            navigation.frame = NSRect(x: 0, y: 0, width: bounds.width, height: AIBranchNavigationBar.height)
            var top = navigation.frame.maxY
            if let search, !search.isHidden {
                search.frame = NSRect(x: 0, y: top, width: bounds.width, height: AIMessageSearchBar.height)
                top = search.frame.maxY
            }
            surface.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
            region.frame = NSRect(x: ReadingRegion.left, y: 0, width: max(0, surface.bounds.width - ReadingRegion.left),
                                  height: surface.bounds.height)
            scroll.frame = NSRect(x: 0, y: 0, width: region.bounds.width, height: max(0, region.bounds.height - 4))
        }
    }

    override func layout() {
        super.layout()
        // Use the navigation guide directly. Auto Layout rounds 35.29 to the backing grid.
        if let shelf = bookmarkShelf {
            let frame = NSRect(x:0, y:0, width:bounds.width, height:max(0,bounds.height - AIBranchNavigationBar.height))
            if shelf.frame != frame { shelf.frame = frame }
        }
    }

    private func build() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        addPinned(root, to: self)
        if !historyOnly {
            let navigation = AIBranchNavigationBar(map: relationButton, upstream: sourceButton, downstream: downstreamButton, bookmarks: bookmarkShelf?.keyboardButton)
            let area = ReadingArea(navigation: navigation, surface: readerSurface, scroll: reading)
            attach(area, to: root)
            readingArea = area
            reading.clipsToBounds = true
            reading.contentView = ReadingClip()
            relationButton.nextKeyView = sourceButton
            sourceButton.nextKeyView = downstreamButton
            downstreamButton.nextKeyView = transcript
            if let shelf = bookmarkShelf { addSubview(shelf) }
        }

        transcript.isEditable = false
        transcript.isRichText = true
        transcript.installInlineButtonChrome()
        transcript.linkTextAttributes = [:]
        transcript.delegate = self
        transcript.usesReadingPointer = true
        transcript.onSelectionVisibilityChange = { [weak self] in self?.updateDisplayFormulaSelection() }
        transcript.answerPointerScope = { [weak self] offset in
            guard let self else { return false }
            return containsReadingOffset(offset, in: answerSpans) { $0.range }
        }
        transcript.headingPointerScope = { [weak self] offset in
            guard let self else { return false }
            return containsReadingOffset(offset, in: headingControls) { $0.range }
        }
        transcript.foldPointerScope = { [weak self] point in self?.foldedControl(at: point) != nil }
        transcript.contextMenu = { [weak self] event in
            guard let self else { return nil }
            if historyOnly { return TeXeedTextContextMenu.atPointer(event.locationInWindow, in: transcript) }
            return answerMenu(event)
        }
        transcript.contextMenuKey = { [weak self] in
            guard let self else { return false }
            return openReadingContextMenu(in: transcript)
        }
        transcript.readingSelectionScope = { [weak self] offset in
            guard let self else { return nil }
            if let span = readingSelectionSpan(at: offset) {
                if case .references = span.owner { return questionRange(at: offset) ?? span.range }
                return span.range
            }
            return questionRange(at: offset)
        }
        transcript.onRevisionCommand = { [weak self] command in
            guard let panel = self?.focusedRevisionPanel else { return false }
            if command == "z" { _ = panel.undo() }
            else { panel.onCommit?() }
            return true
        }
        transcript.onRevisionLockedInsert = { [weak self] before in
            guard let self,
                  let hit = revisionRow(at: transcript.selectedRange().location, in: transcript) else { return false }
            return hit.panel.insertNearLocked(row: hit.row.id, before: before)
        }
        transcript.foldClick = { [weak self] event in
            guard let self else { return false }
            if clickRevisionRow(event) || clickTurnFold(event) { return true }
            guard !historyOnly, event.clickCount == 1,
                  event.modifierFlags.intersection([.control,.shift,.command,.option]).isEmpty else { return false }
            let point = transcript.convert(event.locationInWindow, from: nil)
            // The MarkdownView extends five points to the left of the text.
            guard point.x < readingLanes.textLeading - 5,
                  isReadingText(transcript.characterIndexForInsertion(at: point)) else { return false }
            return window?.makeFirstResponder(reading) == true
        }
        transcript.foldKey = { [weak self] in self?.useFocusedTurnFold() == true }
        transcript.pressHeading = { [weak self] point in self?.pressHeading(at: point) }
        transcript.tabReading = { [weak self] backward in self?.traverseReading(backward: backward) == true }
        transcript.annotationSelected = { [weak self] in
            guard let self else { return }
            menuReader = transcript
            annotateAnswer()
        }
        transcript.annotationCancelled = { [weak self] in self?.cancelAnnotation() }
        transcript.onLayout = { [weak self] in
            self?.schedulePracticeLayout()
            self?.scheduleReadingPictureLayout()
            self?.updateFoldOverlay()
            self?.refreshInlineFocus()
            self?.restoreWidthReadingOrigin()
        }
        transcript.setAccessibilityLabel("AI 回答阅读区")
        transcript.textContainerInset = historyOnly ? NSSize(width: 14, height: 14) : NSSize(width: 4, height: 0)
        transcript.textContainer?.lineFragmentPadding = 0
        transcript.textContainer?.widthTracksTextView = true
        reading.beforeClipWidthChange = { [weak self] in
            guard let self, renderedColumnMode == true, !holdsColumnTextWidth else { return }
            // Keep the old table and text-container widths coherent until the pending
            // layout pass has resized the cells or replaced them with the narrow flow.
            holdsColumnTextWidth = true
            transcript.textContainer?.widthTracksTextView = false
        }
        transcript.layoutManager?.usesFontLeading = false
        transcript.isVerticallyResizable = true
        transcript.autoresizingMask = [.width]
        reading.hasVerticalScroller = true
        reading.verticalScroller = AIReadingScrollbar(axis: .vertical, owner: reading)
        reading.drawsBackground = false
        reading.contentView.postsBoundsChangedNotifications = true
        reading.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(readingSizeChanged),
                                               name: NSView.frameDidChangeNotification, object: reading.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisibleFormulas),
                                               name: NSView.boundsDidChangeNotification, object: reading.contentView)
        transcript.onVerticalNavigation = { [weak self] finished in self?.trackReadingNavigation(finished: finished) }
        transcript.onReadingPointerPress = { [weak self] in self?.cancelViewportRestore() }
        transcript.onFormulaScroll = { [weak self] event in
            guard let self else { return false }
            let pointer = event.window == nil ? window?.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
            guard let pointer else { return false }
            return formulaScroller(at: pointer)?.scrollFormula(with: event) == true
        }
        NotificationCenter.default.addObserver(self, selector: #selector(readingScrollBegan),
                                               name: NSScrollView.willStartLiveScrollNotification, object: reading)
        NotificationCenter.default.addObserver(self, selector: #selector(readingScrollChanged),
                                               name: NSScrollView.didLiveScrollNotification, object: reading)
        reading.documentView = transcript
        reading.setContentHuggingPriority(.defaultLow, for: .vertical)
        readerSurface.setContentHuggingPriority(.defaultLow, for: .vertical)
        if historyOnly {
            attach(readerSurface, to: root)
            reading.translatesAutoresizingMaskIntoConstraints = false
            readerSurface.addSubview(reading)
            let trailing = reading.trailingAnchor.constraint(equalTo: readerSurface.trailingAnchor)
            NSLayoutConstraint.activate([
                reading.leadingAnchor.constraint(equalTo: readerSurface.leadingAnchor), trailing,
                reading.topAnchor.constraint(equalTo: readerSurface.topAnchor),
                reading.bottomAnchor.constraint(equalTo: readerSurface.bottomAnchor)
            ])
            historyScrollTrailing = trailing
        } else {
            reading.setAccessibilityIdentifier("TeXeed.AI.ReadingHistoryScroll")
            reading.scrollerStyle = .legacy
            reading.fixedVerticalRailWidth = ReadingRegion.rail
            reading.reservesVerticalRail = true
        }
        foldOverlay.isHidden = true
        foldOverlay.drawRules = { [weak self] rect in self?.drawTurnFoldLines(in: rect) }
        readerSurface.addSubview(foldOverlay)
        if historyOnly { return }

        let notice = NSView()
        notice.setAccessibilityIdentifier("TeXeed.AI.ComposerNotice")
        notice.isHidden = true
        attach(notice, to: root)
        status.translatesAutoresizingMaskIntoConstraints = false
        notice.addSubview(status)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: notice.leadingAnchor, constant: AIComposerNotice.leftInset),
            status.trailingAnchor.constraint(equalTo: notice.trailingAnchor, constant: -AIComposerNotice.rightInset),
            status.topAnchor.constraint(equalTo: notice.topAnchor, constant: 4),
            status.bottomAnchor.constraint(equalTo: notice.bottomAnchor)
        ])

        // The reference row uses reading space and stays outside the input focus group.
        let references = AIComposerReferenceRow()
        composerReferences = references
        references.clipsToBounds = true
        references.setAccessibilityIdentifier("TeXeed.AI.ComposerBadgesViewport")
        attach(references, to: root)
        let outer = NSView()
        outer.setAccessibilityIdentifier("TeXeed.AI.ComposerOuterLine")
        composerDivider = outer
        currentFileButton.setAccessibilityIdentifier("TeXeed.AI.CurrentFile")
        currentFileButton.isHidden = true
        currentFileButton.fire = { [weak self] in
            guard let self else { return }
            excludedFile.toggle()
            refreshCurrentFile()
        }
        currentFileButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for child in [outer, referencesButton, attachmentsButton, currentFileButton] {
            child.translatesAutoresizingMaskIntoConstraints = false
            references.addSubview(child)
        }
        NSLayoutConstraint.activate([
            references.heightAnchor.constraint(equalToConstant: 32),
            outer.topAnchor.constraint(equalTo: references.topAnchor, constant: 3),
            outer.leadingAnchor.constraint(equalTo: references.leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: references.trailingAnchor),
            outer.heightAnchor.constraint(equalToConstant: 1),
            referencesButton.topAnchor.constraint(equalTo: outer.bottomAnchor, constant: 2),
            referencesButton.leadingAnchor.constraint(equalTo: references.leadingAnchor, constant: 27),
            attachmentsButton.topAnchor.constraint(equalTo: referencesButton.topAnchor),
            attachmentsButton.leadingAnchor.constraint(equalTo: referencesButton.trailingAnchor, constant: 6),
            currentFileButton.topAnchor.constraint(equalTo: referencesButton.topAnchor),
            currentFileButton.leadingAnchor.constraint(equalTo: attachmentsButton.trailingAnchor, constant: 6),
            currentFileButton.trailingAnchor.constraint(lessThanOrEqualTo: references.trailingAnchor, constant: -4)
        ])

        let panel = AIComposerFocusPanel()
        panel.setAccessibilityIdentifier("TeXeed.AI.ComposerPanel")
        panel.onFocus = { [weak self] focused in self?.updateComposerDivider(focused: focused) }
        attach(panel, to: root)
        composerPanel = panel
        let divider = NSView()
        composerInnerLine = divider
        let composerContent = NSStackView()
        composerContent.orientation = .vertical
        composerContent.alignment = .leading
        composerContent.spacing = 0
        for view in [divider, composerContent] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(view)
        }
        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: panel.topAnchor),
            divider.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            composerContent.topAnchor.constraint(equalTo: divider.bottomAnchor),
            composerContent.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 21),
            composerContent.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -15),
            composerContent.bottomAnchor.constraint(equalTo: panel.bottomAnchor)
        ])
        composer.onFocusChanged = { [weak self] focused in
            guard let self, !(window is TeXeedWindow) else { return }
            updateComposerDivider(focused: focused)
        }

        let input = AIComposerViewport()
        let editorArea = NSView()
        input.translatesAutoresizingMaskIntoConstraints = false
        editorArea.addSubview(input)
        NSLayoutConstraint.activate([
            input.topAnchor.constraint(equalTo: editorArea.topAnchor),
            input.bottomAnchor.constraint(equalTo: editorArea.bottomAnchor),
            input.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor),
            input.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor)
        ])
        input.attachRail(to: editorArea)
        composer.isRichText = false
        // TeX punctuation is literal draft content, including quotes, -- and ...
        composer.isAutomaticQuoteSubstitutionEnabled = false
        composer.isAutomaticDashSubstitutionEnabled = false
        composer.isAutomaticTextReplacementEnabled = false
        composer.isAutomaticSpellingCorrectionEnabled = false
        composer.registerForDraggedTypes(composer.registeredDraggedTypes + AIComposer.attachmentDropTypes)
        composer.allowsUndo = true
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = AIComposerLineNumbers.lineHeight
        lines.maximumLineHeight = AIComposerLineNumbers.lineHeight
        composer.defaultParagraphStyle = lines
        composer.textContainerInset = .zero
        composer.isVerticallyResizable = true
        composer.autoresizingMask = [.width]
        composer.delegate = self
        composer.setAccessibilityLabel("AI 对话输入")
        composer.toolTip = "Enter / Shift+Enter 换行；Ctrl+Enter 发送"
        input.attach(composer)
        composerLines.attach(to: composer, in: input)
        steerButton.install(.steer)
        queueButton.install(.enqueue)
        let followUpButtons = NSView()
        followUpButtons.setAccessibilityIdentifier("TeXeed.AI.ComposerActions")
        for button in [steerButton, queueButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            followUpButtons.addSubview(button)
        }
        NSLayoutConstraint.activate([
            followUpButtons.widthAnchor.constraint(equalToConstant: 35),
            steerButton.trailingAnchor.constraint(equalTo: followUpButtons.trailingAnchor, constant: -11),
            steerButton.topAnchor.constraint(equalTo: followUpButtons.topAnchor, constant: 8),
            queueButton.trailingAnchor.constraint(equalTo: steerButton.trailingAnchor),
            queueButton.topAnchor.constraint(equalTo: steerButton.bottomAnchor, constant: 7),
            queueButton.bottomAnchor.constraint(lessThanOrEqualTo: followUpButtons.bottomAnchor)
        ])
        let editor = NSStackView(views: [editorArea, followUpButtons])
        editor.alignment = .top
        editor.spacing = 0
        editor.setAccessibilityIdentifier("TeXeed.AI.ComposerEditor")
        attach(editor, to: composerContent)
        composerStack = composerContent
        composerRow = editor
        let actionHeight = followUpButtons.heightAnchor.constraint(equalTo: editorArea.heightAnchor)
        actionHeight.priority = .defaultHigh
        actionHeight.isActive = true
        mentions.attach(to: self, above: editorArea)
        mentions.onChoose = { [weak self] in self?.insertMention($0) }
        composer.mentionKey = { [weak self] in self?.mentions.handle($0) ?? false }
        composer.endMentions = { [weak self] in self?.mentions.dismiss() }
        let height = editorArea.heightAnchor.constraint(equalToConstant: requestedComposerHeight)
        height.isActive = true
        composerHeight = height
        let resize = AIComposerResizeHandle(frame: .zero)
        resize.setAccessibilityIdentifier("TeXeed.AIComposerResizeHandle")
        resize.setAccessibilityLabel("调整编辑栏高度")
        resize.translatesAutoresizingMaskIntoConstraints = false
        addSubview(resize, positioned: .above, relativeTo: root)
        NSLayoutConstraint.activate([
            resize.topAnchor.constraint(equalTo: editor.topAnchor),
            resize.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            resize.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            resize.heightAnchor.constraint(equalToConstant: 4)
        ])
        resize.onDrag = { [weak self] delta in
            guard let self, let composerHeight else { return }
            requestedComposerHeight = composerHeight.constant + delta
            updateComposerHeight()
            requestedComposerHeight = composerHeight.constant
        }

        contextUsage.font = .systemFont(ofSize: 11)
        connectionName.lineBreakMode = .byTruncatingTail
        connectionName.font = .systemFont(ofSize: 13)
        connectionName.setContentCompressionResistancePriority(.init(249), for: .horizontal)
        contextUsage.setAccessibilityLabel("上下文使用百分比")
        connectionName.setAccessibilityLabel("当前工作区")
        addAttachment.install(.add)
        sendButton.install(.send)
        stopButton.install(.stop)
        for button in [referencesButton, attachmentsButton, modelButton, effortButton, permissionButton] {
            button.font = .systemFont(ofSize: 13)
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        for button in [modelButton, effortButton, permissionButton] {
            button.cell?.lineBreakMode = .byTruncatingTail
        }
        referencesButton.setAccessibilityIdentifier("TeXeed.AI.References")
        attachmentsButton.setAccessibilityIdentifier("TeXeed.AI.Attachments")
        let footer = AIComposerFooter(add: addAttachment, permission: permissionButton,
                                      usage: contextUsage, connection: connectionName,
                                      model: modelButton, effort: effortButton, send: sendButton, stop: stopButton)
        composerFooter = footer
        attach(footer, to: composerContent)
        footer.refreshSize(panelWidth: bounds.width)
        bookmarkShelf?.onOpen = { [weak self] bookmark in self?.openBookmark(bookmark) }
        bookmarkShelf?.onEdit = { [weak self] action in self?.onBookmarkAction?(action) }
        modelButton.setAccessibilityLabel("AI 对话模型")
        effortButton.setAccessibilityLabel("AI 推理强度")
        permissionButton.setAccessibilityLabel("会话权限")
        modelButton.fire = { [weak self] in if let self { onModel?(.model, modelButton) } }
        effortButton.fire = { [weak self] in if let self { onModel?(.effort, effortButton) } }
        modelButton.moveChoice = { [weak self] step in if let self { onAdjacentModel?(.model, modelButton, step) } }
        effortButton.moveChoice = { [weak self] step in if let self { onAdjacentModel?(.effort, effortButton, step) } }
        stopButton.fire = { [weak self] in
            guard let self else { return }
            if let turn = composerWaitingTurn {
                if window?.firstResponder === stopButton, let window { _ = window.makeFirstResponder(window) }
                onPracticeAction?(turn, .cancel)
                return
            }
            guard isSending else { return }
            if continuingPractice, let window, window.firstResponder === stopButton { _ = window.makeFirstResponder(window) }
            onStop?()
        }
        sendButton.toolTip = "发送 · Ctrl+Enter"
        referencesButton.toolTip = nil
        attachmentsButton.toolTip = nil
        sendButton.fire = { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(sendButton)
            send()
        }
        steerButton.fire = { [weak self] in self?.onSteer?() }
        steerButton.toolTip = "引导当前任务"
        steerButton.setAccessibilityLabel("引导当前任务")
        steerButton.setAccessibilityIdentifier("TeXeed.AI.Steer")
        queueButton.fire = { [weak self] in self?.onEnqueue?() }
        queueButton.toolTip = "排队作为下一轮"
        queueButton.setAccessibilityLabel("排队作为下一轮")
        queueButton.setAccessibilityIdentifier("TeXeed.AI.Enqueue")
        composer.submit = { [weak self] in self?.send() }
        composer.addAttachments = { [weak self] in self?.onPasteAttachments?($0) }
        addAttachment.fire = { [weak self] in self?.showAttachmentMenu(event: NSApp.currentEvent, fromContext: false) }
        addAttachment.openContext = { [weak self] in self?.showAttachmentMenu(event: $0, fromContext: true) }
        addAttachment.toolTip = "添加圈点与对话操作"
        addAttachment.setAccessibilityLabel("添加圈点与对话操作")
        attachmentsButton.fire = { [weak self] in if let self { onAttachments?(attachmentsButton) } }
        referencesButton.fire = { [weak self] in if let self { onReferences?(referencesButton) } }
        relationButton.fire = { [weak self] in self?.onRelationships?() }
        permissionButton.fire = { [weak self] in if let self { onPermissions?(permissionButton) } }
        permissionButton.moveChoice = { [weak self] step in if let self { onAdjacentPermission?(permissionButton, step) } }
        sourceButton.toolTip = "返回追问出处"
        sourceButton.fire = { [weak self] in self?.onBranchUpstream?() }
        downstreamButton.fire = { [weak self] in self?.openBranchChildren() }
        updateBranchNavigation([])
        stopButton.isHidden = true
    }

    func addRevisionPanel(_ panel: AIRevisionPanel) {
        let turn = panel.revision.turnId
        focusedRevisionPanel?.focusRenderedParagraph()
        revisionSurfaces[turn] = panel
        composerChoicesPopup?.close(restoreAnchor: false)
        cancelAnnotation()
        panel.applyTheme(palette)
        followsLiveReply = false
        panel.readingTop = { [weak self, weak panel] row in
            guard let self, let panel, revisionSurfaces[turn] === panel else { return nil }
            return revisionTop(turn: panel.revision.turnId, row: row)
        }
        panel.onReadingChange = { [weak self, weak panel] anchor in
            guard let self, let panel, revisionSurfaces[turn] === panel else { return }
            refreshRevision(panel, anchor: anchor)
        }
        panel.onHeightChange = { [weak self, weak panel] in
            if let panel { self?.scheduleRevisionResize(panel) }
        }
        panel.onNotice = { [weak self, weak panel] _ in
            guard let self, let panel, revisionSurfaces[turn] === panel else { return }
            let anchor = focusedRevisionPanel === panel ? panel.visibleAnchor() : nil
            refreshRevision(panel, anchor: anchor)
        }
        panel.onContextMenu = { [weak self] menu, point, anchor in
            self?.showReadingMenu(menu, at: point, in: anchor) ?? false
        }
        panel.onPrepareSourceFocus = { [weak self, weak panel] reveal in
            guard let self, let panel else { return }
            if !reveal {
                if panel.superview !== transcript { placeReadingOverlays(retaining: panel) }
                return
            }
            guard let placement = practicePlacements.first(where: { $0.view === panel }) else { return }
            if panel.superview === transcript, reading.documentVisibleRect.intersects(panel.frame) { return }
            transcript.scrollRangeToVisible(NSRange(location: placement.offset, length: 1))
            placeReadingOverlays()
        }
        panel.onFocusLocked = { [weak self, weak panel] id, atEnd in
            guard let self, let panel, let row = panel.rows.first(where: { $0.id == id }),
                  let range = revisionReadingSpan(turn: panel.revision.turnId, row: row) else { return }
            transcript.scrollRangeToVisible(range)
            window?.makeFirstResponder(transcript)
            let offset = atEnd ? max(range.location, NSMaxRange(range) - 1) : range.location
            transcript.setSelectedRange(NSRange(location: offset, length: 0))
        }
        panel.onDismissSource = { [weak self, weak panel] id in
            guard let self, let panel, let row = panel.rows.first(where: { $0.id == id }),
                  let offset = revisionReadingOffset(turn: panel.revision.turnId, row: row) else { return }
            window?.makeFirstResponder(transcript)
            transcript.setSelectedRange(NSRange(location: offset, length: 0))
        }
        refreshRevision(panel, anchor: panel.takeAnchor())
        panel.focusEditor()
    }

    func removeRevisionPanel(turn: String) {
        guard let panel = revisionSurfaces.removeValue(forKey: turn) else { return }
        revisionResizes.removeValue(forKey: turn)?.cancel()
        panel.removeFromSuperview()
        renderTranscript(scrollToEnd: false)
    }

    func removeRevisionPanels() {
        guard !revisionSurfaces.isEmpty else { return }
        let panels = Array(revisionSurfaces.values)
        revisionSurfaces.removeAll(keepingCapacity: true)
        for resize in revisionResizes.values { resize.cancel() }
        revisionResizes.removeAll(keepingCapacity: true)
        for panel in panels { panel.removeFromSuperview() }
        renderTranscript(scrollToEnd: false)
    }

    private func refreshRevision(_ panel: AIRevisionPanel, anchor: (id: String, top: CGFloat)?) {
        renderTranscript(scrollToEnd: false)
        placeReadingOverlays()
        if let anchor, let row = panel.rows.first(where: { $0.id == anchor.id }) {
            restoreRevisionReading(turn: panel.revision.turnId, row: row, windowTop: anchor.top)
            placeReadingOverlays()
        }
    }

    private func scheduleRevisionResize(_ panel: AIRevisionPanel) {
        let turn = panel.revision.turnId
        guard revisionResizes[turn] == nil else { return }
        revisionResizes[turn] = Task { [weak self, weak panel] in
            guard let self, !Task.isCancelled else { return }
            revisionResizes[turn] = nil
            guard let panel, revisionSurfaces[turn] === panel,
                  let index = practicePlacements.firstIndex(where: { $0.view === panel }),
                  let storage = transcript.textStorage else { return }
            let placement = practicePlacements[index]
            let size = NSSize(width: tableViewportWidth, height: panel.editorHeight)
            guard placement.size != size, placement.offset < storage.length else { return }
            let anchor = panel.visibleAnchor()
            practicePlacements[index].size = size
            let range = NSRange(location: placement.offset, length: 1)
            storage.addAttribute(.attachment, value: spacer(size), range: range)
            placeReadingOverlays()
            if let anchor, let row = panel.rows.first(where: { $0.id == anchor.id }) {
                restoreRevisionReading(turn: panel.revision.turnId, row: row, windowTop: anchor.top)
                placeReadingOverlays()
            }
        }
    }

    private func attach(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func showFollowUps(_ state: AIFollowUpState?, reset: Bool) {
        if let followUps {
            updateSteeringRows()
            followUps.display(state, reset: reset)
            return
        }
        guard state?.items.isEmpty == false || state?.error != nil,
              let stack = composerStack, let row = composerRow,
              let index = stack.arrangedSubviews.firstIndex(where: { $0 === row }) else { return }
        let panel = AIFollowUpQueueView()
        panel.onChange = { [weak self] in self?.onFollowUpAction?($0) }
        stack.insertArrangedSubview(panel, at: index)
        panel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        panel.applyTheme(palette)
        panel.setSaving(savingFollowUps)
        followUps = panel
        updateSteeringRows()
        panel.display(state, reset: reset)
    }

    private var readingTailDistance: CGFloat {
        max(0, transcript.bounds.maxY - reading.documentVisibleRect.maxY)
    }

    private func trackReadingNavigation(finished: Bool) {
        if !finished {
            deferredEquationJump?.cancel()
            historyRevealPending = false
            cancelViewportRestore()
            practiceWidthAnchor = nil
            cancelWidthReadingRestore()
            navigationStartOffset = reading.contentView.bounds.minY
        } else {
            let y = reading.contentView.bounds.minY
            if let before = navigationStartOffset, abs(y - before) > 0.01 {
                onReadingViewportMovement?()
                onReadingPositionChange?()
            }
            navigationStartOffset = y
        }
        if isSending {
            followsLiveReply = finished && readingTailDistance <= 2 &&
                (!continuingPractice || retryingTurn == current?.turns.last?.id)
        }
    }

    @objc private func readingSizeChanged() {
        // Composer height changes can move the reader without changing its scroll origin.
        if !foldOverlay.isHidden && foldOverlay.frame.size != reading.contentSize {
            updateFoldOverlay()
        }
        scheduleReadingPositionRestore()
        if historyRevealPending { revealHistoryRow() }
        if let panel = focusedRevisionPanel, panel.editingRow != nil { scheduleRevisionResize(panel) }
        layoutConversationIntroduction()
        scheduleReadingLaneRefresh()
        if hasDisplayFormulaRows { schedulePracticeLayout() }
        guard followsLiveReply, readingResize == nil else { return }
        readingResize = Task { [weak self] in
            guard let self else { return }
            readingResize = nil
            if followsLiveReply { scrollToReadingTail() }
        }
    }

    private var formulaNumberTabStop: CGFloat {
        // The live WPF formula row ends 65 points before the reading clip's right edge.
        max(130, reading.contentSize.width - (historyOnly ? (preciseHistoryLayout ? 4 : 38) : 65 + readingTextInset))
    }

    private var readingLayoutNeedsRefresh: Bool {
        renderedReadingInsets.map { $0 != readingLanes.insets } == true ||
            renderedFormulaNumberTabStop.map { $0 != formulaNumberTabStop } == true ||
            renderedColumnMode.map { $0 != usesWideColumns || $0 && renderedColumnWidth != answerColumnWidth } == true
    }

    private var answerColumnWidth: CGFloat {
        historyOnly ? max(0, reading.contentSize.width - 2 * readingTextInset) : tableViewportWidth
    }

    private var usesWideColumns: Bool { answerColumnWidth >= AIReadingColumns.minimumLaneWidth }

    private func scheduleReadingLaneRefresh() {
        guard readingLayoutNeedsRefresh || widthReadingOrigin != nil || holdsColumnTextWidth,
              readingLaneRefresh == nil else { return }
        readingLaneRefresh = Task { [weak self] in
            guard let self else { return }
            readingLaneRefresh = nil
            if readingLayoutNeedsRefresh {
                let anchor = followsLiveReply || widthReadingOrigin != nil ? nil : practiceReadingAnchor()
                let switchesColumnMode = renderedColumnMode.map { $0 != self.usesWideColumns } == true
                let previousSource = switchesColumnMode ? anchor.flatMap { self.readingAnchorSource($0.range) } : nil
                if switchesColumnMode || renderedReadingInsets.map({ $0 != self.readingLanes.insets }) == true {
                    if historyOnly, let historyPage { displayHistory(historyPage, preservingViewport: true) }
                    else { renderTranscript(scrollToEnd: followsLiveReply) }
                    if switchesColumnMode { transcript.setSelectedRange(NSRange(location: 0, length: 0)) }
                } else {
                    refreshFormulaNumberTabStops()
                    resizeAnswerColumns()
                }
                releaseColumnTextWidth()
                if let anchor {
                    if let previousSource, let current = visibleAnswerRange(turn: previousSource.0, segment: previousSource.1,
                                                                           source: previousSource.2, in: transcript) {
                        restorePracticeReading(current, screenY: anchor.screenY)
                    } else if previousSource == nil { restorePracticeReading(anchor.range, screenY: anchor.screenY) }
                }
            }
            releaseColumnTextWidth()
            restoreWidthReadingOrigin()
            scheduleReadingPositionRestore()
        }
    }

    private func releaseColumnTextWidth() {
        guard holdsColumnTextWidth else { return }
        holdsColumnTextWidth = false
        transcript.textContainer?.widthTracksTextView = true
    }

    private func readingAnchorSource(_ range: NSRange) -> (String, String, NSRange)? {
        bodySpans.first { $0.reader == nil && NSLocationInRange(range.location, $0.range) }.map {
            ($0.turn, $0.segment.id, $0.rawRange(range))
        }
    }

    private func resizeAnswerColumns() {
        let width = answerColumnWidth
        guard renderedColumnMode == true, renderedColumnWidth != width, let manager = transcript.layoutManager else { return }
        renderedColumnWidth = width
        for placement in columnPlacements {
            placement.table.updateWidth(width)
            manager.invalidateLayout(forCharacterRange: placement.range, actualCharacterRange: nil)
        }
    }

    private func scheduleWidthReadingSettle() {
        widthReadingSettle?.cancel()
        widthReadingSettle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return }
            guard let self else { return }
            restoreWidthReadingOrigin()
            widthReadingOrigin = nil
            widthReadingSettle = nil
        }
    }

    // A width change reflows the transcript at the existing scroll coordinate.
    // Explicit reading input cancels the pending correction rather than being undone by it.
    private func restoreWidthReadingOrigin() {
        guard let widthReadingOrigin else { return }
        let clip = reading.contentView
        let target = clip.constrainBoundsRect(NSRect(origin: widthReadingOrigin, size: clip.bounds.size)).origin
        if abs(target.y - clip.bounds.minY) > 0.25 {
            clip.scroll(to: target)
            reading.reflectScrolledClipView(clip)
        }
    }

    private func cancelWidthReadingRestore() {
        widthReadingOrigin = nil
        widthReadingSettle?.cancel()
        widthReadingSettle = nil
    }

    private func refreshFormulaNumberTabStops() {
        guard let storage = transcript.textStorage else { return }
        let position = formulaNumberTabStop
        renderedFormulaNumberTabStop = position
        let tab = NSTextTab(textAlignment: .right, location: position)
        let text = storage.string as NSString
        var changes: [(NSRange, NSRange, NSParagraphStyle)] = []
        storage.enumerateAttribute(.texeedDisplayFormulaNumber, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value is AIFormulaGroup,
                  let previous = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let paragraph = previous.mutableCopy() as? NSMutableParagraphStyle else { return }
            paragraph.tabStops = [tab]
            changes.append((text.paragraphRange(for: range), range, paragraph))
        }
        guard !changes.isEmpty else { return }
        storage.beginEditing()
        for (line, tag, paragraph) in changes {
            storage.addAttribute(.paragraphStyle, value: paragraph, range: line)
            if let figure = storage.attribute(.attachment, at: line.location, effectiveRange: nil) as? AIReadingDisplayFormulaAttachment {
                let left = max(paragraph.firstLineHeadIndent, paragraph.headIndent)
                storage.addAttribute(.baselineOffset, value: figure.captionOffset(leading: left, right: position), range: tag)
            }
        }
        storage.endEditing()
    }

    @objc private func readingScrollBegan() { trackReadingNavigation(finished: false) }
    @objc private func readingScrollChanged() { trackReadingNavigation(finished: true) }

    private func scrollToReadingTail() {
        cancelViewportRestore()
        practiceWidthAnchor = nil
        cancelWidthReadingRestore()
        guard let storage = transcript.textStorage, storage.length > 0 else { return }
        transcript.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
        let clip = reading.contentView
        var bounds = clip.bounds
        bounds.origin.y = transcript.frame.maxY
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reading.reflectScrolledClipView(clip)
    }

    func configureRevisionHistoryLayout() {
        preciseHistoryLayout = true
        historyScrollTrailing?.constant = -Self.historyTrailingReserve
        transcript.textContainerInset = NSSize(width: 5, height: 0)
        reading.fixedVerticalRailWidth = ReadingRegion.rail
        reading.autohidesScrollers = true
    }

    func displayHistory(_ page: AIRevisionHistoryPage, preservingViewport: Bool = false) {
        let savedOrigin = preservingViewport ? reading.contentView.bounds.origin : .zero
        clearReadingPictureSurfaces()
        clearDisplayFormulaScrollers()
        cancelWidthReadingRestore()
        renderedReadingInsets = nil
        renderedColumnMode = nil
        columnPlacements.removeAll(keepingCapacity: true)
        renderedFormulaNumberTabStop = nil
        ReadingAutoScroll.stop(in: reading)
        equationPreview.close()
        historyPage = page
        hasPictures = false
        hasReadingFormulas = false
        bodySpans.removeAll(keepingCapacity: true)
        headingControls.removeAll(keepingCapacity: true)
        turnLinkOrigins.removeAll(keepingCapacity: true)
        equationDestinations.removeAll(keepingCapacity: true)
        liveEquationLinks.removeAll(keepingCapacity: true)
        historicalEquationLinks.removeAll(keepingCapacity: true)
        tablePlacements.removeAll(keepingCapacity: true)
        for table in tableViews.values { table.removeFromSuperview() }
        tableViews.removeAll(keepingCapacity: true)
        let content = NSMutableAttributedString()
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = AIReadingTypography.lineHeight
        let attributes: [NSAttributedString.Key: Any] = [.font: AIReadingTypography.body,
            .foregroundColor: palette.chatInk, .paragraphStyle: style]
        var headings = [Int](repeating: 0, count: 6)
        appendAnswer(turn: page.turnId, turnNumber: page.turnNumber, headingNumbers: &headings,
                     segment: page.segment, links: [], fields: [], practice: nil, revision: nil,
                     to: content, attributes: attributes)
        if preciseHistoryLayout && hasPictures {
            configurePictureFlowParagraphs(content, in: NSRange(location: 0, length: content.length))
            transcript.layoutManager?.delegate = self
        }
        transcript.textStorage?.setAttributedString(content)
        transcript.setSelectedRange(NSRange(location: 0, length: 0))
        reading.contentView.scroll(to: reading.contentView.constrainBoundsRect(NSRect(origin: savedOrigin, size: reading.contentView.bounds.size)).origin)
        reading.reflectScrolledClipView(reading.contentView)
        historyRevealTask?.cancel()
        historyRevealTask = nil
        historyRevealPending = page.row != nil && !preservingViewport
        revealHistoryRow()
        if historyRevealPending {
            historyRevealTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(90)) }
                catch { return }
                guard let self else { return }
                historyRevealTask = nil
                revealHistoryRow(finish: true)
            }
        }
        updateVisibleFormulas()
    }

    var darkReadingTheme: Bool { palette.dark }

    func focusHistoricalQuote() -> Bool {
        window?.makeFirstResponder(transcript) == true
    }

    func displayHistoricalQuote(_ anchor: AIAnswerAnchor, excerpt: [AIAnswerSelectionPart]?) {
        clearReadingPictureSurfaces()
        transcript.textContainerInset = NSSize(width: 5, height: 0)
        transcript.layoutManager?.delegate = self
        transcript.setAccessibilityIdentifier("TeXeed.AI.CapturedExcerpt.Text")
        reading.setAccessibilityIdentifier("TeXeed.AI.CapturedExcerpt.Scroll")
        reading.autohidesScrollers = true
        reading.fixedVerticalRailWidth = ReadingRegion.rail
        clearDisplayFormulaScrollers()
        cancelWidthReadingRestore()
        renderedReadingInsets = nil
        renderedColumnMode = nil
        columnPlacements.removeAll(keepingCapacity: true)
        renderedFormulaNumberTabStop = nil
        hasPictures = false
        hasReadingFormulas = false
        let quote = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = AIReadingTypography.lineHeight
        let attributes: [NSAttributedString.Key: Any] = [.font: AIReadingTypography.body,
            .foregroundColor: palette.chatInk, .paragraphStyle: paragraph, .texeedReadingJoinBaseline: 18.5 as CGFloat]
        // An ambiguous anchor represents only the literal selection: no version controls,
        // equation numbering or image loading from the rest of the historical turn.
        let fallback = anchor.previewParts ?? [AIAnswerSelectionPart(kind: "text", text: anchor.quote, display: nil, copyTex: nil)]
        for part in excerpt ?? fallback {
            if part.kind == "formula", !part.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let display = part.display == true
                let copy = part.copyTex ?? part.text
                let delimiter = display ? "$$" : "$"
                var style = attributes
                if display { style[.texeedCapturedDisplay] = true }
                appendFormula(.init(source: part.text, display: display), copy: delimiter + copy + delimiter,
                              to: quote, attributes: style, wraps: false)
            } else {
                let literal = part.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                quote.append(AIReadingTypography.chatText(literal, attributes: attributes, emojiRole: .preview))
            }
        }
        transcript.textStorage?.setAttributedString(quote)
        updateVisibleFormulas()
    }

    private func revealHistoryRow(finish: Bool = false) {
        guard historyRevealPending, let page = historyPage, let row = page.row,
              reading.contentSize.height > 0,
              let range = visibleAnswerRange(turn: page.turnId, segment: page.segment.id, source: row.range, in: transcript),
              placementRectangle(range.location, in: transcript) != nil else { return }
        let clip = reading.contentView
        // Calculate the extent of this single saved turn before clamping the
        // explicit jump. A lazy extent can stop at the first line of the target.
        if finish { historyRevealPending = false }
        if let manager = transcript.layoutManager, let container = transcript.textContainer {
            manager.ensureLayout(for: container)
            let textBottom = transcript.textContainerOrigin.y + manager.usedRect(for: container).maxY
            let documentHeight = max(clip.bounds.height, ceil(textBottom + transcript.textContainerInset.height))
            if transcript.frame.height < documentHeight {
                transcript.setFrameSize(NSSize(width: transcript.frame.width, height: documentHeight))
            }
        }
        guard let at = placementRectangle(range.location, in: transcript) else { return }
        let y = preciseHistoryLayout ? at.minY : at.midY
        let target = NSRect(origin: NSPoint(x: 0, y: y - clip.bounds.height / 2), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        reading.reflectScrolledClipView(clip)
    }

    private static func turnSpacing(_ height: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        return NSAttributedString(string: "\n", attributes: [
            .font: AIReadingTypography.body, .paragraphStyle: paragraph, .texeedBranchMarker: true
        ])
    }

    private static let questionTop = turnSpacing(8)
    private static let liveQuestionTop = turnSpacing(16)
    private static let turnBottom = turnSpacing(30)
    private static let answerTop = turnSpacing(2)

    private func renderTranscript(scrollToEnd: Bool, preservingActivity: String? = nil, preservingReadingTurn: Bool = false) {
        let readingTurn = preservingReadingTurn && !scrollToEnd ? snapshotReadingPosition()?.turnId : nil
        let readingTurnY = readingTurn.flatMap { id in
            readingMarkers.first { $0.id == id }.flatMap { foldTextRect($0.start, line: true)?.minY }
        }
        equationPreview.close()
        clearReadingPictureSurfaces()
        clearDisplayFormulaScrollers()
        if scrollToEnd { cancelWidthReadingRestore() }
        transcript.hasAnswerCodeBlocks = false
        transcript.hasAnswerQuotes = false
        transcript.hasAnswerLists = false
        transcript.hasAnswerThematicRules = false
        transcript.hasAnswerStrike = false
        transcript.hasAnswerInlineCode = false
        hasReadingJoinBaselines = false
        updateEmptyIntro()
        let savedOrigin = reading.contentView.bounds.origin
        let savedSelection = transcript.selectedRange()
        let previousSpan = readingSelectionSpan(at: savedSelection.location)
        let previousOwner = previousSpan.flatMap { NSMaxRange(savedSelection) <= NSMaxRange($0.range) ? $0.owner : nil }
        changingReadingStorage = true
        defer { changingReadingStorage = false }
        let activityY = preservingActivity.flatMap { key in
            activityRows[key].flatMap { foldTextRect($0.range, line: true)?.minY }
        }
        let result = NSMutableAttributedString()
        hasPictures = false
        hasReadingFormulas = false
        visibleReferences.removeAll(keepingCapacity: true)
        sentAttachmentLinks.removeAll(keepingCapacity: true)
        turnLinkOrigins.removeAll(keepingCapacity: true)
        bodySpans.removeAll(keepingCapacity: true)
        equationDestinations.removeAll(keepingCapacity: true)
        liveEquationLinks.removeAll(keepingCapacity: true)
        let previousPractice = practicePlacements.map(\.view)
        practicePlacements.removeAll(keepingCapacity: true)
        tablePlacements.removeAll(keepingCapacity: true)
        columnPlacements.removeAll(keepingCapacity: true)
        renderedColumnMode = nil
        let activePractice = Set((current?.turns ?? []).filter { $0.form != nil }.map(\.id))
        practicePanels = practicePanels.filter { activePractice.contains($0.key) }
        answerSpans.removeAll(keepingCapacity: true)
        replyFooters.removeAll(keepingCapacity: true)
        questionSpans.removeAll(keepingCapacity: true)
        selectionSpans.removeAll(keepingCapacity: true)
        citationSpans.removeAll(keepingCapacity: true)
        foldControls.removeAll(keepingCapacity: true)
        readingMarkers.removeAll(keepingCapacity: true)
        foldedRows.removeAll(keepingCapacity: true)
        answerDividers.removeAll(keepingCapacity: true)
        turnOrdinals.removeAll(keepingCapacity: true)
        headingControls.removeAll(keepingCapacity: true)
        activityRows.removeAll(keepingCapacity: true)
        activityTabStops.removeAll(keepingCapacity: true)
        let bodyFont = AIReadingTypography.body
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = AIReadingTypography.lineHeight
        let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: palette.chatInk, .paragraphStyle: style]
        let lanes = readingLanes
        renderedReadingInsets = lanes.insets
        renderedFormulaNumberTabStop = nil
        var answerBody = body
        answerBody[.paragraphStyle] = lanes.paragraph(lineHeight: AIReadingTypography.answerLineHeight)
        var citationBody = body
        citationBody[.paragraphStyle] = lanes.paragraph(lineHeight: AIReadingTypography.lineHeight, track: .question)
        citationBody[.texeedReadingNaturalSelectionHeight] = true
        let ordinalParagraph = lanes.paragraph(lineHeight: AIReadingTypography.lineHeight, track: .question)
        ordinalParagraph.firstLineHeadIndent = 0
        ordinalParagraph.tabStops = [NSTextTab(textAlignment: .left, location: lanes.insets.leading)]
        let metadataLine = NSMutableParagraphStyle()
        metadataLine.minimumLineHeight = 26.5
        let metadata: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: palette.muted, .paragraphStyle: metadataLine]
        var revisionNotice = metadata
        revisionNotice[.paragraphStyle] = lanes.paragraph(lineHeight: AILiveReplyStatus.lineHeight)
        var footerMetadata = metadata
        footerMetadata[.paragraphStyle] = lanes.paragraph(lineHeight: AILiveReplyStatus.lineHeight, track: .footer)
        var turnTimestamp = footerMetadata
        turnTimestamp[.font] = AIReadingTypography.timestamp
        turnTimestamp[.texeedTurnTextLine] = AITurnTextLine.timestamp.rawValue
        var legacyCitation = metadata
        legacyCitation[.paragraphStyle] = lanes.paragraph(lineHeight: 26.5, track: .question)
        let question: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: palette.accent, .paragraphStyle: style]
        func append(_ content: String, _ attributes: [NSAttributedString.Key: Any]) {
            result.append(AIReadingTypography.chatText(content, attributes: attributes))
        }
        func appendQuestionText(_ text: String, from ordinalStart: Int) {
            append(text + "\n", citationBody)
            result.addAttribute(.texeedTurnTextLine, value: AITurnTextLine.question.rawValue,
                                range: NSRange(location: ordinalStart, length: result.length - ordinalStart))
        }
        func appendSelectionSpan(_ owner: SelectionOwner, from start: Int) {
            guard start < result.length else { return }
            selectionSpans.append(.init(owner: owner, range: NSRange(location: start, length: result.length - start)))
        }
        func finishQuestion(compact: Bool) {
            guard compact, result.length > 0 else { return }
            let text = result.mutableString
            let last = text.lineRange(for: NSRange(location: text.length - 1, length: 1))
            let isQuestion = result.attribute(.texeedTurnTextLine, at: last.location, effectiveRange: nil) as? Int == AITurnTextLine.question.rawValue
            let kind: AITurnTextLine = isQuestion ? .lastQuestion : .lastReference
            result.addAttribute(.texeedTurnTextLine, value: kind.rawValue, range: last)
            hasReadingJoinBaselines = true
        }
        func appendOrdinal(_ label: String) -> Int {
            // Keep the ordinal in the accessible text while the overlay paints its ink.
            append(label + "\t", [.font: bodyFont, .foregroundColor: NSColor.clear,
                                  .paragraphStyle: ordinalParagraph, .texeedBranchMarker: true])
            return result.length
        }
        func appendActivity(_ record: AIActivityRecord, turn: String, live: Bool = false, details: String? = nil) {
            let key = turn + "/" + record.id
            var summary = turnTimestamp
            summary[.foregroundColor] = palette.practiceMuted
            summary[.link] = "texeed-activity:" + key
            summary[.underlineStyle] = 0
            let start = result.length
            append(record.text, summary)
            hasReadingJoinBaselines = true
            let range = NSRange(location: start, length: result.length - start)
            activityRows[key] = ActivityRow(turn: turn, record: record, live: live, range: range)
            if range.length > 0 { activityTabStops[turn, default: []].append((range, key)) }
            append("\n", turnTimestamp)
            if let panel = openActivities[key] {
                let width = metadataViewportWidth
                if live { activityDetails[key] = details }
                let content = activityDetails[key]
                let height = panel.display(time: record.displayTime, details: content, palette: palette, width: width)
                appendReadingSpacer(panel, size: NSSize(width: width, height: height), to: result, attributes: footerMetadata)
                append("\n", footerMetadata)
            }
        }
        func appendPending(turn: String) {
            for id in pendingOrder {
                switch pendingSegments[id] {
                case let .text(text):
                    result.append(Self.answerTop)
                    append(text + "\n", answerBody)
                case let .activity(record, details): appendActivity(record, turn: turn, live: true, details: details)
                case nil: break
                }
            }
        }
        func appendLiveReplyStatus() {
            guard let phase = liveReplyText else { return }
            let status = liveReplyStatus ?? AILiveReplyStatus()
            liveReplyStatus = status
            let height = status.fit(phase, width: lanes.footerWidth, palette: palette)
            appendReadingSpacer(status, size: NSSize(width: lanes.footerWidth, height: height),
                                to: result, attributes: footerMetadata)
            append("\n", footerMetadata)
        }
        let dividerStyle = lanes.paragraph(lineHeight: 17, track: .footer)
        dividerStyle.maximumLineHeight = 17
        let frontDividerStyle = lanes.paragraph(lineHeight: 19, track: .footer)
        frontDividerStyle.maximumLineHeight = 19
        let dividerAttachment = spacer(NSSize(width: 1, height: 17))
        let frontDividerAttachment = spacer(NSSize(width: 1, height: 19))
        func appendDivider(footer: Bool = false) {
            let start = result.length
            let style = footer ? dividerStyle : frontDividerStyle
            let rule = NSMutableAttributedString(attributedString: NSAttributedString(attachment: footer ? dividerAttachment : frontDividerAttachment))
            rule.addAttributes([.paragraphStyle: style, .texeedBranchMarker: true], range: NSRange(location: 0, length: 1))
            result.append(rule)
            answerDividers.append((NSRange(location: start, length: 1), footer))
            append("\n", [.paragraphStyle: style, .texeedBranchMarker: true])
        }
        if let anchor = current?.branchAnchor, showingDraftOrigin {
            // TextKit discards spacing before its very first paragraph. Give the
            // separately mounted header one empty visual line, omitted by copy.
            let slot = NSMutableParagraphStyle()
            slot.minimumLineHeight = AIConversationOriginHeader.contentTop - transcript.textContainerOrigin.y
            slot.maximumLineHeight = slot.minimumLineHeight
            append("\n", [.font: bodyFont, .paragraphStyle: slot, .texeedBranchMarker: true])
            let paragraph = NSMutableParagraphStyle()
            let isDisplay = anchor.previewKind == "formula" && anchor.previewSource?.isEmpty == false
            paragraph.minimumLineHeight = AIReadingTypography.lineHeight
            paragraph.firstLineHeadIndent = isDisplay ? 97 : 20
            paragraph.headIndent = paragraph.firstLineHeadIndent
            paragraph.tailIndent = -8
            paragraph.paragraphSpacing = 30
            var source = body
            source[.paragraphStyle] = paragraph
            if let table = current?.branchTablePreview {
                var numbering = [Int](repeating: 0, count: 6)
                appendAnswer(turn: "@draft-origin", turnNumber: 0, headingNumbers: &numbering, segment: table, links: [],
                             fields: [], practice: nil, revision: nil, to: result, attributes: source, draftOrigin: true)
            } else {
                appendQuotedPreview(anchor, to: result, attributes: source, scrollDisplay: true)
            }
        } else if let anchor = current?.branchAnchor, current?.turns.isEmpty == true, pendingQuestion == nil {
            // Older stores can contain a sent timestamp and the retained snapshot
            // without an associated first-turn record.
            var link = metadata
            link[.link] = "texeed-origin"
            link[.foregroundColor] = palette.accent
            append("追问出处  →\n", link)
            appendQuotedPreview(anchor, to: result, attributes: body)
            append("\n\n", body)
        }
        var turnBottomEnd = 0
        func finishTurn() {
            result.append(Self.turnBottom)
            turnBottomEnd = result.length
        }
        var renderedAcceptedTurn = false
        let turns = current?.turns ?? []
        let rows = AITurnFoldLayout(turns.map(\.foldState)).rows
        var foldHintPaint: [String: (normal: CTLine, hovered: CTLine)] = [:]
        for (visibleIndex, row) in rows.enumerated() {
            let number = row.index
            let turn = turns[number]
            let live = isSending && turn.id == acceptedTurnID && retryingTurn == nil
            let turnStartOffset = result.length
            if !turn.foldState.collapsed { result.append(live ? Self.liveQuestionTop : Self.questionTop) }
            readingMarkers.append(.init(id: turn.id, start: NSRange(location: result.length, length: 1),
                                        collapsed: turn.foldState.collapsed, compactGroup: row.compacted ? row.group : nil))
            if turn.foldState.collapsed {
                let start = result.length
                let paragraph = lanes.paragraph(lineHeight: AIReadingTypography.lineHeight, track: .footer)
                paragraph.maximumLineHeight = AIReadingTypography.lineHeight
                let numberPaint = CTLineCreateWithAttributedString(NSAttributedString(string: row.number,
                    attributes: [.font: bodyFont, .foregroundColor: palette.chatHeading]))
                let labelWidth = CGFloat(CTLineGetTypographicBounds(numberPaint, nil, nil, nil))
                let labelLeft = max(lanes.foldedLeading, lanes.textLeading - AIReadingLanes.ordinalGap - labelWidth)
                paragraph.firstLineHeadIndent = labelLeft - readingTextInset
                paragraph.headIndent = paragraph.firstLineHeadIndent
                var labelStyle = question
                labelStyle[.foregroundColor] = NSColor.clear
                labelStyle[.paragraphStyle] = paragraph
                append(row.number, labelStyle)
                let label = NSRange(location: start, length: result.length - start)
                var hint: NSRange?
                var hintPaint: CTLine?
                var focusedHintPaint: CTLine?
                if row.group != nil {
                    var insetStyle = labelStyle
                    insetStyle[.texeedFoldSpacer] = true
                    append(Self.foldHintInset, insetStyle)
                    let hintStart = result.length
                    var hintStyle = metadata
                    hintStyle[.font] = AIReadingTypography.foldHint
                    hintStyle[.paragraphStyle] = paragraph
                    let hintText = row.compacted ? "展开" : "收纳"
                    if let cached = foldHintPaint[hintText] {
                        hintPaint = cached.normal
                        focusedHintPaint = cached.hovered
                    } else {
                        let normal = CTLineCreateWithAttributedString(NSAttributedString(string: hintText,
                            attributes: [.font: AIReadingTypography.foldHint, .foregroundColor: palette.practiceMuted]))
                        let hovered = CTLineCreateWithAttributedString(NSAttributedString(string: hintText,
                            attributes: [.font: AIReadingTypography.foldHint, .foregroundColor: palette.practiceInk]))
                        foldHintPaint[hintText] = (normal, hovered)
                        hintPaint = normal
                        focusedHintPaint = hovered
                    }
                    hintStyle[.foregroundColor] = NSColor.clear
                    append(hintText, hintStyle)
                    hint = NSRange(location: hintStart, length: result.length - hintStart)
                }
                append("\n", labelStyle)
                let control = FoldControl(id: turn.id, target: NSRange(location: start, length: result.length - start),
                                          label: label, hint: hint,
                                          paint: .init(number: numberPaint, hint: hintPaint, focusedHint: focusedHintPaint))
                foldControls.append(control)
                foldedRows.append(control)
                let nextRow = visibleIndex + 1 < rows.count ? rows[visibleIndex + 1] : nil
                let consecutive = nextRow.map { !row.compacted && !$0.compacted && turns[$0.index].foldState.collapsed } ?? false
                if !consecutive {
                    finishTurn()
                }
                continue
            }
            let ordinal = "[\(number + 1)]"
            let ordinalStart = result.length
            let sample = appendOrdinal(ordinal)
            let userText = turn.questionText ?? turn.question
            let liveCitations = live && turn.sentQuestion != nil
            if !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let questionStart = result.length
                if !liveCitations {
                    questionSpans.append((turn.id, NSRange(location: result.length, length: userText.utf16.count), live))
                }
                appendQuestionText(userText, from: ordinalStart)
                if !liveCitations { appendSelectionSpan(.question(turn.id), from: questionStart) }
            }
            let referenceStart = result.length
            if let sentQuestion = turn.sentQuestion {
                appendSentQuestion(sentQuestion, turnID: turn.id, references: turn.references,
                                   attributes: citationBody, metadata: legacyCitation, to: result)
                if liveCitations { questionSpans.append((turn.id, NSRange(location: sample, length: result.length - sample), true)) }
            } else {
                for (idx, reference) in turn.references.enumerated() {
                    let key = "\(turn.id):\(idx)"
                    visibleReferences[key] = reference
                    var link = legacyCitation
                    link[.texeedReadingNaturalSelectionHeight] = true
                    link[.link] = "texeed-reference:" + key
                    link[.foregroundColor] = palette.accent
                    link[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    let snippet = reference.summary.replacingOccurrences(of: "\n", with: " ")
                    if let anchor = reference.answerAnchor {
                        link[.texeedReferenceCopy] = anchor.quote + (reference.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " · " + reference.text)
                        if anchor.previewKind == "formula", anchor.previewSource != nil {
                            appendQuotedPreview(anchor, to: result, attributes: link)
                        } else {
                            append(String(snippet.prefix(120)), link)
                        }
                        if !reference.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            append(" · " + String(reference.text.prefix(120)), link)
                        }
                    } else {
                        append("↗ " + reference.title + (snippet.isEmpty ? "" : " · " + String(snippet.prefix(88))), link)
                    }
                    if reference.citationHistory != nil {
                        var history = legacyCitation
                        history[.link] = "texeed-citation-history:" + key
                        history[.toolTip] = "查看批注时的版本"
                        history[.texeedBranchMarker] = true
                        append("　原文已更新", history)
                    }
                    append("\n", legacyCitation)
                }
                if !turn.attachmentNames.isEmpty { append("附件  " + turn.attachmentNames.joined(separator: "、") + "\n", legacyCitation) }
            }
            if liveCitations { appendSelectionSpan(.question(turn.id), from: sample) }
            else { appendSelectionSpan(.references(turn.id), from: referenceStart) }
            if result.length == sample { append("\n", citationBody) }
            turnOrdinals.append(.init(label: ordinal, sample: NSRange(location: sample, length: result.length - sample)))
            finishQuestion(compact: !live)
            appendSentAttachmentPreview(turn.id, lanes: lanes, to: result, attributes: citationBody)
            let sentStart = result.length
            append(turn.sentTime + "\n", turnTimestamp)
            hasReadingJoinBaselines = true
            foldControls.append(.init(id: turn.id, target: NSRange(location: sentStart, length: turn.sentTime.utf16.count),
                                      label: nil, hint: nil, isTimestamp: true,
                                      unfoldedScrollAnchor: NSRange(location: live ? sample : turnStartOffset, length: 1)))
            let turnStart = result.length
            let accepted = turn.id == acceptedTurnID && retryingTurn == nil
            if accepted || turn.id == retryingTurn && !continuingPractice {
                renderedAcceptedTurn = renderedAcceptedTurn || accepted
                appendPending(turn: turn.id)
                appendLiveReplyStatus()
                finishTurn()
                continue
            }
            let practice = turn.form.map { practicePanel(turn: turn.id, state: $0) }
            var headingNumbers = [Int](repeating: 0, count: 6)
            let editing = revisionSurfaces[turn.id]
            let segments = editing?.revision.userDraft?.segments ?? turn.segments
            func appendAnswerDivider() {
                if !live && !turn.incomplete, let last = turnOrdinals.indices.last, turnOrdinals[last].divider == nil {
                    turnOrdinals[last].divider = NSRange(location: result.length, length: 1)
                }
                appendDivider()
            }
            let process = Dictionary(grouping: turn.activities ?? [], by: \.beforeSegmentId)
            if let note = editing?.notice, !note.isEmpty { append(note + "\n", revisionNotice) }
            for segment in segments {
                for activity in process[segment.id] ?? [] { appendActivity(activity, turn: turn.id) }
                if segment.kind != "text" { appendAnswerDivider() }
                else { result.append(Self.answerTop) }
                let branches = (current?.children ?? []).filter { $0.anchor.turnId == turn.id && ($0.anchor.segmentId == segment.id || segment.linkOffsets?[$0.id] != nil) }
                let links = branches.compactMap { branch -> (Int, AIBranchLink)? in
                    let offset = segment.linkOffsets?[branch.id] ?? self.anchorRange(branch.anchor, in: segment)?.upperBound
                    return offset.map { ($0, branch) }
                }.sorted { $0.0 < $1.0 }
                let fields = turn.form?.blocks.first(where: { $0.segmentId == segment.id })?.fields ?? []
                let answerStart = result.length
                appendAnswer(turn: turn.id, turnNumber: number + 1, headingNumbers: &headingNumbers,
                             collapsedSections: turn.collapsedSections, segment: segment,
                             links: links, fields: fields, practice: practice, revision: editing, to: result, attributes: answerBody)
                if result.length > 0, (result.string as NSString).character(at: result.length - 1) != 10 { append("\n", answerBody) }
                if editing == nil { appendSelectionSpan(.answer(turn.id, segment.id), from: answerStart) }
                if !process.isEmpty, result.length > answerStart {
                    activityTabStops[turn.id, default: []].append((NSRange(location: answerStart, length: result.length - answerStart), nil))
                }
            }
            if segments.isEmpty, editing?.revision.userDraft == nil, !turn.answer.isEmpty {
                appendAnswerDivider()
                let answerStart = result.length
                append(turn.answer + "\n", answerBody)
                appendSelectionSpan(.answer(turn.id, nil), from: answerStart)
                if !process.isEmpty {
                    activityTabStops[turn.id, default: []].append((NSRange(location: answerStart, length: result.length - answerStart), nil))
                }
            }
            for activity in process[nil] ?? [] { appendActivity(activity, turn: turn.id) }
            answerSpans.append((turn.id, NSRange(location: turnStart, length: result.length - turnStart)))
            let replyFooterStart = result.length
            var footerOwnsRule = false
            if let practice, practice.replacesAnswerTime {
                let size = NSSize(width: lanes.footerWidth, height: practice.fitFooter(width: lanes.footerWidth))
                footerOwnsRule = true
                foldControls.append(.init(id: turn.id, target: NSRange(location: result.length, length: 1), label: nil, hint: nil))
                appendReadingSpacer(practice, size: size, to: result, attributes: footerMetadata)
                append("\n", footerMetadata)
            } else {
                let answerStamp = turn.answerTime
                let offersRetry = !historyOnly && !isSending && canRetry(turn)
                let retained = retryReplyFooters[turn.id]
                let drawsFooter = offersRetry || (retained != nil && window?.firstResponder === retained)
                foldControls.append(.init(id: turn.id, target: NSRange(location: result.length,
                    length: drawsFooter ? 1 : answerStamp.utf16.count), label: nil, hint: nil))
                if drawsFooter {
                    footerOwnsRule = true
                    let footer = retained ?? AIRetryReplyFooter(turn: turn.id) { [weak self] view in
                        guard let self, !isSending, !historyOnly,
                              let turn = current?.turns.first(where: { $0.id == view.turn }), canRetry(turn) else { return }
                        window?.makeFirstResponder(view)
                        if turn.form?.state == .retry {
                            onPracticeAction?(view.turn, .retry)
                        } else {
                            onRetry?(view.turn)
                        }
                    }
                    footer.traverse = { [weak self, weak footer] backward in
                        guard let footer else { return false }
                        return self?.traverseReply(footer.turn, backward: backward) == true
                    }
                    footer.toggleFold = { [weak self, weak footer] in
                        guard let self, let footer,
                              let range = replyFooters.first(where: { $0.id == footer.turn })?.range,
                              let control = foldControls.first(where: { $0.id == footer.turn && $0.target.location == range.location })
                        else { return }
                        changeTurnFold(.toggle, id: footer.turn, preserving: control, hintFocus: false)
                    }
                    retryReplyFooters[turn.id] = footer
                    let height = footer.fit(stamp: answerStamp, showRetry: offersRetry, width: lanes.footerWidth, palette: palette)
                    appendReadingSpacer(footer, size: NSSize(width: lanes.footerWidth, height: height), to: result, attributes: footerMetadata)
                    append("\n", footerMetadata)
                } else {
                    append(answerStamp + "\n", turnTimestamp)
                }
            }
            if !footerOwnsRule { appendDivider(footer: true) }
            if replyFooterStart < result.length {
                replyFooters.append((turn.id, NSRange(location: replyFooterStart, length: result.length - replyFooterStart)))
            }
            finishTurn()
        }
        if let pendingQuestion, retryingTurn == nil, !renderedAcceptedTurn {
            result.append(Self.liveQuestionTop)
            let ordinal = "[\(turns.count + 1)]"
            let ordinalStart = result.length
            let sample = appendOrdinal(ordinal)
            let turnID = acceptedTurnID ?? "@pending"
            if let checkpoint = acceptedQuestion, let sentQuestion = checkpoint.sentQuestion {
                if !checkpoint.text.isEmpty { appendQuestionText(checkpoint.text, from: ordinalStart) }
                appendSentQuestion(sentQuestion, turnID: turnID, references: checkpoint.references ?? [],
                                   attributes: citationBody, metadata: legacyCitation, to: result)
                questionSpans.append((turnID, NSRange(location: sample, length: result.length - sample), true))
            } else {
                if !pendingQuestion.isEmpty {
                    questionSpans.append((turnID, NSRange(location: sample, length: pendingQuestion.utf16.count), true))
                }
                appendQuestionText(pendingQuestion, from: ordinalStart)
            }
            turnOrdinals.append(.init(label: ordinal, sample: NSRange(location: sample, length: result.length - sample)))
            appendSentAttachmentPreview(turnID, lanes: lanes, to: result, attributes: citationBody)
            let stamp = liveSentStamp ?? AILiveSentStamp()
            liveSentStamp = stamp
            stamp.display(acceptedQuestion?.sentTime, palette: palette)
            appendReadingSpacer(stamp, size: NSSize(width: lanes.footerWidth, height: AILiveReplyStatus.lineHeight),
                                to: result, attributes: footerMetadata)
            append("\n", footerMetadata)
            appendPending(turn: turnID)
            appendLiveReplyStatus()
            finishTurn()
            hasReadingJoinBaselines = true
        }
        // The last turn already owns a 30-point spacer. A final newline would
        // make TextKit lay out another empty row with the same paragraph style.
        if turnBottomEnd > 0, turnBottomEnd == result.length {
            result.mutableString.replaceCharacters(in: NSRange(location: result.length - 1, length: 1), with: "\u{200B}")
        }
        if let layout = transcript.layoutManager, (layout.delegate != nil) != hasReadingJoinBaselines {
            layout.delegate = hasReadingJoinBaselines ? self : nil
        }
        clearNoteLayout(restoring: false)
        transcript.textStorage?.setAttributedString(result)
        let mounted = Set(practicePlacements.map { ObjectIdentifier($0.view) })
        for view in previousPractice where !mounted.contains(ObjectIdentifier(view)) {
            if let retry = view as? AIRetryReplyFooter, retryReplyFooters[retry.turn] === retry {
                retryReplyFooters.removeValue(forKey: retry.turn)
            }
            view.removeFromSuperview()
        }
        let visibleTables = Set(tablePlacements.map(\.key))
        tableViews = tableViews.filter { key, view in
            if visibleTables.contains(key) { return true }
            view.removeFromSuperview()
            return false
        }
        schedulePracticeLayout()
        if scrollToEnd {
            scrollToReadingTail()
        } else {
            if let previousOwner, savedSelection.length > 0 {
                if let span = selectionSpans.first(where: { $0.owner == previousOwner }),
                   let (range, affinity) = savedReadingSelection(in: span) {
                    transcript.setSelectedRange(range, affinity: affinity, stillSelecting: false)
                } else {
                    transcript.setSelectedRange(NSRange(location: 0, length: 0))
                }
            } else if savedSelection.location <= result.length, NSMaxRange(savedSelection) <= result.length {
                transcript.setSelectedRange(savedSelection)
            }
            let clip = reading.contentView
            var origin = savedOrigin
            if let key = preservingActivity, let row = activityRows[key], let activityY,
               let current = foldTextRect(row.range, line: true)?.minY {
                origin.y += current - activityY
            } else if let readingTurn, let readingTurnY, let marker = readingMarkers.first(where: { $0.id == readingTurn }),
                      let current = foldTextRect(marker.start, line: true)?.minY {
                origin.y += current - readingTurnY
                ensureReadingExtent(through: NSRect(origin: origin, size: clip.bounds.size))
            }
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            reading.reflectScrolledClipView(clip)
        }
        resolveAnswerAnnotations()
        resolveBookmarkFlags()
        refreshInlineFocus()
        updateVisibleFormulas()
    }

    private func toggleActivity(_ key: String) {
        guard let row = activityRows[key] else { return }
        if openActivities.removeValue(forKey: key) != nil {
            activityLoads.removeValue(forKey: key)?.cancel()
            if activityFocusAfterLoad == key { activityFocusAfterLoad = nil }
        } else {
            openActivities[key] = AIActivityDetailView(frame: .zero)
            if row.record.hasDetails, !row.live, activityDetails[key] == nil, let onActivityDetails {
                activityLoads[key] = Task { [weak self] in
                    do {
                        let details = try await onActivityDetails(row.turn, row.record.id)
                        guard !Task.isCancelled, let self, openActivities[key] != nil else { return }
                        activityLoads[key] = nil
                        activityDetails[key] = details
                        if let details { applyActivityDetails(details, for: key) }
                        if activityFocusAfterLoad == key {
                            activityFocusAfterLoad = nil
                            if case .activity(key) = inlineStop?.target, window?.firstResponder === inlineFocus {
                                placeReadingOverlays()
                                _ = openActivities[key]?.focusCode()
                            }
                        }
                    } catch {
                        guard !Task.isCancelled, let self else { return }
                        activityLoads[key] = nil
                        if activityFocusAfterLoad == key { activityFocusAfterLoad = nil }
                        showNotice(error.localizedDescription)
                    }
                }
            }
        }
        renderTranscript(scrollToEnd: false, preservingActivity: key)
    }

    private func applyActivityDetails(_ details: String, for key: String) {
        guard let row = activityRows[key], let panel = openActivities[key],
              let entry = practicePlacements.firstIndex(where: { $0.view === panel }),
              let manager = transcript.layoutManager, let container = transcript.textContainer,
              let storage = transcript.textStorage else { return }
        let clip = reading.contentView
        let origin = transcript.textContainerOrigin
        let firstLine = NSPoint(x: 0, y: max(0, clip.bounds.minY - origin.y))
        guard manager.numberOfGlyphs > 0 else { return }
        let glyph = min(manager.glyphIndex(for: firstLine, in: container), manager.numberOfGlyphs - 1)
        let line = NSRange(location: manager.characterIndexForGlyph(at: glyph), length: 1)
        let previous = foldTextRect(line, line: true)?.minY
        let width = metadataViewportWidth
        let height = panel.display(time: row.record.displayTime, details: details, palette: palette, width: width)
        updateReadingPlacement(entry, width: width, height: height, storage: storage)
        if let previous, let updated = foldTextRect(line, line: true)?.minY, previous != updated {
            var target = clip.bounds
            target.origin.y += updated - previous
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            reading.reflectScrolledClipView(clip)
        }
        schedulePracticeLayout()
    }

    private func updateReadingPlacement(_ index: Int, width: CGFloat, height: CGFloat, storage: NSTextStorage) {
        let size = NSSize(width: width, height: height)
        let range = NSRange(location: practicePlacements[index].offset, length: 1)
        practicePlacements[index].size = size
        let placement = practicePlacements[index]
        storage.addAttribute(.attachment, value: spacer(size, baselineFromTop: placement.baselineFromTop), range: range)
        if let control = placement.view as? AIPracticeControl,
           var feedback = storage.attribute(.texeedTableFieldFeedback, at: range.location,
                                            effectiveRange: nil) as? AIReadingTable.FieldFeedback,
           feedback.width != control.feedbackWidth {
            feedback.width = control.feedbackWidth
            storage.addAttribute(.texeedTableFieldFeedback, value: feedback, range: range)
        }
        if placement.stretchesToCell {
            storage.addAttribute(.texeedTableFieldNaturalWidth, value: size.width, range: range)
        }
    }

    private var showingDraftOrigin: Bool {
        current?.showsUnsentBranchOrigin == true && current?.branchAnchor != nil &&
            acceptedTurnID == nil && pendingQuestion == nil
    }

    private func updateEmptyIntro() {
        let visible = current?.turns.isEmpty == true && current?.branchAnchor == nil &&
            pendingQuestion == nil && retryingTurn == nil
        if visible, emptyIntro == nil {
            let intro = AIEmptyConversationPrompt()
            transcript.addSubview(intro)
            emptyIntro = intro
        }
        if showingDraftOrigin, draftOriginHeader == nil {
            let header = AIConversationOriginHeader { [weak self] in self?.onBranchPreviewReturn?() }
            transcript.addSubview(header)
            draftOriginHeader = header
        }
        emptyIntro?.isHidden = !visible
        draftOriginHeader?.isHidden = !showingDraftOrigin
        layoutConversationIntroduction()
    }

    private func layoutConversationIntroduction() {
        guard !historyOnly, emptyIntro != nil || draftOriginHeader != nil else { return }
        let width = reading.contentSize.width
        guard width > 0 else { return }
        if let emptyIntro, !emptyIntro.isHidden {
            emptyIntro.fit(width: width, palette: palette)
            if transcript.minSize.height != emptyIntro.frame.height {
                transcript.minSize.height = emptyIntro.frame.height
            }
        } else if transcript.minSize.height != 0 {
            transcript.minSize.height = 0
        }
        if let draftOriginHeader, !draftOriginHeader.isHidden { draftOriginHeader.fit(width: width, palette: palette) }
    }

    private func foldTextRect(_ range: NSRange, line: Bool = false, in reader: AIReadingTextView? = nil) -> NSRect? {
        let reader = reader ?? transcript
        guard range.length > 0, let storage = reader.textStorage, NSMaxRange(range) <= storage.length,
              let manager = reader.layoutManager, let container = reader.textContainer else { return nil }
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let rect = line ? manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil) :
            manager.boundingRect(forGlyphRange: glyphs, in: container)
        return rect.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                                   lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                                   in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0, let storage = layoutManager.textStorage else { return false }
        let start = layoutManager.characterIndexForGlyph(at: glyphRange.location)
        guard start < storage.length else { return false }
        if let value = storage.attribute(.texeedTurnTextLine, at: start, effectiveRange: nil) as? Int,
           let kind = AITurnTextLine(rawValue: value) {
            if kind == .timestamp {
                baselineOffset.pointee = AILiveReplyStatus.baseline
                return true
            }
            let adjustsQuestionBaseline = kind != .lastReference && abs(fragment.pointee.height - AIReadingTypography.lineHeight) < 0.01
            if adjustsQuestionBaseline {
                // The question document uses MaxHeight rather than the answer's block line height.
                baselineOffset.pointee = 18
            }
            if kind == .lastQuestion || kind == .lastReference {
                let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                if (storage.string as NSString).character(at: NSMaxRange(characters) - 1) == 10 {
                    // The negative timestamp margin leaves the natural text height of the
                    // last question line. Keep extra height for a taller inline object.
                    if kind == .lastQuestion, adjustsQuestionBaseline {
                        fragment.pointee.size.height = AIReadingTypography.naturalLineHeight
                    } else {
                        fragment.pointee.size.height -= 5
                    }
                    lineFragmentUsedRect.pointee.size.height = min(lineFragmentUsedRect.pointee.height, fragment.pointee.height)
                    return true
                }
            }
            if adjustsQuestionBaseline { return true }
        }
        if let offset = storage.attribute(.texeedPictureFlowBaseline, at: start, effectiveRange: nil) as? CGFloat,
           let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle {
            var top: CGFloat = 0, bottom: CGFloat = 0
            if style.paragraphSpacingBefore != 0 || style.paragraphSpacing != 0 {
                let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: start, length: 1))
                if start == paragraph.location { top = style.paragraphSpacingBefore }
                let chars = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                if NSMaxRange(chars) >= NSMaxRange(paragraph) { bottom = style.paragraphSpacing }
            }
            let height = style.maximumLineHeight + top + bottom
            fragment.pointee.size.height = height
            lineFragmentUsedRect.pointee.size.height = min(lineFragmentUsedRect.pointee.height, height)
            baselineOffset.pointee = top + offset
            return true
        }
        if storage.attribute(.texeedCapturedDisplay, at: start, effectiveRange: nil) != nil,
           let equation = storage.attribute(.attachment, at: start, effectiveRange: nil) as? NSTextAttachment {
            baselineOffset.pointee = equation.bounds.maxY
            return true
        }
        let listBaseline = storage.attribute(.texeedAnswerListBaseline, at: start, effectiveRange: nil) as? CGFloat
        if AIReadingParagraphGaps.layoutInlineLine(layoutManager, storage: storage, start: start,
                                                   math: listBaseline == AIReadingTypography.bodyCharacterBaseline,
                                                   glyphs: glyphRange, fragment: fragment,
                                                   used: lineFragmentUsedRect, baseline: baselineOffset) { return true }
        if (listBaseline != nil || storage.attribute(.texeedQuoteBaseline, at: start, effectiveRange: nil) != nil),
           let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle {
            let opening = style.paragraphSpacingBefore > 0 &&
                (start == 0 || (storage.string as NSString).character(at: start - 1) == 10)
            let top = opening ? style.paragraphSpacingBefore : 0
            if fragment.pointee.height <= AIReadingTypography.lineHeight + top + style.paragraphSpacing + 0.02 {
                baselineOffset.pointee = top + (listBaseline ?? AIReadingQuote.proseBaseline)
                return true
            }
        }
        if abs(fragment.pointee.height - AIReadingTypography.lineHeight) < 0.01 {
            guard let offset = storage.attribute(.texeedReadingJoinBaseline, at: start, effectiveRange: nil) as? CGFloat else { return false }
            baselineOffset.pointee = offset
            return true
        }
        guard storage.attribute(.texeedReadingCodeBaseline, at: start, effectiveRange: nil) != nil else { return false }
        var leading: CGFloat = 0
        if let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle,
           style.paragraphSpacingBefore > 0,
           start == 0 || (storage.string as NSString).character(at: start - 1) == 10 {
            leading = style.paragraphSpacingBefore
        }
        baselineOffset.pointee = leading + AIReadingParagraphGaps.codeBaseline
        return true
    }

    private func readingInkMidline(_ range: NSRange) -> CGFloat? {
        guard let layout = transcript.layoutManager, let storage = transcript.textStorage,
              range.location < storage.length else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        guard glyph < layout.numberOfGlyphs else { return nil }
        var lineGlyphs = NSRange()
        let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        let lineCharacters = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        let sample = NSIntersectionRange(lineCharacters, range)
        let ink = AIReadingTypography.inkBounds(for: storage.attributedSubstring(from: sample))
        let baseline = row.minY + layout.location(forGlyphAt: glyph).y
        return transcript.textContainerOrigin.y + (ink.isEmpty ? row.midY : baseline - ink.midY)
    }

    // The transcript appends markers in text order. Seek past earlier rows
    // without measuring any offscreen glyphs during scrolling or hit testing.
    private func visibleMarkers<T>(_ rows: [T], in visible: NSRange, range: (T) -> NSRange) -> ArraySlice<T> {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(range(rows[mid])) <= visible.location { low = mid + 1 }
            else { high = mid }
        }
        let first = low
        while low < rows.count && range(rows[low]).location < NSMaxRange(visible) { low += 1 }
        return rows[first..<low]
    }

    private func drawTurnFoldLines(in dirty: NSRect) {
        guard !turnOrdinals.isEmpty || !foldedRows.isEmpty || !answerDividers.isEmpty || !bookmarkFlagLocations.isEmpty else { return }
        let visible = visibleCharacters(of: transcript)
        let viewport = reading.documentVisibleRect
        let dirtyInTranscript = dirty.offsetBy(dx: viewport.minX, dy: viewport.minY)
        let lanes = readingLanes
        let leading = lanes.textLeading - viewport.minX
        let footerRight = lanes.footerTrailing - viewport.minX
        let foldedRight = lanes.foldedTrailing - viewport.minX

        palette.chatDivider.setFill()
        for (range, footer) in visibleMarkers(answerDividers, in: visible, range: { $0.range }) {
            guard let row = foldTextRect(range, line: true), dirtyInTranscript.intersects(row) else { continue }
            let y = (footer ? row.maxY - 1 : row.minY + 8) - viewport.minY
            NSRect(x: leading, y: y, width: max(0, footerRight - leading), height: 1).fill()
        }
        for control in visibleMarkers(foldedRows, in: visible, range: { $0.target }) {
            guard let paint = control.paint, let row = foldTextRect(control.target, line: true),
                  dirtyInTranscript.intersects(row) else { continue }
            let guides = foldGuides(paint, lanes: lanes, row: row)
            let x = guides.rule - viewport.minX
            let y = row.midY - viewport.minY - 0.5
            if let hint = guides.hint?.offsetBy(dx: -viewport.minX, dy: 0) {
                if x < hint.minX - 3 { NSRect(x: x, y: y, width: hint.minX - 3 - x, height: 1).fill() }
                let after = hint.maxX + 3
                if after < foldedRight { NSRect(x: after, y: y, width: foldedRight - after, height: 1).fill() }
            } else if x < foldedRight {
                NSRect(x: x, y: y, width: foldedRight - x, height: 1).fill()
            }
        }
        guard let graphics = NSGraphicsContext.current?.cgContext else { return }
        for ordinal in visibleMarkers(turnOrdinals, in: visible, range: { $0.divider ?? $0.sample }) {
            let mark = ordinal.divider ?? NSRange(location: ordinal.sample.location, length: 1)
            guard let row = foldTextRect(mark, line: true), dirtyInTranscript.intersects(row),
                  let midline = ordinal.divider != nil ? row.minY + 8.5 : readingInkMidline(ordinal.sample) else { continue }
            let value = NSAttributedString(string: ordinal.label, attributes: [.font: AIReadingTypography.body,
                                                                                .foregroundColor: palette.chatHeading])
            let line = CTLineCreateWithAttributedString(value)
            let right = leading - AIReadingLanes.ordinalGap
            let x = max(0, right - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            let baseline = midline - viewport.minY + CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).midY
            graphics.saveGState()
            graphics.translateBy(x: x, y: baseline)
            graphics.scaleBy(x: 1, y: -1)
            graphics.textMatrix = .identity
            graphics.textPosition = .zero
            CTLineDraw(line, graphics)
            graphics.restoreGState()
        }
        if !bookmarkFlagLocations.isEmpty {
            AIBookmarkFlagGeometry.draw(bookmarkFlagOrigins(leading: leading, visible: visible),
                                        color: palette.accent, in: dirty, context: graphics)
        }
    }

    private func updateFoldOverlay() {
        let hidden = (turnOrdinals.isEmpty && foldedRows.isEmpty && answerDividers.isEmpty &&
                      answerAnnotationLocations.isEmpty && bookmarkFlagLocations.isEmpty) || reading.isHidden
        if foldOverlay.isHidden != hidden { foldOverlay.isHidden = hidden }
        guard !hidden else { removeFoldSurfaces(keeping: []); return }
        let clip = reading.contentView
        let frame = clip.convert(clip.visibleRect, to: readerSurface)
        if foldOverlay.frame != frame { foldOverlay.frame = frame }
        placeFoldFocusSurfaces()
        if !answerAnnotationLocations.isEmpty || !answerAnnotationButtons.isEmpty { placeAnswerAnnotations() }
        foldOverlay.needsDisplay = true
    }

    private func placeFoldFocusSurfaces() {
        let visible = visibleCharacters(of: transcript)
        let viewport = reading.documentVisibleRect
        let lanes = readingLanes
        let text = transcript.textStorage?.mutableString
        var staying = Set<String>()
        for control in visibleMarkers(foldControls, in: visible, range: { $0.target }) {
            guard control.label != nil || control.isTimestamp,
                  let line = foldTextRect(control.target, line: true), line.maxY > viewport.minY, line.minY < viewport.maxY else { continue }
            staying.insert(control.id)
            let part: AITurnFoldFocusTarget.Part = control.label == nil ? .timestamp : .row
            let primary: AITurnFoldFocusTarget
            var hint: AITurnFoldFocusTarget?
            if let existing = foldFocusSurfaces[control.id], existing.primary.part == part {
                primary = existing.primary
                hint = existing.hint
            } else {
                if let old = foldFocusSurfaces.removeValue(forKey: control.id) { recycleFoldSurfaces(old) }
                primary = foldSurface(part, turnID: control.id)
                foldOverlay.addSubview(primary, positioned: .below, relativeTo: nil)
            }
            let leading = part == .row ? lanes.foldedLeading : lanes.textLeading
            let trailing = part == .row ? lanes.foldedTrailing : lanes.footerTrailing
            let sourceFrame = NSRect(x: leading, y: line.minY, width: max(1, trailing - leading), height: line.height)
            let targetFrame = transcript.convert(sourceFrame, to: foldOverlay)
            if primary.frame != targetFrame { primary.frame = targetFrame }
            let guides = control.paint.map { foldGuides($0, lanes: lanes, row: line) }
            if let paint = control.paint, let guides {
                primary.paint(paint.number, origin: NSPoint(x: guides.number - leading, y: 20.8125))
            }
            if let text, NSMaxRange(control.target) <= text.length {
                if let label = control.label {
                    primary.describe(text.substring(with: label) + " 已折叠", help: "双击或按 Enter、空格展开")
                } else {
                    primary.describe(text.substring(with: control.target), help: "双击或按 Enter、空格收起这一轮")
                }
            }
            if let hintText = control.hint, let box = guides?.hint, let paint = control.paint {
                if hint == nil {
                    let child = foldSurface(.hint, turnID: control.id)
                    primary.addSubview(child)
                    hint = child
                }
                if let hint {
                    let caption = text?.substring(with: hintText) ?? ""
                    hint.describe(caption, help: caption == "收纳" ? "双击收纳这段连续折叠" : "双击展开为逐条折叠")
                    let local = transcript.convert(box, to: primary)
                    if hint.frame != local { hint.frame = local }
                    hint.paint(paint.hint, hoverLine: paint.focusedHint, hoverColor: palette.composerChoiceHover,
                               origin: NSPoint(x: 8, y: 18.8625))
                }
            } else if let old = hint {
                recycleFoldSurface(old)
                hint = nil
            }
            foldFocusSurfaces[control.id] = FoldFocusSurfaces(primary: primary, hint: hint)
        }
        removeFoldSurfaces(keeping: staying)
    }

    private func foldGuides(_ paint: FoldLabelPaint, lanes: AIReadingLanes, row: NSRect)
        -> (number: CGFloat, rule: CGFloat, hint: NSRect?) {
        let labelWidth = CGFloat(CTLineGetTypographicBounds(paint.number, nil, nil, nil))
        let gap = AIReadingLanes.ordinalGap
        let rule = max(lanes.textLeading, lanes.foldedLeading + labelWidth + gap)
        let hint = paint.hint.map { line in
            NSRect(x: rule + 4 * AIReadingTypography.bodySize + 3, y: row.minY,
                   width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + 16, height: row.height)
        }
        return (rule - gap - labelWidth, rule, hint)
    }

    private func foldSurface(_ part: AITurnFoldFocusTarget.Part, turnID: String) -> AITurnFoldFocusTarget {
        if let index = idleFoldSurfaces.lastIndex(where: { $0.part == part }) {
            let surface = idleFoldSurfaces.remove(at: index)
            surface.turnID = turnID
            surface.resetHover()
            return surface
        }
        let surface = AITurnFoldFocusTarget(part)
        surface.turnID = turnID
        surface.isAvailable = { [weak self] in self?.transcript.annotationMarking == false }
        surface.forwardWheel = { [weak self] in self?.transcript.scrollWheel(with: $0) }
        surface.focusScroll = { [weak self] in
            guard let self else { return }
            _ = window?.makeFirstResponder(reading)
        }
        surface.actionForFold = { [weak self, weak surface] focused in
            guard let self, let surface, let control = foldControls.first(where: {
                $0.id == surface.turnID && ($0.label != nil || $0.isTimestamp)
            }) else { return }
            changeTurnFold(surface.part == .hint ? .group : .toggle, id: control.id,
                           preserving: control, hintFocus: surface.part == .hint, nativeFocus: focused)
        }
        surface.tabToReading = { [weak self, weak surface] backward in
            guard let self, let surface, let window else { return false }
            if surface.part == .timestamp {
                if !backward, let moved = traverseActivityStops(turn: surface.turnID, from: nil, backward: false) { return moved }
                let range = backward ? questionSpans.first(where: { $0.turn == surface.turnID })?.range
                    : answerFocusRange(turn: surface.turnID)
                if let range { return focusReadingText(at: range, reveal: true) }
            }
            return window.makeFirstResponder(transcript)
        }
        return surface
    }

    private func removeFoldSurfaces(keeping visible: Set<String>) {
        for id in Array(foldFocusSurfaces.keys) where !visible.contains(id) {
            guard let entry = foldFocusSurfaces[id] else { continue }
            if !foldOverlay.isHidden, let responder = window?.firstResponder as? NSView,
               responder === entry.primary || responder.isDescendant(of: entry.primary),
               foldControls.contains(where: {
                   $0.id == id && (entry.primary.part == .row ? $0.label != nil : $0.isTimestamp)
               }) {
                entry.primary.frame.origin.y = -entry.primary.frame.height - 1
                continue
            }
            foldFocusSurfaces.removeValue(forKey: id)
            recycleFoldSurfaces(entry)
        }
    }

    private func recycleFoldSurfaces(_ entry: FoldFocusSurfaces) {
        if let hint = entry.hint { recycleFoldSurface(hint) }
        recycleFoldSurface(entry.primary)
    }

    private func recycleFoldSurface(_ view: AITurnFoldFocusTarget) {
        if let window, window.firstResponder === view { _ = window.makeFirstResponder(transcript) }
        view.removeFromSuperview()
        if idleFoldSurfaces.count < 24 { idleFoldSurfaces.append(view) }
    }

    private func resolveBookmarkFlags() {
        bookmarkFlagLocations.removeAll(keepingCapacity: true)
        guard !bookmarkFlagTargets.isEmpty else { return }
        let answerTurns = Set(bookmarkFlagTargets.lazy.filter { !$0.anchor.segmentId.hasPrefix("@question:") }.map { $0.anchor.turnId })
        let spans = Dictionary(grouping: bodySpans.lazy.filter { answerTurns.contains($0.turn) }, by: \.turn)
        var hashes: [String: String] = [:]
        var legacy: [String: AILegacyReadingAnchor] = [:]
        for target in bookmarkFlagTargets {
            let anchor = target.anchor
            if anchor.segmentId.hasPrefix("@question:") {
                guard let offset = questionFlagOffset(target, hashes: &hashes) else { continue }
                let questionStart = turnOrdinals.first { NSLocationInRange(offset, $0.sample) }?.sample.location
                bookmarkFlagLocations.append(.init(reader: transcript, offset: offset, questionStart: questionStart))
                continue
            }
            guard let turnSpans = spans[anchor.turnId] else { continue }
            let owner = "bookmark:" + target.id
            let linked = turnSpans.first { $0.segment.linkOffsets?[owner] != nil }?.segment
            guard let segment = linked ?? turnSpans.first(where: { $0.segment.id == anchor.segmentId })?.segment else { continue }
            let raw: NSRange?
            if let end = linked?.linkOffsets?[owner] {
                let exact = anchorRange(anchor, in: segment, owner: owner, context: (target.before, target.after))
                if let exact, NSMaxRange(exact) == end { raw = exact }
                else {
                    let length = segment.text.utf16.count
                    raw = length > 0 && end >= 0 && end <= length
                        ? NSRange(location: min(max(0, end - 1), length - 1), length: 1) : nil
                }
            } else if anchor.revision == segment.revision {
                raw = anchorRange(anchor, in: segment, owner: owner, context: (target.before, target.after))
            } else if bookmarkSourceMatches(anchor.revision, text: segment.text,
                                            key: anchor.turnId + "/" + segment.id, hashes: &hashes) {
                raw = legacyAnchorRange(anchor, in: segment, context: (target.before, target.after), cache: &legacy)
            } else { raw = nil }
            guard let raw, let span = turnSpans.first(where: {
                $0.segment.id == segment.id && NSLocationInRange(raw.location, $0.source)
            }) else { continue }
            let offset = span.visibleRange(NSIntersectionRange(raw, span.source)).location
            bookmarkFlagLocations.append(.init(reader: span.reader ?? transcript, offset: offset))
        }
    }

    private func questionFlagOffset(_ target: BookmarkFlagTarget, hashes: inout [String: String]) -> Int? {
        let anchor = target.anchor
        let offset = anchor.textOffset ?? anchor.offset
        let citation = citationSpans.first {
            $0.turn == anchor.turnId && $0.model.segmentId == anchor.segmentId &&
                $0.model.revision.caseInsensitiveCompare(anchor.revision) == .orderedSame
        }
        if let citation {
            let source = citation.model.text as NSString
            guard let range = AIBookmarkFlagGeometry.quoteRange(anchor.quote, in: source, preferred: offset,
                                                                before: target.before, after: target.after) else { return nil }
            return citation.map(range, toSource: false)?.location
        }
        guard anchor.segmentId == "@question:0",
              let scope = questionSpans.first(where: { $0.turn == anchor.turnId })?.range,
              let text = transcript.textStorage?.attributedSubstring(from: scope).string,
              bookmarkSourceMatches(anchor.revision, text: text, key: anchor.turnId + "/@question:0", hashes: &hashes),
              let range = AIBookmarkFlagGeometry.quoteRange(anchor.quote, in: text as NSString, preferred: offset,
                                                           before: target.before, after: target.after) else { return nil }
        return scope.location + range.location
    }

    private func bookmarkSourceMatches(_ revision: String, text: String, key: String, hashes: inout [String: String]) -> Bool {
        let hash = hashes[key] ?? SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        hashes[key] = hash
        return revision.caseInsensitiveCompare(hash) == .orderedSame
    }

    private func legacyAnchorRange(_ anchor: AIAnswerAnchor, in segment: AIAnswerSegment, owner: String? = nil,
                                   context: (String?, String?)? = nil,
                                   cache: inout [String: AILegacyReadingAnchor]) -> NSRange? {
        if anchor.previewKind == "image" || anchor.quote.hasPrefix("[图片]") {
            return anchorRange(anchor, in: segment, owner: owner, context: context)
        }
        let key = anchor.turnId + "/" + segment.id
        if cache[key] == nil { cache[key] = AILegacyReadingAnchor(segment) }
        return cache[key]?.range(anchor, context: context)
    }

    private func bookmarkFlagOrigins(leading: CGFloat, visible: NSRange) -> [CGPoint] {
        var positions: [CGPoint] = []
        for item in bookmarkFlagLocations {
            let reader = item.reader
            if reader === transcript {
                guard NSLocationInRange(item.offset, visible) else { continue }
            } else if reader.window == nil { continue }
            guard let glyph = placementRectangle(item.offset, in: reader), !glyph.isEmpty else { continue }
            let rectangle = reader.convert(glyph, to: foldOverlay)
            let besideOrdinal: Bool
            if let questionStart = item.questionStart,
               let first = foldTextRect(NSRange(location: questionStart, length: 1), line: true),
               let row = foldTextRect(NSRange(location: item.offset, length: 1), line: true) {
                besideOrdinal = abs(first.minY - row.minY) < 0.5
            } else { besideOrdinal = false }
            let position = AIBookmarkFlagGeometry.origin(textLeading: leading, glyphTop: rectangle.minY,
                                                        besideOrdinal: besideOrdinal)
            if position.y + 14 > foldOverlay.bounds.minY && position.y < foldOverlay.bounds.maxY {
                positions.append(position)
            }
        }
        return AIBookmarkFlagGeometry.unique(positions)
    }

    private func resolveAnswerAnnotations() {
        answerAnnotationLocations.removeAll(keepingCapacity: true)
        guard !answerAnnotationTargets.isEmpty else {
            clearNoteLayout(restoring: true)
            for button in answerAnnotationButtons.values { button.removeFromSuperview() }
            answerAnnotationButtons.removeAll()
            return
        }
        let turns = Set(answerAnnotationTargets.map { $0.anchor.turnId })
        let spans = Dictionary(grouping: bodySpans.lazy.filter { turns.contains($0.turn) }, by: \.turn)
        var windowsRevisions: [String: String] = [:]
        var legacy: [String: AILegacyReadingAnchor] = [:]
        for target in answerAnnotationTargets {
            let anchor = target.anchor
            guard let turnSpans = spans[anchor.turnId],
                  let segment = turnSpans.first(where: { $0.segment.id == anchor.segmentId })?.segment else { continue }
            let rawRange: NSRange?
            if anchor.revision == segment.revision {
                rawRange = anchorRange(anchor, in: segment)
            } else {
                guard bookmarkSourceMatches(anchor.revision, text: segment.text, key: anchor.turnId + "/" + segment.id,
                                            hashes: &windowsRevisions) else { continue }
                rawRange = legacyAnchorRange(anchor, in: segment, cache: &legacy)
            }
            guard let raw = rawRange else { continue }
            let matching = turnSpans.filter { $0.segment.id == segment.id && NSIntersectionRange($0.source, raw).length > 0 }
            guard let span = matching.first(where: { $0.reader != nil && NSLocationInRange(raw.location, $0.source) })
                    ?? matching.first else { continue }
            let offset = span.visibleRange(NSIntersectionRange(span.source, raw)).location
            answerAnnotationLocations.append(.init(id: target.id, number: target.number, reader: span.reader ?? transcript, offset: offset))
        }
        layoutNotes()
    }

    private var minimizedNotes = Set<String>()
    private var fullNotes = Set<String>()
    private var noteWidth: CGFloat = 0
    private var noteStyles: [(range: NSRange, style: NSParagraphStyle)] = []
    private struct NotePlacement {
        let item: AnswerAnnotationTarget
        let paragraph: NSRange
        let offset: CGFloat
        let side: Bool
        let display: AnswerNote.Display
        var view: AnswerNote?
    }
    private var notes: [NotePlacement] = []
    private var adjustingNotes = false

    private func clearNoteLayout(restoring: Bool) {
        guard !notes.isEmpty else { return }
        for note in notes { note.view?.removeFromSuperview() }
        notes.removeAll()
        if restoring, let storage = transcript.textStorage {
            storage.beginEditing()
            for part in noteStyles where NSMaxRange(part.range) <= storage.length {
                storage.addAttribute(.paragraphStyle, value: part.style, range: part.range)
            }
            storage.endEditing()
        }
        noteStyles.removeAll()
    }

    private func toggleNote(_ id: String, full: Bool) {
        if full {
            if !fullNotes.insert(id).inserted { fullNotes.remove(id) }
        } else if !minimizedNotes.insert(id).inserted { minimizedNotes.remove(id) }
        layoutNotes()
        updateFoldOverlay()
    }

    // Reserve space only in paragraphs carrying a note. Controls remain outside
    // the text storage, so copying and source offsets stay unchanged.
    private func layoutNotes() {
        guard !adjustingNotes, let storage = transcript.textStorage else { return }
        adjustingNotes = true
        defer { adjustingNotes = false }
        let saved = practiceReadingAnchor()
        clearNoteLayout(restoring: true)
        noteWidth = reading.contentSize.width
        let width = readingLanes.answerWidth
        let targets = Dictionary(answerAnnotationTargets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var groups: [NSRange: [AnswerAnnotationTarget]] = [:]
        for location in answerAnnotationLocations {
            guard !minimizedNotes.contains(location.id), let item = targets[location.id],
                  !item.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let offset = location.reader === transcript ? location.offset :
                tablePlacements.first { $0.view.textView === location.reader }?.offset
            guard let offset, offset < storage.length else { continue }
            let paragraph = storage.mutableString.paragraphRange(for: NSRange(location: offset, length: 0))
            groups[paragraph, default: []].append(item)
        }
        for (paragraph, items) in groups {
            guard let original = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
                  let style = original.mutableCopy() as? NSMutableParagraphStyle else { continue }
            // Embedded full-width controls retain their own width. Put notes below them.
            let side = width >= 760 && storage.mutableString.range(of: "\u{fffc}", range: paragraph).location == NSNotFound
            let noteSize = side ? 236 : max(80, width)
            var height: CGFloat = 0
            for item in items {
                let display = AnswerNote.Display(comment: item.comment, width: noteSize, dark: palette.dark, full: fullNotes.contains(item.id))
                notes.append(NotePlacement(item: item, paragraph: paragraph, offset: height, side: side, display: display))
                height += display.size.height + 7
            }
            noteStyles.append((paragraph, original))
            if side {
                style.tailIndent = min(0, style.tailIndent) - 252
                storage.addAttribute(.paragraphStyle, value: style.copy(), range: paragraph)
                let actual = foldTextRect(paragraph)?.height ?? 0
                height = max(0, height - actual)
            }
            style.paragraphSpacing += height + 7
            storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
        }
        if let saved { restorePracticeReading(saved.range, screenY: saved.screenY) }
    }

    private func placeNotes() {
        guard !notes.isEmpty, !adjustingNotes else { return }
        if abs(noteWidth - reading.contentSize.width) > 0.5 { layoutNotes() }
        for number in notes.indices {
            let note = notes[number]
            let index = note.side ? note.paragraph.location : max(note.paragraph.location, NSMaxRange(note.paragraph) - 2)
            guard let line = foldTextRect(NSRange(location: index, length: 1), line: true) else { continue }
            let origin = transcript.convert(NSPoint(x: readingLanes.textLeading + (note.side ? readingLanes.answerWidth - 236 : 0),
                y: (note.side ? line.minY : line.maxY + 4) + note.offset), to: foldOverlay)
            guard NSRect(origin: origin, size: note.display.size).intersects(foldOverlay.bounds) else {
                note.view?.removeFromSuperview()
                notes[number].view = nil
                continue
            }
            if let view = note.view {
                if view.frame.origin != origin { view.setFrameOrigin(origin) }
                continue
            }
            let id = note.item.id
            let view = AnswerNote(number: note.item.number, display: note.display, dark: palette.dark)
            view.edit = { [weak self, weak view] in
                if let view { self?.onEditAnswerAnnotation?(id, view) }
            }
            view.toggle = { [weak self] full in self?.toggleNote(id, full: full) }
            view.setFrameOrigin(origin)
            notes[number].view = view
            foldOverlay.addSubview(view)
        }
    }

    private func placeAnswerAnnotations() {
        placeNotes()
        let bounds = foldOverlay.bounds
        var visible = [ObjectIdentifier: NSRange]()
        var placed = [NSRect]()
        var visibleIDs = Set<String>()
        for item in answerAnnotationLocations where item.reader.window != nil {
            let reader = item.reader
            let key = ObjectIdentifier(reader)
            let characters = visible[key] ?? visibleCharacters(of: reader)
            visible[key] = characters
            guard NSLocationInRange(item.offset, characters),
                  let glyph = placementRectangle(item.offset, in: reader) else { continue }
            let point = reader.convert(NSPoint(x: glyph.maxX, y: glyph.minY), to: foldOverlay)
            let region = reader.convert(reader.visibleRect, to: foldOverlay).intersection(bounds)
            guard !region.isEmpty, point.x >= region.minX, point.x <= region.maxX,
                  point.y >= region.minY - 24, point.y < region.maxY else { continue }
            let right = max(bounds.minX, bounds.maxX - 30)
            var frame = NSRect(x: right, y: max(point.y, bounds.minY), width: 28, height: 24)
            while placed.contains(where: { $0.intersects(frame) }) {
                if frame.minX - 30 >= bounds.minX { frame.origin.x -= 30 }
                else { frame.origin = NSPoint(x: right, y: frame.minY + 26) }
            }
            guard frame.intersects(bounds) else { continue }
            placed.append(frame)
            visibleIDs.insert(item.id)
            let button = answerAnnotationButtons[item.id] ?? addAnswerAnnotationButton(id: item.id)
            button.setAnnotationNumber(item.number, palette: palette)
            if button.frame != frame { button.frame = frame }
        }
        answerAnnotationButtons = answerAnnotationButtons.filter { id, button in
            if visibleIDs.contains(id) { return true }
            button.removeFromSuperview()
            return false
        }
    }

    private func addAnswerAnnotationButton(id: String) -> ActionButton {
        let button = ActionButton("") {}
        button.setAccessibilityIdentifier("TeXeed.AIAnswerAnnotation.\(id)")
        button.wantsLayer = true
        button.layer?.cornerRadius = 10
        button.fire = { [weak self, weak button] in
            if self?.minimizedNotes.contains(id) == true { self?.toggleNote(id, full: false) }
            else if let button { self?.onEditAnswerAnnotation?(id, button) }
        }
        answerAnnotationButtons[id] = button
        foldOverlay.addSubview(button)
        return button
    }

    func answerAnnotationBounds(id: String, fallback: NSRect) -> NSRect {
        if let pin = answerAnnotationButtons[id], pin.window != nil, !pin.visibleRect.isEmpty {
            return pin.convert(pin.bounds, to: nil)
        }
        let visible = reading.convert(reading.bounds, to: self)
        let placement = NSRect(x: max(visible.minX, visible.maxX - 30), y: fallback.minY, width: 28, height: 24)
        return convert(placement, to: nil)
    }

    func containsReadingPoint(_ point: NSPoint) -> Bool {
        reading.visibleRect.contains(reading.convert(point, from: nil))
    }

    private func foldedControl(at point: NSPoint) -> FoldControl? {
        guard !foldedRows.isEmpty, reading.documentVisibleRect.contains(point) else { return nil }
        let lanes = readingLanes
        guard point.x >= lanes.foldedLeading, point.x < lanes.foldedTrailing else { return nil }
        let visible = visibleCharacters(of: transcript)
        for control in visibleMarkers(foldedRows, in: visible, range: { $0.target }) {
            if let row = foldTextRect(control.target, line: true), point.y >= row.minY && point.y < row.maxY { return control }
        }
        return nil
    }

    private func clickTurnFold(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty else { return false }
        let point = transcript.convert(event.locationInWindow, from: nil)
        guard reading.documentVisibleRect.contains(point) else { return false }
        var control = foldedControl(at: point)
        let footer = replyFooter(at: point)
        if control == nil, let id = footer {
            control = foldControls.last { $0.id == id && $0.label == nil }
        }
        if control == nil {
            let offset = transcript.characterIndexForInsertion(at: point)
            control = foldControls.first {
                $0.label == nil && NSLocationInRange(offset, $0.target) && foldTextRect($0.target)?.contains(point) == true
            }
        }
        guard let control else { return false }
        let hint = control.hint.flatMap { foldTextRect($0)?.insetBy(dx: -8, dy: -4) }?.contains(point) == true
        if event.clickCount == 2 {
            changeTurnFold(hint ? .group : .toggle, id: control.id, preserving: control, hintFocus: hint)
        } else if footer != nil {
            window?.makeFirstResponder(reading)
        } else {
            transcript.window?.makeFirstResponder(transcript)
            transcript.setSelectedRange(NSRange(location: (hint ? control.hint : nil)?.location ?? control.target.location, length: 0))
        }
        return true
    }

    private func useFocusedTurnFold() -> Bool {
        let selection = transcript.selectedRange()
        guard selection.length == 0, let control = foldControls.first(where: { NSLocationInRange(selection.location, $0.target) })
        else { return false }
        let hint = control.hint.map { NSLocationInRange(selection.location, $0) } == true
        changeTurnFold(hint ? .group : .toggle, id: control.id, preserving: control, hintFocus: hint)
        return true
    }

    private func heading(at point: NSPoint) -> HeadingControl? {
        guard let offset = transcript.characterIndex(at: point) else { return nil }
        guard transcript.textStorage?.attribute(.link, at: offset, effectiveRange: nil) == nil else { return nil }
        return headingControls.first { NSLocationInRange(offset, $0.range) }
    }

    private func pressHeading(at point: NSPoint) -> ((NSPoint) -> Void)? {
        guard let target = heading(at: point), let conversation = current?.id,
              setInlineFocus(.heading(turn: target.turnID, key: target.key), reveal: false) else { return nil }
        return { [weak self] release in
            guard let self, current?.id == conversation, window?.firstResponder === inlineFocus,
                  let released = heading(at: release), released.turnID == target.turnID, released.key == target.key else { return }
            toggleHeading(released)
        }
    }

    private func headingLocation(_ turn: String, _ key: String) -> HeadingControl? {
        headingControls.first { $0.turnID == turn && $0.key == key }
    }

    private func toggleHeading(_ heading: HeadingControl) {
        let closed = current?.turns.first { $0.id == heading.turnID }?.collapsedSections?[heading.key] == true
        let offset = foldTextRect(heading.range, line: true).map { $0.minY - reading.documentVisibleRect.minY }
        guard setHeadingFolds([heading.key], in: heading.turnID, collapsed: !closed) else { return }
        renderTranscript(scrollToEnd: false)
        guard let current = headingLocation(heading.turnID, heading.key) else { return }
        if let offset, let row = foldTextRect(current.range, line: true) {
            let clip = reading.contentView
            scrollReading(to: row.minY - offset, clip: clip)
        }
        _ = setInlineFocus(.heading(turn: heading.turnID, key: heading.key), reveal: false)
        onReadingPositionChange?()
    }

    /// The current viewport only, not a progress or bookmark marker. Map the
    /// first visible line back to the enclosing projected turn in source order.
    func snapshotReadingPosition() -> AIReadingPosition? {
        guard !historyOnly, pendingViewport == nil, !readingMarkers.isEmpty,
              let layout = transcript.layoutManager, let container = transcript.textContainer,
              reading.contentSize.height > 0, layout.numberOfGlyphs > 0 else { return nil }
        let y = max(0, reading.contentView.bounds.minY)
        let origin = transcript.textContainerOrigin
        let glyph = min(layout.glyphIndex(for: NSPoint(x: 0, y: max(0, y - origin.y)), in: container),
                        layout.numberOfGlyphs - 1)
        let character = layout.characterIndexForGlyph(at: glyph)
        var low = 0, high = readingMarkers.count
        while low < high {
            let middle = (low + high) / 2
            if readingMarkers[middle].start.location <= character { low = middle + 1 }
            else { high = middle }
        }
        let marker = readingMarkers[max(0, low - 1)]
        let turnTop = foldTextRect(marker.start, line: true)?.minY ?? y
        return .init(turnId: marker.id, offset: Double(y), turnOffset: Double(max(0, y - turnTop)))
    }

    private func cancelViewportRestore() {
        pendingViewport = nil
        coldViewportReflow = false
        viewportRestoreTask?.cancel()
        viewportRestoreTask = nil
    }

    private func scheduleReadingPositionRestore() {
        guard pendingViewport != nil, viewportRestoreTask == nil else { return }
        let scope = readingScope
        viewportRestoreTask = Task { [weak self] in
            guard let self, !Task.isCancelled, readingScope == scope else { return }
            layoutSubtreeIfNeeded()
            viewportRestoreTask = nil
            guard pendingViewport != nil, reading.contentSize.height > 0 else { return }
            if readingLayoutNeedsRefresh { scheduleReadingLaneRefresh() }
            else { restoreReadingPosition() }
        }
    }

    private func restoreReadingPosition() {
        guard let position = pendingViewport else { return }
        pendingViewport = nil
        defer {
            if position.turnId != nil || position.offset > 0 { onReadingPositionChange?() }
        }
        var destination = CGFloat(max(0, position.offset))
        if let turn = position.turnId {
            let ordinal = current?.turns.firstIndex { $0.id == turn }
            let marker = readingMarkers.first { marker in
                marker.id == turn || (ordinal.map { marker.compactGroup?.contains($0) == true } ?? false)
            }
            if let marker, let row = foldTextRect(marker.start, line: true) {
                let inset = marker.collapsed ? 0 : max(0, position.turnOffset)
                coldViewportReflow = !marker.collapsed
                destination = row.minY + CGFloat(inset)
            }
        }
        let clip = reading.contentView
        // A saved position can be beyond the part TextKit has already laid out.
        // Establish the intended viewport before clamping to the document edge.
        ensureReadingExtent(through: NSRect(x: clip.bounds.minX, y: destination,
                                           width: clip.bounds.width, height: reading.contentSize.height))
        scrollReading(to: destination, clip: clip)
    }

    private func scrollReading(to y: CGFloat, clip: NSClipView) {
        let anchor = NSPoint(x: clip.bounds.minX, y: y)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: anchor, size: clip.bounds.size)).origin)
        reading.reflectScrolledClipView(clip)
    }

    private func ensureReadingExtent(through viewport: NSRect) {
        // After a transcript replacement, TextKit may only have laid out through the anchor's first line.
        guard viewport.maxY > transcript.frame.height,
              let layout = transcript.layoutManager, let container = transcript.textContainer else { return }
        let origin = transcript.textContainerOrigin
        layout.ensureLayout(forBoundingRect: viewport.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let textBottom = origin.y + layout.usedRect(for: container).maxY + transcript.textContainerInset.height
        let extent = ceil(min(viewport.maxY, textBottom))
        if extent > transcript.frame.height {
            transcript.setFrameSize(NSSize(width: transcript.frame.width, height: extent))
        }
    }

    private func revealFocusLine(_ range: NSRange) {
        revealFocusRect(foldTextRect(range, line: true))
    }

    private func revealFocusRect(_ row: NSRect?) {
        deferredEquationJump?.cancel()
        cancelViewportRestore()
        cancelWidthReadingRestore()
        guard let row else { return }
        let viewport = reading.documentVisibleRect
        if row.minY < viewport.minY || row.maxY > viewport.maxY {
            followsLiveReply = false
            scrollReading(to: row.minY < viewport.minY ? row.minY : row.maxY - viewport.height,
                          clip: reading.contentView)
        }
    }

    private func focusReadingText(at range: NSRange, reveal: Bool) -> Bool {
        guard let window, range.location < (transcript.textStorage?.length ?? 0) else { return false }
        if reveal, let span = readingSelectionSpan(at: range.location), let (saved, affinity) = savedReadingSelection(in: span) {
            transcript.setSelectedRange(saved, affinity: affinity, stillSelecting: false)
        } else {
            transcript.setSelectedRange(NSRange(location: range.location, length: 0))
        }
        if reveal { revealFocusLine(range) }
        return window.makeFirstResponder(transcript)
    }

    private func answerFocusRange(turn: String) -> NSRange? {
        guard let answer = answerSpans.first(where: { $0.id == turn })?.range, answer.length > 0 else { return nil }
        guard let divider = answerDividers.first(where: { $0.range.location == answer.location }) else { return answer }
        // Leave the divider and its newline outside the answer's keyboard stop.
        let start = NSMaxRange(divider.range) + 1
        return start < NSMaxRange(answer) ? NSRange(location: start, length: NSMaxRange(answer) - start) : answer
    }

    private func focusFoldSurface(_ control: FoldControl) -> Bool {
        revealFocusLine(control.target)
        placeFoldFocusSurfaces()
        guard let surface = foldFocusSurfaces[control.id]?.primary else { return false }
        return window?.makeFirstResponder(surface) == true
    }

    private func inlineFocusRange(_ stop: InlineStop) -> NSRange? {
        switch stop {
        case let .heading(turn, key): return headingLocation(turn, key)?.range
        case let .reply(turn):
            guard let footer = replyFooters.first(where: { $0.id == turn }) else { return nil }
            return foldControls.first { $0.id == turn && $0.target.location == footer.range.location }?.target
        case let .turnLink(id): return turnLinkOrigins[id]?.range
        case let .activity(id): return activityRows[id]?.range
        case let .sentAttachment(key): return sentAttachmentLinks[key]?.range
        }
    }

    private func inlineFocusBox(_ stop: InlineStop, range: NSRange) -> NSRect? {
        if case let .reply(turn) = stop, let line = foldTextRect(range, line: true) {
            let lanes = readingLanes
            let footer = replyFooters.first { $0.id == turn }
            let end = footer.flatMap { foldTextRect(NSRange(location: NSMaxRange($0.range) - 1, length: 1), line: true) }
            let bottom = max(line.maxY, end?.maxY ?? line.maxY)
            return NSRect(x: lanes.textLeading, y: line.minY, width: lanes.footerWidth, height: bottom - line.minY)
        }
        if case let .turnLink(id) = stop, let reader = turnLinkOrigins[id]?.reader {
            // The table can be offscreen after a jump. Keep its focused source
            // without forcing the table or its controls into the view hierarchy.
            if reader.window === window, let box = reader.inlineButtonBox(range) {
                return transcript.convert(box, from: reader)
            }
            guard let table = tablePlacements.first(where: { $0.view.textView === reader }) else { return nil }
            return foldTextRect(NSRange(location: table.offset, length: 1))
        }
        if case .turnLink = stop { return transcript.inlineButtonBox(range) }
        if case .activity = stop, let text = foldTextRect(range), let first = foldTextRect(range, line: true),
           let last = foldTextRect(NSRange(location: NSMaxRange(range) - 1, length: 1), line: true) {
            return NSRect(x: text.minX, y: first.minY, width: text.width, height: last.maxY - first.minY)
        }
        return foldTextRect(range)
    }

    private func refreshInlineFocus() {
        guard let inlineFocus, window?.firstResponder === inlineFocus, let inlineStop else { return }
        guard current?.id == inlineStop.conversation,
              let range = inlineFocusRange(inlineStop.target), let rect = inlineFocusBox(inlineStop.target, range: range) else {
            _ = window?.makeFirstResponder(transcript)
            self.inlineStop = nil
            return
        }
        if inlineFocus.frame != rect { inlineFocus.frame = rect }
        switch inlineStop.target {
        case .activity, .sentAttachment:
            if inlineFocus.dottedOutline != palette.ink { inlineFocus.dottedOutline = palette.ink }
        default: break
        }
    }

    private func setInlineFocus(_ stop: InlineStop, reveal: Bool, preferRetry: Bool = false) -> Bool {
        guard let window, let conversation = current?.id, let range = inlineFocusRange(stop),
              let rect = inlineFocusBox(stop, range: range) else { return false }
        if reveal {
            if case .reply = stop { revealFocusRect(rect) }
            else { revealFocusLine(range) }
        }
        if case .reply = stop,
           let actual = practicePlacements.first(where: { $0.offset == range.location })?.view as? AIRetryReplyFooter {
            placeReadingOverlays()
            if actual.window === window {
                return (preferRetry && actual.focusRetry()) || window.makeFirstResponder(actual)
            }
        }
        let target = inlineFocus ?? {
            let view = AIReadingInlineFocus(frame: .zero)
            view.focusRingType = .none
            view.invoke = { [weak self] in self?.activateInlineStop() == true }
            view.move = { [weak self] backward in self?.traverseInlineStop(backward: backward) == true }
            view.openMenu = { [weak self] in self?.openInlineStopMenu() == true }
            view.dismiss = { [weak self] in
                guard let self, case let .sentAttachment(key) = inlineStop?.target,
                      let turn = sentAttachmentLinks[key]?.turn else { return false }
                return closeSentAttachmentPreview(turn)
            }
            view.markKeyboardFocus = { [weak self] marked in
                if !marked { self?.activityFocusAfterLoad = nil }
                self?.markTurnLinkKeyboardFocus(marked)
            }
            transcript.addSubview(view)
            inlineFocus = view
            return view
        }()
        target.cancelSpacePress()
        markTurnLinkKeyboardFocus(false)
        activityFocusAfterLoad = nil
        target.spacePress = nil
        target.dottedOutline = nil
        inlineStop = (conversation, stop)
        target.frame = rect
        target.setAccessibilityHelp(nil)
        switch stop {
        case .heading:
            target.setAccessibilityIdentifier("TeXeed.AI.HeadingLink")
            target.setAccessibilityRole(.link)
            target.setAccessibilityLabel(transcript.textStorage?.mutableString.substring(with: range))
            target.spaceActivates = false
        case let .reply(turn):
            target.setAccessibilityIdentifier("TeXeed.AI.ReplyTimestamp")
            target.setAccessibilityRole(.button)
            target.setAccessibilityLabel(current?.turns.first { $0.id == turn }?.answerTime)
            target.spaceActivates = true
        case let .turnLink(id):
            guard let origin = turnLinkOrigins[id] else { return false }
            target.setAccessibilityIdentifier(origin.opensConversation ? "TeXeed.AI.CrossConversationLink" : "TeXeed.AI.SameConversationLink")
            target.setAccessibilityRole(.button)
            target.setAccessibilityLabel("追问：" + origin.label)
            target.setAccessibilityHelp(origin.label)
            target.spaceActivates = true
            target.spacePress = { [weak self] pressed in self?.setTurnLinkSpacePressed(pressed) }
        case let .activity(id):
            target.setAccessibilityIdentifier("TeXeed.AI.ActivityTitle")
            target.setAccessibilityRole(.link)
            target.setAccessibilityLabel(activityRows[id]?.record.text)
            target.spaceActivates = false
            target.dottedOutline = palette.ink
        case let .sentAttachment(key):
            guard let link = sentAttachmentLinks[key] else { return false }
            target.setAccessibilityIdentifier("TeXeed.AI.SentAttachmentLink")
            target.setAccessibilityRole(.link)
            target.setAccessibilityLabel(link.title)
            target.spaceActivates = false
            target.dottedOutline = palette.ink
        }
        return window.makeFirstResponder(target)
    }

    fileprivate func pressTurnLink(_ id: String) -> Bool {
        setInlineFocus(.turnLink(id), reveal: false)
    }

    fileprivate func releaseTurnLink(_ id: String) {
        guard window?.firstResponder === inlineFocus,
              case let .turnLink(focused) = inlineStop?.target, focused == id else { return }
        _ = activateInlineStop()
    }

    private func setTurnLinkSpacePressed(_ pressed: Bool) {
        guard case let .turnLink(id) = inlineStop?.target, let source = turnLinkOrigins[id] else { return }
        (source.reader ?? transcript).setInlineButtonSpace(pressed ? (id, source.range) : nil)
    }

    private func markTurnLinkKeyboardFocus(_ marked: Bool) {
        guard case let .turnLink(id) = inlineStop?.target, let source = turnLinkOrigins[id] else { return }
        (source.reader ?? transcript).setInlineButtonKeyboardMark(marked ? (id, source.range) : nil)
    }

    private func activateInlineStop() -> Bool {
        guard let inlineStop, inlineStop.conversation == current?.id else { return false }
        switch inlineStop.target {
        case let .heading(turn, key):
            guard let heading = headingLocation(turn, key) else { return false }
            toggleHeading(heading)
        case let .reply(turn):
            guard let range = inlineFocusRange(.reply(turn)),
                  let surface = foldControls.first(where: { $0.id == turn && $0.target == range }) else { return false }
            changeTurnFold(.toggle, id: turn, preserving: surface, nativeFocus: true)
        case let .turnLink(id):
            guard let origin = turnLinkOrigins[id] else { return false }
            if origin.opensConversation { onSelect?(origin.destination) }
            else { navigateSameConversationTurn(origin.destination) }
        case let .activity(id):
            toggleActivity(id)
        case let .sentAttachment(key):
            guard let link = sentAttachmentLinks[key] else { return false }
            toggleSentAttachmentPreview(link)
        }
        return true
    }

    private func openInlineStopMenu() -> Bool {
        guard let inlineStop, inlineStop.conversation == current?.id, case let .reply(turn) = inlineStop.target,
              let model = current?.turns.first(where: { $0.id == turn }), canReviseAnswer(model),
              let range = inlineFocusRange(.reply(turn)), let rect = foldTextRect(range, line: true),
              rect.intersects(transcript.visibleRect) else { return false }
        return showReadingMenu(makeReplyFooterMenu(turn),
                               at: NSPoint(x: readingLanes.textLeading, y: rect.maxY), in: transcript)
    }

    private func traverseInlineStop(backward: Bool) -> Bool {
        guard let inlineStop, inlineStop.conversation == current?.id else { return false }
        switch inlineStop.target {
        case let .heading(turn, key):
            if backward, let heading = headingLocation(turn, key) {
                return focusReadingText(at: heading.range, reveal: false)
            }
            return setInlineFocus(.reply(turn), reveal: true)
        case let .reply(turn):
            return traverseReply(turn, backward: backward)
        case let .turnLink(id):
            guard let origin = turnLinkOrigins[id] else { return false }
            if !backward { return setInlineFocus(.reply(origin.turn), reveal: true) }
            if let reader = origin.reader,
               let table = tablePlacements.first(where: { $0.view.textView === reader }) {
                revealFocusLine(NSRange(location: table.offset, length: 1))
                placeReadingOverlays()
                if reader.window === window, let window {
                    reader.setSelectedRange(NSRange(location: origin.range.location, length: 0))
                    return window.makeFirstResponder(reader)
                }
            }
            guard let body = answerSpans.first(where: { $0.id == origin.turn })?.range else { return false }
            return focusReadingText(at: body, reveal: true)
        case let .activity(id):
            guard let row = activityRows[id] else { return false }
            if !backward, openActivities[id]?.focusCode() == true { return true }
            if !backward, activityLoads[id] != nil {
                activityFocusAfterLoad = id
                return true
            }
            return traverseActivityStops(turn: row.turn, from: row.range, backward: backward) == true
        case let .sentAttachment(key):
            guard let link = sentAttachmentLinks[key] else { return false }
            if backward { return focusReadingText(at: link.range, reveal: false) }
            if let preview = sentAttachmentPreview, preview.turn == link.turn,
               let offset = practicePlacements.first(where: { $0.view === preview })?.offset {
                revealFocusLine(NSRange(location: offset, length: 1))
                placeReadingOverlays()
                return window?.makeFirstResponder(preview.closeControl) == true
            }
            return focusSentTimestamp(afterAttachmentIn: link.turn)
        }
    }

    private func traverseReply(_ turn: String, backward: Bool) -> Bool {
        if backward, let moved = traverseActivityStops(turn: turn, from: nil, backward: true) { return moved }
        if backward, let answer = answerFocusRange(turn: turn) {
            return focusReadingText(at: answer, reveal: true)
        }
        guard let range = inlineFocusRange(.reply(turn)) else { return false }
        let nextQuestion = questionSpans.first { $0.range.location > range.location }
        let nextFold = foldedRows.first { $0.target.location > range.location }
        if let nextFold, nextQuestion.map({ nextFold.target.location < $0.range.location }) ?? true {
            return focusFoldSurface(nextFold)
        }
        if let nextQuestion { return focusReadingText(at: nextQuestion.range, reveal: true) }
        return window?.makeFirstResponder(composer) == true
    }

    private func traverseActivityStops(turn: String, from source: NSRange?, backward: Bool) -> Bool? {
        guard !historyOnly, !transcript.annotationMarking, let stops = activityTabStops[turn] else { return nil }
        let earlier = source?.location ?? Int.max
        let later = source.map(NSMaxRange) ?? 0
        let destination = backward ? stops.last { NSMaxRange($0.range) <= earlier }
            : stops.first { $0.range.location >= later }
        if let destination {
            if let activity = destination.activity {
                if backward, openActivities[activity]?.focusCode() == true { return true }
                return setInlineFocus(.activity(activity), reveal: true)
            }
            return focusReadingText(at: destination.range, reveal: true)
        }
        if backward {
            guard let sent = foldControls.first(where: { $0.id == turn && $0.isTimestamp }) else { return false }
            return focusFoldSurface(sent)
        }
        return setInlineFocus(.reply(turn), reveal: true)
    }

    private func traverseReading(backward: Bool, offset explicitOffset: Int? = nil) -> Bool {
        guard !historyOnly, !transcript.annotationMarking else { return false }
        let offset = explicitOffset ?? transcript.selectedRange().location
        if !backward, let link = sentAttachmentLinks.first(where: { NSLocationInRange(offset, $0.value.range) }) {
            return setInlineFocus(.sentAttachment(link.key), reveal: true)
        }
        if let answer = answerSpans.first(where: { NSLocationInRange(offset, $0.range) }) {
            // The revision surface handles its own traversal.
            if revisionSurfaces[answer.id] != nil { return false }
            if let source = activityTabStops[answer.id]?.first(where: { NSLocationInRange(offset, $0.range) }),
               let moved = traverseActivityStops(turn: answer.id, from: source.range, backward: backward) { return moved }
            if !backward { return setInlineFocus(.reply(answer.id), reveal: true) }
            if let sent = foldControls.first(where: { $0.id == answer.id && $0.isTimestamp }) {
                return focusFoldSurface(sent)
            }
        } else if let question = questionSpans.first(where: { NSLocationInRange(offset, $0.range) }) {
            if backward {
                let reply = replyFooters.last { $0.range.location < question.range.location }
                let folded = foldedRows.last { $0.target.location < question.range.location }
                if let folded, reply.map({ $0.range.location < folded.target.location }) ?? true {
                    return focusFoldSurface(folded)
                }
                if let reply { return setInlineFocus(.reply(reply.id), reveal: true, preferRetry: true) }
            } else if let sent = foldControls.first(where: { $0.id == question.turn && $0.isTimestamp }) {
                return focusFoldSurface(sent)
            }
        }
        return false
    }

    private func traversePractice(from current: AIPracticeControl, candidates: [AIPracticeControl], turn: String,
                                  direction: Int, sameLine: Bool) -> Bool {
        guard let window else { return false }
        let scoped = Set(candidates.map(ObjectIdentifier.init))
        let stops = practicePlacements.compactMap { placement -> (control: AIPracticeControl, target: NSView,
                                                                    frame: NSRect, table: AIReadingTable?, inner: NSRect)? in
            guard scoped.contains(ObjectIdentifier(placement.view)), let control = placement.view as? AIPracticeControl,
                  let target = control.practiceFocusTarget else { return nil }
            let reader = placement.reader ?? transcript
            guard let glyph = placementRectangle(placement.offset, in: reader) else { return nil }
            let local = control.focusFrame(in: practiceFrame(placement, glyph: glyph, reader: reader))
            guard reader !== transcript else { return (control, target, local, nil, local) }
            guard let parent = tablePlacements.first(where: { $0.view.textView === reader }),
                  let table = placementRectangle(parent.offset, in: transcript) else { return nil }
            let frame = local.offsetBy(dx: table.minX - parent.view.documentVisibleRect.minX,
                                       dy: table.midY - parent.view.preferredHeight / 2)
            return (control, target, frame, parent.view, local)
        }.sorted {
            ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
        }
        guard let index = stops.firstIndex(where: { $0.control === current }) else { return false }
        let source = stops[index]
        let nextIndex: Int
        if sameLine {
            let onThisLine = stops.indices.filter { candidate in
                let frame = stops[candidate].frame
                let distance = (frame.midX - source.frame.midX) * CGFloat(direction)
                return frame.minY < source.frame.maxY && frame.maxY > source.frame.minY && distance > 0
            }
            guard let closest = onThisLine.min(by: {
                abs(stops[$0].frame.midX - source.frame.midX) < abs(stops[$1].frame.midX - source.frame.midX)
            }) else { return current.choiceType != nil }
            nextIndex = closest
        } else {
            nextIndex = index + direction
            if !stops.indices.contains(nextIndex) {
                if direction > 0 { return setInlineFocus(.reply(turn), reveal: true) }
                guard let answer = answerSpans.first(where: { $0.id == turn })?.range else { return false }
                return focusReadingText(at: answer, reveal: false)
            }
        }
        let next = stops[nextIndex]
        cancelViewportRestore()
        cancelWidthReadingRestore()
        followsLiveReply = false
        let viewport = reading.documentVisibleRect
        let dy = Self.practiceRevealDelta(from: next.frame.minY - viewport.minY, to: next.frame.maxY - viewport.minY,
                                         length: viewport.height)
        if abs(dy) > 0.5 { scrollReading(to: viewport.minY + dy, clip: reading.contentView) }
        if abs(dy) > 0.5 || next.table?.window == nil && next.target.window == nil { placeReadingOverlays() }
        if let table = next.table {
            if !sameLine, source.table === table, table.hasHorizontalScroller {
                if next.target.window !== window { placeReadingOverlays(retaining: next.control) }
                return next.target.window === window && table.focusPracticeTabStop(next.target, in: window)
            }
            if next.control.isPracticeButton, next.inner.minX < table.documentVisibleRect.minX {
                table.scrollHorizontally(to: 0)
            }
            let clip = table.documentVisibleRect
            let dx = Self.practiceRevealDelta(from: next.inner.minX - clip.minX, to: next.inner.maxX - clip.minX,
                                             length: clip.width)
            if abs(dx) > 0.5 { table.scrollHorizontally(to: clip.minX + dx) }
        }
        if next.target.window !== window { placeReadingOverlays() }
        guard next.target.window === window else { return false }
        return window.makeFirstResponder(next.target)
    }

    private static func practiceRevealDelta(from start: CGFloat, to end: CGFloat, length: CGFloat) -> CGFloat {
        if start <= 0 && end >= length { return 0 }
        if start < 0 { return max(start, end - length) }
        return end > length ? min(start, end - length) : 0
    }

    @discardableResult
    private func setHeadingFolds(_ keys: [String], in turnID: String, collapsed: Bool) -> Bool {
        guard !keys.isEmpty, var conversation = current,
              let index = conversation.turns.firstIndex(where: { $0.id == turnID }),
              let revision = conversation.turns[index].segments.first?.revision else { return false }
        var folds = conversation.turns[index].collapsedSections ?? [:]
        let edits = keys.compactMap { key -> AIHeadingFoldEdit? in
            let before = folds[key] == true
            guard before != collapsed else { return nil }
            folds[key] = collapsed
            return .init(turnId: turnID, key: key, revision: revision, before: before, after: collapsed)
        }
        guard !edits.isEmpty else { return false }
        conversation.turns[index].collapsedSections = folds
        current = conversation
        onHeadingFold?(edits)
        return true
    }

    private func changeTurnFold(_ action: AITurnFoldLayout.Action, id: String, preserving control: FoldControl? = nil,
                                hintFocus: Bool = false, nativeFocus: Bool? = nil) {
        cancelViewportRestore()
        cancelWidthReadingRestore()
        guard var conversation = current, let index = conversation.turns.firstIndex(where: { $0.id == id }) else { return }
        let previous = conversation.turns.map(\.foldState)
        var layout = AITurnFoldLayout(previous)
        guard let anchorIndex = layout.change(action, at: index) else { return }
        let anchorID = conversation.turns[anchorIndex].id
        let offset = control.flatMap { foldTextRect($0.target, line: true)?.minY }.map { $0 - reading.documentVisibleRect.minY }
        var edits: [AITurnFoldEdit] = []
        for index in layout.states.indices where layout.states[index] != previous[index] {
            conversation.turns[index].foldState = layout.states[index]
            edits.append(.init(turnId: conversation.turns[index].id, before: previous[index], after: layout.states[index]))
            if layout.states[index].collapsed && sentAttachmentPreview?.turn == conversation.turns[index].id {
                sentAttachmentPreview = nil
            }
        }
        current = conversation
        renderTranscript(scrollToEnd: false)
        if let offset, let next = foldControls.first(where: { $0.id == anchorID }),
           let row = foldTextRect(nativeFocus == nil ? next.target : next.unfoldedScrollAnchor ?? next.target, line: true) {
            let clip = reading.contentView
            let anchor = NSPoint(x: clip.bounds.minX, y: row.minY - offset)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: anchor, size: clip.bounds.size)).origin)
            reading.reflectScrolledClipView(clip)
            if nativeFocus == true {
                placeFoldFocusSurfaces()
                if let surfaces = foldFocusSurfaces[anchorID] {
                    let target = hintFocus ? surfaces.hint ?? surfaces.primary : surfaces.primary
                    _ = window?.makeFirstResponder(target)
                }
            } else if nativeFocus == nil {
                transcript.window?.makeFirstResponder(transcript)
                transcript.setSelectedRange(NSRange(location: (hintFocus ? next.hint : nil)?.location ?? next.target.location, length: 0))
            }
        }
        onTurnFold?(edits)
        onReadingPositionChange?()
    }

    private func practicePanel(turn: String, state: AIPracticeState) -> AIPracticePanel {
        let phase = turn == retryingTurn ? practiceProgress : nil
        if let panel = practicePanels[turn] {
            panel.setReplyProgress(phase, palette: palette)
            panel.apply(state, busy: isSending, editWaitingFields: editsWaitingPracticeDuringSend)
            return panel
        }
        let panel = AIPracticePanel(inline: true)
        panel.onEdit = { [weak self] in self?.onPracticeEdit?(turn, $0) }
        panel.draftValue = { [weak self] segment, field in self?.practiceDraftValue?(turn, segment, field) }
        panel.onAttachment = { [weak self] in self?.onPracticeAttachment?(turn, $0, $1) }
        panel.onAction = { [weak self] in self?.onPracticeAction?(turn, $0) }
        panel.onUnlock = { [weak self] complete in
            guard let onPracticeUnlock = self?.onPracticeUnlock else { complete(false); return }
            onPracticeUnlock(turn, complete)
        }
        panel.onTraverse = { [weak self] in
            self?.traversePractice(from: $0, candidates: $1, turn: turn, direction: $2, sameLine: $3) == true
        }
        panel.onUnlockPresented = { [weak self, weak panel] in
            guard let self, let panel, practiceUnlockPanel !== panel else { return }
            cancelPracticeUnlock()
            practiceUnlockPanel = panel
        }
        panel.waitForUnlockLayout = { [weak self] complete in
            self?.waitForPracticeLayout(turn: turn, complete: complete) ?? false
        }
        panel.onStampClick = { [weak self, weak panel] event in
            guard let self, let panel, panel.replacesAnswerTime, !transcript.annotationMarking,
                  event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
                  let offset = practicePlacements.first(where: { $0.view === panel })?.offset,
                  let control = foldControls.first(where: { $0.target.location == offset && $0.id == turn }) else { return }
            if event.clickCount == 2 { changeTurnFold(.toggle, id: turn, preserving: control, hintFocus: false) }
            else {
                transcript.window?.makeFirstResponder(transcript)
                transcript.setSelectedRange(NSRange(location: offset, length: 0))
            }
        }
        panel.onResize = { [weak self] in self?.schedulePracticeLayout() }
        panel.setReplyProgress(phase, palette: palette)
        panel.apply(state, busy: isSending, editWaitingFields: editsWaitingPracticeDuringSend)
        practicePanels[turn] = panel
        return panel
    }

    func cancelPracticeUnlock(waitingOnly: Bool = false) {
        if waitingOnly && practiceUnlockPanel?.isWaitingForUnlockLayout != true { return }
        practiceUnlockPanel?.dismissUnlock()
        practiceUnlockPanel = nil
    }

    private func canRetry(_ turn: AITurn) -> Bool {
        turn.form?.state == .retry || (turn.id == current?.turns.last?.id && turn.canRetry == true)
    }

    private func appendReadingSpacer(_ view: NSView, size: NSSize, to result: NSMutableAttributedString,
                                      attributes: [NSAttributedString.Key: Any], reader: AIReadingTextView? = nil,
                                      followsReadingWidth: Bool = false, stretchesToCell: Bool = false,
                                      baselineFromTop: CGFloat? = nil) {
        practicePlacements.append(.init(offset: result.length, view: view, size: size, reader: reader,
                                        followsReadingWidth: followsReadingWidth, stretchesToCell: stretchesToCell,
                                        baselineFromTop: baselineFromTop))
        let placeholder = NSMutableAttributedString(attributedString: NSAttributedString(attachment: spacer(size, baselineFromTop: baselineFromTop)))
        placeholder.addAttributes(attributes, range: NSRange(location: 0, length: placeholder.length))
        placeholder.addAttribute(.texeedBranchMarker, value: true, range: NSRange(location: 0, length: placeholder.length))
        if stretchesToCell {
            placeholder.addAttribute(.texeedTableFieldNaturalWidth, value: size.width, range: NSRange(location: 0, length: 1))
        }
        result.append(placeholder)
    }

    private func spacer(_ size: NSSize, baselineFromTop: CGFloat? = nil) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size)
        attachment.bounds = NSRect(x: 0, y: baselineFromTop.map { $0 - size.height } ?? -4, width: size.width, height: size.height)
        return attachment
    }

    private var readingTextInset: CGFloat {
        transcript.textContainerInset.width + (transcript.textContainer?.lineFragmentPadding ?? 0)
    }

    private var readingLanes: AIReadingLanes {
        let turns = current?.turns ?? []
        let hasUncommittedTurn = pendingQuestion != nil && !turns.contains { $0.id == acceptedTurnID }
        return AIReadingLanes(panelWidth: readerSurface.bounds.width, viewportWidth: reading.contentSize.width,
                              viewportLeft: historyOnly ? 0 : ReadingRegion.left,
                              textInset: readingTextInset, turnCount: turns.count + (hasUncommittedTurn ? 1 : 0),
                              historyOnly: historyOnly)
    }

    // MarkdownView includes the 34-point trailing padding and both 5-point FlowDocument margins.
    var answerAnnotationHostWidth: CGFloat { readingLanes.answerWidth + 34 + 2 * 5 }

    private var tableViewportWidth: CGFloat { readingLanes.answerWidth }
    private var draftTableViewportWidth: CGFloat { max(80, reading.contentSize.width - 46) }

    private var metadataViewportWidth: CGFloat {
        readingLanes.footerWidth
    }

    private func readingTable(key: TableIdentity, draftOrigin: Bool = false) -> AIReadingTable {
        if let existing = tableViews[key] { return existing }
        let reader = AIReadingTextView()
        reader.installInlineButtonChrome()
        reader.applySelectionTheme(palette)
        reader.layoutManager?.usesFontLeading = false
        reader.linkTextAttributes = [:]
        reader.delegate = self
        reader.usesReadingPointer = true
        reader.annotationMarking = transcript.annotationMarking
        reader.contextMenu = { [weak self, weak reader] event in
            guard let reader else { return nil }
            return self?.answerMenu(event, in: reader)
        }
        reader.contextMenuKey = { [weak self, weak reader] in
            guard let reader else { return false }
            return self?.openReadingContextMenu(in: reader) == true
        }
        reader.annotationSelected = { [weak self, weak reader] in
            guard let reader else { return }
            self?.menuReader = reader
            self?.annotateAnswer()
        }
        reader.annotationCancelled = { [weak self] in self?.cancelAnnotation() }
        let table = AIReadingTable(textView: reader, draftOrigin: draftOrigin)
        if !draftOrigin {
            reader.tabReading = { [weak self, weak reader] backward in
                guard let self, let reader,
                      let offset = tablePlacements.first(where: { $0.view.textView === reader })?.offset else { return false }
                // Reverse traversal visits the containing answer before its timestamp.
                if backward, let answer = answerSpans.first(where: { NSLocationInRange(offset, $0.range) }),
                   revisionSurfaces[answer.id] == nil {
                    if NSLocationInRange(transcript.selectedRange().location, answer.range) {
                        return window?.makeFirstResponder(transcript) == true
                    }
                    return focusReadingText(at: NSRange(location: offset, length: 1), reveal: false)
                }
                return traverseReading(backward: backward, offset: offset)
            }
        }
        if draftOrigin { table.setAccessibilityIdentifier("TeXeed.AI.DraftOrigin.Table") }
        table.onVisibleColumnsChanged = { [weak self] in self?.updateVisibleFormulas() }
        tableViews[key] = table
        return table
    }

    private var formulaReaders: [AIReadingTextView] {
        [transcript] + tablePlacements.compactMap { placement in
            placement.view.superview != nil ? placement.view.textView as? AIReadingTextView : nil
        }
    }

    private func refreshTableSpacer(_ placement: TablePlacement, width: CGFloat) {
        guard let storage = transcript.textStorage, placement.offset < storage.length else { return }
        let range = NSRange(location: placement.offset, length: 1)
        let size = NSSize(width: width, height: placement.view.preferredHeight)
        let baseline = storage.attribute(.attachment, at: placement.offset, effectiveRange: nil) as? NSTextAttachment
        if baseline?.bounds.size != size {
            storage.addAttribute(.attachment, value: spacer(size), range: range)
        }
    }

    private func remapReaderOffsets(_ reader: AIReadingTextView, using transform: (NSRange) -> NSRange) {
        for index in bodySpans.indices where (bodySpans[index].reader ?? transcript) === reader {
            bodySpans[index].range = transform(bodySpans[index].range)
        }
        for id in turnLinkOrigins.keys {
            if let origin = turnLinkOrigins[id], (origin.reader ?? transcript) === reader {
                turnLinkOrigins[id]?.range = transform(origin.range)
            }
        }
        for index in practicePlacements.indices where (practicePlacements[index].reader ?? transcript) === reader {
            practicePlacements[index].offset = transform(NSRange(location: practicePlacements[index].offset, length: 1)).location
        }
        if reader === transcript {
            for viewport in answerPictureViewports {
                viewport.firstCharacter = transform(NSRange(location: viewport.firstCharacter, length: 1)).location
            }
            for index in questionSpans.indices { questionSpans[index].range = transform(questionSpans[index].range) }
            for index in citationSpans.indices {
                citationSpans[index].range = transform(citationSpans[index].range)
                for piece in citationSpans[index].pieces.indices {
                    citationSpans[index].pieces[piece].visible = transform(citationSpans[index].pieces[piece].visible)
                }
            }
            for index in answerSpans.indices { answerSpans[index].range = transform(answerSpans[index].range) }
            for index in selectionSpans.indices {
                let previous = selectionSpans[index]
                let adjusted = transform(previous.range)
                selectionSpans[index].range = adjusted
                guard let stored = scopedSelections[previous.owner], let text = transcript.textStorage?.mutableString,
                      NSMaxRange(stored.localRange) <= previous.range.length else { continue }
                let absolute = NSRange(location: previous.range.location + stored.localRange.location, length: stored.localRange.length)
                let mapped = transform(absolute)
                guard mapped.location >= adjusted.location, NSMaxRange(mapped) <= NSMaxRange(adjusted),
                      NSMaxRange(mapped) <= text.length else { continue }
                scopedSelections[previous.owner] = .init(
                    localRange: NSRange(location: mapped.location - adjusted.location, length: mapped.length),
                    text: text.substring(with: mapped), affinity: stored.affinity)
            }
            for index in replyFooters.indices { replyFooters[index].range = transform(replyFooters[index].range) }
            foldControls = foldControls.map { control in
                FoldControl(id: control.id, target: transform(control.target),
                            label: control.label.map(transform), hint: control.hint.map(transform),
                            isTimestamp: control.isTimestamp, paint: control.paint,
                            unfoldedScrollAnchor: control.unfoldedScrollAnchor.map(transform))
            }
            foldedRows = foldControls.filter { $0.label != nil }
            for index in readingMarkers.indices { readingMarkers[index].start = transform(readingMarkers[index].start) }
            for index in headingControls.indices { headingControls[index].range = transform(headingControls[index].range) }
            for key in activityRows.keys {
                if let range = activityRows[key]?.range { activityRows[key]?.range = transform(range) }
            }
            for key in activityTabStops.keys {
                activityTabStops[key] = activityTabStops[key]?.map { (transform($0.range), $0.activity) }
            }
            for index in answerDividers.indices { answerDividers[index].range = transform(answerDividers[index].range) }
            for index in turnOrdinals.indices {
                turnOrdinals[index].sample = transform(turnOrdinals[index].sample)
                turnOrdinals[index].divider = turnOrdinals[index].divider.map(transform)
            }
            for index in tablePlacements.indices {
                tablePlacements[index].offset = transform(NSRange(location: tablePlacements[index].offset, length: 1)).location
            }
            for index in columnPlacements.indices {
                columnPlacements[index].range = transform(columnPlacements[index].range)
            }
        } else if let placement = tablePlacements.first(where: { $0.view.textView === reader }) {
            placement.view.remapCells(using: transform)
            placement.view.refreshMetrics()
            refreshTableSpacer(placement, width: tableViewportWidth)
        }
        if !answerAnnotationTargets.isEmpty { resolveAnswerAnnotations() }
        if !bookmarkFlagTargets.isEmpty { resolveBookmarkFlags() }
        schedulePracticeLayout()
    }

    private func schedulePracticeLayout() {
        guard (!practicePlacements.isEmpty || !tablePlacements.isEmpty || hasDisplayFormulaRows), practiceLayout == nil else { return }
        practiceLayout = Task { [weak self] in
            guard let self else { return }
            practiceLayout = nil
            placeReadingOverlays()
        }
    }

    private func resizePracticeFields() {
        let changes: [(Int, NSSize)] = practicePlacements.indices.compactMap { index in
            let placement = practicePlacements[index]
            guard let field = placement.view as? AIPracticeControl,
                  field.hasMultiline || field.hasSingleLine || field.hasFixedChrome || placement.followsReadingWidth else { return nil }
            let width = placement.followsReadingWidth ? tableViewportWidth
                : field.hasSingleLine || field.hasFixedChrome ? field.preferredWidth : placement.size.width
            let size = NSSize(width: width, height: field.preferredHeight(forWidth: width))
            return size != placement.size ? (index, size) : nil
        }
        guard !changes.isEmpty else { return }
        let anchor = changes.contains { practicePlacements[$0.0].reader == nil } ? practiceReadingAnchor() : nil
        var dirtyTables = Set<ObjectIdentifier>()
        for (index, size) in changes {
            let reader = practicePlacements[index].reader ?? transcript
            guard let storage = reader.textStorage else { continue }
            updateReadingPlacement(index, width: size.width, height: size.height, storage: storage)
            if reader !== transcript { dirtyTables.insert(ObjectIdentifier(reader)) }
        }
        for table in tablePlacements where dirtyTables.contains(ObjectIdentifier(table.view.textView)) { table.view.refreshMetrics() }
        if let anchor { restorePracticeReading(anchor.range, screenY: anchor.screenY) }
    }

    private func practiceReadingAnchor() -> (range: NSRange, screenY: CGFloat)? {
        guard let layout = transcript.layoutManager, let container = transcript.textContainer, layout.numberOfGlyphs > 0 else { return nil }
        let visibleY = reading.documentVisibleRect.minY
        let point = NSPoint(x: 0, y: max(0, visibleY - transcript.textContainerOrigin.y))
        let glyph = min(layout.glyphIndex(for: point, in: container), layout.numberOfGlyphs - 1)
        let range = NSRange(location: layout.characterIndexForGlyph(at: glyph), length: 1)
        guard let y = foldTextRect(range, line: true)?.minY else { return nil }
        return (range, y - visibleY)
    }

    private func restorePracticeReading(_ range: NSRange, screenY: CGFloat) {
        guard NSMaxRange(range) <= transcript.textStorage?.length ?? 0,
              let y = foldTextRect(range, line: true)?.minY else { return }
        let clip = reading.contentView
        var target = clip.bounds
        target.origin.y = y - screenY
        let origin = clip.constrainBoundsRect(target).origin
        if abs(origin.y - clip.bounds.minY) > 0.25 {
            clip.scroll(to: origin)
            reading.reflectScrolledClipView(clip)
        }
    }

    private func placeReadingOverlays(retaining focusTarget: NSView? = nil) {
        let width = tableViewportWidth
        resizePracticeFields()
        if let storage = transcript.textStorage {
            let metadataWidth = metadataViewportWidth
            for index in practicePlacements.indices where abs(practicePlacements[index].size.width - metadataWidth) >= 0.5 {
                if let detail = practicePlacements[index].view as? AIActivityDetailView {
                    updateReadingPlacement(index, width: metadataWidth, height: detail.resize(to: metadataWidth), storage: storage)
                }
            }
            let footerWidth = readingLanes.footerWidth
            for index in practicePlacements.indices {
                guard let practice = practicePlacements[index].view as? AIPracticePanel else { continue }
                let height = practice.fitFooter(width: footerWidth)
                if practicePlacements[index].size != NSSize(width: footerWidth, height: height) {
                    updateReadingPlacement(index, width: footerWidth, height: height, storage: storage)
                }
            }
            if let phase = liveReplyText, let status = liveReplyStatus,
               let index = practicePlacements.firstIndex(where: { $0.view === status }) {
                let height = status.fit(phase, width: footerWidth, palette: palette)
                if practicePlacements[index].size != NSSize(width: footerWidth, height: height) {
                    updateReadingPlacement(index, width: footerWidth, height: height, storage: storage)
                }
            }
            for index in practicePlacements.indices {
                guard let footer = practicePlacements[index].view as? AIRetryReplyFooter else { continue }
                let height = footer.refit(width: footerWidth, palette: palette)
                if practicePlacements[index].size != NSSize(width: footerWidth, height: height) {
                    updateReadingPlacement(index, width: footerWidth, height: height, storage: storage)
                }
            }
            if let stamp = liveSentStamp, let index = practicePlacements.firstIndex(where: { $0.view === stamp }),
               abs(practicePlacements[index].size.width - footerWidth) >= 0.5 {
                updateReadingPlacement(index, width: footerWidth, height: AILiveReplyStatus.lineHeight, storage: storage)
            }
        }
        for index in tablePlacements.indices {
            let placement = tablePlacements[index]
            let tableWidth = placement.draftOrigin ? draftTableViewportWidth : width
            if placement.view.needsViewportUpdate(tableWidth) { placement.view.resize(to: tableWidth) }
            let size = NSSize(width: tableWidth, height: placement.view.preferredHeight)
            if size != placement.spacerSize {
                tablePlacements[index].spacerSize = size
                refreshTableSpacer(placement, width: tableWidth)
            }
        }
        let outer = visibleCharacters(of: transcript)
        if hasDisplayFormulaRows { placeDisplayFormulaScrollers(in: outer) }
        let responder = window?.firstResponder as? NSView
        var needsFormulaAssets = false
        for placement in tablePlacements {
            let table = placement.view
            if !NSLocationInRange(placement.offset, outer), responder?.isDescendant(of: table) != true,
               practiceUnlockPanel?.holdsUnlockTarget(in: table) != true {
                if table.superview != nil { table.removeFromSuperview() }
                continue
            }
            if let glyph = placementRectangle(placement.offset, in: transcript) {
                let frame = NSRect(x: glyph.minX, y: glyph.midY - table.preferredHeight / 2,
                                   width: placement.draftOrigin ? draftTableViewportWidth : width, height: table.preferredHeight)
                if table.superview !== transcript {
                    transcript.addSubview(table)
                    needsFormulaAssets = true
                }
                table.place(in: frame)
            }
        }
        var visible: [ObjectIdentifier: NSRange] = [ObjectIdentifier(transcript): outer]
        for placement in practicePlacements {
            let parent = placement.reader ?? transcript
            let key = ObjectIdentifier(parent)
            if visible[key] == nil, parent.window != nil { visible[key] = visibleCharacters(of: parent) }
            if visible[key].map({ NSLocationInRange(placement.offset, $0) }) != true,
               placement.view !== focusTarget,
               responder !== placement.view, responder?.isDescendant(of: placement.view) != true,
               practiceUnlockPanel?.holdsUnlockTarget(in: placement.view) != true {
                if placement.view.superview != nil { placement.view.removeFromSuperview() }
                continue
            }
            guard let glyph = placementRectangle(placement.offset, in: parent) else { continue }
            let frame = practiceFrame(placement, glyph: glyph, reader: parent)
            if placement.view.superview !== parent { parent.addSubview(placement.view) }
            if let revision = placement.view as? AIRevisionPanel { revision.place(in: frame) }
            else if placement.view.frame != frame { placement.view.frame = frame }
        }
        if needsFormulaAssets { updateVisibleFormulas() }
        else if !answerAnnotationLocations.isEmpty || !bookmarkFlagLocations.isEmpty { updateFoldOverlay() }
        if let anchor = practiceWidthAnchor {
            practiceWidthAnchor = nil
            if window?.firstResponder === anchor.editor, current?.id == anchor.conversation {
                restorePracticeReading(anchor.range, screenY: anchor.screenY)
            }
        }
        restoreWidthReadingOrigin()
    }

    private func practiceFrame(_ placement: PracticePlacement, glyph: NSRect, reader: AIReadingTextView) -> NSRect {
        var size = placement.size
        if placement.stretchesToCell,
           let width = reader.textStorage?.attribute(.texeedTableFieldLayoutWidth, at: placement.offset, effectiveRange: nil) as? CGFloat {
            size.width = width
        }
        var center = glyph.midY
        if let storage = reader.textStorage, let layout = reader.layoutManager,
           storage.attribute(.texeedInlinePracticeControl, at: placement.offset, effectiveRange: nil) != nil,
           let style = storage.attribute(.paragraphStyle, at: placement.offset, effectiveRange: nil) as? NSParagraphStyle {
            var lineGlyphs = NSRange()
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: placement.offset), effectiveRange: &lineGlyphs)
            let characters = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
            let (top, bottom) = AIReadingParagraphGaps.practiceLinePadding(style, text: storage.mutableString, characters: characters)
            center = reader.textContainerOrigin.y + line.midY + (top - bottom) / 2
        }
        return NSRect(x: glyph.minX, y: center - size.height / 2, width: size.width, height: size.height)
    }

    private func visibleCharacters(of reader: AIReadingTextView) -> NSRange {
        guard let manager = reader.layoutManager, let container = reader.textContainer,
              let scroller = reader.enclosingScrollView else { return NSRange() }
        let origin = reader.textContainerOrigin
        let visible = scroller.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -180)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        return manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    private func clearDisplayFormulaScrollers() {
        hasDisplayFormulaRows = false
        for view in formulaScrollers.values { view.removeFromSuperview() }
        formulaScrollers.removeAll(keepingCapacity: true)
    }

    private func placeDisplayFormulaScrollers(in visible: NSRange) {
        let viewport = reading.documentVisibleRect
        // A tab can be temporarily clipped by its ancestors during activation.
        // Use the same document viewport as visibleCharacters so the rail survives that layout pass.
        guard !viewport.isEmpty, let storage = transcript.textStorage else { return }
        let range = NSIntersectionRange(visible, NSRange(location: 0, length: storage.length))
        var retained = Set<ObjectIdentifier>()
        storage.enumerateAttribute(.attachment, in: range) { value, range, _ in
            guard let formula = value as? AIReadingDisplayFormulaAttachment,
                  let glyph = placementRectangle(range.location, in: transcript) else { return }
            guard formula.overflows(glyph.width) else {
                formula.horizontalOffset = 0
                if let position = formula.positionKey,
                   (storage.attribute(.texeedFormulaGroup, at: range.location, effectiveRange: nil) as? AIFormulaGroup)?.isResolved == true {
                    formulaHorizontalPositions.removeValue(forKey: position)
                }
                return
            }
            guard glyph.intersects(viewport) else { return }
            let key = ObjectIdentifier(formula)
            let view = formulaScrollers[key] ?? {
                let scroller = AIReadingFormulaScrollView(formula)
                scroller.applyTheme(palette)
                scroller.isAnswerMarking = { [weak transcript] in transcript?.annotationMarking == true }
                if let position = formula.positionKey {
                    formula.horizontalOffset = formulaHorizontalPositions[position] ?? 0
                    scroller.onHorizontalPosition = { [weak self] value in
                        self?.formulaHorizontalPositions[position] = value == 0 ? nil : value
                    }
                }
                return scroller
            }()
            let height = formula.paddedHeight + formula.railHeight
            let frame = NSRect(x: glyph.minX, y: glyph.midY - height / 2, width: glyph.width, height: height)
            if view.superview == nil { transcript.addSubview(view) }
            view.characterOffset = range.location
            view.place(in: frame)
            retained.insert(key)
            formulaScrollers[key] = view
        }
        for key in Array(formulaScrollers.keys) where !retained.contains(key) {
            formulaScrollers.removeValue(forKey: key)?.removeFromSuperview()
        }
        updateDisplayFormulaSelection()
    }

    private func placementRectangle(_ offset: Int, in reader: AIReadingTextView) -> NSRect? {
        guard let manager = reader.layoutManager, let container = reader.textContainer,
              offset < (reader.string as NSString).length else { return nil }
        manager.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
        let glyph = manager.glyphIndexForCharacter(at: offset)
        let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        return box.offsetBy(dx: reader.textContainerOrigin.x, dy: reader.textContainerOrigin.y)
    }

    private func appendAnswer(turn: String, turnNumber: Int, headingNumbers: inout [Int], collapsedSections: [String: Bool]? = nil,
                              segment: AIAnswerSegment, links: [(Int, AIBranchLink)],
                              fields: [AIPracticeField], practice: AIPracticePanel?, revision: AIRevisionPanel?,
                              to result: NSMutableAttributedString, attributes: [NSAttributedString.Key: Any], draftOrigin: Bool = false) {
        let source = segment.text as NSString
        var output = result
        let segmentStart = result.length
        var pictureViewport: AIAnswerPictureViewport?
        let firstBodySpan = bodySpans.count
        var standaloneFields: [(offset: Int, singleLine: Bool)] = []
        var inlinePracticeOffsets: [Int] = []
        let practiceParagraphs = segment.presentation?.practiceParagraphs ?? []
        var emittedPracticeParagraphs: [AIAnswerHiddenRange] = []
        var practiceParagraphIndex = 0
        var headingStarts: [Int] = []
        var formulaStarts: [Int] = []
        var formulaLinkStarts: Set<Int> = []
        let listJoins = segment.presentation?.listJoins ?? []
        var projectedListJoins: [Int: Bool] = [:]
        var listJoinIndex = 0
        var codeInlines: [Int] = []
        var hasCodeBlocks = false
        var hasThematicRules = false
        var lastThematicStart = -1
        var listMath: [Int] = []
        var nested: AIReadingTextView?
        let formulas = segment.presentation?.formulas ?? []
        let markdownLinks = segment.presentation?.links ?? []
        let markdownStyles = segment.presentation?.styles ?? []
        let proseTraits: AIAnswerStyle.Traits = [.emphasis, .italic, .strike]
        let hasInlineStyling = markdownStyles.contains { !$0.kind.intersection(proseTraits).isEmpty }
        var markdownLinkIndex = 0
        let tables = segment.presentation?.tables ?? []
        let textHidden = segment.presentation?.textHidden ?? []
        let columns = segment.presentation?.columns ?? []
        let showsColumns = !columns.isEmpty && !draftOrigin
        let wideColumns = showsColumns && usesWideColumns
        let columnSkips = wideColumns ? columns.flatMap(\.outsideCells) : []
        let emptyCells: [Int] = wideColumns ? Set(columns.flatMap(\.cells).filter { cell in
            NSMaxRange(cell.range) <= source.length &&
                source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: cell.range).location == NSNotFound
        }.map(\.start)).sorted() : []
        var emptyCellIndex = 0
        var emptyCellRanges: [Int: NSRange] = [:]
        let structureHidden = (segment.presentation?.quoteHidden ?? []) + (segment.presentation?.listHidden ?? []) + textHidden + columnSkips
        let hidden = structureHidden.isEmpty ? segment.hidden ?? []
            : ((segment.hidden ?? []) + structureHidden).sorted { $0.start < $1.start }
        var hiddenIndex = 0
        var marker = 0
        var formulaIndex = 0
        var fieldIndex = 0
        let editedRange = revision?.editingRow.flatMap { $0.segmentId == segment.id ? $0.sourceRange : nil }
        let selectedRanges = revision.map { panel in
            panel.rows.filter { $0.segmentId == segment.id && panel.selected.contains($0.id) }.compactMap(\.sourceRange)
        } ?? []
        var revisionSourceOffset: Int?
        var fieldOccurrences: [String: Int] = [:]
        let embedded: [(range: NSRange, field: AIPracticeField, occurrence: Int)] = fields.compactMap { field in
            let occurrence = fieldOccurrences[field.token, default: 0]
            fieldOccurrences[field.token] = occurrence + 1
            guard let start = field.start else { return nil }
            let range = NSRange(location: start, length: field.token.utf16.count)
            guard start >= 0, NSMaxRange(range) <= source.length, source.substring(with: range) == field.token else { return nil }
            return (range, field, occurrence)
        }.sorted { $0.range.location < $1.range.location }

        func appendTextRun(_ raw: NSRange, _ style: [NSAttributedString.Key: Any]) {
            guard raw.length > 0 else { return }
            while listJoinIndex < listJoins.count, listJoins[listJoinIndex].start < NSMaxRange(raw) {
                let join = listJoins[listJoinIndex]
                if nested == nil, NSLocationInRange(join.start, raw) {
                    projectedListJoins[output.length + join.start - raw.location] = join.sibling
                }
                listJoinIndex += 1
            }
            bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: output.length, length: raw.length), source: raw, reader: nested))
            let kept = source.substring(with: raw)
            if selectedRanges.isEmpty {
                output.append(AIReadingTypography.chatText(kept, attributes: style))
                return
            }
            let text = NSMutableAttributedString(attributedString: AIReadingTypography.chatText(kept, attributes: style))
            for range in selectedRanges {
                let intersection = NSIntersectionRange(raw, range)
                if intersection.length > 0 {
                    text.addAttribute(.backgroundColor, value: NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35),
                                      range: NSRange(location: intersection.location - raw.location, length: intersection.length))
                }
            }
            output.append(text)
        }

        func appendCodePadding(_ color: NSColor, _ style: [NSAttributedString.Key: Any]) {
            var padding: [NSAttributedString.Key: Any] = [
                .font: AIReadingTypography.inlineCodePaddingFont,
                .texeedAnswerInlineCode: color,
                .texeedAnswerCodePadding: true
            ]
            padding[.paragraphStyle] = style[.paragraphStyle]
            output.append(NSAttributedString(string: "\u{2002}", attributes: padding))
        }

        func appendText(_ raw: NSRange, _ style: [NSAttributedString.Key: Any]) {
            guard !markdownStyles.isEmpty else { appendTextRun(raw, style); return }
            var first = 0
            var last = markdownStyles.count
            while first < last {
                let middle = (first + last) / 2
                if markdownStyles[middle].end <= raw.location { first = middle + 1 }
                else { last = middle }
            }
            var cursor = raw.location
            let end = NSMaxRange(raw)
            for index in first..<markdownStyles.count {
                let item = markdownStyles[index]
                if item.start >= end { break }
                let start = max(cursor, item.start)
                if start > cursor { appendTextRun(NSRange(location: cursor, length: start - cursor), style) }
                let upper = min(end, item.end)
                if item.kind.contains(.thematicBreak), nested == nil {
                    if lastThematicStart != item.start {
                        lastThematicStart = item.start
                        hasThematicRules = true
                        var rule = style
                        rule[.texeedReadingThematicRule] = palette.guide
                        rule[.foregroundColor] = NSColor.clear
                        bodySpans.append(.init(turn: turn, segment: segment, range: .init(location: output.length, length: 1),
                                               source: .init(location: item.start, length: item.length), atom: true, reader: nested))
                        output.append(NSAttributedString(string: "\u{00a0}", attributes: rule))
                    }
                } else if !item.kind.contains(.hidden) {
                    var rendered = readingMarkupStyle(item.kind, from: style)
                    if item.kind.contains(.strike) { (nested ?? transcript).hasAnswerStrike = true }
                    if !hasCodeBlocks, item.kind.contains(.codeBlock), nested == nil { hasCodeBlocks = true }
                    if item.kind.contains(.code), !item.kind.contains(.codeBlock) {
                        (nested ?? transcript).hasAnswerInlineCode = true
                    }
                    if item.kind.contains(.code), rendered[.link] == nil, onOpenSourceReference != nil,
                       item.start >= 0, item.end <= source.length,
                       let reference = AIChatSourceReference(source.substring(with: NSRange(location: item.start, length: item.length))) {
                        rendered[.link] = "texeed-project-source:" + reference.label
                        rendered[.foregroundColor] = palette.accent
                        rendered[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    let codePaper = rendered[.texeedAnswerInlineCode] as? NSColor
                    if nested == nil, codePaper != nil { codeInlines.append(output.length) }
                    if start == item.start, let codePaper { appendCodePadding(codePaper, rendered) }
                    appendTextRun(NSRange(location: start, length: upper - start), rendered)
                    if upper == item.end, let codePaper { appendCodePadding(codePaper, rendered) }
                }
                cursor = upper
            }
            if cursor < end { appendTextRun(NSRange(location: cursor, length: end - cursor), style) }
        }

        func branchText(_ branch: AIBranchLink, _ style: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
            var linked = style
            linked[.link] = (branch.targetTurnId.map { "texeed-turn:" + $0 }) ?? "texeed-branch:" + branch.id
            linked[.foregroundColor] = palette.chatFocus
            linked[.texeedBranchMarker] = true
            linked[.texeedInlineBranchDecoration] = true
            linked[.toolTip] = branch.title
            var outside = style
            outside[.texeedBranchMarker] = true
            outside[.texeedInlineBranchDecoration] = true
            let space = "\u{2009}"
            let advance = NSAttributedString(string: space, attributes: outside).size().width
            outside[.kern] = 3 - advance
            // Treat the short same-conversation chip as an inline button, not a
            // possible wrapping point between its icon and its ordinal.
            if branch.targetTurnId == nil {
                let title = AIReadingTypography.chatText(AIReadingTypography.chatBubble + " " + branch.title,
                                                       attributes: linked, emojiRole: .link)
                let cell = AIReadingBranchLabel(title)
                let attachment = NSTextAttachment()
                attachment.attachmentCell = cell
                cell.measure(available: tableViewportWidth - 6)
                linked[.attachment] = attachment
                return NSMutableAttributedString(string: "\u{fffc}", attributes: linked)
            }
            let result = NSMutableAttributedString(string: space, attributes: outside)
            result.append(AIReadingTypography.chatText(AIReadingTypography.chatBubble + "\u{2060} \u{2060}" + branch.title,
                                                       attributes: linked, emojiRole: .link))
            result.append(NSAttributedString(string: space, attributes: outside))
            return result
        }

        func appendBranch(_ branch: AIBranchLink, _ style: [NSAttributedString.Key: Any]) {
            let text = branchText(branch, style)
            // The cross-chat cell includes its own exterior margins in its layout width.
            let local = branch.targetTurnId == nil ? NSRange(location: 0, length: 1) : NSRange(location: 1, length: text.length - 2)
            text.addAttribute(.texeedTurnLinkOrigin, value: branch.id, range: local)
            turnLinkOrigins[branch.id] = .init(turn: turn, destination: branch.targetTurnId ?? branch.id,
                                              opensConversation: branch.targetTurnId == nil, label: branch.title,
                                              reader: nested, range: NSRange(location: output.length + local.location, length: local.length))
            if branch.targetTurnId == nil { nested?.hasTableBranchLinks = true }
            output.append(text)
        }

        func appendEditor() {
            guard let revision, revisionSourceOffset == nil else { return }
            revisionSourceOffset = result.length
            appendReadingSpacer(revision, size: NSSize(width: tableViewportWidth, height: revision.editorHeight),
                                 to: result, attributes: attributes)
        }

        func appendInline(_ raw: NSRange, _ style: [NSAttributedString.Key: Any], inTable: Bool = false) {
            guard !inTable, let editedRange, NSIntersectionRange(editedRange, raw).length > 0 else {
                appendUnedited(raw, style, inTable: inTable)
                return
            }
            if raw.location < editedRange.location {
                appendUnedited(NSRange(location: raw.location, length: editedRange.location - raw.location), style, inTable: false)
            }
            appendEditor()
            let tail = NSMaxRange(editedRange)
            if tail < NSMaxRange(raw) {
                appendUnedited(NSRange(location: tail, length: NSMaxRange(raw) - tail), style, inTable: false)
            }
        }

        func appendUnedited(_ raw: NSRange, _ style: [NSAttributedString.Key: Any], inTable: Bool) {
            var cursor = raw.location
            while marker < links.count, links[marker].0 < cursor { marker += 1 }
            while emptyCellIndex < emptyCells.count, emptyCells[emptyCellIndex] < cursor { emptyCellIndex += 1 }
            while cursor <= NSMaxRange(raw) {
                let emptyCell = !inTable && emptyCellIndex < emptyCells.count && emptyCells[emptyCellIndex] <= NSMaxRange(raw)
                    ? emptyCells[emptyCellIndex] : Int.max
                if emptyCell == cursor {
                    var invisible = style
                    let thin = (style[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                        ?? NSMutableParagraphStyle()
                    thin.minimumLineHeight = 0.001
                    thin.maximumLineHeight = thin.minimumLineHeight
                    invisible[.paragraphStyle] = thin
                    invisible[.texeedReadingStructuralSeparator] = true
                    if output.length > 0, ![10, 13].contains((output.string as NSString).character(at: output.length - 1)) {
                        output.append(NSAttributedString(string: "\n", attributes: style))
                    }
                    emptyCellRanges[emptyCell] = NSRange(location: output.length, length: 2)
                    output.append(NSAttributedString(string: "\u{2063}\n", attributes: invisible))
                    emptyCellIndex += 1
                    continue
                }
                while formulaIndex < formulas.count, formulas[formulaIndex].start < cursor { formulaIndex += 1 }
                while fieldIndex < embedded.count, embedded[fieldIndex].range.location < cursor { fieldIndex += 1 }
                var formula = formulaIndex < formulas.count ? formulas[formulaIndex] : nil
                if let current = formula, NSMaxRange(current.range) > NSMaxRange(raw) { formula = nil }
                let candidate = fieldIndex < embedded.count ? embedded[fieldIndex] : nil
                let fieldOffset = candidate.flatMap { NSMaxRange($0.range) <= NSMaxRange(raw) ? $0.range.location : nil } ?? Int.max
                while hiddenIndex < hidden.count, NSMaxRange(hidden[hiddenIndex].range) <= cursor { hiddenIndex += 1 }
                let hiddenRange = hiddenIndex < hidden.count ? NSIntersectionRange(hidden[hiddenIndex].range, raw) : NSRange()
                let hiddenOffset = hiddenRange.length > 0 ? max(cursor, hiddenRange.location) : Int.max
                let markerOffset = marker < links.count ? max(cursor, links[marker].0) : Int.max
                while markdownLinkIndex < markdownLinks.count, markdownLinks[markdownLinkIndex].start < cursor {
                    markdownLinkIndex += 1
                }
                let link = markdownLinkIndex < markdownLinks.count ? markdownLinks[markdownLinkIndex] : nil
                let linkOffset = link.flatMap { NSMaxRange($0.range) <= NSMaxRange(raw) ? $0.start : nil } ?? Int.max
                if emptyCell < hiddenOffset && emptyCell < min(formula?.start ?? Int.max, fieldOffset, markerOffset, linkOffset) {
                    appendText(NSRange(location: cursor, length: emptyCell - cursor), style)
                    cursor = emptyCell
                } else if hiddenOffset < min(formula?.start ?? Int.max, fieldOffset, markerOffset, linkOffset) {
                    appendText(NSRange(location: cursor, length: hiddenOffset - cursor), style)
                    cursor = min(NSMaxRange(hiddenRange), emptyCell)
                    while marker < links.count, links[marker].0 < cursor { marker += 1 }
                } else if markerOffset <= NSMaxRange(raw), markerOffset <= min(formula?.start ?? Int.max, fieldOffset, linkOffset) {
                    appendText(NSRange(location: cursor, length: markerOffset - cursor), style)
                    appendBranch(links[marker].1, style)
                    cursor = markerOffset
                    marker += 1
                } else if let link, linkOffset < Int.max, linkOffset <= min(formula?.start ?? Int.max, fieldOffset) {
                    appendText(NSRange(location: cursor, length: linkOffset - cursor), style)
                    markdownLinkIndex += 1
                    if let alternative = link.imageAlternative {
                        let beginning = output.length
                        let url = AIReadingPicture.url(for: link.destination, in: projectRoot)
                        if let url {
                            if nested == nil && !historyOnly && !draftOrigin && pictureViewport == nil {
                                pictureViewport = AIAnswerPictureViewport(firstCharacter: segmentStart)
                            }
                            appendPicture(AIReadingPicture(url: url, alternative: alternative,
                                                          projectsFromBaseline: preciseHistoryLayout && nested == nil,
                                                          answerViewport: nested == nil ? pictureViewport : nil),
                                          to: output, attributes: style)
                        } else {
                            output.append(AIReadingTypography.chatText("[图片] " + alternative, attributes: style))
                        }
                        bodySpans.append(.init(turn: turn, segment: segment,
                                               range: NSRange(location: beginning, length: output.length - beginning),
                                               source: link.range, atom: true, reader: nested))
                        cursor = NSMaxRange(link.range)
                        continue
                    }
                    var linked = style
                    if let destination = link.destination {
                        linked[.foregroundColor] = palette.accent
                        linked[.underlineStyle] = NSUnderlineStyle.single.rawValue
                        if destination.hasPrefix("#") {
                            let label = String(destination.dropFirst())
                            linked[.toolTip] = "跳转到公式 " + (label.removingPercentEncoding ?? label)
                        } else { linked[.toolTip] = destination }
                        if let target = link.target {
                            let targetID = "\(turn)/\(segment.id)/\(link.start)"
                            equationDestinations[targetID] = target
                            linked[.link] = "texeed-equation-jump:" + targetID
                        } else { linked[.link] = destination }
                    }
                    appendInline(link.label, linked, inTable: inTable)
                    cursor = NSMaxRange(link.range)
                    while marker < links.count, links[marker].0 < cursor {
                        appendBranch(links[marker].1, style)
                        marker += 1
                    }
                } else if let candidate, fieldOffset < (formula?.start ?? Int.max), let practice {
                    let textField = candidate.field.type == "text" || candidate.field.type == "textarea"
                    let span = inTable ? raw : source.lineRange(for: candidate.range)
                    while practiceParagraphIndex < practiceParagraphs.count,
                          practiceParagraphs[practiceParagraphIndex].range.upperBound <= candidate.range.location {
                        practiceParagraphIndex += 1
                    }
                    let paragraph = !inTable && practiceParagraphIndex < practiceParagraphs.count &&
                        NSLocationInRange(candidate.range.location, practiceParagraphs[practiceParagraphIndex].range)
                        ? practiceParagraphs[practiceParagraphIndex] : nil
                    let standalone = textField &&
                        source.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines) == candidate.field.token
                    if !standalone {
                        appendText(NSRange(location: cursor, length: candidate.range.location - cursor), style)
                    } else if !inTable, cursor < span.location {
                        appendText(NSRange(location: cursor, length: span.location - cursor), style)
                    }
                    let followsReadingWidth = standalone && !inTable
                    let control = practice.inlineControl(segmentId: segment.id, field: candidate.field,
                        occurrence: candidate.occurrence, multiline: followsReadingWidth && candidate.field.type == "textarea")
                    let width = followsReadingWidth ? tableViewportWidth : control.preferredWidth
                    let start = output.length
                    if followsReadingWidth, paragraph == nil { standaloneFields.append((start, control.hasSingleLine)) }
                    let height = control.preferredHeight(forWidth: width)
                    appendReadingSpacer(control, size: NSSize(width: width, height: height), to: output, attributes: style,
                                        reader: nested, followsReadingWidth: followsReadingWidth, stretchesToCell: inTable && standalone,
                                        baselineFromTop: control.readingBaselineFromTop)
                    if !followsReadingWidth || paragraph != nil {
                        output.addAttribute(.texeedInlinePracticeControl, value: true, range: NSRange(location: start, length: 1))
                        if !inTable { inlinePracticeOffsets.append(start) }
                        if let paragraph, paragraph.start != emittedPracticeParagraphs.last?.start {
                            emittedPracticeParagraphs.append(paragraph)
                        }
                    }
                    if inTable {
                        output.addAttribute(.texeedTableControlSource, value: candidate.field.token,
                                            range: NSRange(location: start, length: 1))
                        output.addAttribute(.texeedTableFieldFeedback,
                                            value: AIReadingTable.FieldFeedback(sourceOffset: candidate.range.location,
                                                                                width: control.feedbackWidth),
                                            range: NSRange(location: start, length: 1))
                    }
                    bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: start, length: 1),
                                           source: candidate.range, atom: true, reader: nested))
                    cursor = inTable && standalone ? NSMaxRange(raw) : NSMaxRange(candidate.range)
                    if followsReadingWidth {
                        while cursor < NSMaxRange(raw), [9, 32].contains(source.character(at: cursor)) { cursor += 1 }
                    }
                    fieldIndex += 1
                } else if let formula {
                    appendText(NSRange(location: cursor, length: formula.start - cursor), style)
                    var renderedStyle = style
                    if formula.display, !inTable {
                        if output.length > 0, (result.string as NSString).character(at: output.length - 1) != 10,
                           (result.string as NSString).character(at: output.length - 1) != 13 {
                            output.append(NSAttributedString(string: "\n", attributes: style))
                        }
                        let paragraph = (style[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                            ?? NSMutableParagraphStyle()
                        paragraph.firstLineHeadIndent += 72
                        paragraph.headIndent += 72
                        paragraph.tailIndent = 0
                        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: formulaNumberTabStop)]
                        renderedStyle[.paragraphStyle] = paragraph
                    }
                    let start = output.length
                    let formulaGroup: AIFormulaGroup?
                    if !inTable, !formula.display, formula.reference == nil {
                        listMath.append(start)
                    }
                    let numberFont = AIReadingTypography.displayEquationNumber
                    if let reference = formula.reference {
                        formulaGroup = nil
                        var linked = renderedStyle
                        let targetID = "\(turn)/\(segment.id)/\(formula.start)"
                        if formula.historicalPreview != nil {
                            historicalEquationLinks[targetID] = formula
                            linked[.link] = "texeed-history-equation:" + targetID
                            linked[.foregroundColor] = palette.accent
                            if formula.target == nil { linked[.toolTip] = "预览此历史版本保存时引用的公式。" }
                        } else if formula.parenthesize == true || Self.isQualifiedEquation(reference) {
                            liveEquationLinks[targetID] = formula
                            linked[.link] = "texeed-equation:" + targetID
                            linked[.foregroundColor] = palette.accent
                        } else if let target = formula.target {
                            equationDestinations[targetID] = target
                            linked[.link] = "texeed-equation-jump:" + targetID
                            linked[.foregroundColor] = palette.accent
                            linked[.toolTip] = "跳转到公式 " + reference
                        } else {
                            linked[.link] = "#" + reference
                            linked[.foregroundColor] = palette.accent
                            linked[.toolTip] = "跳转到公式 " + reference
                        }
                        if linked[.toolTip] == nil {
                            linked[.toolTip] = "单击预览公式，双击跳转。Enter 预览，Ctrl+Enter 跳转。"
                        }
                        let title = formula.number ?? (reference + " ?")
                        let visible = formula.parenthesize == true ? "(" + title + ")" : title
                        output.append(NSAttributedString(string: visible, attributes: linked))
                    } else {
                        let displayRow: AIFormulaGroup.DisplayRow?
                        if formula.display, !inTable {
                            formulaStarts.append(start)
                            let numberWidth = formula.number.map { (("(" + $0 + ")") as NSString).size(withAttributes: [.font: numberFont]).width }
                            let position = historyPage == nil && revision == nil && !draftOrigin
                                ? AIFormulaGroup.DisplayRow.PositionKey(turn: turn, segment: segment.id,
                                                                        offset: formula.start, source: formula.source)
                                : nil
                            displayRow = .init(numberWidth: numberWidth, horizontalRailHeight: preciseHistoryLayout ? 12 : nil,
                                               positionKey: position)
                            hasDisplayFormulaRows = true
                        } else { displayRow = nil }
                        formulaGroup = appendFormula(formula.specification, copy: source.substring(with: formula.range),
                                                     clipboardTeX: formula.copyTex, to: output, attributes: renderedStyle,
                                                     inTable: inTable, displayRow: displayRow)
                    }
                    bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: start, length: output.length - start),
                                           source: formula.range, atom: true, reader: nested))
                    cursor = NSMaxRange(formula.range)
                    formulaIndex += 1
                    let hasIndependentRow = formula.display && !inTable
                    if !hasIndependentRow {
                        while marker < links.count, links[marker].0 <= cursor {
                            appendBranch(links[marker].1, renderedStyle)
                            marker += 1
                        }
                    }
                    if formula.display, let number = formula.number, formula.reference == nil {
                        if !inTable { renderedFormulaNumberTabStop = formulaNumberTabStop }
                        var tagStyle = renderedStyle
                        tagStyle[.font] = numberFont
                        tagStyle[.foregroundColor] = palette.chatMuted
                        tagStyle[.texeedBranchMarker] = true
                        output.append(NSAttributedString(string: inTable ? " " : "\t", attributes: tagStyle))
                        tagStyle[.texeedDisplayFormulaNumber] = formulaGroup
                        if !inTable, let figure = output.attribute(.attachment, at: start, effectiveRange: nil) as? AIReadingDisplayFormulaAttachment,
                           let paragraph = renderedStyle[.paragraphStyle] as? NSParagraphStyle {
                            let left = max(paragraph.firstLineHeadIndent, paragraph.headIndent)
                            tagStyle[.baselineOffset] = figure.captionOffset(leading: left, right: formulaNumberTabStop)
                        }
                        output.append(NSAttributedString(string: "(" + number + ")", attributes: tagStyle))
                    }
                    if hasIndependentRow, marker < links.count, links[marker].0 <= cursor {
                        // The formula and number share a row. Its references flow after the row.
                        var separator = renderedStyle
                        separator[.texeedBranchMarker] = true
                        output.append(NSAttributedString(string: "\n", attributes: separator))
                        formulaLinkStarts.insert(output.length)
                        while marker < links.count, links[marker].0 <= cursor {
                            appendBranch(links[marker].1, style)
                            marker += 1
                        }
                        renderedStyle = style
                    }
                    if hasIndependentRow, cursor < NSMaxRange(raw),
                       ![10, 13].contains(source.character(at: cursor)) {
                        output.append(NSAttributedString(string: "\n", attributes: renderedStyle))
                    }
                } else {
                    appendText(NSRange(location: cursor, length: NSMaxRange(raw) - cursor), style)
                    return
                }
            }
        }

        func lineBreakEnd(at start: Int) -> Int {
            var end = start
            if end < source.length, source.character(at: end) == 13 { end += 1 }
            if end < source.length, source.character(at: end) == 10 { end += 1 }
            return end
        }

        var tableIndex = 0
        func appendBody(from first: Int, to last: Int) {
            var cursor = first
            while tableIndex < tables.count, tables[tableIndex].start < last {
                let table = tables[tableIndex]
                tableIndex += 1
                guard table.start >= cursor, NSMaxRange(table.range) <= last, !table.rows.isEmpty else { continue }
                guard table.rows.contains(where: { !$0.isEmpty }) else { continue }
                var previousLine = table.start
                if previousLine > cursor, source.character(at: previousLine - 1) == 10 { previousLine -= 1 }
                if previousLine > cursor, source.character(at: previousLine - 1) == 13 { previousLine -= 1 }
                while previousLine > cursor, [9, 32].contains(source.character(at: previousLine - 1)) { previousLine -= 1 }
                let prefixEnd = previousLine > cursor && [10, 13].contains(source.character(at: previousLine - 1))
                    ? previousLine : table.start
                appendInline(NSRange(location: cursor, length: prefixEnd - cursor), attributes)

                let key = TableIdentity(conversation: current?.id ?? "", turn: turn, segment: segment.id, sourceOffset: table.start)
                let view = readingTable(key: key, draftOrigin: draftOrigin)
                let tableWidth = draftOrigin ? draftTableViewportWidth : tableViewportWidth
                let buffer = NSMutableAttributedString()
                output = buffer
                nested = view.textView as? AIReadingTextView
                nested?.hasAnswerInlineCode = false
                nested?.hasTableBranchLinks = false
                let cellParagraph = NSMutableParagraphStyle()
                cellParagraph.minimumLineHeight = AIReadingTypography.lineHeight
                var cellRanges: [[AIReadingTable.Cell]] = []
                for cells in table.rows {
                    var rowRanges: [AIReadingTable.Cell] = []
                    for cell in cells {
                        let start = buffer.length
                        var cellAttributes = attributes
                        cellAttributes[.paragraphStyle] = cellParagraph
                        if cell.start >= table.start, NSMaxRange(cell.range) <= NSMaxRange(table.range) {
                            appendInline(cell.range, cellAttributes, inTable: true)
                        }
                        cellAttributes[.texeedTableBoundary] = true
                        buffer.append(NSAttributedString(string: "\n", attributes: cellAttributes))
                        rowRanges.append(.init(range: NSRange(location: start, length: buffer.length - start), alignment: cell.alignment))
                    }
                    cellRanges.append(rowRanges)
                }
                output = result
                nested = nil
                let original = source.substring(with: table.range)
                if !draftOrigin, buffer.length > 0 {
                    var hasForm = false
                    buffer.enumerateAttribute(.texeedTableControlSource, in: NSRange(location: 0, length: buffer.length)) { field, _, stop in
                        if field != nil { hasForm = true; stop.pointee = true }
                    }
                    if hasForm, let headers = cellRanges.first {
                        for cell in headers { buffer.addAttribute(.font, value: AIReadingTypography.body, range: cell.range) }
                    }
                }
                view.install(content: buffer, rows: cellRanges, originalSource: original, viewportWidth: tableWidth, palette: palette)

                if result.length > 0, ![10, 13].contains((result.string as NSString).character(at: result.length - 1)) {
                    result.append(NSAttributedString(string: "\n", attributes: attributes))
                }
                let placeholder = NSMutableAttributedString(attributedString: NSAttributedString(attachment: spacer(
                    NSSize(width: tableWidth, height: view.preferredHeight))))
                var tableAttributes = attributes
                let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = view.ordinaryRows ? 10 : 6
                paragraph.paragraphSpacing = 16
                tableAttributes[.paragraphStyle] = paragraph
                placeholder.addAttributes(tableAttributes, range: NSRange(location: 0, length: placeholder.length))
                placeholder.addAttribute(.texeedEmbeddedTable, value: view.textView, range: NSRange(location: 0, length: placeholder.length))
                tableAttributes[.texeedTableBoundary] = true
                placeholder.append(NSAttributedString(string: "\n", attributes: tableAttributes))
                tablePlacements.append(.init(offset: result.length, key: key, view: view, spacerSize: NSSize(width: tableWidth, height: view.preferredHeight), draftOrigin: draftOrigin))
                bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: result.length, length: 1),
                                       source: table.range, atom: true))
                result.append(placeholder)

                cursor = lineBreakEnd(at: NSMaxRange(table.range))
                var nextLine = cursor
                while nextLine < source.length, [9, 32].contains(source.character(at: nextLine)) { nextLine += 1 }
                let separatorEnd = lineBreakEnd(at: nextLine)
                if separatorEnd > nextLine { cursor = separatorEnd }
            }
            if cursor < last { appendInline(NSRange(location: cursor, length: last - cursor), attributes) }
        }

        var cursor = 0
        for section in AIHeadingFolding(segment, wideColumns: wideColumns).sections {
            let heading = section.heading
            headingNumbers[heading.level - 1] += 1
            for index in heading.level..<headingNumbers.count { headingNumbers[index] = 0 }
            guard heading.start >= cursor else { continue }
            appendBody(from: cursor, to: heading.start)
            if let editedRange, NSIntersectionRange(editedRange, NSRange(location: heading.start, length: heading.end - heading.start)).length > 0 {
                appendEditor()
                result.append(NSAttributedString(string: "\n", attributes: attributes))
                cursor = heading.end
                continue
            }
            let start = result.length
            let number = headingNumbers.prefix(heading.level).map(String.init).joined(separator: ".")
            var markerStyle = attributes
            markerStyle[.foregroundColor] = palette.chatHeading
            markerStyle[.texeedBranchMarker] = true
            let marker = "[\(turnNumber):\(number)]\u{2002}"
            markerStyle[.baselineOffset] = AIReadingTypography.headingNumberOffset(marker,
                before: source.substring(with: heading.titleRange), attributes: attributes)
            result.append(NSAttributedString(string: marker, attributes: markerStyle))
            if heading.titleLength > 0 { appendInline(heading.titleRange, attributes) }
            let closed = section.foldable && collapsedSections?[heading.key] == true
            if closed {
                var hint = markerStyle
                hint[.foregroundColor] = palette.chatMuted
                hint[.font] = AIReadingTypography.foldHint
                hint.removeValue(forKey: .baselineOffset)
                result.append(NSAttributedString(string: "（已折叠）", attributes: hint))
            }
            headingStarts.append(start)
            if section.foldable {
                headingControls.append(.init(turnID: turn, key: heading.key,
                                             range: NSRange(location: start, length: result.length - start)))
            }
            result.append(NSAttributedString(string: "\n", attributes: attributes))
            cursor = closed ? section.end : heading.end
        }
        appendBody(from: cursor, to: source.length)
        var hasQuotes = false
        var hasLists = false
        let quotes = segment.presentation?.quotes ?? []
        let listItems = segment.presentation?.listItems ?? []
        if !quotes.isEmpty || !listItems.isEmpty || !emittedPracticeParagraphs.isEmpty {
            let spans = bodySpans[firstBodySpan...].filter { $0.reader == nil }
            func project<T>(_ elements: [T], bounds: (T) -> (Int, Int)) -> [(NSRange, T)] {
                var start = 0
                return elements.compactMap { element in
                    let (low, high) = bounds(element)
                    guard low >= 0 && low < high else { return nil }
                    while start < spans.count, NSMaxRange(spans[start].source) <= low { start += 1 }
                    let interval = NSRange(location: low, length: high - low)
                    var projected: NSRange?
                    for span in spans[start...] {
                        if span.source.location >= high { break }
                        let touched = NSIntersectionRange(span.source, interval)
                        guard touched.length > 0 else { continue }
                        let visible = span.atom ? span.range : NSRange(
                            location: span.range.location + touched.location - span.source.location, length: touched.length)
                        projected = projected.map { NSUnionRange($0, visible) } ?? visible
                    }
                    return projected.map { ($0, element) }
                }
            }
            let leading = (attributes[.paragraphStyle] as? NSParagraphStyle)?.headIndent ?? 0
            hasQuotes = AIReadingQuote.install(project(quotes) { ($0.start, $0.end) }.map { ($0.0, $0.1.level, CGFloat($0.1.listLeading ?? 0)) },
                                               into: result, baseLeading: leading, color: palette.accent)
            hasLists = AIReadingListItem.install(project(listItems) { ($0.start, $0.end) },
                                                into: result, color: attributes[.foregroundColor] as? NSColor ?? palette.ink)
            for (range, _) in project(emittedPracticeParagraphs, bounds: { ($0.start, $0.range.upperBound) }) {
                var offset = range.location
                while offset < range.upperBound {
                    inlinePracticeOffsets.append(offset)
                    offset = result.mutableString.lineRange(for: NSRange(location: offset, length: 1)).upperBound
                }
            }
            if hasQuotes { transcript.hasAnswerQuotes = true }
            if hasLists { transcript.hasAnswerLists = true }
            if hasQuotes || hasLists { hasReadingJoinBaselines = true }
        }
        if hasThematicRules {
            transcript.hasAnswerThematicRules = true
            hasReadingJoinBaselines = true
        }
        if hasInlineStyling || !textHidden.isEmpty { hasReadingJoinBaselines = true }
        let alignMixedLines = !historyOnly && !draftOrigin
        if alignMixedLines && (!projectedListJoins.isEmpty || !codeInlines.isEmpty || !listMath.isEmpty) { hasReadingJoinBaselines = true }
        if !inlinePracticeOffsets.isEmpty { hasReadingJoinBaselines = true }
        AIReadingParagraphGaps.apply(to: result, contentStart: segmentStart,
                                     fields: standaloneFields, inlinePracticeOffsets: inlinePracticeOffsets,
                                     headings: headingStarts, formulas: formulaStarts,
                                     formulaLinkStarts: formulaLinkStarts,
                                     listJoins: projectedListJoins, listMath: listMath,
                                     hasCodeBlocks: hasCodeBlocks, hasQuotes: hasQuotes, hasLists: hasLists,
                                     hasThematicRules: hasThematicRules, hasInlineStyling: hasInlineStyling, alignMixedLines: alignMixedLines,
                                     hasLexicalProjection: !textHidden.isEmpty, revisionSourceOffset: revisionSourceOffset,
                                     proseGap: revision == nil ? AIReadingTypography.paragraphGap : AIRevisionPanel.paragraphGap)
        if let pictureViewport {
            answerPictureViewports.append(pictureViewport)
            configurePictureFlowParagraphs(result, in: NSRange(location: segmentStart, length: result.length - segmentStart))
            hasReadingJoinBaselines = true
        }
        if showsColumns {
            let width = answerColumnWidth
            renderedColumnMode = wideColumns
            renderedColumnWidth = width
            if wideColumns {
                let spans = Array(bodySpans[firstBodySpan...].filter { $0.reader == nil })
                let leading = (attributes[.paragraphStyle] as? NSParagraphStyle)?.headIndent ?? 0
                installAnswerColumns(columns, spans: spans, emptyCells: emptyCellRanges, width: width, leading: leading, in: result)
            }
        }
    }

    private func installAnswerColumns(_ groups: [AIAnswerColumns], spans: [BodySpan], emptyCells: [Int: NSRange],
                                      width: CGFloat, leading: CGFloat, in result: NSMutableAttributedString) {
        func visible(_ source: NSRange) -> NSRange? {
            var start = 0, end = spans.count
            while start < end {
                let middle = (start + end) / 2
                if NSMaxRange(spans[middle].source) <= source.location { start = middle + 1 }
                else { end = middle }
            }
            var range: NSRange?
            for span in spans[start...] {
                if span.source.location >= NSMaxRange(source) { break }
                let contact = NSIntersectionRange(span.source, source)
                guard contact.length > 0 else { continue }
                let piece = span.atom ? span.range : NSRange(location: span.range.location + contact.location - span.source.location,
                                                             length: contact.length)
                range = range.map { NSUnionRange($0, piece) } ?? piece
            }
            return range
        }
        let content = result.mutableString
        var ancestors: [(AIAnswerColumns, AIReadingColumns)] = []
        for group in groups {
            while let enclosing = ancestors.last, NSMaxRange(enclosing.0.range) <= group.start { ancestors.removeLast() }
            let cells = group.cells.compactMap { emptyCells[$0.start] ?? visible($0.range) }
            guard cells.count == group.cells.count, cells.count >= 2 else { continue }
            let parent: (AIReadingColumns, Int)? = ancestors.last.flatMap { model, table in
                model.cells.firstIndex(where: { NSLocationInRange(group.start, $0.range) }).map { (table, $0) }
            }
            let table = AIReadingColumns(columns: cells.count, width: width, leading: leading, parentCell: parent)
            ancestors.append((group, table))
            for (i, cell) in cells.enumerated() {
                let block = table.cell(i, borderColor: palette.guide)
                let paragraphs = content.paragraphRange(for: cell)
                var rowStart = paragraphs.location
                while rowStart < NSMaxRange(paragraphs) {
                    let line = content.paragraphRange(for: NSRange(location: rowStart, length: 1))
                    let inherited = result.attribute(.paragraphStyle, at: rowStart, effectiveRange: nil) as? NSParagraphStyle
                    let style = inherited?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                    style.textBlocks += [block]
                    if parent == nil {
                        style.firstLineHeadIndent = max(0, style.firstLineHeadIndent - leading)
                        style.headIndent = max(0, style.headIndent - leading)
                    }
                    style.tailIndent = 0
                    result.addAttribute(.paragraphStyle, value: style, range: line)
                    result.addAttribute(.texeedAnswerColumnParagraph, value: table, range: line)
                    rowStart = NSMaxRange(line)
                }
            }
            if let first = cells.first, let last = cells.last { columnPlacements.append((table, NSUnionRange(first, last))) }
        }
    }

    private func readingMarkupStyle(_ kind: AIAnswerStyle.Traits, from base: [NSAttributedString.Key: Any])
        -> [NSAttributedString.Key: Any] {
        var style = base
        if kind.contains(.emphasis), base[.link] == nil {
            style[.foregroundColor] = AIReadingTypography.emphasisColor(dark: palette.dark)
        }
        if kind.contains(.strike) { style[.texeedReadingStrike] = style[.foregroundColor] as? NSColor ?? palette.chatInk }
        if kind.contains(.code) || kind.contains(.codeBlock) {
            style[.font] = AIReadingTypography.code
            if kind.contains(.codeBlock), let baseLine = base[.paragraphStyle] as? NSParagraphStyle,
               let paragraph = baseLine.mutableCopy() as? NSMutableParagraphStyle {
                transcript.hasAnswerCodeBlocks = true
                hasReadingJoinBaselines = true
                style[.texeedAnswerCodeBlock] = palette.panel
                style[.texeedReadingCodeBaseline] = true
                paragraph.minimumLineHeight = AIReadingParagraphGaps.codeLineHeight
                paragraph.maximumLineHeight = AIReadingParagraphGaps.codeLineHeight
                paragraph.lineSpacing = 0
                // Match the existing selectable paragraph; this is not a nested scroller.
                paragraph.lineBreakMode = .byWordWrapping
                paragraph.firstLineHeadIndent += AIReadingParagraphGaps.codePadding
                paragraph.headIndent += AIReadingParagraphGaps.codePadding
                paragraph.tailIndent = min(0, paragraph.tailIndent) - AIReadingParagraphGaps.codePadding
                style[.paragraphStyle] = paragraph
            } else {
                style[.texeedAnswerInlineCode] = palette.panel
            }
        } else if kind.contains(.italic) {
            style[.font] = AIReadingTypography.obliqueBody
        }
        return style
    }

    @discardableResult
    private func appendFormula(_ spec: AIMathSpec, copy: String, clipboardTeX: String? = nil, to result: NSMutableAttributedString,
                               attributes: [NSAttributedString.Key: Any], wraps: Bool = true, inTable: Bool = false,
                               displayRow: AIFormulaGroup.DisplayRow? = nil) -> AIFormulaGroup {
        hasReadingFormulas = true
        let group = AIFormulaGroup(spec, source: copy, clipboardTeX: clipboardTeX, wraps: wraps, inTable: inTable, displayRow: displayRow)
        result.append(formulaAssets.attributedFormula(group, color: palette.chatInk, attributes: attributes))
        return group
    }

    private func appendQuotedPreview(_ anchor: AIAnswerAnchor, to result: NSMutableAttributedString,
                                     attributes: [NSAttributedString.Key: Any], scrollDisplay: Bool = false) {
        if anchor.previewKind == "image",
           let url = AIReadingPicture.url(for: anchor.previewImageUri, in: projectRoot) {
            appendPicture(AIReadingPicture(url: url, alternative: anchor.previewSource ?? "",
                                           maximumWidth: scrollDisplay ? 700 : nil),
                          to: result, attributes: attributes)
            return
        }
        if anchor.previewKind == "formula", let tex = anchor.previewSource, !tex.isEmpty {
            let display = scrollDisplay || anchor.previewNumber != nil || anchor.quote.hasPrefix("$$") || anchor.quote.hasPrefix("\\[")
            let scrolls = scrollDisplay && display
            var numberAttributes = attributes
            if scrolls {
                numberAttributes[.font] = AIReadingTypography.displayEquationNumber
                numberAttributes[.texeedBranchMarker] = true
                hasDisplayFormulaRows = true
            }
            let number = (anchor.previewNumber ?? (scrollDisplay ? "1" : nil))
                .map { NSAttributedString(string: " (" + $0 + ")", attributes: numberAttributes) }
            let row: AIFormulaGroup.DisplayRow? = scrolls ? .init(numberWidth: number?.size().width) : nil
            appendFormula(.init(source: tex, display: display), copy: anchor.quote, to: result, attributes: attributes, displayRow: row)
            if let number { result.append(number) }
        } else if let parts = anchor.previewParts, !parts.isEmpty {
            for part in parts {
                if part.kind == "formula" {
                    appendFormula(.init(source: part.text, display: part.display == true), copy: part.copyTex ?? part.text,
                                  to: result, attributes: attributes)
                } else { result.append(AIReadingTypography.chatText(part.text, attributes: attributes, emojiRole: .preview)) }
            }
        } else {
            result.append(AIReadingTypography.chatText(anchor.quote, attributes: attributes, emojiRole: .preview))
        }
    }

    private func appendSentQuestion(_ model: AISentQuestion, turnID: String, references: [AIReference],
                                    attributes: [NSAttributedString.Key: Any], metadata: [NSAttributedString.Key: Any],
                                    to result: NSMutableAttributedString, at offsetInTranscript: Int = 0) {
        let start = result.length
        var pieces: [CitationSpan.Piece] = []
        var offset = 0
        for row in model.rows {
            let rowStart = result.length
            let key = "\(turnID):\(row.index)"
            let reference = references.first { $0.ownerId == "turn:" + key }
            var style = attributes
            if let reference {
                visibleReferences[key] = reference
                style[.link] = "texeed-reference:" + key
                style[.foregroundColor] = palette.accent
                style[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if let copyText = row.copyText {
                style[.texeedReferenceCopy] = copyText
                style[.texeedSentCitation] = key
            }
            func append(_ text: String, using style: [NSAttributedString.Key: Any] = [:], formula: AIMathSpec? = nil,
                        layoutText: String? = nil) {
                guard !text.isEmpty else { return }
                let begin = result.length
                if let formula { appendFormula(formula, copy: text, to: result, attributes: style, wraps: false) }
                else { result.append(AIReadingTypography.chatText(layoutText ?? text, attributes: style, emojiRole: .preview)) }
                let length = text.utf16.count
                pieces.append(.init(visible: NSRange(location: offsetInTranscript + begin, length: result.length - begin),
                                    source: NSRange(location: offset, length: length), atomic: formula != nil || layoutText != nil))
                offset += length
            }
            append(row.prefix, using: style)
            for part in row.parts {
                append(part.text, using: style, formula: part.formula.map { AIMathSpec(source: $0, display: part.display) })
            }
            if reference?.attachmentOnly == true {
                sentAttachmentLinks[key] = .init(turn: turnID, index: row.index, title: row.parts.map(\.text).joined(),
                                                range: NSRange(location: offsetInTranscript + rowStart, length: result.length - rowStart))
            }
            if reference?.citationHistory != nil {
                var history = metadata
                history[.link] = "texeed-citation-history:" + key
                history[.toolTip] = "查看批注时的版本"
                history[.texeedBranchMarker] = true
                result.append(AIReadingTypography.chatText("　原文已更新", attributes: history))
            }
            append("\r\n", using: attributes, layoutText: "\n")
        }
        citationSpans.append(.init(turn: turnID, model: model,
                                   range: NSRange(location: offsetInTranscript + start, length: result.length - start),
                                   pieces: pieces))
    }

    private func appendSentAttachmentPreview(_ turn: String, lanes: AIReadingLanes, to result: NSMutableAttributedString,
                                              attributes: [NSAttributedString.Key: Any]) {
        guard let preview = sentAttachmentPreview, preview.turn == turn else { return }
        preview.apply(index: preview.index, ink: palette.chatInk)
        appendReadingSpacer(preview, size: NSSize(width: max(1, lanes.footerWidth - 8), height: AISentAttachmentPreview.rowHeight),
                            to: result, attributes: attributes)
        result.append(NSAttributedString(string: "\n", attributes: attributes))
    }

    @discardableResult private func closeSentAttachmentPreview(_ turn: String) -> Bool {
        guard let preview = sentAttachmentPreview, preview.turn == turn else { return false }
        sentAttachmentPreview = nil
        if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: preview) {
            _ = window?.makeFirstResponder(window)
        }
        renderTranscript(scrollToEnd: false, preservingReadingTurn: true)
        return true
    }

    fileprivate func closeSentAttachmentPreview(at offset: Int) -> Bool {
        guard let turn = readingMarkers.last(where: { $0.start.location <= offset })?.id else { return false }
        return closeSentAttachmentPreview(turn)
    }

    private func toggleSentAttachmentPreview(_ link: SentAttachmentLink) {
        if let preview = sentAttachmentPreview, preview.turn == link.turn, preview.index == link.index {
            closeSentAttachmentPreview(link.turn)
            return
        }
        let turn = link.turn
        let existing = sentAttachmentPreview.flatMap { $0.turn == turn ? $0 : nil }
        let preview = existing ?? AISentAttachmentPreview(turn: turn, index: link.index) { [weak self] in
            self?.closeSentAttachmentPreview(turn)
        }
        preview.onCloseTraversal = { [weak self] backward in
            guard let self, let preview = sentAttachmentPreview, preview.turn == turn else { return false }
            if backward { return setInlineFocus(.sentAttachment("\(turn):\(preview.index)"), reveal: true) }
            return focusSentTimestamp(afterAttachmentIn: turn)
        }
        preview.apply(index: link.index, ink: palette.chatInk)
        sentAttachmentPreview = preview
        renderTranscript(scrollToEnd: false, preservingReadingTurn: true)
    }

    private func focusSentTimestamp(afterAttachmentIn turn: String) -> Bool {
        guard let sent = foldControls.first(where: { $0.id == turn && $0.isTimestamp }) else { return false }
        return focusFoldSurface(sent)
    }

    private func appendPicture(_ picture: AIReadingPicture, to result: NSMutableAttributedString,
                               attributes: [NSAttributedString.Key: Any]) {
        hasPictures = true
        let attachment = pictureAssets.attachment(for: picture, attributes: attributes)
        if picture.projectsFromBaseline, let ready = attachment as? AIReadingPictureAttachment {
            readingPictureReach = max(readingPictureReach, ready.bounds.height)
        } else if picture.projectsFromBaseline, let status = attachment.attachmentCell as? AIReadingPictureStatusCell {
            readingPictureStatuses[ObjectIdentifier(picture)] = status
        }
        let atom = NSMutableAttributedString(attachment: attachment)
        let range = NSRange(location: 0, length: atom.length)
        atom.addAttributes(attributes, range: range)
        atom.addAttributes([.texeedReadingPicture: picture, .texeedPictureText: picture.copyText,
                            .toolTip: attachment is AIReadingPictureAttachment ? picture.alternative : picture.url.absoluteString], range: range)
        result.append(atom)
    }

    private func refreshPictureAttachments(_ url: URL, asset: AIReadingPictures.Asset) {
        var anchor: (range: NSRange, screenY: CGFloat)?
        var changed = false
        for reader in formulaReaders {
            guard let storage = reader.textStorage else { continue }
            var pending: [(AIReadingPicture, NSRange)] = []
            storage.enumerateAttribute(.texeedReadingPicture, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                if let picture = value as? AIReadingPicture, picture.url == url, !picture.resolved {
                    pending.append((picture, range))
                }
            }
            guard !pending.isEmpty else { continue }
            if !changed { anchor = practiceReadingAnchor() }
            changed = true
            storage.beginEditing()
            for (picture, range) in pending {
                let attributes = storage.attributes(at: range.location, effectiveRange: nil)
                let attachment = pictureAssets.attachment(for: picture, attributes: attributes, resolved: asset)
                if picture.projectsFromBaseline, let ready = attachment as? AIReadingPictureAttachment {
                    readingPictureReach = max(readingPictureReach, ready.bounds.height)
                    readingPictureStatuses.removeValue(forKey: ObjectIdentifier(picture))
                } else if picture.projectsFromBaseline, let status = attachment.attachmentCell as? AIReadingPictureStatusCell {
                    readingPictureStatuses[ObjectIdentifier(picture)] = status
                }
                storage.addAttribute(.attachment, value: attachment, range: range)
                if attachment is AIReadingPictureAttachment {
                    storage.addAttribute(.toolTip, value: picture.alternative, range: range)
                }
            }
            storage.endEditing()
            if reader !== transcript {
                tablePlacements.first { $0.view.textView === reader }?.view.refreshMetrics()
            }
        }
        guard changed else { return }
        if followsLiveReply { scrollToReadingTail() }
        else if let anchor { restorePracticeReading(anchor.range, screenY: anchor.screenY) }
        schedulePracticeLayout()
        scheduleReadingPictureLayout()
    }

    private func clearReadingPictureSurfaces() {
        readingPictureLayout?.cancel()
        readingPictureLayout = nil
        for placement in readingPictureSurfaces.values { poolReadingPicture(placement) }
        readingPictureSurfaces.removeAll(keepingCapacity: true)
        answerPictureViewports.removeAll(keepingCapacity: true)
        readingPictureReach = 0
        readingPictureStatuses.removeAll(keepingCapacity: true)
        transcript.setPictureStatusPlacements([])
    }

    private func poolReadingPicture(_ surface: AIReadingPictureSurface) {
        surface.removeFromSuperview()
        surface.releasePicture()
        if readingPicturePool.count < 8 { readingPicturePool.append(surface) }
    }

    private func scheduleReadingPictureLayout() {
        guard readingPictureReach > 0 || !readingPictureStatuses.isEmpty, readingPictureLayout == nil else { return }
        readingPictureLayout = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            readingPictureLayout = nil
            placeReadingPictures()
        }
    }

    private func placeReadingPictures() {
        guard let storage = transcript.textStorage, let layout = transcript.layoutManager,
              let container = transcript.textContainer, storage.length > 0 else { return }
        let viewport = transcript.visibleRect
        guard !viewport.isEmpty else { return }
        let origin = transcript.textContainerOrigin
        // The image can project upward from a later line. Use measured asset
        // extents rather than keeping one permanently mounted view per image.
        let reach = readingPictureStatuses.values.reduce(readingPictureReach) { max($0, $1.projectedSize.height) }
        let probe = viewport.offsetBy(dx: -origin.x, dy: -origin.y)
            .union(NSRect(x: 0, y: viewport.maxY - origin.y, width: 1, height: reach))
        let glyphs = layout.glyphRange(forBoundingRect: probe, in: container)
        let domain = NSIntersectionRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                         NSRange(location: 0, length: storage.length))
        var visible = Set<ObjectIdentifier>()
        var segmentTops: [ObjectIdentifier: CGFloat] = [:]
        var statuses: [AIReadingTextView.PictureStatusPlacement] = []
        storage.enumerateAttribute(.texeedReadingPicture, in: domain) { value, range, _ in
            guard let picture = value as? AIReadingPicture, picture.projectsFromBaseline,
                  let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment else { return }
            let status = attachment.attachmentCell as? AIReadingPictureStatusCell
            let resolved = attachment as? AIReadingPictureAttachment
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let position = layout.location(forGlyphAt: glyph)
            let baseline = picture.answerViewport == nil ? AIReadingPictureAttachment.proseBaseline : position.y
            let frame: NSRect
            if let status {
                let size = status.projectedSize
                frame = NSRect(x: line.minX + position.x + origin.x, y: line.minY + baseline + origin.y - size.height,
                               width: size.width, height: size.height)
            } else if let resolved {
                frame = resolved.projectedFrame(in: container, at: range.location, line: line, glyph: position, baseline: baseline)
                    .offsetBy(dx: origin.x, dy: origin.y)
            } else { return }
            var clipped = frame.intersection(viewport)
            if !clipped.isEmpty, let scope = picture.answerViewport, scope.firstCharacter < storage.length {
                let id = ObjectIdentifier(scope)
                let top: CGFloat
                if let known = segmentTops[id] { top = known }
                else {
                    let first = layout.glyphIndexForCharacter(at: scope.firstCharacter)
                    top = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY + origin.y
                    segmentTops[id] = top
                }
                // The bottom is already on the picture's own baseline: only
                // the segment's opening edge can cut into this projection.
                if clipped.minY < top {
                    clipped = NSRect(x: clipped.minX, y: top, width: clipped.width, height: max(0, clipped.maxY - top))
                }
            }
            guard !clipped.isEmpty else { return }
            if let status {
                statuses.append(.init(cell: status, range: range, frame: frame, visible: clipped))
                return
            }
            guard let image = resolved?.image else { return }
            let id = ObjectIdentifier(picture)
            visible.insert(id)
            let offset = range.location
            let surface: AIReadingPictureSurface
            if let old = readingPictureSurfaces[id] { surface = old }
            else {
                surface = readingPicturePool.popLast() ?? AIReadingPictureSurface()
                let following = readingPictureSurfaces.values.compactMap { mounted in
                    mounted.sourceOffset.flatMap { $0 > offset ? ($0, mounted) : nil }
                }.min { $0.0 < $1.0 }?.1
                transcript.addSubview(surface, positioned: following == nil ? .above : .below, relativeTo: following)
                readingPictureSurfaces[id] = surface
            }
            surface.place(image, full: frame, visible: clipped, alternative: picture.alternative,
                          history: picture.answerViewport == nil)
            guard surface.updateSourceOffset(offset) else { return }
            surface.onOpen = { [weak self, weak surface, weak picture] in
                guard let self, let picture, let storage = transcript.textStorage, offset < storage.length,
                      storage.attribute(.texeedReadingPicture, at: offset, effectiveRange: nil) as? AIReadingPicture === picture else { return }
                _ = transcript.openPicture(at: offset, restoring: surface)
            }
            surface.onContext = { [weak self, weak picture] in
                guard let self, let picture, let storage = transcript.textStorage, offset < storage.length,
                      storage.attribute(.texeedReadingPicture, at: offset, effectiveRange: nil) as? AIReadingPicture === picture else { return nil }
                transcript.setSelectedRange(NSRange(location: offset, length: 1))
                if picture.answerViewport != nil { return answerBodyMenu(in: transcript, at: offset) }
                return TeXeedTextContextMenu.editing(transcript)
            }
        }
        for id in readingPictureSurfaces.keys where !visible.contains(id) {
            if let retired = readingPictureSurfaces.removeValue(forKey: id) { poolReadingPicture(retired) }
        }
        transcript.setPictureStatusPlacements(statuses)
    }

    private func configurePictureFlowParagraphs(_ content: NSMutableAttributedString, in scope: NSRange) {
        let source = content.mutableString
        var start = scope.location
        while start < NSMaxRange(scope) {
            let row = NSIntersectionRange(scope, source.paragraphRange(for: NSRange(location: start, length: 1)))
            start = NSMaxRange(row)
            let contentRange = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: [], range: row)
            guard contentRange.location != NSNotFound,
                  content.attribute(.texeedReadingStructuralSeparator, at: contentRange.location, effectiveRange: nil) == nil else { continue }
            var isPlain = true
            content.enumerateAttributes(in: row) { attrs, _, stop in
                if attrs[.texeedFormulaGroup] != nil || attrs[.texeedAnswerCodeBlock] != nil ||
                    attrs[.texeedAnswerQuotes] != nil || attrs[.texeedAnswerList] != nil ||
                    attrs[.attachment] != nil && (attrs[.texeedReadingPicture] as? AIReadingPicture)?.projectsFromBaseline != true {
                    isPlain = false
                    stop.pointee = true
                }
            }
            guard isPlain, let style = (content.attribute(.paragraphStyle, at: row.location, effectiveRange: nil)
                as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { continue }
            style.minimumLineHeight = AIReadingTypography.lineHeight
            style.maximumLineHeight = AIReadingTypography.lineHeight
            // A literal blank separator already owns the inter-paragraph gap.
            if start < source.length, [10, 13].contains(source.character(at: start)) { style.paragraphSpacing = 0 }
            if row.location >= 2, [10, 13].contains(source.character(at: row.location - 2)) { style.paragraphSpacingBefore = 0 }
            content.addAttributes([.paragraphStyle: style,
                                   .texeedPictureFlowBaseline: AIReadingPictureAttachment.proseBaseline], range: row)
        }
    }

    @objc private func updateVisibleFormulas() {
        updateFoldOverlay()
        schedulePracticeLayout()
        scheduleReadingPictureLayout()
        formulaRun?.cancel()
        formulaRun = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            guard let self, hasReadingFormulas || hasPictures else { return }
            var specs: [AIMathSpec] = []
            var cached = Set<AIMathSpec>()
            var pictures = Set<URL>()
            for reader in formulaReaders {
                guard let storage = reader.textStorage, let range = readingAssetRange(in: reader) else { continue }
                storage.enumerateAttribute(.texeedFormulaGroup, in: range) { value, _, _ in
                    guard let group = value as? AIFormulaGroup, !group.isResolved else { return }
                    let spec = group.specification
                    if self.formulaAssets.hasResolved(spec) { cached.insert(spec) }
                    else { specs.append(spec) }
                }
                if hasPictures {
                    storage.enumerateAttribute(.texeedReadingPicture, in: range) { value, _, _ in
                        if let picture = value as? AIReadingPicture, !picture.resolved { pictures.insert(picture.url) }
                    }
                }
            }
            for url in pictures { pictureAssets.request(url) }
            if !cached.isEmpty { refreshFormulaAttachments(cached) }
            formulaAssets.request(specs)
        }
    }

    private func readingAssetRange(in reader: AIReadingTextView) -> NSRange? {
        guard let manager = reader.layoutManager, let container = reader.textContainer,
              let storage = reader.textStorage, storage.length > 0, !reader.visibleRect.isEmpty else { return nil }
        let origin = reader.textContainerOrigin
        let visible = reader.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -50, dy: -260)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        return NSIntersectionRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                   NSRange(location: 0, length: storage.length))
    }

    private func waitForPracticeLayout(turn: String, complete: @escaping (Bool) -> Void) -> Bool {
        guard let answer = answerSpans.first(where: { $0.id == turn }) else { return false }
        var unsettled = Set<AIMathSpec>()
        func collect(_ reader: AIReadingTextView, limitedTo answer: NSRange? = nil) {
            guard let storage = reader.textStorage, var range = readingAssetRange(in: reader) else { return }
            if let answer { range = NSIntersectionRange(range, answer) }
            guard range.length > 0 else { return }
            storage.enumerateAttribute(.texeedFormulaGroup, in: range) { value, _, _ in
                guard let group = value as? AIFormulaGroup, !group.isResolved, AIReadingMath.supports(group.specification) else { return }
                unsettled.insert(group.specification)
            }
        }
        collect(transcript, limitedTo: answer.range)
        for table in tablePlacements where table.key.turn == turn && table.view.superview != nil {
            if let reader = table.view.textView as? AIReadingTextView { collect(reader) }
        }
        let cached = unsettled.filter(formulaAssets.hasResolved)
        if !cached.isEmpty {
            refreshFormulaAttachments(cached)
            unsettled.subtract(cached)
        }
        guard !unsettled.isEmpty else { return false }
        var remaining = unsettled.count
        var succeeded = true
        for spec in unsettled {
            formulaAssets.preview(spec) { image in
                succeeded = succeeded && image != nil
                remaining -= 1
                if remaining == 0 { complete(succeeded) }
            }
        }
        return true
    }

    private func refreshFormulaAttachments(_ specs: Set<AIMathSpec>) {
        for reader in formulaReaders {
            guard let storage = reader.textStorage, storage.length > 0, let manager = reader.layoutManager,
                  let container = reader.textContainer else { continue }
            var changed: [(NSRange, NSAttributedString)] = []
            let whole = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(.texeedFormulaGroup, in: whole,
                                       options: [.longestEffectiveRangeNotRequired]) { value, range, _ in
                guard let group = value as? AIFormulaGroup, !group.isResolved,
                      specs.contains(group.specification) else { return }
                // Storage can split attributes at every glyph or break character.
                // Replace the complete group exactly once.
                var extent = NSRange()
                _ = storage.attribute(.texeedFormulaGroup, at: range.location, longestEffectiveRange: &extent, in: whole)
                guard range.location == extent.location else { return }
                var base = storage.attributes(at: extent.location, effectiveRange: nil)
                for key: NSAttributedString.Key in [.attachment, .texeedFormulaGroup, .texeedFormulaSource] {
                    base.removeValue(forKey: key)
                }
                changed.append((extent, formulaAssets.attributedFormula(group, color: palette.chatInk, attributes: base)))
            }
            guard !changed.isEmpty else { continue }
            let mapper = AIReadingRangeMap(changed.map { .init(range: $0.0, length: $0.1.length) })
            let selection = reader.selectedRange()
            let affinity = reader.selectionAffinity
            let origin = reader === transcript ? reading.contentView.bounds.origin : nil
            let viewport: (Int, CGFloat)? = origin.flatMap { point in
                guard manager.numberOfGlyphs > 0 else { return nil }
                let textOrigin = reader.textContainerOrigin
                // During cold restore, retain the settled line nearest the
                // reading viewport's center as pending TeX changes its frame.
                let viewport = reading.documentVisibleRect
                let sample = coldViewportReflow && !isSending ? NSPoint(x: viewport.midX, y: viewport.midY) : point
                let line = NSPoint(x: max(0, sample.x - textOrigin.x), y: max(0, sample.y - textOrigin.y))
                let glyph = min(manager.glyphIndex(for: line, in: container), manager.numberOfGlyphs - 1)
                return (manager.characterIndexForGlyph(at: glyph), manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
            }
            let wasChangingReadingStorage = changingReadingStorage
            if reader === transcript { changingReadingStorage = true }
            storage.beginEditing()
            for (range, replacement) in changed.reversed() {
                storage.replaceCharacters(in: range, with: replacement)
                if replacement.length > 0,
                   let figure = replacement.attribute(.attachment, at: 0, effectiveRange: nil) as? AIReadingDisplayFormulaAttachment,
                   let paragraph = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                   let right = paragraph.tabStops.first(where: { $0.alignment == .right })?.location {
                    let line = storage.mutableString.lineRange(for: NSRange(location: range.location, length: 1))
                    var tag: NSRange?
                    storage.enumerateAttribute(.texeedDisplayFormulaNumber, in: line) { value, suffix, stop in
                        guard value is AIFormulaGroup else { return }
                        tag = suffix
                        stop.pointee = true
                    }
                    if let tag {
                        let left = max(paragraph.firstLineHeadIndent, paragraph.headIndent)
                        storage.addAttribute(.baselineOffset, value: figure.captionOffset(leading: left, right: right), range: tag)
                    }
                }
            }
            storage.endEditing()
            remapReaderOffsets(reader, using: mapper.range)
            if selection.location != NSNotFound {
                reader.setSelectedRange(mapper.range(selection), affinity: affinity, stillSelecting: false)
            }
            changingReadingStorage = wasChangingReadingStorage
            if reader === transcript, followsLiveReply {
                scrollToReadingTail()
            } else if let origin, let (previous, offset) = viewport, reading.contentView.bounds.origin == origin,
               mapper.offset(previous) < storage.length {
                let next = mapper.offset(previous)
                manager.ensureLayout(forCharacterRange: NSRange(location: next, length: 1))
                let glyph = manager.glyphIndexForCharacter(at: next)
                let newOffset = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                if newOffset != offset {
                    reading.contentView.scroll(to: NSPoint(x: origin.x, y: max(0, origin.y + newOffset - offset)))
                    reading.reflectScrolledClipView(reading.contentView)
                    if coldViewportReflow { onReadingPositionChange?() }
                }
            }
        }
    }

    private func imageAnchorRange(_ anchor: AIAnswerAnchor, in segment: AIAnswerSegment,
                                  known: NSRange, owner: String?, context: (String?, String?)?) -> NSRange? {
        guard anchor.previewKind == "image" || anchor.quote.hasPrefix("[图片]") else { return nil }
        let source = segment.text as NSString
        let selected = segment.presentation?.links?.filter {
            guard let name = $0.imageAlternative,
                  AIReadingPicture.url(for: $0.destination, in: projectRoot) != nil else { return false }
            return ("[图片] " + name).trimmingCharacters(in: .whitespacesAndNewlines) == anchor.quote
        } ?? []
        if anchor.segmentId == segment.id, anchor.revision == segment.revision,
           selected.contains(where: { $0.range == known }) { return known }
        if let owner, let end = segment.linkOffsets?[owner], let linked = selected.first(where: { NSMaxRange($0.range) == end }) {
            return linked.range
        }
        func normalized(_ text: String?) -> String {
            (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let before = normalized(context?.0 ?? anchor.previewBefore)
        let after = normalized(context?.1 ?? anchor.previewAfter)
        let ranked = selected.map { image in
            let left = normalized(source.substring(to: image.start))
            let right = normalized(source.substring(from: NSMaxRange(image.range)))
            let matchesURL = anchor.previewImageUri.flatMap { AIReadingPicture.url(for: $0, in: projectRoot) }
                .map { $0 == AIReadingPicture.url(for: image.destination, in: projectRoot) } == true
            let score = (matchesURL ? 2 : 0) + (!before.isEmpty && left.hasSuffix(before) ? 1 : 0) +
                (!after.isEmpty && right.hasPrefix(after) ? 1 : 0)
            return (image.range, score, -abs(image.start - max(0, anchor.offset)))
        }.sorted { ($0.1, $0.2) > ($1.1, $1.2) }
        if ranked.count > 1, (ranked[0].1, ranked[0].2) == (ranked[1].1, ranked[1].2) { return nil }
        return ranked.first?.0
    }

    private func anchorRange(_ anchor: AIAnswerAnchor, in segment: AIAnswerSegment,
                             owner: String? = nil, context: (String?, String?)? = nil) -> NSRange? {
        let source = segment.text as NSString
        let known = NSRange(location: max(0, anchor.offset), length: max(0, anchor.length))
        if let image = imageAnchorRange(anchor, in: segment, known: known, owner: owner, context: context) { return image }
        if anchor.previewKind == "image" { return nil }
        if anchor.segmentId == segment.id, anchor.revision == segment.revision,
           known.length > 0, NSMaxRange(known) <= source.length { return known }
        guard !anchor.quote.isEmpty else { return nil }
        var candidates: [(NSRange, Int, Int)] = []
        var offset = 0
        let before = anchor.previewBefore ?? ""
        let after = anchor.previewAfter ?? ""
        while offset < source.length {
            let range = source.range(of: anchor.quote, options: .literal, range: NSRange(location: offset, length: source.length - offset))
            guard range.location != NSNotFound else { break }
            let contextBefore = source.substring(to: range.location)
            let contextAfter = source.substring(from: NSMaxRange(range))
            let score = (!before.isEmpty && contextBefore.hasSuffix(before) ? 1 : 0) +
                (!after.isEmpty && contextAfter.hasPrefix(after) ? 1 : 0)
            candidates.append((range, score, abs(range.location - anchor.offset)))
            offset = NSMaxRange(range)
        }
        let ranked = candidates.sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }
        if ranked.count > 1 && ranked[0].1 == ranked[1].1 && ranked[0].2 == ranked[1].2 { return nil }
        return ranked.first?.0
    }

    func reveal(_ anchor: AIAnswerAnchor, owner: String? = nil, context: (String?, String?)? = nil,
                bookmark: Bool = false, moveFocus: Bool = true, preserveSelection: Bool = false) {
        deferredEquationJump?.cancel()
        let segments = current?.turns.first(where: { $0.id == anchor.turnId })?.segments ?? []
        let linked = owner.flatMap { owner in segments.first { $0.linkOffsets?[owner] != nil } }
        let original = segments.first { $0.id == anchor.segmentId && $0.id != linked?.id }
        var hashes: [String: String] = [:]
        var legacy: [String: AILegacyReadingAnchor] = [:]
        for segment in [linked, original].compactMap({ $0 }) {
            let sourcePoint = owner.flatMap { segment.linkOffsets?[$0] }
            let legacyRevision = anchor.revision != segment.revision &&
                bookmarkSourceMatches(anchor.revision, text: segment.text, key: anchor.turnId + "/" + segment.id, hashes: &hashes)
            var resolved = legacyRevision ? legacyAnchorRange(anchor, in: segment, owner: owner, context: context, cache: &legacy)
                : anchorRange(anchor, in: segment, owner: owner, context: context)
            if anchor.previewKind == "formula", resolved == nil {
                let formulas = segment.presentation?.formulas.filter { $0.reference == nil } ?? []
                let identical = formulas.filter { $0.source == anchor.previewSource }
                let numbered = formulas.filter { $0.number != nil && $0.number == anchor.previewNumber }
                resolved = identical.count == 1 ? identical[0].range : numbered.count == 1 ? numbered[0].range : nil
                if resolved == nil, let sourcePoint {
                    resolved = formulas.first(where: { $0.start < sourcePoint && NSMaxRange($0.range) >= sourcePoint })?.range
                }
            }
            if let resolved {
                revealHeadingPath(turnID: anchor.turnId, segment: segment, offset: resolved.location)
                let target = readerForSource(turn: anchor.turnId, segment: segment.id, source: resolved)
                if let displayed = visibleAnswerRange(turn: anchor.turnId, segment: segment.id, source: resolved, in: target) {
                    // WPF centers the source link's line below a display formula.
                    let link = owner.flatMap { turnLinkOrigins[$0] }
                    let centerAtLink = preserveSelection && target.isDisplayFormula(at: displayed.location) &&
                        link?.turn == anchor.turnId && (link?.reader ?? transcript) === target ? link?.range.location : nil
                    let isPicture = anchor.previewKind == "image" ||
                        (anchor.quote.hasPrefix("[图片]") && displayed.length == 1 &&
                         target.textStorage?.attribute(.texeedReadingPicture, at: displayed.location, effectiveRange: nil) != nil)
                    if isPicture, !preserveSelection { target.setSelectedRange(NSRange(location: displayed.location, length: 0)) }
                    revealReadingRange(displayed, in: target, select: !bookmark && !isPicture && !preserveSelection,
                                       topInset: bookmark ? 24 : nil, moveFocus: moveFocus,
                                       hidePreservedSelection: preserveSelection, centerAtLink: centerAtLink, alignTableSource: !bookmark)
                    return
                }
            }
            if let sourcePoint {
                revealHeadingPath(turnID: anchor.turnId, segment: segment, offset: max(0, sourcePoint - 1))
                func containsSavedPoint(_ span: BodySpan) -> Bool {
                    span.turn == anchor.turnId && span.segment.id == segment.id &&
                        span.source.location <= sourcePoint && sourcePoint <= NSMaxRange(span.source)
                }
                if let nested = bodySpans.last(where: { $0.reader != nil && containsSavedPoint($0) }),
                   let reader = nested.reader, nested.range.length > 0 {
                    let at = nested.atom ? NSMaxRange(nested.range) : nested.range.location + sourcePoint - nested.source.location
                    // A zero-length TextKit range has no horizontal bounds. Reveal the adjacent actual glyph.
                    let near = min(at, NSMaxRange(nested.range) - 1)
                    revealReadingRange(NSRange(location: near, length: 1), in: reader, select: false,
                                       topInset: bookmark ? 24 : nil, moveFocus: moveFocus, hidePreservedSelection: preserveSelection,
                                       alignTableSource: !bookmark)
                    if !bookmark && !preserveSelection {
                        reader.setSelectedRange(NSRange(location: at, length: 0))
                        if moveFocus { window?.makeFirstResponder(reader) }
                    }
                    return
                }
                if let span = bodySpans.last(where: containsSavedPoint) {
                    let at = span.atom ? NSMaxRange(span.range) : span.range.location + sourcePoint - span.source.location
                    revealReadingRange(NSRange(location: at, length: 0), in: span.reader, select: !bookmark && !preserveSelection,
                                       topInset: bookmark ? 24 : nil, moveFocus: moveFocus, hidePreservedSelection: preserveSelection)
                    return
                }
            }
        }
        changeTurnFold(.reveal, id: anchor.turnId)
        showNotice(bookmark ? "未能定位书签，原内容可能已变化。" : "无法定位引用出处，原回答可能已改变。")
    }

    private func revealHeadingPath(turnID: String, segment: AIAnswerSegment, offset: Int) {
        guard let turn = current?.turns.first(where: { $0.id == turnID }) else { return }
        let keys = AIHeadingFolding(segment, wideColumns: usesWideColumns).enclosing(offset, folded: turn.collapsedSections ?? [:])
        let changed = setHeadingFolds(keys, in: turnID, collapsed: false)
        if turn.foldState.collapsed { changeTurnFold(.reveal, id: turnID) }
        else if changed { renderTranscript(scrollToEnd: false) }
    }

    private func readerForSource(turn: String, segment: String, source: NSRange) -> AIReadingTextView {
        guard let span = bodySpans.first(where: {
            $0.turn == turn && $0.segment.id == segment && $0.reader == nil && $0.atom &&
                source.location >= $0.source.location && NSMaxRange(source) <= NSMaxRange($0.source)
        }), let table = tablePlacements.first(where: { $0.offset == span.range.location }),
              let reader = table.view.textView as? AIReadingTextView else { return transcript }
        return reader
    }

    private func visibleAnswerRange(turn: String, segment: String, source: NSRange,
                                    in reader: AIReadingTextView) -> NSRange? {
        var display: NSRange?
        for span in bodySpans where span.turn == turn && span.segment.id == segment && (span.reader ?? transcript) === reader {
            let piece = NSIntersectionRange(span.source, source)
            if piece.length > 0 {
                let visible = span.visibleRange(piece)
                display = display.map { NSUnionRange($0, visible) } ?? visible
            }
        }
        return display
    }

    private func revealReadingRange(_ range: NSRange, in target: AIReadingTextView? = nil, select: Bool = true,
                                    topInset: CGFloat? = nil, moveFocus: Bool = true, hidePreservedSelection: Bool = false,
                                    centerAtLink: Int? = nil, alignTableSource: Bool = false) {
        practiceWidthAnchor = nil
        cancelViewportRestore()
        cancelWidthReadingRestore()
        let reader = target ?? transcript
        guard NSMaxRange(range) <= (reader.string as NSString).length else { return }
        followsLiveReply = false
        if select { reader.setSelectedRange(range) }
        if reader === transcript {
            transcript.scrollRangeToVisible(range)
        } else if let table = tablePlacements.first(where: { $0.view.textView === reader }) {
            transcript.scrollRangeToVisible(NSRange(location: table.offset, length: 1))
            placeReadingOverlays()
            table.view.reveal(range, alignSource: alignTableSource)
        }
        let rectangle = reader.firstRect(forCharacterRange: range, actualRange: nil)
        if let window, !rectangle.isEmpty {
            let local = transcript.convert(window.convertFromScreen(rectangle), from: nil)
            // WPF's forward character rectangle in prose starts above its baseline.
            // TextKit's firstRect includes the whole line fragment instead.
            var sourceY = hidePreservedSelection
                ? forwardProseEdge(at: range.location, in: reader) ?? local.minY : local.midY
            if let centerAtLink, let layout = reader.layoutManager {
                let glyph = layout.glyphIndexForCharacter(at: centerAtLink)
                if glyph < layout.numberOfGlyphs {
                    let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    sourceY = transcript.convert(NSPoint(x: 0, y: reader.textContainerOrigin.y + row.minY), from: reader).y
                }
            }
            let top = topInset.map { local.minY - $0 } ?? (sourceY - reading.contentSize.height / 2)
            let y = max(0, min(top, transcript.bounds.height - reading.contentSize.height))
            reading.contentView.scroll(to: NSPoint(x: 0, y: y))
            reading.reflectScrolledClipView(reading.contentView)
        }
        if moveFocus && (select || topInset != nil) { window?.makeFirstResponder(reader) }
        if hidePreservedSelection { reader.setInactiveSelectionHidden(true) }
        onReadingPositionChange?()
    }

    private func forwardProseEdge(at index: Int, in reader: AIReadingTextView) -> CGFloat? {
        guard let storage = reader.textStorage, index < storage.length,
              let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont,
              abs(font.pointSize - AIReadingTypography.bodySize) < 0.01,
              storage.attribute(.attachment, at: index, effectiveRange: nil) == nil,
              storage.attribute(.texeedFormulaGroup, at: index, effectiveRange: nil) == nil,
              let layout = reader.layoutManager else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: index)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = reader.textContainerOrigin.y + row.minY + layout.location(forGlyphAt: glyph).y
        let edge = NSPoint(x: 0, y: baseline - AIReadingTypography.bodyCharacterBaseline)
        return transcript.convert(edge, from: reader).y
    }

    private func readSelection(in reader: AIReadingTextView) -> AIAnswerSelection? {
        let selection = reader.selectedRange()
        guard selection.length > 0 else { return nil }
        if selection.location == 0, selection.length == (reader.string as NSString).length,
           let placement = tablePlacements.first(where: { $0.view.textView === reader }),
           let table = bodySpans.first(where: { $0.reader == nil && $0.range.location == placement.offset && $0.atom }) {
            return AIAnswerSelection(turnId: table.turn, segmentId: table.segment.id, offset: table.source.location,
                                     length: table.source.length, quote: placement.view.originalSource, revision: table.segment.revision)
        }
        let touched = bodySpans.filter { ($0.reader ?? transcript) === reader && NSIntersectionRange($0.range, selection).length > 0 }
        guard let first = touched.first, touched.allSatisfy({ $0.turn == first.turn && $0.segment.id == first.segment.id }) else { return nil }
        let offsets = touched.map { span -> NSRange in
            let visible = NSIntersectionRange(span.range, selection)
            return span.rawRange(visible)
        }
        guard let low = offsets.map(\.location).min(), let high = offsets.map(NSMaxRange).max(), high > low else { return nil }
        let raw = (first.segment.text as NSString).substring(with: NSRange(location: low, length: high - low))
        return AIAnswerSelection(turnId: first.turn, segmentId: first.segment.id, offset: low, length: high - low, quote: raw, revision: first.segment.revision)
    }

    private func answerMenu(_ event: NSEvent, in target: AIReadingTextView? = nil) -> NSMenu? {
        let reader = target ?? transcript
        let localPoint = reader.convert(event.locationInWindow, from: nil)
        if reader === transcript {
            if let id = replyFooter(at: localPoint), let turn = current?.turns.first(where: { $0.id == id }) {
                return canReviseAnswer(turn) ? makeReplyFooterMenu(id) : nil
            }
            if let menu = questionMenu(at: localPoint) { return menu }
        }
        if reader === transcript {
            let lanes = readingLanes
            guard localPoint.x >= lanes.textLeading - 5 else { return nil }
            if localPoint.x >= lanes.footerTrailing {
                guard reader.visibleRect.contains(localPoint), reader.contextFormula(at: localPoint)?.isNumber == true else { return nil }
            }
        }
        guard let offset = prepareAnswerPointerSelection(in: reader, at: localPoint, selectTable: true) else { return nil }
        return answerBodyMenu(in: reader, at: offset)
    }

    @discardableResult fileprivate func prepareAnswerPointerSelection(in reader: AIReadingTextView, at point: NSPoint,
                                                                     selectTable: Bool) -> Int? {
        let formula = reader.contextFormula(at: point)
        let picture = reader.pictureIndex(at: point)
        let offset = picture ?? formula?.range.location ?? reader.characterIndexForInsertion(at: point)
        // The reading viewport also receives clicks on the space between turns.
        guard reader !== transcript || containsReadingOffset(offset, in: answerSpans, range: { $0.range })
        else { return nil }
        if reader === transcript { activateReadingSelection(at: offset) }
        let selected = reader.selectedRange()
        if let picture {
            reader.setSelectedRange(NSRange(location: picture, length: 1))
        } else if let formula {
            let preserve = selectTable && formula.display == false
                ? selected.location <= formula.range.location && NSMaxRange(selected) >= NSMaxRange(formula.range)
                : !selectTable && NSIntersectionRange(formula.range, selected).length > 0
            if !preserve { reader.setSelectedRange(formula.range) }
        } else if selected.length > 0, !(selected.location...NSMaxRange(selected)).contains(offset) {
            reader.setSelectedRange(NSRange(location: selected.location, length: 0))
        }
        if selectTable, formula == nil, picture == nil, reader !== transcript, reader.selectedRange().length == 0 {
            reader.setSelectedRange(NSRange(location: 0, length: (reader.string as NSString).length))
        }
        return offset
    }

    func prepareTableRailContext(in reader: AIReadingTextView, event: NSEvent) {
        cancelViewportRestore()
        reader.window?.makeFirstResponder(transcript)
        prepareAnswerPointerSelection(in: reader, at: reader.convert(event.locationInWindow, from: nil), selectTable: false)
    }

    fileprivate func tablePointerMenu(in reader: AIReadingTextView, release: NSPoint, context: NSPoint) -> NSMenu? {
        let formula = reader.contextFormula(at: context)
        let offset = formula?.range.location ?? reader.characterIndexForInsertion(at: context)
        if reader.contextFormula(at: release) == nil, reader.selectWholeAnswerTable(),
           let table = reader.enclosingScrollView as? AIReadingTable {
            table.scrollHorizontally(to: table.documentWidth)
        }
        return answerBodyMenu(in: reader, at: offset)
    }

    private func answerBodyMenu(in reader: AIReadingTextView, at offset: Int) -> NSMenu? {
        let selection = readSelection(in: reader)
        let defaultTurn = reader === transcript ? answerSpans.first { NSLocationInRange(offset, $0.range) }?.id
            : bodySpans.first { $0.reader === reader }?.turn
        guard let turnId = defaultTurn ?? selection?.turnId,
              let turn = current?.turns.first(where: { $0.id == turnId }) else { return nil }
        if let panel = revisionSurfaces[turnId],
           let row = revisionRow(at: offset, in: reader, panel: panel) {
            if row.locked, reader !== transcript || reader.isDisplayFormula(at: offset) {
                return lockedReadingMenu(in: reader, table: reader !== transcript)
            }
            return panel.paragraphMenu(row.id)
        }
        menuReader = reader
        turnMenuAnchor = offset
        let table = tablePlacements.first { $0.view.textView === reader }
        let owner: AnswerMenuOwner?
        if let table { owner = AnswerMenuOwner(turn: table.key.turn, segment: table.key.segment) }
        else if let span = bodySpans.first(where: { $0.turn == turnId && $0.reader == nil && NSLocationInRange(offset, $0.range) }) {
            owner = AnswerMenuOwner(turn: span.turn, segment: span.segment.id)
        } else {
            let segment = turn.segments.last?.id
            owner = segment.map { AnswerMenuOwner(turn: turnId, segment: $0) }
        }
        let menu = AIReadingCommandMenu(.answer)
        // WPF reuses the parent answer's ContextMenu when opening from a table.
        // Its inherited line box remains with that menu on the next prose open.
        let fromTable = table != nil
        menu.inheritsReadingLineHeight = { [weak self] in
            guard let self, let owner else { return false }
            if fromTable { answerMenusWithReadingLineHeight.insert(owner) }
            return answerMenusWithReadingLineHeight.contains(owner)
        }
        menu.autoenablesItems = false
        let canReference = canReferenceAnswer(turn)
        let destinations = annotationDestinations?() ?? []
        AIAnnotationMenuItem.append(to: menu, fallback: "批注到当前会话", targets: destinations,
                                    enabled: canReference, target: self, action: #selector(contextAnnotateAnswer(_:)))
        if destinations.count > 1 {
            for item in menu.items where item is AIAnnotationMenuItem {
                menu.commandWidth = max(menu.commandWidth, AnnotationMenuMetrics.width(item.title))
            }
        }
        if reader.annotationMarking {
            addMenuItem(menu, "退出批注模式", #selector(stopAnswerAnnotation), target: self)
        }
        addMenuItem(menu, "开辟新会话", #selector(followUpAnswer), target: self,
                    enabled: canReference && !isSending && selection != nil)
        addMenuItem(menu, "添加标签", #selector(bookmarkAnswer), target: self,
                    enabled: canReference && selection != nil).toolTip = canReference ? nil : "回答生成结束后可添加标签。"
        let copy = addMenuItem(menu, "复制所选", #selector(NSText.copy(_:)), target: reader, enabled: reader.selectedRange().length > 0)
        copy.keyEquivalent = "c"
        copy.keyEquivalentModifierMask = .control
        let paragraph = reader.contextParagraph(at: offset)
        addMenuItem(menu, "复制所在段落", #selector(AIReadingTextView.copyContextRange(_:)), target: reader, enabled: paragraph != nil)
            .representedObject = paragraph.map(NSValue.init(range:))
        if canReviseAnswer(turn), !turn.segments.isEmpty {
            menu.addItem(.separator())
            addRevisionItems(to: menu, turn: turnId, paragraph: true)
        }
        return menu
    }

    private func lockedReadingMenu(in reader: AIReadingTextView, table: Bool) -> NSMenu {
        let menu = AIReadingCommandMenu(table ? .lockedTable : .lockedFormula)
        menu.autoenablesItems = false
        let cut = addMenuItem(menu, "剪切(T)", #selector(NSText.cut(_:)), target: reader, enabled: false)
        let copy = addMenuItem(menu, "复制(C)", #selector(NSText.copy(_:)), target: reader, enabled: reader.selectedRange().length > 0)
        let paste = addMenuItem(menu, "粘贴(P)", #selector(NSText.paste(_:)), target: reader, enabled: false)
        for (item, key) in [(cut, "x"), (copy, "c"), (paste, "v")] {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = .control
        }
        return menu
    }

    private func canReferenceAnswer(_ turn: AITurn) -> Bool {
        (!turn.incomplete || turn.hasStoppedAnswer == true) &&
            (!isSending || (turn.id != retryingTurn && turn.id != acceptedTurnID))
    }

    private func referenceSelection(in reader: AIReadingTextView) -> AIAnswerSelection? {
        guard let selection = readSelection(in: reader),
              let turn = current?.turns.first(where: { $0.id == selection.turnId }),
              canReferenceAnswer(turn) else { return nil }
        return selection
    }

    private func canReviseAnswer(_ turn: AITurn) -> Bool {
        !turn.incomplete && turn.endReason != "input"
    }

    private func questionMenu(at point: NSPoint, offset focusedOffset: Int? = nil) -> NSMenu? {
        let offset = focusedOffset ?? transcript.characterIndexForInsertion(at: point)
        let scope: NSRange
        var bookmark: AIAnswerSelection?
        var bookmarkUnavailable: String?
        let clickedQuestion = questionSpans.first {
            NSLocationInRange(offset, $0.range) && questionBlock($0.range, contains: point)
        }
        let clickedCitation = clickedQuestion?.live == true ? nil : citationSpans.first(where: {
            $0.range.location <= offset && offset <= NSMaxRange($0.range) && questionBlock($0.range, contains: point)
        })
        guard clickedQuestion != nil || clickedCitation != nil else { return nil }
        if focusedOffset == nil { activateReadingSelection(at: offset) }
        let visible = transcript.selectedRange()
        if let citation = clickedCitation {
            scope = citation.range
            if let selection = citation.map(visible, toSource: true) {
                let quote = (citation.model.text as NSString).substring(with: selection)
                if !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    bookmark = .init(turnId: citation.turn, segmentId: citation.model.segmentId, offset: selection.location,
                                     length: selection.length, quote: quote, revision: citation.model.revision)
                }
            }
        } else if let question = clickedQuestion {
            scope = question.range
            let selection = NSIntersectionRange(visible, scope)
            if question.live, question.turn != bookmarkableLiveTurn {
                if acceptedTurnID == nil { bookmarkUnavailable = "提问正在保存，请稍后添加标签。" }
                else if acceptedQuestion?.containsReferences == true { bookmarkUnavailable = "带圈点的实时提问请在本轮结束后添加标签。" }
                else { bookmarkUnavailable = "当前实时提问在本轮结束后可添加标签。" }
            } else if selection.length > 0 {
                let content = transcript.string as NSString
                let text = content.substring(with: scope)
                let revision = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02X", $0) }.joined()
                let quote = content.substring(with: selection)
                if !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    bookmark = .init(turnId: question.turn, segmentId: "@question:0", offset: selection.location - scope.location,
                                     length: selection.length, quote: quote, revision: revision)
                }
            }
        } else { return nil }
        let selection = NSIntersectionRange(visible, scope)
        let menu = AIReadingCommandMenu(.question)
        menu.autoenablesItems = false
        let addLabel = addMenuItem(menu, "为所选内容添加标签", #selector(bookmarkQuestion(_:)), target: self, enabled: bookmark != nil)
        addLabel.representedObject = bookmark
        addLabel.toolTip = bookmarkUnavailable
        let copy = addMenuItem(menu, "复制", #selector(AIReadingTextView.copyContextRange(_:)),
                               target: transcript, enabled: selection.length > 0)
        copy.keyEquivalent = "c"
        copy.keyEquivalentModifierMask = .control
        copy.representedObject = NSValue(range: selection)
        let select = addMenuItem(menu, "全选", #selector(AIReadingTextView.selectContextRange(_:)), target: transcript)
        select.keyEquivalent = "a"
        select.keyEquivalentModifierMask = .control
        select.representedObject = NSValue(range: scope)
        return menu
    }

    private func questionRange(at offset: Int) -> NSRange? {
        questionSpans.first { $0.live && NSLocationInRange(offset, $0.range) }?.range
            ?? citationSpans.first { NSLocationInRange(offset, $0.range) }?.range
            ?? questionSpans.first { NSLocationInRange(offset, $0.range) }?.range
    }

    private func questionBlock(_ range: NSRange, contains point: NSPoint) -> Bool {
        guard range.length > 0,
              let top = foldTextRect(NSRange(location: range.location, length: 1), line: true),
              let bottom = foldTextRect(NSRange(location: NSMaxRange(range) - 1, length: 1), line: true),
              top.union(bottom).contains(point) else { return false }
        if top.contains(point), let leading = foldTextRect(NSRange(location: range.location, length: 1)),
           point.x < leading.minX { return false }
        return true
    }

    private func addRevisionItems(to menu: NSMenu, turn: String, paragraph: Bool) {
        addMenuItem(menu, paragraph ? "整理这一段" : "整理这一轮",
                    paragraph ? #selector(editAnswer(_:)) : #selector(editTurn(_:)), target: self, value: turn)
        addMenuItem(menu, "请 AI 改这一轮", #selector(reviseAnswer(_:)), target: self, value: turn)
        addMenuItem(menu, "编辑历史", #selector(revisionHistory(_:)), target: self, value: turn)
    }

    private func replyFooter(at point: NSPoint) -> String? {
        let lanes = readingLanes
        guard point.x >= lanes.textLeading, point.x < lanes.footerTrailing else { return nil }
        let offset = transcript.characterIndexForInsertion(at: point)
        for footer in replyFooters where footer.range.location <= offset && offset <= NSMaxRange(footer.range) {
            let first = NSRange(location: footer.range.location, length: 1)
            let last = NSRange(location: NSMaxRange(footer.range) - 1, length: 1)
            if let top = foldTextRect(first, line: true), let bottom = foldTextRect(last, line: true),
               top.union(bottom).contains(point) {
                return footer.id
            }
        }
        return nil
    }

    private func makeReplyFooterMenu(_ id: String) -> NSMenu {
        let menu = AIReadingCommandMenu(.replyTime)
        menu.autoenablesItems = false
        addRevisionItems(to: menu, turn: id, paragraph: false)
        return menu
    }

    private func openReadingContextMenu(in reader: AIReadingTextView) -> Bool {
        guard let window = reader.window, window.firstResponder === reader,
              let length = reader.textStorage?.length, length > 0 else { return false }
        if !historyOnly, reader === transcript, openFocusedReplyFooterMenu() { return true }

        let selection = reader.selectedRange()
        guard selection.location != NSNotFound else { return false }
        let activeEnd = selection.length > 0 && reader.selectionAffinity == .downstream
            ? NSMaxRange(selection) - 1 : selection.location
        let offset = min(activeEnd, length - 1)
        let character = NSRange(location: offset, length: 1)
        let screen = reader.firstRect(forCharacterRange: character, actualRange: nil)
        let rect = reader.convert(window.convertFromScreen(screen), from: nil)
        let visible = rect.intersection(reader.visibleRect)
        guard !visible.isEmpty else { return false }

        let menu: NSMenu?
        if historyOnly {
            menu = selection.length > 0 ? TeXeedTextContextMenu.editing(reader) : nil
        } else if reader === transcript, let question = questionMenu(at: NSPoint(x: visible.midX, y: visible.midY), offset: offset) {
            menu = question
        } else {
            menu = answerBodyMenu(in: reader, at: offset)
        }
        guard let menu else { return false }
        if let commands = menu as? AIReadingCommandMenu {
            if commands.kind.isRevision {
                return showReadingMenu(commands, at: NSPoint(x: visible.minX, y: visible.maxY), in: reader)
            }
            let scope = commands.kind == .question ? questionRange(at: offset) : bodySpans.first {
                ($0.reader ?? transcript) === reader && NSLocationInRange(offset, $0.range)
            }?.range
            var region = visible
            if reader !== transcript {
                region = reader.visibleRect
            } else if let scope, scope.length > 0,
                      let first = foldTextRect(NSRange(location: scope.location, length: 1), line: true),
                      let last = foldTextRect(NSRange(location: NSMaxRange(scope) - 1, length: 1), line: true) {
                region = first.union(last)
                region.origin.x = readingLanes.textLeading
                region.size.width = readingLanes.answerWidth
            }
            return showReadingMenu(commands, at: NSPoint(x: region.midX, y: region.midY), in: reader, centered: true)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: visible.minX, y: visible.maxY), in: reader)
        return true
    }

    private func openFocusedReplyFooterMenu() -> Bool {
        let selection = transcript.selectedRange()
        guard selection.length == 0,
              let footer = replyFooters.first(where: { NSLocationInRange(selection.location, $0.range) }),
              let turn = current?.turns.first(where: { $0.id == footer.id }), canReviseAnswer(turn),
              let rect = foldTextRect(NSRange(location: footer.range.location, length: 1), line: true),
              rect.intersects(transcript.visibleRect) else { return false }
        return showReadingMenu(makeReplyFooterMenu(footer.id), at: NSPoint(x: readingLanes.textLeading, y: rect.maxY), in: transcript)
    }

    func showReadingMenu(_ menu: NSMenu, at point: NSPoint, in anchor: NSView,
                         centered: Bool = false, defersFocus: Bool = false, fromPointer: Bool = false) -> Bool {
        guard let menu = menu as? AIReadingCommandMenu, let window = anchor.window,
              !anchor.isHiddenOrHasHiddenAncestor else { return false }
        var actions: [String: NSMenuItem] = [:]
        func choices(from source: NSMenu, prefix: String) -> [AIComposerChoice] {
            var commands: [AIComposerChoice] = []
            var group = false
            for (index, item) in source.items.enumerated() where !item.isHidden {
                if item.isSeparatorItem { group = !commands.isEmpty; continue }
                let id = prefix + String(index)
                let shortcut = item.keyEquivalent.isEmpty ? nil : "Ctrl+" + item.keyEquivalent.uppercased()
                let children = item.submenu.map { choices(from: $0, prefix: id + ".") } ?? []
                actions[id] = item
                commands.append(.init(id: id, label: item.title, isAvailable: item.isEnabled,
                                      help: item.toolTip, startsGroup: group, shortcut: shortcut,
                                      checked: item.state == .on, subchoices: children))
                group = false
            }
            return commands
        }
        // Keep Cocoa's command targets and arguments, but draw and route both
        // levels with TeXeed's popup instead of entering a tracking loop.
        let commands = choices(from: menu, prefix: "")
        guard !commands.isEmpty else { return false }
        let list = composerChoicesPopup ?? AIComposerChoicesPopup()
        composerChoicesPopup = list
        let screenPoint = window.convertPoint(toScreen: anchor.convert(point, to: nil))
        let lineHeight: CGFloat = menu.kind == .lockedFormula ? 22
            : menu.kind == .lockedTable || menu.kind == .tableRail || menu.inheritsReadingLineHeight?() == true ? 28.125 : 15.24
        let selectionWidth: CGFloat = menu.kind == .revisionSelection
            ? CGFloat(max(0, (commands.first(where: { $0.label.hasPrefix("删除所选") })?.label.count ?? 8) - "删除所选 0 段".count)) * 7
            : 0
        let takesFocusOnRow = defersFocus || menu.kind.takesFocusOnRow
        list.show(commands, selectedID: nil, anchor: anchor, workspace: self, openedFromMouse: false,
                  commandPoint: screenPoint, readingLayout: .init(width: menu.commandWidth + selectionWidth, captionHeight: lineHeight,
                                                                  centered: centered, locked: menu.kind.isLocked,
                                                                  standardEdit: menu.kind == .composer,
                                                                  typography: menu.kind.typography,
                                                                  takesFocusOnRow: takesFocusOnRow,
                                                                  hidesSourceSelection: menu.kind == .replyTime,
                                                                  routesKeysThroughOwnerUntilFocused: fromPointer && menu.kind.takesFocusOnRow &&
                                                                    !transcript.annotationMarking)) { id in
            guard let item = actions[id] else { return }
            if let action = item.action, item.isEnabled { NSApp.sendAction(action, to: item.target, from: item) }
        }
        return true
    }

    @discardableResult
    private func addMenuItem(_ menu: NSMenu, _ title: String, _ action: Selector,
                             target: AnyObject, value: String? = nil, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = value
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    func beginAnnotation() {
        guard current != nil, revisionSurfaces.isEmpty,
              current?.turns.contains(where: { !$0.segments.isEmpty && canReferenceAnswer($0) }) == true else { return }
        setReadingAnnotationPointer(true)
        onAnnotationModeChanged?()
        window?.makeFirstResponder(transcript)
        showNotice("拖动选择回答中的文字，按 Esc 退出批注模式。")
    }

    func cancelAnnotation() {
        guard transcript.annotationMarking else { return }
        annotationDestinationID = nil
        setReadingAnnotationPointer(false)
        if status.text == "拖动选择回答中的文字，按 Esc 退出批注模式。" {
            showNotice("")
        }
    }

    private func containsReadingOffset<T>(_ offset: Int, in spans: [T], range: (T) -> NSRange) -> Bool {
        readingSpan(at: offset, in: spans, range: range) != nil
    }

    private func readingSpan<T>(at offset: Int, in spans: [T], range: (T) -> NSRange) -> T? {
        var low = 0, high = spans.count
        while low < high {
            let mid = (low + high) / 2
            if range(spans[mid]).location <= offset { low = mid + 1 } else { high = mid }
        }
        guard low > 0, NSLocationInRange(offset, range(spans[low - 1])) else { return nil }
        return spans[low - 1]
    }

    private func readingSelectionSpan(at offset: Int) -> SelectionSpan? {
        readingSpan(at: offset, in: selectionSpans, range: { $0.range })
    }

    fileprivate func isReadingText(_ offset: Int) -> Bool {
        if isQuestionLine(offset) { return true }
        if case .answer = readingSelectionSpan(at: offset)?.owner { return true }
        return false
    }

    private func isQuestionLine(_ offset: Int) -> Bool {
        // The ordinal is drawn separately but belongs to the same line.
        guard let storage = transcript.textStorage, offset < storage.length,
              let tag = storage.attribute(.texeedTurnTextLine, at: offset, effectiveRange: nil) as? Int else { return false }
        return tag == AITurnTextLine.question.rawValue || tag == AITurnTextLine.lastQuestion.rawValue
    }

    fileprivate func revealReadingSelectionEnd() {
        let selection = transcript.selectedRange()
        let forward = selection.length > 0 && transcript.selectionAffinity == .downstream
        let index = forward ? NSMaxRange(selection) - 1 : selection.location
        guard var row = foldTextRect(NSRange(location: index, length: 1), line: true) else { return }
        // Questions use a natural line box. In an answer only the document
        // end uses the entire line, including its extra leading.
        if !isQuestionLine(index), readingSelectionSpan(at: index)?.range.upperBound != index + 1,
           let top = forwardProseEdge(at: index, in: transcript) {
            row.origin.y = top
            row.size.height = AIReadingTypography.naturalLineHeight
        }
        revealFocusRect(row)
    }

    private func saveReadingSelection() {
        guard !changingReadingStorage, let text = transcript.textStorage?.mutableString else { return }
        let selected = transcript.selectedRange()
        guard let span = readingSelectionSpan(at: selected.location),
              NSMaxRange(selected) <= NSMaxRange(span.range), NSMaxRange(selected) <= text.length else { return }
        if selected.length == 0 { scopedSelections.removeValue(forKey: span.owner); return }
        let local = NSRange(location: selected.location - span.range.location, length: selected.length)
        scopedSelections[span.owner] = .init(localRange: local, text: text.substring(with: selected), affinity: transcript.selectionAffinity)
    }

    private func savedReadingSelection(in span: SelectionSpan) -> (NSRange, NSSelectionAffinity)? {
        guard let stored = scopedSelections[span.owner], let text = transcript.textStorage?.mutableString,
              NSMaxRange(stored.localRange) <= span.range.length else { return nil }
        let absolute = NSRange(location: span.range.location + stored.localRange.location, length: stored.localRange.length)
        guard NSMaxRange(absolute) <= text.length, text.substring(with: absolute) == stored.text else {
            scopedSelections.removeValue(forKey: span.owner)
            return nil
        }
        return (absolute, stored.affinity)
    }

    private func activateReadingSelection(at offset: Int) {
        guard let target = readingSelectionSpan(at: offset) else { return }
        let selected = transcript.selectedRange()
        if NSLocationInRange(selected.location, target.range), NSMaxRange(selected) <= NSMaxRange(target.range) { return }
        saveReadingSelection()
        if let (range, affinity) = savedReadingSelection(in: target) {
            transcript.setSelectedRange(range, affinity: affinity, stillSelecting: false)
        } else {
            transcript.setSelectedRange(NSRange(location: offset, length: 0))
        }
    }

    private func setReadingAnnotationPointer(_ marking: Bool) {
        transcript.annotationMarking = marking
        for table in tableViews.values {
            (table.textView as? AIReadingTextView)?.annotationMarking = marking
            table.refreshReadingPointer()
        }
        for formula in formulaScrollers.values { formula.refreshReadingPointer() }
    }

    @objc private func stopAnswerAnnotation() { cancelAnnotation() }

    @objc private func contextAnnotateAnswer(_ item: NSMenuItem) {
        let id = (item as? AIAnnotationMenuItem)?.conversationID
        if let id, annotationDestinations?().contains(where: { $0.id == id }) != true { return }
        annotationDestinationID = id
        defer { if !transcript.annotationMarking { annotationDestinationID = nil } }
        if readSelection(in: menuReader ?? transcript) == nil { beginAnnotation() }
        else { annotateAnswer() }
    }

    @objc private func annotateAnswer() {
        let reader = menuReader ?? transcript
        guard let selection = referenceSelection(in: reader) else { return }
        let screen = reader.firstRect(forCharacterRange: reader.selectedRange(), actualRange: nil)
        var position = window.map { convert($0.convertFromScreen(screen), from: nil) } ?? bounds
        let visible = reader.convert(reader.visibleRect, to: self)
        if !visible.isEmpty, !visible.intersects(position) {
            position = NSRect(x: min(max(position.minX, visible.minX), visible.maxX - 1),
                              y: min(max(position.minY, visible.minY), visible.maxY - 1), width: 1, height: 1)
        }
        onAnswerAnnotation?(selection, position)
    }

    @objc private func followUpAnswer() {
        if !isSending, let selection = referenceSelection(in: menuReader ?? transcript) { onFollowUp?(selection) }
    }

    @objc private func bookmarkAnswer() {
        let reader = menuReader ?? transcript
        guard let selection = referenceSelection(in: reader) else { return }
        let range = reader.selectedRange()
        let name = range.length == 1
            ? reader.textStorage?.attribute(.texeedPictureText, at: range.location, effectiveRange: nil) as? String
            : nil
        onAddBookmark?(selection, name)
    }

    @objc private func bookmarkQuestion(_ item: NSMenuItem) {
        if let selection = item.representedObject as? AIAnswerSelection { onAddBookmark?(selection, nil) }
    }

    private func showBookmarks() { bookmarkShelf?.open(focus: true) }

    private func openBookmark(_ bookmark: AIBookmark) {
        guard let anchor = bookmark.anchor else { return }
        if anchor.segmentId.hasPrefix("@question:") {
            if current?.turns.first(where: { $0.id == anchor.turnId })?.foldState.collapsed == true {
                changeTurnFold(.reveal, id: anchor.turnId)
            }
            if let citation = citationSpans.first(where: {
                $0.turn == anchor.turnId && $0.model.segmentId == anchor.segmentId && $0.model.revision == anchor.revision
            }) {
                let source = citation.model.text as NSString
                let quoteLength = anchor.quote.utf16.count
                let saved = NSRange(location: max(0, anchor.textOffset ?? anchor.offset), length: quoteLength)
                let match: NSRange
                if NSMaxRange(saved) <= source.length, source.substring(with: saved) == anchor.quote { match = saved }
                else {
                    match = source.range(of: anchor.quote)
                    if match.location == NSNotFound || match != source.range(of: anchor.quote, options: .backwards) {
                        showNotice("无法定位标签，原内容可能已改变。")
                        return
                    }
                }
                if let range = citation.map(match, toSource: false) {
                    revealReadingRange(range, select: false, topInset: 24, moveFocus: false)
                }
                return
            }
            guard anchor.segmentId == "@question:0" else { return }
            guard let question = questionSpans.first(where: { $0.turn == anchor.turnId }) else { return }
            let text = (transcript.string as NSString).substring(with: question.range) as NSString
            let saved = NSRange(location: max(0, anchor.textOffset ?? anchor.offset), length: anchor.length)
            let local: NSRange
            if NSMaxRange(saved) <= text.length, text.substring(with: saved) == anchor.quote { local = saved }
            else {
                local = text.range(of: anchor.quote)
                guard local == text.range(of: anchor.quote, options: .backwards) else {
                    showNotice("未能定位书签，原内容可能已变化。")
                    return
                }
            }
            if local.location != NSNotFound {
                revealReadingRange(NSRange(location: question.range.location + local.location, length: local.length),
                                   select: false, topInset: 24, moveFocus: false)
            } else { showNotice("无法定位标签，原内容可能已改变。") }
        } else {
            reveal(anchor, owner: "bookmark:" + bookmark.id, context: (bookmark.contextBefore, bookmark.contextAfter),
                   bookmark: true, moveFocus: false)
        }
    }

    @objc private func editAnswer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let reader = menuReader ?? transcript
        let location = bodySpans.first {
            $0.turn == id && ($0.reader ?? transcript) === reader && NSLocationInRange(turnMenuAnchor, $0.range)
        }.map { span in
            let raw = span.rawRange(NSRange(location: turnMenuAnchor, length: 1))
            let source = span.segment.text as NSString
            let paragraph = source.paragraphRange(for: NSRange(location: min(raw.location, source.length), length: 0))
            let first = visibleAnswerRange(turn: id, segment: span.segment.id,
                                           source: NSRange(location: paragraph.location, length: 1), in: reader)?.location
            let screenTop = revisionReadingTop(at: first ?? turnMenuAnchor, in: reader)
            return AIRevisionLocation(segmentID: span.segment.id, sourceOffset: raw.location, windowTop: screenTop)
        }
        onEditAnswer?(id, location)
    }

    @objc private func editTurn(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onEditAnswer?(id, nil) }
    }

    private func revisionReadingTop(at position: Int, in reader: AIReadingTextView) -> CGFloat? {
        guard let rectangle = placementRectangle(position, in: reader), !rectangle.isEmpty else { return nil }
        return reader.convert(rectangle, to: nil).maxY
    }

    private func revisionRow(at offset: Int, in reader: AIReadingTextView, panel: AIRevisionPanel) -> AIRevisionRow? {
        guard let span = bodySpans.first(where: {
            $0.turn == panel.revision.turnId && ($0.reader ?? transcript) === reader && NSLocationInRange(offset, $0.range)
        }) else { return nil }
        return panel.row(segment: span.segment.id, offset: span.rawRange(NSRange(location: offset, length: 1)).location)
    }

    private func revisionRow(at offset: Int, in reader: AIReadingTextView) -> (panel: AIRevisionPanel, row: AIRevisionRow, caret: Int)? {
        guard !revisionSurfaces.isEmpty,
              let span = bodySpans.first(where: { ($0.reader ?? transcript) === reader && NSLocationInRange(offset, $0.range) }),
              let panel = revisionSurfaces[span.turn] else { return nil }
        let source = span.rawRange(NSRange(location: offset, length: 1)).location
        guard let row = panel.row(segment: span.segment.id, offset: source), let range = row.sourceRange else { return nil }
        return (panel, row, source - range.location)
    }

    private func clickRevisionRow(_ event: NSEvent) -> Bool {
        guard !revisionSurfaces.isEmpty,
              event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty else { return false }
        let point = transcript.convert(event.locationInWindow, from: nil)
        let offset = transcript.characterIndexForInsertion(at: point)
        guard let (panel, row, caret) = revisionRow(at: offset, in: transcript) else { return false }
        let top = revisionTop(turn: panel.revision.turnId, row: row)
        if let previous = focusedRevisionPanel, previous !== panel { previous.focusRenderedParagraph() }
        panel.activate(row, top: top, caret: caret)
        return panel.selectingRows || !row.locked
    }

    private func revisionTop(turn: String, row: AIRevisionRow) -> CGFloat? {
        if let panel = revisionSurfaces[turn], panel.editingRow?.id == row.id,
           let placement = practicePlacements.first(where: { $0.view === panel }),
           let box = placementRectangle(placement.offset, in: transcript) {
            return transcript.convert(box, to: nil).midY + placement.size.height / 2
        }
        return revisionReadingOffset(turn: turn, row: row).flatMap { revisionReadingTop(at: $0, in: transcript) }
    }

    private func revisionReadingOffset(turn: String, row: AIRevisionRow) -> Int? {
        revisionReadingSpan(turn: turn, row: row, firstOnly: true)?.location
    }

    private func revisionReadingSpan(turn: String, row: AIRevisionRow, firstOnly: Bool = false) -> NSRange? {
        guard let source = row.sourceRange, source.length > 0 else { return nil }
        var covered: NSRange?
        for span in bodySpans where span.turn == turn && span.segment.id == row.segmentId && span.reader == nil {
            let intersection = NSIntersectionRange(span.source, source)
            guard intersection.length > 0 else { continue }
            let visible = span.visibleRange(intersection)
            if firstOnly { return visible }
            covered = covered.map { NSUnionRange($0, visible) } ?? visible
        }
        return covered
    }

    func restoreRevisionReading(turn: String, row: AIRevisionRow, windowTop: CGFloat) {
        guard let currentTop = revisionTop(turn: turn, row: row) else { return }
        let clip = reading.contentView
        let direction: CGFloat = clip.isFlipped ? -1 : 1
        var bounds = clip.bounds
        bounds.origin.y += (currentTop - windowTop) * direction
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reading.reflectScrolledClipView(clip)
    }

    @objc private func reviseAnswer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let turns = current?.turns,
              let index = turns.firstIndex(where: { $0.id == id }), canReviseAnswer(turns[index]),
              composer.isEditable else { return }
        focusComposer()
        let prefix = "请改写第 \(index + 1) 轮："
        if !composer.string.hasPrefix(prefix) {
            let draft = composer.string as NSString
            let prior = draft.range(of: "^请改写第 [0-9]+ 轮：", options: .regularExpression)
            let replace = prior.location == NSNotFound ? NSRange(location: 0, length: 0) : prior
            composer.replaceDraftPrefix(in: replace, with: prefix)
        }
        let end = NSRange(location: (composer.string as NSString).length, length: 0)
        composer.setSelectedRange(end)
        composer.scrollRangeToVisible(end)
    }

    @objc private func revisionHistory(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onRevisionHistory?(id) }
    }

    private func showAttachmentMenu(event: NSEvent?, fromContext: Bool) {
        guard let window else { return }
        let anchor = window.convertToScreen(addAttachment.convert(addAttachment.bounds, to: nil))
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        let pointer: NSPoint
        if let event, event.window === window, [.leftMouseDown, .leftMouseUp, .rightMouseDown].contains(event.type) {
            pointer = window.convertPoint(toScreen: event.locationInWindow)
        } else if fromContext || (event?.type != .keyDown && event?.type != .keyUp) {
            pointer = center
        } else {
            pointer = NSEvent.mouseLocation
        }
        let list = composerChoicesPopup ?? AIComposerChoicesPopup()
        composerChoicesPopup = list
        list.show(Self.composerCommands, selectedID: nil, anchor: addAttachment, workspace: self,
                  openedFromMouse: false, commandPoint: pointer) { [weak self] action in
            if AIComposerAttachmentPicker(rawValue: action) != nil { self?.onAddAttachment?(action) }
            else { self?.onComposerCommand?(action) }
        }
    }

    private static let composerCommands: [AIComposerChoice] = [
        .init(id: "upload", label: "上传文件", help: "保存文本、图片或 PDF 的内容快照。"),
        .init(id: "reference", label: "引用文件", help: "引用文件路径，按需读取当前内容。"),
        .init(id: "directory", label: "引用文件夹", help: "引用文件夹路径，按需查看目录和读取当前文件。"),
        .init(id: "note", label: "添加圈点说明", startsGroup: true),
        .init(id: "aiEntriesSelectAll", label: "全选圈点"),
        .init(id: "aiEntriesClearDone", label: "清理已完成圈点"),
        .init(id: "refresh", label: "刷新模型", startsGroup: true),
        .init(id: "settings", label: "AI 设置")
    ]

    private func navigateSameConversationTurn(_ id: String) {
        followsLiveReply = false
        changeTurnFold(.reveal, id: id)
        guard let marker = readingMarkers.first(where: { $0.id == id }),
              let row = foldTextRect(marker.start, line: true) else { return }
        scrollReading(to: row.minY, clip: reading.contentView)
        onReadingPositionChange?()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let reader = textView as? AIReadingTextView, let key = link as? String else { return false }
        if key == "texeed-origin" { onBranchOrigin?(); return true }
        if key.hasPrefix("texeed-project-source:") {
            let label = String(key.dropFirst("texeed-project-source:".count))
            if let reference = AIChatSourceReference(label) {
                reader.focusWindowLink(key: key, caption: label, at: charIndex) { [weak self] in
                    self?.onOpenSourceReference?(reference)
                }
                onOpenSourceReference?(reference)
            }
            return true
        }
        if key.hasPrefix("texeed-activity:") {
            toggleActivity(String(key.dropFirst("texeed-activity:".count)))
            return true
        }
        if key.hasPrefix("texeed-equation-jump:"),
           let target = equationDestinations[String(key.dropFirst("texeed-equation-jump:".count))] {
            navigateEquation(target, qualified: false)
            return true
        }
        if key.hasPrefix("#") {
            if let storage = reader.textStorage, charIndex >= 0, charIndex < storage.length {
                var range = NSRange()
                _ = storage.attribute(.link, at: charIndex, effectiveRange: &range)
                let name = String(key.dropFirst())
                storage.addAttribute(.toolTip, value: "未找到公式：" + (name.removingPercentEncoding ?? name), range: range)
            }
            return true
        }
        if Self.isEquationPreviewLink(key) {
            return activateEquation(key, at: charIndex, in: reader, jump: false)
        }
        if key.hasPrefix("texeed-turn:") {
            if let storage = reader.textStorage, charIndex >= 0, charIndex < storage.length,
               let origin = storage.attribute(.texeedTurnLinkOrigin, at: charIndex, effectiveRange: nil) as? String {
                _ = setInlineFocus(.turnLink(origin), reveal: false)
            }
            navigateSameConversationTurn(String(key.dropFirst("texeed-turn:".count)))
            return true
        }
        if key.hasPrefix("texeed-branch:") { onSelect?(String(key.dropFirst("texeed-branch:".count))); return true }
        if key.hasPrefix("texeed-reference:"),
           let reference = visibleReferences[String(key.dropFirst("texeed-reference:".count))] {
            let citation = String(key.dropFirst("texeed-reference:".count))
            if let link = sentAttachmentLinks[citation] {
                _ = setInlineFocus(.sentAttachment(citation), reveal: false)
                toggleSentAttachmentPreview(link)
            } else { onOpenReference?(reference) }
            return true
        }
        if key.hasPrefix("texeed-citation-history:"),
           let reference = visibleReferences[String(key.dropFirst("texeed-citation-history:".count))] {
            if reference.citationHistory?.versionId == nil {
                reader.focusWindowLink(key: key, caption: "原文已更新", at: charIndex) { [weak self] in
                    self?.onCitationHistory?(reference)
                }
            }
            onCitationHistory?(reference)
            return true
        }
        return false
    }

    private static func isQualifiedEquation(_ key: String) -> Bool {
        let pieces = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        return pieces.count == 2 && !pieces[1].isEmpty &&
            pieces[0].utf8.allSatisfy { (48...57).contains($0) } && (Int(pieces[0]) ?? 0) > 0
    }

    static func isEquationPreviewLink(_ key: String) -> Bool {
        key.hasPrefix("texeed-equation:") || key.hasPrefix("texeed-history-equation:")
    }

    func previewsEquation(_ key: String, in reader: AIReadingTextView) -> Bool {
        equationPreview.matches(key, in: reader)
    }

    func activateEquation(_ key: String, at character: Int, in reader: AIReadingTextView, jump: Bool) -> Bool {
        if !jump { deferredEquationJump?.cancel() }
        if key.hasPrefix("texeed-history-equation:") {
            guard let history = historicalEquationLinks[String(key.dropFirst("texeed-history-equation:".count))],
                  let preview = history.historicalPreview else { return false }
            if jump, let target = history.target { navigateEquation(target, qualified: false) }
            else {
                let spec = preview.source.map { AIMathSpec(source: $0, display: true) }
                showEquationPreview(key, spec, caption: preview.caption, accessibleTeX: preview.source, from: character, in: reader)
            }
            return true
        }
        guard key.hasPrefix("texeed-equation:"),
              let reference = liveEquationLinks[String(key.dropFirst("texeed-equation:".count))]
        else { return false }
        if let target = reference.target,
           let segment = current?.turns.first(where: { $0.id == target.turnId })?.segments.first(where: { $0.id == target.segmentId }),
           let formula = segment.presentation?.formulas.first(where: { $0.start == target.offset }) {
            if jump {
                navigateEquation(target, qualified: Self.isQualifiedEquation(reference.reference ?? ""))
            } else {
                showEquationPreview(key, formula.specification, caption: reference.number ?? formula.number,
                                    accessibleTeX: formula.copyTex, from: character, in: reader)
            }
        } else {
            showEquationPreview(key, nil, caption: nil, accessibleTeX: nil, from: character, in: reader)
        }
        return true
    }

    func previewFormula(_ anchor: AIAnswerAnchor, ready: @escaping (NSImage?) -> Void) {
        guard anchor.previewKind == "formula", let source = anchor.previewSource else { ready(nil); return }
        let spec = AIMathSpec(source: source, display: true)
        formulaAssets.preview(spec) { [weak self] image in
            guard let self, image != nil else { ready(nil); return }
            let preview = formulaAssets.attachment(spec, color: palette.chatInk, fontSize: 15).image
            ready(preview.flatMap { $0.size.width <= 360 && $0.size.height <= 64 ? $0 : nil })
        }
    }

    private func navigateEquation(_ target: AIFormulaTarget, qualified: Bool) {
        deferredEquationJump?.cancel()
        equationPreview.close()
        cancelViewportRestore()
        cancelWidthReadingRestore()
        followsLiveReply = false
        if qualified, revisionSurfaces[target.turnId] != nil, let leaveRevision = onLeaveRevisionForEquation {
            let scope = readingScope
            deferredEquationJump = Task { [weak self] in
                guard !Task.isCancelled, self?.readingScope == scope else { return }
                do {
                    try await leaveRevision(target.turnId)
                } catch {
                    if let self, !Task.isCancelled, readingScope == scope { showNotice(error.localizedDescription) }
                    return
                }
                guard let self, !Task.isCancelled, readingScope == scope,
                      window != nil, !isHiddenOrHasHiddenAncestor else { return }
                scrollToEquation(target, qualified: true)
            }
        } else {
            scrollToEquation(target, qualified: qualified)
        }
    }

    private func scrollToEquation(_ target: AIFormulaTarget, qualified: Bool) {
        let source = NSRange(location: target.offset, length: target.length)
        guard let segment = historyPage?.segment ?? current?.turns.first(where: { $0.id == target.turnId })?
            .segments.first(where: { $0.id == target.segmentId }) else { return }
        revealHeadingPath(turnID: target.turnId, segment: segment, offset: target.offset)
        let destination = readerForSource(turn: target.turnId, segment: target.segmentId, source: source)
        guard let range = visibleAnswerRange(turn: target.turnId, segment: target.segmentId, source: source, in: destination)
        else { return }
        practiceWidthAnchor = nil
        cancelWidthReadingRestore()
        layoutSubtreeIfNeeded()
        let clip = reading.contentView
        let originInset: CGFloat = 24
        if destination !== transcript, let table = tablePlacements.first(where: { $0.view.textView === destination }) {
            if table.view.superview == nil, let frame = placementRectangle(table.offset, in: transcript) {
                let y = max(0, frame.minY - (qualified ? originInset : 0))
                ensureReadingExtent(through: NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: reading.contentSize.height))
                scrollReading(to: y, clip: clip)
            }
            placeReadingOverlays()
            table.view.reveal(range)
        }
        // Input-method rectangles can be empty for offscreen text. The layout manager
        // supplies the destination glyph in document coordinates before the scroll.
        guard let glyph = placementRectangle(range.location, in: destination), !glyph.isEmpty else { return }
        let local = transcript.convert(glyph, from: destination)
        let bounds = reading.documentVisibleRect
        let start = local.minY - bounds.minY, end = local.maxY - bounds.minY
        let height = bounds.height
        let delta: CGFloat
        if qualified { delta = start - originInset }
        else if start <= 0 && end >= height { delta = 0 }
        else if start < 0 { delta = max(start, end - height) }
        else if end > height { delta = min(start, end - height) }
        else { delta = 0 }
        guard abs(delta) > 0.5 else { return }
        let y = max(0, bounds.minY + delta)
        ensureReadingExtent(through: NSRect(origin: NSPoint(x: bounds.minX, y: y), size: bounds.size))
        scrollReading(to: y, clip: clip)
    }

    private func showEquationPreview(_ key: String, _ spec: AIMathSpec?, caption: String?, accessibleTeX: String?,
                                     from character: Int, in reader: AIReadingTextView) {
        guard !equationPreview.matches(key, in: reader) else { return }
        let width = equationPreviewWidth(for: reader)
        let graphic = spec.map { formulaAssets.attachment($0, color: palette.practiceInk, maximumWidth: .greatestFiniteMagnitude) }
        equationPreview.show(key, in: reader, at: character, maximumReadingWidth: width, palette: palette,
                             formula: graphic, source: accessibleTeX, caption: caption)
        if let spec {
            formulaAssets.previewWhenResolved(spec) { [weak self, weak reader] loaded in
                guard let self, let reader, loaded != nil, equationPreview.matches(key, in: reader) else { return }
                let image = formulaAssets.attachment(spec, color: palette.practiceInk, maximumWidth: .greatestFiniteMagnitude).image
                equationPreview.update(image, for: key, from: reader, maximumReadingWidth: equationPreviewWidth(for: reader))
            }
        }
    }

    private func equationPreviewWidth(for reader: AIReadingTextView) -> CGFloat {
        if reader !== transcript { return reader.bounds.width }
        return readingLanes.equationPreviewWidth
    }

    func showComposerCatalog(_ catalog: AIComposerCatalog?) {
        composerCatalog = catalog
        updateComposerPreferences()
        if let catalog { onModelCatalogReady?(catalog) }
    }

    func showComposerConnection(_ name: String?, resolved: Bool = false) {
        connectionName.stringValue = name ?? "未激活连接"
        connectionName.toolTip = connectionName.stringValue
        composerFooter?.refreshSize()
        let connectionHint = "请在 AI 设置中激活已配置的连接。"
        if name == nil, resolved, status.text.isEmpty { showNotice(connectionHint) }
        if name != nil, status.text == connectionHint { showNotice("") }
    }

    private func updateComposerContext() {
        let model = composerCatalog?.model(for: current)
        if let model, let usage = liveContextUsage ?? current?.contextUsage, usage.model == model.id {
            contextUsage.stringValue = usage.display
            contextUsage.toolTip = usage.description
        } else if (model?.contextWindow ?? 0) > 0 {
            contextUsage.stringValue = "0.0%"
            contextUsage.toolTip = "尚无本模型请求用量；发送后按服务端返回的实际 token 数更新。"
        } else {
            contextUsage.stringValue = "—"
            contextUsage.toolTip = "模型目录尚未提供上下文窗口大小；有实际用量和窗口大小后显示百分比。"
        }
        composerFooter?.refreshSize()
    }

    func setPreferencesBusy(_ busy: Bool) {
        preferencesBusy = busy
        updateComposerPreferences()
        refreshSend()
    }

    func showComposerMenu(_ options: [AIComposerChoice], selected: String?, anchor: NSView, openedFromMouse: Bool = false,
                          select: @escaping (String) -> Void) {
        guard (!options.isEmpty || anchor === modelButton), anchor.window != nil else { return }
        onDismissItems?()
        let list = composerChoicesPopup ?? AIComposerChoicesPopup()
        composerChoicesPopup = list
        list.show(options, selectedID: selected, anchor: anchor, workspace: self, openedFromMouse: openedFromMouse, select: select)
    }

    private func updateComposerPreferences() {
        defer { updateComposerContext() }
        let canChoose = current != nil && !isSending && !savingFollowUps
        if !canChoose && composerChoicesPopup?.isOpen == true &&
           composerChoicesPopup?.isShowingOptions != true && composerChoicesPopup?.isShowingBranches != true {
            composerChoicesPopup?.close()
        }
        if preferencesBusy, let list = composerChoicesPopup, list.anchors(to: modelButton) || list.anchors(to: effortButton) {
            list.close()
        }
        if preferencesBusy, let window, window.firstResponder === modelButton || window.firstResponder === effortButton {
            window.makeFirstResponder(nil)
        }
        modelButton.isEnabled = canChoose && !preferencesBusy
        effortButton.isEnabled = canChoose && !preferencesBusy
        permissionButton.isEnabled = canChoose
        guard let catalog = composerCatalog else {
            let model = current?.selectedModelId ?? ""
            let effort = current?.selectedReasoningEffort ?? ""
            let label = AIComposerCatalog.label(effort, fallback: effort)
            modelButton.title = model.isEmpty ? "" : model + "（当前不可用）"
            modelButton.toolTip = model.isEmpty ? "选择当前会话的模型" : "当前会话选择的模型暂不可用，请刷新模型或选择其他模型。"
            effortButton.title = effort.isEmpty ? "服务端默认" : label + "（当前不可用）"
            effortButton.toolTip = effort.isEmpty ? "不发送 reasoning.effort，由服务端决定。模型目录未报告默认强度。" : "本次请求明确使用：" + label
            return
        }
        let shownModel = catalog.displayedChoice(.model, for: current)
        modelButton.title = shownModel?.label ?? "默认模型"
        modelButton.toolTip = shownModel?.isAvailable == false ? "当前会话选择的模型暂不可用，请刷新模型或选择其他模型。" : "选择当前会话的模型"
        effortButton.title = catalog.displayedChoice(.effort, for: current)?.label ?? "服务端默认"
        effortButton.toolTip = catalog.effortTooltip(for: current)
    }

    static func focused(in window: NSWindow?) -> AIWorkspaceView? {
        var candidate = window?.firstResponder as? NSView
        if let editor = candidate as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSView {
            candidate = owner
        }
        while let view = candidate {
            if let pane = view as? AIWorkspaceView {
                return pane.window === window && !pane.isHiddenOrHasHiddenAncestor && pane.current != nil ? pane : nil
            }
            candidate = view.superview
        }
        return nil
    }

    var focusedRevisionPanel: AIRevisionPanel? {
        guard !revisionSurfaces.isEmpty, let responder = window?.firstResponder as? NSView else { return nil }
        if let panel = revisionSurfaces.values.first(where: { responder === $0 || responder.isDescendant(of: $0) }) {
            return panel
        }
        // A locked row or an editable row after Esc uses the shared reading text view.
        guard let reader = responder as? AIReadingTextView else { return nil }
        return revisionRow(at: reader.selectedRange().location, in: reader)?.panel
    }

    static func handleBookmarkShortcut(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "g",
              let pane = focused(in: window) else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        guard modifiers == .command || modifiers == .control else { return false }
        pane.showBookmarks()
        return true
    }

    func showSearch() {
        guard current != nil, let readingArea else { return }
        if searchBar == nil {
            let bar = AIMessageSearchBar(frame: .zero)
            bar.applyTheme(palette)
            bar.onQuery = { [weak self] query in
                guard let self else { return }
                searchQuery = WindowsOrdinalQuery(query)
                searchIndex = 0
                updateSearchMatches()
                revealSearchMatch()
            }
            bar.onStep = { [weak self] in self?.moveSearch(by: $0) }
            bar.onClose = { [weak self] in _ = self?.closeSearchIfVisible() }
            bar.isHidden = true
            readingArea.install(bar)
            searchBar = bar
        }
        let reopening = searchBar?.isHidden == true
        setSearchVisible(true)
        searchBar?.focus(reopening: reopening)
    }

    @discardableResult
    func closeSearchIfVisible() -> Bool {
        guard searchBar?.isHidden == false else { return false }
        setSearchVisible(false)
        focusComposer()
        return true
    }

    private func setSearchVisible(_ visible: Bool) {
        guard let searchBar, searchBar.isHidden == visible else { return }
        cancelWidthReadingRestore()
        let clip = reading.contentView
        let top = transcript.convert(NSPoint.zero, to: nil).y
        let scrolled = clip.bounds.minY > 0
        searchBar.isHidden = !visible
        readingArea?.needsLayout = true
        layoutSubtreeIfNeeded()
        guard !followsLiveReply, scrolled else { return }
        // Both the backing clip and the document can shift when the toolbar changes height.
        var desired = clip.bounds
        desired.origin.y += top - transcript.convert(NSPoint.zero, to: nil).y
        clip.scroll(to: clip.constrainBoundsRect(desired).origin)
        reading.reflectScrolledClipView(clip)
    }

    private func updateSearchMatches() {
        let previous = searchMatches.indices.contains(searchIndex) ? searchMatches[searchIndex] : nil
        if let searchQuery {
            searchMatches = (current?.turns ?? []).compactMap {
                searchQuery.matches($0.question) || searchQuery.matches($0.answer) ? $0.id : nil
            }
        } else {
            searchMatches.removeAll(keepingCapacity: true)
        }
        searchIndex = previous.flatMap { searchMatches.firstIndex(of: $0) } ?? 0
        searchBar?.update(position: searchIndex, count: searchMatches.count)
    }

    private func moveSearch(by step: Int) {
        guard !searchMatches.isEmpty else { return }
        searchIndex = (searchIndex + step + searchMatches.count) % searchMatches.count
        searchBar?.update(position: searchIndex, count: searchMatches.count)
        revealSearchMatch()
    }

    private func revealSearchMatch() {
        guard searchMatches.indices.contains(searchIndex) else { return }
        followsLiveReply = false
        let id = searchMatches[searchIndex]
        changeTurnFold(.reveal, id: id)
        // Search reveals a whole turn, including its spacing. Keep a viewport already inside a long result.
        guard let index = readingMarkers.firstIndex(where: { $0.id == id }) else { return }
        func turnStart(_ marker: ReadingTurnMarker) -> Int {
            marker.start.location - (marker.collapsed ? 0 : Self.questionTop.length)
        }
        let start = turnStart(readingMarkers[index])
        let end = index + 1 < readingMarkers.count ? turnStart(readingMarkers[index + 1]) : transcript.string.utf16.count
        guard start >= 0, end > start,
              let first = foldTextRect(NSRange(location: start, length: 1), line: true),
              let last = foldTextRect(NSRange(location: end - 1, length: 1), line: true) else { return }
        let clip = reading.contentView
        let delta = Self.practiceRevealDelta(from: first.minY - clip.bounds.minY,
                                             to: last.maxY - clip.bounds.minY, length: reading.contentSize.height)
        guard delta != 0 else { return }
        let location = NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: location, size: clip.bounds.size)).origin)
        reading.reflectScrolledClipView(clip)
    }

    func showNotice(_ message: String) {
        guard status.text != message else { return }
        status.display(message, panelWidth: bounds.width)
        status.superview?.isHidden = message.isEmpty
    }

    private var composerPaper: NSColor {
        palette.dark ? NSColor(srgbRed: 51 / 255, green: 44 / 255, blue: 44 / 255, alpha: 1)
            : NSColor(srgbRed: 240 / 255, green: 242 / 255, blue: 245 / 255, alpha: 1)
    }

    private var composerPanelHasFocus: Bool {
        guard let window else { return false }
        if !(window is TeXeedWindow) { return window.firstResponder === composer }
        guard window.isKeyWindow, let panel = composerPanel, let view = window.firstResponder as? NSView
        else { return false }
        return view.isDescendant(of: panel)
    }

    private func updateComposerDivider(focused: Bool) {
        if let composerDivider { paint(composerDivider, focused ? palette.chatFocus : (palette.dark ? palette.practiceGuide : palette.line)) }
    }
    func focusComposer() { window?.makeFirstResponder(composer) }

    func focusComposerOptions() { window?.makeFirstResponder(addAttachment) }

    func composerOptionsAnchor(at point: NSPoint) -> Bool {
        !addAttachment.isHiddenOrHasHiddenAncestor && addAttachment.bounds.contains(addAttachment.convert(point, from: nil))
    }

    func composerItemsAnchor(at point: NSPoint) -> NSButton? {
        [referencesButton, attachmentsButton].first {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.contains($0.convert(point, from: nil))
        }
    }

    func updateBranchNavigation(_ conversations: [AIConversationRelation]) {
        let active = current.flatMap { active in conversations.first { $0.id == active.id } }
        sourceButton.isEnabled = active?.parentConversationId != nil
        let children = active.map { active in conversations.filter { $0.parentConversationId == active.id } } ?? []
        downstreamButton.isEnabled = !children.isEmpty
        guard children != downstream else { return }
        downstream = children
        let menu = NSMenu()
        for child in children {
            let choice = NSMenuItem(title: child.title, action: #selector(selectDownstream(_:)), keyEquivalent: "")
            choice.representedObject = child.id
            choice.toolTip = child.title
            choice.target = self
            menu.addItem(choice)
        }
        downstreamButton.menu = menu
    }

    @objc private func selectDownstream(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { onBranchDownstream?(id) }
    }

    private func openBranchChildren() {
        guard let window, !downstream.isEmpty else { return }
        let popup = composerChoicesPopup ?? AIComposerChoicesPopup()
        composerChoicesPopup = popup
        if popup.anchors(to: downstreamButton) { popup.close(); return }
        _ = window.makeFirstResponder(downstreamButton)
        let entries = downstream.map { AIComposerChoice(id: $0.id, label: $0.title, isAvailable: true, help: $0.title) }
        let width = entries.reduce(CGFloat.zero) {
            max($0, AIBranchNavigationTypography.advance($1.label, size: 12))
        } + 70
        let point = window.convertToScreen(downstreamButton.convert(downstreamButton.bounds, to: nil)).origin
        popup.show(entries, selectedID: nil, anchor: downstreamButton, workspace: self,
                   openedFromMouse: false, commandPoint: point,
                   readingLayout: .init(width: width, captionHeight: 15.24, branchNavigation: true)) { [weak self] id in
            self?.onBranchDownstream?(id)
        }
    }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === composer, !loadingDraft else { return }
        AIReadingEmoji.refreshEditor(composer)
        composerLines.textChanged()
        refreshSend()
        onDraft?(composer.string)
        refreshMentions()
    }

    func setProjectRoot(_ root: String?) {
        guard root != projectRoot else { return }
        mentionScan?.cancel()
        mentionScan = nil
        mentionLookup?.cancel()
        mentionContents = nil
        projectRoot = root
        composer.attachmentProject = root.map { ExplorerPreferences(root: URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL) }
        mentions.dismiss()
    }

    private var mentionQuery: (NSRange, String)? {
        let selection = composer.selectedRange()
        let text = composer.string as NSString
        guard selection.length == 0, selection.location > 0, selection.location <= text.length else { return nil }
        let at = text.range(of: "@", options: .backwards, range: NSRange(location: 0, length: selection.location))
        guard at.location != NSNotFound else { return nil }
        if at.location > 0 {
            let before = text.substring(with: NSRange(location: at.location - 1, length: 1))
            guard before == "(" || before == "[" || before.rangeOfCharacter(from: .whitespacesAndNewlines) != nil else { return nil }
        }
        var query = text.substring(with: NSRange(location: NSMaxRange(at), length: selection.location - NSMaxRange(at)))
        if query.hasPrefix("\"") {
            query.removeFirst()
            guard !query.contains("\""), !query.contains(where: { $0.isNewline }) else { return nil }
        } else if query.contains(where: { $0.isWhitespace || $0 == "\"" }) { return nil }
        return (NSRange(location: at.location, length: selection.location - at.location), query.replacingOccurrences(of: "\\", with: "/"))
    }

    private func refreshMentions() {
        mentionLookup?.cancel()
        guard !loadingDraft, current != nil, window?.firstResponder === composer, stopButton.isHidden,
              let root = projectRoot, let (_, query) = mentionQuery else { mentions.dismiss(); return }
        if let catalog = mentionContents {
            showMentions(catalog, matching: query)
            return
        }
        if mentionScan == nil { mentionScan = Task.detached(priority: .utility) { AIMentionCandidate.list(root: root) } }
        let scan = mentionScan
        mentionLookup = Task { [weak self] in
            guard let catalog = await scan?.value, let self, !Task.isCancelled, projectRoot == root else { return }
            mentionContents = catalog
            if window?.firstResponder === composer, mentionQuery?.1 == query { showMentions(catalog, matching: query) }
        }
    }

    private func showMentions(_ all: [AIMentionCandidate], matching query: String) {
        let matched = all.lazy.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }.prefix(9)
        mentions.display(Array(matched))
    }

    private func insertMention(_ candidate: AIMentionCandidate) {
        guard let (range, _) = mentionQuery else { return }
        let previous = composer.string
        loadingDraft = true
        composer.insertLiteral(candidate.token + " ", replacementRange: range)
        loadingDraft = false
        refreshSend()
        onMention?(.init(kind: "reference", path: candidate.path, mentionToken: candidate.token),
                   previous, composer.string)
        focusComposer()
    }

    func restoreDraft(_ prior: String, ifMatching expected: String) {
        guard composer.string == expected else { return }
        loadingDraft = true
        replaceComposerText(prior)
        composer.setSelectedRange(NSRange(location: (prior as NSString).length, length: 0))
        loadingDraft = false
        refreshSend()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if notification.object as? NSTextView === transcript {
            saveReadingSelection()
            updateDisplayFormulaSelection()
            return
        }
        guard notification.object as? NSTextView === composer, !loadingDraft else { return }
        refreshMentions()
    }

    @objc private func updateDisplayFormulaSelectionForWindow(_ notification: Notification) {
        guard let changed = notification.object as? NSWindow, changed === window || changed.parent === window else { return }
        updateDisplayFormulaSelection()
        if transcript.selectedRange().length > 0 { transcript.setNeedsDisplay(transcript.visibleRect) }
    }

    private func updateDisplayFormulaSelection() {
        guard !formulaScrollers.isEmpty else { return }
        let selection = transcript.selectedRange()
        let tint = transcript.visibleSelectionTint
        for view in formulaScrollers.values {
            view.showSelection(NSLocationInRange(view.characterOffset, selection) ? tint : nil)
        }
    }

    private var waitingTurn: String?
    private var hasSelectedReference = false
    private var composerWaitingTurn: String? {
        guard !isSending, let waitingTurn, !hasSelectedReference,
              composer.string.first(where: { !$0.isWhitespace }) == nil else { return nil }
        return waitingTurn
    }

    private func refreshSend() {
        steerButton.isEnabled = current != nil && !savingFollowUps && isSending && canSteer
        queueButton.isEnabled = current != nil && !savingFollowUps && isSending
        let waiting = composerWaitingTurn != nil
        let ready = !preferencesBusy && current != nil && !savingFollowUps && !isSending && !waiting
        sendButton.isEnabled = ready
        sendButton.isHidden = !ready
        stopButton.isEnabled = isSending || waiting
        stopButton.isHidden = !stopButton.isEnabled
        let label = waiting ? "停止等待并结束本轮" : "停止回答"
        if stopButton.toolTip != label {
            stopButton.toolTip = label
            stopButton.setAccessibilityLabel(label)
        }
    }

    private func send() {
        guard !sendButton.isHidden, sendButton.isEnabled else { return }
        onSend?(composer.string)
    }
}

private extension NSAttributedString.Key {
    static let texeedBranchMarker = Self("TeXeed.AIBranchMarker")
    static let texeedTurnLinkOrigin = Self("TeXeed.AITurnLinkOrigin")
    static let texeedDisplayFormulaNumber = Self("TeXeed.AIDisplayFormulaNumber")
    static let texeedReferenceCopy = Self("TeXeed.ReferenceCopy")
    static let texeedSentCitation = Self("TeXeed.SentCitation")
    static let texeedFoldSpacer = Self("TeXeed.AIFoldSpacer")
}

extension NSAttributedString.Key {
    static let texeedAnswerInlineCode = Self("TeXeed.AIAnswerInlineCode")
    static let texeedAnswerCodePadding = Self("TeXeed.AIAnswerCodePadding")
}

// The three flat reading menus use the WPF shared grid: 70 pt of chrome and
// the largest measured title plus gesture on a single row.
@MainActor final class AIReadingCommandMenu: NSMenu {
    enum Kind {
        case answer, question, replyTime, revision, revisionSelection, lockedTable, lockedFormula, tableRail, editor, composer
        var isLocked: Bool { self == .lockedTable || self == .lockedFormula }
        var isRevision: Bool { self == .revision || self == .revisionSelection || isLocked }
        var takesFocusOnRow: Bool {
            switch self {
            case .answer, .question, .replyTime, .composer: true
            default: false
            }
        }
        var typography: AIComposerChoicesPopup.MenuTypography? {
            switch self {
            case .answer, .question, .replyTime: .applicationMenu
            case .composer: .textBox
            default: nil
            }
        }
        var width: CGFloat {
            switch self {
            case .answer: 70 + 85.2
            case .question: 70 + 108
            case .replyTime: 70 + 79.07
            case .revision: 137.06
            case .revisionSelection: 144.14
            case .lockedTable, .lockedFormula, .composer: 175.33
            case .tableRail: 118
            case .editor: 143
            }
        }
    }
    let kind: Kind
    lazy var commandWidth = kind.width
    var inheritsReadingLineHeight: (() -> Bool)?

    init(_ kind: Kind) {
        self.kind = kind
        super.init(title: "")
    }

    required init(coder: NSCoder) { fatalError("Reading menus are built from live selections") }
}

// Only the main conversation has a fractional header. AppKit aligns NSClipView to backing pixels.
// Keep document coordinates relative to the visible scroll mask, including at either end of the text.
@MainActor private final class ReadingClip: NSClipView {
    override var documentVisibleRect: NSRect {
        NSRect(origin: bounds.origin, size: NSSize(width: bounds.width, height: superview?.bounds.height ?? bounds.height))
    }

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var result = proposed
        let height = superview?.bounds.height ?? proposed.height
        var limit = max(0, (documentView?.frame.height ?? 0) - height)
        // NSTextView rounds its frame outwards. Near the end use the actual
        // line extent, but never request layout of an unmeasured transcript.
        if limit > 0, proposed.minY >= limit - 2,
           let reader = documentView as? AIReadingTextView, let layout = reader.layoutManager,
           let container = reader.textContainer, let storage = reader.textStorage,
           layout.firstUnlaidCharacterIndex() >= storage.length {
            let end = reader.textContainerOrigin.y + layout.usedRect(for: container).maxY
            if abs(end - reader.frame.height) < 2 { limit = max(0, end - height) }
        }
        result.origin = NSPoint(x: 0, y: min(limit, max(0, proposed.minY)))
        return result
    }
}

@MainActor private final class AIWorkspaceReadingScrollView: NSScrollView {
    var fixedVerticalRailWidth: CGFloat?
    var reservesVerticalRail = false
    override var contentSize: NSSize {
        var size = super.contentSize
        if reservesVerticalRail { size.height = bounds.height }
        return size
    }
    var beforeClipWidthChange: (() -> Void)?
    private var lastWheelOrigin: CGFloat?
    private var wheelRemainder: CGFloat = 0
    override var acceptsFirstResponder: Bool { true }
    // A single click on a folded row focuses the viewport, not its editor.
    override func becomeFirstResponder() -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
        let clip = contentView
        let origin = clip.bounds.minY
        let target: CGFloat
        switch (modifiers, event.keyCode) {
        case ([], 125): target = origin + 16
        case ([], 126): target = origin - 16
        case ([], 121): target = origin + contentSize.height
        case ([], 116): target = origin - contentSize.height
        case (.control, 115): target = 0
        case (.control, 119): target = documentView?.frame.height ?? 0
        case ([], 115), ([], 119), ([], 49), (.shift, 49): return
        default: super.keyDown(with: event); return
        }
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: self)
        var bounds = clip.bounds
        bounds.origin.y = target
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(clip)
        center.post(name: NSScrollView.didLiveScrollNotification, object: self)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    func resetWheelNavigation() {
        lastWheelOrigin = nil
        wheelRemainder = 0
    }

    override func scrollWheel(with event: NSEvent) {
        guard !event.modifierFlags.contains(.shift), event.scrollingDeltaY != 0,
              abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else {
            if event.scrollingDeltaX != 0 || event.phase == .cancelled || event.momentumPhase == .ended {
                lastWheelOrigin = nil
            }
            super.scrollWheel(with: event)
            return
        }
        // Apply this delta now; AppKit can queue wheel input across a reversal
        // and deliver the last increments after the gesture has already stopped.
        // Precise devices send their own momentum deltas, which take the same path.
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: self)
        let clip = contentView
        let origin = clip.bounds.origin
        let precise = event.hasPreciseScrollingDeltas
        let keepRemainder = precise && lastWheelOrigin == origin.y && event.phase != .began
        let distance = event.scrollingDeltaY * (precise ? 1 : 48)
        let desired = origin.y - distance + (keepRemainder ? wheelRemainder : 0)
        var proposed = clip.bounds
        proposed.origin.y = desired
        let target = clip.constrainBoundsRect(proposed).origin
        if target != origin {
            clip.scroll(to: target)
            reflectScrolledClipView(clip)
        }
        let actual = clip.bounds.minY
        let residual = desired - actual
        wheelRemainder = precise && abs(residual) < 1 ? residual : 0
        lastWheelOrigin = actual
        center.post(name: NSScrollView.didLiveScrollNotification, object: self)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    override func tile() {
        if reservesVerticalRail, let width = fixedVerticalRailWidth, let rail = verticalScroller,
           hasVerticalScroller, !hasHorizontalScroller {
            // Keep the clip at a single width even during a height-only change.
            // A pass through AppKit's standard 17-point slot would reflow TextKit.
            tileVerticalRail(rail, width: width)
            return
        }
        super.tile()
        guard let width = fixedVerticalRailWidth, let rail = verticalScroller,
              hasVerticalScroller, !rail.isHidden else { return }
        tileVerticalRail(rail, width: width)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if clipView === contentView {
            if reservesVerticalRail, let rail = verticalScroller, let documentView {
                let extent = documentView.frame.height
                let range = max(0, extent - bounds.height)
                rail.isEnabled = range > 0
                rail.knobProportion = extent > 0 ? min(1, bounds.height / extent) : 1
                rail.doubleValue = range > 0 ? clipView.bounds.minY / range : 0
            }
            (verticalScroller as? AIReadingScrollbar)?.reflectOrigin(clipView.bounds.origin)
        }
    }

    private func tileVerticalRail(_ rail: NSScroller, width railWidth: CGFloat) {
        let width = max(0, bounds.width - railWidth)
        var clipFrame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        if reservesVerticalRail {
            let outer = backingAlignedRect(clipFrame, options: .alignAllEdgesOutward)
            clipFrame.origin.y = outer.minY
            clipFrame.size.height = outer.height
        }
        if contentView.frame != clipFrame {
            if contentView.frame.width != clipFrame.width { beforeClipWidthChange?() }
            contentView.frame = clipFrame
        }
        if reservesVerticalRail, let documentView {
            let origin = NSPoint(x: 0, y: -contentView.frame.minY)
            if documentView.frame.origin != origin { documentView.setFrameOrigin(origin) }
        }
        let railFrame = NSRect(x: width, y: 0, width: min(railWidth, bounds.width), height: bounds.height)
        if rail.frame != railFrame { rail.frame = railFrame }
    }
}

@MainActor final class AIReadingTextView: NSTextView, TeXeedPointerContextMenu {
    // AppKit reapplies a pixel-rounded document frame after tiling the scroll view.
    // The transcript begins at the outer mask, including when layout changes only its height.
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        guard let clip = superview as? ReadingClip else {
            super.setFrameOrigin(newOrigin)
            return
        }
        super.setFrameOrigin(NSPoint(x: newOrigin.x, y: -clip.frame.minY))
    }

    struct PictureStatusPlacement: Equatable {
        let cell: AIReadingPictureStatusCell
        let range: NSRange
        let frame: NSRect
        let visible: NSRect
    }

    private(set) var pictureStatusPlacements: [PictureStatusPlacement] = []
    var onVerticalNavigation: ((Bool) -> Void)?
    var onReadingPointerPress: (() -> Void)?
    var onFormulaScroll: ((NSEvent) -> Bool)?
    var contextMenu: ((NSEvent) -> NSMenu?)?
    var contextMenuKey: (() -> Bool)?
    var readingSelectionScope: ((Int) -> NSRange?)?
    var annotationSelected: (() -> Void)?
    var annotationCancelled: (() -> Void)?
    var onLayout: (() -> Void)?
    var foldClick: ((NSEvent) -> Bool)?
    var foldKey: (() -> Bool)?
    var pressHeading: ((NSPoint) -> ((NSPoint) -> Void)?)?
    var tabReading: ((Bool) -> Bool)?
    var onRevisionCommand: ((String) -> Bool)?
    var onRevisionLockedInsert: ((Bool) -> Bool)?
    private var projectSourceFocus: AIProjectSourceLinkFocus?

    func focusWindowLink(key: String, caption: String, at index: Int, open: @escaping () -> Void) {
        guard let window, let storage = textStorage, index >= 0, index < storage.length else { return }
        var range = NSRange()
        guard storage.attribute(.link, at: index, effectiveRange: &range) as? String == key, range.length > 0 else { return }
        let focus = projectSourceFocus ?? {
            let view = AIProjectSourceLinkFocus()
            addSubview(view)
            projectSourceFocus = view
            return view
        }()
        focus.setAccessibilityIdentifier(key.hasPrefix("texeed-project-source:")
            ? "TeXeed.AI.ProjectSourceLink" : "TeXeed.AI.CapturedExcerptLink")
        focus.anchor(in: self, range: range, label: caption) { [weak self] in
            guard let self, let storage = textStorage, index < storage.length,
                  storage.attribute(.link, at: index, effectiveRange: nil) as? String == key else { return false }
            open()
            return true
        }
        _ = window.makeFirstResponder(focus)
    }

    var hasAnswerCodeBlocks = false
    var hasAnswerQuotes = false
    var hasAnswerLists = false
    var hasAnswerThematicRules = false
    var hasAnswerStrike = false
    var hasAnswerInlineCode = false
    var hasTableBranchLinks = false
    private enum PointerMenu {
        case prepared(NSMenu?)
        case table
    }
    private var pendingPointerMenu: (menu: PointerMenu, release: NSEvent.EventType, origin: NSPoint)?
    private var equationPress: (key: String, index: Int, point: NSPoint)?
    private struct InlineButton: Equatable {
        let id: String
        let range: NSRange
        init(_ item: (String, NSRange)) { (id, range) = item }
    }
    private var inlineHover: InlineButton?
    private var inlinePointerPress: InlineButton?
    private var releaseHeading: ((NSPoint) -> Void)?
    private var inlineSpacePress: InlineButton?
    private var inlineKeyboardMark: InlineButton?
    var onSelectionVisibilityChange: (() -> Void)?

    var visibleSelectionTint: NSColor? {
        guard let chrome = layoutManager as? AIReadingLinkChrome, !chrome.suppressInactiveSelection,
              let window, window.firstResponder === self else { return nil }
        if window.isKeyWindow { return chrome.selectionTint }
        let key = NSApp.keyWindow
        return key?.parent === window && key?.accessibilityIdentifier() == "TeXeed.AI.ReadingMenuPopup"
            ? chrome.selectionTint : nil
    }

    func installInlineButtonChrome() {
        textContainer?.replaceLayoutManager(AIReadingLinkChrome())
        selectedTextAttributes = [.backgroundColor: AIReadingLinkChrome.selectionMarker]
    }

    func applySelectionTheme(_ palette: Palette) {
        (layoutManager as? AIReadingLinkChrome)?.selectionTint = palette.practiceSelection.withAlphaComponent(0.35)
        if selectedRange().length > 0 { setNeedsDisplay(visibleRect) }
    }

    func setPictureStatusPlacements(_ placements: [PictureStatusPlacement]) {
        guard placements != pictureStatusPlacements else { return }
        // The clip view already redraws newly exposed strips during scrolling.
        // A change limited to the visible slice does not repaint the label.
        func sharesDrawing(_ placement: PictureStatusPlacement, with others: [PictureStatusPlacement]) -> Bool {
            others.contains { $0.cell === placement.cell && $0.frame == placement.frame }
        }
        for placement in pictureStatusPlacements where !sharesDrawing(placement, with: placements) {
            setNeedsDisplay(placement.visible)
        }
        for placement in placements where !sharesDrawing(placement, with: pictureStatusPlacements) {
            setNeedsDisplay(placement.visible)
        }
        pictureStatusPlacements = placements
    }

    override func draw(_ dirtyRect: NSRect) {
        let chrome = layoutManager as? AIReadingLinkChrome
        chrome?.paintsSelection = visibleSelectionTint != nil
        super.draw(dirtyRect)
        for placement in pictureStatusPlacements where placement.visible.intersects(dirtyRect) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: placement.visible).addClip()
            placement.cell.drawLabel(in: placement.frame, flipped: isFlipped)
            NSGraphicsContext.restoreGraphicsState()
        }
        chrome?.drawSelection(in: self)
    }

    func setInactiveSelectionHidden(_ hidden: Bool) {
        guard let chrome = layoutManager as? AIReadingLinkChrome, chrome.suppressInactiveSelection != hidden else { return }
        chrome.suppressInactiveSelection = hidden
        if selectedRange().length > 0 { setNeedsDisplay(visibleRect) }
        onSelectionVisibilityChange?()
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        setInactiveSelectionHidden(false)
        return true
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, usesReadingPointer { setInactiveSelectionHidden(true) }
        return resigned
    }

    fileprivate func inlineButtonBox(_ range: NSRange) -> NSRect? {
        let pieces = inlineButtonBoxes(range)
        return pieces.dropFirst().reduce(pieces.first?.rect) { result, item in result?.union(item.rect) }
    }

    private func inlineButtonBoxes(_ range: NSRange) -> [(glyphs: NSRange, rect: NSRect)] {
        guard let layout = layoutManager, let textContainer, range.length > 0,
              NSMaxRange(range) <= (textStorage?.length ?? 0) else { return [] }
        layout.ensureLayout(forCharacterRange: range)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let branchLabel = (textStorage?.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment)?
            .attachmentCell as? AIReadingBranchLabel
        var pieces: [(NSRange, NSRect)] = []
        layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
            let piece = NSIntersectionRange(glyphs, lineGlyphs)
            guard piece.length > 0 else { return }
            let ink = layout.boundingRect(forGlyphRange: piece, in: textContainer)
            let baseline = line.minY + layout.location(forGlyphAt: piece.location).y
            let rect: NSRect
            if let branchLabel {
                rect = NSRect(origin: CGPoint(x: ink.minX + AIReadingBranchLabel.sideMargin, y: ink.minY),
                              size: branchLabel.layout.size)
            } else {
                rect = NSRect(x: ink.minX, y: baseline - AIReadingLinkChrome.baseline,
                              width: ink.width, height: AIReadingLinkChrome.height)
            }
            pieces.append((piece, rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)))
        }
        return pieces
    }

    fileprivate func setInlineButtonSpace(_ item: (String, NSRange)?) {
        inlineSpacePress = item.map(InlineButton.init)
        refreshInlineButtonSurfaces()
    }

    fileprivate func setInlineButtonKeyboardMark(_ item: (String, NSRange)?) {
        inlineKeyboardMark = item.map(InlineButton.init)
        refreshInlineButtonSurfaces()
    }

    private func refreshInlineButtonSurfaces() {
        guard let chrome = layoutManager as? AIReadingLinkChrome else { return }
        var buttons: [InlineButton] = []
        for button in [inlineHover, inlineSpacePress, inlineKeyboardMark].compactMap({ $0 }) {
            if !buttons.contains(where: { $0.id == button.id }) { buttons.append(button) }
        }
        guard !buttons.isEmpty || !chrome.linkSurfaces.isEmpty else { return }
        let origin = textContainerOrigin
        for old in chrome.linkSurfaces {
            setNeedsDisplay(old.box.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: -1))
        }
        chrome.linkSurfaces = []
        guard window != nil, !isHiddenOrHasHiddenAncestor, let storage = textStorage, !annotationMarking else { return }
        let palette = Palette(dark: (delegate as? AIWorkspaceView)?.darkReadingTheme ?? true)
        for item in buttons where item.range.location < storage.length {
            guard storage.attribute(.texeedTurnLinkOrigin, at: item.range.location, effectiveRange: nil) as? String == item.id else { continue }
            let hovered = inlineHover?.id == item.id
            let pressed = inlineSpacePress?.id == item.id || (hovered && inlinePointerPress?.id == item.id)
            for (glyphs, rect) in inlineButtonBoxes(item.range) where rect.intersects(visibleRect) {
                chrome.linkSurfaces.append(.init(glyphs: glyphs, box: rect.offsetBy(dx: -origin.x, dy: -origin.y),
                                                  hover: hovered ? palette.composerChoiceHover : nil,
                                                  pressed: pressed, focus: inlineKeyboardMark?.id == item.id ? palette.ink : nil))
                setNeedsDisplay(rect.insetBy(dx: -1, dy: -1))
            }
        }
        chrome.linkSurfaces.sort { $0.glyphs.location < $1.glyphs.location }
    }

    private func inlineButton(at point: NSPoint, character: Int?) -> InlineButton? {
        guard !annotationMarking, visibleRect.contains(point), let storage = textStorage else { return nil }
        let domain = NSRange(location: 0, length: storage.length)
        if let index = character {
            var range = NSRange()
            if let id = storage.attribute(.texeedTurnLinkOrigin, at: index, longestEffectiveRange: &range, in: domain) as? String,
               inlineButtonBoxes(range).contains(where: { $0.rect.contains(point) }) { return InlineButton((id, range)) }
        }
        // TextKit's insertion hit test can choose the adjacent cell at a y
        // covered by a tall inline object. Check the paint boxes on that row.
        guard hasTableBranchLinks, let layout = layoutManager, let container = textContainer else { return nil }
        let row = NSRect(x: 0, y: max(0, point.y - textContainerOrigin.y - 1),
                         width: container.containerSize.width, height: 2)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: row, in: container)
        guard glyphs.length > 0 else { return nil }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var result: InlineButton?
        storage.enumerateAttribute(.texeedTurnLinkOrigin, in: NSIntersectionRange(characters, domain)) { value, range, stop in
            guard let id = value as? String,
                  let attachment = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                  attachment.attachmentCell is AIReadingBranchLabel,
                  inlineButtonBoxes(range).contains(where: { $0.rect.contains(point) }) else { return }
            result = InlineButton((id, range))
            stop.pointee = true
        }
        return result
    }

    private func inlineButton(at windowPoint: NSPoint) -> InlineButton? {
        let point = convert(windowPoint, from: nil)
        return inlineButton(at: point, character: characterIndex(at: point))
    }

    private func setInlineHover(_ item: InlineButton?) {
        guard item != inlineHover else { return }
        inlineHover = item
        refreshInlineButtonSurfaces()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard hasAnswerInlineCode || hasAnswerCodeBlocks || hasAnswerQuotes || hasAnswerLists || hasAnswerThematicRules || hasAnswerStrike,
              let layoutManager, let textContainer, let textStorage else { return }
        let origin = textContainerOrigin
        let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let drawn = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: local, in: textContainer)
        guard drawn.length > 0 else { return }
        let visible = layoutManager.characterRange(forGlyphRange: drawn, actualGlyphRange: nil)
        if hasAnswerInlineCode {
            drawInlineCodeSurfaces(in: visible, using: layoutManager, container: textContainer, storage: textStorage)
        }
        if hasAnswerQuotes {
            AIReadingQuote.draw(visible: visible, local: local, storage: textStorage, layout: layoutManager, origin: origin)
        }
        if hasAnswerLists {
            AIReadingListItem.draw(visible: visible, storage: textStorage, layout: layoutManager, origin: origin)
        }
        if hasAnswerStrike {
            AIReadingInlineStrike.draw(visible: visible, storage: textStorage, layout: layoutManager, container: textContainer, origin: origin)
        }
        if hasAnswerThematicRules {
            AIReadingThematicRule.draw(visible: visible, storage: textStorage, layout: layoutManager, container: textContainer, origin: origin)
        }
        guard hasAnswerCodeBlocks else { return }
        let padding = AIReadingParagraphGaps.codePadding
        let whole = NSRange(location: 0, length: textStorage.length)
        textStorage.enumerateAttribute(.texeedAnswerCodeBlock, in: visible) { attribute, range, _ in
            guard let paper = attribute as? NSColor,
                  let style = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            else { return }
            var block = NSRange()
            _ = textStorage.attribute(.texeedAnswerCodeBlock, at: range.location, longestEffectiveRange: &block, in: whole)
            let firstGlyph = layoutManager.glyphIndexForCharacter(at: block.location)
            let first = layoutManager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
            let lastCharacter = NSMaxRange(block) - 1
            let bottom: CGFloat
            if lastCharacter < layoutManager.firstUnlaidCharacterIndex() {
                let lastGlyph = layoutManager.glyphIndexForCharacter(at: lastCharacter)
                let last = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil, withoutAdditionalLayout: true)
                let close = textStorage.attribute(.paragraphStyle, at: lastCharacter, effectiveRange: nil) as? NSParagraphStyle
                bottom = last.maxY - max(0, (close?.paragraphSpacing ?? 0)-padding)
            } else {
                // Continue below the paint clip without laying out offscreen code.
                bottom = local.maxY + padding
            }
            let left = origin.x + style.headIndent - padding
            let right = origin.x + textContainer.containerSize.width + min(0, style.tailIndent) + padding
            let top = first.minY
            let surface = NSRect(x: left, y: top + origin.y, width: max(0, right-left), height: max(0, bottom-top))
            paper.setFill()
            NSBezierPath(roundedRect: surface, xRadius: 8, yRadius: 8).fill()
        }
    }

    private func drawInlineCodeSurfaces(in visible: NSRange, using layout: NSLayoutManager,
                                        container: NSTextContainer, storage: NSTextStorage) {
        let origin = textContainerOrigin
        let font = AIReadingTypography.code
        let aboveBaseline = (font.ascender + font.descender) / 2
        let halfHeight = AIReadingTypography.lineHeight / 2
        storage.enumerateAttribute(.texeedAnswerInlineCode, in: visible) { value, range, _ in
            guard let paper = value as? NSColor else { return }
            // WPF paints each line of code with two margins. A decorative
            // space may wrap onto its own line and has no surface of its own.
            var start = range.location
            var end = NSMaxRange(range)
            if storage.attribute(.texeedAnswerCodePadding, at: start, effectiveRange: nil) != nil { start += 1 }
            if storage.attribute(.texeedAnswerCodePadding, at: end - 1, effectiveRange: nil) != nil { end -= 1 }
            guard start < end else { return }
            let code = layout.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
            paper.setFill()
            layout.enumerateLineFragments(forGlyphRange: code) { fragment, _, _, line, _ in
                let glyphs = NSIntersectionRange(line, code)
                guard glyphs.length > 0 else { return }
                let sides = layout.boundingRect(forGlyphRange: glyphs, in: container)
                    .insetBy(dx: -AIReadingTypography.inlineCodeSidePadding, dy: 0)
                let baseline = fragment.minY + layout.location(forGlyphAt: glyphs.location).y
                // Center on the code face's typographic box, not on TextKit's
                // taller body run. The rounded surface does not change hit ranges.
                let background = NSRect(x: sides.minX + origin.x, y: baseline - aboveBaseline - halfHeight + origin.y,
                                        width: sides.width, height: 2 * halfHeight)
                NSBezierPath(roundedRect: background, xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    override func layout() {
        super.layout()
        onLayout?()
        if inlineHover != nil || inlineSpacePress != nil || inlineKeyboardMark != nil { refreshInlineButtonSurfaces() }
        if let projectSourceFocus, window?.firstResponder === projectSourceFocus { projectSourceFocus.refreshPosition() }
    }
    var usesReadingPointer = false
    var answerPointerScope: ((Int) -> Bool)?
    var headingPointerScope: ((Int) -> Bool)?
    var foldPointerScope: ((NSPoint) -> Bool)?
    private var readingPointerArea: NSTrackingArea?
    var annotationMarking = false {
        didSet {
            guard annotationMarking != oldValue, let window else { return }
            if annotationMarking {
                inlinePointerPress = nil
                setInlineHover(nil)
                refreshInlineButtonSurfaces()
            }
            window.invalidateCursorRects(for: self)
            for picture in subviews.compactMap({ $0 as? AIReadingPictureSurface }) {
                window.invalidateCursorRects(for: picture)
            }
            if NSApp.isActive && window.isKeyWindow { applyReadingPointer(at: window.mouseLocationOutsideOfEventStream) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?(event) }

    override func rightMouseDown(with event: NSEvent) {
        guard contextMenu != nil else { super.rightMouseDown(with: event); return }
        preparePointerContextMenu(event)
    }

    override func rightMouseUp(with event: NSEvent) {
        if !presentPointerMenu(event) && contextMenu == nil { super.rightMouseUp(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if let release = releaseHeading {
            releaseHeading = nil
            release(convert(event.locationInWindow, from: nil))
            return
        }
        if let press = inlinePointerPress {
            inlinePointerPress = nil
            let target = inlineButton(at: event.locationInWindow)
            if target?.id == press.id {
                inlineHover = nil
                refreshInlineButtonSurfaces()
                (delegate as? AIWorkspaceView)?.releaseTurnLink(press.id)
            } else {
                inlineHover = target
                refreshInlineButtonSurfaces()
            }
            return
        }
        if let press = equationPress {
            equationPress = nil
            let point = event.locationInWindow
            if abs(point.x - press.point.x) <= 4, abs(point.y - press.point.y) <= 4,
               equationReference(at: point)?.key == press.key {
                _ = (delegate as? AIWorkspaceView)?.activateEquation(press.key, at: press.index, in: self, jump: false)
            }
            return
        }
        if !presentPointerMenu(event) { super.mouseUp(with: event) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            pendingPointerMenu = nil
            releaseHeading = nil
            equationPress = nil
            inlinePointerPress = nil
            inlineHover = nil
            inlineSpacePress = nil
            inlineKeyboardMark = nil
            (layoutManager as? AIReadingLinkChrome)?.linkSurfaces = []
        }
        super.viewWillMove(toWindow: newWindow)
    }

    var ownsPointerContextMenu: Bool { contextMenu != nil }
    var isAnswerTableReader: Bool { enclosingScrollView is AIReadingTable && delegate is AIWorkspaceView }

    @discardableResult func selectWholeAnswerTable() -> Bool {
        guard selectedRange().length == 0, let length = textStorage?.length, length > 0 else { return false }
        setSelectedRange(NSRange(location: 0, length: length))
        return true
    }

    func preparePointerContextMenu(_ event: NSEvent) {
        let release: NSEvent.EventType = event.type == .leftMouseDown ? .leftMouseUp : .rightMouseUp
        let point = convert(event.locationInWindow, from: nil)
        if isAnswerTableReader, let workspace = delegate as? AIWorkspaceView {
            window?.makeFirstResponder(self)
            workspace.prepareAnswerPointerSelection(in: self, at: point, selectTable: false)
            pendingPointerMenu = (.table, release, point)
        } else {
            let menu = contextMenu?(event)
            if let kind = (menu as? AIReadingCommandMenu)?.kind, kind == .answer || kind == .question {
                window?.makeFirstResponder(self)
            }
            pendingPointerMenu = (.prepared(menu), release, point)
        }
    }

    func presentPointerContextMenu(_ event: NSEvent) { _ = presentPointerMenu(event) }

    func presentReleasedTableContextMenu(_ event: NSEvent, context: NSPoint? = nil) {
        let point = convert(event.locationInWindow, from: nil)
        let menu = isAnswerTableReader
            ? (delegate as? AIWorkspaceView)?.tablePointerMenu(in: self, release: point, context: context ?? point)
            : contextMenu?(event)
        if let menu { showPointerMenu(menu, at: convert(event.locationInWindow, from: nil), defersFocus: true) }
    }

    func interruptReadingPointerGesture() {
        pendingPointerMenu = nil
        releaseHeading = nil
        equationPress = nil
        if inlinePointerPress != nil { inlinePointerPress = nil; setInlineHover(nil); refreshInlineButtonSurfaces() }
    }

    private func presentPointerMenu(_ event: NSEvent) -> Bool {
        guard let pending = pendingPointerMenu, pending.release == event.type else { return false }
        pendingPointerMenu = nil
        let point = convert(event.locationInWindow, from: nil)
        guard event.window === window, visibleRect.contains(point), visibleRect.contains(pending.origin) else { return true }
        switch pending.menu {
        case .prepared(let menu):
            if let menu { showPointerMenu(menu, at: point) }
        case .table:
            presentReleasedTableContextMenu(event, context: pending.origin)
        }
        return true
    }

    private func showPointerMenu(_ menu: NSMenu, at point: NSPoint, defersFocus: Bool = false) {
        if (delegate as? AIWorkspaceView)?.showReadingMenu(menu, at: point, in: self, defersFocus: defersFocus, fromPointer: true) != true {
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if onFormulaScroll?(event) != true { super.scrollWheel(with: event) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard usesReadingPointer, readingPointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        readingPointerArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if !usesReadingPointer || !applyReadingPointer(at: event.locationInWindow) { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if usesReadingPointer { applyReadingPointer(at: event.locationInWindow) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === readingPointerArea { setInlineHover(nil) }
        super.mouseExited(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if inlinePointerPress != nil || releaseHeading != nil {
            _ = applyReadingPointer(at: event.locationInWindow)
            return
        }
        super.mouseDragged(with: event)
    }

    @discardableResult
    private func applyReadingPointer(at windowPoint: NSPoint) -> Bool {
        guard let superview, hitTest(superview.convert(windowPoint, from: nil)) === self else {
            setInlineHover(nil)
            return false
        }
        let point = convert(windowPoint, from: nil)
        let hit = characterIndex(at: point)
        let button = inlineButton(at: point, character: hit)
        setInlineHover(button)
        let cursor = readingPointer(at: point, hit: hit, button: button).cursor
        if NSCursor.current !== cursor { cursor.set() }
        return true
    }

    func readingPointer(at point: NSPoint) -> AIReadingPointer {
        let hit = characterIndex(at: point)
        return readingPointer(at: point, hit: hit, button: inlineButton(at: point, character: hit))
    }

    private func readingPointer(at point: NSPoint, hit: Int?, button: InlineButton?) -> AIReadingPointer {
        if annotationMarking, answerPointerScope?(projectedPictureIndex(at: point) ?? hit ?? characterIndexForInsertion(at: point)) ?? true { return .pen }
        if !annotationMarking, foldPointerScope?(point) == true { return .link }
        if button != nil { return .link }
        guard let hit, let storage = textStorage else { return .text }
        if storage.attribute(.texeedTurnLinkOrigin, at: hit, effectiveRange: nil) != nil {
            return .text
        }
        if storage.attribute(.link, at: hit, effectiveRange: nil) != nil ||
            headingPointerScope?(hit) == true { return .link }
        if storage.attribute(.texeedFormulaSource, at: hit, effectiveRange: nil) != nil ||
            storage.attribute(.texeedDisplayFormulaNumber, at: hit, effectiveRange: nil) != nil { return .arrow }
        return .text
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           [.command, .control].contains(event.modifierFlags.intersection(.deviceIndependentFlagsMask)),
           let command = event.charactersIgnoringModifiers, ["s", "z"].contains(command),
           onRevisionCommand?(command) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    // A short paragraph can include its break in the selection while the
    // visual caret still belongs to that paragraph for the next vertical step.
    private var readingColumn: (anchor: Int, end: Int, visual: Int, x: CGFloat)?

    // Paragraph spacing in the transcript occupies its own layout fragment.
    // Move between visible lines at the insertion point's horizontal position.
    private func adjacentReadingLine(_ offset: Int, anchor: Int, forward: Bool, scope: NSRange, text: NSString) -> Int {
        guard let layout = layoutManager else { return offset }
        var line = NSRange()
        let column = readingColumn.flatMap { $0.anchor == anchor && $0.end == offset ? $0 : nil }
        // Affinity on a nonempty NSTextView selection identifies its moving
        // end. Only a collapsed upstream caret belongs to the preceding row.
        let upstream = column == nil && anchor == offset && upstreamCaret == offset &&
            offset > scope.location && text.character(at: offset - 1) == 10 &&
            textStorage?.attribute(.texeedAnswerCodeBlock, at: offset - 1, effectiveRange: nil) != nil
        let visualOffset = column?.visual ?? (upstream ? offset - 1 : offset)
        let glyph = layout.glyphIndexForCharacter(at: min(visualOffset, scope.upperBound - 1))
        let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let x = column?.x ?? (row.minX + layout.location(forGlyphAt: glyph).x)
        while true {
            let next = forward ? line.upperBound : line.location - 1
            guard next >= 0, next < layout.numberOfGlyphs else { break }
            let index = layout.characterIndexForGlyph(at: next)
            guard NSLocationInRange(index, scope) else { break }
            let rect = layout.lineFragmentRect(forGlyphAt: next, effectiveRange: &line)
            let first = layout.characterIndexForGlyph(at: line.location)
            if text.character(at: first) == 10 {
                guard textStorage?.attribute(.texeedAnswerCodeBlock, at: first, effectiveRange: nil) != nil else { continue }
                // A blank source row is a caret stop. Keep the visual column
                // even when the active end has moved past its line break.
                let left = rect.minX + layout.location(forGlyphAt: line.location).x
                let end = forward && x > left ? first + 1 : first
                readingColumn = (anchor, end, first, x)
                return end
            }
            let visual = characterIndexForInsertion(at: NSPoint(x: x + textContainerOrigin.x, y: rect.midY + textContainerOrigin.y))
            var end = visual
            if forward, end < scope.upperBound, text.character(at: end) == 10,
               x > layout.lineFragmentUsedRect(forGlyphAt: next, effectiveRange: nil).maxX {
                end = readingStep(end, forward: true, word: false, scope: scope, text: text)
            }
            readingColumn = (anchor, end, visual, x)
            return end
        }
        return forward ? scope.upperBound : scope.location
    }

    // NSTextView represents every turn together. WPF owns a separate
    // RichTextBox for each question and answer, including its paragraph end.
    private func readingLineEdge(_ active: Int, anchor: Int, end: Bool, scope: NSRange, text: NSString) -> Int {
        guard let layout = layoutManager else { return active }
        // A selected line break or wrap boundary can share its index with
        // the beginning of the next row. Home acts on the row just selected.
        let prior = readingColumn.flatMap { $0.anchor == anchor && $0.end == active ? $0 : nil }
        let visual = prior?.visual ?? active
        let glyph = layout.glyphIndexForCharacter(at: min(visual, scope.upperBound - 1))
        var line = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let chars = NSIntersectionRange(scope, layout.characterRange(forGlyphRange: line, actualGlyphRange: nil))
        guard end else {
            readingColumn = nil
            return chars.location
        }
        var limit = chars.upperBound
        while limit > chars.location && text.character(at: limit - 1) == 10 { limit -= 1 }
        if let storage = textStorage, storage.attribute(.texeedAnswerCodeBlock, at: chars.location, effectiveRange: nil) != nil {
            if visual < active && active == chars.upperBound { return active }
            // WPF includes an internal LF only when starting at the visual left edge.
            if active == chars.location, limit < chars.upperBound, limit < scope.upperBound - 1,
               storage.attribute(.texeedAnswerCodeBlock, at: limit + 1, effectiveRange: nil) != nil {
                return limit + 1
            }
        }
        readingColumn = nil
        return limit
    }

    private func readingPageEdge(_ active: Int, end: Bool, scope: NSRange) -> Int {
        let boundary = end ? scope.upperBound : scope.location
        guard let layout = layoutManager else { return boundary }
        let source = layout.glyphIndexForCharacter(at: min(active, scope.upperBound - 1))
        let target = layout.glyphIndexForCharacter(at: end ? scope.upperBound - 1 : scope.location)
        var line = NSRange()
        let row = layout.lineFragmentRect(forGlyphAt: source, effectiveRange: &line)
        guard !NSLocationInRange(target, line) else { return boundary }
        let x = row.minX + layout.location(forGlyphAt: source).x
        let edge = layout.lineFragmentRect(forGlyphAt: target, effectiveRange: nil)
        return characterIndexForInsertion(at: NSPoint(x: x + textContainerOrigin.x, y: edge.midY + textContainerOrigin.y))
    }

    private func extendReadingSelection(_ code: UInt16, control: Bool) {
        let selected = selectedRange()
        guard let scope = readingSelectionScope?(selected.location), let text = textStorage?.mutableString,
              scope.length > 0, selected.upperBound <= scope.upperBound else { return }
        let reverse = selectionAffinity == .upstream
        let anchor = reverse ? selected.upperBound : selected.location
        let active = reverse ? selected.location : selected.upperBound
        let forward = code == 124 || code == 125
        let target: Int
        if code == 115 || code == 119 {
            if control {
                target = code == 115 ? scope.location : scope.upperBound
            } else {
                target = readingLineEdge(active, anchor: anchor, end: code == 119, scope: scope, text: text)
                // Shift+End preserves a reverse selection spanning multiple lines.
                if code == 119, target < anchor { return }
            }
        } else if code == 116 || code == 121 {
            target = readingPageEdge(active, end: code == 121, scope: scope)
        } else if code == 125 || code == 126 {
            target = control ? readingParagraphEdge(active, forward: forward, scope: scope, text: text)
                : adjacentReadingLine(active, anchor: anchor, forward: forward, scope: scope, text: text)
        } else {
            target = readingStep(active, forward: forward, word: control, scope: scope, text: text)
        }
        let end = min(scope.upperBound, max(scope.location, target))
        guard end != active else { return }
        if !control, code == 124 || code == 119, end > active, end < scope.upperBound,
           let storage = textStorage, storage.attribute(.texeedAnswerCodeBlock, at: end - 1, effectiveRange: nil) != nil,
           let layout = layoutManager {
            // Keep the trailing edge of an LF selection or soft wrap on its
            // original visual line for subsequent Home, End and vertical keys.
            let glyph = layout.glyphIndexForCharacter(at: end - 1)
            var line = NSRange()
            let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            if text.character(at: end - 1) == 10,
               let font = storage.attribute(.font, at: end - 1, effectiveRange: nil) as? NSFont {
                let x = row.minX + layout.location(forGlyphAt: glyph).x + font.pointSize / 2
                readingColumn = (anchor, end, end - 1, x)
            } else if line.upperBound == layout.glyphIndexForCharacter(at: end) {
                let x = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX
                readingColumn = (anchor, end, end - 1, x)
            }
        }
        setSelectedRange(NSRange(location: min(anchor, end), length: abs(end - anchor)),
                         affinity: end < anchor ? .upstream : .downstream, stillSelecting: false)
    }

    private func readingStep(_ offset: Int, forward: Bool, word: Bool, scope: NSRange, text: NSString) -> Int {
        let index = forward ? offset : offset - 1
        guard NSLocationInRange(index, scope) else { return offset }
        if let storage = textStorage, storage.attribute(.texeedFormulaGroup, at: index, effectiveRange: nil) != nil {
            let group = formula(at: index, in: storage).range
            return forward ? group.upperBound : group.location
        }
        if let storage = textStorage,
           storage.attribute(.texeedAnswerCodeBlock, at: index, effectiveRange: nil) != nil,
           (text.character(at: index) == 10 || word && text.character(at: index) == 32),
           let block = contextParagraph(at: index), index < block.upperBound {
            // LF inside a fence occupies a single character. Word navigation
            // joins consecutive breaks with the indentation on the next line.
            if !word { return forward ? index + 1 : index }
            let run = fenceWord(at: index, in: block, text: text)
            return forward ? run.upperBound : run.location
        }
        if text.character(at: index) == 10 {
            var end = index
            while NSLocationInRange(end, scope), text.character(at: end) == 10 { end += forward ? 1 : -1 }
            return forward ? end : end + 1
        }
        if word {
            return AIComposerWords.destination(in: text, from: offset, backward: !forward, includeCurrent: false)
        }
        let range = text.rangeOfComposedCharacterSequence(at: index)
        return forward ? range.upperBound : range.location
    }

    private func readingParagraphEdge(_ offset: Int, forward: Bool, scope: NSRange, text: NSString) -> Int {
        var end = offset
        if offset < scope.upperBound,
           textStorage?.attribute(.texeedAnswerCodeBlock, at: offset, effectiveRange: nil) != nil,
           let block = contextParagraph(at: offset) {
            if forward { end = block.upperBound }
            else if offset > block.location { return block.location }
        }
        if forward {
            while end < scope.upperBound && text.character(at: end) != 10 { end += 1 }
            while end < scope.upperBound && text.character(at: end) == 10 { end += 1 }
        } else {
            while end > scope.location && text.character(at: end - 1) == 10 { end -= 1 }
            if end > scope.location,
               textStorage?.attribute(.texeedAnswerCodeBlock, at: end - 1, effectiveRange: nil) != nil,
               let block = contextParagraph(at: end - 1) { return block.location }
            while end > scope.location && text.character(at: end - 1) != 10 { end -= 1 }
        }
        return end
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 48, !annotationMarking {
            let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if (modifiers.isEmpty || modifiers == .shift), tabReading?(modifiers == .shift) == true { return }
        }
        if TeXeedTextContextMenu.matchesKeyboardShortcut(event),
           contextMenuKey?() == true { return }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control,
           let command = event.charactersIgnoringModifiers, ["s", "z"].contains(command),
           onRevisionCommand?(command) == true { return }
        if event.modifierFlags.intersection([.control, .shift, .command, .option]) == .control,
           event.charactersIgnoringModifiers?.lowercased() == "c", selectedRange().length > 0 {
            copy(nil)
            return
        }
        if readingSelectionScope != nil,
           event.modifierFlags.intersection([.control, .shift, .command, .option]) == .control,
           event.charactersIgnoringModifiers?.lowercased() == "a" {
            selectAll(nil)
            return
        }
        if !annotationMarking, [36, 76].contains(event.keyCode), !event.isARepeat {
            let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if (modifiers.isEmpty || modifiers == .shift), onRevisionLockedInsert?(modifiers == .shift) == true { return }
        }
        if annotationMarking, event.keyCode == 53 { annotationCancelled?(); return }
        if event.keyCode == 53, event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           (delegate as? AIWorkspaceView)?.closeSentAttachmentPreview(at: selectedRange().location) == true { return }
        if !annotationMarking, [36, 76].contains(event.keyCode), !event.isARepeat {
            let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
            let index = selectedRange().location
            if (modifiers.isEmpty || modifiers == .control), let storage = textStorage, index < storage.length,
               let reference = storage.attribute(.link, at: index, effectiveRange: nil) as? String,
               (delegate as? AIWorkspaceView)?.activateEquation(reference, at: index, in: self, jump: modifiers == .control) == true { return }
        }
        if !annotationMarking, [36, 49, 76].contains(event.keyCode), !event.isARepeat,
           event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           (openPicture(at: selectedRange().location) || foldKey?() == true) { return }
        if !isEditable, !annotationMarking, [36, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty { return }
        // Read-only questions and answers own their caret. Only the outer viewport
        // responds to page commands when the user focuses the gutter.
        let flags = event.modifierFlags.intersection([.control, .shift, .command, .option])
        if flags != .shift || ![115,119,125,126].contains(event.keyCode) { readingColumn = nil }
        let arrow = (123...126).contains(event.keyCode) && flags.isDisjoint(with: [.command, .option])
        let extend = flags.contains(.shift) && flags.isDisjoint(with: [.command, .option]) &&
            (arrow || [115,119,116,121].contains(event.keyCode))
        if !isEditable, !annotationMarking, onVerticalNavigation != nil,
           (arrow || extend || flags.isEmpty && [115,119,116,121,49].contains(event.keyCode)
            || flags == .control && [115,119].contains(event.keyCode)
            || flags == .shift && event.keyCode == 49),
           (delegate as? AIWorkspaceView)?.isReadingText(selectedRange().location) == true {
            if extend && flags.contains(.control) && [116,121].contains(event.keyCode) { return }
            onVerticalNavigation?(false)
            if extend {
                extendReadingSelection(event.keyCode, control: flags.contains(.control))
            }
            if event.keyCode != 49 { (delegate as? AIWorkspaceView)?.revealReadingSelectionEnd() }
            onVerticalNavigation?(true)
            return
        }
        let page = [115, 116, 119, 121].contains(event.keyCode)
        let documentEdge = event.modifierFlags.contains(.command) && [125, 126].contains(event.keyCode)
        if page || documentEdge { onVerticalNavigation?(false) }
        super.keyDown(with: event)
        if page || documentEdge { onVerticalNavigation?(true) }
    }

    fileprivate func characterIndex(at localPoint: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let point = NSPoint(x: localPoint.x - origin.x, y: localPoint.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let bounds = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard bounds.contains(point) else { return nil }
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        return character < storage.length ? character : nil
    }

    func equationReference(at windowPoint: NSPoint) -> (key: String, index: Int)? {
        let point = convert(windowPoint, from: nil)
        guard visibleRect.contains(point), let index = characterIndex(at: point),
              let key = textStorage?.attribute(.link, at: index, effectiveRange: nil) as? String,
              AIWorkspaceView.isEquationPreviewLink(key) else { return nil }
        return (key, index)
    }

    func hasLink(at localPoint: NSPoint) -> Bool {
        guard let character = characterIndex(at: localPoint) else { return false }
        return textStorage?.attribute(.link, at: character, effectiveRange: nil) != nil
    }

    func pictureIndex(at localPoint: NSPoint) -> Int? {
        if let image = projectedPictureIndex(at: localPoint) { return image }
        if let status = pictureStatusPlacements.last(where: { $0.visible.contains(localPoint) }) {
            return status.range.location
        }
        guard let index = characterIndex(at: localPoint),
              let picture = textStorage?.attribute(.texeedReadingPicture, at: index, effectiveRange: nil) as? AIReadingPicture else { return nil }
        if picture.projectsFromBaseline,
           textStorage?.attribute(.attachment, at: index, effectiveRange: nil) is AIReadingPictureAttachment { return nil }
        return index
    }

    private func projectedPictureIndex(at point: NSPoint) -> Int? {
        for case let surface as AIReadingPictureSurface in subviews.reversed()
            where surface.frame.contains(point) && !surface.isHidden {
            if let offset = surface.sourceOffset { return offset }
        }
        return nil
    }

    fileprivate func openPicture(at index: Int, restoring source: NSView? = nil) -> Bool {
        guard let storage = textStorage, index < storage.length,
              let picture = storage.attribute(.texeedReadingPicture, at: index, effectiveRange: nil) as? AIReadingPicture,
              let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? AIReadingPictureAttachment,
              let image = attachment.image else { return false }
        AIImagePreview.present(image: image, alternative: picture.alternative, from: source ?? self,
                               dark: (delegate as? AIWorkspaceView)?.darkReadingTheme ?? true)
        return true
    }

    private func formulaIndex(at localPoint: NSPoint) -> Int? {
        guard let character = characterIndex(at: localPoint),
              textStorage?.attribute(.texeedFormulaSource, at: character, effectiveRange: nil) != nil else { return nil }
        return character
    }

    func formula(at localPoint: NSPoint) -> Int? { formulaIndex(at: localPoint) }

    func formulaRange(at localPoint: NSPoint) -> NSRange? {
        guard let character = formulaIndex(at: localPoint), let storage = textStorage else { return nil }
        return formula(at: character, in: storage).range
    }

    private func formula(at character: Int, in storage: NSTextStorage) -> (range: NSRange, display: Bool) {
        var extent = NSRange()
        if let group = storage.attribute(.texeedFormulaGroup, at: character, longestEffectiveRange: &extent,
                                         in: NSRange(location: 0, length: storage.length)) as? AIFormulaGroup {
            return (extent, group.specification.display)
        }
        return (NSRange(location: character, length: 1), false)
    }

    func contextFormula(at localPoint: NSPoint) -> (range: NSRange, display: Bool, isNumber: Bool)? {
        guard let character = characterIndex(at: localPoint), let storage = textStorage else { return nil }
        if storage.attribute(.texeedFormulaSource, at: character, effectiveRange: nil) != nil {
            let match = formula(at: character, in: storage)
            return (match.range, match.display, false)
        }
        guard let number = storage.attribute(.texeedDisplayFormulaNumber, at: character,
                                             effectiveRange: nil) as? AIFormulaGroup else { return nil }
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: character, length: 0))
        var result: NSRange?
        storage.enumerateAttribute(.texeedFormulaGroup, in: paragraph) { value, range, stop in
            guard (value as? AIFormulaGroup) === number else { return }
            if result != nil {
                result = nil
                stop.pointee = true
            } else {
                result = range
            }
        }
        return result.map { ($0, true, true) }
    }

    func isDisplayFormula(at offset: Int) -> Bool {
        guard let storage = textStorage, offset >= 0, offset < storage.length else { return false }
        return (storage.attribute(.texeedFormulaGroup, at: offset, effectiveRange: nil) as? AIFormulaGroup)?.specification.display == true
    }

    private func atomicSelection(_ range: NSRange) -> NSRange {
        guard range.length > 0, let storage = textStorage, range.location != NSNotFound,
              NSMaxRange(range) <= storage.length else { return range }
        let whole = NSRange(location: 0, length: storage.length)
        var result = range
        for endpoint in [range.location, NSMaxRange(range) - 1] {
            var extent = NSRange()
            if storage.attribute(.texeedFormulaGroup, at: endpoint, longestEffectiveRange: &extent, in: whole) is AIFormulaGroup {
                result = NSUnionRange(result, extent)
            }
        }
        return result
    }

    // AppKit normalizes the affinity of a collapsed hard break. Remember
    // the requested side until the next selection replaces the caret.
    private var upstreamCaret: Int?

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: flag)
        upstreamCaret = charRange.length == 0 && affinity == .upstream ? charRange.location : nil
    }

    override func setSelectedRange(_ charRange: NSRange) {
        let previous = selectedRange()
        super.setSelectedRange(atomicSelection(charRange))
        upstreamCaret = nil
        invalidateDisplaySelection(from: previous)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        let previous = selectedRange()
        super.setSelectedRanges(ranges.map { NSValue(range: atomicSelection($0.rangeValue)) },
                                affinity: affinity, stillSelecting: flag)
        let caret = ranges.first?.rangeValue
        upstreamCaret = caret?.length == 0 && affinity == .upstream ? caret?.location : nil
        invalidateDisplaySelection(from: previous)
    }

    private func invalidateDisplaySelection(from previous: NSRange) {
        let current = selectedRange()
        guard previous != current, previous.length > 0 || current.length > 0,
              let storage = textStorage, let container = textContainer,
              let chrome = layoutManager as? AIReadingLinkChrome else { return }
        let origin = textContainerOrigin
        let visible = chrome.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y),
                                       in: container)
        guard visible.length > 0 else { return }
        let laidOut = chrome.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        for range in [previous, current] {
            let inspect = NSIntersectionRange(range, laidOut)
            guard inspect.length > 0, NSMaxRange(inspect) <= storage.length else { continue }
            storage.enumerateAttribute(.attachment, in: inspect) { item, effective, _ in
                guard item is AIReadingDisplayFormulaAttachment,
                      NSLocationInRange(effective.location, current) != NSLocationInRange(effective.location, previous),
                      let rect = chrome.displaySelectionRect(at: effective.location, in: self) else { return }
                setNeedsDisplay(rect)
            }
        }
    }

    // Track the insertion point, including the trailing half of the glyph.
    // AppKit's word segmentation otherwise depends on the system dictionary.
    private struct ReadingSweep {
        let start: Int
        let scope: NSRange
        let count: Int
        var previous: Int
        var partial: NSRange?
        var formulaCaret: Int?
        var backward = false
    }
    private var readingSweep: ReadingSweep?

    private func fenceWord(at index: Int, in block: NSRange, text: NSString) -> NSRange {
        guard block.length > 0 else { return block }
        let hit = min(index, block.upperBound - 1)
        var start = max(block.location, AIComposerWords.destination(in: text, from: hit, backward: true, includeCurrent: true))
        var end = min(block.upperBound, AIComposerWords.destination(in: text, from: hit, backward: false, includeCurrent: false))
        // An empty line and the indentation following it form one whitespace run.
        if text.character(at: start) == 10 {
            while start > block.location && text.character(at: start - 1) == 10 { start -= 1 }
            while end < block.upperBound && (text.character(at: end) == 10 || text.character(at: end) == 32) { end += 1 }
        }
        // For an unbroken token ending at LF, WPF selects through the fence
        // when that break falls outside its 64 UTF-16 unit lookahead.
        if end - hit > 64, end < block.upperBound, text.character(at: end) == 10 { end = block.upperBound }
        return NSRange(location: start, length: end - start)
    }

    private func readingWord(at index: Int, scope: NSRange, text: NSString) -> NSRange {
        var hit = min(scope.upperBound - 1, max(scope.location, index))
        if readingSweep?.count == 2,
           textStorage?.attribute(.texeedAnswerCodeBlock, at: hit, effectiveRange: nil) != nil,
           let block = contextParagraph(at: hit) {
            return fenceWord(at: hit, in: NSIntersectionRange(scope, block), text: text)
        }
        if hit > scope.location, text.character(at: hit) == 10 { hit -= 1 }
        let start = AIComposerWords.destination(in: text, from: hit, backward: true, includeCurrent: true)
        let end = AIComposerWords.destination(in: text, from: hit, backward: false, includeCurrent: false)
        var word = NSIntersectionRange(scope, NSRange(location: start, length: end - start))
        // The narrow pads around inline code are selectable runs. A regular
        // space after a pad belongs to the pad, never to the code token.
        if let storage = textStorage {
            var pos = word.upperBound
            while pos > word.location {
                pos -= 1
                let ch = text.character(at: pos)
                if ch == 0x2002, storage.attribute(.texeedAnswerCodePadding, at: pos, effectiveRange: nil) != nil {
                    if pos <= hit { return NSRange(location: pos, length: word.upperBound - pos) }
                    word.length = pos - word.location
                } else if ch != 32 && ch != 9 { break }
            }
        }
        return word
    }

    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        guard var sweep = readingSweep, let text = textStorage?.mutableString,
              sweep.scope.upperBound <= text.length, proposed.location != NSNotFound else {
            return super.selectionRange(forProposedRange: proposed, granularity: granularity)
        }
        if sweep.count == 3 {
            // A fenced block is a single WPF paragraph, including its internal newlines.
            let paragraph = contextParagraph(at: sweep.start) ?? NSRange(location: sweep.start, length: 0)
            return NSIntersectionRange(sweep.scope, paragraph)
        }
        if proposed.length == 0 {
            if sweep.count == 1 { return proposed }
            if let caret = sweep.formulaCaret { return NSRange(location: caret, length: 0) }
        }
        guard proposed.location >= sweep.scope.location, proposed.upperBound <= sweep.scope.upperBound else {
            return NSIntersectionRange(proposed, sweep.scope)
        }
        let first = readingWord(at: sweep.start, scope: sweep.scope, text: text)
        if proposed.length == 0 { return first }
        let backward = proposed.location < (sweep.count == 2 ? first.location : sweep.start)
        let end = backward ? proposed.location : proposed.upperBound
        sweep.backward = backward
        defer { readingSweep = sweep }
        let last = readingWord(at: end, scope: sweep.scope, text: text)
        if sweep.count == 2 { return NSUnionRange(first, last) }

        // A sweep inside one word remains character-precise. Crossing a word
        // boundary selects whole words until the pointer retreats in a word.
        let previous = sweep.previous
        sweep.previous = end
        if end >= first.location && end <= first.upperBound {
            return NSRange(location: min(end, sweep.start), length: abs(end - sweep.start))
        }
        if backward ? end > previous : end < previous { sweep.partial = last }
        // Crossing the gap before entering a word can put the pointer on
        // the next row already. A leftward sweep there trims the word.
        if !backward, previous > sweep.start, previous < end, end < sweep.scope.upperBound,
           text.character(at: previous - 1) == 10, let layout = layoutManager {
            let origin = layout.glyphIndexForCharacter(at: sweep.start)
            let hit = layout.glyphIndexForCharacter(at: end)
            if layout.location(forGlyphAt: hit).x < layout.location(forGlyphAt: origin).x {
                sweep.partial = last
            }
        }
        let exact = end == last.location || sweep.partial == last
        let start = backward ? (sweep.start == first.location ? sweep.start : first.upperBound) : first.location
        let finish = exact ? end : (backward ? last.location : last.upperBound)
        return NSRange(location: min(start, finish), length: abs(finish - start))
    }

    override func mouseDown(with event: NSEvent) {
        readingColumn = nil
        onReadingPointerPress?()
        pendingPointerMenu = nil
        releaseHeading = nil
        if contextMenu != nil, event.modifierFlags.intersection([.control, .shift, .command, .option]) == .control {
            preparePointerContextMenu(event)
            return
        }
        if !annotationMarking, foldClick?(event) == true { return }
        let point = convert(event.locationInWindow, from: nil)
        equationPress = nil
        if event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           let button = inlineButton(at: point, character: characterIndex(at: point)),
           (delegate as? AIWorkspaceView)?.pressTurnLink(button.id) == true {
            inlinePointerPress = button
            inlineHover = button
            refreshInlineButtonSurfaces()
            return
        }
        if !annotationMarking, event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           let link = equationReference(at: event.locationInWindow), let workspace = delegate as? AIWorkspaceView {
            if event.clickCount == 2, workspace.previewsEquation(link.key, in: self) {
                _ = workspace.activateEquation(link.key, at: link.index, in: self, jump: true)
            } else {
                window?.makeFirstResponder(self)
                equationPress = (link.key, link.index, event.locationInWindow)
            }
            return
        }
        if event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           let release = pressHeading?(point) {
            releaseHeading = release
            return
        }
        let picture = pictureIndex(at: point)
        if annotationMarking, let picture {
            setSelectedRange(NSRange(location: picture, length: 1))
            annotationSelected?()
            return
        }
        if annotationMarking, let atom = formulaRange(at: convert(event.locationInWindow, from: nil)) {
            setSelectedRange(atom)
            annotationSelected?()
            return
        }
        if visibleRect.contains(point) { _ = window?.makeFirstResponder(self) }
        if enclosingScrollView is AIReadingTable, event.clickCount == 1,
           event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
           let hit = characterIndex(at: point), NSLocationInRange(hit, selectedRange()),
           textStorage?.attribute(.texeedTableBoundary, at: hit, effectiveRange: nil) == nil {
            // Begin a fresh sweep before NSTextView can start a text drag.
            let insertion = characterIndexForInsertion(at: point)
            setSelectedRange(NSRange(location: insertion, length: 0))
        }
        // AppKit can report upstream affinity for both drag directions.
        // Capture the fixed end before tracking can move the document.
        let anchor = onVerticalNavigation != nil && !annotationMarking && event.clickCount == 1 &&
            !event.modifierFlags.contains(.shift) ? characterIndexForInsertion(at: point) : nil
        if onVerticalNavigation != nil, !annotationMarking, (1...3).contains(event.clickCount),
           event.modifierFlags.intersection([.shift,.control,.command,.option]).isEmpty,
           let hit = characterIndex(at: point), let scope = readingSelectionScope?(hit), scope.length > 0 {
            var start = characterIndexForInsertion(at: point)
            var formulaCaret: Int?
            if event.clickCount == 2, let storage = textStorage,
               let group = storage.attribute(.texeedFormulaGroup, at: hit, effectiveRange: nil) as? AIFormulaGroup,
               !group.specification.display, let layout = layoutManager, let container = textContainer {
                let range = formula(at: hit, in: storage).range
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
                if point.x - textContainerOrigin.x <= box.midX {
                    start = range.location
                    formulaCaret = start
                } else {
                    start = range.upperBound
                }
            }
            readingSweep = ReadingSweep(start: start, scope: scope, count: event.clickCount,
                                        previous: start, formulaCaret: formulaCaret)
        }
        super.mouseDown(with: event)
        let sweep = readingSweep
        readingSweep = nil
        if let window = window as? TeXeedWindow, window.readingDragOwnsRelease {
            window.finishReadingDragTracking()
            return
        }
        if window?.firstResponder is AIReadingInlineFocus { return }
        if !annotationMarking, let picture, event.clickCount == 1, selectedRange().length == 0,
           event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty {
            setSelectedRange(NSRange(location: picture, length: 0))
            if openPicture(at: picture) { return }
        }
        let selected = selectedRange()
        if selected.length > 0 {
            let selection = atomicSelection(selected)
            if let sweep {
                let direction: NSSelectionAffinity = sweep.backward ? .upstream : .downstream
                if selection != selected || selectionAffinity != direction {
                    setSelectedRange(selection, affinity: direction, stillSelecting: false)
                }
            } else if let anchor, anchor == selected.location || anchor == NSMaxRange(selected) {
                let direction: NSSelectionAffinity = anchor == selected.location ? .downstream : .upstream
                if selection != selected || selectionAffinity != direction {
                    setSelectedRange(selection, affinity: direction, stillSelecting: false)
                }
            } else if selection != selected { setSelectedRange(selection) }
            if annotationMarking { annotationSelected?() }
        }
    }

    func formattedSelectionForClipboard() -> String? {
        formattedTextForClipboard(in: selectedRange())
    }

    private func formattedTextForClipboard(in range: NSRange, includingLiteral: Bool = false) -> String? {
        guard let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        let selection = atomicSelection(range)
        let source = storage.attributedSubstring(from: selection)
        var output = AIReadingClipboard()
        var customized = false
        var included: Set<ObjectIdentifier> = []
        var copiedReferences: Set<String> = []
        let characters = source.string as NSString
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { values, range, _ in
            if let table = values[.texeedEmbeddedTable] as? AIReadingTextView {
                customized = true
                let all = NSRange(location: 0, length: table.textStorage?.length ?? 0)
                if let contents = table.formattedTextForClipboard(in: all) { output.appendText(contents) }
            } else if values[.texeedTableBoundary] != nil {
                customized = true
                output.endParagraph()
            } else if let control = values[.texeedTableControlSource] as? String {
                customized = true
                output.appendText(control)
            } else if values[.texeedBranchMarker] != nil || values[.texeedFoldSpacer] != nil ||
                        values[.texeedAnswerCodePadding] != nil || values[.texeedQuoteBreak] != nil ||
                        values[.texeedAnswerListBreak] != nil || values[.texeedReadingThematicRule] != nil ||
                        values[.texeedReadingStructuralSeparator] != nil {
                customized = true
            } else if let copy = values[.texeedReferenceCopy] as? String, let link = values[.link] as? String,
                      values[.texeedSentCitation] == nil || coversSentCitation(selection, at: selection.location + range.location, in: storage) {
                customized = true
                if copiedReferences.insert(link).inserted { output.appendText(copy) }
            } else if let picture = values[.texeedPictureText] as? String {
                customized = true
                output.appendText(picture)
            } else if let formula = values[.texeedFormulaGroup] as? AIFormulaGroup {
                customized = true
                if included.insert(ObjectIdentifier(formula)).inserted {
                    if let tex = formula.clipboardTeX { output.appendMath(tex, display: formula.specification.display) }
                    else { output.appendText(formula.source) }
                }
            } else if let formula = values[.texeedFormulaSource] as? String {
                customized = true
                output.appendText(formula)
            } else {
                if values[.texeedAnswerCodeBlock] != nil || values[.texeedAnswerQuotes] != nil { customized = true }
                output.appendText(characters.substring(with: range))
            }
        }
        if let columns = storage.attribute(.texeedAnswerColumnParagraph, at: selection.location, effectiveRange: nil) as? AIReadingColumns,
           storage.attribute(.texeedAnswerColumnParagraph, at: NSMaxRange(selection) - 1, effectiveRange: nil) as? AIReadingColumns === columns {
            var extent = NSRange()
            _ = storage.attribute(.texeedAnswerColumnParagraph, at: selection.location, longestEffectiveRange: &extent,
                                  in: NSRange(location: 0, length: storage.length))
            let characters = storage.string as NSString
            var end = NSMaxRange(extent)
            while end > extent.location, [10, 13].contains(characters.character(at: end - 1)) { end -= 1 }
            if selection.location == extent.location, NSMaxRange(selection) >= end {
                output.endParagraph()
                customized = true
            }
        }
        // A paragraph break at the start of a selection carries no text.
        // Internal LF characters (including empty code lines) remain literal.
        if output.text.first == "\n", selection.location + 1 < storage.length, characters.character(at: 0) == 10 {
            var gap = NSRange()
            if storage.attribute(.texeedReadingStructuralSeparator, at: selection.location + 1,
                                 longestEffectiveRange: &gap, in: NSRange(location: 0, length: storage.length)) != nil,
               storage.attribute(.texeedAnswerCodeBlock, at: selection.location, effectiveRange: nil) != nil ||
               (gap.upperBound < storage.length && storage.attribute(.texeedAnswerCodeBlock, at: gap.upperBound, effectiveRange: nil) != nil) {
                return String(output.text.dropFirst())
            }
        }
        return customized || includingLiteral ? output.text : nil
    }

    private func coversSentCitation(_ selection: NSRange, at offset: Int, in storage: NSTextStorage) -> Bool {
        var scope = NSRange()
        _ = storage.attribute(.texeedSentCitation, at: offset, longestEffectiveRange: &scope,
                              in: NSRange(location: 0, length: storage.length))
        return selection.location <= scope.location && NSMaxRange(selection) >= NSMaxRange(scope)
    }

    func contextParagraph(at offset: Int) -> NSRange? {
        let content = string as NSString
        guard content.length > 0, offset <= content.length else { return nil }
        let position = min(offset, content.length - 1)
        if let storage = textStorage, storage.attribute(.texeedAnswerCodeBlock, at: position, effectiveRange: nil) != nil {
            var block = NSRange()
            _ = storage.attribute(.texeedAnswerCodeBlock, at: position, longestEffectiveRange: &block,
                                  in: NSRange(location: 0, length: storage.length))
            // The fence's final line separator belongs to the document, not the copied block.
            let close = NSMaxRange(block)
            if block.length > 0, content.character(at: close - 1) == 10 {
                block.length -= 1
                if block.length > 0, content.character(at: close - 2) == 13 { block.length -= 1 }
            }
            return block.length > 0 ? block : nil
        }
        var start = 0
        var end = 0
        content.getParagraphStart(&start, end: nil, contentsEnd: &end,
                                  for: NSRange(location: position, length: 0))
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    @objc func copyContextRange(_ item: NSMenuItem) {
        guard let range = (item.representedObject as? NSValue)?.rangeValue,
              let text = formattedTextForClipboard(in: range, includingLiteral: true) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func selectContextRange(_ item: NSMenuItem) {
        if let range = (item.representedObject as? NSValue)?.rangeValue {
            window?.makeFirstResponder(self)
            setSelectedRange(range)
        }
    }

    override func selectAll(_ sender: Any?) {
        guard let readingSelectionScope else { super.selectAll(sender); return }
        guard let scope = readingSelectionScope(selectedRange().location), scope != selectedRange() else { return }
        // Each MarkdownView owns its selection. Selecting it does not scroll
        // until a navigation key asks to reveal its active end.
        setSelectedRange(scope, affinity: .downstream, stillSelecting: false)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard types.contains(.string),
              let output = formattedTextForClipboard(in: selectedRange(), includingLiteral: true) else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(output, forType: .string)
    }

    override func copy(_ sender: Any?) {
        _ = writeSelection(to: .general, types: writablePasteboardTypes)
    }

}

@MainActor private final class AIComposerFocusPanel: NSView, TeXeedFocusBoundary {
    var onFocus: ((Bool) -> Void)?

    func keyboardFocusWithinChanged(_ focused: Bool) { onFocus?(focused) }
}

@MainActor final class AIComposer: CurrencyTextView, TeXeedPointerContextMenu {
    override func resetCursorRects() {
        guard let viewport = enclosingScrollView as? AIComposerViewport else { super.resetCursorRects(); return }
        let text = convert(viewport.textHitArea, from: viewport).intersection(visibleRect)
        if !text.isEmpty { addCursorRect(text, cursor: .iBeam) }
    }

    static let attachmentDropTypes: [NSPasteboard.PasteboardType] = [.texeedProjectFile, .fileURL, .png, .tiff]
    var submit: (() -> Void)?
    var addAttachments: (([AIAttachmentInput]) -> Void)?
    var attachmentProject: ExplorerPreferences?
    var mentionKey: ((NSEvent) -> Bool)?
    var endMentions: (() -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    private let draftUndo = UndoManager()

    override var undoManager: UndoManager? { draftUndo }

    override func mouseDown(with event: NSEvent) {
        draftExtension = nil
        super.mouseDown(with: event)
    }

    func resetDraftUndo() {
        draftExtension = nil
        breakUndoCoalescing()
        draftUndo.removeAllActions()
    }

    func replaceDraftPrefix(in range: NSRange, with prefix: String) {
        let prior = selectedRange()
        breakUndoCoalescing()
        draftUndo.beginUndoGrouping()
        // NSTextView otherwise restores the replaced range at the beginning,
        // not the caret the user had before invoking the menu.
        draftUndo.registerUndo(withTarget: self) { editor in
            editor.setSelectedRange(prior)
            editor.scrollRangeToVisible(prior)
        }
        insertLiteral(prefix, replacementRange: range)
        breakUndoCoalescing()
        draftUndo.endUndoGrouping()
    }

    @objc private func undo(_ sender: Any?) {
        if isEditable, draftUndo.canUndo { draftUndo.undo() }
    }

    @objc private func redo(_ sender: Any?) {
        if isEditable, draftUndo.canRedo { draftUndo.redo() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { TeXeedTextContextMenu.atPointer(event.locationInWindow, in: self) }

    var ownsPointerContextMenu: Bool { delegate is AIWorkspaceView }

    func preparePointerContextMenu(_ event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    func presentPointerContextMenu(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point),
              TeXeedTextContextMenu.prepareSelection(at: event.locationInWindow, in: self)
        else { return }
        _ = showEditMenu(at: point, fromPointer: true)
    }

    private func showEditMenu(at point: NSPoint, fromPointer: Bool = false) -> Bool {
        guard let workspace = delegate as? AIWorkspaceView else { return false }
        let menu = TeXeedTextContextMenu.editing(self, menu: AIReadingCommandMenu(.composer), showsAccessKeys: true)
        return workspace.showReadingMenu(menu, at: point, in: self, fromPointer: fromPointer)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) { return isEditable && draftUndo.canUndo }
        if item.action == #selector(redo(_:)) { return isEditable && draftUndo.canRedo }
        if item.action == #selector(paste(_:)), isEditable,
           NSPasteboard.general.availableType(from: [.fileURL, .png, .tiff]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if TeXeedTextContextMenu.matchesKeyboardShortcut(event),
           !hasMarkedText(), let window {
            let caret = firstRect(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualRange: nil)
            let point = convert(window.convertPoint(fromScreen: NSPoint(x: caret.minX, y: caret.minY)), from: nil)
            if showEditMenu(at: point) { return }
        }
        if !hasMarkedText(), mentionKey?(event) == true { return }
        if handleDraftNavigation(event) || handleSendShortcut(event) { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepts = super.becomeFirstResponder()
        if accepts { onFocusChanged?(true) }
        return accepts
    }

    override func resignFirstResponder() -> Bool {
        endMentions?()
        let resigns = super.resignFirstResponder()
        if resigns { onFocusChanged?(false) }
        return resigns
    }

    override func paste(_ sender: Any?) {
        if !acceptPastedAttachments(NSPasteboard.general) { super.paste(sender) }
    }

    func acceptPastedAttachments(_ board: NSPasteboard) -> Bool {
        let items = Self.inputs(from: board)
        guard !items.isEmpty else { return false }
        addAttachments?(items)
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        attachmentDropOperation(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        attachmentDropOperation(sender) ?? super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptAttachmentDrop(sender.draggingPasteboard, modifiers: NSEvent.modifierFlags) || super.performDragOperation(sender)
    }

    private func attachmentDropOperation(_ sender: NSDraggingInfo) -> NSDragOperation? {
        guard sender.draggingPasteboard.availableType(from: Self.attachmentDropTypes) != nil else { return nil }
        let operations = sender.draggingSourceOperationMask
        if operations.contains(.copy) { return .copy }
        return operations.intersection(.link)
    }

    func acceptAttachmentDrop(_ board: NSPasteboard, modifiers: NSEvent.ModifierFlags) -> Bool {
        let project = modifiers.contains(.shift) ? attachmentProject : nil
        let items = Self.inputs(from: board, project: project, includesProjectDrag: true)
        guard !items.isEmpty else { return false }
        addAttachments?(items)
        return true
    }

    private static func inputs(from board: NSPasteboard, project: ExplorerPreferences? = nil,
                               includesProjectDrag: Bool = false) -> [AIAttachmentInput] {
        let paths: [URL]
        if includesProjectDrag, let path = board.string(forType: .texeedProjectFile), !path.isEmpty {
            paths = [URL(fileURLWithPath: path)]
        } else {
            paths = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }
        if !paths.isEmpty {
            return paths.map { url in
                let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                let reference = folder || project?.readableFile(url) != nil
                return .init(kind: reference ? "reference" : "upload", path: url.path)
            }
        }
        if let png = aiPNG(from: board) { return [.init(kind: "image", mimeType: "image/png", base64: png.base64EncodedString())] }
        return []
    }

    // AppKit's line affinity describes a soft wrap, not the fixed end of a selection.
    private var draftExtension: (range: NSRange, anchor: Int)?

    private func moveByWord(backward: Bool, extending: Bool, deleting: Bool, anchor: Int?) {
        guard let text = textStorage?.mutableString else { return }
        let selection = selectedRange()
        let fixed = anchor ?? (backward ? NSMaxRange(selection) : selection.location)
        let active = extending ? (fixed == selection.location ? NSMaxRange(selection) : selection.location)
                               : (backward ? selection.location : NSMaxRange(selection))
        let target = deleting && selection.length > 0 ? active :
            AIComposerWords.destination(in: text, from: active, backward: backward,
                                        includeCurrent: !extending && selection.length > 0)
        if deleting {
            guard isEditable else { return }
            let range = selection.length > 0 ? selection :
                NSRange(location: min(active, target), length: abs(active - target))
            guard range.length > 0 else { return }
            // Each word deletion is one undo step, even during key repeat.
            breakUndoCoalescing()
            let separate = draftUndo.groupsByEvent && draftUndo.groupingLevel <= 1
            if separate {
                if draftUndo.groupingLevel == 1 { draftUndo.endUndoGrouping() }
                draftUndo.groupsByEvent = false
                draftUndo.beginUndoGrouping()
            }
            insertText("", replacementRange: range)
            breakUndoCoalescing()
            if separate {
                draftUndo.endUndoGrouping()
                draftUndo.groupsByEvent = true
            }
        } else {
            let range = extending ? NSRange(location: min(fixed, target), length: abs(fixed - target))
                                  : NSRange(location: target, length: 0)
            let viewport = enclosingScrollView as? AIComposerViewport
            let bounds = viewport?.contentView.bounds
            setSelectedRange(range, affinity: target < fixed ? .upstream : .downstream, stillSelecting: false)
            if extending { draftExtension = (range, fixed) }
            if let viewport, let bounds { viewport.revealDraftWord(at: target, previous: bounds) }
            else { scrollRangeToVisible(NSRange(location: target, length: 0)) }
        }
    }

    private func handleDraftNavigation(_ event: NSEvent) -> Bool {
        let previous = draftExtension
        draftExtension = nil
        guard window?.firstResponder === self, !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        if flags == .control {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": selectAll(nil); return true
            case "z": undo(nil); return true
            case "y": redo(nil); return true
            default: break
            }
        }
        if flags == .control || flags == [.control, .shift] {
            let code = event.keyCode
            let delete = flags == .control && (code == 51 || code == 117)
            if delete || code == 123 || code == 124 {
                moveByWord(backward: code == 51 || code == 123, extending: flags.contains(.shift),
                           deleting: delete, anchor: previous?.range == selectedRange() ? previous?.anchor : nil)
                return true
            }
        }
        // In the Windows composer Control+Up/Down navigate the entire draft,
        // including hard breaks. Share the Home/End selection and scroll rules.
        var code = event.keyCode
        if flags.contains(.control) {
            if code == 126 { code = 115 }
            else if code == 125 { code = 119 }
        }
        switch code {
        case 115, 116, 119, 121, 123...126: break
        default: return false
        }
        guard flags.isDisjoint(with: [.command, .option]),
              let viewport = enclosingScrollView as? AIComposerViewport else { return false }
        let extend = flags.contains(.shift)
        let bounds = viewport.contentView.bounds
        let prior = selectedRange()
        let anchor = previous?.range == prior ? previous?.anchor : nil
        if extend, (123...126).contains(code) {
            let backward = code == 123 || code == 126
            super.keyDown(with: event)
            let range = selectedRange()
            let fixed = anchor ?? (backward ? NSMaxRange(prior) : prior.location)
            if range.location == fixed || NSMaxRange(range) == fixed {
                draftExtension = (range, fixed)
            }
            return true
        }
        if !flags.contains(.control), code == 116 || code == 121 {
            // AppKit's unmodified page keys normally leave the insertion point behind.
            let up = code == 116
            if up {
                if extend { pageUpAndModifySelection(nil) } else { pageUp(nil) }
            } else {
                if extend { pageDownAndModifySelection(nil) } else { pageDown(nil) }
            }
            let range = selectedRange()
            let fixed = anchor ?? (up ? NSMaxRange(prior) : prior.location)
            if extend { draftExtension = (range, fixed) }
            let caret = extend && range.location == fixed ? NSMaxRange(range) : range.location
            viewport.revealDraftPage(up: up, previous: bounds, caret: caret)
            return true
        }
        if code == 124, flags.isEmpty, prior.length > 0, NSMaxRange(prior) == string.utf16.count {
            moveRight(nil)
            if selectedRange().location == NSMaxRange(prior) { viewport.revealDraftEnd() }
            return true
        }
        guard code == 115 || code == 119 else { return false }
        if extend, let anchor, prior.length > 0 {
            if flags.contains(.control) {
                setSelectedRange(NSRange(location: anchor, length: 0))
            } else {
                // Extend from the moving end's displayed line. A backward selection
                // spanning lines stays put on Shift+End, as in the Windows TextBox.
                let active = prior.location == anchor ? NSMaxRange(prior) : prior.location
                let start = code == 115
                if !start, active < anchor, let layout = layoutManager {
                    var glyphs = NSRange()
                    _ = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: active), effectiveRange: &glyphs)
                    let line = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    if anchor > NSMaxRange(line) {
                        draftExtension = previous
                        return true
                    }
                }
                setSelectedRange(NSRange(location: active, length: 0), affinity: selectionAffinity, stillSelecting: false)
                if start { moveToBeginningOfLine(nil) } else { moveToEndOfLine(nil) }
                let boundary = selectedRange().location
                let target = !start && boundary < anchor ? active : boundary
                let range = NSRange(location: min(target, anchor), length: abs(target - anchor))
                setSelectedRange(range, affinity: target <= anchor ? .downstream : .upstream, stillSelecting: false)
                draftExtension = (range, anchor)
                return true
            }
        }
        // Line navigation follows the displayed fragments, including soft wraps.
        switch (code == 115, flags.contains(.control)) {
        case (true, false):
            if extend { moveToBeginningOfLineAndModifySelection(nil) } else { moveToBeginningOfLine(nil) }
        case (false, false):
            if extend { moveToEndOfLineAndModifySelection(nil) } else { moveToEndOfLine(nil) }
        case (true, true):
            if extend { moveToBeginningOfDocumentAndModifySelection(nil) } else { moveToBeginningOfDocument(nil) }
        case (false, true):
            if extend { moveToEndOfDocumentAndModifySelection(nil) } else { moveToEndOfDocument(nil) }
        }
        if extend { draftExtension = (selectedRange(), anchor ?? prior.location) }
        if flags.contains(.control), !extend || code == 115 {
            viewport.revealDraftBoundary(start: code == 115, previousY: bounds.minY)
        }
        return true
    }

    private func handleSendShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control, .command, .shift, .option])
        guard event.keyCode == 36 || event.keyCode == 76, flags == .command || flags == .control,
              window?.firstResponder === self, !hasMarkedText() else { return false }
        if !event.isARepeat { submit?() }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleSendShortcut(event) || super.performKeyEquivalent(with: event)
    }
}


@MainActor func aiPNG(from board: NSPasteboard) -> Data? {
    if let data = board.data(forType: .png) { return data }
    if let data = board.data(forType: .tiff),
       let bitmap = NSBitmapImageRep(data: data) { return bitmap.representation(using: .png, properties: [:]) }
    return nil
}

@MainActor private final class AnswerNote: NSView {
    var edit: (() -> Void)?
    var toggle: ((Bool) -> Void)?
    override var isFlipped: Bool { true }

    struct Display {
        let more: Bool
        let full: Bool
        let value: NSAttributedString
        let size: NSSize

        init(comment: String, width: CGFloat, dark: Bool, full: Bool) {
            self.full = full
            let prefix = comment.prefix(150)
            more = prefix.endIndex != comment.endIndex
            let text = more && !full ? String(prefix) + "…" : comment
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byCharWrapping
            paragraph.minimumLineHeight = 22
            value = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 15), .paragraphStyle: paragraph,
                .foregroundColor: dark ? NSColor.white : NSColor.black
            ])
            let height = ceil(value.boundingRect(with: NSSize(width: width - 24, height: .greatestFiniteMagnitude),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
            size = NSSize(width: width, height: height + 38)
        }
    }

    init(number: Int, display: Display, dark: Bool) {
        let width = display.size.width
        let height = display.size.height - 38
        let value = display.value
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height + 38))
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = NSColor(srgbRed: dark ? 0.30 : 1, green: dark ? 0.25 : 0.95, blue: dark ? 0.17 : 0.80, alpha: 1).cgColor
        let label = NSTextField(labelWithString: "批注 \(number)")
        label.font = .systemFont(ofSize: 12)
        label.textColor = Palette(dark: dark).chatHeading
        label.frame = NSRect(x: 8, y: 5, width: max(0, width - 96), height: 18)
        addSubview(label)
        func control(_ title: String, x: CGFloat, action: @escaping () -> Void) {
            let button = ActionButton(title, fire: action)
            button.frame = NSRect(x: x, y: 2, width: 40, height: 22)
            button.contentTintColor = label.textColor
            button.font = label.font
            addSubview(button)
        }
        control("收起", x: width - 44) { [weak self] in self?.toggle?(false) }
        if display.more { control(display.full ? "缩短" : "展开", x: width - 85) { [weak self] in self?.toggle?(true) } }
        let body = ActionButton("") { [weak self] in self?.edit?() }
        body.setAccessibilityIdentifier("TeXeed.AI.NoteBody")
        body.frame = NSRect(x: 8, y: 25, width: width - 16, height: height + 6)
        body.alignment = .left
        body.cell?.wraps = true
        body.attributedTitle = value
        body.setAccessibilityLabel("编辑批注 \(number) · \(value.string)")
        addSubview(body)
    }

    required init?(coder: NSCoder) { nil }
}
