import AppKit

enum ProjectFileRenameConflict: Error {
    case assistantWorking
}

@MainActor final class AIWorkspaceController {
    func followSource(_ path: String?) { view.followSource(path) }
    private let view: AIWorkspaceView
    private weak var window: NSWindow?
    private var root: String?
    private var directoryIdentity: String?
    private var notebook: AINotebook?
    private var selectedID: String?
    private var draftTask: Task<Void, Never>?
    private var practiceDelay: Task<Void, Never>?
    private var practiceWrites: Task<AINotebook?, Error>?
    private var practiceWriteGeneration = 0
    private var pendingPractice: [PracticeKey: AIPracticeEdit] = [:]
    private var livePracticeDrafts: [PracticeKey: String] = [:]
    private var addedPracticeFilesDuringDiscussion = false

    private struct PracticeKey: Hashable {
        let identity: String?
        let root: String
        let conversation: String
        let turn: String
        let segment: String
        let kind: String
        let field: String
    }
    private var composerWrite: Task<AINotebook, Error>?
    let tabActivity = PDFDockTab.Activity()
    private var sendTask: Task<Void, Never>? {
        didSet { updateTabActivity() }
    }

    private func updateTabActivity() {
        tabActivity.active = sendTask != nil || conversation?.turns.contains { $0.form?.state == .waiting } == true
    }
    private var queueTask: Task<Void, Never>?
    private var steering: SteeringScope?

    private struct SteeringScope: Equatable {
        let channel: String
        let turn: String
    }
    private var queueGeneration = 0
    private var mayContinueQueue = false
    private var pendingAttachmentReads: Set<UUID> = []
    private var loadTask: Task<Void, Never>?
    private var draftEdit: DraftEdit?
    private var composerOrigin = DraftOrigin("")
    private var cleanupTasks: [Task<Void, Never>] = []
    private var foldEdits: [String: AITurnFoldState] = [:]
    private var headingEdits: [String: (revision: String, folds: [String: Bool])] = [:]
    private struct ViewportWrite: Equatable {
        let identity: String?
        let root: String
        let conversation: String
        let position: AIReadingPosition
    }
    private var viewportWriteDelay: Task<Void, Never>?
    private var viewportWriteTail: Task<Void, Never>?
    private var lastViewportWrite: ViewportWrite?
    private var foldWrite: (token: UUID, task: Task<Void, Never>)?
    private var bookmarkWrite: Task<Void, Never>?
    private var foldFailure: String?
    private var foldGeneration = UUID()
    private lazy var itemsPopover = AIComposerItemsPopup(content: entriesController)
    private let entriesController = AIEntriesController()
    private var entriesKind: String?
    private let documentAnnotationPopup = AIAnswerAnnotationPopup()
    private let answerAnnotationPopup = AIAnswerAnnotationPopup()
    private weak var annotationAnchorView: NSView?
    private var annotationEditor: AIAnnotationEditor?
    private var annotationTask: Task<Void, Never>?
    private var annotationWrite: Task<AINotebook, Error>?
    private var pendingAnnotation: AnnotationDraft?
    private var inlineDrafts: [InlineReferenceScope: [String: InlineReferenceEdit]] = [:]
    private var inlineSaves: [InlineReferenceScope: Task<Void, Error>] = [:]
    private var inlineDelay: Task<Void, Never>?
    private var revisionOpeningTask: Task<Void, Never>?
    private var revisionSessions: [String: RevisionSession] = [:]
    private var revisionPublications: Task<Void, Never>?
    private var revisionHistories: [UUID: AIRevisionHistoryDialog] = [:]
    private let composerModels: AIComposerModelDirectory
    private var presentComposerChoices: Task<Void, Never>?
    private var composerPreferenceWrite: Task<Void, Never>?
    private var renamingProjectFile = false
    private var openingRevision = false
    var onExternalReference: ((AIReference) -> Void)?
    var onProjectTool: ((AIProjectToolRequest) async throws -> AIProjectToolReply)?
    var onSettingsRequested: (() -> Void)?
    var onRelationshipRequested: ((AINotebook, String) -> Void)?
    var onOpenConversation: ((String, AIAnswerAnchor?, String?, AINotebook?) -> Void)?
    var onOpenBranchConversation: ((String, AINotebook) -> Void)?
    var onNavigateFromToolbar: ((String, AIAnswerAnchor?, String?, Bool) -> Void)?
    var annotationController: ((String) -> AIWorkspaceController?)?
    var annotationOwner: ((String) -> AIWorkspaceController?)?
    var onDocumentAnnotationAdded: (() -> Void)?
    var onPinsChanged: (() -> Void)?
    var crossReferences: [AIReference] {
        conversation?.references.filter { $0.answerAnchor != nil && $0.sourceConversationId != selectedID } ?? []
    }
    func closeAnswerPopup(in source: AIWorkspaceView) {
        if answerAnnotationPopup.isOpen && annotationAnchorView === source { closeAnnotationPresentation() }
    }
    var onNotebookChange: ((AINotebook) -> Void)?
    var currentConversationID: String? { selectedID }
    var projectRoot: String? { root }
    var hasLoadedConversation: Bool { conversation != nil }
    private(set) var pendingSourceAnnotations: [SourceAnnotationTarget] = []

    func editSourceAnnotation(_ id: String, at pin: NSView) {
        guard let reference = conversation?.references.first(where: { $0.id == id && $0.readingNumber != nil }),
              !reference.sources.isEmpty else { return }
        editAnnotation(reference, anchor: pin, position: pin.bounds)
    }

    func editStoredSourceAnnotation(_ id: String, at pin: NSView, root: String, conversation: String) {
        show(root: root, selecting: conversation)
        Task { [weak self, weak pin] in
            guard let self, let pin else { return }
            await loadTask?.value
            guard self.root == root, selectedID == conversation, pin.window != nil,
                  !pin.isHiddenOrHasHiddenAncestor else { return }
            editSourceAnnotation(id, at: pin)
        }
    }

    func closeSourceAnnotation(in editor: SourceEditor) {
        guard let anchor = annotationAnchorView, anchor === editor || anchor.isDescendant(of: editor) else { return }
        closeAnnotationPresentation()
        annotationAnchorView = nil
    }

    var pendingPDFAnnotations: [PDFPendingAnnotation] {
        conversation?.references.compactMap { reference in
            guard let number = reference.readingNumber, let revision = reference.pdfRevision, !revision.isEmpty,
                  let region = reference.pdfBlocks.first else { return nil }
            return PDFPendingAnnotation(id: reference.id, number: number, revision: revision, region: region)
        } ?? []
    }

    func editPDFAnnotation(_ id: String, at pin: NSView) {
        guard let reference = conversation?.references.first(where: { $0.id == id && $0.readingNumber != nil }),
              !reference.pdfBlocks.isEmpty else { return }
        editAnnotation(reference, anchor: pin, position: pin.bounds)
    }

    func editStoredPDFAnnotation(_ id: String, at pin: NSView, root: String, conversation: String) {
        show(root: root, selecting: conversation)
        Task { [weak self, weak pin] in
            guard let self, let pin else { return }
            await loadTask?.value
            guard self.root == root, selectedID == conversation,
                  pin.window != nil, !pin.isHiddenOrHasHiddenAncestor else { return }
            editPDFAnnotation(id, at: pin)
        }
    }
    var preventsBlankReuse: Bool { sendTask != nil || draftEdit?.text.isEmpty == false || pendingAnnotation != nil
        || inlineReferenceScope.map { inlineDrafts[$0]?.isEmpty == false } == true }
    private var queuedReveal: (anchor: AIAnswerAnchor, owner: String?, focusWorkspace: Bool, preserveSelection: Bool)?

    private struct AnnotationDraft: Equatable {
        let version: DraftOrigin?
        let identity: String?
        let root: String
        let conversation: String
        let id: String
        let text: String
        let images: [AIPastedQuoteImage]
        let preserveActive: Bool
    }

    private struct InlineReferenceScope: Hashable {
        let identity: String?
        let root: String
        let conversation: String
        let preserveActive: Bool
    }

    private struct InlineReferenceEdit {
        var text: String
        var expected: String?
        var images: [AIInlineImageEdit] = []
        var selected: Bool?
        var revision = UUID()
    }

    private var inlineReferenceScope: InlineReferenceScope? {
        guard let root, let selectedID else { return nil }
        return .init(identity: directoryIdentity, root: root, conversation: selectedID, preserveActive: onOpenConversation != nil)
    }

    var hasCleanup: Bool { !cleanupTasks.isEmpty }
    var hasProjectFileRenameConflict: Bool { sendTask != nil || queueTask != nil }

    func flushForHistory() async throws {
        try await flushDraft()
        try await flushAnnotation()
    }

    func withProjectFileRename(root projectRoot: String, operation: () async throws -> Void) async throws {
        guard !hasProjectFileRenameConflict else { throw ProjectFileRenameConflict.assistantWorking }
        guard !renamingProjectFile, !openingRevision, revisionSessions.isEmpty else {
            throw BridgeError(message: "请先完成当前 AI 请求或回答整理。")
        }
        renamingProjectFile = true
        defer { renamingProjectFile = false }
        if root == projectRoot {
            try await flushDraft()
            try await flushAnnotation()
        }
        try await operation()
        if root == projectRoot { await load(root: projectRoot) }
    }

    // Consecutive edits can arrive while the previous write is in flight.
    // Advance the comparison text only after that write has succeeded.
    private final class DraftOrigin: Equatable {
        var text: String
        init(_ text: String) { self.text = text }
        static func == (lhs: DraftOrigin, rhs: DraftOrigin) -> Bool { lhs === rhs }
    }

    private struct DraftEdit: Equatable {
        let origin: DraftOrigin
        let identity: String?
        let recovery = UUID()

        let root: String
        let conversation: String
        let text: String
        let preserveActive: Bool
    }

    @MainActor private final class RevisionSession {
        let panel: AIRevisionPanel
        let turn: String
        var delay: Task<Void, Never>?
        var writes: Task<Void, Never>?
        var pending: [String: AIRevisionChange] = [:]

        init(panel: AIRevisionPanel) {
            self.panel = panel
            turn = panel.revision.turnId
        }

        func edits(adding edit: AIRevisionChange? = nil) -> [AIRevisionChange] {
            if let edit { pending[edit.row] = edit }
            return Array(pending.values)
        }

        func drain(adding edit: AIRevisionChange? = nil) -> [AIRevisionChange] {
            let changes = edits(adding: edit)
            pending.removeAll(keepingCapacity: true)
            return changes
        }

        func restore(_ changes: [AIRevisionChange]) {
            for change in changes where pending[change.row] == nil { pending[change.row] = change }
        }
    }

    init(view: AIWorkspaceView, window: NSWindow, composerModels: AIComposerModelDirectory? = nil) {
        self.view = view
        self.window = window
        self.composerModels = composerModels ?? AIComposerModelDirectory()
        self.composerModels.attach(view)
        view.onSelect = { [weak self] in self?.select($0, fromToolbar: true) }
        view.onDraft = { [weak self] in self?.draftChanged($0) }
        view.onSend = { [weak self] in self?.send($0) }
        view.onEnqueue = { [weak self] in self?.enqueueDraft() }
        view.onSteer = { [weak self] in self?.stageSteer() }
        view.onFollowUpAction = { [weak self] in self?.changeFollowUps($0) }
        view.onRetry = { [weak self] id in
            guard let self, let last = conversation?.turns.last, last.id == id, last.canRetry == true else { return }
            if composerPreferenceWrite != nil || queueTask != nil {
                view.showNotice("正在保存，请稍候。")
                return
            }
            send(last.prompt ?? last.question, retryID: id)
        }
        view.onTurnFold = { [weak self] edits in self?.saveTurnFolds(edits) }
        view.onHeadingFold = { [weak self] edits in self?.saveHeadingFolds(edits) }
        view.onActivityDetails = { [weak self] turn, activity in
            guard let self, let root, let conversation = selectedID else { return nil }
            var request = BridgeRequest("aiActivityRead")
            request.root = root
            request.directoryIdentity = directoryIdentity
            request.conversationId = conversation
            request.turnId = turn
            request.activityId = activity
            let details: AIActivityDetails = try await Bridge.required(request)
            return details.details
        }
        view.onStop = { [weak self] in self?.sendTask?.cancel() }
        view.onPracticeEdit = { [weak self] turn, edit in self?.stagePractice(turn: turn, edit: edit) }
        view.practiceDraftValue = { [weak self] turn, segment, field in
            guard let self, let root, let selectedID else { return nil }
            return livePracticeDrafts[.init(identity: directoryIdentity, root: root, conversation: selectedID, turn: turn, segment: segment,
                                             kind: field.type, field: field.id)]
        }
        view.onPracticeAttachment = { [weak self] turn, edit, kind in self?.attachPractice(turn: turn, edit: edit, kind: kind) }
        view.onPracticeAction = { [weak self] turn, action in self?.performPractice(turn: turn, action: action) }
        view.onPracticeUnlock = { [weak self] turn, complete in
            guard let self else { complete(false); return }
            performPractice(turn: turn, action: .unlock, unlockCompleted: complete)
        }
        view.onModel = { [weak self] kind, anchor in self?.chooseModel(kind, anchor: anchor) }
        view.onAdjacentModel = { [weak self] kind, anchor, step in self?.chooseModel(kind, anchor: anchor, step: step) }
        view.onModelCatalogReady = { [weak self] catalog in self?.initializeConversationModel(using: catalog) }
        view.onPermissions = { [weak self] anchor in self?.changePermissions(anchor: anchor) }
        view.onAdjacentPermission = { [weak self] anchor, step in self?.changePermissions(anchor: anchor, step: step) }
        view.onRelationships = { [weak self] in self?.showRelationships() }
        view.onAddAttachment = { [weak self] in self?.chooseAttachments($0) }
        view.onPasteAttachments = { [weak self] in self?.addAttachments($0) }
        view.onMention = { [weak self] input, before, after in self?.attachMention(input, before: before, after: after) }
        view.onAttachments = { [weak self] in self?.showEntries("attachment", anchor: $0) }
        view.onReferences = { [weak self] in self?.showEntries("reference", anchor: $0) }
        view.onAnswerAnnotation = { [weak self] selection, position in
            guard let self, let root else { return }
            guard let source = selectedID else { return }
            let destination = view.annotationDestinationID ?? source
            guard let recipient = destination == source ? self : annotationController?(destination) else { return }
            recipient.createAnnotation(.init(sourceConversationId: source, kind: "answer", answer: selection),
                                       root: root, anchor: view, position: position)
        }
        view.onEditAnswerAnnotation = { [weak self] id, pin in
            guard let self else { return }
            let recipient = annotationOwner?(id) ?? self
            guard let reference = recipient.conversation?.references.first(where: { $0.id == id && !$0.protected }) else { return }
            recipient.editAnnotation(reference, anchor: view, position: view.convert(pin.bounds, from: pin))
        }
        view.onReadingViewportMovement = { [weak self] in
            guard let self, answerAnnotationPopup.isOpen else { return }
            closeAnnotationPresentation()
        }
        view.onReadingPositionChange = { [weak self] in self?.stageReadingPosition() }
        documentAnnotationPopup.onDocumentContextChange = { [weak self] in self?.closeAnnotationPresentation() }
        answerAnnotationPopup.onOutsidePress = { [weak view] event in
            guard let view, let owner = view.window,
                  event.window !== owner || !view.containsReadingPoint(event.locationInWindow) else { return }
            view.cancelAnnotation()
        }
        view.onFollowUp = { [weak self] in self?.branch($0) }
        view.onAddBookmark = { [weak self] selection, label in self?.nameBookmark(selection, label: label) }
        view.onBookmarkAction = { [weak self] action in self?.updateBookmark(action) }
        view.onComposerCommand = { [weak self] in self?.composerCommand($0) }
        view.onBranchOrigin = { [weak self] in self?.openBranchOrigin(fromToolbar: true, preserveSelection: true) }
        view.onBranchPreviewReturn = { [weak self] in self?.openBranchOrigin(fromToolbar: true, preserveSelection: true) }
        view.onBranchUpstream = { [weak self] in self?.openBranchOrigin(fromToolbar: true, preserveSelection: true) }
        view.onBranchDownstream = { [weak self] in self?.select($0, fromToolbar: true) }
        view.onOpenReference = { [weak self] in self?.openReference($0) }
        view.onCitationHistory = { [weak self] in self?.showCitationHistory($0) }
        view.onEditAnswer = { [weak self] in self?.editRevision($0, location: $1) }
        view.onLeaveRevisionForEquation = { [weak self] turn in try await self?.closeRevisionPanels(turn: turn) }
        view.onRevisionHistory = { [weak self] in self?.showRevisionHistory($0) }
        view.onItemsThemeChanged = { [weak self] in
            guard let self else { return }
            answerAnnotationPopup.applyTheme(Palette(dark: view.darkReadingTheme))
            documentAnnotationPopup.applyTheme(Palette(dark: view.darkReadingTheme))
            if entriesKind != nil { itemsPopover.scheduleLayout() }
        }
        view.onDismissItems = { [weak self] in self?.dismissItems() }
    }

    func show(root newRoot: String, selecting id: String? = nil, snapshot: AINotebook? = nil, identity: String? = nil) {
        let expected = identity ?? ProjectDirectoryView.identity(newRoot)
        if root == newRoot, directoryIdentity == expected, id == nil || id == selectedID { return }
        if root != nil { retireActiveWork() }
        queuedReveal = nil
        entriesController.resetContext()
        root = newRoot
        directoryIdentity = expected
        view.setProjectRoot(newRoot)
        selectedID = id
        notebook = nil
        pendingSourceAnnotations.removeAll(keepingCapacity: true)
        if let snapshot {
            apply(snapshot, selection: id)
            view.setActivity("", sending: false)
            preloadComposerCatalog()
            if conversation?.followUps?.items.isEmpty == false {
                loadTask = Task { [weak self] in await self?.load(root: newRoot, selecting: id) }
            }
            return
        }
        view.show(nil)
        view.setActivity("正在读取会话…", sending: false)
        loadTask = Task { [weak self] in await self?.load(root: newRoot, selecting: id) }
    }

    private func settings() { onSettingsRequested?() }

    func close() {
        shellGrants.removeAll()
        guard root != nil else { return }
        for history in Array(revisionHistories.values) { history.close(restoringFocus: false) }
        retireActiveWork()
        root = nil
        view.setProjectRoot(nil)
        selectedID = nil
        queuedReveal = nil
        notebook = nil
        pendingSourceAnnotations.removeAll(keepingCapacity: false)
        tabActivity.active = false
        view.show(nil)
    }

    func finishCleanup() async {
        let tasks = cleanupTasks
        cleanupTasks.removeAll()
        for task in tasks { await task.value }
    }

    private func retireActiveWork() {
        finishReadingPosition()
        if let viewportWriteTail { cleanupTasks.append(viewportWriteTail) }
        if let foldWrite { cleanupTasks.append(foldWrite.task) }
        if let bookmarkWrite { cleanupTasks.append(bookmarkWrite) }
        bookmarkWrite = nil
        foldWrite = nil
        foldEdits.removeAll(keepingCapacity: true)
        headingEdits.removeAll(keepingCapacity: true)
        foldFailure = nil
        foldGeneration = UUID()
        loadTask?.cancel()
        presentComposerChoices?.cancel()
        if let composerPreferenceWrite { cleanupTasks.append(composerPreferenceWrite) }
        queueGeneration += 1
        endSteering()
        mayContinueQueue = false
        pendingAttachmentReads.removeAll()
        if let queueTask { cleanupTasks.append(queueTask) }
        queueTask = nil
        view.setFollowUpsSaving(false)
        draftTask?.cancel()
        practiceDelay?.cancel()
        if let write = schedulePracticeWrite() {
            let save = Task { [weak self] in
                do { _ = try await write.value }
                catch { self?.view.showNotice(error.localizedDescription) }
            }
            cleanupTasks.append(save)
        }
        livePracticeDrafts.removeAll(keepingCapacity: true)
        addedPracticeFilesDuringDiscussion = false
        annotationTask?.cancel()
        retireRevisionSessions()
        closeAnnotationPresentation()
        inlineDelay?.cancel()
        if let scope = inlineReferenceScope, inlineDrafts[scope]?.isEmpty == false || inlineSaves[scope] != nil {
            cleanupTasks.append(Task { [self] in
                do { try await flushInlineReferences(scope) }
                catch { view.showNotice(error.localizedDescription) }
            })
        }
        dismissItems()
        if let draft = pendingAnnotation {
            let earlier = annotationWrite
            let task = Task { [weak self] in
                _ = await earlier?.result
                do { _ = try await Self.persistAnnotation(draft, selected: nil) }
                catch { self?.view.showNotice(error.localizedDescription) }
            }
            cleanupTasks.append(task)
        }
        pendingAnnotation = nil
        if let sending = sendTask {
            sending.cancel()
            cleanupTasks.append(sending)
            sendTask = nil
        }
        if let draft = draftEdit {
            let write = writeDraft(draft, recovering: true)
            let task = Task { [weak self] in
                do { _ = try await write.value }
                catch { self?.alert(error) }
            }
            cleanupTasks.append(task)
        } else if let write = composerWrite {
            cleanupTasks.append(Task { _ = await write.result })
        }
        draftEdit = nil
    }

    private func load(root: String, selecting id: String? = nil, completingReply: Bool = false) async {
        let generation = queueGeneration
        do {
            var request = BridgeRequest("aiNotebook")
            request.selectedBodyOnly = true
            request.root = root
            request.directoryIdentity = directoryIdentity
            request.conversationId = id ?? selectedID
            request.preserveActiveConversation = onOpenConversation != nil
            request.initializeConversationModel = onOpenConversation != nil
            var value: AINotebook = try await Bridge.required(request)
            guard self.root == root, queueGeneration == generation, !Task.isCancelled else { return }
            let conversationID = id ?? selectedID ?? value.activeConversationId
            if value.conversations.first(where: { $0.id == conversationID })?.followUps?.items.isEmpty == false {
                value = try await recoverQueue(root: root, conversation: conversationID)
            }
            guard self.root == root, queueGeneration == generation, !Task.isCancelled else { return }
            if !completingReply { view.setActivity("", sending: false) }
            // A queued return uses the viewport after the loading notice releases its space.
            if queuedReveal != nil { view.layoutSubtreeIfNeeded() }
            apply(value, selection: selectedID, replaceDraft: draftEdit == nil, completingReply: completingReply)
            preloadComposerCatalog()
        } catch is CancellationError {
            return
        } catch {
            if self.root == root { view.setActivity(error.localizedDescription, sending: false) }
        }
    }

    private func apply(_ value: AINotebook, selection: String? = nil, replaceDraft: Bool = true, completingReply: Bool = false,
                       preservingReadingTurn: Bool = false) {
        var projected = value
        let nextID = selection ?? value.activeConversationId
        if selectedID != nextID {
            entriesController.resetContext()
            foldEdits.removeAll(keepingCapacity: true)
            headingEdits.removeAll(keepingCapacity: true)
        }
        if !foldEdits.isEmpty || !headingEdits.isEmpty,
           let index = projected.conversations.firstIndex(where: { $0.id == nextID }) {
            for turn in projected.conversations[index].turns.indices {
                let turnID = projected.conversations[index].turns[turn].id
                if let state = foldEdits[turnID] { projected.conversations[index].turns[turn].foldState = state }
                if let headings = headingEdits[turnID] {
                    if headings.revision == projected.conversations[index].turns[turn].segments.first?.revision {
                        var folded = projected.conversations[index].turns[turn].collapsedSections ?? [:]
                        folded.merge(headings.folds) { _, latest in latest }
                        projected.conversations[index].turns[turn].collapsedSections = folded
                    } else { headingEdits[turnID] = nil }
                }
            }
        }
        let previousReferences = conversation?.references
        notebook = projected
        if replaceDraft || selectedID != nextID {
            composerOrigin = DraftOrigin(projected.conversations.first { $0.id == nextID }?.draft ?? "")
        }
        selectedID = nextID
        if let root, previousReferences != conversation?.references {
            pendingSourceAnnotations = conversation?.references.compactMap { reference in
                guard let number = reference.readingNumber else { return nil }
                return SourceAnnotationTarget.resolve(reference.id, number: number, sources: reference.sources, root: root)
            } ?? []
        }
        view.show(projected, selectedID: selectedID, replaceDraft: replaceDraft, completingReply: completingReply,
                  preservingReadingTurn: preservingReadingTurn)
        refreshEntries()
        if let queuedReveal {
            self.queuedReveal = nil
            view.reveal(queuedReveal.anchor, owner: queuedReveal.owner, moveFocus: !queuedReveal.focusWorkspace,
                        preserveSelection: queuedReveal.preserveSelection)
        }
        updateTabActivity()
        onNotebookChange?(value)
        if previousReferences != conversation?.references { onPinsChanged?() }
    }

    private func stageReadingPosition() {
        guard let root, let conversation = selectedID else { return }
        viewportWriteDelay?.cancel()
        viewportWriteDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard let self, self.root == root, selectedID == conversation else { return }
            viewportWriteDelay = nil
            guard let position = view.snapshotReadingPosition() else { return }
            writeReadingPosition(.init(identity: directoryIdentity, root: root, conversation: conversation, position: position))
        }
    }

    private func finishReadingPosition() {
        viewportWriteDelay?.cancel()
        viewportWriteDelay = nil
        guard let root, let conversation = selectedID, let position = view.snapshotReadingPosition() else { return }
        writeReadingPosition(.init(identity: directoryIdentity, root: root, conversation: conversation, position: position))
    }

    private func writeReadingPosition(_ update: ViewportWrite) {
        guard update != lastViewportWrite else { return }
        lastViewportWrite = update
        let preceding = viewportWriteTail
        viewportWriteTail = Task { [weak self] in
            await preceding?.value
            var request = BridgeRequest("aiReadViewport")
            request.root = update.root
            request.directoryIdentity = update.identity
            request.conversationId = update.conversation
            request.readingPosition = update.position
            do {
                let _: Bool = try await Bridge.required(request)
            } catch {
                guard let self, lastViewportWrite == update else { return }
                lastViewportWrite = nil
                if root == update.root, selectedID == update.conversation { view.showNotice(error.localizedDescription) }
            }
        }
    }

    private func saveTurnFolds(_ edits: [AITurnFoldEdit]) {
        guard let root, let id = selectedID, !edits.isEmpty else { return }
        for edit in edits { foldEdits[edit.turnId] = edit.after }
        var request = BridgeRequest("aiTurnFold")
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.turnFolds = edits
        saveFoldRequest(request, root: root, id: id)
    }

    private func saveHeadingFolds(_ edits: [AIHeadingFoldEdit]) {
        guard let root, let id = selectedID, !edits.isEmpty else { return }
        for edit in edits {
            if headingEdits[edit.turnId]?.revision != edit.revision { headingEdits[edit.turnId] = (edit.revision, [:]) }
            headingEdits[edit.turnId]?.folds[edit.key] = edit.after
        }
        var request = BridgeRequest("aiHeadingFold")
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.headingFolds = edits
        saveFoldRequest(request, root: root, id: id)
    }

    private func saveFoldRequest(_ request: BridgeRequest, root: String, id: String) {
        let earlier = foldWrite?.task
        let token = UUID()
        let generation = foldGeneration
        let task = Task { [weak self] in
            await earlier?.value
            do {
                let _: Bool = try await Bridge.required(request)
            } catch {
                if self?.root == root, self?.selectedID == id, self?.foldGeneration == generation {
                    self?.foldFailure = error.localizedDescription
                }
            }
            guard let self, self.root == root, selectedID == id, foldWrite?.token == token else { return }
            foldWrite = nil
            if let error = foldFailure {
                foldFailure = nil
                foldEdits.removeAll(keepingCapacity: true)
                headingEdits.removeAll(keepingCapacity: true)
                await load(root: root, selecting: id)
                if self.root == root, selectedID == id { view.showNotice(error) }
            }
        }
        foldWrite = (token, task)
    }

    func focusConversation(revealing anchor: AIAnswerAnchor? = nil, owner: String? = nil, focusWorkspace: Bool = false,
                           preserveSelection: Bool = false) {
        if let anchor {
            if notebook == nil { queuedReveal = (anchor, owner, focusWorkspace, preserveSelection) }
            else { view.reveal(anchor, owner: owner, moveFocus: !focusWorkspace, preserveSelection: preserveSelection) }
        } else if !focusWorkspace {
            view.focusComposer()
        }
        if focusWorkspace { focusProjectWindow() }
    }

    private func focusProjectWindow() {
        guard let window, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return }
        _ = window.makeFirstResponder(window)
    }

    private func draftChanged(_ text: String) {
        guard let root, let selectedID else { return }
        let draft = DraftEdit(origin: composerOrigin, identity: directoryIdentity, root: root, conversation: selectedID, text: text, preserveActive: onOpenConversation != nil)
        draftEdit = draft
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let latest = try await writeDraft(draft).value
                guard draftEdit == draft, self.root == draft.root, selectedID == draft.conversation else { return }
                acceptDraftSave(latest, for: draft)
            } catch is CancellationError {
                return
            } catch {
                view.showNotice("草稿保存失败 · " + error.localizedDescription)
            }
        }
    }

    private func writeDraft(_ draft: DraftEdit, recovering: Bool = false) -> Task<AINotebook, Error> {
        var request = BridgeRequest("aiDraft")
        request.selectedBodyOnly = true
        request.root = draft.root
        request.directoryIdentity = draft.identity
        request.conversationId = draft.conversation
        request.text = draft.text
        request.preserveActiveConversation = draft.preserveActive
        if recovering {
            request.recoverDraftId = draft.recovery.uuidString
            if let conversation, conversation.id == draft.conversation {
                request.expectedEntries = conversation.entryVersions
            }
        }
        return writeComposer(request, origin: draft.origin)
    }

    private func writeComposer(_ request: BridgeRequest, origin: DraftOrigin? = nil, applying: ((AINotebook) -> Void)? = nil) -> Task<AINotebook, Error> {
        let previous = composerWrite
        let writing = Task<AINotebook, Error> {
            _ = await previous?.result
            var request = request
            if let origin { request.expectedDraft = origin.text }
            let saved: AINotebook = try await Bridge.required(request)
            if let text = request.text, origin != nil,
               saved.conversations.first(where: { $0.id == request.conversationId })?.draft == text {
                origin?.text = text
            }
            applying?(saved)
            return saved
        }
        composerWrite = writing
        return writing
    }

    private func acceptDraftSave(_ latest: AINotebook, for draft: DraftEdit) {
        let previousAttachments = conversation?.attachments
        draftEdit = nil
        if latest.conversations.first(where: { $0.id == draft.conversation })?.attachments != previousAttachments {
            apply(latest, selection: draft.conversation, replaceDraft: false)
        } else { notebook = latest }
    }

    var needsCloseSave: Bool {
        draftEdit != nil || pendingAnnotation != nil || !pendingPractice.isEmpty ||
            inlineReferenceScope.map { inlineDrafts[$0]?.isEmpty == false } == true
    }

    func saveBeforeClose() async throws {
        try await flushAnnotation()
        try await flushDraft(recovering: true)
    }

    private func flushDraft(recovering: Bool = false) async throws {
        try await flushPractice()
        draftTask?.cancel()
        if let pending = draftEdit {
            let latest = try await writeDraft(pending, recovering: recovering).value
            if draftEdit == pending { acceptDraftSave(latest, for: pending) }
        } else { _ = await composerWrite?.result }
    }

    private var conversation: AIConversation? { notebook?.conversations.first { $0.id == selectedID } }

    private func enqueueDraft() {
        guard sendTask != nil else { return }
        guard pendingAttachmentReads.isEmpty else { view.showNotice("请等待附件读取完成。"); return }
        changeQueue("enqueue", text: view.draft)
    }

    private func stageSteer() {
        guard steering != nil else { return }
        guard pendingAttachmentReads.isEmpty else { view.showNotice("请等待附件读取完成。"); return }
        changeQueue("steer", text: view.draft)
    }

    private func endSteering() {
        guard steering != nil else { return }
        steering = nil
        view.setSteeringTurn(nil)
    }

    private func receiveSteering(_ progress: BridgeProgress) -> Bool {
        switch progress.event {
        case "steeringReady":
            if let channel = progress.text, !channel.isEmpty, let turn = progress.id {
                steering = .init(channel: channel, turn: turn)
                view.setSteeringTurn(turn)
            }
        case "steerDispatching":
            if let id = progress.id { view.dispatchingSteer(id) }
        case "steerAccepted":
            if let id = progress.id { view.acceptSteer(id) }
        default: return false
        }
        return true
    }

    private func changeFollowUps(_ action: AIFollowUpAction) {
        switch action {
        case let .edit(id, text): changeQueue("edit", item: id, text: text)
        case let .remove(id): changeQueue("remove", item: id)
        case let .move(id, offset): changeQueue("move", item: id, offset: offset)
        case let .convert(id):
            guard pendingAttachmentReads.isEmpty else { view.showNotice("请等待附件读取完成。"); return }
            changeQueue("convert", item: id)
        case let .retry(id): changeQueue("retry", item: id)
        case .resume: changeQueue("resume")
        }
    }

    private func changeQueue(_ operation: String, item: String? = nil, text: String? = nil, offset: Int? = nil) {
        guard !renamingProjectFile, queueTask == nil, let root, let id = selectedID else { return }
        let generation = queueGeneration
        let needsSteering = operation == "steer" || operation == "convert"
        let scope = needsSteering ? steering : nil
        guard !needsSteering || scope != nil else { return }
        let source = view.activeSource
        let usesDraft = operation == "enqueue" || operation == "steer"
        view.setFollowUpsSaving(true)
        queueTask = Task { [weak self] in
            guard let self, queueGeneration == generation, self.root == root, selectedID == id else { return }
            defer {
                if queueGeneration == generation {
                    queueTask = nil
                    view.setFollowUpsSaving(false)
                    advanceQueue()
                }
            }
            do {
                if usesDraft {
                    try await flushDraft()
                    try await flushAnnotation()
                    guard queueGeneration == generation, view.draft == text else { return }
                }
                if let scope, steering != scope {
                    view.showNotice("原轮次已结束，草稿或排队消息仍保留。")
                    return
                }
                var request = BridgeRequest("aiQueue")
                request.activeSource = usesDraft ? source : nil
                request.steeringChannel = scope?.channel
                request.turnId = scope?.turn
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.queueAction = operation
                request.queueItemId = item
                request.queueMove = offset
                request.text = text
                var latest: AINotebook = try await Bridge.required(request)
                guard queueGeneration == generation, self.root == root, selectedID == id else { return }
                if operation == "enqueue", sendTask == nil, !mayContinueQueue {
                    latest = (try? await recoverQueue(root: root, conversation: id)) ?? latest
                    guard queueGeneration == generation else { return }
                }
                if let scope, steering != scope {
                    var refresh = BridgeRequest("aiNotebook")
                    refresh.selectedBodyOnly = true
                    refresh.root = root
                    refresh.directoryIdentity = directoryIdentity
                    refresh.conversationId = id
                    refresh.preserveActiveConversation = true
                    latest = (try? await Bridge.required(refresh)) ?? latest
                    guard queueGeneration == generation else { return }
                }
                if usesDraft { composerOrigin.text = "" }
                if usesDraft, let text, view.clearDraft(ifMatching: text) {
                    draftTask?.cancel()
                    draftEdit = nil
                    if operation == "enqueue" { view.showNotice("消息已排队。") }
                }
                apply(latest, selection: id, replaceDraft: false)
                if let scope, steering == scope { view.showSteeringHandoff(converted: operation == "convert") }
                if operation == "edit", let item { view.finishEditingQueuedMessage(item) }
                if operation == "resume" { mayContinueQueue = true }
            } catch {
                if queueGeneration == generation { view.showNotice(error.localizedDescription) }
            }
        }
    }

    private func advanceQueue() {
        guard mayContinueQueue, queueTask == nil, sendTask == nil, composerPreferenceWrite == nil, !renamingProjectFile,
              let queue = conversation?.followUps, queue.canDispatch,
              let next = queue.items.first(where: { $0.kind == "queue" && $0.state == "pending" }) else { return }
        if let problem = composerModels.catalog?.problem(for: conversation) {
            view.showNotice(problem)
            return
        }
        send(next.prompt, queued: next)
    }

    private func recoverQueue(root: String, conversation: String) async throws -> AINotebook {
        var request = BridgeRequest("aiQueue")
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = conversation
        request.queueAction = "recover"
        return try await Bridge.required(request)
    }

    private func canEditPractice(_ turn: String) -> Bool {
        sendTask == nil || (view.editsWaitingPracticeDuringSend &&
            conversation?.turns.first(where: { $0.id == turn })?.form?.state == .waiting)
    }

    private func stagePractice(turn: String, edit: AIPracticeEdit) {
        guard let root, let selectedID, canEditPractice(turn) else { return }
        let key = PracticeKey(identity: directoryIdentity, root: root, conversation: selectedID, turn: turn, segment: edit.segmentId,
                              kind: edit.type, field: edit.id)
        if view.editsWaitingPracticeDuringSend { livePracticeDrafts[key] = edit.value }
        pendingPractice[key] = edit
        practiceDelay?.cancel()
        practiceDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(210)) } catch { return }
            guard let self else { return }
            do { try await flushPractice() }
            catch { view.showNotice(error.localizedDescription) }
        }
    }

    private func schedulePracticeWrite() -> Task<AINotebook?, Error>? {
        guard !pendingPractice.isEmpty else { return practiceWrites }
        let edits = pendingPractice
        pendingPractice.removeAll(keepingCapacity: true)
        practiceWriteGeneration += 1
        let previous = practiceWrites
        let write = Task<AINotebook?, Error> { [weak self] in
            _ = await previous?.result
            var state: AINotebook?
            var remaining = edits
            do {
                for (key, edit) in edits {
                    var request = BridgeRequest("aiFormUpdate")
                    request.root = key.root
                    request.directoryIdentity = key.identity
                    request.conversationId = key.conversation
                    request.turnId = key.turn
                    request.formEdit = edit
                    state = try await Bridge.required(request)
                    remaining.removeValue(forKey: key)
                }
                return state
            } catch {
                if let self {
                    for (key, edit) in remaining where key.root == root && key.conversation == selectedID && pendingPractice[key] == nil {
                        pendingPractice[key] = edit
                    }
                }
                throw error
            }
        }
        practiceWrites = write
        return write
    }

    @discardableResult private func flushPractice() async throws -> AINotebook? {
        practiceDelay?.cancel()
        let duringDiscussion = view.editsWaitingPracticeDuringSend
        let expectedRoot = root
        let expectedConversation = selectedID
        let write = schedulePracticeWrite()
        let generation = practiceWriteGeneration
        defer { if generation == practiceWriteGeneration { practiceWrites = nil } }
        let result = try await write?.value
        // A form write can return a snapshot from before the active reply was saved.
        guard let result, let expectedConversation, generation == practiceWriteGeneration,
              root == expectedRoot, selectedID == expectedConversation, pendingPractice.isEmpty,
              result.conversations.contains(where: { $0.id == expectedConversation }) else { return nil }
        if !duringDiscussion {
            livePracticeDrafts.removeAll(keepingCapacity: true)
            apply(result, selection: expectedConversation, replaceDraft: false)
        }
        return result
    }

    private func reconcileDiscussionPractice(_ reply: AINotebook, root: String, conversation: String) async throws -> AINotebook {
        guard !livePracticeDrafts.isEmpty || addedPracticeFilesDuringDiscussion else { return reply }
        let draftSave = try await flushPractice()
        let generation = practiceWriteGeneration
        let asSent = reply.conversations.first { $0.id == conversation }
        let afterDraft = draftSave?.conversations.first { $0.id == conversation }
        let result: AINotebook
        if !addedPracticeFilesDuringDiscussion, let draftSave, afterDraft?.turns.last == asSent?.turns.last {
            result = draftSave
        } else if !addedPracticeFilesDuringDiscussion, livePracticeDrafts.allSatisfy({ key, value in
            asSent?.turns.first(where: { $0.id == key.turn })?.form?.blocks.first(where: { $0.segmentId == key.segment })?
                .fields.contains(where: { $0.type == key.kind && $0.id == key.field && $0.value == value }) == true
        }) {
            result = reply
        } else {
            var request = BridgeRequest("aiNotebook")
            request.selectedBodyOnly = true
            request.root = root
            request.directoryIdentity = directoryIdentity
            request.conversationId = conversation
            request.preserveActiveConversation = onOpenConversation != nil
            result = try await Bridge.required(request)
        }
        if self.root == root, selectedID == conversation, generation == practiceWriteGeneration, pendingPractice.isEmpty {
            livePracticeDrafts.removeAll(keepingCapacity: true)
        }
        return result
    }

    private func attachPractice(turn: String, edit: AIPracticeEdit, kind: String) {
        guard let root, let id = selectedID, let window, canEditPractice(turn),
              let selection = AIPracticeFileButton.Selection(rawValue: kind) else { return }
        let duringDiscussion = view.editsWaitingPracticeDuringSend
        let panel = selection.makePanel(projectRoot: root)
        AIPracticeFileButton.presentPicker(panel, on: window, stillCurrent: { [weak self] in
            self?.root == root && self?.selectedID == id
        }) { [weak self] answer in
            guard answer == .OK else { return }
            Task { [weak self] in
                guard let self, self.root == root, selectedID == id else { return }
                do {
                    try await flushPractice()
                    let existing = conversation?.attachments ?? []
                    if duringDiscussion && view.editsWaitingPracticeDuringSend { addedPracticeFilesDuringDiscussion = true }
                    var request = BridgeRequest("aiAttachmentAdd")
                    request.root = root
                    request.directoryIdentity = directoryIdentity
                    request.conversationId = id
                    request.turnId = turn
                    request.formEdit = edit
                    request.attachments = panel.urls.map { .init(kind: kind == "upload" ? "upload" : "reference", path: $0.path) }
                    request.combineFileAttachments = true
                    let value: AINotebook = try await Bridge.required(request)
                    if self.root == root, selectedID == id {
                        if duringDiscussion { applyDiscussionAttachment(value, turn: turn, conversation: id, existing: existing) }
                        else { apply(value, selection: id, replaceDraft: false) }
                    }
                } catch { alert(error) }
            }
        }
    }

    private func applyDiscussionAttachment(_ update: AINotebook, turn: String, conversation id: String, existing: [AIAttachment]) {
        guard var current = notebook, let page = current.conversations.firstIndex(where: { $0.id == id }),
              let row = current.conversations[page].turns.firstIndex(where: { $0.id == turn && $0.form?.state == .waiting }),
              let saved = update.conversations.first(where: { $0.id == id }),
              let form = saved.turns.first(where: { $0.id == turn })?.form, form.state == .waiting else { return }
        current.conversations[page].turns[row].form = form
        let changed = saved.attachments.filter { $0.formOrigin != nil && !existing.contains($0) }
        for attachment in changed {
            if let index = current.conversations[page].attachments.firstIndex(where: { $0.id == attachment.id }) {
                current.conversations[page].attachments[index] = attachment
            } else {
                current.conversations[page].attachments.append(attachment)
            }
        }
        apply(current, selection: id, replaceDraft: false, preservingReadingTurn: true)
    }

    private func performPractice(turn: String, action: AIPracticePanel.Action, unlockCompleted: ((Bool) -> Void)? = nil) {
        guard !renamingProjectFile, let root, let id = selectedID, sendTask == nil else {
            unlockCompleted?(false)
            return
        }
        let command: String
        switch action {
        case .confirm: command = "aiFormConfirm"
        case .retry: command = "aiFormRetry"
        case .cancel: command = "aiFormCancel"
        case .unlock: command = "aiFormUnlock"
        }
        let continuation = action == .confirm || action == .retry
        let wasPaused = conversation?.followUps?.paused == true
        if action != .unlock { view.cancelPracticeUnlock() }
        let generation = queueGeneration
        sendTask = Task { [weak self] in
            guard let self else { return }
            var unlockSaved = false
            defer {
                if !unlockSaved { unlockCompleted?(false) }
                if self.root == root, selectedID == id, queueGeneration == generation {
                    endSteering()
                    sendTask = nil
                    advanceQueue()
                }
            }
            do {
                try await flushPractice()
                var request = BridgeRequest(command)
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.turnId = turn
                let value: AINotebook
                if continuation {
                    let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                    guard let profile = profiles.active else { throw BridgeError(message: "请先在 AI 设置中启用一个连接。") }
                    if let original = conversation?.turns.first(where: { $0.id == turn })?.connectionProfileId, original != profile.id {
                        throw BridgeError(message: "请在 AI 设置中重新激活本轮原先的连接后继续。")
                    }
                    request.profileId = profile.id
                    request.modelContextWindows = composerModels.contextWindows(for: profile)
                    request.bearer = try await AIOAuth.bearer(for: profile)
                    let mailbox = try revisionMailbox(for: root, connection: profile, request: &request)
                    defer { mailbox?.finish() }
                    view.setActivity("", sending: true, retrying: turn, continuingPractice: true)
                    value = try await Bridge.streaming(request) { [weak self] update in
                        guard let self, self.root == root, queueGeneration == generation,
                              !relayProjectTool(update, via: mailbox), !relayRevisionApproval(update, via: mailbox, conversation: id),
                              !receiveSteering(update) else { return }
                        if update.event == "accepted" {
                            view.setActivity("等待 AI 响应", sending: true, retrying: turn, continuingPractice: true)
                        } else if update.event == "revisionCommitted", let committed = update.notebook {
                            apply(committed, selection: id, replaceDraft: false, preservingReadingTurn: true)
                        } else {
                            view.receive(update)
                        }
                    }
                } else {
                    value = try await Bridge.required(request)
                }
                guard self.root == root, selectedID == id, queueGeneration == generation else { return }
                if let unlockCompleted {
                    unlockSaved = true
                    unlockCompleted(true)
                }
                apply(value, selection: id, replaceDraft: false, completingReply: continuation)
                if action != .unlock { mayContinueQueue = conversation?.followUps?.canDispatch == true }
                if !continuation { view.setActivity("", sending: false) }
                if action == .unlock, !wasPaused,
                   conversation?.followUps?.pauseReason == "题目已解锁，请填写后决定是否继续排队。" {
                    view.showNotice("题目已解锁，排队已暂停；填写后可继续。")
                } else if continuation {
                    showGradeQueuePause(wasPaused: wasPaused)
                }
            } catch is CancellationError {
                // The stopped bridge has saved the original turn. Reload in a fresh task so the
                // cancelled request cannot also cancel the read that exposes its retry command.
                guard self.root == root, selectedID == id, queueGeneration == generation else { return }
                mayContinueQueue = false
                await Task { [weak self] in
                    guard let self, self.root == root, selectedID == id, queueGeneration == generation else { return }
                    await load(root: root, selecting: id)
                }.value
            } catch {
                if self.root == root { view.setActivity(error.localizedDescription, sending: false) }
            }
        }
    }

    private func showGradeQueuePause(wasPaused: Bool) {
        if !wasPaused, conversation?.followUps?.pauseReason == "表单已重新开放，请检查答案后决定是否继续排队。" {
            view.showNotice("表单已重新开放；排队已暂停，请检查答案后选择是否继续。")
        }
    }

    private struct ShellGrant: Hashable {
        let root: String
        let conversation: String
        let key: String
    }

    private var shellGrants: Set<ShellGrant> = []

    private func authorizeProjectShell(_ shell: AIProjectShellRequest, root: String) async throws -> AIProjectToolReply? {
        func checkScope() throws {
            try Task.checkCancellation()
            guard self.root.map(AIProjectToolMailbox.canonicalPath) == root, selectedID == shell.conversationId,
                  let permission = conversation?.permission, permission != .readOnly else { throw CancellationError() }
        }
        try checkScope()
        let grant = ShellGrant(root: root, conversation: shell.conversationId, key: shell.grantKey)
        guard !shellGrants.contains(grant) else { return nil }
        guard let window else { throw CancellationError() }
        // Existing Mac file-edit permission did not confer command execution permission.
        // Show the first command of each potential grant even in an editable conversation.
        let choice = await AIUserDecisionDialog(shell: shell, dark: view.darkReadingTheme).request(over: window)
        try checkScope()
        switch choice {
        case .option(0): return nil
        case .option(1):
            shellGrants.insert(grant)
            return nil
        case let .feedback(note):
            return .success("命令未执行。用户意见：" + note + "\n请据此调整下一步；这不是批准原命令。")
        default:
            return .success("操作被用户拒绝：此命令未执行，不得换写法绕过拒绝。")
        }
    }

    private func revisionMailbox(for root: String, connection: AIProfile, request: inout BridgeRequest) throws -> AIProjectToolMailbox? {
        guard connection.kind != "agy" else { return nil }
        let mailbox = try AIProjectToolMailbox(root: root)
        if onProjectTool != nil { request.projectToolMailbox = mailbox.directoryPath }
        request.revisionToolMailbox = mailbox.directoryPath
        return mailbox
    }

    private func relayRevisionApproval(_ progress: BridgeProgress, via mailbox: AIProjectToolMailbox?, conversation id: String) -> Bool {
        mailbox?.acceptRevision(progress) { [weak self] approval in
            guard let self, selectedID == id, approval.conversationId == id else { throw CancellationError() }
            let related = approval.turnId == approval.primaryTurnId ? nil : approval.reasons
            let answer = await approveRevision(approval.preview, turnNumber: approval.turn, relatedReasons: related)
            try Task.checkCancellation()
            guard selectedID == id else { throw CancellationError() }
            return answer
        } ?? false
    }

    private func relayProjectTool(_ event: BridgeProgress, via mailbox: AIProjectToolMailbox?) -> Bool {
        guard let mailbox else { return false }
        if relayProjectDecision(event, via: mailbox) { return true }
        return mailbox.accept(event) { [weak self] request in
            guard let self, let handler = onProjectTool else { throw BridgeError(message: "项目已关闭。") }
            if request.name == .shell {
                guard let shell = request.shell else { return .failure("Shell 请求不完整。") }
                if let refused = try await authorizeProjectShell(shell, root: request.root) { return refused }
            }
            return try await handler(request)
        }
    }

    private func relayProjectDecision(_ event: BridgeProgress, via mailbox: AIProjectToolMailbox) -> Bool {
        mailbox.acceptDecision(event) { [weak self] request in
            guard let self, let window, selectedID == request.conversationId else { throw CancellationError() }
            let decision = await AIUserDecisionDialog(request: request, dark: view.darkReadingTheme).request(over: window)
            try Task.checkCancellation()
            guard selectedID == request.conversationId else { throw CancellationError() }
            return decision
        }
    }

    private func select(_ id: String, revealing anchor: AIAnswerAnchor? = nil, owner: String? = nil,
                        fromToolbar: Bool = false, preserveSelection: Bool = false) {
        if id == selectedID {
            if anchor != nil || fromToolbar {
                focusConversation(revealing: anchor, owner: owner, focusWorkspace: fromToolbar, preserveSelection: preserveSelection)
            }
            return
        }
        if fromToolbar, let onNavigateFromToolbar { onNavigateFromToolbar(id, anchor, owner, preserveSelection); return }
        if let onOpenConversation { onOpenConversation(id, anchor, owner, nil); return }
        guard sendTask == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                try await flushAnnotation()
                try await closeRevisionPanels()
                closeAnnotationPresentation()
                finishReadingPosition()
                guard let root else { return }
                var request = BridgeRequest("aiNotebook")
                request.selectedBodyOnly = true
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                let value: AINotebook = try await Bridge.required(request)
                guard self.root == root else { return }
                apply(value, selection: id)
                if let anchor { view.reveal(anchor, owner: owner, moveFocus: !fromToolbar, preserveSelection: preserveSelection) }
                if fromToolbar { focusProjectWindow() }
            } catch { alert(error) }
        }
    }

    private func send(_ text: String, retryID: String? = nil, queued: AIFollowUpItem? = nil) {
        guard composerPreferenceWrite == nil, !renamingProjectFile, sendTask == nil, queueTask == nil, let root, let conversation = selectedID else { return }
        if retryID == nil, queued == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let session = self.conversation, !session.turns.contains(where: { $0.form?.canSubmit == true }) {
            if !session.references.contains(where: { $0.selected && $0.attachmentOnly != true }) &&
                !session.attachments.contains(where: { $0.selected && $0.formOrigin != nil && $0.badgeCount > 0 }) {
                view.showNotice("请输入问题，或选择要发送的标注。")
                return
            }
        }
        if queued == nil, retryID == nil, composerModels.disconnected {
            view.showNotice("请在 AI 设置中激活已配置的连接。")
            return
        }
        if retryID == nil, let problem = composerModels.catalog?.problem(for: self.conversation) {
            view.showNotice(problem)
            return
        }
        let generation = queueGeneration
        let source = view.activeSource
        let wasPaused = self.conversation?.followUps?.paused == true
        let activeProfile = composerModels.profile
        let priorProfile = retryID == nil ? nil : self.conversation?.turns.last?.connectionProfileId
        let showsRetryNow = retryID != nil && activeProfile.map { profile in
            profile.kind != "agy" && (priorProfile == nil || priorProfile == profile.id) &&
                composerModels.catalog?.problem(for: self.conversation) == nil
        } == true
        let initial = queued == nil && (retryID == nil || showsRetryNow) ? text : nil
        let initialPhase = retryID == nil ? "正在连接…" : showsRetryNow ? "正在等待答复…" : ""
        let ordinaryDiscussion = retryID == nil && activeProfile?.kind != "agy" && self.conversation?.pendingRevision == nil
        let editWaitingPractice = ordinaryDiscussion && queued == nil
        addedPracticeFilesDuringDiscussion = false
        mayContinueQueue = false
        view.setActivity(initialPhase, sending: true, pending: initial,
                         retrying: activeProfile?.kind == "agy" ? retryID : nil, editWaitingPractice: editWaitingPractice,
                         keepPracticeUnlockNotice: ordinaryDiscussion)
        sendTask = Task { [weak self] in
            guard let self else { return }
            var revisionReceipt: String?
            defer {
                if self.root == root, queueGeneration == generation {
                    endSteering()
                    sendTask = nil
                    advanceQueue()
                }
            }
            do {
                try await flushDraft()
                try await flushAnnotation()
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                guard let profile = profiles.active else {
                    throw BridgeError(message: "请在 AI 设置中激活已配置的连接。")
                }
                if let retryID, let retry = self.conversation?.turns.last, retry.id == retryID,
                   let target = retry.revisionReceiptTarget {
                    if let original = retry.connectionProfileId, original != profile.id {
                        throw BridgeError(message: "请在 AI 设置中重新激活本轮原先的连接后继续。")
                    }
                    revisionReceipt = retryID
                    try await performAIRevision(root: root, conversation: conversation, turn: target,
                                                instruction: retry.revisionReceiptPrompt ?? "", profile: profile, receiptID: retryID)
                    return
                }
                let clarification = retryID == nil && queued == nil ? self.conversation?.pendingRevision : nil
                if let clarification {
                    try await performAIRevision(root: root, conversation: conversation, turn: clarification.turnId,
                                                instruction: text, profile: profile, taskId: clarification.taskId, submittedDraft: text)
                    return
                }
                var request = BridgeRequest(queued == nil ? "aiSend" : "aiDispatchQueued")
                request.activeSource = source
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = conversation
                request.preserveActiveConversation = onOpenConversation != nil
                request.text = retryID == nil && queued == nil ? text : nil
                if request.text != nil {
                    request.expectedDraft = text
                    request.expectedEntries = self.conversation?.entryVersions
                }
                request.turnId = retryID
                request.queueItemId = queued?.id
                request.profileId = profile.id
                request.modelContextWindows = composerModels.contextWindows(for: profile)
                request.bearer = try await AIOAuth.bearer(for: profile)
                let mailbox = try revisionMailbox(for: root, connection: profile, request: &request)
                defer { mailbox?.finish() }
                let retryInPlace = profile.kind == "agy" ? retryID : nil
                let replaying = retryID != nil && retryInPlace == nil
                if replaying, let original = self.conversation?.turns.last?.connectionProfileId, original != profile.id,
                   profiles.profiles.first(where: { $0.id == original })?.kind != "agy" {
                    throw BridgeError(message: "请在 AI 设置中重新激活本轮原先的连接后继续。")
                }
                if replaying, composerModels.catalog?.profile == profile,
                   let problem = composerModels.catalog?.problem(for: self.conversation) {
                    throw BridgeError(message: problem)
                }
                if replaying && !showsRetryNow { view.prepareToRevealNewReply() }
                view.setActivity("正在等待答复…", sending: true,
                                 pending: replaying || retryID == nil ? (queued == nil ? text : nil) : nil,
                                 retrying: retryInPlace, editWaitingPractice: editWaitingPractice && profile.kind != "agy")
                var accepted = false
                let value: AINotebook = try await Bridge.streaming(request) { [weak self] event in
                    guard let self, self.root == root, queueGeneration == generation else { return }
                    if relayProjectTool(event, via: mailbox) || relayRevisionApproval(event, via: mailbox, conversation: conversation) ||
                       receiveSteering(event) { return }
                    if event.event == "accepted" {
                        accepted = true
                        if let turn = event.id { view.acceptLiveTurn(turn, question: event.question, redraw: event.notebook == nil) }
                        if queued == nil && retryID == nil { composerOrigin.text = "" }
                        if let queued {
                            view.acceptQueuedMessage(queued.id)
                            view.setActivity("正在等待答复…", sending: true, pending: text.isEmpty ? "引用与附件" : text)
                        } else if replaying, let question = event.question, question.text != text {
                            view.setActivity("正在等待答复…", sending: true, pending: question.text)
                        } else if retryID == nil, view.clearDraft(ifMatching: text) {
                            draftTask?.cancel()
                            draftEdit = nil
                        }
                        if let snapshot = event.notebook { apply(snapshot, selection: conversation, replaceDraft: false) }
                        else if let pending = event.question?.pendingReferences, let files = event.question?.pendingAttachments,
                                var updated = notebook, let index = updated.conversations.firstIndex(where: { $0.id == conversation }) {
                            updated.conversations[index].references = pending
                            updated.conversations[index].attachments = files
                            apply(updated, selection: conversation, replaceDraft: false)
                        }
                        let forms = event.practiceForms ?? [:]
                        if !forms.isEmpty, let index = notebook?.conversations.firstIndex(where: { $0.id == conversation }) {
                            notebook?.conversations[index].applyPracticeForms(forms)
                        }
                        view.acceptPracticeForms(forms)
                    } else if event.event == "revisionCommitted", let committed = event.notebook {
                        apply(committed, selection: conversation, replaceDraft: false, preservingReadingTurn: true)
                    } else { view.receive(event) }
                }
                guard self.root == root, queueGeneration == generation else { return }
                var saved = value
                var practiceNotice: String?
                do { saved = try await reconcileDiscussionPractice(value, root: root, conversation: conversation) }
                catch { practiceNotice = error.localizedDescription }
                guard self.root == root, queueGeneration == generation else { return }
                apply(saved, selection: conversation, replaceDraft: false)
                let last = saved.conversations.first(where: { $0.id == conversation })?.turns.last
                mayContinueQueue = accepted && last?.endReason == nil
                view.setActivity(practiceNotice ?? last?.error ?? "", sending: false)
                showGradeQueuePause(wasPaused: wasPaused)
            } catch is CancellationError {
                if let revisionReceipt {
                    _ = await Task { [directoryIdentity] in try? await Self.finishRevisionReceipt(identity: directoryIdentity, root: root, conversation: conversation,
                                                                          receipt: revisionReceipt, text: "", endReason: "user") }.value
                }
                if self.root == root, queueGeneration == generation {
                    // Reload after the signalled bridge has persisted the interrupted turn.
                    Task { [weak self] in
                        guard let self, self.root == root, queueGeneration == generation else { return }
                        var practiceNotice: String?
                        do { try await flushPractice() }
                        catch { practiceNotice = error.localizedDescription }
                        guard self.root == root, queueGeneration == generation else { return }
                        if practiceNotice == nil && pendingPractice.isEmpty && practiceWrites == nil {
                            livePracticeDrafts.removeAll(keepingCapacity: true)
                        }
                        await load(root: root)
                        if let practiceNotice, self.root == root, queueGeneration == generation { view.showNotice(practiceNotice) }
                    }
                }
            } catch {
                if let revisionReceipt {
                    _ = try? await Self.finishRevisionReceipt(identity: directoryIdentity, root: root, conversation: conversation, receipt: revisionReceipt,
                                                             text: error.localizedDescription, endReason: "program")
                }
                if self.root == root, queueGeneration == generation {
                    if let recovered = try? await recoverQueue(root: root, conversation: conversation), queueGeneration == generation {
                        apply(recovered, selection: conversation, replaceDraft: false)
                    }
                    if queueGeneration == generation { view.setActivity(error.localizedDescription, sending: false) }
                }
            }
        }
    }


    private func branch(_ selection: AIAnswerSelection) {
        guard let root, let id = selectedID, sendTask == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                try await flushAnnotation()
                var request = BridgeRequest("aiBranch")
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.answerSelection = selection
                request.preserveActiveConversation = onOpenConversation != nil
                let result: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == id else { return }
                closeAnnotationPresentation()
                if let onOpenConversation {
                    guard let child = result.branchConversationId else { throw BridgeError(message: "找不到新开的追问会话。") }
                    apply(result, selection: id, replaceDraft: false)
                    if let onOpenBranchConversation { onOpenBranchConversation(child, result) }
                    else { onOpenConversation(child, nil, nil, result) }
                } else {
                    apply(result)
                    focusProjectWindow()
                }
            } catch { alert(error) }
        }
    }

    private func nameBookmark(_ selection: AIAnswerSelection, label: String?) {
        guard let root, let id = selectedID, let window = view.window else { return }
        AIFixedPrompt.bookmark(label ?? selection.quote, over: window) { [weak self] label in
            guard let self, self.root == root, selectedID == id else { return }
            var request = BridgeRequest("aiBookmarkAdd")
            request.answerSelection = selection
            request.text = label
            writeBookmark(request, root: root, id: id)
        }
    }

    private func updateBookmark(_ action: AIBookmarkAction) {
        guard let root, let id = selectedID else { return }
        var request = BridgeRequest("aiBookmarkUpdate")
        switch action {
        case .remove(let bookmark): request.bookmarkId = bookmark
        case .sort(let order): request.bookmarkSort = order
        case .move(let position): request.bookmarkPosition = position
        }
        writeBookmark(request, root: root, id: id)
    }

    private func writeBookmark(_ request: BridgeRequest, root: String, id: String) {
        var request = request
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.preserveActiveConversation = onOpenConversation != nil
        let previous = bookmarkWrite
        bookmarkWrite = Task { [weak self] in
            await previous?.value
            do {
                let result: AINotebook = try await Bridge.required(request)
                guard let self, self.root == root, var value = notebook,
                      let index = value.conversations.firstIndex(where: { $0.id == id }),
                      let stored = result.conversations.first(where: { $0.id == id }) else { return }
                value.conversations[index].bookmarks = stored.bookmarks
                value.conversations[index].bookmarkSort = stored.bookmarkSort
                value.conversations[index].bookmarkBallX = stored.bookmarkBallX
                value.conversations[index].bookmarkBallY = stored.bookmarkBallY
                apply(value, selection: selectedID, replaceDraft: false)
            } catch {
                if self?.root == root, self?.selectedID == id { self?.alert(error) }
            }
        }
    }

    private func openBranchOrigin(fromToolbar: Bool = false, preserveSelection: Bool = false) {
        guard let conversation, let parent = conversation.parentConversationId,
              let anchor = conversation.branchAnchor else { return }
        select(parent, revealing: anchor, owner: conversation.id, fromToolbar: fromToolbar, preserveSelection: preserveSelection)
    }

    private func openReference(_ reference: AIReference) {
        guard let anchor = reference.answerAnchor, let source = reference.sourceConversationId else {
            onExternalReference?(reference)
            return
        }
        select(source, revealing: anchor, owner: reference.protected ? selectedID : reference.ownerId)
    }

    private func chooseAttachments(_ kind: String) {
        guard let kind = AIComposerAttachmentPicker(rawValue: kind), let root, let id = selectedID,
              let window, window.attachedSheet == nil else { return }
        let panel = kind.makePanel(projectRoot: root)
        view.focusComposerOptions()
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self, self.root == root, selectedID == id else { return }
            view.focusComposerOptions()
            guard answer == .OK, !panel.urls.isEmpty else { return }
            let before = Set(conversation?.attachments.map(\.id) ?? [])
            if kind != .reference { view.showNotice("正在读取附件…") }
            attachSelectedFiles(panel.urls, kind: kind.rawValue) { [weak self] result in
                guard let self, self.root == root, selectedID == id else { return }
                switch result {
                case .failure(let error):
                    let prefix = kind == .reference ? "无法引用文件：" : "无法添加附件："
                    view.showNotice(prefix + error.localizedDescription)
                case .success:
                    guard conversation?.attachments.contains(where: { !before.contains($0.id) }) == true else { return }
                    if kind != .upload {
                        view.showNotice(kind == .reference ? "文件路径已添加到附件列表。" : "附件已添加到附件列表。")
                    }
                    view.focusComposer()
                }
            }
        }
    }

    func attachSelectedFiles(_ urls: [URL], kind: String, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let upload = kind == "upload"
        addAttachments(urls.map { .init(kind: upload ? "upload" : "reference", path: $0.path) },
                       skipInvalidFiles: upload, completion: completion)
    }

    func addAttachments(_ inputs: [AIAttachmentInput], skipInvalidFiles: Bool = true, completion: ((Result<Void, Error>) -> Void)? = nil) {
        guard !inputs.isEmpty else { return }
        changeEntries("aiAttachmentAdd", completion: completion) { request in
            request.attachments = inputs
            request.combineFileAttachments = true
            if skipInvalidFiles { request.skipInvalidAttachmentFiles = true }
        }
    }

    private func attachMention(_ input: AIAttachmentInput, before: String, after: String) {
        guard let root, let id = selectedID else { return }
        draftTask?.cancel()
        draftEdit = nil
        var request = BridgeRequest("aiAttachmentAdd")
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.text = after
        request.attachments = [input]
        let write = writeComposer(request, origin: composerOrigin)
        Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await write.value
                guard self.root == root, selectedID == id else { return }
                if view.draft == after { apply(value, selection: id, replaceDraft: false) }
            } catch {
                guard self.root == root, selectedID == id else { return }
                view.restoreDraft(before, ifMatching: after)
                draftChanged(view.draft)
                alert(error)
            }
        }
    }

    private func showEntries(_ kind: String, anchor: NSView) {
        guard conversation != nil, !itemsPopover.toggleClosed(at: anchor) else { return }
        itemsPopover.close()
        entriesKind = kind
        refreshEntries(opening: true)
        itemsPopover.show(anchor: anchor, workspace: view)
    }

    private func dismissItems() {
        guard entriesKind != nil else { return }
        entriesKind = nil
        itemsPopover.close()
    }

    private func refreshEntries(opening: Bool = false) {
        guard let entriesKind, let conversation, let scope = inlineReferenceScope, opening || itemsPopover.isShown else { return }
        let listScope = AIAttachmentThumbnailScope(root: scope.root, conversationId: scope.conversation, directoryIdentity: scope.identity)
        if entriesKind == "attachment" {
            entriesController.display(scope: listScope, attachments: conversation.attachments.map { item in
                let rows = (item.rows ?? []).map { row in
                    AIEntriesController.AttachmentRow(id: row.id, path: row.displayPath(in: scope.root), isFolder: row.isFolder, canPreview: row.canPreview) { [weak self] in
                        self?.changeEntries("aiAttachmentRemove") { request in
                            request.attachmentId = item.id
                            request.attachmentItemId = row.id
                        }
                    }
                }
                let pictures = (item.pastedImageIds ?? []).map { id in
                    AIEntriesController.PastedAttachment(id: id) { [weak self] in
                        self?.changeEntries("aiAttachmentRemove") { request in
                            request.attachmentId = item.id
                            request.attachmentItemId = id
                        }
                    }
                }
                let fallback = AIEntriesController.AttachmentRow(id: item.id, path: item.name, isFolder: item.isFolder, canPreview: false) { [weak self] in
                    self?.changeEntries("aiAttachmentRemove") { $0.attachmentId = item.id }
                }
                return .init(id: item.id, name: item.name, detail: item.formOrigin ?? "", selected: item.selected, toggle: { [weak self] checked in
                    self?.changeEntries("aiAttachmentSelect") { $0.attachmentId = item.id; $0.attachmentSelected = checked }
                }, attachmentRows: rows.isEmpty && pictures.isEmpty ? [fallback] : rows, pasted: pictures)
            })
        } else {
            entriesController.display(scope: listScope, references: conversation.references.enumerated().map { index, reference in
                let toggle: ((Bool) -> Void)? = reference.selectionLocked ? nil : { [weak self] checked in
                    self?.changeEntries("aiAnnotationUpdate") { $0.referenceId = reference.id; $0.referenceSelected = checked }
                }
                let remove: (() -> Void)? = reference.protected ? nil : { [weak self] in
                    Task { [weak self] in
                        guard let self else { return }
                        do {
                            try await flushInlineReferences(scope)
                            if inlineReferenceScope == scope { removeAnnotation(reference.id) }
                        } catch { view.showNotice(error.localizedDescription) }
                    }
                }
                let formula: ((@escaping (NSImage) -> Void) -> Void)?
                if let anchor = reference.answerAnchor, anchor.previewKind == "formula" {
                    formula = { [weak self] display in
                        self?.view.previewFormula(anchor) { image in if let image { display(image) } }
                    }
                } else { formula = nil }
                // Rebind assigns numbers before filtering attachment-only entries.
                return .init(reference: reference, number: reference.entryNumber ?? reference.readingNumber ?? index + 1,
                    text: inlineDrafts[scope]?[reference.id]?.text ?? reference.text, toggle: toggle, remove: remove,
                    pendingImages: inlineDrafts[scope]?[reference.id]?.images ?? [],
                    report: { [weak self] message in self?.view.showNotice(message) },
                    change: { [weak self] text, image, confirm in
                        self?.stageInlineReference(scope, id: reference.id, text: text, image: image, confirm: confirm)
                    }, loadDetail: {
                        var request = BridgeRequest("aiAnnotationDetail")
                        request.root = scope.root
                        request.directoryIdentity = scope.identity
                        request.conversationId = scope.conversation
                        request.referenceId = reference.id
                        return try await Bridge.required(request)
                    }, formula: formula)
            })
        }
    }

    private func stageInlineReference(_ scope: InlineReferenceScope, id: String, text: String,
                                      image: AIInlineImageEdit?, confirm: Bool) {
        guard inlineReferenceScope == scope else { return }
        var draft = inlineDrafts[scope]?[id] ?? InlineReferenceEdit(text: text, expected: conversation?.entryVersions?[id])
        draft.text = text
        if let image { draft.images.append(image) }
        if confirm { draft.selected = true }
        draft.revision = UUID()
        inlineDrafts[scope, default: [:]][id] = draft
        inlineDelay?.cancel()
        inlineDelay = Task { [weak self] in
            guard let self else { return }
            do {
                if !confirm && image == nil { try await Task.sleep(for: .milliseconds(330)) }
                try await flushInlineReferences(scope)
                if confirm, inlineReferenceScope == scope, entriesKind == "reference" { itemsPopover.close(clearFocus: true) }
            } catch is CancellationError { return }
            catch { view.showNotice(error.localizedDescription) }
        }
    }

    private func flushInlineReferences(_ scope: InlineReferenceScope) async throws {
        // Multiple editors can add text or images while a previous batch is saving.
        while true {
            if let saving = inlineSaves[scope] {
                try await saving.value
                continue
            }
            guard let drafts = inlineDrafts[scope], !drafts.isEmpty else { return }
            var request = BridgeRequest("aiAnnotationUpdate")
            request.root = scope.root
            request.directoryIdentity = scope.identity
            request.conversationId = scope.conversation
            request.preserveActiveConversation = scope.preserveActive
            request.expectedEntries = drafts.compactMapValues(\.expected)
            request.referenceDrafts = drafts.sorted { $0.key < $1.key }.map {
                .init(id: $0.key, text: $0.value.text, imageEdits: $0.value.images, selected: $0.value.selected)
            }
            let write = writeComposer(request)
            let saving = Task<Void, Error> { [self] in
                defer { inlineSaves[scope] = nil }
                let saved = try await write.value
                for (id, justSaved) in drafts {
                    guard var current = inlineDrafts[scope]?[id] else { continue }
                    if current.revision == justSaved.revision { inlineDrafts[scope]?[id] = nil }
                    else {
                        // The later edit keeps its text and only the images not acknowledged by this batch.
                        current.expected = saved.conversations.first { $0.id == scope.conversation }?.entryVersions?[id]
                        current.images.removeFirst(justSaved.images.count)
                        if current.selected == justSaved.selected { current.selected = nil }
                        inlineDrafts[scope]?[id] = current
                    }
                }
                if inlineDrafts[scope]?.isEmpty == true { inlineDrafts[scope] = nil }
                if inlineReferenceScope == scope { apply(saved, selection: scope.conversation, replaceDraft: false) }
            }
            inlineSaves[scope] = saving
            try await saving.value
        }
    }

    private func changeEntries(_ command: String, completion: ((Result<Void, Error>) -> Void)? = nil,
                               configure: @escaping (inout BridgeRequest) -> Void) {
        guard let root, let id = selectedID else { return }
        let attachment = command == "aiAttachmentAdd" ? UUID() : nil
        if let attachment { pendingAttachmentReads.insert(attachment) }
        var request = BridgeRequest(command)
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.preserveActiveConversation = onOpenConversation != nil
        configure(&request)
        let serialized = command.hasPrefix("aiAttachment") || command.hasPrefix("aiAnnotation") || command.hasPrefix("aiEntries")
        let writing = serialized ? writeComposer(request) { [weak self] result in
            guard let self, self.root == root, selectedID == id else { return }
            apply(result, selection: id, replaceDraft: false)
            if let notice = result.attachmentNotice { view.showNotice(notice) }
            completion?(.success(()))
        } : nil
        Task { [weak self] in
            guard let self else { return }
            defer { if let attachment { pendingAttachmentReads.remove(attachment) } }
            do {
                if let writing { _ = try await writing.value; return }
                let result: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == id else { return }
                apply(result, selection: id, replaceDraft: false)
                completion?(.success(()))
            } catch {
                if let completion { completion(.failure(error)) }
                else { alert(error) }
            }
        }
    }

    private func composerCommand(_ command: String) {
        switch command {
        case "note":
            changeEntries("aiAnnotationAdd", completion: { [weak self] result in
                switch result {
                case .success: self?.view.focusComposer()
                case .failure(let error): self?.view.showNotice(error.localizedDescription)
                }
            }) {
                $0.annotation = .init(kind: "note")
            }
        case "aiEntriesSelectAll", "aiEntriesClearDone": changeEntries(command) { _ in }
        case "refresh": refreshComposerModels()
        case "settings": settings()
        default: break
        }
    }

    private func refreshComposerModels() {
        guard sendTask == nil, queueTask == nil else { return }
        loadComposerCatalog(refresh: true) { [weak self] catalog in
            self?.view.showNotice(catalog.models.isEmpty ? "连接未提供模型列表。" : "已刷新模型列表。")
        }
    }

    private func preloadComposerCatalog() {
        guard root != nil else { return }
        if let catalog = composerModels.catalog { initializeConversationModel(using: catalog) }
        else { _ = composerModels.load() }
    }

    private func initializeConversationModel(using catalog: AIComposerCatalog) {
        guard let root, let conversation, let model = catalog.model(for: conversation),
              !model.id.isEmpty, conversation.selectedModelId == nil, conversation.modelPreferenceExplicit != true,
              conversation.selectedReasoningEffort == nil else { return }
        saveModel(nil, nil, root: root, conversation: conversation.id, initializeFor: catalog.profile.id)
    }

    private func loadComposerCatalog(refresh: Bool, disconnected: (() -> Void)? = nil, then action: @escaping (AIComposerCatalog) -> Void) {
        presentComposerChoices?.cancel()
        if !refresh, composerModels.disconnected { disconnected?(); return }
        if !refresh, let catalog = composerModels.catalog { action(catalog); return }
        guard let root, let id = selectedID, sendTask == nil else { return }
        let load = composerModels.load(refresh: refresh)
        let revision = composerModels.revision
        view.showNotice("正在读取模型列表…")
        presentComposerChoices = Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = try await load.value
                guard self.root == root, selectedID == id, composerModels.revision == revision,
                      sendTask == nil, !Task.isCancelled else { return }
                view.showNotice("")
                if let catalog { action(catalog) }
                else if let disconnected { disconnected() }
                else { settings() }
                advanceQueue()
            } catch is CancellationError {
            } catch {
                if self.root == root, selectedID == id, composerModels.revision == revision, !Task.isCancelled {
                    view.showNotice(error.localizedDescription)
                }
            }
        }
    }

    func createAnnotation(_ input: AIAnnotationInput, root projectRoot: String, anchor: NSView,
                          position: NSRect,
                          isCurrentSource: (() -> Bool)? = nil) {
        guard !renamingProjectFile else { return }
        show(root: projectRoot)
        Task { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            do {
                await loadTask?.value
                guard root == projectRoot, let id = selectedID else { return }
                try await flushAnnotation()
                var request = BridgeRequest("aiAnnotationAdd")
                request.root = projectRoot
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                // Document pins and their receiving conversation must survive the same save.
                let document = input.kind == "source" || input.kind == "pdf"
                request.preserveActiveConversation = !document && onOpenConversation != nil
                request.selectedBodyOnly = document
                request.annotation = input
                let prior = Set(conversation?.references.map { $0.id } ?? [])
                let result: AINotebook = try await Bridge.required(request)
                guard root == projectRoot, selectedID == id else { return }
                apply(result, selection: id, replaceDraft: false)
                if let added = conversation?.references.last(where: { !prior.contains($0.id) }) {
                    if document { onDocumentAnnotationAdded?() }
                    editAnnotation(added, anchor: anchor, position: position, isCurrentSource: isCurrentSource)
                }
            } catch { alert(error) }
        }
    }

    private func editAnnotation(_ reference: AIReference, anchor: NSView, position: NSRect,
                                isCurrentSource: (() -> Bool)? = nil) {
        guard let root, let id = selectedID else { return }
        Task { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            do {
                try await flushAnnotation()
                var request = BridgeRequest("aiAnnotationDetail")
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.referenceId = reference.id
                let detail: AIAnnotationDetail = try await Bridge.required(request)
                guard self.root == root, selectedID == id, anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor,
                      isCurrentSource?() != false else { return }
                let answer = detail.reference.answerAnchor != nil
                let editor = AIAnnotationEditor(detail: detail, answerTheme: Palette(dark: view.darkReadingTheme),
                                                answerNumber: reference.readingNumber)
                let preserveActive = onOpenConversation != nil
                let directoryIdentity = self.directoryIdentity
                let version = detail.entryVersion.map(DraftOrigin.init)
                editor.onDraft = { [weak self] text, images in
                    self?.stageAnnotation(.init(version: version, identity: directoryIdentity, root: root, conversation: id, id: reference.id, text: text, images: images, preserveActive: preserveActive))
                }
                editor.onDone = { [weak self] text, images in
                    self?.finishAnnotation(.init(version: version, identity: directoryIdentity, root: root, conversation: id, id: reference.id, text: text, images: images, preserveActive: preserveActive))
                }
                editor.onRemove = { [weak self] in
                    self?.annotationTask?.cancel()
                    self?.pendingAnnotation = nil
                    self?.closeAnnotationPresentation()
                    self?.removeAnnotation(reference.id)
                }
                closeAnnotationPresentation()
                annotationEditor = editor
                annotationAnchorView = anchor
                if answer, let owner = anchor.window {
                    let source = (anchor as? AIWorkspaceView) ?? view
                    let fallback = source.convert(anchor.convert(position, to: nil), from: nil)
                    answerAnnotationPopup.show(editor, in: owner, answerHost: source) { [weak source, weak owner] in
                        guard let source, let owner, source.window === owner else { return nil }
                        return owner.convertToScreen(source.answerAnnotationBounds(id: reference.id, fallback: fallback))
                    }
                } else if let owner = anchor.window {
                    var host = anchor
                    while !(host is SourceEditor || host is PDFPreview), let parent = host.superview { host = parent }
                    let region = host.convert(position, from: anchor)
                    documentAnnotationPopup.show(editor, in: owner, documentHost: host) { [weak host, weak owner] in
                        guard let host, let owner, host.window === owner else { return nil }
                        return owner.convertToScreen(host.convert(region, to: nil))
                    }
                }
            } catch { alert(error) }
        }
    }

    private func closeAnnotationPresentation() {
        documentAnnotationPopup.close()
        answerAnnotationPopup.close()
        annotationAnchorView = nil
        annotationEditor = nil
    }

    private func stageAnnotation(_ draft: AnnotationDraft) {
        pendingAnnotation = draft
        annotationTask?.cancel()
        annotationTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(330))
                let value = try await writeAnnotation(draft, selected: nil)
                guard pendingAnnotation == draft, root == draft.root, selectedID == draft.conversation else { return }
                pendingAnnotation = nil
                apply(value, selection: draft.conversation, replaceDraft: false)
            } catch is CancellationError { return }
            catch { view.showNotice(error.localizedDescription) }
        }
    }

    private func finishAnnotation(_ draft: AnnotationDraft) {
        annotationTask?.cancel()
        pendingAnnotation = draft
        Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await writeAnnotation(draft, selected: true)
                guard pendingAnnotation == draft, root == draft.root, selectedID == draft.conversation else { return }
                pendingAnnotation = nil
                apply(value, selection: draft.conversation, replaceDraft: false)
                closeAnnotationPresentation()
                annotationEditor = nil
            } catch { alert(error) }
        }
    }

    private func flushAnnotation() async throws {
        if let scope = inlineReferenceScope { try await flushInlineReferences(scope) }
        annotationTask?.cancel()
        guard let draft = pendingAnnotation else { return }
        let result = try await writeAnnotation(draft, selected: nil)
        if pendingAnnotation == draft {
            pendingAnnotation = nil
            if root == draft.root, selectedID == draft.conversation { notebook = result }
        }
    }

    private func writeAnnotation(_ draft: AnnotationDraft, selected: Bool?) async throws -> AINotebook {
        let earlier = annotationWrite
        let write = Task {
            _ = await earlier?.result
            return try await Self.persistAnnotation(draft, selected: selected)
        }
        annotationWrite = write
        return try await write.value
    }

    private func removeAnnotation(_ referenceId: String) {
        let earlier = annotationWrite
        Task { [weak self] in
            _ = await earlier?.result
            self?.changeEntries("aiAnnotationRemove") { $0.referenceId = referenceId }
        }
    }

    private static func persistAnnotation(_ draft: AnnotationDraft, selected: Bool?) async throws -> AINotebook {
        var request = BridgeRequest("aiAnnotationUpdate")
        request.preserveActiveConversation = draft.preserveActive
        request.root = draft.root
        request.directoryIdentity = draft.identity
        request.conversationId = draft.conversation
        request.referenceId = draft.id
        request.text = draft.text
        request.referenceSelected = selected
        request.annotation = .init(kind: "update", images: draft.images)
        if let version = draft.version { request.expectedEntries = [draft.id: version.text] }
        let result: AINotebook = try await Bridge.required(request)
        if let next = result.conversations.first(where: { $0.id == draft.conversation })?.entryVersions?[draft.id] {
            draft.version?.text = next
        }
        return result
    }

    private func changePermissions(anchor: NSView, step: Int? = nil) {
        guard let conversation, sendTask == nil else { return }
        let choices = AIConversationPermission.allCases.map { AIComposerChoice(id: $0.rawValue, label: $0.label) }
        let selected = conversation.permission.rawValue
        let select: (String) -> Void = { [weak self] id in
            guard let self, selectedID == conversation.id, sendTask == nil,
                  let permission = AIConversationPermission(rawValue: id), id != selected else { return }
            shellGrants = shellGrants.filter { $0.conversation != conversation.id }
            changeEntries("aiPermission") { $0.permission = permission }
        }
        if let step {
            if let next = AIComposerChoice.adjacent(in: choices, to: selected, step: step) { select(next.id) }
        } else {
            view.showComposerMenu(choices, selected: selected, anchor: anchor,
                                  openedFromMouse: (anchor as? AIComposerKeyboardButton)?.openedFromMouse == true, select: select)
        }
    }

    private func showRelationships() {
        guard let notebook, let current = conversation else { return }
        onRelationshipRequested?(notebook, current.id)
    }


    var isEditingAnswer: Bool { !revisionSessions.isEmpty }

    private func getRevision(root: String, id: String, turn: String) async throws -> AIRevision {
        var request = BridgeRequest("aiRevision")
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.turnId = turn
        return try await Bridge.required(request)
    }

    private func editRevision(_ turn: String, location: AIRevisionLocation?) {
        guard !renamingProjectFile, !openingRevision, let root, let id = selectedID, sendTask == nil else { return }
        if let panel = revisionSessions[turn]?.panel {
            if let row = panel.targetRow(at: location) { panel.activate(row, top: location?.windowTop) }
            return
        }
        openingRevision = true
        revisionOpeningTask = Task { [weak self] in
            guard let self else { return }
            defer { openingRevision = false }
            do {
                let revision = try await getRevision(root: root, id: id, turn: turn)
                guard self.root == root, selectedID == id, !Task.isCancelled else { return }
                let panel = AIRevisionPanel(revision, location: location)
                guard panel.hasEditableRow else {
                    view.showNotice("这一段保留原有排版。")
                    return
                }
                let session = RevisionSession(panel: panel)
                revisionSessions[turn] = session
                panel.onDraft = { [weak self, weak session] edit in
                    if let session { self?.queueRevisionEdit(edit, in: session) }
                }
                panel.onChangeStructure = { [weak self, weak session] changes, target in
                    if let session { self?.writeRevisionStructure(changes, focus: target, in: session) }
                }
                panel.onMerge = { [weak self, weak session] first, destination, keepRight in
                    if let session { self?.joinRevisionParagraph(first, destination: destination, keepRight: keepRight, in: session) }
                }
                panel.onUndoStructure = { [weak self, weak session] state in
                    if let session { self?.undoRevisionStructure(state, in: session) }
                }
                panel.onDeleteRows = { [weak self, weak session] rows, before in
                    if let session { self?.applyRevisionMenu(delete: rows, before: before, in: session) }
                }
                panel.onCancel = { [weak self, weak session] in
                    if let session { self?.applyRevisionMenu(delete: nil, in: session) }
                }
                panel.onCommit = { [weak self, weak session] in
                    if let session { self?.commitRevision(in: session) }
                }
                panel.onFlushDraft = { [weak self, weak session] in
                    guard let session else { return }
                    session.delay?.cancel()
                    self?.scheduleRevisionDraft(in: session)
                }
                view.addRevisionPanel(panel)
            } catch { alert(error) }
        }
    }

    private func queueRevisionEdit(_ edit: AIRevisionChange, in session: RevisionSession) {
        guard revisionSessions[session.turn] === session else { return }
        session.pending[edit.row] = edit
        session.delay?.cancel()
        session.delay = Task { [weak self, weak session] in
            do { try await Task.sleep(for: .milliseconds(330)) }
            catch { return }
            if let session { self?.scheduleRevisionDraft(in: session) }
        }
    }

    private func scheduleRevisionDraft(in session: RevisionSession) {
        guard revisionSessions[session.turn] === session, let root, let id = selectedID else { return }
        let changes = session.drain()
        guard !changes.isEmpty else { return }
        let last = session.writes
        let revision = session.panel.revision
        session.writes = Task { [weak self] in
            await last?.value
            guard let self else { return }
            do {
                let value = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: revision, changes: changes)
                if revisionSessions[session.turn] === session { session.panel.display(value, keepEditing: true) }
            } catch {
                session.restore(changes)
                if revisionSessions[session.turn] === session, !session.panel.busy {
                    session.panel.setBusy(false, note: error.localizedDescription)
                }
            }
        }
    }

    private func writeRevisionStructure(_ changes: [AIRevisionChange], focus: String?, in session: RevisionSession) {
        guard revisionSessions[session.turn] === session, let root, let id = selectedID else { return }
        let panel = session.panel
        session.delay?.cancel()
        let touched = Set(changes.map { $0.row })
        let before = session.drain(adding: panel.activeChange)
        let staged = before.filter { !touched.contains($0.row) }
        panel.setBusy(true)
        let last = session.writes
        session.writes = Task { [weak self] in
            await last?.value
            guard let self else { return }
            do {
                let value = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: panel.revision,
                                                      changes: staged + changes, beforeStructure: before)
                guard revisionSessions[session.turn] === session else { return }
                panel.display(value, selecting: focus, focus: view.focusedRevisionPanel === panel)
                panel.setBusy(false)
            } catch {
                session.restore(before)
                if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
            }
        }
    }

    private func joinRevisionParagraph(_ first: String, destination: String, keepRight: Bool, in session: RevisionSession) {
        guard revisionSessions[session.turn] === session, let root, let id = selectedID else { return }
        let panel = session.panel
        session.delay?.cancel()
        let staged = session.drain(adding: panel.activeChange)
        let last = session.writes
        panel.setBusy(true)
        session.writes = Task { [weak self] in
            await last?.value
            guard let self else { return }
            do {
                var request = BridgeRequest("aiRevisionJoin")
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.turnId = panel.revision.turnId
                request.revisionVersion = panel.revision.version
                request.revisionChanges = staged.isEmpty ? nil : staged
                request.revisionJoinRowId = first
                request.revisionJoinKeepRight = keepRight
                let value: AIRevision = try await Bridge.required(request)
                guard revisionSessions[session.turn] === session else { return }
                panel.display(value, selecting: destination, focus: view.focusedRevisionPanel === panel)
                panel.setBusy(false)
            } catch {
                session.restore(staged)
                if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
            }
        }
    }

    private func undoRevisionStructure(_ state: String, in session: RevisionSession) {
        guard revisionSessions[session.turn] === session, let root, let id = selectedID else { return }
        let panel = session.panel
        session.delay?.cancel()
        let last = session.writes
        let staged = session.drain(adding: panel.activeChange)
        panel.setBusy(true)
        session.writes = Task { [weak self] in
            await last?.value
            guard let self else { return }
            do {
                var request = BridgeRequest("aiRevisionUndo")
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.turnId = panel.revision.turnId
                request.revisionVersion = panel.revision.version
                request.revisionDraftFingerprint = panel.revision.draftFingerprint
                request.revisionUndoState = state
                let value: AIRevision = try await Bridge.required(request)
                guard revisionSessions[session.turn] === session else { return }
                panel.finishStructuralUndo(value, focus: view.focusedRevisionPanel === panel)
                panel.setBusy(false)
            } catch {
                session.restore(staged)
                if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
            }
        }
    }

    private func applyRevisionMenu(delete rows: [String]?, before: AIRevisionChange? = nil, in session: RevisionSession) {
        guard revisionSessions[session.turn] === session, let root, let id = selectedID else { return }
        let panel = session.panel
        session.delay?.cancel()
        let priorWrite = session.writes
        let priorPublication = rows == nil ? revisionPublications : nil
        let staged = rows == nil ? [] : session.drain(adding: panel.activeChange)
        panel.setBusy(true)
        session.writes = Task { [weak self] in
            await priorWrite?.value
            await priorPublication?.value
            guard let self else { return }
            do {
                var request = BridgeRequest(rows == nil ? "aiRevisionCancel" : "aiRevisionDelete")
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = id
                request.turnId = panel.revision.turnId
                request.revisionVersion = panel.revision.version
                request.revisionChanges = staged.isEmpty ? nil : staged
                request.revisionDeleteRowIds = rows
                if let before { request.revisionBeforeStructure = staged.filter { $0.row != before.row } + [before] }
                let value: AIRevision = try await Bridge.required(request)
                guard revisionSessions[session.turn] === session else { return }
                if rows == nil {
                    session.pending.removeAll(keepingCapacity: true)
                    removeRevisionSession(session)
                } else {
                    panel.finishRowDeletion(value)
                    panel.setBusy(false)
                }
            } catch {
                session.restore(staged)
                if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
            }
        }
        if rows == nil { revisionPublications = session.writes }
    }

    private func revisionRequest(_ command: String, root: String, id: String, revision: AIRevision,
                                 changes: [AIRevisionChange]? = nil, beforeStructure: [AIRevisionChange]? = nil,
                                 profile: AIProfile? = nil) async throws -> AIRevision {
        var request = BridgeRequest(command)
        request.root = root
        request.directoryIdentity = directoryIdentity
        request.conversationId = id
        request.turnId = revision.turnId
        request.revisionVersion = revision.version
        request.revisionChanges = changes?.isEmpty == false ? changes : nil
        request.revisionBeforeStructure = beforeStructure
        if let profile {
            request.profileId = profile.id
            request.bearer = try await AIOAuth.bearer(for: profile)
        }
        return try await Bridge.required(request)
    }

    private func removeRevisionSession(_ session: RevisionSession) {
        guard revisionSessions[session.turn] === session else { return }
        revisionSessions.removeValue(forKey: session.turn)
        view.removeRevisionPanel(turn: session.turn)
    }

    private func retireRevisionSessions() {
        revisionOpeningTask?.cancel()
        let sessions = Array(revisionSessions.values)
        let publication = revisionPublications
        revisionSessions.removeAll(keepingCapacity: true)
        revisionPublications = nil
        if let root, let id = selectedID {
            if let publication { cleanupTasks.append(publication) }
            for session in sessions {
                session.delay?.cancel()
                if !session.panel.busy { _ = session.edits(adding: session.panel.activeChange) }
                let prior = session.writes
                cleanupTasks.append(Task { [weak self] in
                    await prior?.value
                    let pending = session.drain()
                    guard !pending.isEmpty else { return }
                    do { _ = try await self?.revisionRequest("aiRevisionDraft", root: root, id: id, revision: session.panel.revision, changes: pending) }
                    catch { self?.view.showNotice(error.localizedDescription) }
                })
            }
        }
        view.removeRevisionPanels()
    }

    private func closeRevisionPanels(turn: String? = nil) async throws {
        guard let root, let id = selectedID else { return }
        let sessions = revisionSessions.values.filter { turn == nil || turn == $0.turn }
        for session in sessions {
            session.delay?.cancel()
            await session.writes?.value
            guard revisionSessions[session.turn] === session else { continue }
            let panel = session.panel
            guard !panel.busy else { throw BridgeError(message: "正在保存，请稍候。") }
            var activeEdit = panel.activeChange
            if let edit = activeEdit, let saved = panel.revision.rows.first(where: { $0.id == edit.row }),
               edit.paragraphs == [AIRevisionParagraph(level: saved.level, parts: saved.parts)] {
                session.pending.removeValue(forKey: edit.row)
                activeEdit = nil
            }
            let changes = session.drain(adding: activeEdit)
            guard !changes.isEmpty else { continue }
            panel.setBusy(true)
            let write = Task { () throws -> Void in
                do {
                    let saved = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: panel.revision, changes: changes)
                    guard revisionSessions[session.turn] === session else { return }
                    if turn != nil {
                        removeRevisionSession(session)
                        return
                    }
                    panel.display(saved, keepEditing: true)
                    panel.setBusy(false)
                } catch {
                    session.restore(changes)
                    if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
                    throw error
                }
            }
            session.writes = Task { _ = await write.result }
            try await write.value
        }
        for session in sessions { removeRevisionSession(session) }
    }

    private func commitRevision(in session: RevisionSession) {
        let panel = session.panel
        guard let root, let id = selectedID, revisionSessions[session.turn] === session, !panel.busy else { return }
        session.delay?.cancel()
        panel.setBusy(true)
        let previous = session.writes
        let publication = revisionPublications
        let work = Task { [weak self] in
            guard let self else { return }
            await previous?.value
            await publication?.value
            let staged = session.drain(adding: panel.activeChange)
            do {
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                let saved = try await revisionRequest("aiRevisionCommit", root: root, id: id, revision: panel.revision, changes: staged, profile: profiles.active)
                guard self.root == root, selectedID == id, revisionSessions[session.turn] === session else { return }
                let focused = view.focusedRevisionPanel === panel
                let location = focused ? panel.visibleAnchor() : nil
                if focused, let window = view.window { _ = window.makeFirstResponder(window) }
                removeRevisionSession(session)
                if let snapshot = saved.notebook,
                   snapshot.conversations.first(where: { $0.id == id })?.followUps?.items.isEmpty != false {
                    apply(snapshot, selection: id, replaceDraft: draftEdit == nil)
                } else {
                    await load(root: root)
                }
                if self.root == root, selectedID == id, let location, let row = saved.rows.first(where: { $0.id == location.id }) {
                    view.restoreRevisionReading(turn: saved.turnId, row: row, windowTop: location.top)
                }
            } catch {
                session.restore(staged)
                if revisionSessions[session.turn] === session { panel.setBusy(false, note: error.localizedDescription) }
            }
        }
        session.writes = work
        revisionPublications = work
    }

    private func showRevisionHistory(_ turn: String) {
        guard let id = selectedID, let index = conversation?.turns.firstIndex(where: { $0.id == turn }) else { return }
        openRevisionHistory(source: id, turn: turn, turnNumber: index + 1)
    }

    private func showCitationHistory(_ reference: AIReference) {
        guard let source = reference.sourceConversationId, let history = reference.citationHistory else { return }
        if let version = history.versionId {
            openRevisionHistory(source: source, turn: history.turnId, turnNumber: history.turnNumber, version: version, row: history.rowId)
        } else if let anchor = reference.answerAnchor {
            presentRevisionHistory(.init(quote: anchor, turnNumber: history.turnNumber,
                                         excerpt: history.excerpt, dark: view.darkReadingTheme))
        }
    }

    private func openRevisionHistory(source: String, turn: String, turnNumber: Int,
                                     version: String? = nil, row: String? = nil) {
        guard let root, selectedID != nil else { return }
        let load: @MainActor (String?, String?) async throws -> AIRevisionHistoryPage = { [directoryIdentity] version, row in
            var request = BridgeRequest("aiRevisionHistory")
            request.root = root
            request.directoryIdentity = directoryIdentity
            request.conversationId = source
            request.turnId = turn
            request.revisionHistoryVersion = version
            request.revisionHistoryRow = row
            return try await Bridge.required(request)
        }
        let history = AIRevisionHistoryDialog(turnNumber: turnNumber, projectRoot: root, dark: view.darkReadingTheme,
                                              load: { try await load($0, nil) })
        presentRevisionHistory(history)
        history.loadInitialPage { try await load(version, row) }
    }

    private func presentRevisionHistory(_ history: AIRevisionHistoryDialog) {
        guard let window else { return }
        let id = UUID()
        revisionHistories[id] = history
        history.onClose = { [weak self] in self?.revisionHistories[id] = nil }
        history.open(over: window)
    }

    private func performAIRevision(root: String, conversation id: String, turn: String, instruction: String,
                                   profile: AIProfile, taskId: String? = nil, annotationIds: [String]? = nil,
                                   annotationInstructions: [String] = [], receiptID: String? = nil,
                                   submittedDraft: String? = nil) async throws {
        let discussionOnly = profile.kind == "agy"
        if discussionOnly && taskId == nil {
            throw BridgeError(message: "Antigravity CLI (agy) 暂不支持 AI 写回改稿。请切换连接后继续。")
        }
        let generation = queueGeneration
        func checkScope() throws {
            try Task.checkCancellation()
            guard self.root == root, selectedID == id, queueGeneration == generation else { throw CancellationError() }
        }
        // Pending tasks may still be cancelled with agy active. The bridge checks that locally.
        if !discussionOnly { try await closeRevisionPanels(turn: turn) }
        try checkScope()
        var target = try await getRevision(root: root, id: id, turn: turn)
        guard target.canModelRevise else { throw BridgeError(message: "当前会话为只读，切换权限后才能让 AI 写回回答。") }
        if !discussionOnly && target.userDraft != nil {
            target = try await revisionRequest("aiRevisionCommit", root: root, id: id, revision: target, profile: profile)
        }
        let proposalMailbox = discussionOnly ? nil : try AIProjectToolMailbox(root: root)
        defer { proposalMailbox?.finish() }
        var preview = BridgeRequest("aiRevisionPropose")
        preview.projectToolMailbox = proposalMailbox?.directoryPath
        preview.root = root
        preview.directoryIdentity = directoryIdentity
        preview.conversationId = id
        preview.turnId = turn
        preview.text = instruction
        preview.profileId = profile.id
        preview.bearer = try await AIOAuth.bearer(for: profile)
        preview.revisionVersion = target.version
        preview.revisionTaskId = taskId
        preview.revisionAnnotationIds = annotationIds
        preview.revisionReceiptId = receiptID
        let pending = ([instruction] + annotationInstructions).filter { !$0.isEmpty }.joined(separator: "\n")
        if let receiptID {
            var submit = BridgeRequest("aiRevisionSend")
            submit.root = root
            submit.directoryIdentity = directoryIdentity
            submit.conversationId = id
            submit.turnId = turn
            submit.text = instruction
            submit.profileId = profile.id
            submit.revisionReceiptId = receiptID
            submit.revisionVersion = target.version
            submit.revisionAnnotationIds = annotationIds
            let accepted: AIRevisionSubmission = try await Bridge.required(submit)
            try checkScope()
            if let submittedDraft, view.clearDraft(ifMatching: submittedDraft) { composerOrigin.text = ""; draftTask?.cancel(); draftEdit = nil }
            preview.revisionVersion = accepted.version
            view.setActivity("等待 AI 响应", sending: true, retrying: receiptID, redrawTranscript: false)
            apply(accepted.notebook, selection: id, replaceDraft: false)
        } else {
            view.setActivity(discussionOnly ? "正在检查改稿指令…" : "AI 正在整理指定轮次…", sending: true, pending: pending)
        }
        let number = (conversation?.turns.firstIndex(where: { $0.id == turn }) ?? 0) + 1
        var proposal: AIRevisionProposal
        var mustApprove = target.requiresApproval
        var opinions: [AIRevisionApprovalNote] = []
        propose: while true {
            if let proposalMailbox {
                proposal = try await Bridge.streaming(preview) { event in
                    _ = self.relayProjectDecision(event, via: proposalMailbox)
                }
            } else {
                proposal = try await Bridge.required(preview)
            }
            try checkScope()
            if proposal.awaitingReply == true {
                if receiptID == nil, let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
                await load(root: root, completingReply: true)
                view.setActivity(proposal.question ?? "等待你确认。", sending: false)
                return
            }
            if proposal.changes.isEmpty {
                if let receiptID {
                    let message = proposal.discussion ?? "第 \(number) 轮不需要修改。"
                    _ = try await Self.finishRevisionReceipt(identity: directoryIdentity, root: root, conversation: id, receipt: receiptID, text: message)
                    await load(root: root, completingReply: true)
                } else if proposal.revisionTaskId != nil {
                    if let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
                    await load(root: root, completingReply: true)
                }
                view.setActivity(proposal.notice ?? "AI 未提交需要写回的修改。", sending: false)
                return
            }
            mustApprove = mustApprove || proposal.requiresApproval
            guard mustApprove else { break }
            let decision = await approveRevision(proposal.preview, turnNumber: number)
            try checkScope()
            switch decision {
            case .approve:
                break propose
            case .deny, .option:
                if let receiptID {
                    _ = try await Self.finishRevisionReceipt(identity: directoryIdentity, root: root, conversation: id, receipt: receiptID,
                                                             text: "改稿预览已关闭，保留原回答。")
                    await load(root: root, completingReply: true)
                }
                view.setActivity("改稿预览已关闭，保留原回答。", sending: false)
                return
            case let .feedback(text):
                opinions.append(.init(preview: proposal.preview, text: text))
                preview.revisionApprovalFeedback = opinions
                preview.revisionDecisionNotes = proposal.decisionNotes
                view.setActivity("AI 正在根据意见调整拟稿…", sending: true, pending: receiptID == nil ? instruction : nil,
                                 retrying: receiptID)
            }
        }
        try checkScope()
        var save = BridgeRequest("aiRevisionApply")
        save.root = root
        save.directoryIdentity = directoryIdentity
        save.conversationId = id
        save.turnId = turn
        save.revisionVersion = proposal.version
        save.revisionChanges = proposal.changes
        save.revisionOperationId = proposal.operationId
        save.revisionReceiptId = receiptID
        save.text = receiptID == nil ? nil : proposal.discussion
        save.revisionApproved = mustApprove
        let applied: AIRevision = try await Bridge.required(save)
        try checkScope()
        if receiptID == nil, let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
        await load(root: root, completingReply: true)
        try checkScope()
        if applied.related?.isEmpty == false {
            let mailbox = try AIProjectToolMailbox(root: root)
            defer { mailbox.finish() }
            var review = BridgeRequest("aiRevisionReviewRelated")
            review.root = root
            review.directoryIdentity = directoryIdentity
            review.conversationId = id
            review.turnId = turn
            review.text = proposal.reviewInstruction ?? instruction
            review.profileId = profile.id
            review.bearer = preview.bearer
            review.revisionOperationId = proposal.operationId
            review.revisionRequireApproval = mustApprove
            review.projectToolMailbox = mailbox.directoryPath
            view.setActivity("原轮已保存，正在复核相关轮次…", sending: true, retrying: receiptID)
            do {
                let result: AIRelatedRevisionResult = try await Bridge.streaming(review) { event in
                    if self.relayProjectDecision(event, via: mailbox) { return }
                    mailbox.acceptRevision(event) { approval in
                        try checkScope()
                        guard approval.conversationId == id, approval.primaryTurnId == turn,
                              approval.primaryOperationId == proposal.operationId else { throw CancellationError() }
                        let decision = await self.approveRevision(approval.preview, turnNumber: approval.turn, relatedReasons: approval.reasons)
                        try checkScope()
                        return decision
                    }
                }
                try checkScope()
                let changed = result.turns.map(String.init).joined(separator: "、")
                let status = changed.isEmpty ? "AI 修订已写回原轮。" : "AI 修订已写回原轮及第 \(changed) 轮。"
                if let receiptID, !changed.isEmpty {
                    _ = try await Self.finishRevisionReceipt(identity: directoryIdentity, root: root, conversation: id, receipt: receiptID,
                                                             text: "已同步修改第 \(changed) 轮。")
                }
                await load(root: root, completingReply: true)
                try checkScope()
                view.setActivity(status + (result.denied ? "已停止后续连带改稿。" : ""), sending: false)
            } catch {
                if self.root == root, selectedID == id, queueGeneration == generation {
                    await load(root: root, completingReply: true)
                }
                throw error
            }
        } else {
            view.setActivity("AI 修订已写回原轮。", sending: false)
        }
    }

    private static func finishRevisionReceipt(identity: String?, root: String, conversation: String, receipt: String,
                                              text: String, endReason: String? = nil) async throws -> AINotebook {
        var request = BridgeRequest("aiRevisionFinish")
        request.root = root
        request.directoryIdentity = identity
        request.conversationId = conversation
        request.revisionReceiptId = receipt
        request.revisionReceiptEndReason = endReason
        request.text = text
        return try await Bridge.required(request)
    }

    private func clearSubmittedRevisionDraft(_ root: String, id: String, instruction: String) async throws {
        guard self.root == root, selectedID == id,
              view.draft.trimmingCharacters(in: .whitespacesAndNewlines) == instruction.trimmingCharacters(in: .whitespacesAndNewlines)
              else { return }
        let empty = DraftEdit(origin: composerOrigin, identity: directoryIdentity, root: root, conversation: id, text: "", preserveActive: onOpenConversation != nil)
        _ = try await writeDraft(empty).value
        if view.clearDraft(ifMatching: instruction) {
            draftTask?.cancel()
            draftEdit = nil
        } else {
            try await flushDraft()
        }
    }

    private func approveRevision(_ preview: String, turnNumber: Int, relatedReasons: [String]? = nil) async -> AIUserDecision {
        guard let window else { return .deny }
        let question = relatedReasons.map { "AI 请求连带修改第 \(turnNumber) 轮。\($0.joined(separator: "，"))。" } ??
            "AI 请求把整理稿保存到第 \(turnNumber) 轮。"
        return await AIUserDecisionDialog(question: question, preview: preview, dark: view.darkReadingTheme).request(over: window)
    }

    private func chooseModel(_ kind: AIComposerChoiceKind, anchor: NSView, step: Int? = nil) {
        guard let root, let id = selectedID, sendTask == nil, queueTask == nil, composerPreferenceWrite == nil else { return }
        let openedFromMouse = (anchor as? AIComposerKeyboardButton)?.openedFromMouse == true
        loadComposerCatalog(refresh: false, disconnected: { [weak self, weak anchor] in
            guard let self, let anchor, selectedID == id, self.root == root, step == nil else { return }
            var choices: [AIComposerChoice] = kind == .effort ? [.init(id: "", label: "服务端默认")] : []
            let selected = kind == .model ? conversation?.selectedModelId : conversation?.selectedReasoningEffort ?? ""
            if let selected, !selected.isEmpty {
                let label = kind == .model ? selected : AIComposerCatalog.label(selected, fallback: selected)
                choices.append(.init(id: selected, label: label + "（当前不可用）", isAvailable: false))
            }
            view.showComposerMenu(choices, selected: selected, anchor: anchor, openedFromMouse: openedFromMouse) { _ in }
        }) { [weak self, weak anchor] catalog in
            guard let self, let anchor, !anchor.isHiddenOrHasHiddenAncestor,
                  self.root == root, selectedID == id, sendTask == nil else { return }
            let options = catalog.choices(kind, for: conversation)
            let selected = catalog.selectedID(kind, for: conversation)
            let select: (String) -> Void = { [weak self] value in
                guard let self, selectedID == id, value != selected,
                      let preference = catalog.preference(kind, id: value, conversation: conversation) else { return }
                saveModel(preference.model, preference.effort, root: root, conversation: id)
            }
            if let step {
                if let next = AIComposerChoice.adjacent(in: options, to: selected, step: step) { select(next.id) }
            } else {
                view.showComposerMenu(options, selected: selected, anchor: anchor, openedFromMouse: openedFromMouse, select: select)
            }
        }
    }

    private func saveModel(_ model: String?, _ effort: String?, root: String, conversation: String, initializeFor profileID: String? = nil) {
        guard self.root == root, selectedID == conversation, sendTask == nil, queueTask == nil, composerPreferenceWrite == nil else { return }
        view.setPreferencesBusy(true)
        composerPreferenceWrite = Task { [weak self] in
            guard let self else { return }
            defer {
                composerPreferenceWrite = nil
                view.setPreferencesBusy(false)
                advanceQueue()
            }
            do {
                try await flushDraft()
                var request = BridgeRequest("aiPreference")
                request.selectedBodyOnly = true
                request.root = root
                request.directoryIdentity = directoryIdentity
                request.conversationId = conversation
                request.preserveActiveConversation = onOpenConversation != nil
                request.model = model
                request.reasoningEffort = effort
                request.profileId = profileID
                request.initializeConversationModel = profileID != nil
                let value: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == conversation else { return }
                apply(value, selection: conversation, replaceDraft: false)
            } catch { alert(error) }
        }
    }

    private func alert(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}
